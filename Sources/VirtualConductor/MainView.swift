import SwiftUI
import AppKit
import UniformTypeIdentifiers
import ConductorCore

private enum ExportAction: String {
    case piece = "Add piece", saveCurrent = "Save current rehearsal", load = "Load new exports", add = "Add version", revision = "Add revision", duplicate = "Duplicate version"
}

@MainActor
struct MainView: View {
    @ObservedObject var model: PerformanceModel
    @State private var exportAction = ExportAction.load
    @State private var importSource: URL?
    @State private var museScoreOpen = false
    @State private var startMeasureText = "1"
    @State private var measureError = ""
    @FocusState private var startMeasureFocused: Bool
    private let accent = Color(red: 0.63, green: 0.90, blue: 0.83)
    private var editable: Bool { model.prepared != nil && [.ready, .paused, .waiting, .finished, .interrupted].contains(model.state) }
    private var outputs: [AudioDevice] { model.devices.filter(\.output) }
    private var playTitle: String {
        switch model.state {
        case .running: return "Pause"
        case .paused: return "Resume"
        case .finished: return "Play again"
        case .waiting: return "Cue return"
        case .starting: return "Starting…"
        default: return "Start"
        }
    }
    private var stateTitle: String {
        switch model.state {
        case .empty: return "Choose exports"
        case .loading: return "Preparing audio"
        case .ready: return "Ready"
        case .starting: return "Starting"
        case .running: return "Performing"
        case .paused: return "Paused"
        case .waiting: return "Cadenza · awaiting pedal"
        case .finished: return "Finished"
        case .interrupted: return "Reconnect output"
        case .error: return "Unable to load"
        }
    }

    var body: some View {
        Group {
            if model.libraryOpen {
                ScoreLibraryView(model: model) { savingCurrent in
                    if savingCurrent {
                        exportAction = .saveCurrent
                        model.importOpen = true
                    } else { chooseScore(for: .piece) }
                }
            } else { conductor }
        }
        .preferredColorScheme(model.libraryOpen ? .light : .dark)
        .frame(minWidth: 980, minHeight: 640)
        .onChange(of: museScoreOpen) { _, open in model.filePanelOpen = open }
        .onReceive(model.$prepared) { startMeasureText = String($0?.timing.startMeasure ?? 1) }
        .sheet(isPresented: $museScoreOpen) {
            MuseScoreSetupView(link: model.museScore) { files in
                museScoreOpen = false; model.load(midi: files.midi, wav: files.wav, musicXML: files.musicXML, scoreIdentity: model.museScore.sourceURL, linked: true)
            }
        }
        .sheet(isPresented: $model.importOpen) {
            if (exportAction == .piece || exportAction == .revision), let importSource {
                MuseScoreImportView(model: model, source: importSource, previous: exportAction == .revision ? model.activeVersion : nil)
            } else { ImportExportsView(action: exportAction, model: model) }
        }
        .sheet(isPresented: $model.tempoOpen) { PracticeTempoView(model: model) }
        .sheet(isPresented: $model.editorOpen) { CadenzaEditorView(model: model) }
        .sheet(isPresented: $model.followingOpen) { FollowingView(model: model) }
        .sheet(isPresented: $model.utilityOpen, onDismiss: model.closeRecording) {
            RecordingView(model: model.recording, onClose: model.closeRecording)
        }
    }

    private func chooseScore(for action: ExportAction) {
        model.filePanelOpen = true
        defer { model.filePanelOpen = false }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "mscz") ?? .data]
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose score"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importSource = url
        exportAction = action
        model.importOpen = true
    }

    private var conductor: some View {
        VStack(spacing: 0) {
            if !model.clean { header }
            if let limitation = model.importLimitations, model.state != .running {
                Text("Play-along ready. " + limitation)
                    .font(.callout).foregroundStyle(.orange).padding(.horizontal).padding(.vertical, 4)
            }
            FollowingBanner(following: model.following)
            ConductorSurface(model: model).frame(maxWidth: .infinity, maxHeight: .infinity).frame(minHeight: 240)
                .overlay(alignment: .bottom) {
                    if model.state == .running {
                        TimelineView(.periodic(from: .now, by: 0.15)) { _ in
                            if let bpm = model.currentPlaybackBPM {
                                Text("\(Int(bpm.rounded())) BPM")
                                    .font(.system(size: 22, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(.primary)
                                    .accessibilityLabel("Playback tempo, \(Int(bpm.rounded())) beats per minute")
                                    .help("Up or Down Arrow adjusts playback by 1 BPM")
                            }
                        }
                        .padding(.bottom, 5)
                    }
                }
            if model.clean {
                HStack(spacing: 12) {
                    transportButtons
                    Divider().frame(height: 22)
                    measureControls
                    tempoButton
                    if !measureError.isEmpty { Text(measureError).font(.caption).foregroundStyle(.orange) }
                    Spacer()
                    libraryButton
                    Button("Show controls") { model.clean = false }.help("Show setup controls · H")
                }
                .disabled(model.shortcutsBlocked)
                .padding(.horizontal, 24).padding(.vertical, 12)
            } else { controls }
        }
        .background(Color(red: 0.035, green: 0.055, blue: 0.065))
        .tint(accent)
    }

    private var libraryButton: some View {
        Button(action: model.browseLibrary) { Label("Score library", systemImage: "books.vertical") }
            .disabled(!model.canBrowseLibrary)
            .help("Browse saved pieces · ⌘L")
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 20) {
            libraryButton
            VStack(alignment: .leading, spacing: 4) {
                Text("VIRTUAL CONDUCTOR").font(.system(size: 10, weight: .semibold, design: .rounded)).tracking(2.5).foregroundStyle(accent)
                Text(model.activePiece?.displayName ?? (model.museScore.connected ? model.museScore.name : (model.midiURL?.deletingPathExtension().lastPathComponent ?? "Your rehearsal, your entrance")))
                    .font(.system(size: 21, weight: .medium)).lineLimit(1).truncationMode(.middle)
            }
            Menu {
                ForEach(model.versions) { version in
                    Button { model.selectVersion(version) } label: {
                        if version == model.activeVersion { Label(version.name, systemImage: "checkmark") }
                        else { Text(version.name) }
                    }
                }
                Divider()
                Button("Switch to previous version") {
                    if let previous = model.previousVersion { model.selectVersion(previous) }
                }.disabled(model.previousVersion == nil)
                Divider()
                Button("Replace accompaniment WAV…") {
                    model.filePanelOpen = true
                    defer { model.filePanelOpen = false }
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.wav]
                    panel.prompt = "Replace WAV"
                    if panel.runModal() == .OK, let url = panel.url { model.replaceWAV(with: url) }
                }.disabled(model.activeVersion == nil || !editable || model.recording.recording)
                Button("Add revision…") {
                    model.pause()
                    chooseScore(for: .revision)
                }.disabled(model.activeVersion == nil || model.recording.recording)
                ForEach([ExportAction.add, .duplicate], id: \.self) { action in
                    Button(action.rawValue + "…") {
                        model.pause()
                        exportAction = action
                        model.importOpen = true
                    }.disabled((action != .add && model.prepared == nil) || (action == .duplicate && model.currentMusicXML == nil))
                }
            } label: {
                Text(model.activeVersion?.name ?? "Versions").lineLimit(1)
            }.fixedSize().disabled(model.shortcutsBlocked || [.starting, .loading].contains(model.state))
            Spacer(minLength: 12)
            HStack(spacing: 7) {
                Circle().fill(model.outputMissing || model.state == .error ? Color.orange : accent).frame(width: 6, height: 6)
                Text(stateTitle).font(.callout.weight(.medium))
            }.padding(.horizontal, 12).padding(.vertical, 8).background(.white.opacity(0.055), in: Capsule())
            Button { model.clean = true } label: { Image(systemName: "rectangle.compress.vertical") }
                .help("Hide controls · H")
            Button {
                model.clean = true
                NSApp.keyWindow?.toggleFullScreen(nil)
            } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }.help("Full screen")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 28).padding(.top, 20).padding(.bottom, 16)
    }

    @ViewBuilder private var transportButtons: some View {
        Button(action: model.state == .waiting ? model.cue : model.toggle) {
            Label(playTitle, systemImage: model.state == .running ? "pause.fill" : "play.fill")
                .frame(minWidth: 94).padding(.vertical, 4)
        }
        .buttonStyle(.borderedProminent)
        .disabled(model.prepared == nil || model.outputMissing || ![.ready, .running, .paused, .waiting, .finished].contains(model.state))
        Button("Reset", action: model.reset).disabled(model.prepared == nil || [.loading, .starting].contains(model.state))
    }

    @ViewBuilder private var measureControls: some View {
        Text("Start at measure")
        TextField("Measure", text: $startMeasureText)
            .frame(width: 64).textFieldStyle(.roundedBorder).monospacedDigit()
            .accessibilityLabel("Start at measure").focused($startMeasureFocused)
            .onChange(of: startMeasureText) { measureError = "" }
            .onSubmit(applyStartMeasure).disabled(!editable)
        Button("Go", action: applyStartMeasure).disabled(!editable)
            .help("Prepare a fresh start at this measure")
    }

    private var tempoButton: some View {
        Button("Set tempo…") { model.tempoOpen = true }.disabled(!editable)
            .help("Set BPM at a measure and beat")
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                transportButtons
                Spacer()
                Toggle("Clicks", isOn: $model.clicks).toggleStyle(.checkbox)
                Toggle("Guide", isOn: $model.guide).toggleStyle(.checkbox)
                Image(systemName: "speaker.wave.2").foregroundStyle(.secondary)
                Slider(value: $model.volume, in: 0...1).frame(width: 110).accessibilityLabel("Playback volume")
            }
            HStack(spacing: 10) {
                measureControls
                tempoButton
                Divider().frame(height: 22)
                Stepper(value: Binding(get: { model.preparation }, set: { model.preparation = $0; model.rebuild() }), in: 0...99) {
                    Text("Preparation: \(model.preparation) \(model.preparation == 1 ? "measure" : "measures")").monospacedDigit()
                }
                .fixedSize()
                .disabled(model.locked || [.paused, .waiting].contains(model.state))
                Spacer()
            }
            HStack(spacing: 10) {
                Picker("Audio output", selection: Binding(get: { model.outputID }, set: { model.outputID = $0; model.chooseOutput(remember: true) })) {
                    if !outputs.contains(where: { $0.id == model.outputID }) {
                        Text(model.outputID == 0 ? "Choose output" : "Selected output unavailable").tag(model.outputID)
                    }
                    ForEach(outputs) { device in Text(device.name).tag(device.id) }
                }
                .frame(maxWidth: 380)
                .disabled(model.locked)
                Button("Reconnect") { model.chooseOutput(remember: true) }
                    .disabled(model.locked || !outputs.contains(where: { $0.id == model.outputID }))
                    .help("Explicitly reconnect the selected output after an interruption")
                Button("Test output", action: model.testOutput).disabled(model.locked || model.outputMissing)
                Spacer()
                Text("Space · play/pause    ArrowRight · entrance / return")
                    .font(.caption).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 18) {
                    Picker("Solo staff", selection: Binding(get: { model.scorePreparation.selectedStaffID }, set: { model.selectSoloStaff($0) })) {
                        if let solo = model.activeVersion?.importedSolo, model.scorePreparation.staves.isEmpty {
                            Text(solo.name).tag(Optional(solo.reference))
                        } else { Text("Choose solo staff").tag(Optional<MusicXMLStaffID>.none) }
                        ForEach(model.scorePreparation.staves, id: \.id) { staff in
                            Text(staff.displayName).tag(Optional(staff.id))
                        }
                    }.frame(maxWidth: 380).disabled(model.scorePreparation.staves.isEmpty || model.activeVersion?.importedSolo != nil || model.locked)
                    Stepper(value: Binding(get: { model.longRestSetup.threshold }, set: { model.setLongRestThreshold($0) }), in: 1...Int.max) {
                        Text("Long rest: at least \(model.longRestSetup.threshold) full measures").monospacedDigit()
                    }.fixedSize().disabled(model.locked)
                    Spacer()
                }
                HStack {
                    Text(model.longRestSetup.availability).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(model.scorePreparation.following.enabled ? "Live following: on…" : "Live following…") {
                        model.followingOpen = true
                    }.disabled(!editable || model.state == .waiting)
                }
            }
            FollowingDiagnosticsControls(diagnostics: model.following.diagnostics, active: model.following.active)
            Rectangle().fill(.white.opacity(0.08)).frame(height: 1)
            HStack(spacing: 10) {
                Button("MuseScore rehearsal…") { model.pause(); museScoreOpen = true }.disabled(model.locked)
                Button("Load new exports…") { exportAction = .load; model.pause(); model.importOpen = true }
                    .disabled([.loading, .starting].contains(model.state))
                if model.activeVersion == nil {
                    Button("Reread exports", action: model.reload)
                        .disabled(model.midiURL == nil || model.wavURL == nil || [.loading, .starting].contains(model.state))
                }
                Spacer()
                Button("Pedal passages…") { model.editorOpen = true }.disabled(!editable)
                Button("Import browser settings…", action: model.importSettings).disabled(!editable)
                Button("Record interpretation…", action: model.openRecording)
                    .disabled(model.prepared == nil || [.loading, .starting].contains(model.state))
            }
            if let midi = model.midiURL, let wav = model.wavURL {
                HStack {
                    Text("MIDI: \(midi.lastPathComponent) · WAV: \(wav.lastPathComponent)")
                        .lineLimit(1).truncationMode(.middle).help("\(midi.path)\n\(wav.path)")
                    Spacer()
                    TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                        if model.state != .running, let practice = model.prepared?.practice { Text(String(format:"♩ = %.1f",practice.bpm(atQuarter: practice.quarter(at: model.elapsed())))).monospacedDigit() }
                    }
                }.font(.caption2).foregroundStyle(.secondary)
            }
            HStack(alignment: .top, spacing: 14) {
                Text(model.message).font(.caption).foregroundStyle(model.outputMissing || model.state == .error ? Color.orange : Color.secondary)
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                if !model.passages.isEmpty {
                    Text("\(model.passages.count) saved pedal \(model.passages.count == 1 ? "passage" : "passages")")
                        .font(.caption).foregroundStyle(accent).fixedSize()
                }
            }.frame(minHeight: 25, alignment: .top)
        }
        .disabled(model.shortcutsBlocked)
        .controlSize(.regular)
        .padding(.horizontal, 28).padding(.top, 20).padding(.bottom, 18)
        .background(Color(red: 0.07, green: 0.09, blue: 0.10))
    }

    private func applyStartMeasure() {
        if model.chooseStartMeasure(startMeasureText) {
            measureError = ""; startMeasureFocused = false
        } else {
            measureError = model.message
        }
    }
}

@MainActor
private struct ImportExportsView: View {
    let action: ExportAction
    @State private var name = ""
    @State private var piece = ScorePiece()
    private var addingPiece: Bool { action == .saveCurrent }
    private var needsScore: Bool { action != .load && !addingPiece }
    @ObservedObject var model: PerformanceModel
    @State private var midi: URL?
    @State private var wav: URL?
    @State private var musicXML: URL?
    private var validPair: Bool {
        guard let midi, let wav else { return false }
        return ["mid", "midi"].contains(midi.pathExtension.lowercased()) && wav.pathExtension.lowercased() == "wav"
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(action.rawValue).font(.title2.weight(.semibold))
            if addingPiece {
                PieceFields(piece: $piece)
                Text("A local copy of the exports will be saved with this movement.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if action != .load {
                LabeledContent("Version name") { TextField("Version name", text: $name).labelsHidden() }
            }
            if action != .duplicate && action != .saveCurrent {
                if action != .load {
                    Button(addingPiece ? "Choose export files…" : "Choose all three exports…", action: chooseSet).disabled(model.state == .loading)
                }
                fileRow("MIDI timing", url: midi) { chooseMIDI() }
                fileRow("WAV accompaniment", url: wav) { chooseWAV() }
                fileRow(needsScore ? "MusicXML score" : "MusicXML score (optional)", url: musicXML) { chooseMusicXML() }
                if !needsScore, musicXML != nil { Button("Remove MusicXML") { musicXML = nil } }
            }
            Text(model.message).font(.caption).foregroundStyle(model.state == .error ? Color.orange : Color.secondary)
                .textSelection(.enabled).frame(minHeight: 36, alignment: .topLeading)
            HStack {
                Button("Cancel") { model.importOpen = false }.keyboardShortcut(.cancelAction).disabled(model.state == .loading)
                Spacer()
                if model.state == .loading { ProgressView().controlSize(.small) }
                Button(addingPiece ? "Save piece" : action == .load ? "Load" : "Save version") {
                    guard let midi, let wav else { return }
                    if action == .load { model.load(midi: midi, wav: wav, musicXML: musicXML, scoreIdentity: musicXML) }
                    else if addingPiece {
                        model.addPiece(piece, versionName: name.trimmingCharacters(in: .whitespacesAndNewlines),
                                       midi: midi, wav: wav, musicXML: musicXML, savingCurrent: action == .saveCurrent)
                    }
                    else { model.addVersion(name: name.trimmingCharacters(in: .whitespacesAndNewlines), midi: midi, wav: wav, musicXML: musicXML, inherit: action != .add) }
                }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(!validPair || (needsScore && musicXML == nil) || (action != .load && name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) || (addingPiece && !piece.isNamed) || model.state == .loading)
            }
        }
        .padding(26).frame(width: 570)
        .interactiveDismissDisabled(model.state == .loading)
        .onAppear {
            if action == .load || action == .duplicate || action == .saveCurrent {
                midi = model.midiURL; wav = model.wavURL; musicXML = model.currentMusicXML
            }
            if addingPiece {
                name = "Original"
                if action == .saveCurrent { suggestPieceDetails() }
            }
            if action == .duplicate { name = (model.activeVersion?.name ?? "Rehearsal") + " copy" }
        }
    }
    private func fileRow(_ title: String, url: URL?, action: @escaping () -> Void) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.headline)
                Text(url?.lastPathComponent ?? "No file selected").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .help(url?.path ?? "")
            }
            Spacer()
            Button("Choose…", action: action).disabled(model.state == .loading)
        }.padding(14).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
    }
    private func chooseSet() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        let extensions = ["mid", "midi", "wav", "musicxml", "xml"]
        panel.allowedContentTypes = extensions.compactMap { UTType(filenameExtension: $0) }
        panel.message = addingPiece ? "Select one MIDI and one WAV, with optional matching MusicXML." : "Select the MIDI, WAV, and MusicXML from one export."
        guard panel.runModal() == .OK else { return }
        func file(_ extensions: [String]) -> URL? {
            panel.urls.first { extensions.contains($0.pathExtension.lowercased()) }
        }
        let score = file(["musicxml", "xml"])
        guard let timing = file(["mid", "midi"]), let audio = file(["wav"]),
              panel.urls.count == (score == nil ? 2 : 3), !needsScore || score != nil else {
            model.message = panel.message
            return
        }
        midi = timing; wav = audio; musicXML = score
        if addingPiece { suggestPieceDetails() }
        else if name.isEmpty { name = timing.deletingPathExtension().lastPathComponent }
    }

    private func suggestPieceDetails() {
        let suggested = ScorePiece.suggested(for: musicXML, fallback: midi)
        if piece.title.isEmpty { piece.title = suggested.title }
        if piece.composer.isEmpty { piece.composer = suggested.composer }
        if piece.movement.isEmpty { piece.movement = suggested.movement }
    }

    private func chooseMIDI() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "mid") ?? .data, UTType(filenameExtension: "midi") ?? .data]
        panel.prompt = "Choose MIDI"
        if panel.runModal() == .OK { midi = panel.url }
    }
    private func chooseMusicXML() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "musicxml") ?? .xml, .xml]
        panel.prompt = "Choose matching MusicXML"
        if panel.runModal() == .OK { musicXML = panel.url; if addingPiece { suggestPieceDetails() } }
    }
    private func chooseWAV() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "wav") ?? .audio]; panel.prompt = "Choose WAV"
        if panel.runModal() == .OK { wav = panel.url }
    }
}

@MainActor
private struct CadenzaEditorView: View {
    private struct Draft: Identifiable {
        let id = UUID()
        var startMeasure = "", startBeat = "", returnMeasure = "", returnBeat = ""
        init() {}
        init(_ passage: CadenzaPassage) {
            startMeasure = String(passage.startMeasure); startBeat = String(passage.startBeat)
            returnMeasure = String(passage.returnMeasure); returnBeat = String(passage.returnBeat)
        }
        func passage(index: Int) throws -> CadenzaPassage {
            guard let sm = Int(startMeasure), let sb = Double(startBeat), let rm = Int(returnMeasure), let rb = Double(returnBeat) else {
                throw MusicalError("Passage \(index + 1): choose whole measure numbers and numeric beats (for example, 1.5).")
            }
            return CadenzaPassage(startMeasure: sm, startBeat: sb, returnMeasure: rm, returnBeat: rb)
        }
    }
    @ObservedObject var model: PerformanceModel
    @State private var draft: [Draft] = []
    @State private var error = ""
    @State private var checking = false
    @State private var validationTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Pedal passages").font(.title2.weight(.semibold))
            Text("For an improvised cadenza, enter the start and return here. In Live following, choose Use pedal passages. Press Right Arrow at the orchestral entrance. Fractional beats are supported, such as 1.5.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if draft.isEmpty { Text("No pedal passages.").foregroundStyle(.secondary).padding(.vertical, 16) }
                    ForEach($draft) { $row in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Start").font(.caption).foregroundStyle(.secondary)
                                HStack { field("Measure", text: $row.startMeasure); field("Beat", text: $row.startBeat) }
                            }
                            Image(systemName: "arrow.right").foregroundStyle(.secondary).padding(.top, 18)
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Return").font(.caption).foregroundStyle(.secondary)
                                HStack { field("Measure", text: $row.returnMeasure); field("Beat", text: $row.returnBeat) }
                            }
                            Spacer()
                            Button(role: .destructive) { draft.removeAll { $0.id == row.id } } label: { Image(systemName: "trash") }
                                .help("Remove passage").padding(.top, 18)
                        }.padding(14).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                    }
                }.disabled(checking)
            }.frame(minHeight: 100, maxHeight: 320)
            Button("Add passage") { draft.append(Draft()) }.disabled(checking)
            Text(error).font(.caption).foregroundStyle(.orange).frame(minHeight: 28, alignment: .topLeading)
            HStack {
                Button("Cancel") { validationTask?.cancel(); model.editorOpen = false }.keyboardShortcut(.cancelAction)
                Spacer()
                if checking { ProgressView().controlSize(.small); Text("Checking accompaniment…").font(.caption).foregroundStyle(.secondary) }
                Button("Save passages", action: save).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(checking)
            }
        }
        .padding(26).frame(width: 620)
        .onAppear { draft = model.passages.map(Draft.init) }
        .onDisappear { validationTask?.cancel() }
    }
    private func field(_ prompt: String, text: Binding<String>) -> some View {
        TextField(prompt, text: text).textFieldStyle(.roundedBorder).frame(width: prompt == "Measure" ? 86 : 62)
            .accessibilityLabel(prompt)
    }
    private func save() {
        error = ""
        do {
            let values = try draft.enumerated().map { try $0.element.passage(index: $0.offset) }
            let compiled = try model.savePassages(values)
            guard let prepared = model.prepared else { return }
            checking = true
            validationTask = Task {
                let sounding = await Task.detached(priority: .userInitiated) { prepared.sounding(compiled) }.value
                guard !Task.isCancelled else { return }
                checking = false
                if !sounding.isEmpty {
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText = "Are you sure?"
                    let ranges = sounding.map { "Measure \($0.passage.startMeasure), beat \($0.passage.startBeat) → measure \($0.passage.returnMeasure), beat \($0.passage.returnBeat)" }.joined(separator: "\n")
                    alert.informativeText = "Orchestral accompaniment is detected in the measures designated as the cadenza.\n\n\(ranges)\n\nThe initial release can ring for up to three seconds, ending at the first quiet gap. Later audio is skipped. Quiet noise or reverberation may also trigger this sound-level check. Cancel to revise the boundaries, or save anyway."
                    alert.addButton(withTitle: "Cancel")
                    alert.addButton(withTitle: "Save anyway")
                    guard alert.runModal() == .alertSecondButtonReturn else { return }
                }
                do { try model.commitPassages(values) }
                catch { self.error = error.localizedDescription; model.message = error.localizedDescription }
            }
        } catch { self.error = error.localizedDescription; model.message = error.localizedDescription }
    }
}
