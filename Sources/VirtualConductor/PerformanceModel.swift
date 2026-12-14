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
    @Published var preparation = 2 { didSet { remember(preparation, "preparation") } }
    @Published var clicks = false { didSet { audio.clicksEnabled = clicks; remember(clicks, "clicks") } }
    @Published var volume = 0.7 { didSet { audio.volume = Float(volume); remember(volume, "volume") } }
    @Published var clean = false
    @Published var guide = false { didSet { remember(guide, "guide") } }
    @Published var utilityOpen = false
    @Published var editorOpen = false
    @Published var patternOpen = false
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
    @Published private(set) var importLimitations: String?
    @Published private(set) var importedFollowingAvailable = true
    @Published private(set) var longRestSetup = LongRestSetup()
    private var rehearsalLocation: RehearsalLocation?
    @Published private(set) var library = ScoreLibrary()
    @Published var libraryOpen = false
    @Published var libraryError: String?
    var activePiece: ScorePiece? { library.piece(for: activeVersion) }
    var versions: [RehearsalVersion] { library.versions(in: activePiece) }
    var unfiledVersions: [RehearsalVersion] { library.versions(in: nil) }
    private static let libraryKey = "score-library-v1"
    private var libraryReadable = true
    @Published private(set) var activeVersion: RehearsalVersion?
    @Published private(set) var previousVersion: RehearsalVersion?
    private let versionRoot: URL
    private var passageStore: CadenzaSettings { activeVersion?.cadenzas ?? settings }
    private let defaults: UserDefaults
    private let takeLibrary: TakeLibrary
    let audio = PerformanceAudio()
    let following: LiveFollowing
    let museScore = MuseScoreLink()
    lazy var recording: RecordingModel = {
        let model = RecordingModel(audio: audio, library: takeLibrary, defaults: defaults)
        model.rehearsalTiming = { [weak self] in self?.prepared?.timing }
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
    var shortcutsBlocked: Bool { libraryOpen || utilityOpen || patternOpen || tempoOpen || editorOpen || followingOpen || importOpen || filePanelOpen }
    init(defaults: UserDefaults = .standard, takeLibrary: TakeLibrary = TakeLibrary(), cadenzaSettings: CadenzaSettings = CadenzaSettings(), versionRoot: URL? = nil) {
        self.defaults = defaults; self.takeLibrary = takeLibrary
        self.versionRoot = versionRoot ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("VirtualConductor/Versions")
        do {
            if let data = defaults.data(forKey: Self.libraryKey) {
                library = try JSONDecoder().decode(ScoreLibrary.self, from: data)
            } else if let data = defaults.data(forKey: "rehearsal-versions") {
                library = ScoreLibrary(versions: try JSONDecoder().decode([RehearsalVersion].self, from: data))
            }
        } catch {
            libraryReadable = false
            libraryError = "The saved score catalog could not be read. Your exports are still on disk."
        }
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

    var currentMusicXML: URL? { rehearsalLocation?.musicXML }

    private var recentRehearsal: RehearsalLocation? {
        guard let data = defaults.data(forKey: Self.recentRehearsalKey) else { return nil }
        return try? JSONDecoder().decode(RehearsalLocation.self, from: data)
    }

    func restoreRehearsal(archiveLegacy: Bool = false) {
        guard state == .empty, let location = recentRehearsal else { return }
        if let version = library.versions.first(where: { $0.midi == location.midi }) {
            selectVersion(version)
            return
        }
        if archiveLegacy, library.versions.isEmpty, location.musicXML != nil {
            load(midi: location.midi, wav: location.wav, musicXML: location.musicXML, scoreIdentity: location.scoreIdentity,
                 newVersionName: location.midi.deletingPathExtension().lastPathComponent, migrating: true)
            return
        }
        load(midi: location.midi, wav: location.wav, musicXML: location.musicXML, scoreIdentity: location.scoreIdentity)
    }

    private func remember(_ value: Any, _ setting: String) {
        guard let version = activeVersion else { return }
        defaults.set(value, forKey: version.settingsKey + "-" + setting)
    }

    private func preference<T>(_ setting: String, for version: RehearsalVersion?, fallback: T) -> T {
        guard let version else { return fallback }
        return defaults.object(forKey: version.settingsKey + "-" + setting) as? T ?? fallback
    }

    var canBrowseLibrary: Bool {
        !shortcutsBlocked && !recording.recording && state != .starting && state != .loading
    }

    @Published var showingSetlists = false
    @Published var selectedSetlistID: UUID?
    @Published private(set) var activeEntryID: UUID?

    func saveSetlist(_ list: Setlist) -> Bool {
        var list = list
        list.name = list.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !list.name.isEmpty, !list.entries.isEmpty else { return false }
        var updated = library
        if let index = updated.setlists.firstIndex(where: { $0.id == list.id }) {
            updated.setlists[index] = list
        } else {
            updated.setlists.append(list)
        }
        do {
            try publish(updated)
            selectedSetlistID = list.id
            libraryError = nil
            return true
        } catch { libraryError = error.localizedDescription; return false }
    }

    func deleteSetlist(_ list: Setlist) {
        var updated = library
        updated.setlists.removeAll { $0.id == list.id }
        do {
            try publish(updated)
            selectedSetlistID = updated.setlists.first?.id
        } catch { libraryError = error.localizedDescription }
    }

    var activeSetlist: Setlist? {
        guard let activeEntryID else { return nil }
        return library.setlists.first { list in
            list.entries.contains { $0.id == activeEntryID && $0.pieceID == activePiece?.id }
        }
    }

    var activeIndex: Int? {
        activeSetlist?.entries.firstIndex { $0.id == activeEntryID }
    }

    func showOverview() {
        guard canBrowseLibrary, let list = activeSetlist else { return }
        browseLibrary()
        selectedSetlistID = list.id
        showingSetlists = true
    }

    func moveInSetlist(_ step: Int) {
        guard canBrowseLibrary, let list = activeSetlist, let index = activeIndex,
              list.entries.indices.contains(index + step) else { return }
        pause()
        openEntry(list.entries[index + step])
    }

    @Published var missingVersion: RehearsalVersion?
    var repairEntryID: UUID?

    func openEntry(_ entry: Setlist.Entry) {
        guard let piece = library.piece(for: entry), let version = library.preferredVersion(in: piece) else {
            showOverview()
            libraryError = "This piece has no saved revision."
            return
        }
        if !version.missingExports.isEmpty {
            showOverview()
            repairEntryID = entry.id
            missingVersion = version
            return
        }
        openFromLibrary(version, entryID: entry.id)
    }

    func browseLibrary() {
        guard canBrowseLibrary else { return }
        pause()
        showingSetlists = false
        libraryOpen = true
    }

    func startInLibrary() {
        libraryOpen = true
        // Opening a shelf of saved pieces does not require decoding any WAV.
        if let recentRehearsal, !library.versions.contains(where: { $0.midi == recentRehearsal.midi }) {
            restoreRehearsal()
        }
    }

    var lastOpenedVersion: RehearsalVersion? {
        if let activeVersion { return activeVersion }
        guard let location = recentRehearsal else { return nil }
        return library.versions.first { $0.midi == location.midi }
    }

    func savedStart(for version: RehearsalVersion) -> Int? {
        defaults.object(forKey: version.settingsKey + "-startMeasure") as? Int
    }

    private func publish(_ updated: ScoreLibrary) throws {
        guard libraryReadable else { throw MusicalError("The saved score catalog could not be read.") }
        defaults.set(try JSONEncoder().encode(updated), forKey: Self.libraryKey)
        library = updated
    }

    func editPiece(_ piece: ScorePiece) -> Bool {
        guard piece.isNamed, let index = library.pieces.firstIndex(where: { $0.id == piece.id }) else { return false }
        var updated = library
        updated.pieces[index].title = piece.title
        updated.pieces[index].composer = piece.composer
        updated.pieces[index].movement = piece.movement
        do { try publish(updated); return true }
        catch { libraryError = error.localizedDescription; return false }
    }

    func fileVersions(_ ids: Set<UUID>, under piece: ScorePiece) -> Bool {
        guard state != .loading, piece.isNamed, !ids.isEmpty,
              ids.isSubset(of: Set(unfiledVersions.map(\.id))) else { return false }
        var updated = library
        updated.file(unfiledVersions.map(\.id).filter(ids.contains), under: piece, preferred: lastOpenedVersion?.id)
        do {
            try publish(updated)
            if !versions.contains(where: { $0 == previousVersion }) { previousVersion = nil }
            return true
        } catch { libraryError = error.localizedDescription; return false }
    }

    func openFromLibrary(_ version: RehearsalVersion, repairFrom folder: URL? = nil, entryID: UUID? = nil) {
        guard !recording.recording, state != .loading, state != .starting else { return }
        if version == activeVersion, prepared != nil, folder == nil, version.missingExports.isEmpty {
            reset()
            activeEntryID = entryID
            libraryError = nil
            libraryOpen = false
            return
        }
        load(midi: version.midi, wav: version.wav, musicXML: version.musicXML,
             version: version, fromLibrary: true, repairFolder: folder, entryID: entryID)
    }

    func addPiece(_ piece: ScorePiece, versionName: String, midi: URL, wav: URL, musicXML: URL?, savingCurrent: Bool) {
        guard piece.isNamed, !versionName.isEmpty, state != .loading, !recording.recording else { return }
        load(midi: midi, wav: wav, musicXML: musicXML, newVersionName: versionName, inherit: savingCurrent,
             newPiece: piece, fromLibrary: true)
    }

    func previousSolo(in draft: MuseScoreImport) -> ImportedSolo? {
        let staves = scorePreparation.staves
        let name = staves.first { $0.id == scorePreparation.selectedStaffID }?.displayName
        let unique = staves.filter { $0.displayName == name }.count == 1 ? name : nil
        return ImportedSolo.previous(in: draft.parts, saved: activeVersion?.importedSolo, uniquePreviousName: unique)
    }

    func importScore(_ draft: MuseScoreImport, solo: ImportedSolo, destination: ScoreImportDestination, name: String) async throws {
        guard !locked, !recording.recording, !name.isEmpty else {
            throw MusicalError("Pause playback and enter a revision name before preparing.")
        }
        let piece: ScorePiece?
        let inherit: Bool
        switch destination {
        case .piece(let newPiece):
            guard newPiece.isNamed else { throw MusicalError("Enter the work title.") }
            piece = newPiece
            inherit = false
        case .revision(let previous, let samePart):
            guard activeVersion == previous else { throw MusicalError("Open the preceding revision first.") }
            guard !versions.contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
                throw MusicalError("Choose a different revision name.")
            }
            piece = nil
            inherit = samePart
        }
        let previousID = activeVersion?.id
        try await draft.render(solo)
        try Task.checkCancellation()
        guard previousID == activeVersion?.id else { throw MusicalError("The active rehearsal changed during preparation.") }
        await load(midi: draft.files.midi, wav: draft.files.wav, musicXML: draft.files.musicXML,
                   newVersionName: name, inherit: inherit, newPiece: piece, fromLibrary: true, importedSolo: solo)?.value
        withExtendedLifetime(draft) {}
        guard activeVersion?.id != previousID, activeVersion?.importedSolo == solo else { throw MusicalError(message) }
    }

    func selectVersion(_ version: RehearsalVersion) {
        guard !recording.recording, state != .loading, version != activeVersion else { return }
        load(midi: version.midi, wav: version.wav, musicXML: version.musicXML, version: version)
    }

    func replaceWAV(with url: URL) {
        guard !locked, !recording.recording, let version = activeVersion,
              let old = prepared, let score = scorePreparation.score else { return }
        let staged = version.directory.appendingPathComponent(UUID().uuidString + ".wav")
        let previousState = state
        let currentPassages = passages, prep = preparation
        run &+= 1
        let token = run
        state = .loading
        message = "Checking replacement accompaniment…"
        Task {
            defer { try? FileManager.default.removeItem(at: staged) }
            do {
                let replacement = try await Task.detached(priority: .userInitiated) {
                    try FileManager.default.copyItem(at: url, to: staged)
                    let source = try PreparedPerformance.load(staged, requireAccompaniment: version.importedSolo != nil)
                    let duration = Double(source.frameLength) / source.format.sampleRate
                    try ScorePreparation.Loaded.validateMapping(score: score, midi: old.midi)
                    guard abs(duration - old.duration) <= 1 / min(source.format.sampleRate, old.source.format.sampleRate),
                          duration + 0.1 >= old.midi.duration else {
                        throw MusicalError("Choose a WAV of the same duration as this version that covers the MIDI timeline.")
                    }
                    return try old.rebuilding(preparation: prep, passages: currentPassages,
                                              startMeasure: old.timing.startMeasure, source: source)
                }.value
                guard run == token else { return }
                _ = try FileManager.default.replaceItemAt(version.wav, withItemAt: staged)
                replacement.manualTempo = old.manualTempo
                prepared = replacement
                state = previousState
                if old.source.format != replacement.source.format && !outputMissing {
                    chooseOutput()
                    if outputMissing { return }
                }
                message = "Accompaniment WAV updated for " + version.name + "."
            } catch {
                guard run == token else { return }
                state = previousState
                message = error.localizedDescription
            }
        }
    }

    func addVersion(name: String, midi: URL, wav: URL, musicXML: URL?, inherit: Bool) {
        guard state != .loading, !recording.recording else { return }
        guard let musicXML, !name.isEmpty else { message = "Choose all three exports and enter a version name."; return }
        guard !versions.contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
            message = "A version with that name already exists. Choose another name."
            return
        }
        load(midi: midi, wav: wav, musicXML: musicXML, newVersionName: name, inherit: inherit)
    }

    func testOutput() { guard !locked else { return }; do { if !audio.ready { chooseOutput() }; try audio.testTone() } catch { message = error.localizedDescription } }
    @discardableResult func load(midi: URL, wav: URL, musicXML: URL? = nil, scoreIdentity: URL? = nil,
              preservingTake: Bool = false, linked: Bool = false, version requestedVersion: RehearsalVersion? = nil,
              newVersionName: String? = nil, inherit: Bool = false, migrating: Bool = false,
              newPiece: ScorePiece? = nil, fromLibrary: Bool = false, repairFolder: URL? = nil,
              importedSolo: ImportedSolo? = nil, entryID: UUID? = nil) -> Task<Void, Never>? {
        guard recording.preserveCurrentTake() else {
            message = recording.saveMessage
            if libraryOpen { libraryError = message }
            return nil
        }
        let initialFollowing = inherit ? scorePreparation.following : nil
        let oldScore = scorePreparation
        let isVersion = requestedVersion != nil || newVersionName != nil
        if isVersion { pause() }
        let oldState = state
        let start: Int?
        if (newPiece != nil || importedSolo != nil) && !inherit { start = nil }
        else if let requestedVersion, fromLibrary || prepared == nil || library.piece(for: requestedVersion) != nil {
            start = savedStart(for: requestedVersion)
        } else { start = isVersion ? prepared?.timing.startMeasure : nil }
        let quarter = isVersion && !fromLibrary && [.paused, .running, .waiting].contains(state) ? prepared.map { $0.practice.quarter(at: elapsed()) } : nil
        if !isVersion && !preservingTake && !linked { museScore.disconnect() }
        run &+= 1; let token = run
        let scoreToken = scorePreparation.beginLoading()
        following.stop(); audio.stop(); recording.close(); state = .loading; message = "Reading exports and preparing audio…"
        let root = versionRoot
        return Task {
            var snapshot: RehearsalVersion?
            var published = false
            var repaired: [URL] = []
            defer {
                if !published { for file in repaired { try? FileManager.default.removeItem(at: file) } }
                if let snapshot, !published { try? FileManager.default.removeItem(at: snapshot.directory) }
            }
            do {
                if let repairFolder, let requestedVersion {
                    repaired = try await Task.detached {
                        try requestedVersion.repairMissingExports(from: repairFolder)
                    }.value
                }
                if let newVersionName {
                    snapshot = try await Task.detached {
                        try RehearsalVersion.snapshot(name: newVersionName, midi: midi, wav: wav, musicXML: musicXML, root: root)
                    }.value
                }
                snapshot?.importedSolo = importedSolo
                let version = snapshot ?? requestedVersion
                let midi = version?.midi ?? midi, wav = version?.wav ?? wav
                let musicXML = version?.musicXML ?? musicXML
                let creating = snapshot != nil
                let result = try await Task.detached(priority: .userInitiated) {
                    let data = try Data(contentsOf: midi)
                    let parsed = try MIDIFile(data: data)
                    let fingerprint = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                    let score = ScorePreparation.Loaded(musicXML: musicXML, identity: scoreIdentity, midi: parsed,
                                                        midiFingerprint: fingerprint, keptTiming: preservingTake, versionKey: version?.settingsKey,
                                                        importedSolo: version?.importedSolo?.reference)
                    return (midi: score.midi, source: try PreparedPerformance.load(wav, requireAccompaniment: version?.importedSolo != nil), fingerprint: fingerprint, score: score)
                }.value
                guard token == run else { return }
                if version != nil, version?.importedSolo == nil, musicXML != nil, !result.score.hasWrittenBars, let reason = result.score.unavailable { throw MusicalError(reason) }
                let duration = Double(result.source.frameLength) / result.source.format.sampleRate
                if version?.importedSolo != nil {
                    guard duration + 0.1 >= result.midi.duration else {
                        throw MusicalError("The accompaniment ends before the MIDI timeline. Prepare the score again.")
                    }
                }
                if repairFolder != nil, let version, let expected = defaults.string(forKey: version.settingsKey + "-midiFingerprint"),
                   expected != result.fingerprint {
                    throw MusicalError("The MIDI differs from the saved version. Choose its original export.")
                }
                let store = creating ? settings : version?.cadenzas ?? settings
                let settingsKey = version?.settingsKey ?? result.fingerprint
                var saved: [CadenzaPassage] = []; var warning = ""
                do {
                    if preservingTake || inherit { saved = passages }
                    else if importedSolo == nil { saved = try store.load(fingerprint: result.fingerprint) }
                    if importedSolo != nil && inherit {
                        saved = saved.filter { (try? compileCadenzas([$0], midi: result.midi, audioDuration: duration)) != nil }
                        if saved.count != passages.count { warning += " Pedal passages outside the edited score were skipped." }
                    }
                    _ = try compileCadenzas(saved, midi: result.midi, audioDuration: duration)
                }
                catch { if version != nil { throw error }; warning = " Saved settings could not load: \(error.localizedDescription)"; saved = [] }
                let boundaries = result.midi.practiceTempoBoundaries(score: result.score.score)
                var edits = PracticeTempo.Edits()
                do {
                    if inherit { edits = prepared?.practice.edits ?? .init() }
                    else if importedSolo == nil { edits = try savedTempoEdits(for: creating ? result.fingerprint : settingsKey) }
                    if importedSolo != nil && inherit {
                        let carried = edits.carried(to: result.midi, boundaries: boundaries)
                        if carried.marks != edits.marks || carried.deleted != edits.deleted {
                            warning += " Practice tempo edits that no longer fit this score were skipped."
                        }
                        edits = carried
                    }
                    _ = try result.midi.applyingTempoMarks(edits.marks, boundaries: boundaries, deleted: edits.deleted, speedPercent: edits.speedPercent ?? 100)
                } catch {
                    if version != nil && importedSolo == nil { throw error }
                    edits = .init()
                    warning += " Using score tempos because the practice tempos do not fit this export."
                }
                var patternEdits = ConductingPatternEdits()
                if inherit || preservingTake {
                    let previous = prepared?.timing.patternEdits ?? .init()
                    patternEdits = previous.carried(to: result.midi)
                    if previous != patternEdits {
                        warning += " Conducting pattern edits outside the new score were skipped."
                    }
                } else if importedSolo == nil {
                    let key = creating ? result.fingerprint : settingsKey
                    if let data = defaults.data(forKey: "conducting-patterns-" + key) {
                        do {
                            let saved = try JSONDecoder().decode(ConductingPatternEdits.self, from: data)
                            patternEdits = saved.carried(to: result.midi)
                            if saved != patternEdits { warning += " Some saved conducting patterns no longer fit this score." }
                        } catch { warning += " Saved conducting patterns could not be read." }
                    }
                }
                let freshPiece = (newPiece != nil || importedSolo != nil) && !inherit
                let prep = preference("preparation", for: version, fallback: freshPiece ? 2 : preparation)
                let values = saved, tempoEdits = edits, patterns = patternEdits
                let range = result.midi.measureRange
                let selected = min(max(start ?? range.lowerBound, range.lowerBound), range.upperBound)
                let new = try await Task.detached {
                    try PreparedPerformance(midi: result.midi, source: result.source, preparation: prep, passages: values,
                                            startMeasure: selected, tempoMarks: tempoEdits.marks, tempoBoundaries: boundaries,
                                            deletedTempos: tempoEdits.deleted, speedPercent: tempoEdits.speedPercent ?? 100,
                                            patternEdits: patterns)
                }.value
                guard token == run else { return }
                var candidate = scorePreparation
                candidate.finishLoading(result.score, generation: scoreToken)
                if creating, let version {
                    let legacy = defaults.data(forKey: result.score.legacySettingsKey)
                    var seed = FollowingConfiguration()
                    if let importedSolo {
                        seed = initialFollowing ?? FollowingConfiguration()
                        seed.solo = importedSolo.reference
                        seed.reportMeasures = seed.reportMeasures.filter(result.midi.measureRange.contains)
                        seed.freePassages.removeAll { $0.end > (candidate.score?.endQuarter ?? result.midi.endQuarter) }
                        let staff = candidate.staves.first { $0.id == importedSolo.reference }
                        seed.waits.removeAll { wait in
                            if let score = candidate.score, let staff { return wait.entrance(in: staff.notes, score: score) == nil }
                            return result.midi.quarter(atWrittenMeasure: wait.measure, beat: wait.beat) == nil
                        }
                        if let initialFollowing, seed.waits.count != initialFollowing.waits.count {
                            warning += " Wait points without a corresponding solo entrance were skipped."
                        }
                        if result.score.score != nil && !candidate.staves.contains(where: { $0.id == importedSolo.reference }) {
                            throw MusicalError("The selected solo part could not be matched to its reference.")
                        }
                    } else {
                        seed = try initialFollowing ?? legacy.map { try JSONDecoder().decode(FollowingConfiguration.self, from: $0) } ?? FollowingConfiguration()
                    }
                    try candidate.saveFollowing(seed)
                    if seed.solo != nil, candidate.selectedStaffID == nil {
                        warning += " Choose the solo staff for this revision. Your wait points have been retained."
                    }
                    try version.cadenzas.save(saved, fingerprint: result.fingerprint, bars: result.midi.barMap)
                    defaults.set(try JSONEncoder().encode(edits), forKey: "practice-tempos-" + settingsKey)
                }
                if creating || preservingTake {
                    defaults.set(try JSONEncoder().encode(patterns), forKey: "conducting-patterns-" + settingsKey)
                }
                var updated = library
                if creating, let version {
                    updated.versions.append(version)
                    if let piece = newPiece ?? activePiece {
                        updated.file([version.id], under: piece, preferred: version.id)
                    }
                } else if let version, let piece = updated.piece(for: version) {
                    updated.file([], under: piece, preferred: version.id)
                }
                if creating || updated.pieces != library.pieces { try publish(updated) }
                published = true
                let changedPiece = updated.piece(for: version)?.id != updated.piece(for: activeVersion)?.id
                if changedPiece {
                    previousVersion = nil
                } else if version != activeVersion {
                    previousVersion = activeVersion
                }
                if isVersion { museScore.disconnect() }
                if changedPiece || (fromLibrary && newVersionName == nil) { activeEntryID = entryID }
                activeVersion = version
                remember(new.timing.startMeasure, "startMeasure")
                remember(result.fingerprint, "midiFingerprint")
                scorePreparation = candidate
                if version != nil {
                    preparation = prep
                    clicks = preference("clicks", for: version, fallback: freshPiece ? false : clicks)
                    guide = preference("guide", for: version, fallback: freshPiece ? false : guide)
                    volume = preference("volume", for: version, fallback: freshPiece ? 0.7 : volume)
                    setLongRestThreshold(preference("restThreshold", for: version, fallback: freshPiece ? 2 : longRestSetup.threshold))
                }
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
                    do { try settings.save(saved, fingerprint: result.fingerprint, bars: result.midi.barMap) }
                    catch { warning = " Kept cadenza settings could not be saved: \(error.localizedDescription)" }
                }
                following.clearLastFollowedTempo(); prepared = new; fingerprint = result.fingerprint; passages = saved; midiURL = midi; wavURL = wav
                if preservingTake { recording.refreshLinkedScore(result.midi, fingerprint: result.fingerprint); if utilityOpen { recording.open() } }
                else { recording.setScore(result.midi, fingerprint:result.fingerprint) }
                position = 0; segmentStart = 0; passageIndex = 0; state = .ready
                if let quarter, quarter >= new.timing.startQuarter, quarter < new.midi.endQuarter {
                    let at = new.timing.performanceTime(scoreSeconds: new.midi.seconds(atQuarter: quarter))
                    passageIndex = new.passages.prefix { $0.returnQuarter <= quarter }.count
                    let segment = new.segments[passageIndex]
                    position = min(at, segment.end)
                    segmentStart = segment.position
                    state = at >= segment.end ? .waiting : .paused
                }
                updateImportAvailability()
                if !outputMissing { chooseOutput() }
                message = "\(result.midi.measures) measures · opening ♩ = \(String(format:"%.1f",new.practice.planned.openingBPM)). Ready.\(warning)\(tempoNotice)"
                if result.midi.barMap.meter == .sixEight && result.midi.barMap.pickupQuarters == 0 && !result.score.hasWrittenBars {
                    message += " Measure starts assume full bars. Add matching MusicXML to identify a pickup."
                }
                if new.duration + 0.1 < new.midi.duration { message += " Audio ends before MIDI; check the matching exports." }
                importOpen = false
                if fromLibrary { libraryOpen = false; libraryError = nil }
            } catch {
                guard token == run else { return }
                if migrating {
                    load(midi: midi, wav: wav, musicXML: musicXML, scoreIdentity: scoreIdentity)
                    return
                }
                if isVersion, prepared != nil {
                    scorePreparation = oldScore
                    state = [.ready, .waiting, .paused].contains(oldState) ? oldState : .paused
                } else {
                    scorePreparation.failLoading(generation: scoreToken)
                    state = .error
                }
                message = "Could not load exports: " + error.localizedDescription
                if libraryOpen && !importOpen { libraryError = message }
            }
        }
    }
    func reload() {
        guard let location = rehearsalLocation else { return }
        load(midi: location.midi, wav: location.wav, musicXML: location.musicXML,
             scoreIdentity: location.scoreIdentity, linked: museScore.connected, version: activeVersion)
    }
    func selectSoloStaff(_ id: MusicXMLStaffID?) {
        guard activeVersion?.importedSolo == nil else { return }
        scorePreparation.selectStaff(id)
    }
    func setLongRestThreshold(_ value: Int) {
        longRestSetup.setThreshold(value, preparation: scorePreparation)
        remember(longRestSetup.threshold, "restThreshold")
    }
    @discardableResult func chooseStartMeasure(_ text: String) -> Bool {
        guard !locked, let prepared else { return false }
        let range = prepared.midi.measureRange
        guard let measure = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              range.contains(measure) else {
            message = "Choose a whole start measure from \(range.lowerBound) to \(range.upperBound)."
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

    func savePatternEdits(_ edits: ConductingPatternEdits) async throws {
        guard !locked, let old = prepared, old.midi.barMap.hasPatternChoices, !fingerprint.isEmpty else {
            throw MusicalError("Pause the rehearsal before editing the conducting pattern.")
        }
        let priorState = state, prep = preparation, values = passages
        let data = try JSONEncoder().encode(edits)
        run &+= 1
        let token = run
        audio.stop()
        state = .loading
        defer { if run == token { state = priorState } }
        let updated = try await Task.detached(priority: .userInitiated) {
            try old.rebuilding(preparation: prep, passages: values, startMeasure: old.timing.startMeasure, patternEdits: edits)
        }.value
        guard run == token else { throw MusicalError("The rehearsal changed while saving the pattern.") }
        defaults.set(data, forKey: "conducting-patterns-" + (activeVersion?.settingsKey ?? fingerprint))
        // A different preparatory lift can change transport time. Keep the paused
        // frame at the same WAV sample, or the same fraction of the silent lift.
        func transportTime(_ time: Double) -> Double {
            if time < old.timing.leadSeconds {
                return time / old.timing.leadSeconds * updated.timing.leadSeconds
            }
            return updated.timing.performanceTime(scoreSeconds: old.timing.scoreTime(performanceSeconds: time))
        }
        position = transportTime(position)
        segmentStart = transportTime(segmentStart)
        segmentEnd = updated.segments[passageIndex].end
        updated.manualTempo = old.manualTempo
        prepared = updated
        message = "Conducting pattern saved."
    }

    func setPracticeSpeed(_ percent: Int) throws {
        guard let prepared else { throw MusicalError("Open a rehearsal to change its speed.") }
        var edits = prepared.practice.edits
        edits.speedPercent = percent
        try saveTempoEdits(edits)
        prepared.manualTempo = nil
        message = "Practice speed saved at \(percent)% for the whole piece."
    }

    func saveTempoMarks(_ marks: [PracticeTempoMark]) throws {
        try saveTempoEdits(.init(marks: marks, deleted: prepared?.practice.deleted ?? []))
    }

    func saveTempoEdits(_ edits: PracticeTempo.Edits) throws {
        guard !locked, let prepared, !fingerprint.isEmpty else { throw MusicalError("Pause playback before editing practice tempo.") }
        let updated = try PracticeTempo(timing: prepared.timing, marks: edits.marks, boundaries: prepared.practice.boundaries, deleted: edits.deleted,
                                        speedPercent: edits.speedPercent ?? prepared.practice.speedPercent)
        let data = try JSONEncoder().encode(updated.edits)
        defaults.set(data, forKey: "practice-tempos-" + (activeVersion?.settingsKey ?? fingerprint))
        objectWillChange.send()
        prepared.practice = updated
        message = "Practice tempos saved for this score."
    }

    var tempoEditorQuarter: Double {
        guard let prepared else { return 0 }
        guard state == .paused || state == .waiting || state == .interrupted, position >= prepared.timing.prepSeconds else {
            return prepared.timing.startQuarter
        }
        return prepared.midi.writtenBeatQuarter(containing: prepared.practice.quarter(at: position))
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
        Task {
            do {
                let new = try await Task.detached { try old.rebuilding(preparation: prep, passages: selected, startMeasure: start) }.value
                guard token == run else { return }
                prepared = new; passages = selected; updateImportAvailability(); remember(new.timing.startMeasure, "startMeasure"); reset()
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
        if scorePreparation.following.enabled && importedFollowingAvailable { startFollowing(prepared); return }
        let start = position, index = passageIndex
        run &+= 1; let token = run; state = .starting
        Task {
            do {
                let segment = try await Task.detached { try prepared.playbackSegment(index, from: start) }.value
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
    private func updateImportAvailability() {
        importedFollowingAvailable = true
        importLimitations = nil
        guard activeVersion?.importedSolo != nil else { return }
        if let reason = scorePreparation.unavailableReason {
            importedFollowingAvailable = false
            importLimitations = "Live following and long-rest cues unavailable. " + reason
            return
        }
        var limitations: [String] = []
        do { _ = try followingPlan() }
        catch {
            importedFollowingAvailable = false
            limitations.append("Live following unavailable. " + error.localizedDescription)
        }
        if longRestSetup.schedule == nil { limitations.append(longRestSetup.availability) }
        if !limitations.isEmpty { importLimitations = limitations.joined(separator: " ") }
    }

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
        if let solo = activeVersion?.importedSolo, values.solo != solo.reference {
            throw MusicalError("Choose Add revision to prepare accompaniment for a different solo part.")
        }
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
        updateImportAvailability()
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
        guard let prepared else { throw MusicalError("Load the rehearsal before saving pedal passages.") }
        try passageStore.save(values, fingerprint: fingerprint, bars: prepared.midi.barMap); editorOpen = false; rebuild(passages:values)
    }
    func importSettings() {
        guard let prepared else { return }
        filePanelOpen = true; defer { filePanelOpen = false }
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json]; panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            do { let values = try passageStore.importBridge(data:Data(contentsOf:url),fingerprint:fingerprint,midi:prepared.midi,audioDuration:prepared.duration); rebuild(passages:values) }
            catch { message = error.localizedDescription }
        }
    }
}
