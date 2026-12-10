import XCTest
import AVFoundation
import ConductorCore
@testable import VirtualConductor

final class MeasureStartTests: XCTestCase {
    /// Seven quarter-note attacks at 120 BPM, with a uniform 6/8 MIDI meter.
    private func sixEightMIDI(renderedPickup: Bool = false) throws -> MIDIFile {
        var track: [UInt8] = [0, 0xff, 0x58, 4, renderedPickup ? 1 : 6, renderedPickup ? 2 : 3, 36, 8]
        for quarter in 0..<7 {
            if renderedPickup && quarter == 1 { track += [0, 0xff, 0x58, 4, 6, 3, 36, 8] }
            track += [0, 0x90, 60, 90, 0x83, 0x60, 0x80, 60, 0]
        }
        track += [0, 0xff, 0x2f, 0]
        let header = Array("MThd".utf8) + [0,0,0,6,0,0,0,1,1,0xe0] as [UInt8]
        return try MIDIFile(data: Data(header + Array("MTrk".utf8) + [0,0,0,UInt8(track.count)] + track))
    }

    func testMIDISixEightMeasureStartsPlayTheCorrespondingWAVFrames() throws {
        let midi = try sixEightMIDI()
        let source = try FollowingFixture.prepared().source
        for (measure, frame) in [(1, 0), (2, 12000), (3, 24000)] {
            source.floatChannelData![0][frame] = 0.75
            let rehearsal = try PreparedPerformance(midi: midi, source: source, preparation: 0, passages: [], startMeasure: measure)
            let start = rehearsal.timing.prepSeconds
            XCTAssertEqual(rehearsal.timing.position(start).measure, measure)
            XCTAssertEqual(rehearsal.timing.startSeconds, Double(frame) / 8000)
            XCTAssertEqual(rehearsal.segments[0].music.floatChannelData![0][Int((start * 8000).rounded())], 0.75)
        }
    }

    func testMatchingWrittenPickupCuesItsLastTwoEighthsBeforeMeasureOne() throws {
        let note = "<note><pitch><step>C</step><octave>4</octave></pitch><duration>1</duration></note>"
        let meter = "<attributes><divisions>1</divisions><time><beats>6</beats><beat-type>8</beat-type></time></attributes><direction><direction-type><words>In six</words></direction-type></direction>"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        func load(firstFullMeasure: [String], renderedPickup: Bool = false) throws -> ScorePreparation.Loaded {
            let bars = [[note], firstFullMeasure, [note, note, note]]
            let measures = bars.enumerated().map { number, notes in
                "<measure number=\"\(number)\">" + (number == 0 ? meter : "") + notes.joined() + "</measure>"
            }.joined()
            let xml = "<score-partwise><part id=\"S\">" + measures + "</part></score-partwise>"
            try Data(xml.utf8).write(to: url)
            return ScorePreparation.Loaded(musicXML: url, identity: nil, midi: try sixEightMIDI(renderedPickup: renderedPickup), midiFingerprint: "pickup")
        }
        let loaded = try load(firstFullMeasure: [note, note, note], renderedPickup: true)
        XCTAssertNil(loaded.unavailable)
        let timing = try PerformanceTiming(midi: loaded.midi, preparatoryMeasures: 0, startMeasure: 0)
        for (q, measure, eighth) in [(0.0, 0, 5), (0.5, 0, 6), (1, 1, 1), (4, 2, 1)] {
            let position = timing.position(timing.performanceTime(scoreSeconds: loaded.midi.seconds(atQuarter: q)))
            XCTAssertEqual(position.measure, measure)
            XCTAssertEqual(position.beat + 1, eighth)
        }
        let second = try PerformanceTiming(midi: loaded.midi, preparatoryMeasures: 0, startMeasure: 2)
        XCTAssertEqual(second.startSeconds, 2)

        // One written measure before measure 1 is the two-eighth pickup.
        let fromPickup = try PerformanceTiming(midi: loaded.midi, preparatoryMeasures: 1, startMeasure: 1)
        XCTAssertEqual(fromPickup.position(fromPickup.leadSeconds).beat, 4)
        XCTAssertEqual(fromPickup.position(fromPickup.leadSeconds).measure, 0)
        XCTAssertEqual(fromPickup.clicks.filter { $0.time < fromPickup.prepSeconds }.map(\.quarter), [0, 0.5])
        XCTAssertEqual(fromPickup.prepSeconds - fromPickup.leadSeconds, 0.5)

        // Starting before the score still counts complete nominal bars into the
        // downbeat of measure 1. The written pickup sounds inside the last one.
        let padded = try PerformanceTiming(midi: loaded.midi, preparatoryMeasures: 2, startMeasure: 1)
        XCTAssertEqual(padded.position(padded.leadSeconds).measure, -1)
        XCTAssertEqual(padded.position(padded.leadSeconds).beat, 0)
        XCTAssertEqual(padded.prepSeconds - padded.leadSeconds, 3)

        // A broken tie away from a barline disqualifies staff following.
        // Every barline attack still matches and establishes the written map.
        let orphanTie = note.replacingOccurrences(of: "</note>", with: "<tie type=\"stop\"/></note>")
        let barlines = try load(firstFullMeasure: [note, orphanTie, note])
        XCTAssertNil(barlines.score)
        XCTAssertTrue(barlines.hasWrittenBars)
        XCTAssertEqual(barlines.midi.measureRange, 0...2)
        XCTAssertEqual(barlines.midi.barMap.startQuarter(of: 2), 4)

        let rest = "<note><rest/><duration>1</duration></note>"
        let rejected = try load(firstFullMeasure: [rest, orphanTie, note])
        XCTAssertFalse(rejected.hasWrittenBars)
        XCTAssertEqual(rejected.midi.measureRange, 1...3)
    }

    func testSixteenthPickupKeepsItsPhaseAndItsComplementaryClosingMeasure() throws {
        let xml = """
            <score-partwise><part id="S">
            <measure number="0"><attributes><divisions>4</divisions><time><beats>6</beats><beat-type>8</beat-type></time></attributes>
            <direction><direction-type><words>In six</words></direction-type></direction>
            <note><rest/><duration>1</duration></note></measure>
            <measure number="1"><note><rest/><duration>12</duration></note></measure>
            <measure number="2"><note><rest/><duration>11</duration></note></measure>
            </part></score-partwise>
            """
        let notation = try MusicXMLScore(data: Data(xml.utf8))
        XCTAssertEqual(notation.measures.map(\.startQuarter), [0, 0.25, 3.25])
        XCTAssertEqual(notation.endQuarter, 6)
        let timing = try PerformanceTiming(midi: sixEightMIDI().usingWrittenScore(notation), preparatoryMeasures: 0)
        let lead = timing.position(0)
        XCTAssertEqual(lead.beat, 4)
        XCTAssertEqual(lead.f, 0.5, accuracy: 1e-9)
        let pickup = timing.position(timing.prepSeconds)
        XCTAssertEqual(pickup.beat, 5)
        XCTAssertEqual(pickup.f, 0.5, accuracy: 1e-9)
        XCTAssertEqual(timing.beatTime(0), timing.prepSeconds + 0.125)
        XCTAssertEqual(timing.beatTime(1), timing.prepSeconds + 0.375)
    }

    func testMeasure72PreparationPlaysMeasures70And71AndResumesAtTheSameAudioPosition() throws {
        let midi = try FollowingFixture.midi(quarters: 304), rate = 8000.0
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let source = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(midi.duration * rate))!
        source.frameLength = source.frameCapacity
        for i in 0..<Int(source.frameLength) { source.floatChannelData![0][i] = Float(i % 997 + 1) / 1000 }
        let prepared = try PreparedPerformance(midi: midi, source: source, preparation: 2, passages: [], startMeasure: 72)
        let segment = try XCTUnwrap(prepared.segments.first)
        let timing = prepared.timing
        XCTAssertEqual(timing.position(timing.leadSeconds).measure, 70)
        XCTAssertTrue(timing.position(timing.leadSeconds).preparing)
        XCTAssertEqual(timing.position(timing.prepSeconds).measure, 72)
        for (performanceTime, scoreQuarter) in [(0.5, 276.0), (2.5, 280), (4.5, 284), (8.5, 292)] {
            let destination = Int((performanceTime * rate).rounded())
            let original = Int((midi.seconds(atQuarter: scoreQuarter) * rate).rounded())
            XCTAssertEqual(segment.music.floatChannelData![0][destination], source.floatChannelData![0][original],
                           "Accompaniment must follow the original score during preparation and after the selected start")
        }
        let resumed = try PreparedPerformance.makeSegment(source: source, timing: timing, position: 1.25, end: prepared.end)
        XCTAssertEqual(resumed.music.floatChannelData![0][0], segment.music.floatChannelData![0][10000])
        XCTAssertGreaterThan(resumed.music.floatChannelData![0][0], 0)
    }

    func testPreparationBeforeTheScoreIsSilentAndZeroPreparationStartsAtTheChosenMeasure() throws {
        let base = try FollowingFixture.prepared()
        base.source.floatChannelData![0].initialize(repeating: 0.25, count: Int(base.source.frameLength))
        for (start, prep, firstSound, firstMeasure) in [(1, 2, 4.5, 1), (2, 2, 2.5, 1), (3, 0, 0.5, 3)] {
            let prepared = try PreparedPerformance(midi: base.midi, source: base.source, preparation: prep,
                                                   passages: [], startMeasure: start)
            let segment = try XCTUnwrap(prepared.segments.first)
            let frame = Int(firstSound * 8000)
            XCTAssertTrue((0..<frame).allSatisfy { segment.music.floatChannelData![0][$0] == 0 })
            XCTAssertEqual(segment.music.floatChannelData![0][frame], 0.25)
            XCTAssertEqual(prepared.timing.position(firstSound).measure, firstMeasure)
            XCTAssertEqual(prepared.timing.position(prepared.timing.prepSeconds).measure, start)
        }
    }

    @MainActor func testCarriedHeldNoteKeepsItsTimingWhenNormalPlaybackEntersFreePassage() async throws {
        let prepared = try FollowingFixture.prepared()
        let plan = try FollowingPlan(score: FollowingFixture.score(silentMeasures: 1, silentFrom: 2, sustainAcrossReturn: true), solo: FollowingFixture.solo,
            waits: [], freePassages: [PassageRange(start: 8, end: 12)], cadenzas: [])
        let audio = FollowingTestAudio(), input = FollowingTestInput()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var now = 0.0
        let following = LiveFollowing(diagnostics: FollowingDiagnostics(root: root), capture: input, clock: { now }, permission: { true })
        defer { following.stop() }
        try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
        audio.sourcePosition = 4; now = 4; following.tick()
        following.observe(pitch: 65, time: 4); following.observe(pitch: 65, time: 4.03)
        following.observe(pitch: 65, time: 4.48)
        audio.sourcePosition = 4.5; now = 4.5; following.tick()
        now = 4.51; following.tick()
        XCTAssertEqual(following.position, 4.51, accuracy: 0.04, "Carrying a held note into free time must not add its elapsed time twice")
    }

    @MainActor func testTiedNoteAcrossChosenStartCannotMoveFreeFollowingBackIntoPreparation() async throws {
        let base = try FollowingFixture.prepared()
        let prepared = try PreparedPerformance(midi: base.midi, source: base.source, preparation: 1, passages: [], startMeasure: 3)
        let plan = try FollowingPlan(score: FollowingFixture.score(silentMeasures: 3, sustainAcrossReturn: true), solo: FollowingFixture.solo,
            waits: [], freePassages: [PassageRange(start: 0, end: 12)], cadenzas: [])
        let audio = FollowingTestAudio(), input = FollowingTestInput()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var now = 0.0
        let following = LiveFollowing(diagnostics: FollowingDiagnostics(root: root), capture: input, clock: { now }, permission: { true })
        defer { following.stop() }
        try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
        audio.sourcePosition = 2.5; now = 2.5; following.tick()
        following.observe(pitch: 65, time: 2.52); following.observe(pitch: 65, time: 2.55)
        now = 2.56; following.tick()
        XCTAssertGreaterThanOrEqual(following.position, 2.5)
        XCTAssertEqual(prepared.timing.position(following.position).measure, 3)
        XCTAssertFalse(prepared.timing.position(following.position).preparing)
    }

    @MainActor func testSlightlyEarlyHeldEntranceAtSelectedStartReleasesItsWait() async throws {
        let base = try FollowingFixture.prepared()
        let prepared = try PreparedPerformance(midi: base.midi, source: base.source, preparation: 1, passages: [], startMeasure: 3)
        let plan = try FollowingPlan(score: FollowingFixture.score(silentMeasures: 0), solo: FollowingFixture.solo,
            waits: [WaitPoint(measure: 3, beat: 1)], cadenzas: [])
        let audio = FollowingTestAudio(), input = FollowingTestInput()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var now = 0.0
        let following = LiveFollowing(diagnostics: FollowingDiagnostics(root: root), capture: input, clock: { now }, permission: { true })
        defer { following.stop() }
        try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
        audio.sourcePosition = 2.45; now = 2.45; following.tick()
        following.observe(pitch: 60, time: 2.45)
        following.observe(pitch: 60, time: 2.48)
        XCTAssertEqual(audio.appended.count, 1, "A correct entrance 50 ms early should queue the next buffer")
        audio.sourcePosition = 2.5; now = 2.5; following.tick()
        following.observe(pitch: 60, time: 2.51)
        XCTAssertEqual(following.status, .following)
    }

    func testLongRestCounterKeepsTheOriginalScoreLocationAfterJumping() throws {
        let score = try FollowingFixture.score(soloRestMeasures: [1, 2])
        let schedule = try LongRestSchedule(score: score, staffID: FollowingFixture.solo, threshold: 1)
        let timing = try PerformanceTiming(midi: FollowingFixture.midi(), preparatoryMeasures: 1, startMeasure: 3)
        let preparing = ConductorSnapshot(time: 2, segmentStart: 0, timing: timing, state: .running)
        XCTAssertNil(LongRestDisplay(snapshot: preparing, schedule: schedule).counter)
        let downbeat = ConductorSnapshot(time: 2.5, segmentStart: 0, timing: timing, state: .running)
        XCTAssertEqual(LongRestDisplay(snapshot: downbeat, schedule: schedule).counter, "2/2")
    }

    @MainActor func testStartInsideFreePassageListensAfterCountInAndCuesItsReturn() async throws {
        let base = try FollowingFixture.prepared()
        let prepared = try PreparedPerformance(midi: base.midi, source: base.source, preparation: 1, passages: [], startMeasure: 2)
        let plan = try FollowingPlan(score: FollowingFixture.score(), solo: FollowingFixture.solo,
            waits: [], freePassages: [PassageRange(start: 0, end: 8)], cadenzas: [])
        let audio = FollowingTestAudio(), input = FollowingTestInput()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var now = 0.0
        let following = LiveFollowing(diagnostics: FollowingDiagnostics(root: root), capture: input, clock: { now }, permission: { true })
        defer { following.stop() }
        try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
        XCTAssertEqual(audio.played.first?.end, 2.5)
        audio.sourcePosition = 2.5; now = 2.5; following.tick()
        following.observe(pitch: 60, time: 2.52); following.observe(pitch: 60, time: 2.55)
        now = 2.56; following.tick()
        XCTAssertGreaterThanOrEqual(following.position, 2.5)
        XCTAssertEqual(prepared.timing.position(following.position).measure, 2)
        following.cue()
        XCTAssertEqual(audio.played.last?.position, 4.5)
        XCTAssertEqual(prepared.timing.position(following.position).measure, 3)
    }

    @MainActor func testPausedPracticeCanChooseAnotherMeasureAndResetKeepsIt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = PerformanceModel(defaults: UserDefaults(suiteName: UUID().uuidString)!, takeLibrary: TakeLibrary(root: root))
        model.prepared = try FollowingFixture.prepared()
        model.preparation = 2; model.state = .paused
        defer { model.reset(); model.audio.shutdown() }
        for invalid in ["0", "5", "2.5", "", "99999999999999999999999"] {
            XCTAssertFalse(model.chooseStartMeasure(invalid))
            XCTAssertEqual(model.state, .paused)
            XCTAssertEqual(model.prepared?.timing.startMeasure, 1)
        }
        XCTAssertTrue(model.chooseStartMeasure("3"))
        for _ in 0..<200 where model.state == .loading { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.state, .ready)
        XCTAssertEqual(model.prepared?.timing.startMeasure, 3)
        XCTAssertEqual(model.prepared?.timing.prepBeats, 8)
        model.reset()
        XCTAssertEqual(model.prepared?.timing.startMeasure, 3)
        XCTAssertEqual(model.elapsed(), 0)
        XCTAssertTrue(model.chooseStartMeasure("1"))
        for _ in 0..<200 where model.state == .loading { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.prepared?.timing.startMeasure, 1)
        XCTAssertEqual(model.state, .ready)
    }

    @MainActor func testStartInsideCadenzaPreparesThenWaitsForItsOriginalReturn() async throws {
        let passage = CadenzaPassage(startMeasure: 1, startBeat: 2, returnMeasure: 3, returnBeat: 1)
        let base = try FollowingFixture.prepared(cadenzas: [passage])
        base.source.floatChannelData![0].initialize(repeating: 0.25, count: Int(base.source.frameLength))
        let prepared = try PreparedPerformance(midi: base.midi, source: base.source, preparation: 1, passages: [passage], startMeasure: 2)
        XCTAssertEqual(prepared.segments.first?.end, 2.5)
        let resumed = try prepared.playbackSegment(0, from: 1.5)
        XCTAssertEqual(resumed.music.frameLength, 8000, "Resuming preparation must stop exactly at the selected cadenza wait.")
        XCTAssertEqual(prepared.segments.last?.position, 4.5)
        let plan = try FollowingPlan(score: FollowingFixture.score(), solo: FollowingFixture.solo,
            waits: [], cadenzas: prepared.passages)
        let input = FollowingTestInput(), audio = FollowingTestAudio()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var now = 0.0
        let following = LiveFollowing(diagnostics: FollowingDiagnostics(root: root), capture: input, clock: { now }, permission: { true })
        defer { following.stop() }
        try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
        XCTAssertEqual(audio.played.first?.end, 2.5)
        audio.sourcePosition = 2.5; now = 2.5; following.tick()
        XCTAssertEqual(following.status, .cadenza)
        following.cue()
        XCTAssertEqual(audio.played.last?.position, 4.5)
        XCTAssertEqual(prepared.timing.position(following.position).measure, 3)
        let after = try PreparedPerformance(midi: base.midi, source: base.source, preparation: 1, passages: [passage], startMeasure: 3)
        XCTAssertTrue(after.passages.isEmpty)
        XCTAssertEqual(after.segments.count, 1)
    }

    @MainActor func testLiveStartBypassesEarlierWaitAndWaitsAtChosenMeasureAfterPreparation() async throws {
        let base = try FollowingFixture.prepared()
        base.source.floatChannelData![0].initialize(repeating: 0.25, count: Int(base.source.frameLength))
        let prepared = try PreparedPerformance(midi: base.midi, source: base.source, preparation: 1, passages: [], startMeasure: 3)
        let plan = try FollowingPlan(score: FollowingFixture.score(silentMeasures: 0), solo: FollowingFixture.solo,
            waits: [WaitPoint(measure: 2, beat: 1), WaitPoint(measure: 3, beat: 1)], cadenzas: [])
        let input = FollowingTestInput(), audio = FollowingTestAudio()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var now = 0.0
        let following = LiveFollowing(diagnostics: FollowingDiagnostics(root: root), capture: input, clock: { now }, permission: { true })
        defer { following.stop() }
        try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
        XCTAssertEqual(audio.played.first?.end, 2.5)
        XCTAssertEqual(audio.played.first?.music.floatChannelData![0][4000], 0.25,
                       "Live preparation must sound the earlier measure without stopping at its wait point")
        XCTAssertEqual(following.status, .following)
        audio.sourcePosition = 2.5; now = 2.5; following.tick()
        XCTAssertEqual(following.status, .waiting)
        following.cue()
        XCTAssertEqual(audio.played.last?.position, 2.5)
        XCTAssertEqual(prepared.timing.position(following.position).measure, 3)
    }

    func testPreparationAudioAndClicksFollowThePrecedingTempoMap() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "fractional-tempo", withExtension: "mid", subdirectory: "Fixtures"))
        let midi = try MIDIFile(data: Data(contentsOf: url))
        let format = AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1)!
        let source = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 64000)!
        source.frameLength = 64000
        source.floatChannelData![0].initialize(repeating: 0.25, count: 64000)
        // Fixture: measure 2 is at 1.8125 seconds, after the tempo changes to 96.
        source.floatChannelData![0][14500] = 0.75
        source.floatChannelData![0][14501] = 0.5
        let prepared = try PreparedPerformance(midi: midi, source: source, preparation: 1, passages: [], startMeasure: 2)
        XCTAssertEqual(prepared.timing.position(0).bpm, 120)
        XCTAssertEqual(prepared.timing.prepSeconds, 2.3125)
        let segment = try XCTUnwrap(prepared.segments.first)
        XCTAssertTrue((0..<4000).allSatisfy { segment.music.floatChannelData![0][$0] == 0 })
        XCTAssertEqual(segment.music.floatChannelData![0][4000], 0.25)
        XCTAssertEqual(segment.music.floatChannelData![0][18500], 0.75)
        XCTAssertEqual(segment.music.floatChannelData![0][18501], 0.5)
        for beat in 0..<prepared.timing.totalBeats {
            let q = Double(beat), t = 0.5 + midi.seconds(atQuarter: q)
            XCTAssertEqual(prepared.timing.beatTime(beat), t, accuracy: 1e-9)
            XCTAssertNotEqual(segment.clicks.floatChannelData![0][Int((t*8000).rounded())+2], 0)
        }
        XCTAssertEqual(prepared.timing.position(2.3125).measure, 2)
        XCTAssertEqual(prepared.timing.musicalEnd, 4.8125)
        XCTAssertEqual(prepared.end, 8.5)
    }

    func testSelectedMeasureReceivesFullPreparationBeforeItsOriginalScorePosition() throws {
        let midi = try FollowingFixture.midi()
        let timing = try PerformanceTiming(midi: midi, preparatoryMeasures: 2, startMeasure: 3)
        XCTAssertEqual(timing.prepSeconds, 4.5)
        XCTAssertTrue(timing.position(0).leadIn)
        XCTAssertEqual(timing.position(0.5).measure, 1)
        XCTAssertEqual(timing.position(2.5).measure, 2)
        XCTAssertEqual(timing.position(4.5).measure, 3)
        XCTAssertEqual(timing.position(4.5).beat, 0)
        XCTAssertEqual(timing.position(6.5).measure, 4)
        XCTAssertEqual(timing.musicalEnd, 8.5)
        XCTAssertEqual(timing.totalBeats, 16)
    }
}
