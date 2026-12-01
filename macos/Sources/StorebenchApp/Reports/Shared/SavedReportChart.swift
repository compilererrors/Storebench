import Charts
import StorebenchCore
import SwiftUI

/// Shared read-only chart with report gaps and pointer, keyboard and accessible period inspection.
struct SavedReportChart: View {
    let series: [SavedTimeSeries.Series], markers: [SavedTimeSeries.Marker]
    private struct Input: Equatable, Sendable { let series: [SavedTimeSeries.Series], markers: [SavedTimeSeries.Marker] }
    private struct Prepared: Sendable { let input: Input, layout: SavedTimeSeries.Layout?, drawing: [[[SavedTimeSeries.Point]]] }
    @State private var prepared: Prepared?
    private var input: Input { Input(series: series, markers: markers) }
    let format: (Double) -> String, note: String?, emptyText: String
    private let styleSelection: Binding<String>?
    /// Marker colors by kind with their legend names, and what choosing a marker opens. The caller decides what kinds mean.
    let markerKinds: [(kind: String, title: String, color: Color)], onMarker: ((String) -> Void)?
    init(series: [SavedTimeSeries.Series], markers: [SavedTimeSeries.Marker] = [], format: @escaping (Double) -> String = AsoProgress.count, note: String? = nil, emptyText: String = "Choose at least one measure with saved reports. Missing reports are not zero activity.",
         markerKinds: [(kind: String, title: String, color: Color)] = [], onMarker: ((String) -> Void)? = nil, styleSelection: Binding<String>? = nil) {
        self.series = series; self.markers = markers; self.format = format; self.note = note; self.emptyText = emptyText; self.markerKinds = markerKinds; self.onMarker = onMarker
        self.styleSelection = styleSelection
    }
    private func color(_ marker: SavedTimeSeries.Marker) -> Color {
        markerKinds.first { $0.kind == marker.kind }?.color ?? (marker.active ? StorebenchTheme.ink : StorebenchTheme.muted)
    }
    private func dash(_ marker: SavedTimeSeries.Marker) -> [CGFloat] { marker.active ? [] : marker.kind == "note" ? [1, 3] : [4, 4] }
    /// A marker in the chosen period, shown as a command when it opens something.
    @ViewBuilder private func markerLine(_ marker: SavedTimeSeries.Marker, font: Font) -> some View {
        if let onMarker, let target = marker.target {
            StorebenchRecordLink(text: marker.label, help: "Show this in the list below") { onMarker(target) }
        } else { Text(marker.label).font(font) }
    }
    @State private var active: Int?
    /// One chart type for every chart, remembered on this Mac.
    @AppStorage("chart.style") private var styleName = SavedTimeSeries.Style.line.rawValue
    private var style: SavedTimeSeries.Style { SavedTimeSeries.Style(rawValue: chartStyle.wrappedValue) ?? .line }
    private var chartStyle: Binding<String> { styleSelection ?? $styleName }
    private func day(_ value: Double) -> Date { Date(timeIntervalSince1970: value * 86_400) }
    @FocusState private var focused: Bool
    private let colors: [Color] = (1...4).map { StorebenchTheme.color("chart-series-\($0)") }

    var body: some View {
        content.task(id: input) {
            let expected = input
            guard prepared?.input != expected else { return }
            let worker = Task.detached(priority: .userInitiated) {
                guard !Task.isCancelled else { return nil as Prepared? }
                let layout = SavedTimeSeries.layout(expected.series, markers: expected.markers)
                guard !Task.isCancelled else { return nil as Prepared? }
                return Prepared(input: expected, layout: layout, drawing: layout?.drawingRuns() ?? [])
            }
            let next = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, input == expected, let next else { return }
            let previous = prepared?.layout.flatMap { layout in active.flatMap { layout.slots.indices.contains($0) ? layout.slots[$0] : nil } }
            prepared = next
            active = next.layout?.slots.firstIndex { $0.start == previous?.start && $0.end == previous?.end }
        }
    }
    @ViewBuilder private var content: some View {
        if let prepared, let layout = prepared.layout {
            let selected = active.flatMap { layout.slots.isEmpty ? nil : layout.slots[min(max(0, $0), layout.slots.count - 1)] }
            let primary = layout.series.filter { $0.comparisonOf == nil }
            let hasComparisons = primary.count < layout.series.count
            // Bars keep every report period; lines and areas may thin a long series to its drawing envelope.
            let drawn = style == .bars ? layout.runs : prepared.drawing
            StorebenchChoicePicker(styleSelection == nil ? "Chart type" : "Chart Type", selection: chartStyle, options: SavedTimeSeries.Style.allCases.map { ($0.rawValue, $0.title) }).storebenchFormColumn()
            StorebenchMetricGrid(maximumColumns: 4, minimumWidth: 180) {
                ForEach(Array(primary.enumerated()), id: \.element.key) { index, item in
                    HStack(spacing: 7) { Circle().fill(colors[index]).frame(width: 8, height: 8).accessibilityHidden(true); Text(item.label).foregroundStyle(StorebenchTheme.ink) }.font(.sbCaption)
                }
            }
            if hasComparisons {
                Text("Dashed Lines · Previous Period").font(.sbCaption).foregroundStyle(StorebenchTheme.muted)
            }
            let shownKinds = markerKinds.filter { kind in layout.markers.contains { $0.kind == kind.kind } }
            if !shownKinds.isEmpty {
                StorebenchMetricGrid(maximumColumns: 4, minimumWidth: 180) {
                    ForEach(shownKinds, id: \.kind) { kind in
                        HStack(spacing: 7) { Rectangle().fill(kind.color).frame(width: 3, height: 12).accessibilityHidden(true); Text(kind.title).foregroundStyle(StorebenchTheme.ink) }.font(.sbCaption)
                    }
                }
            }
            Text("Report dates: \(PeriodDates.text(layout.startDay)) – \(PeriodDates.text(layout.endDay))").font(.sbCaption).foregroundStyle(StorebenchTheme.muted)
            GeometryReader { geometry in
                Chart {
                    ForEach(layout.gaps, id: \.start) { gap in
                        RectangleMark(xStart: .value("Missing from", PeriodDates.date(gap.start)!), xEnd: .value("Missing through", PeriodDates.date(gap.end)!.addingTimeInterval(86_400)))
                            .foregroundStyle(StorebenchTheme.color("chart-gap"))
                    }
                    ForEach(Array(layout.series.enumerated()), id: \.element.key) { index, item in
                        let seriesColor = colors[primary.firstIndex { $0.key == (item.comparisonOf ?? item.key) } ?? 0]
                        let comparison = item.comparisonOf != nil
                        ForEach(Array(drawn[index].enumerated()), id: \.offset) { runIndex, run in
                            ForEach(run, id: \.start) { point in
                                if !comparison && style == .bars {
                                    if let span = SavedTimeSeries.barSpan(point, index: index, count: primary.count) {
                                        BarMark(xStart: .value("Report period from", day(span.start)), xEnd: .value("Report period through", day(span.end)), y: .value("Value", point.value!))
                                            .foregroundStyle(seriesColor)
                                    }
                                } else {
                                    if !comparison && style == .area {
                                        AreaMark(x: .value("Report period", point.date), y: .value("Value", point.value!), series: .value("Run", "\(item.key):\(runIndex)"), stacking: .unstacked)
                                            .foregroundStyle(seriesColor.opacity(0.18))
                                    }
                                    LineMark(x: .value("Report period", point.date), y: .value("Value", point.value!), series: .value("Run", "\(item.key):\(runIndex)"))
                                        .foregroundStyle(seriesColor)
                                        .lineStyle(StrokeStyle(lineWidth: 2, dash: comparison ? [6, 4] : []))
                                    if !comparison && style == .line || run.count == 1 {
                                        PointMark(x: .value("Report period", point.date), y: .value("Value", point.value!))
                                            .foregroundStyle(seriesColor)
                                            .symbol(comparison ? .diamond : .circle).symbolSize(18)
                                    }
                                }
                            }
                        }
                    }
                    ForEach(Array(layout.markers.enumerated()), id: \.offset) { _, marker in
                        RuleMark(x: .value("Listing date", PeriodDates.date(marker.date)!))
                            .foregroundStyle(color(marker)).lineStyle(StrokeStyle(lineWidth: marker.active || marker.kind != nil ? 2 : 1, dash: dash(marker)))
                    }
                    if let selected {
                        RuleMark(x: .value("Selected period", Date(timeIntervalSince1970: selected.middle * 86_400)))
                            .foregroundStyle(StorebenchTheme.muted)
                    }
                }
                .chartXScale(domain: layout.domain)
                .chartYScale(domain: layout.scale.minimum...layout.scale.maximum)
                .chartXAxis { AxisMarks(values: .automatic(desiredCount: 6)) { value in
                    AxisGridLine(); AxisTick()
                    AxisValueLabel { if let date = value.as(Date.self) { Text(String(PeriodDates.text(date).dropFirst(5))).foregroundStyle(StorebenchTheme.muted) } }
                } }
                .chartYAxis { AxisMarks(values: layout.scale.ticks) { value in
                    AxisGridLine(); AxisTick(); AxisValueLabel { if let number = value.as(Double.self) { Text(format(number)).foregroundStyle(StorebenchTheme.muted) } }
                } }
                .chartOverlay { proxy in
                    GeometryReader { geometry in
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .storebenchPointer { location in
                                if let location { inspect(location.x, proxy: proxy, geometry: geometry, layout: layout) }
                                else if !focused { active = nil }
                            }
                            .gesture(DragGesture(minimumDistance: 0).onChanged { gesture in
                                focused = true; inspect(gesture.location.x, proxy: proxy, geometry: geometry, layout: layout)
                            }.onEnded { gesture in
                                // A click without dragging opens the first marker in the chosen period.
                                guard abs(gesture.translation.width) < 4, let onMarker, let slot = active.flatMap({ layout.slots.isEmpty ? nil : layout.slots[min(max(0, $0), layout.slots.count - 1)] }),
                                      let target = layout.markers.first(where: { $0.date >= slot.start && $0.date <= slot.end && $0.target != nil })?.target else { return }
                                onMarker(target)
                            })
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
                .environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
                .focusable().focused($focused)
                .accessibilityLabel("Saved report periods. Use arrow keys, Home, End and Escape to inspect reports.")
                .onKeyPress { press in
                    guard press.modifiers.isEmpty else { return .ignored }
                    let key: String
                    switch press.key { case .leftArrow: key = "ArrowLeft"; case .rightArrow: key = "ArrowRight"; case .home: key = "Home"; case .end: key = "End"; case .escape: key = "Escape"; default: return .ignored }
                    active = layout.selection(active, key: key); return .handled
                }
            }
            .frame(height: 320).frame(maxWidth: .infinity).onChange(of: focused) { if !focused { active = nil } }
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 4) {
                    if let selected {
                        Text(selected.label).font(.sbCallout.weight(.semibold))
                        ForEach(Array(layout.markers.filter { $0.date >= selected.start && $0.date <= selected.end }.enumerated()), id: \.offset) { _, marker in markerLine(marker, font: .sbCaption) }
                        ForEach(Array(layout.series.enumerated()), id: \.element.key) { index, item in
                            Text("\(item.label): \(item.points.first { $0.start == selected.start && $0.end == selected.end }?.exactLabel ?? selected.values[index].map(format) ?? "Not reported")").font(.sbCallout)
                        }
                    } else { Text("Point to the chart or focus it and use arrow keys to read each report period.").font(.sbCallout).foregroundStyle(StorebenchTheme.muted) }
                }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }.frame(height: min(132, max(56, Double(32 + layout.series.count * 21)))).accessibilityElement(children: .combine)
            Text(note ?? (layout.gaps.isEmpty ? "Missing reports are not zero activity." : "Shaded days have no saved report. Missing reports are not zero.")).font(.sbCaption).foregroundStyle(StorebenchTheme.muted)
            if drawn.flatMap({ $0 }).reduce(0, { $0 + $1.count }) < layout.runs.flatMap({ $0 }).reduce(0, { $0 + $1.count }) {
                Text("Long series use a min/max drawing envelope. Inspection and saved values retain every exact report.").font(.sbCaption).foregroundStyle(StorebenchTheme.muted)
            }
            DisclosureGroup("Read saved report values and listing dates") {
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(Array(layout.slots.enumerated()), id: \.offset) { _, slot in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(slot.label).bold()
                                ForEach(Array(layout.series.enumerated()), id: \.element.key) { index, item in Text("\(item.label): \(item.points.first { $0.start == slot.start && $0.end == slot.end }?.exactLabel ?? slot.values[index].map(format) ?? "Not reported")") }
                                ForEach(Array(layout.markers.filter { $0.date >= slot.start && $0.date <= slot.end }.enumerated()), id: \.offset) { _, marker in Text(marker.label).foregroundStyle(StorebenchTheme.muted) }
                            }.font(.sbCallout).textSelection(.enabled)
                        }
                        ForEach(Array(layout.markers.enumerated()), id: \.offset) { _, marker in Text("\(marker.date): \(marker.label)").font(.sbCallout).textSelection(.enabled) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 300)
            }
        } else if prepared?.input != input {
            StorebenchLoadingStatus(message: "Preparing saved chart…", surface: false).frame(maxWidth: .infinity, minHeight: 320, alignment: .topLeading)
        } else { Text(emptyText).foregroundStyle(StorebenchTheme.muted) }
    }
    private func inspect(_ x: CGFloat, proxy: ChartProxy, geometry: GeometryProxy, layout: SavedTimeSeries.Layout) {
        guard let frame = proxy.plotFrame, let date: Date = proxy.value(atX: x - geometry[frame].minX) else { return }
        let next = layout.nearest(date.timeIntervalSince1970 / 86_400)
        if active != next { active = next }
    }
}
