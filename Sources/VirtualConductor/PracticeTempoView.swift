import SwiftUI
import ConductorCore

struct PracticeTempoView: View {
    @ObservedObject var model: PerformanceModel
    @State private var measure: String
    @State private var beat: String
    @State private var bpm: String
    @State private var fixed: Bool
    @State private var error = ""
    @State private var undoDeletes: [PracticeTempo.Edits] = []

    init(model: PerformanceModel) {
        self.model = model
        let q = model.tempoEditorQuarter
        _fixed = State(initialValue: model.prepared?.practice.isFixed(atQuarter: q) ?? false)
        let position = model.prepared?.midi.writtenPosition(atQuarter: q)
        _measure = State(initialValue: String(position?.measure ?? 1))
        _beat = State(initialValue: Self.number(position?.beat ?? 1, precision: 7))
        _bpm = State(initialValue: Self.number(model.prepared?.practice.bpm(atQuarter: q) ?? 120))
    }

    private static func number(_ value: Double, precision: Int = 3) -> String {
        value.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).grouping(.never).precision(.fractionLength(0...precision)))
    }
    static func positionUnit(_ midi: MIDIFile) -> String {
        midi.barMap.meter.positionUnit
    }

    static func location(_ q: Double, in midi: MIDIFile) -> String {
        guard let position = midi.writtenPosition(atQuarter: q) else { return "End of score" }
        return "Measure \(position.measure), \(midi.barMap.meter(at: position.measure).positionUnit.lowercased()) \(number(position.beat, precision: 7))"
    }

    private var quarter: Double? {
        guard let measure = Int(measure), let beat = Double(beat) else { return nil }
        return model.prepared?.midi.quarter(atWrittenMeasure: measure, beat: beat)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Practice tempo").font(.title2.bold())
            if let practice = model.prepared?.practice {
                if practice.speedPercent != 100 {
                    Text("BPM values include \(practice.speedPercent)% practice speed. New markings scale with future speed changes.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                TempoMapView(entries: practice.entries, midi: practice.planned, selected: quarter, select: select,
                             delete: { entry, includeSteps in
                                 changeMap(practice.deleting(entry, includingTempoSteps: includeSteps))
                             }, hasFollowingSteps: practice.hasFollowingSteps)
                if !undoDeletes.isEmpty || !practice.deleted.isEmpty {
                    HStack {
                        if let previous = undoDeletes.last {
                            Button("Undo") { changeMap(previous, undoing: true) }
                        }
                        if !practice.deleted.isEmpty {
                            Button("Restore deleted score entries") { changeMap(.init(marks: practice.marks)) }
                        }
                    }
                }
                Divider()
            }
            HStack {
                Text("Measure")
                TextField("Measure", text: $measure).frame(width: 60)
                let unit = model.prepared.map { $0.midi.barMap.meter(at: Int(measure) ?? 1).positionUnit } ?? "Quarter"
                Text(unit)
                TextField(unit, text: $beat).frame(width: 60)
                Text("♩ =")
                TextField("Quarter notes per minute", text: $bpm).frame(width: 72)
                Text("BPM")
            }
            .textFieldStyle(.roundedBorder)
            Toggle("Hold this exact BPM until the next tempo marking", isOn: $fixed)
            if let q = quarter, let practice = model.prepared?.practice {
                if let next = practice.nextMark(after: q) {
                    Text("Applies until \(Self.location(next, in: practice.planned).lowercased()), where ♩ = \(Self.number(practice.bpm(atQuarter: next))).")
                } else { Text("Applies through the end of the piece.") }
            }
            if let timing = model.prepared?.timing, quarter != timing.startQuarter {
                Button("Use rehearsal start · measure \(timing.startMeasure)") {
                    measure = String(timing.startMeasure)
                    beat = Self.number(timing.midi.writtenPosition(atQuarter: timing.startQuarter)?.beat ?? 1, precision: 7)
                }
            }
            if let last = model.following.lastFollowedBPM {
                Button("Use last followed tempo · ♩ = \(Self.number(last))") { bpm = Self.number(last) }
            }
            if let marks = model.prepared?.practice.marks, let q = quarter, marks.contains(where: { $0.quarter == q }) {
                Button("Remove practice marking") { save(marks.filter { $0.quarter != q }) }
            }
            if !error.isEmpty { Text(error).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button("Close") { model.tempoOpen = false }.keyboardShortcut(.cancelAction)
                Button("Set tempo") {
                    guard let q = quarter, let value = Double(bpm), let practice = model.prepared?.practice else {
                        error = "Enter a written position in this score and a tempo in quarter notes per minute."
                        return
                    }
                    save(practice.marks.filter { $0.quarter != q } + [PracticeTempoMark(quarter: q, bpm: value / practice.speed, fixed: fixed)])
                }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 680)
        .onChange(of: quarter) { _, q in
            error = ""
            fixed = q.map { model.prepared?.practice.isFixed(atQuarter: $0) ?? false } ?? false
            if let q, let practice = model.prepared?.practice { bpm = Self.number(practice.bpm(atQuarter: q)) }
        }
    }

    private func select(_ entry: PracticeTempo.Entry) {
        guard let position = model.prepared?.midi.writtenPosition(atQuarter: entry.quarter) else { return }
        measure = String(position.measure)
        beat = Self.number(position.beat, precision: 7)
        bpm = Self.number(entry.bpm)
    }

    private func changeMap(_ edits: PracticeTempo.Edits, undoing: Bool = false) {
        guard let before = model.prepared?.practice.edits else { return }
        do {
            try model.saveTempoEdits(edits)
            if undoing { undoDeletes.removeLast() } else { undoDeletes.append(before) }
            if let q = quarter, let practice = model.prepared?.practice { bpm = Self.number(practice.bpm(atQuarter: q)) }
            error = ""
        } catch { self.error = error.localizedDescription }
    }

    private func save(_ marks: [PracticeTempoMark]) {
        do {
            try model.saveTempoMarks(marks)
            model.tempoOpen = false
        } catch { self.error = error.localizedDescription }
    }
}
