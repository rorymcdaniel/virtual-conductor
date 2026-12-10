import XCTest
import AVFoundation
@testable import ConductorCore
@testable import VirtualConductor

final class TakeReviewTests: XCTestCase {
    func testClicksFollowAbsoluteBeatTimesAndDoNotModifyOriginal() throws {
        let rate = 8000.0, source = [Float](repeating: 0, count: 8000)
        let beats = [BeatTime(quarter: 0, time: 0.123), BeatTime(quarter: 1, time: 0.456), BeatTime(quarter: 2, time: 1)]
        let mixed = try TakeReviewAudio.render(samples: source, sampleRate: rate, beats: beats, clickLevel: 0.5)
        XCTAssertEqual(source, [Float](repeating: 0, count: 8000))
        XCTAssertGreaterThan(mixed.count, source.count, "Final boundary click must be audible")
        for beat in beats {
            let frame = Int((beat.time * rate).rounded())
            XCTAssertTrue(mixed[max(0, frame-10)..<frame].allSatisfy { $0 == 0 })
            XCTAssertGreaterThan(mixed[(frame+1)..<(frame+100)].map(abs).max()!, 0.01)
        }
        XCTAssertNotEqual(Array(mixed[985..<1025]), Array(mixed[3649..<3689]), "Downbeats have a distinct click")
        XCTAssertEqual(try TakeReviewAudio.render(samples: source, sampleRate: rate, beats: beats, clickLevel: 0), source)
        let loud = try TakeReviewAudio.render(samples: [Float](repeating: 1, count: 8000), sampleRate: rate, beats: beats, clickLevel: 1)
        XCTAssertLessThanOrEqual(loud.map(abs).max()!, 0.98001)
    }
    func testAccompanimentPreviewStartsOnRequestedSourceFrameAfterSilentLift() throws {
        let score = try FollowingFixture.midi(quarters: 4).usingWrittenBars(WrittenBarMap(meter: .sixEight))
        let source = try FollowingFixture.prepared().source
        source.floatChannelData![0][6000] = 0.5 // eighth 4, 0.75 s at quarter = 120
        let take = RecordedTake(samples: [0], sampleRate: 1, range: PassageRange(start: 1.5, end: 3),
                                conducting: RecordedConducting(try PerformanceTiming(midi: score, preparatoryMeasures: 0)))
        let segment = try take.accompanimentSegment(midi: score, source: source)
        XCTAssertEqual(segment.music.floatChannelData![0][0], 0.5)
        XCTAssertEqual(segment.music.frameLength, 6000)
    }
    func testOriginsDistinguishAttacksHeldBeatsAndRelease() throws {
        let reference = [MIDINote(pitch: 60, startQuarter: 0, endQuarter: 2), MIDINote(pitch: 62, startQuarter: 2, endQuarter: 3), MIDINote(pitch: 64, startQuarter: 3, endQuarter: 4)]
        let observed = [ObservedNote(pitch: 60, start: 0, end: 1), ObservedNote(pitch: 62, start: 1, end: 1.5), ObservedNote(pitch: 64, start: 1.5, end: 2)]
        let result = try Interpretation.align(observed: observed, reference: reference, range: PassageRange(start: 0, end: 4), duration: 2)
        XCTAssertEqual(result.origins, [.attack, .inferred, .attack, .attack, .release])
    }
}

@MainActor final class TakePersistenceTests: XCTestCase {
    private func root() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
    func testNewTakesEditsRelaunchAndScoreIsolation() async throws {
        let directory = root(); defer { try? FileManager.default.removeItem(at: directory) }
        let library = TakeLibrary(root: directory), score = try FollowingFixture.midi()
        var next: [Float] = [0.1, -0.3, 0.8]
        let model = RecordingModel(audio: PerformanceAudio(), library: library, copySamples: { _ in next })
        model.setScore(score, fingerprint: "A")
        model.finalizeCapture(CaptureStorage(rate: 3), rate: 3, range: PassageRange(start: 0, end: 4))
        while model.busy { await Task.yield() }
        let first = try XCTUnwrap(model.selectedTakeID)
        model.manualEnd = 1; model.manual(); model.editBeat(index: 1, time: 0.2); model.approve()
        XCTAssertFalse(model.saveFailed)
        model.origins[0] = .attack
        model.editBeat(index: 0, time: model.beats[0].time)
        XCTAssertEqual(model.origins[0], .attack, "Focusing/leaving an unchanged field must preserve its timing source")
        XCTAssertTrue(model.approved)
        next = [0.2, 0.4, 0.6]
        model.finalizeCapture(CaptureStorage(rate: 3), rate: 3, range: PassageRange(start: 0, end: 4))
        while model.busy { await Task.yield() }
        XCTAssertEqual(model.savedTakes.count, 2)
        let reopened = RecordingModel(audio: PerformanceAudio(), library: library)
        reopened.setScore(score, fingerprint: "A")
        XCTAssertEqual(reopened.take?.samples, next)
        reopened.restoreTake(first)
        XCTAssertEqual(reopened.take?.samples, [0.1, -0.3, 0.8])
        XCTAssertEqual(reopened.beats[1].time, 0.2); XCTAssertEqual(reopened.origins[1], .manual)
        XCTAssertTrue(reopened.approved); XCTAssertFalse(reopened.heardPreview)
        // The original v1 metadata has no conducting snapshot.
        XCTAssertNil(reopened.take?.conducting)
        let oldBeat = try XCTUnwrap(reopened.reviewPosition(at: 0.2))
        XCTAssertEqual(oldBeat.measure, 1); XCTAssertEqual(oldBeat.beat, 1)
        XCTAssertEqual(oldBeat.pattern, .four); XCTAssertEqual(oldBeat.f, 0, accuracy: 1e-8)
        reopened.setScore(score, fingerprint: "B")
        XCTAssertNil(reopened.take); XCTAssertTrue(reopened.savedTakes.isEmpty)
        reopened.setScore(score, fingerprint: "A")
        XCTAssertEqual(reopened.savedTakes.count, 2)
    }
    func testRecordedPatternAndEntrancesSurviveReopeningWithDifferentRehearsalChoices() async throws {
        let directory = root(); defer { try? FileManager.default.removeItem(at: directory) }
        let score = try FollowingFixture.midi(quarters: 66).usingWrittenBars(WrittenBarMap(meter: .sixEight))
        let timing = try PerformanceTiming(midi: score, preparatoryMeasures: 0,
            patternEdits: .init(openingOverride: .two, changes: [17: .six, 21: .two]))
        let library = TakeLibrary(root: directory)
        let rate = 8000.0
        var samples = [Float](repeating: 0, count: 60_000)
        samples[4_000] = 0.75   // m. 17 downbeat
        samples[52_000] = -0.5  // m. 21 downbeat
        let model = RecordingModel(audio: PerformanceAudio(), library: library, copySamples: { _ in samples })
        model.setScore(score, fingerprint: "markers")
        model.finalizeCapture(CaptureStorage(rate: rate), rate: rate, range: PassageRange(start: 47, end: 62), timing: timing)
        while model.busy { await Task.yield() }
        model.manual()
        let reopened = RecordingModel(audio: PerformanceAudio(), library: library)
        reopened.setScore(score, fingerprint: "markers")
        let review = try XCTUnwrap(reopened.reviewTiming)
        for (second, pattern, measure) in [(0.499, ConductingPattern.two, 16), (0.5, .six, 17),
                                           (6.499, .six, 20), (6.5, .two, 21)] {
            let position = try XCTUnwrap(reopened.reviewPosition(at: second))
            XCTAssertEqual(position.pattern, pattern)
            XCTAssertEqual(position.measure, measure)
        }
        let take = try XCTUnwrap(reopened.take)
        let clicks = try TakeReviewAudio.render(samples: take.samples, sampleRate: rate, beats: reopened.beats, clickLevel: 1, timing: review)
        for frame in [4000, 6000, 8000, 10000, 52000, 58000] {
            XCTAssertGreaterThan(clicks[(frame + 1)..<(frame + 150)].map(abs).max()!, 0.1)
        }
        for frame in [2000, 54000, 56000] {
            XCTAssertTrue(clicks[frame..<(frame + 150)].allSatisfy { $0 == 0 })
        }
        let wav = Interpretation.encodeWAV(samples: take.samples, sampleRate: rate)
        XCTAssertEqual(wav.count, 44 + samples.count * 2)
        for (frame, pcm): (Int, Int16) in [(4000, 24575), (52000, -16384), (6000, 0)] {
            XCTAssertEqual(wav.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 44 + frame * 2, as: Int16.self) }, pcm)
        }
    }

    private func tupletScore() throws -> (notation: MusicXMLScore, midi: MIDIFile) {
        let fullBars = (1...21).map {
            "<measure number=\"\($0)\"><note><rest/><duration>21</duration></note></measure>"
        }.joined()
        let xml = """
            <score-partwise><part id="S"><measure number="0" implicit="yes">
            <attributes><divisions>7</divisions><time><beats>6</beats><beat-type>8</beat-type></time></attributes>
            <note><rest/><duration>2</duration></note></measure>\(fullBars)
            <measure number="22"><note><rest/><duration>19</duration></note></measure></part></score-partwise>
            """
        let notation = try MusicXMLScore(data: Data(xml.utf8))
        return (notation, try FollowingFixture.midi(quarters: 66).usingWrittenBars(notation.barMap))
    }

    func testFractionalPickupCanStartARecordingAtItsActualOpening() throws {
        let score = try tupletScore().midi
        let model = RecordingModel(audio: PerformanceAudio(), library: TakeLibrary(root: root()))
        model.setScore(score, fingerprint: "tuplet")
        XCTAssertEqual(model.startBeat, 6 + 3.0 / 7, accuracy: 1e-12)
        XCTAssertEqual(model.passageBeats(in: 0, includingEnd: false), [model.startBeat])
        XCTAssertEqual(model.passageBeats(in: 1, includingEnd: false), [1, 2, 3, 4, 5, 6])
        XCTAssertEqual(try Interpretation.range(startMeasure: model.startMeasure, startBeat: model.startBeat,
                                                 endMeasure: 1, endBeat: 1, midi: score).start, 0)
    }

    func testRoundedTupletBarlinesAgreeInRehearsalClicksAndReopenedTake() async throws {
        let directory = root(); defer { try? FileManager.default.removeItem(at: directory) }
        let (notation, score) = try tupletScore()
        let timing = try PerformanceTiming(midi: score, preparatoryMeasures: 0,
            patternEdits: .init(openingOverride: .two, changes: [17: .six, 21: .two]))
        let q17 = 23177.0 / 480, q21 = 28937.0 / 480
        let library = TakeLibrary(root: directory)
        let model = RecordingModel(audio: PerformanceAudio(), library: library, copySamples: { _ in [Float](repeating: 0, count: 1300) })
        model.setScore(score, fingerprint: "tuplet")
        model.finalizeCapture(CaptureStorage(rate: 100), rate: 100, range: PassageRange(start: q17, end: q21 + 1), timing: timing)
        while model.busy { await Task.yield() }
        model.manual()
        let reopened = RecordingModel(audio: PerformanceAudio(), library: library)
        reopened.setScore(score, fingerprint: "tuplet")
        for (measure, q, pattern) in [(17, q17, ConductingPattern.six), (21, q21, .two)] {
            let savedScore = try XCTUnwrap(reopened.reviewTiming?.midi)
            XCTAssertEqual(savedScore.quarter(atWrittenMeasure: measure, beat: 1), q)
            let cue = try XCTUnwrap(savedScore.barMap.cueQuarter(measure: measure, beat: 1, endQuarter: savedScore.endQuarter))
            XCTAssertEqual(cue, notation.measures[measure].startQuarter)
            XCTAssertNotEqual(cue, q)
            let time = timing.performanceTime(scoreSeconds: score.seconds(atQuarter: q))
            XCTAssertEqual(timing.clicks.filter { $0.quarter == q }.map(\.beat), [0])
            XCTAssertEqual(timing.position(time.nextDown).measure, measure - 1)
            XCTAssertEqual(timing.position(time.nextDown).f, 1, accuracy: 1e-8)
            for landing in [timing.position(time), try XCTUnwrap(reopened.reviewPosition(at: q - q17))] {
                XCTAssertEqual(landing.measure, measure)
                XCTAssertEqual(landing.pattern, pattern)
                XCTAssertEqual(landing.beat, 0)
                XCTAssertEqual(landing.f, 0, accuracy: 1e-8)
            }
        }
        XCTAssertTrue(try XCTUnwrap(reopened.savedTakes.first).title(for: score).contains("m. 17–21"))
    }

    func testFailedSaveKeepsTakeAndCanRetry() async throws {
        let directory = root(); defer { try? FileManager.default.removeItem(at: directory) }
        try Data([1]).write(to: directory)
        let model = RecordingModel(audio: PerformanceAudio(), library: TakeLibrary(root: directory), copySamples: { _ in [0.5,0.25] })
        model.setScore(try FollowingFixture.midi(), fingerprint: "A")
        model.finalizeCapture(CaptureStorage(rate: 2), rate: 2, range: PassageRange(start: 0, end: 4))
        while model.busy { await Task.yield() }
        XCTAssertEqual(model.take?.samples, [0.5,0.25]); XCTAssertTrue(model.saveFailed)
        try FileManager.default.removeItem(at: directory)
        model.persistDraft()
        XCTAssertFalse(model.saveFailed); XCTAssertEqual(model.savedTakes.count, 1)
    }
    func testLateFinalizationArchivesToOriginalScoreWithoutReplacingCurrentTake() async throws {
        let directory = root(); defer { try? FileManager.default.removeItem(at: directory) }
        let library = TakeLibrary(root: directory)
        var continuation: CheckedContinuation<[Float], Never>?
        let model = RecordingModel(audio: PerformanceAudio(), library: library, copySamples: { _ in await withCheckedContinuation { continuation = $0 } })
        let score = try FollowingFixture.midi()
        model.setScore(score, fingerprint: "A")
        model.finalizeCapture(CaptureStorage(rate: 2), rate: 2, range: PassageRange(start: 0, end: 4))
        while continuation == nil { await Task.yield() }
        model.setScore(score, fingerprint: "B"); continuation?.resume(returning: [0.2,0.4])
        for _ in 0..<200 {
            if try library.list(score: "A").takes.count == 1 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(try library.list(score: "A").takes.count, 1)
        XCTAssertNil(model.take)
        XCTAssertTrue(try library.list(score: "B").takes.isEmpty)
    }
    func testFailedLateFinalizationIsRetainedAndRetryableAfterScoreChange() async throws {
        let directory = root(); defer { try? FileManager.default.removeItem(at: directory) }
        try Data([1]).write(to: directory)
        let library = TakeLibrary(root: directory)
        var continuation: CheckedContinuation<[Float], Never>?
        let model = RecordingModel(audio: PerformanceAudio(), library: library, copySamples: { _ in await withCheckedContinuation { continuation = $0 } })
        let score = try FollowingFixture.midi()
        model.setScore(score, fingerprint: "A")
        model.finalizeCapture(CaptureStorage(rate: 2), rate: 2, range: PassageRange(start: 0, end: 4))
        while continuation == nil { await Task.yield() }
        model.setScore(score, fingerprint: "B"); continuation?.resume(returning: [0.2,0.4])
        for _ in 0..<200 {
            if model.pendingRecoveryCount == 1 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(model.pendingRecoveryCount, 1); XCTAssertTrue(model.saveFailed); XCTAssertNil(model.take)
        try FileManager.default.removeItem(at: directory)
        model.persistDraft()
        XCTAssertEqual(model.pendingRecoveryCount, 0); XCTAssertFalse(model.saveFailed)
        let item = try XCTUnwrap(library.list(score: "A").takes.first)
        XCTAssertEqual(try library.load(item).samples, [0.2,0.4])
        XCTAssertTrue(try library.list(score: "B").takes.isEmpty)
    }

    func testUnreadableMetadataAndTruncatedAudioDoNotDestroyOtherTakes() throws {
        let directory = root(); defer { try? FileManager.default.removeItem(at: directory) }
        let library = TakeLibrary(root: directory)
        let item = SavedTake(id: UUID(), created: Date(), score: "A", sampleRate: 2, sampleCount: 2, range: PassageRange(start: 0, end: 4), trackIndex: 0, beats: [], origins: [], approved: false, manualStart: 0, manualEnd: 1)
        try library.save(item, samples: [0.1,0.2])
        let folder = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
        try Data("broken".utf8).write(to: folder.appendingPathComponent("broken.json"))
        XCTAssertEqual(try library.list(score: "A").unreadable, 1)
        let model = RecordingModel(audio: PerformanceAudio(), library: library)
        model.setScore(try FollowingFixture.midi(), fingerprint: "A")
        XCTAssertNotNil(model.take)
        XCTAssertTrue(model.historyWarning.contains("1 saved take"))
        model.persistDraft()
        XCTAssertTrue(model.historyWarning.contains("1 saved take"))
        XCTAssertEqual(try library.load(item).samples, [0.1,0.2])
        try Data([1]).write(to: folder.appendingPathComponent(item.id.uuidString + ".pcm"))
        XCTAssertThrowsError(try library.load(item))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("broken.json").path))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as? [String: Any])
        json["beats"] = [["quarter": 1e100, "time": 0.5]]
        try JSONSerialization.data(withJSONObject: json).write(to: folder.appendingPathComponent(item.id.uuidString + ".json"))
        XCTAssertTrue(try library.list(score: "A").takes.isEmpty, "Invalid beat positions must be rejected before display")
        json["beats"] = []
        json["range"] = ["start": 1e100, "end": 2e100]
        try JSONSerialization.data(withJSONObject: json).write(to: folder.appendingPathComponent(item.id.uuidString + ".json"))
        XCTAssertTrue(try library.list(score: "A").takes.isEmpty, "Invalid title positions must be rejected before display")
    }
}

