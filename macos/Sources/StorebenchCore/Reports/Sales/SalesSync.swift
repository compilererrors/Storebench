import Foundation

public struct SalesSyncResult: Equatable, Sendable {
    public var changes = SalesReports.Changes()
    public var unavailableDays: [String] = [], noAppRowsDays: [String] = [], noSalesDays: [String] = []
    public var failedDays: [String] = []
}

private enum SalesByteAnswer: Error { case noSales, unavailable }

extension WorkspaceSession {
    typealias SalesConnection = ReportingConnection

    func salesConnection(accountId: String) throws -> SalesConnection? {
        try readReportingState(accountId: accountId).connection
    }
    /// Capture and validate the reporting choice under its connection lock; downloads use this captured choice after release.
    func capturedSalesConnection(accountId: String, reporter: ReporterClient?, source: ReportingSource? = nil, requireReporterCredential: Bool = true) throws -> SalesConnection? {
        return try FileMutex.withLock(reportingMutex(accountId: accountId)) {
            guard let connection = try salesConnection(accountId: accountId) else { return nil }
            if source == .api { return ReportingConnection(accountId: accountId, vendorNumber: connection.vendorNumber, reporter: nil) }
            if source == .reporter, connection.reporter == nil { throw SalesFailure.noConnection }
            if let selected = connection.reporter, requireReporterCredential || reporter != nil {
                guard reporter?.selection?.matches(accountId: accountId, connection: selected) == true else { throw SalesFailure.changedConnection }
            } else if connection.reporter == nil && reporter != nil { throw SalesFailure.changedConnection }
            return connection
        }
    }

    /// The SKU of the latest Apple import; local drafts cannot establish ownership of purchases.
    func salesAppSku(accountId: String, appId: String) throws -> String? {
        let sku = try revisions(accountId: accountId, appId: appId).first { !$0.isLocalDraft }?.app.sku
        return sku.flatMap { $0.range(of: "^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$", options: .regularExpression) != nil ? $0 : nil }
    }

    /// The app's in-app purchase and subscription IDs. A catalog that cannot be read is incomplete, never empty.
    static func productScope(appId: String, client: AppStoreConnectClient) async -> ProductScope {
        var ids: [String] = [], complete = true
        func checked(_ rows: [AppStoreConnectClient.Resource], type: String, parent: (String, String, String), numeric: Bool) throws -> [AppStoreConnectClient.Resource] {
            guard Set(rows.map(\.id)).count == rows.count, rows.allSatisfy({ item in
                guard item.type == type, ProductPricing.opaque(item.id),
                      !numeric || item.id.range(of: #"\A[0-9]{1,30}\z"#, options: .regularExpression) != nil else { return false }
                guard let relationship = item.relationships?[parent.0] else { return true }
                guard case .object(let fields) = relationship else { return false }
                return fields["data"] == nil || Apple.owned(item, parent.0, parent.1, parent.2)
            }) else { throw SalesFailure.changedConnection }
            return rows
        }
        async let purchases = client.list("/v1/apps/\(appId)/inAppPurchasesV2?limit=200&fields%5BinAppPurchases%5D=productId")
        async let groups = client.list("/v1/apps/\(appId)/subscriptionGroups?limit=200")
        do {
            ids += try checked(await purchases,
                               type: "inAppPurchases", parent: ("app", "apps", appId), numeric: true).map(\.id)
        } catch { complete = false }
        do {
            for group in try checked(await groups, type: "subscriptionGroups", parent: ("app", "apps", appId), numeric: false) {
                ids += try checked(await client.list("/v1/subscriptionGroups/\(group.id)/subscriptions?limit=200&fields%5Bsubscriptions%5D=productId,group"),
                                   type: "subscriptions", parent: ("group", "subscriptionGroups", group.id), numeric: true).map(\.id)
            }
        } catch { complete = false }
        let valid = ids.filter { $0.range(of: #"^\d{1,30}$"#, options: .regularExpression) != nil }
        return ProductScope(ids: Array(Set(valid)).sorted(), complete: complete && valid.count == ids.count && Set(ids).count == ids.count)
    }

    /// Downloads one Summary Sales report per day, newest first, and saves them in the months they touch.
    func downloadSalesBody(account: Account, appId: String, days: [String], client: AppStoreConnectClient?, reporter: ReporterClient?, source: ReportingSource, now: Date,
                           incremental: Bool = false, sharedBytes: SharedReportBytes = .shared,
                           check: @escaping () throws -> Void, progress: (SalesDownloadJob.Phase, Int, Int, Int, Int, Int) throws -> Void,
                           completion: (SalesSyncResult, EncryptedDocumentStore) throws -> [EncryptedDocumentStore.Write]) async throws -> SalesSyncResult {
        try Task.checkCancellation(); try salesFileScope(account, appId: appId); try check()
        _ = try currentAccount(account, client: client)
        guard account.appIds.contains(appId), let connection = try capturedSalesConnection(accountId: account.id, reporter: reporter, source: source, requireReporterCredential: false),
              connection.reporter != nil || account.keyType == "team" else { throw SalesFailure.noConnection }
        func context() throws {
            try Task.checkCancellation(); try self.salesFileScope(account, appId: appId); try check()
            let current = try self.salesConnection(accountId: account.id)
            let selected = source == .api ? current.map { ReportingConnection(accountId: $0.accountId, vendorNumber: $0.vendorNumber, reporter: nil) } : current
            guard selected == connection else { throw SalesFailure.changedConnection }
        }
        let appSku = try salesAppSku(accountId: account.id, appId: appId), scope: ProductScope
        if let client { scope = await Self.productScope(appId: appId, client: client) } else { scope = ProductScope(ids: [], complete: false) }
        try context()
        let history = incremental ? try salesFileRecords(account: account, appId: appId) : []
        let receipts = incremental ? syncReceipts(accountId: account.id, appId: appId)?.entries : nil
        let plannedAt = now, importedAt = CustomerReview.isoString(now)
        let vendor = connection.reporter?.vendorNumber ?? connection.vendorNumber
        func keyFor(_ day: String) -> String {
            SyncReceipt.salesKey(vendor: vendor, reporterAccount: connection.reporter?.accountNumber, sku: appSku, scope: scope,
                                 day: day, reporterCredentialId: connection.reporter?.credentialId)
        }
        func savedFor(_ day: String, in records: [SalesRecord]) -> SalesRecord? { records.first { $0.beginDate == day && $0.endDate == day } }
        func fingerprint(_ record: SalesRecord?) -> String { (record?.json ?? .null).sha256 }
        func content(_ record: SalesRecord) -> String {
            guard case .object(let fields) = record.json else { return "" }
            return JSONText.object(fields.map { $0.0 == "importedAt" ? ($0.0, .string("")) : $0 }).sha256
        }
        var result = SalesSyncResult(), records: [SalesRecord] = [], reused: [SalesRecord] = [], fresh: [(day: String, receipt: SyncReceipt)] = []
        var failures = 0, totalBytes = 0, lastFailure: Error?
        func makeLoader() throws -> @Sendable (String) async throws -> Data {
            if let reporterConnection = connection.reporter {
                guard let owned = try reporter ?? self.reporterClient(accountId: account.id) else { throw SalesFailure.noConnection }
                guard owned.selection?.matches(accountId: account.id, connection: reporterConnection) == true else { throw SalesFailure.changedConnection }
                return { day in
                    switch try await owned.dailySales(account: reporterConnection.accountNumber, vendor: vendor, day: day) {
                    case .report(let data): return data
                    case .noSales: throw SalesByteAnswer.noSales
                    case .unavailable: throw SalesByteAnswer.unavailable
                    }
                }
            }
            let owned = try client ?? self.client(for: account)
            return { day in
                let query = "filter%5BvendorNumber%5D=\(vendor)&filter%5BreportDate%5D=\(day)&filter%5Bfrequency%5D=DAILY&filter%5BreportType%5D=SALES&filter%5BreportSubType%5D=SUMMARY&filter%5Bversion%5D=1_0"
                return try await owned.dailySalesReport("/v1/salesReports?\(query)")
            }
        }

        let ordered = days.sorted(by: >), batchSize = ReportJobs.downloadBatchSize
        let receiptByKey = Dictionary(uniqueKeysWithValues: (receipts ?? []).map { ($0.key, $0) })
        let sourceKey = connection.reporter.map { ["reporter", $0.accountNumber, $0.credentialId] } ?? ["api"]
        var loader: (@Sendable (String) async throws -> Data)?
        for offset in stride(from: 0, to: ordered.count, by: batchSize) {
            try context()
            let batch = ordered[offset..<min(offset + batchSize, ordered.count)].map { day in
                let key = keyFor(day), existing = savedFor(day, in: history), local = fingerprint(existing)
                let receipt = receiptByKey[key]
                var outcome: SyncReceipt.Outcome?
                if let receipt, receipt.freshSales(local: local, day: day, now: plannedAt) {
                    switch receipt.outcome {
                    case .withApp: if let existing, existing.noSales != true { outcome = .withApp }
                    case .noSales: if existing?.noSales == true { outcome = .noSales }
                    case .noApp, .unavailable: outcome = receipt.outcome
                    }
                }
                return (day: day, key: key, local: local, existing: existing, outcome: outcome)
            }
            let downloads = batch.filter { $0.outcome == nil }.map(\.day)
            if !downloads.isEmpty, loader == nil { loader = try makeLoader() }
            let answers: [Result<Data, Error>]
            if let loader {
                let prefix = ["sales-bytes", account.id] + sourceKey + [vendor]
                answers = await ReportJobs.fetchBatch(downloads) { day in
                    guard incremental else { return try await loader(day) }
                    let key = JSONText.array((prefix + [day]).map(JSONText.string)).sha256
                    return try await sharedBytes.load(key: key) { try await loader(day) }
                }
            } else { answers = [] }
            var fetched = answers.makeIterator()
            for (index, plan) in batch.enumerated() {
                try context()
                if let outcome = plan.outcome {
                    switch outcome {
                    case .withApp: if let existing = plan.existing { reused.append(existing) }
                    case .noSales: result.noSalesDays.append(plan.day)
                    case .noApp: result.noAppRowsDays.append(plan.day)
                    case .unavailable: result.unavailableDays.append(plan.day)
                    }
                } else {
                    guard let answer = fetched.next() else { throw ReportJobFailure.status }
                    let day = plan.day
                    var bytes: Data?, temporaryFailure = false
                    do { bytes = try answer.get() }
                    catch SalesByteAnswer.noSales { result.noSalesDays.append(day) }
                    catch SalesByteAnswer.unavailable { result.unavailableDays.append(day) }
                    catch AppStoreConnectClient.DailySalesAnswer.noSales {
                        // Apple can return this message before a recent report is delivered. Check those dates again.
                        if SalesCalendar.awaitsPublication(day, now: now) { result.unavailableDays.append(day) }
                        else { result.noSalesDays.append(day) }
                    }
                    catch AppStoreConnectClient.Failure.status(404) { result.unavailableDays.append(day) }
                    catch let error where (error as? URLError)?.code != .cancelled && failures < 5 &&
                        ["SB-REPORT-NETWORK", "SB-REPORT-SERVICE"].contains(SalesDownloadJob.failureCode(error)) {
                        failures += 1; lastFailure = error; result.unavailableDays.append(day); result.failedDays.append(day); temporaryFailure = true
                    }
                    if let bytes {
                        if let record = try SalesReports.parseDay(bytes, appId: appId, accountId: account.id, day: day, importedAt: importedAt, appSku: appSku, scope: scope) {
                            if record.noSales == true { result.noSalesDays.append(day) }
                            else { totalBytes += record.json.data.count; guard totalBytes <= 8_000_000 else { throw SalesFailure.size }; records.append(record) }
                        } else { result.noAppRowsDays.append(day) }
                    }
                    if !temporaryFailure {
                        let outcome: SyncReceipt.Outcome = result.unavailableDays.contains(day) ? .unavailable : result.noSalesDays.contains(day) ? .noSales : result.noAppRowsDays.contains(day) ? .noApp : .withApp
                        fresh.append((day, SyncReceipt(key: plan.key, remote: bytes.map(SyncReceipt.bytesFingerprint) ?? JSONText.null.sha256, local: plan.local, checkedAt: CustomerReview.isoString(now), outcome: outcome)))
                    }
                }
                try progress(.downloading, offset + index + 1, records.count + reused.count, result.noAppRowsDays.count, result.unavailableDays.count, result.noSalesDays.count)
            }
        }
        if let lastFailure, records.isEmpty, reused.isEmpty, result.noSalesDays.isEmpty, result.noAppRowsDays.isEmpty { throw lastFailure }
        result.unavailableDays.sort(); result.noAppRowsDays.sort(); result.noSalesDays.sort(); result.failedDays.sort()
        let quiet = result.noSalesDays.map { SalesRecord.noSalesDay(accountId: account.id, appId: appId, day: $0, importedAt: importedAt) }, saving = records + quiet
        var committed = history, changes = SalesReports.Changes()
        func remember() {
            let entries = fresh.compactMap { entry -> SyncReceipt? in
                let saved = savedFor(entry.day, in: committed), incoming = savedFor(entry.day, in: saving)
                // A retained richer record or saved sales cannot establish a newly downloaded no-sales answer.
                if let incoming, saved.map({ content($0) }) != content(incoming) { return nil }
                return entry.receipt.binding(local: fingerprint(saved))
            }
            self.rememberSyncReceipts(account: account, appId: appId, entries: entries)
        }
        let months = Set(days.map { String($0.prefix(7)) })
        guard !saving.isEmpty else {
            if reused.isEmpty && result.noAppRowsDays.isEmpty {
                remember()
                guard !result.unavailableDays.isEmpty,
                      result.unavailableDays.allSatisfy({ SalesCalendar.awaitsPublication($0, now: now) }) else { throw SalesFailure.unavailable }
                try storeAccess { store in
                    try store.transaction { _ in try context(); return try completion(result, store) }
                }
                return result
            }
            try context()
            try storeAccess { store in
                let name = "sales-" + JSONText.string("\(account.id)\u{0}\(appId)").rawSHA256.prefix(32)
                try FileMutex.withLock(store.directory.appendingPathComponent("\(name).mutex")) {
                    committed = try self.salesFileRecords(account: account, appId: appId)
                    for record in reused { guard fingerprint(savedFor(record.beginDate, in: committed)) == fingerprint(record) else { throw PartitionedReports.Failure.stale } }
                    result.changes.unchanged = reused.count
                    try store.transaction { _ in try context(); return try completion(result, store) }
                }
            }
            remember(); return result
        }
        try context(); try progress(.saving, days.count, records.count + reused.count, result.noAppRowsDays.count, result.unavailableDays.count, result.noSalesDays.count)
        let downloaded = result
        try storeAccess { store in
            try PartitionedReports.replaceAll(SalesRecord.self, family: "sales", legacyKey: "reports", accountId: account.id, appId: appId, store: store,
                stateDirectory: store.directory, onlyBuckets: months, bucketOf: { String($0.beginDate.prefix(7)) }, encode: \.json,
                validate: context, additionalWrites: {
                    try context(); var completed = downloaded; completed.changes = changes; completed.changes.unchanged += reused.count
                    return try completion(completed, store)
                }) { previous, _ in
                    try context(); try SalesFileFormats.validate(previous ?? [], accountId: account.id, appId: appId)
                    for record in reused { guard fingerprint(savedFor(record.beginDate, in: previous ?? [])) == fingerprint(record) else { throw PartitionedReports.Failure.stale } }
                    let merged = try SalesReports.merge(previous ?? [], saving)
                    try SalesFileFormats.validate(merged.records, accountId: account.id, appId: appId); changes = merged.changes; committed = merged.records
                    return (merged.records, nil)
                }
        }
        result.changes = changes; result.changes.unchanged += reused.count; remember(); return result
    }

    /// The days a sync downloads: the person's chosen reach on the first sync, then back to the oldest gap after saved reports.
    public func salesSyncDays(accountId: String, appId: String, now: Date = Date()) throws -> [String] {
        let reach = try periodPreferences().syncReach
        let end = SalesReports.latestCompletedDay(now: now)
        let saved = SyncFreshness.savedSalesDays(try sales(accountId: accountId, appId: appId).map { ($0.beginDate, $0.endDate) }, end: end)
        return SalesReports.days(ending: end, count: SyncFreshness.catchUpDays(saved: saved, end: end, first: reach, maximum: max(7, reach)))
    }

    /// The Reporter client for an account's saved Reporter connection, with its token from the shared Keychain item.
    public func reporterClient(accountId: String) throws -> ReporterClient? {
        return try FileMutex.withLock(reportingMutex(accountId: accountId)) {
            guard let reporter = try salesConnection(accountId: accountId)?.reporter else { return nil }
            guard let token = try vaultEntry("reporter:\(reporter.credentialId)") else { throw SalesFailure.noConnection }
            return try ReporterClient(token: token, selection: ReporterClient.Selection(accountId: accountId, accountNumber: reporter.accountNumber, vendorNumber: reporter.vendorNumber, credentialId: reporter.credentialId), accessCheck: sessionRequestCheck())
        }
    }
}
