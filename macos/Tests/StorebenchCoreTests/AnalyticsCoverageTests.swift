import Foundation
import Testing
@testable import StorebenchCore

/// Which activity days a saved Analytics selection covers. Everything here is synthetic.
struct AnalyticsCoverageTests {
    init() throws { _ = try TestIsolation.require() }

    @Test func coverageCountsSavedActivityDaysInsideTheChosenRange() throws {
        func period(_ date: String) -> AnalyticsPeriod {
            AnalyticsPeriod(key: "downloads:standard:DAILY:\(date)", kind: "downloads", level: "standard", granularity: "DAILY", processingDate: date, date: date, endDate: date, facts: [])
        }
        let saved = ["2026-03-03", "2026-03-04", "2026-03-06"].map(period)
        #expect(AnalyticsPresentation.coverage(saved) == .init(from: "2026-03-03", to: "2026-03-06", savedDays: 3, requestedDays: 4))
        let range = try PeriodDateRange(from: "2026-03-01", to: "2026-03-05")
        let chosen = try #require(AnalyticsPresentation.coverage(saved, range: range))
        #expect(chosen == .init(from: "2026-03-01", to: "2026-03-05", savedDays: 2, requestedDays: 5) && !chosen.complete)
        #expect(AnalyticsPresentation.coverage([]) == nil)
    }

    @Test func completedProcessingDatesCanStillHaveIncompleteActivityDays() throws {
        let selection = try AnalyticsDownloadSelection(kind: "downloads", endDate: "2026-03-06", days: 5, today: "2026-03-06")
        let range = try #require(AnalyticsDailyCoverage.range(endingAt: selection.endDate, days: selection.days))
        #expect(range.from == "2026-03-01" && range.to == "2026-03-05")
        func report(_ date: String, _ processingDate: String, level: String = "standard") -> AnalyticsDailyCoverage.ReportDay {
            .init(kind: "downloads", level: level, granularity: "DAILY", date: date, processingDate: processingDate)
        }
        let reports = [report("2026-03-01", "2026-03-02"), report("2026-03-01", "2026-03-03"),
                       report("2026-03-02", "2026-03-04"), report("2026-03-04", "2026-03-05"),
                       report("2026-03-03", "2026-03-05", level: "detailed")]
        let coverage = AnalyticsDailyCoverage(range: range, reports: reports, kind: "downloads", level: "standard", today: "2026-03-06")
        #expect(coverage.saved == 3 && coverage.preliminary == 1 && coverage.pending == 1 && coverage.missing == 1)
        let now = try #require(PeriodDates.date("2026-03-06"))
        var job = AnalyticsDownloadJob(id: "00000000-0000-4000-8000-000000000120", selection: selection, now: now)
        job.state = .complete
        job.total = 5; job.completed = 5
        job.result = AnalyticsSyncResult(instances: 5, activityCoverage: coverage)
        let saved = try AnalyticsDownloadJob(json: job.json)
        #expect(saved.result?.activityCoverage == coverage)
        let item = AppSync.analyticsItem(try #require(saved.result), checkedAt: saved.updatedAt, days: 5)
        #expect(item.state == .partial && item.detail.contains("3 of 5 activity days saved"))
    }
}
