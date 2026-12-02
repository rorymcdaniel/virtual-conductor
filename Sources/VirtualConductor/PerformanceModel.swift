import SwiftUI
import AVFoundation
import CryptoKit
import ConductorCore

struct ConductorSnapshot {
    let time: Double
    let segmentStart: Double
    let timing: PerformanceTiming?
    let state: PerformanceState
}
enum PerformanceState: String { case empty, loading, ready, starting, running, paused, waiting, finished, interrupted, error }

@MainActor final class PerformanceModel: ObservableObject {
    private struct RehearsalLocation: Codable {
        let midi: URL
        let wav: URL
        let musicXML: URL?
        let scoreIdentity: URL?
        let midiFingerprint: String?

        func refersToSameScore(as other: Self) -> Bool {
            midi == other.midi || (scoreIdentity != nil && scoreIdentity == other.scoreIdentity)
        }
    }
    private static let recentRehearsalKey = "recent-rehearsal-v1"

    @Published var state: PerformanceState = .empty
    @Published var message = "Choose matching MIDI and WAV exports to begin."
    @Published var devices: [AudioDevice] = []
    @Published var outputID: UInt32 = 0
    @Published var outputMissing = false
    @Published var preparation = 2
    @Published var clicks = false { didSet { audio.clicksEnabled = clicks } }
    @Published var volume = 0.7 { didSet { audio.volume = Float(volume) } }
    @Published var clean = false
    @Published var guide = false
    @Published var utilityOpen = false
    @Published var editorOpen = false
    @Published var tempoOpen = false
    @Published var followingOpen = false
    @Published var importOpen = false
    @Published var filePanelOpen = false
    @Published var midiURL: URL?
    @Published var wavURL: URL?
    @Published var passages: [CadenzaPassage] = []
    @Published var fingerprint = ""
    @Published var prepared: PreparedPerformance?
    @Published private(set) var scorePreparation: ScorePreparation {
        didSet { longRestSetup.update(from: scorePreparation) }
    }
    @Published private(set) var longRestSetup = LongRestSetup()
    private var rehearsalLocation: RehearsalLocation?
    private let defaults: UserDefaults
    private let takeLibrary: TakeLibrary
    let audio = PerformanceAudio()
    let following: LiveFollowing
    let museScore = MuseScoreLink()
    lazy var recording: RecordingModel = {
        let model = RecordingModel(audio: audio, library: takeLibrary, defaults: defaults)
        model.museScore = museScore
        model.onKeep = { [weak self] files in self?.load(midi: files.midi, wav: files.wav, musicXML: files.musicXML, scoreIdentity: self?.rehearsalLocation?.scoreIdentity, preservingTake: true) }
        return model
    }()
    private var run: UInt64 = 0
    private var position = 0.0
    private var segmentStart = 0.0
    private var segmentEnd = 0.0
    private var passageIndex = 0
    private var clockTimer: Timer?
    private var deviceTimer: Timer?
    private var observers: [NSObjectProtocol] = []
    private let settings: CadenzaSettings
    var locked: Bool { [.running,.starting,.loading].contains(state) }
    var shortcutsBlocked: Bool { utilityOpen || tempoOpen || editorOpen || followingOpen || importOpen || filePanelOpen }
    init(defaults: UserDefaults = .standard, takeLibrary: TakeLibrary = TakeLibrary(), cadenzaSettings: CadenzaSettings = CadenzaSettings()) {
        self.defaults = defaults; self.takeLibrary = takeLibrary
        settings = cadenzaSettings
        scorePreparation = ScorePreparation(defaults: defaults)
        following = LiveFollowing(defaults: defaults)
        refreshDevices()
        if let uid = defaults.string(forKey: "performance-output-uid") {
            outputID = devices.first(where: { $0.output && $0.uid == uid })?.id ?? 0
            outputMissing = outputID == 0
        } else {
            outputID = AudioDevices.defaultID(input: false)
        }
        following.inputID = followingInputID()
        following.completed = { [weak self] in
            guard let self else { return }
            self.position = self.following.position; self.state = .finished; self.message = "Finished."
        }
        following.failed = { [weak self] text in
            guard let self else { return }
            self.position = self.following.position; self.state = .paused; self.message = text
        }
        audio.interrupted = { [weak self] in self?.interrupt("Audio configuration changed. Select an output before resuming.") }
        clockTimer = Timer.scheduledTimer(withTimeInterval: 0.015, repeats: true) { [weak self] _ in Task { @MainActor in self?.advanceBoundary() } }
        deviceTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in Task { @MainActor in self?.refreshDevices() } }
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in Task { @MainActor in self?.suspend("Mac is sleeping."); self?.interrupt("Mac slept. Reconnect the output before resuming.") } })
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in Task { @MainActor in self?.suspend("Display configuration changed.") } })
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didHideNotification, object: nil, queue: .main) { [weak self] _ in Task { @MainActor in self?.suspend("Application hidden.") } })
        observers.append(NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object:nil, queue:.main) { [weak self] note in
            // The observer is delivered synchronously on the main queue.
            MainActor.assumeIsolated {
                guard let window = note.object as? NSWindow, window.title == "Virtual Conductor" else { return }
                self?.suspend("Performance window closed."); self?.audio.shutdown()
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didMiniaturizeNotification, object: nil, queue: .main) { [weak self] _ in Task { @MainActor in self?.suspend("Performance window minimized.") } })
    }
    func refreshDevices() {
        do {
            devices = try AudioDevices.list()
            if let selected = audio.device, !devices.contains(where: { $0.id == selected.id && $0.uid == selected.uid && $0.output }) { interrupt("Selected output disconnected. Choose an available output explicitly.") }
            if audio.device != nil && !audio.ready && state != .loading { interrupt("Output interrupted. Choose an available output explicitly.") }
        } catch { message = error.localizedDescription }
    }
    func chooseOutput(remember: Bool = false) {
        guard !locked else { return }
        guard let device = devices.first(where: { $0.id == outputID && $0.output }) else {
            outputMissing = true; message = "Selected output is unavailable. Choose an available device explicitly."; return
        }
        do {
            audio.stop(); recording.stopPlayback()
            let format = prepared?.source.format ?? AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
            try audio.configure(device: device, format: format)
            outputMissing = false
            if remember { defaults.set(device.uid, forKey: "performance-output-uid") }
            if state == .interrupted { state = position == 0 ? .ready : .paused }
            message = "Output: \(device.name). Use Test output to check the route."
        } catch { outputMissing = true; message = error.localizedDescription }
    }
    func followingInputID() -> UInt32 {
        if let uid = defaults.string(forKey: "following-input-uid") {
            return devices.first(where: { $0.input && $0.uid == uid })?.id ?? 0
        }
        return AudioDevices.defaultID(input: true)
    }

    private var recentRehearsal: RehearsalLocation? {
        guard let data = defaults.data(forKey: Self.recentRehearsalKey) else { return nil }
        return try? JSONDecoder().decode(RehearsalLocation.self, from: data)
    }

    func restoreRehearsal() {
        guard state == .empty, let location = recentRehearsal else { return }
        load(midi: location.midi, wav: location.wav, musicXML: location.musicXML, scoreIdentity: location.scoreIdentity)
    }

    func testOutput() { guard !locked else { return }; do { if !audio.ready { chooseOutput() }; try audio.testTone() } catch { message = error.localizedDescription } }
    func load(midi: URL, wav: URL, musicXML: URL? = nil, scoreIdentity: URL? = nil, preservingTake: Bool = false, linked: Bool = false) {
        guard recording.preserveCurrentTake() else { message = recording.saveMessage; return }
        if !preservingTake && !linked { museScore.disconnect() }
        run &+= 1; let token = run
        let scoreToken = scorePreparation.beginLoading()
        following.stop(); audio.stop(); recording.close(); state = .loading; message = "Reading exports and preparing audio…"
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    let data = try Data(contentsOf: midi)
                    let parsed = try MIDIFile(data: data)
                    let fingerprint = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                    let score = ScorePreparation.Loaded(musicXML: musicXML, identity: scoreIdentity, midi: parsed,
                                                        midiFingerprint: fingerprint, keptTiming: preservingTake)
                    return (midi: score.midi, source: try PreparedPerformance.load(wav), fingerprint: fingerprint, score: score)
                }.value
                guard token == run else { return }
                var saved: [CadenzaPassage] = []; var warning = ""
                do { saved = preservingTake ? passages : try settings.load(fingerprint: result.fingerprint); _ = try compileCadenzas(saved,midi:result.midi,audioDuration:Double(result.source.frameLength)/result.source.format.sampleRate) }
                catch { warning = " Saved settings could not load: \(error.localizedDescription)"; saved = [] }
                let boundaries = result.midi.practiceTempoBoundaries(score: result.score.score)
                var edits = PracticeTempo.Edits()
                do {
                    let saved = try savedTempoEdits(for: result.fingerprint)
                    _ = try result.midi.applyingTempoMarks(saved.marks, boundaries: boundaries, deleted: saved.deleted)
                    edits = saved
                } catch { warning += " Saved practice tempos could not load." }
                let prep = preparation, values = saved, tempoEdits = edits
                let new = try await Task.detached { try PreparedPerformance(midi:result.midi,source:result.source,preparation:prep,passages:values,tempoMarks:tempoEdits.marks,tempoBoundaries:boundaries,deletedTempos:tempoEdits.deleted) }.value
                guard token == run else { return }
                scorePreparation.finishLoading(result.score, generation: scoreToken)
                let location = RehearsalLocation(midi: midi.standardizedFileURL, wav: wav.standardizedFileURL,
                                                 musicXML: musicXML?.standardizedFileURL, scoreIdentity: scoreIdentity?.standardizedFileURL,
                                                 midiFingerprint: result.fingerprint)
                var tempoNotice = ""
                if edits.isEmpty, let previous = rehearsalLocation ?? recentRehearsal,
                   previous.refersToSameScore(as: location), let oldKey = previous.midiFingerprint,
                   oldKey != result.fingerprint, let oldEdits = try? savedTempoEdits(for: oldKey), !oldEdits.isEmpty {
                    tempoNotice = " Using this export’s score tempos. Your practice tempo edits are saved with the previous export."
                }
                rehearsalLocation = location
                if let data = try? JSONEncoder().encode(location) {
                    defaults.set(data, forKey: Self.recentRehearsalKey)
                }
                if preservingTake, warning.isEmpty, !saved.isEmpty, result.fingerprint != fingerprint {
                    do { try settings.save(saved, fingerprint: result.fingerprint) }
                    catch { warning = " Kept cadenza settings could not be saved: \(error.localizedDescription)" }
                }
                following.clearLastFollowedTempo(); prepared = new; fingerprint = result.fingerprint; passages = saved; midiURL = midi; wavURL = wav
                if preservingTake { recording.refreshLinkedScore(result.midi, fingerprint: result.fingerprint); if utilityOpen { recording.open() } }
                else { recording.setScore(result.midi, fingerprint:result.fingerprint) }
                position = 0; segmentStart = 0; passageIndex = 0; state = .ready
                if !outputMissing { chooseOutput() }
                message = "\(result.midi.measures) measures · opening ♩ = \(String(format:"%.1f",new.practice.planned.openingBPM)). Ready.\(warning)\(tempoNotice)"
                if new.duration + 0.1 < new.midi.duration { message += " Audio ends before MIDI; check the matching exports." }
                importOpen = false
            } catch { guard token == run else { return }; scorePreparation.failLoading(generation: scoreToken); state = .error; message = "Could not load exports: \(error.localizedDescription)" }
        }
    }
    func reload() {
        guard let location = rehearsalLocation else { return }
        load(midi: location.midi, wav: location.wav, musicXML: location.musicXML,
             scoreIdentity: location.scoreIdentity, linked: museScore.connected)
    }
    func selectSoloStaff(_ id: MusicXMLStaffID?) { scorePreparation.selectStaff(id) }
    func setLongRestThreshold(_ value: Int) { longRestSetup.setThreshold(value, preparation: scorePreparation) }
    @discardableResult func chooseStartMeasure(_ text: String) -> Bool {
        guard !locked, let prepared else { return false }
        guard let measure = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1...prepared.midi.measures).contains(measure) else {
            message = "Choose a whole start measure from 1 to \(prepared.midi.measures)."
            return false
        }
        rebuild(startMeasure: measure)
        return true
    }
    private func savedTempoEdits(for fingerprint: String) throws -> PracticeTempo.Edits {
        guard let data = defaults.data(forKey: "practice-tempos-" + fingerprint) else { return .init() }
        let decoder = JSONDecoder()
        if let edits = try? decoder.decode(PracticeTempo.Edits.self, from: data) { return edits }
        return try PracticeTempo.Edits(marks: decoder.decode([PracticeTempoMark].self, from: data))
    }

    func saveTempoMarks(_ marks: [PracticeTempoMark]) throws {
        try saveTempoEdits(.init(marks: marks, deleted: prepared?.practice.deleted ?? []))
    }

    func saveTempoEdits(_ edits: PracticeTempo.Edits) throws {
        guard !locked, let prepared, !fingerprint.isEmpty else { throw MusicalError("Pause playback before editing practice tempo.") }
        let updated = try PracticeTempo(timing: prepared.timing, marks: edits.marks, boundaries: prepared.practice.boundaries, deleted: edits.deleted)
        let data = try JSONEncoder().encode(updated.edits)
        defaults.set(data, forKey: "practice-tempos-" + fingerprint)
        objectWillChange.send()
        prepared.practice = updated
        message = "Practice tempos saved for this score."
    }

    var tempoEditorQuarter: Double {
        guard let prepared else { return 0 }
        guard state == .paused || state == .waiting || state == .interrupted, position >= prepared.timing.prepSeconds else {
            return prepared.timing.startQuarter
        }
        return max(0, min(ceil(prepared.midi.endQuarter) - 1, floor(prepared.practice.quarter(at: position) + 1e-8)))
    }

    func reset() {
        prepared?.manualTempo = nil
        run &+= 1; following.stop(); audio.stop(); audio.setRate(1); position = 0; segmentStart = 0; passageIndex = 0
        state = prepared == nil ? .empty : .ready
        message = prepared.map { "Ready at measure \($0.timing.startMeasure). One upbeat precedes preparation." } ?? "Choose matching MIDI and WAV exports."
    }
    func rebuild(passages values: [CadenzaPassage]? = nil, startMeasure: Int? = nil) {
        guard let old = prepared else { return }
        let selected = values ?? passages, prep = preparation, start = startMeasure ?? old.timing.startMeasure
        run &+= 1; let token = run; following.stop(); audio.stop(); state = .loading
        let tempoEdits = old.practice.edits, boundaries = old.practice.boundaries
        Task {
            do {
                let new = try await Task.detached { try PreparedPerformance(midi:old.midi,source:old.source,preparation:prep,passages:selected,startMeasure:start,tempoMarks:tempoEdits.marks,tempoBoundaries:boundaries,deletedTempos:tempoEdits.deleted) }.value
                guard token == run else { return }
                prepared = new; passages = selected; reset()
            } catch { guard token == run else { return }; state = .error; message = error.localizedDescription }
        }
    }
    func elapsed(host: Double = PerformanceAudio.hostSeconds) -> Double {
        if following.active { return following.position }
        return state == .running ? min(segmentEnd,max(segmentStart,audio.position(host: host))) : position
    }
    var currentPlaybackBPM: Double? {
        guard state == .running, !following.canCue, let prepared else { return nil }
        let quarter = prepared.practice.quarter(at: elapsed())
        return prepared.midi.tempo(atQuarter: quarter) * audio.playbackRate
    }

    @discardableResult
    func nudgeTempo(by bpm: Double) -> Bool {
        guard !shortcutsBlocked, state == .running, !following.canCue, let prepared else { return false }
        let now = PerformanceAudio.hostSeconds
        guard !prepared.practice.isFixed(atQuarter: prepared.practice.quarter(at: elapsed(host: now))) else { return false }
        audio.setRate(prepared.nudgeTempo(by: bpm, at: elapsed(host: now), currentRate: audio.playbackRate, time: now))
        return true
    }

    func snapshot(displayHost: Double) -> ConductorSnapshot { ConductorSnapshot(time:elapsed(host:displayHost),segmentStart:segmentStart,timing:prepared?.timing,state:state) }
    func advanceBoundary() {
        if following.active { following.tick(); return }
        guard state == .running, let prepared else { return }
        let at = audio.position()
        let rate = prepared.playbackRate(at: at)
        if audio.playbackRate != rate { audio.setRate(rate) }
        if at >= segmentEnd {
            position = segmentEnd
            if passageIndex < prepared.passages.count { state = .waiting; message = "Cadenza — press ArrowRight at the orchestral entrance." }
            else { audio.stop(); state = .finished; message = "Finished." }
        }
    }
    func pause() {
        advanceBoundary()
        // The conducting clock already waits here, but its release may still
        // sound. Silence it without losing the pending pedal return.
        if state == .waiting { audio.stop(); return }
        if state == .running { position = elapsed(); run &+= 1; following.stop(); audio.stop(); state = .paused }
    }
    func toggle() {
        guard !shortcutsBlocked, !outputMissing else { return }
        advanceBoundary()
        if state == .running || state == .waiting { pause(); return }
        guard let prepared, [.ready,.paused,.finished].contains(state) else { return }
        if state == .finished { reset() }
        if scorePreparation.following.enabled { startFollowing(prepared); return }
        let start = position, index = passageIndex
        let end = prepared.segments[index].end
        run &+= 1; let token = run; state = .starting
        Task {
            do {
                let segment: AudioSegment
                if abs(start-prepared.segments[index].position) < 1e-8 { segment = prepared.segments[index] }
                else {
                    let release = index < prepared.passages.count ? PreparedPerformance.cadenzaReleaseEnd(prepared.passages[index], timing: prepared.timing) : nil
                    segment = try await Task.detached { try PreparedPerformance.makeSegment(source:prepared.source,timing:prepared.timing,position:start,end:end,ringOutUntil:release) }.value
                }
                guard token == run else { return }
                try begin(segment,immediate:false)
            } catch { guard token == run else { return }; state = .paused; message = error.localizedDescription }
        }
    }
    private func begin(_ segment: AudioSegment, immediate: Bool) throws {
        audio.setRate(prepared?.playbackRate(at: segment.position) ?? 1)
        try audio.play(segment,immediate:immediate)
        segmentStart = segment.position; position = segment.position; segmentEnd = segment.end; state = .running
        message = "Performing."
    }
    func cue() {
        guard !shortcutsBlocked, !outputMissing else { return }
        if following.active { following.tick(); following.cue(); return }
        advanceBoundary()
        guard state == .waiting, let prepared, audio.ready else { return }
        do { try begin(prepared.segments[passageIndex+1],immediate:true); passageIndex += 1 }
        catch { message = error.localizedDescription }
    }
    func interrupt(_ text: String) {
        if state == .running { position = elapsed() }
        run &+= 1; following.stop(); audio.shutdown(); recording.stopPlayback(); outputMissing = true
        if state != .waiting && prepared != nil { state = .interrupted }
        message = text
    }
    func suspend(_ reason: String) {
        pause()
        if state == .starting { run &+= 1; following.stop(); state = .paused; audio.stop() }
        closeRecording(); message = reason + " Resume explicitly when ready."
    }
    func openRecording() {
        pause()
        if state == .starting { run &+= 1; following.stop(); state = .paused }
        audio.stop(); utilityOpen = true; recording.open()
    }
    func closeRecording() { recording.close(); utilityOpen = false }
    func followingPlan(configuration draft: FollowingConfiguration? = nil) throws -> FollowingPlan {
        let configuration = draft ?? scorePreparation.following
        guard let score = scorePreparation.score else {
            throw MusicalError(scorePreparation.unavailableReason ?? "Choose matching MusicXML for live following.")
        }
        guard let solo = configuration.solo, let prepared else {
            throw MusicalError("Load matching MusicXML and choose your solo staff before enabling live following.")
        }
        return try FollowingPlan(score: score, solo: solo, waits: configuration.waits, freePassages: configuration.freePassages,
                                 cadenzas: prepared.passages, followWrittenCadenzas: configuration.followWrittenCadenzas)
    }
    func saveFollowing(_ values: FollowingConfiguration, tolerance: Double, inputID: UInt32? = nil) throws {
        if values.enabled || !values.waits.isEmpty || !values.freePassages.isEmpty { _ = try followingPlan(configuration: values) }
        guard tolerance.isFinite, (0...75).contains(tolerance) else { throw MusicalError("Choose a tempo tolerance from 0–75%.") }
        let input = inputID.flatMap { id in devices.first(where: { $0.input && $0.id == id }) }
        // Zero is the picker placeholder when the saved interface is disconnected.
        let keepingSavedInput = inputID == 0 && scorePreparation.following.enabled && defaults.string(forKey: "following-input-uid") != nil
        if values.enabled, inputID != nil, input == nil, !keepingSavedInput {
            throw MusicalError("Choose an available microphone before enabling live following.")
        }
        try scorePreparation.saveFollowing(values)
        if let input {
            defaults.set(input.uid, forKey: "following-input-uid")
            following.inputID = input.id
        }
        following.tolerance = tolerance
        followingOpen = false; reset()
    }
    private func startFollowing(_ prepared: PreparedPerformance) {
        do {
            let plan = try followingPlan()
            let reportMeasures = scorePreparation.following.reportMeasures
            let input = followingInputID()
            guard input != 0 else { throw MusicalError("The selected microphone is unavailable. Reconnect it or choose an input in Live following.") }
            following.inputID = input
            run &+= 1; let token = run; let start = position
            state = .starting; message = "Preparing live following and microphone…"
            Task {
                do {
                    try await following.start(prepared: prepared, plan: plan, audio: audio, position: start, reportMeasures: reportMeasures)
                    guard token == run else { return }
                    segmentStart = start; state = .running
                    message = "Live following · headphones · Right Arrow releases waits or cues a solo return."
                } catch {
                    guard token == run else { return }
                    following.stop(); state = .paused; message = error.localizedDescription
                }
            }
        } catch { message = error.localizedDescription }
    }
    func savePassages(_ values: [CadenzaPassage]) throws -> [CompiledCadenza] {
        guard let prepared else { return [] }
        return try compileCadenzas(values,midi:prepared.midi,audioDuration:prepared.duration)
    }
    func commitPassages(_ values: [CadenzaPassage]) throws {
        try settings.save(values,fingerprint:fingerprint); editorOpen = false; rebuild(passages:values)
    }
    func importSettings() {
        guard let prepared else { return }
        filePanelOpen = true; defer { filePanelOpen = false }
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json]; panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            do { let values = try settings.importBridge(data:Data(contentsOf:url),fingerprint:fingerprint,midi:prepared.midi,audioDuration:prepared.duration); rebuild(passages:values) }
            catch { message = error.localizedDescription }
        }
    }
}
