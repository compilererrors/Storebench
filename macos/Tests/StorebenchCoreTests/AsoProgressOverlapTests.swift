import Foundation
import Testing
@testable import StorebenchCore

@Suite struct AsoProgressOverlapTests {
    init() throws { _ = try TestIsolation.require() }

    func row(_ id: String, _ date: String, field: String = "keywords", locale: String = "en-US", baseline: Bool = false, dateKnown: Bool = true) -> AsoProgressRow {
        let change = AsoFieldChange(key: "version:IOS:\(locale):\(field)", section: "version", field: field, locale: locale, kind: .list, added: ["synthetic"], removed: [], segments: [])
        return AsoProgressRow(id: id, at: date + "T08:00:00.000Z", date: date, version: id, platform: "iOS", previousVersion: nil, isUpdate: false, dateKnown: dateKnown, baseline: baseline, changes: baseline ? [] : [change])
    }

    @Test func changesOnEitherSideOfTheWindowAreMixedInWhateverTheViewFilters() {
        let first = row("1.0", "2026-03-01", baseline: true), older = row("1.1", "2026-03-04", field: "subtitle", locale: "sv"), current = row("1.2", "2026-03-10")
        let newer = row("1.3", "2026-03-17"), later = row("1.4", "2026-03-30"), unknown = row("1.5", "2026-03-12", dateKnown: false)
        let all = [first, older, current, newer, later, unknown]
        // Six days before and seven days after are inside a seven-day window; the baseline and an undated change are not.
        #expect(AsoProgress.overlapping(current, among: all, days: 7).map(\.id) == ["1.1", "1.3"])
        #expect(AsoProgress.overlapping(current, among: all, days: 5).isEmpty)
        // A Keywords-only view hides the subtitle change, but it still moves the same measures.
        let shown = AsoProgress.filteredRows(all, locale: "en-US", fields: ["keywords"])
        #expect(AsoProgress.changedRows(shown, range: nil).contains { $0.id == "1.1" } == false)
        #expect(AsoProgress.overlapping(current, among: all, days: 7).contains { $0.id == "1.1" })
        #expect(AsoProgress.overlapping(unknown, among: all, days: 7).isEmpty)
    }

    @Test func searchMeasuresCountAppleSearchRowsWhateverTheirCapitalization() {
        func period(_ date: String, _ source: String) -> AnalyticsPeriod {
            AnalyticsPeriod(key: "engagement:standard:DAILY:\(date)", kind: "engagement", level: "standard", granularity: "DAILY", processingDate: date, date: date, endDate: date,
                            facts: [.init(territory: "SWE", source: source, device: "iPhone", metric: "impressions", count: 12),
                                    .init(territory: "SWE", source: "App Store Browse", device: "iPhone", metric: "impressions", count: 5)])
        }
        let points = AsoProgress.points("searchImpressions", analytics: [period("2026-03-01", "App Store Search"), period("2026-03-02", "App Store search")], sales: [])
        #expect(points == [AsoPoint(date: "2026-03-01", value: 12), AsoPoint(date: "2026-03-02", value: 12)])
        #expect(AsoProgress.points("impressions", analytics: [period("2026-03-01", "App Store Search")], sales: []) == [AsoPoint(date: "2026-03-01", value: 17)])
    }

    @Test func missingMeasureRowsStayUnknownAndExplicitZeroSurvives() {
        func report(_ date: String, source: String, metric: String) -> AnalyticsPeriod {
            .init(key: "engagement:standard:DAILY:\(date)", kind: "engagement", level: "standard", granularity: "DAILY",
                  processingDate: date, date: date, endDate: date,
                  facts: [.init(territory: "SWE", source: source, device: "iPhone", metric: metric, count: 0)])
        }
        let analytics = [report("2026-03-01", source: "App Store Search", metric: "views"),
                         report("2026-03-02", source: "App Store Browse", metric: "impressions"),
                         report("2026-03-03", source: "App Store Search", metric: "impressions")]
        let search = AsoProgress.points("searchImpressions", analytics: analytics, sales: [], reportedOnly: true)
        #expect(search == [.init(date: "2026-03-03", value: 0)])
        #expect(AsoProgress.points("impressions", analytics: analytics, sales: [], reportedOnly: true).map(\.date) == ["2026-03-02", "2026-03-03"])
    }

    @Test func previousPeriodUsesTheSameIndexAndKeepsItsDatesAndGaps() throws {
        let range = try PeriodDateRange(from: "2026-03-04", to: "2026-03-06")
        let values = [AsoPoint(date: "2026-03-01", value: 10), AsoPoint(date: "2026-03-03", value: 20),
                      AsoPoint(date: "2026-03-04", value: 20), AsoPoint(date: "2026-03-05", value: 40), AsoPoint(date: "2026-03-06", value: 60)]
        let keys = ["impressions", "views", "get", "first"]
        let plot = AsoProgress.presentation(baseRows: [], locale: "", fields: .all, range: range, notes: [], measures: keys,
                                            points: Dictionary(uniqueKeysWithValues: keys.map { ($0, values) }), granularity: .day,
                                            indexed: true, comparePrevious: true)
        #expect(plot.previousRange?.from == "2026-03-01" && plot.previousRange?.to == "2026-03-03")
        let layout = try #require(SavedTimeSeries.layout(plot.series))
        #expect(layout.series.count == 8)
        #expect(layout.slots[0].values == [50, 50, 50, 50, 25, 25, 25, 25])
        #expect(layout.slots[1].values[4] == nil)
        #expect(layout.series[4].points.first?.exactLabel == "10 · 2026-03-01")
        #expect(layout.runs[4].map(\.count) == [1, 1])
    }
}
