import StorebenchCore
import SwiftUI

struct SalesAvailabilityView: View {
    let days: [String], readAt: Date, covered: Int, requested: Int
    let openReports: (() -> Void)?
    private var scope: String { "These totals cover the \(covered) of \(requested) days that have a report." }
    var body: some View {
        if let guidance = try? SalesCalendar.guidance(days, now: readAt) {
            let recent = (guidance.waiting + guidance.late + guidance.missing).filter { SalesCalendar.awaitsPublication($0.date, now: readAt) }.sorted { $0.date < $1.date }
            let older = guidance.missing.filter { !SalesCalendar.awaitsPublication($0.date, now: readAt) }
            if !recent.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Awaiting Apple for \(SalesCalendar.label(recent))").font(.sbHeadline)
                    Text("Apple generally publishes by 8 a.m. Pacific Time the next day. Delivery can take longer. \(scope)")
                        .foregroundStyle(StorebenchTheme.muted).fixedSize(horizontal: false, vertical: true)
                }.padding(.vertical, 6)
            }
            if !older.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(older.count) older \(older.count == 1 ? "day has" : "days have") no downloaded report").font(.sbHeadline)
                    Text("Download \(SalesCalendar.label(older)) or run Sync. \(scope)").fixedSize(horizontal: false, vertical: true)
                    if let openReports { StorebenchActionGroup { Button("Download Reports") { openReports() } } }
                }.padding(.vertical, 6)
            }
        } else { Text("Reporting-clock guidance is unavailable. Missing reports remain unknown.").foregroundStyle(StorebenchTheme.muted) }
    }
}
