import SwiftUI
import ConductorCore

@MainActor
struct RecordingView: View {
    @ObservedObject var model: RecordingModel
    var onClose: () -> Void

    private var locked: Bool { model.busy || model.recording }
    private var duration: Double { model.take?.duration ?? 0 }
    private var validBeatMap: Bool {
        do { try Interpretation.validate(model.beats, duration: duration); return true }
        catch { return false }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Record an interpretation").font(.title2.weight(.semibold))
                    Text("Play freely, hear the accompaniment follow you, then keep it.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Close", action: onClose).keyboardShortcut(.cancelAction).disabled(locked)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if !model.savedTakes.isEmpty {
                        HStack {
                            Picker("Saved takes for this score", selection: Binding(get: { model.selectedTakeID }, set: { if let id = $0 { model.restoreTake(id) } })) {
                                ForEach(model.savedTakes) { item in Text(model.title(for: item)).tag(Optional(item.id)) }
                            }.disabled(locked)
                            Button("Show files", action: model.showSavedTakes)
                        }
                    }
                    if !model.historyWarning.isEmpty { Text(model.historyWarning).font(.callout).foregroundStyle(.orange) }
                    if !model.saveMessage.isEmpty {
                        HStack {
                            Text(model.saveMessage).font(.callout).foregroundStyle(model.saveFailed ? .orange : .secondary)
                            if model.saveFailed { Button("Retry save", action: model.persistDraft).disabled(locked) }
                            if model.pendingRecoveryCount > 0 { Button("Export unsaved take", action: model.exportPendingTake).disabled(locked) }
                        }
                    }
                    passageSection
                    inputSection
                    if let take = model.take {
                        takeSection(take)
                        draftSection
                        if !model.beats.isEmpty {
                            if let link = model.museScore, link.connected {
                                HStack {
                                    Button("Hear accompaniment", action: model.hearAccompaniment).disabled(locked || !validBeatMap)
                                    Button("Keep it", action: model.keepInterpretation).buttonStyle(.borderedProminent)
                                        .disabled(locked || !model.heardPreview)
                                }
                            }
                            DisclosureGroup("Adjust beat timing (optional)") { reviewSection }
                        }
                    }
                }.padding(.trailing, 8)
            }
            Divider()
            HStack(alignment: .top, spacing: 10) {
                if model.busy { ProgressView().controlSize(.small) }
                Text(model.message.isEmpty ? "Enable your input to check the level before recording." : model.message)
                    .font(.callout).textSelection(.enabled)
                Spacer(minLength: 0)
            }.frame(minHeight: 32, alignment: .topLeading)
        }
        .interactiveDismissDisabled(locked)
        .padding(24)
        .frame(minWidth: 940, idealWidth: 1000, minHeight: 690, idealHeight: 780)
    }

    private var passageSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 14) {
                    positionFields("From", measure: $model.startMeasure, beat: $model.startBeat, includingEnd: false)
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    positionFields("To", measure: $model.endMeasure, beat: $model.endBeat, includingEnd: true)
                    Spacer(minLength: 0)
                }.disabled(locked)
                Text("The end is a beat boundary. Choose up to 32 measures. Changes apply to your next take.")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(8)
        } label: { Label("Passage", systemImage: "music.note.list") }
    }

    private func positionFields(_ title: String, measure: Binding<Int>, beat: Binding<Double>, includingEnd: Bool) -> some View {
        let choices = model.passageBeats(in: measure.wrappedValue, includingEnd: includingEnd)
        return HStack(spacing: 7) {
            Text(title).frame(width: 34, alignment: .leading)
            Text("Measure").foregroundStyle(.secondary)
            RecordingNumberField("Measure", value: Double(measure.wrappedValue), integer: true) {
                measure.wrappedValue = $0.isFinite && $0 >= Double(Int.min) && $0 < Double(Int.max) ? Int($0) : 0
            }.frame(width: 58).textFieldStyle(.roundedBorder)
            Text(model.passageMeter == .sixEight ? "Written eighth" : "Beat").foregroundStyle(.secondary)
            Picker("Written beat", selection: beat) {
                ForEach(choices, id: \.self) { value in
                    Text(value.formatted(.number.precision(.fractionLength(0...7)))).tag(value)
                }
            }
            .labelsHidden().frame(width: choices.contains { $0 != $0.rounded() } ? 120 : 60)
            .onChange(of: choices) {
                if let first = choices.first, !choices.contains(beat.wrappedValue) { beat.wrappedValue = first }
            }
        }.font(.callout)
    }

    private var inputSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Picker("Input", selection: Binding(get: { model.inputID }, set: { model.selectInput($0) })) {
                        if model.inputID == RecordingModel.unavailableInputID {
                            Text("Selected input unavailable").tag(RecordingModel.unavailableInputID)
                        }
                        Text("System default input").tag(UInt32(0))
                        ForEach(model.inputs) { input in Text(input.name).tag(input.id) }
                    }.disabled(locked)
                    Button(model.inputReady ? "Re-enable input" : "Enable input", action: model.enableInput)
                        .disabled(locked)
                }
                HStack(spacing: 12) {
                    ProgressView(value: Double(min(1, max(0, model.level))), total: 1)
                        .tint(model.level >= 0.98 ? .red : .green)
                    Text(levelDescription).font(.caption.monospacedDigit())
                        .foregroundStyle(model.level >= 0.98 ? Color.red : Color.secondary)
                        .frame(width: 195, alignment: .leading)
                }
                HStack(spacing: 12) {
                    Button(action: model.record) {
                        Label(model.take == nil ? "Record" : "Record new take", systemImage: "record.circle")
                    }.buttonStyle(.borderedProminent).tint(.red)
                        .disabled(locked || !model.inputReady)
                    Button(action: model.stop) { Label("Stop", systemImage: "stop.fill") }
                        .disabled(!model.recording && !model.playing)
                    Spacer()
                    Text(model.recording ? "Recording · up to 2 minutes" : "No live monitoring")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.padding(8)
        } label: { Label("Audio input", systemImage: "mic") }
    }

    private var levelDescription: String {
        guard model.inputReady else { return "Input off" }
        if model.level >= 0.98 { return "Clipping — reduce input gain" }
        if model.level < 0.002 { return "Input active · quiet" }
        return "Input active · \(Int((20 * log10(Double(model.level))).rounded())) dBFS"
    }

    private func takeSection(_ take: RecordedTake) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("\(position(take.range.start)) to \(position(take.range.end))")
                            .font(.callout.weight(.medium))
                        Text("\(take.duration.formatted(.number.precision(.fractionLength(3)))) seconds")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(action: model.play) {
                        Label(model.playing ? "Stop playback" : "Play take", systemImage: model.playing ? "stop.fill" : "play.fill")
                    }.disabled(locked || (model.hearBeats && !model.beats.isEmpty && !validBeatMap))
                    Button("Export WAV", action: model.exportWAV).disabled(locked)
                }
                if model.beats.isEmpty {
                    Text("Analyze the take or create a manual draft to see the conductor during playback.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    HStack {
                        Toggle("Hear conducting clicks over take", isOn: $model.hearBeats)
                        Text("Click level").font(.caption)
                        Slider(value: $model.clickLevel, in: 0...1).frame(width: 120).accessibilityLabel("Conducting click level")
                    }.disabled(locked)
                    Text("Higher clicks mark downbeats. WAV export contains the original recording.").font(.caption).foregroundStyle(.secondary)
                    if model.playing, validBeatMap {
                        RecordingBeatPreview(time: model.playbackTime, position: model.reviewPosition)
                            .frame(height: 160)
                        Text(model.playbackTime.formatted(.number.precision(.fractionLength(3))) + " s")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }.padding(8)
        } label: { Label("Current take", systemImage: "waveform") }
    }

    private var draftSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Picker("Solo part", selection: Binding(get: { model.trackIndex }, set: { model.trackIndex = $0; model.changeTrack() })) {
                        Text("Select the monophonic solo part").tag(-1)
                        ForEach(model.tracks.indices, id: \.self) { index in
                            let track = model.tracks[index]
                            Text("\(index + 1). \(track.name.isEmpty ? "Untitled part" : track.name) · \(track.noteEvents.count) notes")
                                .tag(index).disabled(track.noteEvents.isEmpty)
                        }
                    }
                    Button("Analyze take", action: model.analyze)
                        .disabled(model.trackIndex < 0 || !model.tracks.indices.contains(model.trackIndex))
                }
                Text("Analysis is an estimate. Held notes, repeated pitches and rests can make the timing ambiguous.")
                    .font(.caption).foregroundStyle(.secondary)
                Divider()
                HStack(spacing: 10) {
                    Text("Manual endpoints").font(.callout.weight(.medium))
                    Text("Start").foregroundStyle(.secondary)
                    RecordingNumberField("Start seconds", value: model.manualStart) {
                        model.manualStart = $0; model.approved = false; model.persistDraft()
                    }.frame(width: 82).textFieldStyle(.roundedBorder)
                    Text("End").foregroundStyle(.secondary)
                    RecordingNumberField("End seconds", value: model.manualEnd) {
                        model.manualEnd = $0; model.approved = false; model.persistDraft()
                    }.frame(width: 82).textFieldStyle(.roundedBorder)
                    Text("seconds").font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button("Create manual draft", action: model.manual)
                }
                Text("Manual timing spaces beats evenly between your endpoints. You can adjust every beat below.")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(8).disabled(locked)
        } label: { Label("Create a draft", systemImage: "wand.and.stars") }
    }

    private var reviewSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 14) {
                VStack(spacing: 0) {
                    HStack { Text("Measure").frame(width: 62); Text(model.reviewTiming?.midi.barMap.meter == .sixEight ? "Eighth" : "Beat").frame(width: 48); Text("Recording seconds").frame(width: 142); Text("Quarter BPM").frame(width: 80); Text("Timing source").frame(width: 150) }
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.bottom, 8)
                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(model.beats.indices, id: \.self) { index in beatRow(index) }
                        }
                    }.frame(height: 215)
                }
                Text(model.approved ? "Approved for export. Your score and performance audio have not been changed." : "Draft — listen first. Adjust beats here only if the timing needs correction.")
                    .font(.callout).foregroundStyle(model.approved ? Color.green : Color.secondary)
                HStack(spacing: 12) {
                    Button("Simplify within measures", action: model.simplify).disabled(!validBeatMap)
                    Button("Approve timing", action: model.approve).disabled(!validBeatMap)
                    Spacer()
                    Button("Export tempo CSV", action: model.exportCSV)
                        .buttonStyle(.borderedProminent).disabled(!model.approved || !validBeatMap)
                }.disabled(locked)
            }.padding(8)
        } label: { Label("Review beat timing", systemImage: "slider.horizontal.3") }
    }

    private func beatRow(_ index: Int) -> some View {
        let beat = model.beats[index]
        let written = model.reviewTiming?.midi.writtenPosition(atQuarter: beat.quarter, includingEnd: true)
        return HStack {
            Text(written.map { String($0.measure) } ?? "—").frame(width: 62)
            Text(written.map { $0.beat.formatted(.number.precision(.fractionLength(0...3))) } ?? "—").frame(width: 48)
            RecordingNumberField("Recording seconds", value: beat.time) {
                model.editBeat(index: index, time: $0)
            }
                .textFieldStyle(.roundedBorder).frame(width: 142)
                .accessibilityLabel("\(position(beat.quarter)) recording seconds")
                .disabled(locked)
            Text(tempoLabel(index)).frame(width: 80)
            Text(model.origins.indices.contains(index) ? model.origins[index].label : "Manual timing")
                .font(.caption).foregroundStyle(model.origins.indices.contains(index) && model.origins[index] == .inferred ? .orange : .secondary)
                .frame(width: 150, alignment: .leading)
        }.font(.callout.monospacedDigit())
    }

    private func tempoLabel(_ index: Int) -> String {
        guard index + 1 < model.beats.count else { return "End" }
        let bpm = model.beats[index].quarterBPM(until: model.beats[index + 1])
        guard bpm > 0, bpm.isFinite else { return "—" }
        return bpm.formatted(.number.precision(.fractionLength(1)))
    }

    private func position(_ quarter: Double) -> String {
        guard let score = model.reviewTiming?.midi,
              let written = score.writtenPosition(atQuarter: quarter, includingEnd: true) else { return "—" }
        let unit = score.barMap.meter == .sixEight ? "eighth" : "beat"
        return "measure \(written.measure), \(unit) \(written.beat.formatted(.number.precision(.fractionLength(0...3))))"
    }
}

/// Owns the visible draft so partial input never silently retains a prior valid value.
private struct RecordingNumberField: View {
    let title: String
    let value: Double
    let integer: Bool
    let onEdit: (Double) -> Void
    @State private var text: String
    @State private var submitted: Double?
    @FocusState private var focused: Bool

    init(_ title: String, value: Double, integer: Bool = false, onEdit: @escaping (Double) -> Void) {
        self.title = title; self.value = value; self.integer = integer; self.onEdit = onEdit
        _text = State(initialValue: Self.display(value, integer: integer))
    }

    var body: some View {
        TextField(title, text: Binding(get: { text }, set: { raw in
            text = raw
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let parsed = integer ? Int(trimmed).map(Double.init) : Double(trimmed)
            let candidate: Double
            if integer {
                candidate = parsed.flatMap { $0 >= Double(Int.min) && $0 < Double(Int.max) ? $0 : nil } ?? 0
            } else { candidate = parsed ?? .nan }
            submitted = candidate
            onEdit(candidate)
        }))
        .focused($focused)
        .onChange(of: value) { _, updated in
            // Ignore the model echo of our edit, including NaN, so '1.' stays '1.'.
            if let submitted, Self.same(submitted, updated) { return }
            text = Self.display(updated, integer: integer)
            submitted = nil
        }
        .onChange(of: focused) { _, editing in
            if !editing && value.isFinite { text = Self.display(value, integer: integer) }
        }
    }

    private static func same(_ a: Double, _ b: Double) -> Bool { a == b || (a.isNaN && b.isNaN) }
    private static func display(_ value: Double, integer: Bool) -> String {
        guard value.isFinite else { return "" }
        if integer { return String(format: "%.0f", locale: Locale(identifier: "en_US_POSIX"), value) }
        return String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), value)
    }
}

/// Sampled only from the model's playback clock; rendering never advances time.
private struct RecordingBeatPreview: View {
    let time: Double
    let position: (Double) -> ConductingPosition?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12).fill(Color(red: 0.055, green: 0.075, blue: 0.105))
            Canvas { context, size in
                let scale = min(size.width / 1.65, size.height / 0.95)
                func location(_ p: ConductingPosition) -> CGPoint {
                    let point = ConductorGeometry.point(pattern: p.pattern, beat: p.beat, phase: p.f)
                    return CGPoint(x: size.width / 2 + point.x * scale, y: size.height * 0.22 + point.y * scale)
                }
                guard let q = position(time) else { return }
                var trail = Path(), started = false
                for i in 0...24 {
                    guard let old = position(time - 0.24 + Double(i) * 0.01) else { continue }
                    if started { trail.addLine(to: location(old)) } else { trail.move(to: location(old)); started = true }
                }
                context.stroke(trail, with: .color(.cyan.opacity(0.4)), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                let point = location(q)
                context.fill(Path(ellipseIn: CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10)), with: .color(.cyan))
            }
            VStack {
                Text(position(time).flatMap { p in p.measure.map { "m. \($0) · In \(p.pattern.pulseCount)" } } ?? "—")
                    .font(.title2.monospacedDigit().weight(.medium)).foregroundStyle(.white)
                Spacer()
            }.padding(.top, 10)
        }.accessibilityLabel("Beat timing preview")
    }
}
