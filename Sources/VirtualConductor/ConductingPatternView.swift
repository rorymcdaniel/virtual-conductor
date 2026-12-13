import ConductorCore
import SwiftUI

struct ConductingPatternView: View {
    @ObservedObject var model: PerformanceModel
    @State private var measure: Int
    @State private var pattern: ConductingPattern
    @State private var removed: [ConductingPatternEdits] = []
    @State private var saving = false
    @State private var error = ""

    init(model: PerformanceModel) {
        self.model = model
        let timing = model.prepared?.timing
        let quarter = model.tempoEditorQuarter
        _measure = State(initialValue: timing?.midi.playbackBars.measure(atQuarter: quarter) ?? 1)
        _pattern = State(initialValue: timing?.pattern(atQuarter: quarter) ?? .two)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Edit conducting pattern").font(.title2.bold())
            if let timing = model.prepared?.timing {
                let range = timing.midi.measureRange
                let edits = timing.patternEdits
                let bars = timing.midi.barMap
                let starts = Set([range.lowerBound] + bars.changes.map(\.measure) + Array(edits.changes.keys)).sorted()
                let choices = bars.meter(at: measure).patterns
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(starts.enumerated()), id: \.element) { index, start in
                            let end = index + 1 < starts.count ? starts[index + 1] - 1 : range.upperBound
                            let effective = timing.pattern(atMeasure: start)
                            HStack {
                                Button(start == end ? "Measure \(start)" : "Measures \(start)–\(end)") {
                                    measure = start
                                    pattern = effective
                                }
                                .buttonStyle(.link)
                                .frame(width: 155, alignment: .leading)
                                Text("\(bars.meter(at: start).label) · \(effective.label)").bold()
                                if index == 0 {
                                    Text(edits.openingOverride == nil ? "Imported opening" : "Opening override")
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if edits.changes[start] != nil {
                                    Button("Remove") {
                                        var updated = edits
                                        updated.changes.removeValue(forKey: start)
                                        apply(updated) { removed.append(edits) }
                                    }.accessibilityLabel("Remove change at measure \(start)")
                                }
                            }
                        }
                    }.padding(8)
                }
                .frame(minHeight: 80, idealHeight: 145, maxHeight: 200)
                HStack {
                    if let previous = removed.last {
                        Button("Undo removal") {
                            apply(previous) { removed.removeLast() }
                        }
                    }
                    Spacer()
                    Button("Restore opening · \(timing.midi.openingConductingPattern.label)") {
                        var updated = edits
                        updated.openingOverride = nil
                        apply(updated) { removed.append(edits) }
                    }.disabled(edits.openingOverride == nil)
                }
                Divider()
                HStack {
                    Picker("Measure", selection: $measure) {
                        ForEach(range, id: \.self) { Text(String($0)).tag($0) }
                    }.frame(width: 145)
                    Picker("Pattern", selection: $pattern) {
                        ForEach(choices, id: \.self) { Text($0.label).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 185)
                    Button("Set pattern") {
                        var updated = edits
                        if measure == range.lowerBound { updated.openingOverride = pattern }
                        else { updated.changes[measure] = pattern }
                        apply(updated) { removed.removeAll() }
                    }.keyboardShortcut(.defaultAction).disabled(choices.count < 2 || !choices.contains(pattern))
                }
                .onChange(of: measure) {
                    pattern = timing.pattern(atMeasure: measure)
                }
            }
            if !error.isEmpty { Text(error).foregroundStyle(.orange) }
            HStack {
                if saving { ProgressView().controlSize(.small); Text("Preparing clicks…") }
                Spacer()
                Button("Close") { model.patternOpen = false }.keyboardShortcut(.cancelAction)
            }
        }
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .padding(24).frame(width: 570)
    }

    private func apply(_ edits: ConductingPatternEdits, onSuccess: @escaping () -> Void) {
        guard !saving else { return }
        saving = true
        error = ""
        Task {
            defer { saving = false }
            do {
                try await model.savePatternEdits(edits)
                onSuccess()
                if let timing = model.prepared?.timing {
                    pattern = timing.pattern(atMeasure: measure)
                }
            } catch { self.error = error.localizedDescription }
        }
    }
}
