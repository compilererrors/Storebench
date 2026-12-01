import Foundation
import StorebenchCore
import SwiftUI

/// Original currency series are separate from dated conversion estimates and bank payouts.
struct OriginalReportChart: View {
    enum Source: Equatable, Sendable {
        case sales([SalesPresentation.Period]), financial([FinancialPresentation.Period])
        var financial: Bool { if case .financial = self { return true }; return false }
        var currencies: [String] {
            switch self {
            case .sales(let rows): return Array(Set(rows.flatMap { $0.rows.flatMap { $0.proceeds.map(\.currency) } })).sorted()
            case .financial(let rows): return Array(Set(rows.flatMap { $0.rows.flatMap { $0.proceeds.map(\.currency) } })).sorted()
            }
        }
    }
    let source: Source
    var displayCurrency: String? = nil
    @State private var metric = "paid"
    @State private var currencies = ""
    @State private var indexed = false
    @State private var style = SavedTimeSeries.Style.line.rawValue
    private struct Choices: Codable, Equatable { var metric, currencies, style: String; var indexed: Bool }
    private struct Input: Equatable, Sendable { let source: Source, metric: String, currencies: [String], indexed: Bool }
    private struct Prepared: Sendable { let input: Input, series: [SavedTimeSeries.Series]? }
    @State private var prepared: Prepared?
    private var defaultCurrencies: [String] {
        let available = source.currencies
        if let displayCurrency, available.contains(displayCurrency) { return [displayCurrency] }
        return Array(available.prefix(ChartMeasures.limit))
    }
    private var chosen: [String] { ChartMeasures.chosen(currencies, allowed: source.currencies, fallback: defaultCurrencies, maximum: source.currencies.count) }
    private var selectedMetric: String { source.financial ? metric : "proceeds" }
    /// The scale the chart actually draws: reported values whenever the scale choice is not shown.
    private var drawnIndexed: Bool { ChartMeasures.indexed(indexed, metric: selectedMetric, currencies: chosen.count) }
    private var input: Input { Input(source: source, metric: selectedMetric, currencies: chosen, indexed: drawnIndexed) }
    private func label(_ value: Double, input: Input, group: Int) -> String {
        if input.indexed { return AsoProgress.count(value.rounded()) }
        guard input.metric == "proceeds" else { return AsoProgress.count(value) }
        let series = Array(input.currencies.dropFirst(group).prefix(ChartMeasures.limit))
        let currency = series.count == 1 ? series.first : nil
        let amount = String(format: "%.*f", locale: Locale(identifier: "en_US_POSIX"), currency.map(ReportMoney.fractionDigits) ?? 2, value)
        return currency.map { ReportMoney.label(amount, currency: $0) } ?? amount
    }
    var body: some View {
        Card(title: source.financial ? "Financial Periods" : "Original Proceeds Over Time", subtitle: "Amounts use the original report currencies. Missing amounts remain unknown.") {
            if source.financial {
                StorebenchPicker("Measure", selection: $metric) {
                    SelectionOption("Paid units", value: "paid"); SelectionOption("Returned units", value: "returned")
                    SelectionOption("Net units", value: "net"); SelectionOption("Other net units", value: "other")
                    SelectionOption("Reported proceeds", value: "proceeds")
                }.storebenchFormColumn()
            }
            if selectedMetric == "proceeds", !source.currencies.isEmpty {
                StorebenchCardSection(title: "Original Report Currencies") {
                    ChartMeasureToggles(options: source.currencies.map { (key: $0, title: $0) }, selection: $currencies,
                                        fallback: defaultCurrencies, maximum: source.currencies.count)
                    if ChartMeasures.scaleOffered(metric: selectedMetric, currencies: source.currencies.count) {
                        ChartScalePicker(indexed: $indexed).storebenchWorking(chosen.count < 2)
                        Text("Each currency keeps its own units. Indexed compares their trends on a common scale.")
                            .font(.sbCaption).foregroundStyle(StorebenchTheme.muted)
                    }
                }
            }
            if selectedMetric == "proceeds", source.currencies.isEmpty {
                Text("No original currency amounts are available in this selection.").foregroundStyle(StorebenchTheme.muted)
            } else if selectedMetric == "proceeds", chosen.isEmpty {
                Text("Select a currency to show reported proceeds.").foregroundStyle(StorebenchTheme.muted)
                    .frame(maxWidth: .infinity, minHeight: 320, alignment: .topLeading)
            } else if let prepared, prepared.input == input, let series = prepared.series {
                if case .sales(let periods) = source, case let unverified = ReportCharts.unverifiedProceeds(periods), unverified > 0 {
                    Text("\(unverified) of \(periods.count) periods have incomplete proceeds or product coverage. The chart shows the known amounts and marks them Partial in the period details.")
                        .foregroundStyle(StorebenchTheme.muted).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(Array(stride(from: 0, to: series.count, by: ChartMeasures.limit)), id: \.self) { offset in
                    SavedReportChart(series: Array(series.dropFirst(offset).prefix(ChartMeasures.limit)),
                                     format: { label($0, input: prepared.input, group: offset) }, styleSelection: $style)
                }
            } else if prepared?.input != input {
                StorebenchLoadingStatus(message: "Preparing saved reports…", surface: false).frame(maxWidth: .infinity, minHeight: 320, alignment: .topLeading)
            } else {
                Text("Saved report intervals could not be validated. Read the original reports before continuing.").foregroundStyle(StorebenchTheme.muted)
            }
        }
        .reportChoices("original-report-chart", Binding(get: { Choices(metric: metric, currencies: currencies, style: style, indexed: indexed) }, set: {
            metric = $0.metric; currencies = $0.currencies; style = $0.style; indexed = $0.indexed
        }))
        .task(id: input) {
            let expected = input
            let worker = Task.detached(priority: .userInitiated) {
                guard !Task.isCancelled else { return nil as Prepared? }
                let reported: [SavedTimeSeries.Series]?
                switch expected.source {
                case .sales(let periods): reported = try? ReportCharts.salesProceeds(periods, currencies: expected.currencies)
                case .financial(let periods):
                    reported = expected.metric == "proceeds" ? try? expected.currencies.flatMap { try ReportCharts.financial(periods, metric: expected.metric, currency: $0) }
                        : try? ReportCharts.financial(periods, metric: expected.metric)
                }
                return Prepared(input: expected, series: expected.indexed ? reported.map(SavedTimeSeries.indexed) : reported)
            }
            let next = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, input == expected else { return }; prepared = next
        }
    }
}
