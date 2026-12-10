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
        _measure = State(initialValue: timing?.midi.barMap.measure(atQuarter: quarter) ?? 1)
        _pattern = State(initialValue: timing?.pattern(atQuarter: quarter) ?? .two)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Edit conducting pattern").font(.title2.bold())
            if let timing = model.prepared?.timing {
                let range = timing.midi.measureRange
                let edits = timing.patternEdits
                let starts = [range.lowerBound] + edits.changes.keys.sorted()
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(starts.enumerated()), id: \.element) { index, start in
                            let end = index + 1 < starts.count ? starts[index + 1] - 1 : range.upperBound
                            let effective = timing.pattern(atQuarter: timing.midi.barMap.startQuarter(of: start))
                            HStack {
                                Button(start == end ? "Measure \(start)" : "Measures \(start)–\(end)") {
                                    measure = start
                                    pattern = effective
                                }
                                .buttonStyle(.link)
                                .frame(width: 155, alignment: .leading)
                                Text("In \(effective.pulseCount)").bold()
                                if index == 0 {
                                    Text(edits.openingOverride == nil ? "Imported opening" : "Opening override")
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if index > 0 {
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
                    Button("Restore import choice · In \(timing.midi.openingConductingPattern.pulseCount)") {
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
                        Text("In 2").tag(ConductingPattern.two)
                        Text("In 6").tag(ConductingPattern.six)
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 124)
                    Button("Set pattern") {
                        var updated = edits
                        if measure == range.lowerBound { updated.openingOverride = pattern }
                        else { updated.changes[measure] = pattern }
                        apply(updated) { removed.removeAll() }
                    }.keyboardShortcut(.defaultAction)
                }
                .onChange(of: measure) {
                    pattern = timing.pattern(atQuarter: timing.midi.barMap.startQuarter(of: measure))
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
                    pattern = timing.pattern(atQuarter: timing.midi.barMap.startQuarter(of: measure))
                }
            } catch { self.error = error.localizedDescription }
        }
    }
}
