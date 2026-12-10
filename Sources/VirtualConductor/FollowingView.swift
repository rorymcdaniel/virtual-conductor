import SwiftUI
import ConductorCore
import AVFoundation

struct FollowingView: View {
    @ObservedObject var model: PerformanceModel
    @State private var values = FollowingConfiguration()
    @State private var tolerance = 10.0
    @State private var editingFree = true
    @State private var startMeasure = "1"
    @State private var startBeat = "1"
    @State private var returnMeasure = "2"
    @State private var returnBeat = "1"
    @State private var measure = 1
    @State private var beat = 1.0
    @State private var reportMeasures = ""
    @State private var error = ""
    @State private var inputID: UInt32 = 0

    private var unit: String { model.prepared?.midi.barMap.meter.positionUnit ?? "Quarter" }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Follow the soloist").font(.title2.bold())
            Toggle("Listen and follow during playback", isOn: $values.enabled)
                .disabled(model.scorePreparation.score == nil && !values.enabled)
            Text("Use headphones, including open-back headphones with modest leakage. The solo instrument should be prominent at the microphone.")
                .font(.callout).foregroundStyle(.secondary)
            Picker("Solo staff", selection: $values.solo) {
                if let solo = model.activeVersion?.importedSolo, model.scorePreparation.staves.isEmpty {
                    Text(solo.name).tag(Optional(solo.reference))
                } else { Text("Choose solo staff").tag(Optional<MusicXMLStaffID>.none) }
                ForEach(model.scorePreparation.staves, id: \.id) { staff in Text(staff.displayName).tag(Optional(staff.id)) }
            }.disabled(model.scorePreparation.staves.isEmpty || model.activeVersion?.importedSolo != nil)
            if let reason = model.scorePreparation.unavailableReason {
                Text(reason)
                    .font(.callout).foregroundStyle(.orange)
            }
            Picker("Microphone", selection: $inputID) {
                if !model.devices.contains(where: { $0.input && $0.id == inputID }) {
                    Text("Choose an available input").tag(inputID)
                }
                ForEach(model.devices.filter(\.input)) { device in Text(device.name).tag(device.id) }
            }
            FollowingMicrophoneCheck(inputID: inputID).id(inputID)
            Stepper("Global tempo tolerance: ±\(Int(tolerance))%", value: $tolerance, in: 0...75, step: 1)
            Picker("Cadenzas", selection: $values.followWrittenCadenzas) {
                Text("Follow written cadenzas").tag(true)
                Text("Use pedal passages").tag(false)
            }.pickerStyle(.segmented)
            Text(values.followWrittenCadenzas
                 ? "The orchestra listens through extended written solos and joins at its next entrance. Right Arrow can cue the return."
                 : "Enter start and return beats in Pedal passages for an improvised or personal cadenza. Right Arrow brings the orchestra back.")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            Picker("Edit", selection: $editingFree) {
                Text("Free passages").tag(true)
                Text("Wait points").tag(false)
            }.pickerStyle(.segmented)
            if editingFree {
                freeEditor
            } else {
                Text("Choose a solo note entrance. Its concert pitch comes from MusicXML. Use decimals for subdivisions.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Text("Measure")
                    TextField("Measure", value: $measure, format: .number).frame(width: 70)
                    Text(unit)
                    TextField(unit, value: $beat, format: .number).frame(width: 70)
                    Button("Add wait") {
                        var proposed = values
                        proposed.waits.append(WaitPoint(measure: measure, beat: beat))
                        do {
                            _ = try model.followingPlan(configuration: proposed)
                            proposed.waits.sort { ($0.measure, $0.beat) < ($1.measure, $1.beat) }
                            values = proposed; error = ""
                        } catch { self.error = error.localizedDescription }
                    }.disabled(model.scorePreparation.score == nil)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        if values.waits.isEmpty { Text("No explicit wait points.").foregroundStyle(.secondary) }
                        ForEach(Array(values.waits.enumerated()), id: \.offset) { index, wait in
                            HStack {
                                Text("Measure \(wait.measure), \(unit.lowercased()) \(wait.beat.formatted())")
                                if let plan = try? model.followingPlan(configuration: values),
                                   let score = model.scorePreparation.score, let note = wait.entrance(in: plan.notes, score: score) {
                                    Text("· \(pitchName(note.pitch)) concert").foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Remove") { values.waits.remove(at: index) }
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 120)
            }
            HStack {
                Text("Save following reports at measures")
                TextField("Measure numbers, separated by commas", text: $reportMeasures)
                    .accessibilityLabel("Save following reports at measures")
            }
            Text(error).font(.caption).foregroundStyle(.orange).frame(minHeight: 30)
            HStack {
                Button("Cancel") { model.followingOpen = false }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save and reset") {
                    do {
                        let fields = reportMeasures.split(whereSeparator: { $0 == "," || $0.isWhitespace })
                        let numbers = fields.compactMap { Int($0) }
                        guard numbers.count == fields.count else { throw MusicalError("Enter whole measure numbers separated by commas.") }
                        values.reportMeasures = Set(numbers)
                        try model.saveFollowing(values, tolerance: tolerance, inputID: inputID)
                    }
                    catch { self.error = error.localizedDescription }
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 620)
            .onAppear {
                values = model.scorePreparation.following
                reportMeasures = values.reportMeasures.sorted().map(String.init).joined(separator: ", ")
                tolerance = model.following.tolerance
                inputID = model.followingInputID()
            }
    }
    private var freeEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Add a free passage to follow a shorter solo or choose different boundaries.")
                .font(.callout)
            Grid(alignment: .leading) {
                GridRow { Text(""); Text("Measure"); Text(unit) }
                GridRow { Text("Start"); TextField("Start measure", text: $startMeasure); TextField("Start \(unit.lowercased())", text: $startBeat) }
                GridRow { Text("Return"); TextField("Return measure", text: $returnMeasure); TextField("Return \(unit.lowercased())", text: $returnBeat) }
            }.frame(maxWidth: 320)
            Button("Add free passage") {
                do {
                    let start = try location(startMeasure, startBeat)
                    let end = try location(returnMeasure, returnBeat, includingEnd: true)
                    var proposed = values
                    proposed.freePassages.append(PassageRange(start: start, end: end))
                    _ = try model.followingPlan(configuration: proposed)
                    proposed.freePassages.sort { $0.start < $1.start }
                    values = proposed
                    error = ""
                } catch { self.error = error.localizedDescription }
            }.disabled(model.scorePreparation.score == nil)
            ScrollView {
                VStack(alignment: .leading) {
                    let detected = (try? model.followingPlan(configuration: values))?.writtenCadenzas ?? []
                    ForEach(detected, id: \.start) { range in
                        Text("From score · \(label(range.start)) → \(label(range.end))")
                    }
                    if detected.isEmpty && values.freePassages.isEmpty {
                        Text("No free passages.").foregroundStyle(.secondary)
                    }
                    ForEach(Array(values.freePassages.enumerated()), id: \.offset) { index, passage in
                        HStack {
                            Text("\(label(passage.start)) → \(label(passage.end))")
                            Spacer()
                            Button("Remove") { values.freePassages.remove(at: index) }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 84)
        }
    }

    private func location(_ measure: String, _ beat: String, includingEnd: Bool = false) throws -> Double {
        guard let m = Int(measure), let b = Double(beat),
              let quarter = model.scorePreparation.score?.quarter(atWrittenMeasure: m, beat: b, includingEnd: includingEnd) else {
            throw MusicalError("Choose a written measure and \(unit.lowercased()) within the score.")
        }
        return quarter
    }

    private func label(_ quarter: Double) -> String {
        guard let position = model.scorePreparation.score?.writtenPosition(atQuarter: quarter) else { return "End of score" }
        let beat = position.beat.formatted(.number.precision(.fractionLength(0...7)))
        return "Measure \(position.measure), \(unit.lowercased()) \(beat)"
    }

}

private func pitchName(_ pitch: Int) -> String {
    ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"][pitch % 12] + String(pitch / 12 - 1)
}

private struct FollowingMicrophoneCheck: View {
    let inputID: UInt32
    @State private var testing = false
    @State private var result = ""

    var body: some View {
        HStack {
            Button(testing ? "Stop check" : "Check microphone") {
                testing.toggle()
                result = testing ? "Play one steady note." : ""
            }.disabled(inputID == 0)
            Text(result).font(.callout)
        }
        .task(id: testing) {
            guard testing else { return }
            let capture = InputCapture()
            defer { capture.release() }
            do {
                guard await AVCaptureDevice.requestAccess(for: .audio) else {
                    throw MusicalError("Allow microphone access in System Settings to check this input.")
                }
                try Task.checkCancellation()
                try await capture.startStreaming(device: inputID)
                var analyzer = SoloAudioAnalyzer(sampleRate: capture.sampleRate)
                var lastPitch: Int?, consecutive = 0
                let start = ContinuousClock.now
                while !Task.isCancelled {
                    try await Task.sleep(for: .milliseconds(40))
                    if let batch = capture.storage?.stream?.drain() {
                        if batch.followsGap {
                            analyzer = SoloAudioAnalyzer(sampleRate: capture.sampleRate)
                            lastPitch = nil; consecutive = 0
                        }
                        for frame in analyzer.process(batch.samples) {
                            consecutive = frame.pitch == lastPitch ? consecutive + 1 : 1
                            lastPitch = frame.pitch
                            if let pitch = frame.pitch, consecutive >= 6 {
                                result = "Heard \(pitchName(pitch)) concert."
                                testing = false
                                return
                            }
                        }
                    }
                    if start.duration(to: .now) >= .seconds(10) {
                        result = "No clear note heard. Check the microphone and input gain."
                        testing = false
                        return
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                result = error.localizedDescription
                testing = false
            }
        }
    }
}

struct FollowingBanner: View {
    @ObservedObject var following: LiveFollowing
    var body: some View {
        if following.active {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Label(following.status.rawValue, systemImage: icon)
                        .font(.system(size: 18, weight: .bold))
                    Spacer()
                    if following.canCue {
                        Button("Cue return", action: following.cue)
                            .controlSize(.small).help("Cue the accompaniment · Right Arrow")
                    }
                }
                Text(following.detail).font(.caption)
                    .lineLimit(2).frame(height: 30, alignment: .topLeading)
                ProgressView(value: min(1, Double(following.level) * 5)).frame(width: 120)
                    .accessibilityLabel("Microphone level")
            }
            .foregroundStyle(following.status == .lost ? Color.white : Color.black)
            .frame(width: 280, alignment: .leading)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(backgroundColor,
                        in: RoundedRectangle(cornerRadius: 14))
            // A separate top row keeps every state clear of the conducting path
            // and the rest/entrance cues. Fixed dimensions prevent status changes
            // from resizing the conducting surface during a phrase.
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.horizontal, 24).padding(.vertical, 8)
            .accessibilityElement(children: .contain)
        }
    }
    private var backgroundColor: Color {
        switch following.status {
        case .lost: .red
        case .following: .mint.opacity(0.85)
        case .holding where following.hasRecentPitchMatch: .mint.opacity(0.85)
        default: .yellow
        }
    }
    private var icon: String {
        switch following.status {
        case .holding: "ear"
        case .lost: "exclamationmark.triangle.fill"
        case .waiting: "pause.circle.fill"
        case .cadenza: "pedal.brake.fill"
        default: "waveform"
        }
    }
}
