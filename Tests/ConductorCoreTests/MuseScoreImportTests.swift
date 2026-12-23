import XCTest
import ZIPFoundation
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

    func testPartMatchingRequiresAnUnambiguousIdentity() {
        func horn(_ number: Int, _ eid: String?) -> ImportedSolo {
            ImportedSolo(name: "Horn", number: number, staff: number, referenceID: "P" + String(number),
                         staffEID: eid, instrument: "horn")
        }
        let original = horn(1, "original")
        let reordered = horn(2, "original")
        XCTAssertEqual(ImportedSolo.previous(in: [horn(1, "another"), reordered], saved: original,
                                             uniquePreviousName: nil), reordered)
        XCTAssertNil(ImportedSolo.previous(in: [horn(1, nil), horn(2, nil)], saved: nil, uniquePreviousName: "Horn"))
        XCTAssertNil(ImportedSolo.previous(in: [horn(1, "replacement")], saved: original, uniquePreviousName: "Horn"))
    }

    func testAlternateSoloPartsProduceIndependentAccompaniments() throws {
        let score = try XCTUnwrap(Bundle.module.url(forResource: "Solo rehearsal", withExtension: "mscz", subdirectory: "Fixtures"))
        let original = try Data(contentsOf: score)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let reference = folder.appendingPathComponent("score.musicxml")
        let ids = ["horn", "orchestra", "violin", "piano"]
        let list = ids.map { "<score-part id='\($0)'/>" }.joined()
        let bodies = ids.map { "<part id='\($0)'/>" }.joined()
        try "<score-partwise><part-list>\(list)</part-list>\(bodies)</score-partwise>".write(
            to: reference, atomically: true, encoding: .utf8)
        let draft = try SoloStaffScore(score: score, reference: reference)
        XCTAssertEqual(draft.parts.map(\.referenceID), ["horn", "orchestra", "violin"])
        let destination = folder.appendingPathComponent("muted.mscz")
        for solo in draft.parts {
            try draft.writeMutedCopy(for: solo, to: destination)
            let archive = try Archive(url: destination, accessMode: .read)
            var data = Data()
            _ = try archive.extract(XCTUnwrap(archive["solo-fixture.mscx"])) { data.append($0) }
            let document = try XMLDocument(data: data)
            let silenced = try document.nodes(forXPath: "//Score/Staff[.//Note/play='0']/@id")
            XCTAssertEqual(silenced.compactMap(\.stringValue), [String(solo.staff)])
            let remaining = try document.nodes(forXPath: "//Score/Staff[@id='\(solo.staff)']//Note[not(play='0')]")
            XCTAssertTrue(remaining.isEmpty)
        }
        XCTAssertEqual(try Data(contentsOf: score), original)
        try "<score-partwise><part-list>\(list)</part-list></score-partwise>".write(
            to: reference, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try SoloStaffScore(score: score, reference: reference))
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
        let disposable = root.appendingPathComponent("Editable.mscz")
        try original.write(to: disposable)
        let shortcut = root.appendingPathComponent("Score link.mscz")
        try FileManager.default.createSymbolicLink(at: shortcut, withDestinationURL: disposable)
        let draft = try await MuseScoreImport.open(shortcut)
        try FileManager.default.removeItem(at: disposable)
        XCTAssertEqual(draft.parts.map(\.name), ["Solo Horn", "Orchestral Horn", "Solo Violin"])
        let model = launch()
        model.startInLibrary()
        model.importOpen = true
        let horn = draft.parts[0]
        try await model.importScore(draft, solo: horn, destination: .piece(draft.piece), name: "Horn 1")
        let version = try XCTUnwrap(model.activeVersion)
        XCTAssertFalse(model.libraryOpen)
        XCTAssertEqual(model.scorePreparation.selectedStaffID, horn.reference)
        let prepared = try XCTUnwrap(model.prepared)
        var config = model.scorePreparation.following
        config.waits = [WaitPoint(measure: 1, beat: 1.00000001)]
        XCTAssertEqual(try model.followingPlan(configuration: config).waits.first ?? -1, 0, accuracy: 1e-7)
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

        let passage = CadenzaPassage(startMeasure: 2, startBeat: 1, returnMeasure: 3, returnBeat: 1)
        try model.commitPassages([passage])
        while model.state == .loading { await Task.yield() }
        try model.saveFollowing(config, tolerance: 10)
        try model.saveTempoMarks([PracticeTempoMark(quarter: 0, bpm: 90)])
        let edited = root.appendingPathComponent("Edited.mscz")
        try FileManager.default.copyItem(at: source, to: edited)
        do {
            let archive = try Archive(url: edited, accessMode: .update)
            let entry = try XCTUnwrap(archive["audiosettings.json"])
            var data = Data()
            _ = try archive.extract(entry) { data.append($0) }
            var mix = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            var tracks = try XCTUnwrap(mix["tracks"] as? [[String: Any]])
            let index = try XCTUnwrap(tracks.firstIndex { $0["partId"] as? String == "2" })
            var output = try XCTUnwrap(tracks[index]["out"] as? [String: Any])
            output["volumeDb"] = try XCTUnwrap(output["volumeDb"] as? Double) - 12
            tracks[index]["out"] = output
            mix["tracks"] = tracks
            let changed = try JSONSerialization.data(withJSONObject: mix)
            try archive.remove(entry)
            try archive.addEntry(with: entry.path, type: .file, uncompressedSize: Int64(changed.count)) { start, count in
                changed.subdata(in: Int(start)..<(Int(start) + count))
            }
        }
        let revision = try await MuseScoreImport.open(edited)
        let matched = try XCTUnwrap(model.previousSolo(in: revision))
        XCTAssertEqual(matched.staffEID, horn.staffEID)
        XCTAssertEqual(level(try XCTUnwrap(model.prepared).source, at: 4.5), orchestra, accuracy: orchestra * 0.05)
        try await model.importScore(revision, solo: matched, destination: .revision(of: version, samePart: true), name: "Quieter orchestra")
        let quieter = try XCTUnwrap(model.activeVersion)
        XCTAssertNotEqual(quieter.id, version.id)
        XCTAssertEqual(model.activePiece?.id, draft.piece.id)
        XCTAssertEqual(model.scorePreparation.following.waits, config.waits)
        XCTAssertEqual(model.passages, [passage])
        XCTAssertEqual(model.prepared?.practice.planned.openingBPM, 90)
        let quieterLevel = level(try XCTUnwrap(model.prepared).source, at: 4.5)
        XCTAssertEqual(quieterLevel / orchestra, pow(10, -12.0 / 20), accuracy: 0.03)
        model.selectVersion(version)
        while model.state == .loading { await Task.yield() }
        XCTAssertEqual(level(try XCTUnwrap(model.prepared).source, at: 4.5), orchestra, accuracy: orchestra * 0.05)
        XCTAssertEqual(model.scorePreparation.following.waits, config.waits)

        let otherHorn = draft.parts[1]
        try await model.importScore(draft, solo: otherHorn, destination: .revision(of: version, samePart: false), name: "Horn 2")
        let second = try XCTUnwrap(model.activeVersion)
        let opposite = try XCTUnwrap(model.prepared)
        XCTAssertEqual(model.activePiece?.id, draft.piece.id)
        XCTAssertEqual(model.scorePreparation.selectedStaffID, otherHorn.reference)
        XCTAssertEqual(model.passages, [])
        XCTAssertTrue(model.scorePreparation.following.waits.isEmpty)
        XCTAssertTrue(opposite.practice.edits.isEmpty)
        XCTAssertEqual(opposite.practice.planned.openingBPM, 120)
        XCTAssertEqual(level(opposite.source, at: 0.5), level(full, at: 0.5), accuracy: 0.001)
        XCTAssertLessThan(level(opposite.source, at: 4.5), 0.0001)
        XCTAssertTrue(opposite.midi.tracks.flatMap(\.noteEvents).contains { $0.startQuarter == 8 && $0.pitch == 64 })
        let duetLaunch = launch()
        duetLaunch.startInLibrary()
        duetLaunch.openFromLibrary(version)
        while duetLaunch.state == .loading { await Task.yield() }
        XCTAssertEqual(duetLaunch.versions.map(\.id), [version.id, quieter.id, second.id])
        XCTAssertEqual(duetLaunch.scorePreparation.selectedStaffID, horn.reference)
        XCTAssertEqual(duetLaunch.passages, [passage])
        XCTAssertEqual(duetLaunch.scorePreparation.following.waits, config.waits)
        XCTAssertEqual(duetLaunch.prepared?.practice.planned.openingBPM, 90)
        XCTAssertLessThan(level(try XCTUnwrap(duetLaunch.prepared).source, at: 0), 0.00001)
        duetLaunch.selectVersion(quieter)
        while duetLaunch.state == .loading { await Task.yield() }
        XCTAssertEqual(level(try XCTUnwrap(duetLaunch.prepared).source, at: 4.5), quieterLevel)

        let violin = draft.parts[2]
        try await model.importScore(draft, solo: violin, destination: .piece(ScorePiece(title: "Violin rehearsal")), name: "Violin")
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
        // Exercise failures against an already playable revision.
        let catalog = model.library.versions
        let archived = try Data(contentsOf: violinVersion.wav)
        let versionsRoot = violinVersion.directory.deletingLastPathComponent()
        let directories = try FileManager.default.contentsOfDirectory(atPath: versionsRoot.path).sorted()
        let cancel = Task {
            try await model.importScore(draft, solo: horn, destination: .revision(of: violinVersion, samePart: false), name: "Canceled")
        }
        cancel.cancel()
        do { try await cancel.value; XCTFail("Published a canceled import") } catch is CancellationError {}

        // Remove only the staged snapshot to force the native mute helper to fail.
        try FileManager.default.removeItem(at: draft.files.score)
        do {
            try await model.importScore(draft, solo: horn, destination: .revision(of: violinVersion, samePart: false), name: "Missing staff")
            XCTFail("Published a revision without a mute target")
        } catch { XCTAssertTrue(error.localizedDescription.contains("Could not prepare the solo staff"), error.localizedDescription) }

        // A full-length silent WAV is also a failed accompaniment render.
        let silent = root.appendingPathComponent("Silent.wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1))
        let silence = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 160000))
        silence.frameLength = silence.frameCapacity
        do {
            let output = try AVAudioFile(forWriting: silent, settings: format.settings)
            try output.write(from: silence)
        }
        await model.load(midi: violinVersion.midi, wav: silent, musicXML: violinVersion.musicXML,
                         newVersionName: "Silent render", importedSolo: violin)?.value
        XCTAssertTrue(model.message.contains("accompaniment is silent"), model.message)
        XCTAssertEqual(model.library.versions, catalog)
        XCTAssertEqual(model.activeVersion, violinVersion)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: versionsRoot.path).sorted(), directories)
        XCTAssertEqual(try Data(contentsOf: violinVersion.wav), archived)
        model.openFromLibrary(violinVersion)
        await play(model)
        XCTAssertEqual(try Data(contentsOf: source), original)
    }
}
