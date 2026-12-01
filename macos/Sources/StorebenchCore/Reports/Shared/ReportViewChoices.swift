import Foundation

extension WorkspaceSession {
    public func reportViewChoices(_ key: String) throws -> Data? {
        guard CollectionViewPreferences.validKey(key) else { throw PeriodFailure.invalid }
        return try storeAccess { store in
            guard let payload = try store.document(namespace: "report_view_choices", key: key)?.payload else { return nil }
            _ = try Self.reportChoiceFields(payload)
            return payload
        }
    }

    /// Merge the fields the user changed while preserving choices made in other windows.
    public func saveReportViewChoices(_ key: String, previous: Data, value: Data) throws {
        guard CollectionViewPreferences.validKey(key) else { throw PeriodFailure.invalid }
        let before = try Self.reportChoiceFields(previous), after = try Self.reportChoiceFields(value)
        let changed = Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }
        guard !changed.isEmpty else { return }
        try storeAccess { store in
            try FileMutex.withLock(store.directory.appendingPathComponent("report_view_choices.mutex")) {
                try store.transaction { read in
                    let existing = try read("report_view_choices", key).map { try Self.reportChoiceFields($0.payload) }
                    var next = existing ?? before
                    for field in changed { next[field] = after[field] }
                    if let existing, next == existing { return [] }
                    let payload = JSONText.object(next.sorted { $0.key < $1.key }).data
                    _ = try Self.reportChoiceFields(payload)
                    return [.put(namespace: "report_view_choices", key: key, json: payload)]
                }
            }
        }
    }

    private static func reportChoiceFields(_ data: Data) throws -> [String: JSONText] {
        guard data.count <= 16_384, case .object(let fields) = try JSONText.parse(data), fields.count <= 40,
              Set(fields.map { $0.0 }).count == fields.count else { throw PeriodFailure.invalid }
        return Dictionary(uniqueKeysWithValues: fields)
    }
}
