import AppKit
import StorebenchCore
import SwiftUI
import UniformTypeIdentifiers

struct SalesAnalysisView: View {
    let reports: [SalesPresentation.Period], range: SalesPresentation.Range, money: ReportMoney.Context?, moneyState: String
    let openSection: ((String) -> Void)?
    let readAt: Date, openReports: (() -> Void)?
    var filters: AnyView? = nil
    var actions: AnyView? = nil
    var resetDates: (() -> Void)? = nil
    @State private var query = ""
    @State private var order = "default"
    @State private var countryFilter = "all"
    @State private var measure = "auto"
    @State private var indexed = false
    @State private var style = SavedTimeSeries.Style.line.rawValue
    @State private var page = 1
    @State private var pageSize = 20
    @State private var minimum = "30"
    @State private var countryMinimum = "20"
    @State private var share = "40"
    @State private var exportStatus = ""
    @State private var saving = false
    @State private var restored: Choices?
    private struct Choices: Codable, Equatable {
        var query, order, countryFilter, measure, style, minimum, countryMinimum, share: String
        var page, pageSize: Int
        var indexed: Bool
    }
    private var choices: Choices {
        Choices(query: query, order: order, countryFilter: countryFilter, measure: measure, style: style, minimum: minimum,
                countryMinimum: countryMinimum, share: share, page: page, pageSize: pageSize, indexed: indexed)
    }
    private func resetPage() { if restored != choices { restored = nil; page = 1 } }
    private var criteria: SalesPresentation.Criteria? { try? .init(purchases: minimum, country: countryMinimum, share: share) }
    private var context: ReportMoney.Context { money ?? .init(currency: "USD") }
    private struct Input: Equatable, Sendable { let reports: [SalesPresentation.Period], range: SalesPresentation.Range, criteria: SalesPresentation.Criteria }
    private struct Prepared: Sendable { let input: Input, selected: SalesPresentation.Selection?, previous: SalesPresentation.Selection? }
    @State private var prepared: Prepared?
    @Environment(\.navigationPresentation) private var presentation
    /// The last figures prepared in this window, reused at once when the saved reports and choices are the same.
    private var preparedKey: String { "sales-analysis/prepared" + (presentation?.scope ?? "") }
    private var input: Input { Input(reports: reports, range: range, criteria: criteria ?? .defaults) }
    private var previous: SalesPresentation.Selection? { prepared?.input == input ? prepared?.previous : nil }

    var body: some View {
        content.task(id: input) {
            let expected = input
            if let saved = presentation?.rememberedRead(preparedKey, as: Prepared.self), saved.input == expected { prepared = saved; return }
            let worker = Task.detached(priority: .userInitiated) {
                guard !Task.isCancelled else { return nil as Prepared? }
                let selected = try? SalesPresentation.select(expected.reports, range: expected.range, criteria: expected.criteria)
                let previous = expected.range.previous.flatMap { try? SalesPresentation.select(expected.reports, range: $0) }
                return Prepared(input: expected, selected: selected, previous: previous)
            }
            let next = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, input == expected else { return }; prepared = next
            if let next { presentation?.rememberRead(next, preparedKey) }
        }
        .reportChoices("sales-analysis", Binding(get: { choices }, set: { value in
            query = value.query; order = value.order; countryFilter = value.countryFilter; measure = value.measure; style = value.style
            indexed = value.indexed; minimum = value.minimum; countryMinimum = value.countryMinimum; share = value.share
            page = max(1, value.page); pageSize = CollectionPresentation<Int>.pageSizes.contains(value.pageSize) ? value.pageSize : 20; restored = choices
        }))
    }
    @ViewBuilder private var content: some View {
        if let prepared, prepared.input.reports == reports, let selected = prepared.selected {
            VStack(alignment: .leading, spacing: StorebenchTheme.gap) {
                StorebenchFeedback(text: prepared.input == input ? "" : "Updating analysis… Figures below still use the previous selection.", height: 26)
                if selected.analysis.coverage != nil {
                    summary(selected)
                    countryCard(selected)
                    trend(selected.analysis)
                    moneyCard(selected)
                    OriginalReportChart(source: .sales(selected.analysis.coverage?.periods ?? []), displayCurrency: money?.currency)
                    comparison(selected)
                    coverage(selected)
                    suggestions(selected.analysis)
                } else { Card(title: "No complete reports in this range", subtitle: "Aggregate reports cannot be divided into daily figures. Choose a whole saved period or download missing days.", actions: actions) { filters } }
            }
            .onChange(of: query) { resetPage() }
            .onChange(of: order) { resetPage() }
            .onChange(of: countryFilter) { resetPage() }
            .onChange(of: pageSize) { resetPage() }
            .onChange(of: range) { restored = nil; page = 1; exportStatus = "" }
            .trackUnsavedChanges(false, busy: saving)
        } else if prepared?.input != input {
            Self.placeholder(filters: filters, actions: actions)
        } else { Card(title: "Sales Summary", subtitle: "Saved sales figures could not be analyzed. Choose another range or read the original reports again.", actions: actions) { filters } }
    }
    static let summarySubtitle = "App purchases in the selected saved reports, before refunds. In-app products are shown separately."
    static func placeholder(filters: AnyView?, actions: AnyView?) -> some View {
        VStack(alignment: .leading, spacing: StorebenchTheme.gap) {
            StorebenchFeedback(text: "", height: 26)
            Card(title: "Sales Summary", subtitle: summarySubtitle, actions: actions) {
                filters
                StorebenchLoadState(state: .loading("Preparing the selected saved reports…")) { EmptyView() } placeholder: {
                    StorebenchCardSection(title: "Saved Purchase Totals", description: "Placeholder dates through placeholder dates · reporting days covered. Missing days remain unknown.") {
                        StorebenchMetricGrid { ForEach(0..<4, id: \.self) { _ in Fact(title: "Saved Total", value: "0") } }
                    }
                }
            }
            StorebenchPlaceholderCard(rows: 8)
        }
    }
    private func coverage(_ selected: SalesPresentation.Selection) -> some View {
        Card(title: "Reporting Coverage", subtitle: "\(selected.coveredDays) of \(selected.requestedDays) days covered · \(selected.analysis.coverage?.periods.count ?? 0) saved periods · Pacific reporting dates", help: "report-availability") {
            if selected.complete { Text("The requested range has complete saved coverage.").foregroundStyle(StorebenchTheme.muted) }
            else {
                Text("Missing days remain unknown. \(selected.crossingPeriods) reports cross a range boundary and are excluded.").foregroundStyle(StorebenchTheme.muted)
                SalesAvailabilityView(days: selected.missingDays, readAt: readAt, covered: selected.coveredDays, requested: selected.requestedDays, openReports: openReports)
                if !selected.missingDays.isEmpty {
                    DisclosureGroup("Missing reporting days\(selected.missingDays.count > 400 ? " · first 401" : "")") {
                        StorebenchTextSlot(text: selected.missingDays.joined(separator: ", "), height: 100, font: nil, color: nil)
                    }
                }
            }
        }
    }
    private func summary(_ selected: SalesPresentation.Selection) -> some View {
        Card(title: "Sales Summary", subtitle: Self.summarySubtitle, actions: actions) {
            filters
            StorebenchCardSection(title: "Saved Purchase Totals", description: "\(selected.range.beginDate) through \(selected.range.endDate) · \(selected.coveredDays) of \(selected.requestedDays) reporting days covered. Missing days remain unknown.") {
                StorebenchMetricGrid { totals(selected.analysis) }
            }
        }
    }
    @ViewBuilder private func totals(_ a: SalesPresentation.Analysis) -> some View {
        Fact(title: "Paid App Purchases", value: count(a.paid)); Fact(title: "Refunded Paid Units", value: count(a.refunds), info: "Units Apple reports as refunded in the selected Sales reports. A refund can concern an earlier purchase."); Fact(title: "Free App Downloads", value: count(a.free)); Fact(title: "Countries with Purchases", value: String(a.rows.filter { $0.paid > 0 }.count))
    }
    private func trend(_ analysis: SalesPresentation.Analysis) -> some View {
        let estimateKey = ReportCharts.salesEstimateKey
        let options = ReportCharts.salesMeasures.map { (key: $0.rawValue, title: ReportCharts.salesLabel($0)) } + (money == nil ? [] : [(key: estimateKey, title: "Estimated proceeds · \(context.currency)")])
        let chosen = ChartMeasures.chosen(measure, allowed: options.map(\.key), fallback: [ReportCharts.sales(analysis).measure.rawValue])
        let charts = chosen.compactMap { SalesPresentation.Measure(rawValue: $0) }.map { ReportCharts.sales(analysis, measure: $0) }
        let estimate = chosen.contains(estimateKey) ? ReportCharts.salesEstimate(analysis.coverage?.periods ?? [], context: context) : nil
        let reported = chosen.flatMap { key in key == estimateKey ? [estimate].compactMap { $0 } : charts.first { $0.measure.rawValue == key }?.series ?? [] }
        let onlyEstimate = estimate != nil && charts.isEmpty
        return Card(title: "Sales Over Time", subtitle: "One point per saved report period. Unknown detail values break the line and remain available for inspection.") {
            ChartMeasureToggles(options: options, selection: $measure, fallback: [ReportCharts.sales(analysis).measure.rawValue])
            ChartScalePicker(indexed: $indexed)
            Text("Free downloads, refunds and in-app purchases need Apple’s original report rows.").font(.sbCaption).foregroundStyle(StorebenchTheme.muted)
            if charts.count == 1, estimate == nil, !indexed { Text("\(charts[0].totalLabel): \(charts[0].total.map(AsoProgress.count) ?? "—")").font(.sbHeadline).frame(minHeight: 36, alignment: .topLeading) }
            if estimate != nil, !charts.isEmpty, !indexed {
                Text("Units and proceeds share one axis here. Choose Indexed to compare their shape.").font(.sbCaption).foregroundStyle(StorebenchTheme.muted)
            }
            SavedReportChart(series: indexed ? SavedTimeSeries.indexed(reported) : reported, format: { value in
                indexed ? AsoProgress.count(value.rounded()) : onlyEstimate ? ReportMoney.label(String(format: "%.*f", locale: Locale(identifier: "en_US_POSIX"), ReportMoney.fractionDigits(context.currency), value), currency: context.currency) : AsoProgress.count(value)
            }, note: charts.compactMap(\.note).first, emptyText: chosen.isEmpty ? "Choose a measure to show in the chart." : "No saved reports in this range.", styleSelection: $style)
            Text(analysis.comparable ? "The latest two periods are adjacent and have equal length." : "Trend suggestions require adjacent reports of equal length.").font(.sbCaption).foregroundStyle(StorebenchTheme.muted)
        }
    }

    private func moneyCard(_ selected: SalesPresentation.Selection) -> some View {
        let a = selected.analysis, total = ReportMoney.convert(a.proceeds, context: context)
        let complete = money != nil && selected.complete && a.moneyComplete && a.productsComplete && total.complete
        return Card(title: "Sales Proceeds and In-App Purchases", subtitle: "Proceeds cover app purchases and verified in-app products, including subscriptions. The estimate uses Storebench reference exchange rates.") {
            StorebenchMetricGrid(maximumColumns: 2) {
                Fact(title: "In-app purchases", value: count(a.inAppPurchases)); Fact(title: "In-app refunded units", value: count(a.inAppRefunds), info: "In-app purchase units Apple reports as refunded. A refund can concern an earlier purchase or renewal.")
            }
            Fact(title: "Estimated proceeds · \(context.currency)\(complete ? "" : " · Partial")", value: money == nil ? "—" : ReportMoney.label(total.amount, currency: context.currency), info: "Reported proceeds converted to your display currency with dated reference rates. An estimate, not a payout.")
            let unverified = (a.coverage?.periods ?? []).filter { !$0.moneyComplete || !$0.productsComplete }
            if !selected.complete || !unverified.isEmpty || !total.missing.isEmpty {
                let dates = unverified.prefix(4).map { $0.beginDate == $0.endDate ? $0.beginDate : "\($0.beginDate) – \($0.endDate)" }.joined(separator: ", ")
                Text([!selected.complete ? "\(selected.coveredDays) of \(selected.requestedDays) days covered." : nil,
                      !unverified.isEmpty ? "Incomplete report details for \(dates)\(unverified.count > 4 ? " and \(unverified.count - 4) more periods" : "")." : nil,
                      !total.missing.isEmpty ? "Missing rates: \(total.missing.joined(separator: ", "))." : nil].compactMap { $0 }.joined(separator: " "))
                    .foregroundStyle(StorebenchTheme.muted)
            }
            if !unverified.isEmpty, let openReports { StorebenchActionGroup { Button("Verify Reports…") { openReports() } } }
            Text(SalesPresentation.proceedsText(a.proceeds, complete: selected.moneyComplete)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Text(moneyState.isEmpty ? "Rate dates: \(total.dates.isEmpty ? "same-currency amounts or no converted rates" : total.dates.joined(separator: ", "))" : moneyState).font(.sbCaption).foregroundStyle(StorebenchTheme.muted).frame(minHeight: 32, alignment: .topLeading)
        }
    }
    private func comparison(_ selected: SalesPresentation.Selection) -> some View {
        Card(title: "Previous Period", subtitle: previous.map { "\($0.range.beginDate) through \($0.range.endDate). Percentages require complete coverage in both ranges." } ?? "A preceding date range is unavailable.") {
            if let previous {
                // Without any saved report in the previous range its figures are unknown, not zero.
                let saved = previous.coveredDays > 0
                if !saved { Text("No reports are saved for the previous period, so its figures are unknown.").foregroundStyle(StorebenchTheme.muted).fixedSize(horizontal: false, vertical: true) }
                comparisonRow("Paid purchases", String(selected.analysis.paid), saved ? String(previous.analysis.paid) : nil, selected.complete && previous.complete)
                comparisonRow("Refunded paid units", selected.analysis.refunds.map(String.init), saved ? previous.analysis.refunds.map(String.init) : nil, selected.complete && previous.complete)
                comparisonRow("Free downloads", selected.analysis.free.map(String.init), saved ? previous.analysis.free.map(String.init) : nil, selected.complete && previous.complete)
                let currentMoney = ReportMoney.convert(selected.analysis.proceeds, context: context), beforeMoney = ReportMoney.convert(previous.analysis.proceeds, context: context)
                comparisonRow("Estimated proceeds · \(context.currency)", money == nil ? nil : currentMoney.amount, money == nil || !saved ? nil : beforeMoney.amount,
                              money != nil && selected.complete && previous.complete && selected.analysis.moneyComplete && previous.analysis.moneyComplete && selected.analysis.productsComplete && previous.analysis.productsComplete && currentMoney.complete && beforeMoney.complete)
            }
        }
    }
    private func comparisonRow(_ label: String, _ current: String?, _ previous: String?, _ complete: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) { Text(label).font(.sbHeadline); Text("Current: \(current ?? "—") · Previous: \(previous ?? "—")").textSelection(.enabled); Text(complete ? SalesPresentation.change(current, previous: previous) : "Unavailable · incomplete reporting coverage or details").font(.sbCaption).foregroundStyle(StorebenchTheme.muted) }.padding(.vertical, 4)
    }
    private func suggestions(_ analysis: SalesPresentation.Analysis) -> some View {
        Card(title: "Sales Observations", subtitle: "Informational criteria do not establish a cause or trigger price changes or publishing.", help: "sales") {
            StorebenchMetricGrid(maximumColumns: 3, minimumWidth: 190) { StorebenchTextField("Minimum Purchases", text: $minimum); StorebenchTextField("Minimum Country Purchases", text: $countryMinimum); StorebenchTextField("Minimum Share %", text: $share) }
            if criteria == nil { Text(SalesPresentationFailure.criteria.message).foregroundStyle(StorebenchTheme.muted) }
            else {
                ForEach(analysis.insights) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.title).font(.sbHeadline); Text(item.evidence).fixedSize(horizontal: false, vertical: true); Text(item.suggestion).foregroundStyle(StorebenchTheme.muted).fixedSize(horizontal: false, vertical: true)
                        if let section = item.section, let openSection { StorebenchActionGroup { Button(section == "pricing" ? "Open Pricing" : "Open Localizations") { openSection(section) } } }
                    }.padding(.vertical, 6)
                }
                if analysis.insights.isEmpty { Text("No observations meet these criteria.").foregroundStyle(StorebenchTheme.muted) }
            }
        }
    }
    private func countryCard(_ selected: SalesPresentation.Selection) -> some View {
        let fields = order.components(separatedBy: ":"), rows = SalesPresentation.countries(selected.analysis, context: context, query: query, sort: SalesPresentation.Sort(rawValue: fields[0]), descending: fields.last == "desc").filter { row in
            switch countryFilter {
            case "paid": return row.paid > 0
            case "proceeds": return !row.proceeds.isEmpty
            case "refunds": return row.refunds > 0
            default: return true
            }
        }
        let pages = max(1, (rows.count + pageSize - 1) / pageSize), current = min(page, pages)
        return Card(title: "Country Sales", subtitle: "\(selected.range.beginDate) through \(selected.range.endDate) · Pacific Time · \(selected.coveredDays) of \(selected.requestedDays) days covered") {
            StorebenchReportTableControls(query: $query, order: $order, pageSize: $pageSize,
                options: [("default", "Purchase leaders")] + SalesPresentation.Sort.allCases.map { ($0.rawValue, $0.rawValue.capitalized) }, searchTitle: "Find country sales",
                filter: $countryFilter, filters: [("all", "All Reported Countries"), ("paid", "With Paid App Purchases"), ("proceeds", "With Reported Proceeds"), ("refunds", "With Refunded App Units")])
            StorebenchTableFrame {
                StorebenchResizableTableViewport(key: "country-sales", minimum: [180, 120, 90, 120, 195, 195], weights: [], height: DataTablePresentation.headerHeight + Double(min(pageSize, max(0, rows.count - (current - 1) * pageSize))) * ComponentLayout.tableRowHeight(lines: 3)) { columns, resize in
                    VStack(alignment: .leading, spacing: 0) {
                        StorebenchTableHeader(columns: zip(["Country", "Paid purchases", "Share", "Refunded units", "Reported proceeds", "Estimate · \(context.currency)"], columns).map { ($0.0, CGFloat($0.1)) }, resize: resize)
                        ForEach(Array(rows.dropFirst((current - 1) * pageSize).prefix(pageSize).enumerated()), id: \.element.id) { index, row in
                            let conversion = ReportMoney.convert(row.proceeds, context: context)
                            StorebenchTableRow(index: index) {
                                StorebenchTableCell(text: "\(row.name)\n\(row.code)", width: columns[0], title: "Country")
                                StorebenchTableCell(text: count(row.paid), width: columns[1], title: "Paid purchases")
                                StorebenchTableCell(text: SalesPresentation.shareLabel(row.paid, total: selected.analysis.paid), width: columns[2], title: "Share")
                                StorebenchTableCell(text: selected.analysis.refunds == nil ? "—" : count(row.refunds), width: columns[3], title: "Refunded units")
                                StorebenchTableCell(text: SalesPresentation.proceedsText(row.proceeds, complete: selected.moneyComplete), width: columns[4], title: "Reported proceeds", summary: row.proceeds.isEmpty ? "—" : nil)
                                StorebenchTableCell(text: SalesPresentation.estimateText(conversion, context: context, complete: conversion.complete, available: money != nil), width: columns[5], title: "Reference estimate")
                            }
                        }
                    }.frame(width: columns.reduce(0, +), alignment: .leading)
                }
            }
            if rows.isEmpty { Text("No countries match these filters.").foregroundStyle(StorebenchTheme.muted) }
            if !selected.moneyComplete { Text("Amounts reflect the verified rows in this range. Some report details are incomplete.").foregroundStyle(StorebenchTheme.muted) }
            StorebenchPagination(page: current, count: pages) { page = $0 }
            StorebenchFormFooter {
                Button("Reset Filters") { query = ""; order = "default"; countryFilter = "all"; page = 1; pageSize = 20; resetDates?() }
                if criteria != nil && money != nil { Button("Export Analysis CSV…") { if !saving, prepared?.input == input { export(selected) } }.storebenchWorking(saving || prepared?.input != input).help("Export all countries in the selected date range.") }
            }
            StorebenchFeedback(text: exportStatus, height: 34)
        }
    }
    private func count(_ value: Int?) -> String { value.map { $0.formatted(.number.locale(Locale(identifier: "en_US"))) } ?? "—" }
    private func export(_ selection: SalesPresentation.Selection) {
        guard !saving, let money else { return }; saving = true; defer { saving = false }
        let panel = NSSavePanel(); panel.allowedContentTypes = [.commaSeparatedText]; panel.nameFieldStringValue = "sales-analysis.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do { try SalesPresentation.writeAnalysisCSV(selection, context: money, to: url); exportStatus = "Analysis CSV exported. Source reports and Apple data were unchanged." }
        catch { exportStatus = "Analysis CSV could not be exported." }
    }
}
