import StorebenchCore
import SwiftUI

/// Checkboxes for the measures one chart draws, up to the number of series a chart shows.
/// `change` receives the chosen measures as the text `ChartMeasures` reads.
struct ChartMeasureToggles: View {
    let options: [(key: String, title: String)], chosen: [String]
    let change: (String) -> Void
    private var maximum = ChartMeasures.limit
    private var controls = false
    private var liveChoice: (() -> [String])?
    init(options: [(key: String, title: String)], chosen: [String], change: @escaping (String) -> Void) {
        self.options = options; self.chosen = chosen; self.change = change
    }
    init(options: [(key: String, title: String)], selection: Binding<[String]>) {
        self.init(options: options, chosen: selection.wrappedValue) { value in
            selection.wrappedValue = ChartMeasures.chosen(value, allowed: options.map(\.key), fallback: [])
        }
        controls = true
        liveChoice = { selection.wrappedValue }
    }
    init(options: [(key: String, title: String)], selection: Binding<String>, fallback: [String], maximum: Int = ChartMeasures.limit) {
        let current = { ChartMeasures.chosen(selection.wrappedValue, allowed: options.map(\.key), fallback: fallback, maximum: maximum) }
        self.init(options: options, chosen: current()) { selection.wrappedValue = $0 }
        self.maximum = maximum
        controls = true
        liveChoice = current
    }
    private var explanation: String {
        if !controls { return options.isEmpty ? "No measures with saved reports. Download or import reports to choose what to show." : "Choose up to four measures to show together." }
        if options.isEmpty { return "No measures with saved reports." }
        if options.count <= maximum { return "" }
        return "Choose up to \(maximum) measures to show together."
    }
    var body: some View {
        StorebenchOptionGroup(title: "Chart Measures", description: explanation) {
            StorebenchOptionGrid {
                ForEach(options, id: \.key) { option in
                    let full = !chosen.contains(option.key) && chosen.count >= maximum
                    StorebenchToggle(option.title, isOn: Binding(get: { (liveChoice?() ?? chosen).contains(option.key) },
                        set: { change(ChartMeasures.toggled(option.key, on: $0, in: liveChoice?() ?? chosen, maximum: maximum)) }))
                        .storebenchWorking(full)
                        .storebenchControlID("chart.measure." + option.key)
                        .help(full ? "Deselect a measure before adding another." : "Show or hide " + option.title.lowercased())
                }
            }
            if controls, !options.isEmpty {
                StorebenchActionGroup {
                    Button(options.count <= maximum ? "Select All" : "Select First \(maximum)") {
                        change(ChartMeasures.selection(Array(options.map(\.key).prefix(maximum))))
                    }
                    Button("Deselect All") { change(ChartMeasures.selection([])) }
                }
            }
        }
    }
}

/// Reported values, or every series scaled to an average of 100 so measures of different size or unit can be compared.
struct ChartScalePicker: View {
    static let explanation = "Reported Values keeps each measure's units. Indexed puts measures of different sizes on a common scale."
    @Binding var indexed: Bool
    var body: some View {
        StorebenchPicker("Scale", selection: $indexed, hint: Self.explanation) { SelectionOption("Reported values", value: false); SelectionOption("Indexed · average = 100", value: true) }.storebenchFormColumn()
    }
}
