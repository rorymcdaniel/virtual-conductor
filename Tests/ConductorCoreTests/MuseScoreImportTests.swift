import XCTest
import AVFoundation
@testable import VirtualConductor
import ConductorCore

@MainActor final class MuseScoreImportTests: XCTestCase {
    private func level(_ buffer: AVAudioPCMBuffer, at seconds: Double) -> Double {
        let begin = Int(buffer.format.sampleRate * seconds)
        let count = Int(buffer.format.sampleRate / 4)
        guard begin + count <= Int(buffer.frameLength), let data = buffer.floatChannelData else {
            XCTFail("Missing audio at \(seconds)s")
            return 0
        }
        var sum = 0.0
        for channel in 0..<Int(buffer.format.channelCount) {
            for i in begin..<(begin + count) { sum += pow(Double(data[channel][i]), 2) }
        }
        return sqrt(sum / Double(count * Int(buffer.format.channelCount)))
    }

    func testRealScoreLibraryImportAndReopen() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["VC_MUSESCORE_IMPORT_CHECK"] == "1",
                          "Opt-in local MuseScore render and playback")
        let source = try XCTUnwrap(Bundle.module.url(forResource: "Solo rehearsal", withExtension: "mscz", subdirectory: "Fixtures"))
        let original = try Data(contentsOf: source)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "MuseScoreImportTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func launch() -> PerformanceModel {
            PerformanceModel(defaults: defaults, takeLibrary: TakeLibrary(root: root.appendingPathComponent("takes")),
                             versionRoot: root.appendingPathComponent("versions"))
        }
        func play(_ model: PerformanceModel) async {
            XCTAssertEqual(model.state, .ready)
            model.volume = 0
            model.toggle()
            while model.state == .starting { await Task.yield() }
            XCTAssertEqual(model.state, .running, model.message)
            model.pause()
        }
        let draft = try await MuseScoreImport.open(source)
        XCTAssertEqual(draft.parts.map(\.name), ["Solo Horn", "Orchestral Horn", "Solo Violin"])
        let model = launch()
        model.startInLibrary()
        model.importOpen = true
        let horn = draft.parts[0]
        try await model.importScore(draft, solo: horn, piece: draft.piece, name: "Horn 1")
        let version = try XCTUnwrap(model.activeVersion)
        XCTAssertFalse(model.libraryOpen)
        XCTAssertEqual(model.scorePreparation.selectedStaffID, horn.reference)
        let prepared = try XCTUnwrap(model.prepared)
        var config = model.scorePreparation.following
        config.waits = [WaitPoint(measure: 1, beat: 1)]
        XCTAssertEqual(try model.followingPlan(configuration: config).waits, [0])
        XCTAssertTrue(prepared.midi.tracks.flatMap(\.noteEvents).contains { $0.startQuarter == 0 && $0.pitch == 60 })
        let fullWAV = root.appendingPathComponent("full.wav")
        try await ScoreProcess.run(ScoreProcess.museScore, [source.path, "-o", fullWAV.path], log: root.appendingPathComponent("full.log"))
        let full = try PreparedPerformance.load(fullWAV)
        XCTAssertGreaterThan(level(full, at: 0), 0.001)
        XCTAssertLessThan(level(prepared.source, at: 0), 0.00001)
        let orchestra = level(full, at: 4.5)
        XCTAssertGreaterThan(orchestra, 0.001)
        XCTAssertEqual(level(prepared.source, at: 4.5), orchestra, accuracy: orchestra * 0.05)
        await play(model)

        let reopened = launch()
        reopened.startInLibrary()
        reopened.openFromLibrary(version)
        while reopened.state == .loading { await Task.yield() }
        XCTAssertEqual(reopened.scorePreparation.selectedStaffID, horn.reference)
        XCTAssertEqual(level(try XCTUnwrap(reopened.prepared).source, at: 0), 0, accuracy: 0.00001)
        await play(reopened)

        let violin = draft.parts[2]
        try await model.importScore(draft, solo: violin, piece: ScorePiece(title: "Violin rehearsal"), name: "Violin")
        let backing = try XCTUnwrap(model.prepared)
        XCTAssertGreaterThan(level(full, at: 8.5), 0.001)
        XCTAssertLessThan(level(backing.source, at: 8.5), 0.0001)
        let pitches = backing.midi.tracks.flatMap(\.noteEvents).filter { $0.startQuarter == 16 }.map(\.pitch)
        XCTAssertEqual(Set(pitches), [67, 71])
        XCTAssertEqual(Set(model.scorePreparation.staves.first { $0.id == violin.reference }!.notes.map(\.pitch)), [67, 71])
        XCTAssertNotNil(model.longRestSetup.schedule)
        XCTAssertFalse(model.importedFollowingAvailable)
        XCTAssertTrue(model.importLimitations?.contains("Live following unavailable") == true)
        await play(model)
        let violinVersion = try XCTUnwrap(model.activeVersion)
        let violinLaunch = launch()
        violinLaunch.startInLibrary()
        violinLaunch.openFromLibrary(violinVersion)
        while violinLaunch.state == .loading { await Task.yield() }
        XCTAssertEqual(violinLaunch.importLimitations, model.importLimitations)
        XCTAssertEqual(violinLaunch.prepared?.practice.planned.openingBPM, 120)
        await play(violinLaunch)
        XCTAssertEqual(try Data(contentsOf: source), original)
    }
}
