import Foundation

/// Downloaded instances are indexed by processing date. Coverage describes the activity dates
/// inside those instances, including the saved reports from earlier downloads.
public struct AnalyticsDailyCoverage: Equatable, Sendable {
    public let range: PeriodDateRange
    public let saved, preliminary, pending: Int
    public var requested: Int { PeriodDates.number(range.to)! - PeriodDates.number(range.from)! + 1 }
    public var missing: Int { requested - saved - pending }
    public var complete: Bool { saved == requested && preliminary == 0 }

    struct ReportDay: Decodable {
        let kind, level, granularity, date, processingDate: String
    }

    // The most recent activity expected from a daily instance is the preceding UTC day.
    static func range(endingAt processingEnd: String, days: Int) -> PeriodDateRange? {
        guard let end = PeriodDates.number(processingEnd) else { return nil }
        return try? PeriodDateRange(from: PeriodDates.text(end - days), to: PeriodDates.text(end - 1))
    }

    init(range: PeriodDateRange, reports: [ReportDay], kind: String, level: String, today: String) {
        let lastComplete = PeriodDates.number(today).map { $0 - 2 }
        var latest: [String: Int] = [:]
        for report in reports where report.kind == kind && report.level == level && report.granularity == "DAILY" && range.contains(report.date) {
            guard let processed = PeriodDates.number(report.processingDate) else { continue }
            latest[report.date] = max(latest[report.date] ?? processed, processed)
        }
        self.range = range
        saved = latest.count
        preliminary = latest.filter { date, processed in
            PeriodDates.number(date).map { processed < $0 + 2 } ?? true
        }.count
        let activityDays = PeriodDates.number(range.from)!...PeriodDates.number(range.to)!
        pending = activityDays.filter { day in lastComplete.map { day > $0 } == true && latest[PeriodDates.text(day)] == nil }.count
    }

    init(_ json: JSONText, range: PeriodDateRange) throws {
        func count(_ key: String) throws -> Int {
            guard case .number(let value)? = json[key], let count = Int(exactly: value), (0...365).contains(count) else {
                throw ReportJobFailure.status
            }
            return count
        }
        self.range = range
        saved = try count("saved")
        preliminary = try count("preliminary")
        pending = try count("pending")
        guard preliminary <= saved, saved + pending <= requested else { throw ReportJobFailure.status }
    }

    var json: JSONText {
        .object([("saved", .number(Double(saved))), ("preliminary", .number(Double(preliminary))), ("pending", .number(Double(pending)))])
    }

    public var label: String {
        var parts = ["\(saved) of \(requested) activity days saved (\(range.from) – \(range.to))"]
        if preliminary > 0 { parts.append("\(preliminary) preliminary") }
        if pending > 0 { parts.append("\(pending) awaiting Apple") }
        if missing > 0 { parts.append("\(missing) missing") }
        return parts.joined(separator: " · ")
    }
}
