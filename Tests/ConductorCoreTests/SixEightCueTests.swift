import AVFoundation
import XCTest
import ConductorCore
@testable import VirtualConductor

@MainActor final class SixEightCueTests: XCTestCase {
    // A two-eighth pickup, two full bars of solo, then an orchestral entrance
    // on written eighth four of measure three. The soloist plays a concert G.
    private func fixture(slow: Bool) throws -> (MusicXMLScore, MIDIFile) {
        let attributes = "<attributes><divisions>2</divisions><time><beats>6</beats><beat-type>8</beat-type></time></attributes>"
        func note(_ step: String?, _ eighths: Int) -> String {
            let pitch = step.map { "<pitch><step>\($0)</step><octave>4</octave></pitch>" } ?? "<rest/>"
            return "<note>\(pitch)<duration>\(eighths)</duration></note>"
        }
        func part(_ id: String, _ bars: [String]) -> String {
            let measures = bars.enumerated().map { index, bar in
                "<measure number=\"\(index)\">" + (index == 0 ? attributes : "") + bar + "</measure>"
            }.joined()
            return "<part id=\"\(id)\">\(measures)</part>"
        }
        let solo = part("S", [note("A", 2), note("C", 3) + note("D", 3), note("E", 6),
                              note("F", 3) + note("G", 3)])
        let orchestra = part("O", [note("B", 2), note(nil, 6), note(nil, 6), note(nil, 3) + note("B", 3)])
        let xml = Data("<score-partwise>\(solo)\(orchestra)</score-partwise>".utf8)
        let score = try MusicXMLScore(data: xml)
        let micros = slow ? 1_500_000 : 400_000
        var track: [UInt8] = [0, 255, 88, 4, 6, 3, 36, 8, 0, 255, 81, 3,
                              UInt8(micros >> 16), UInt8(truncatingIfNeeded: micros >> 8), UInt8(truncatingIfNeeded: micros)]
        // PPQN 24. Explicit durations independently establish the MIDI attack grid.
        for (ticks, pitch): (UInt8, UInt8) in [(24,69), (36,60), (36,62), (72,64), (36,65), (36,67)] {
            track += [0, 144, pitch, 90, ticks, 128, pitch, 0]
        }
        track += [0, 255, 47, 0]
        let header: [UInt8] = Array("MThd".utf8) + [0,0,0,6,0,0,0,1,0,24]
        let data = Data(header + Array("MTrk".utf8) + [0,0,0,UInt8(track.count)] + track)
        let midi = try MIDIFile(data: data)
        try ScorePreparation.Loaded.validateMapping(score: score, midi: midi)
        return (score, midi.usingWrittenScore(score))
    }

    func testFourthWrittenEighthWaitsForTheSameConcertGInBothPatterns() async throws {
        for slow in [false, true] {
            let (score, midi) = try fixture(slow: slow)
            let plan = try FollowingPlan(score: score, solo: FollowingFixture.solo,
                                         waits: [WaitPoint(measure: 3, beat: 4)], cadenzas: [])
            XCTAssertEqual(plan.waits, [8.5])
            let prepared = try PreparedPerformance(midi: midi, source: FollowingFixture.prepared().source,
                                                   preparation: 0, passages: [])
            let audio = FollowingTestAudio()
            var now = 0.0
            let following = LiveFollowing(capture: FollowingTestInput(), clock: { now }, permission: { true })
            try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
            let entrance = prepared.timing.performanceTime(scoreSeconds: midi.seconds(atQuarter: 8.5))
            audio.sourcePosition = entrance
            now = entrance
            following.tick()
            XCTAssertEqual(following.status, .waiting)
            for offset in [0.01, 0.04] { following.observe(pitch: 65, time: now + offset) }
            XCTAssertEqual(following.status, .waiting)
            for offset in [0.10, 0.13] { following.observe(pitch: 67, time: now + offset) }
            XCTAssertEqual(audio.played.last?.position, entrance)
            XCTAssertEqual(prepared.timing.position(entrance).beat, slow ? 3 : 1)
            following.stop()
        }
    }

    func testTwoFullOrchestralRestBarsAllowFreeRubatoUntilTheWrittenReturn() async throws {
        for slow in [false, true] {
            let (score, midi) = try fixture(slow: slow)
            let plan = try FollowingPlan(score: score, solo: FollowingFixture.solo, waits: [], cadenzas: [],
                                         followWrittenCadenzas: true)
            XCTAssertEqual(plan.writtenCadenzas, [PassageRange(start: 1, end: 8.5)])
            let prepared = try PreparedPerformance(midi: midi, source: FollowingFixture.prepared().source,
                                                   preparation: 0, passages: [], startMeasure: 1)
            let audio = FollowingTestAudio()
            var now = 0.0
            let following = LiveFollowing(capture: FollowingTestInput(), clock: { now }, permission: { true })
            try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
            now = prepared.timing.prepSeconds
            audio.sourcePosition = now
            following.tick()
            XCTAssertTrue(following.canCue)
            for (index, pitch) in [60, 62, 64, 65, 67].enumerated() {
                now += [0.1, 0.8, 0.25, 2.6, 1.7][index]
                following.observe(pitch: pitch, time: now)
                following.observe(pitch: pitch, time: now + 0.03)
                if pitch != 67 { XCTAssertEqual(audio.played.count, 1) }
            }
            XCTAssertFalse(following.canCue)
            let entrance = prepared.timing.performanceTime(scoreSeconds: midi.seconds(atQuarter: 8.5))
            XCTAssertEqual(audio.played.last?.position, entrance)
            XCTAssertEqual(prepared.timing.position(entrance).pattern, slow ? .six : .two)
            following.stop()
        }
    }

    func testLongRestCountsWrittenBarsAndCuesTheFourthEighth() throws {
        for slow in [false, true] {
            let (score, midi) = try fixture(slow: slow)
            let staff = MusicXMLStaffID(partID: "O", staffNumber: 1)
            let schedule = try LongRestSchedule(score: score, staffID: staff, threshold: 2)
            let run = try XCTUnwrap(schedule.runs.first)
            XCTAssertEqual(run.fullRestMeasures.map(\.number), ["1", "2"])
            XCTAssertEqual(run.entrance?.quarter, 8.5)
            XCTAssertEqual(run.cue?.beat, 4)
            let timing = try PerformanceTiming(midi: midi, preparatoryMeasures: 1)
            func display(_ q: Double) -> LongRestDisplay {
                LongRestDisplay(snapshot: ConductorSnapshot(time: timing.performanceTime(scoreSeconds: midi.seconds(atQuarter: q)),
                    segmentStart: 0, timing: timing, state: .running), schedule: schedule)
            }
            XCTAssertNil(display(0).counter)
            XCTAssertEqual(display(1).counter, "1/2")
            XCTAssertEqual(display(7).counter, "2/2")
            XCTAssertNil(display(8.49).cueBeat)
            XCTAssertEqual(display(8.5).cueBeat, 4)
            XCTAssertNil(display(9).cueBeat)
        }
    }

    func testPedalPassageInThePickupReopensAndCuesTheWrittenReturn() async throws {
        for slow in [false, true] {
            let (score, midi) = try fixture(slow: slow)
            let pedal = CadenzaPassage(startMeasure: 0, startBeat: 6, returnMeasure: 1, returnBeat: 4)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: url) }
            let store = CadenzaSettings(fileURL: url)
            let fingerprint = String(repeating: "a", count: 64)
            let bridge = Data("""
                {"schemaVersion":1,"midiSHA256":"\(fingerprint)","passages":[{"startMeasure":0,"startBeat":6,"returnMeasure":1,"returnBeat":4}]}
                """.utf8)
            _ = try store.importBridge(data: bridge, fingerprint: fingerprint, midi: midi, audioDuration: 8)
            let reopened = try CadenzaSettings(fileURL: url).load(fingerprint: fingerprint)
            XCTAssertEqual(reopened, [pedal])
            let prepared = try PreparedPerformance(midi: midi, source: FollowingFixture.prepared().source,
                                                   preparation: 0, passages: reopened)
            let plan = try FollowingPlan(score: score, solo: FollowingFixture.solo, waits: [], cadenzas: prepared.passages)
            let audio = FollowingTestAudio()
            var now = 0.0
            let following = LiveFollowing(capture: FollowingTestInput(), clock: { now }, permission: { true })
            try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
            now = prepared.timing.performanceTime(scoreSeconds: midi.seconds(atQuarter: 0.5))
            audio.sourcePosition = now
            following.tick()
            XCTAssertEqual(following.status, .cadenza)
            now += 4
            following.tick()
            XCTAssertEqual(following.status, .cadenza)
            following.cue()
            XCTAssertEqual(audio.played.last?.position, prepared.timing.performanceTime(scoreSeconds: midi.seconds(atQuarter: 2.5)))
            following.stop()
        }
    }

    func testAccompanimentTracksRubatoWithinToleranceAndKeepsItsPattern() async throws {
        for slow in [false, true] {
            let (score, midi) = try fixture(slow: slow)
            let plan = try FollowingPlan(score: score, solo: FollowingFixture.solo, waits: [], cadenzas: [])
            let prepared = try PreparedPerformance(midi: midi, source: FollowingFixture.prepared().source,
                                                   preparation: 0, passages: [])
            let audio = FollowingTestAudio()
            var now = 0.0
            let defaults = UserDefaults(suiteName: UUID().uuidString)!
            let following = LiveFollowing(capture: FollowingTestInput(), clock: { now }, permission: { true }, defaults: defaults)
            following.tolerance = 5
            try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
            let opening = prepared.timing.prepSeconds
            for frame in 1...Int((opening + midi.duration / 1.12) * 100) {
                now = Double(frame) / 100
                audio.sourcePosition += (audio.rates.last ?? 1) / 100
                following.tick()
                if now >= opening {
                    let q = midi.quarter(atSeconds: (now - opening) * 1.12)
                    following.observe(pitch: plan.notes.last { $0.startQuarter <= q }?.pitch, time: now)
                }
            }
            XCTAssertGreaterThan(try XCTUnwrap(audio.rates.max()), 1.01)
            XCTAssertTrue(audio.rates.allSatisfy { (0.95...1.05).contains($0) })
            XCTAssertEqual(prepared.timing.position(following.position).pattern, slow ? .six : .two)
            following.stop()
        }
    }

    func testFreePassageCanEndAtTheExclusiveEndOfAFullOrShortenedFinalBar() throws {
        let sixEight = "<time><beats>6</beats><beat-type>8</beat-type></time>"
        let fourFour = "<time><beats>4</beats><beat-type>4</beat-type></time>"
        for (meter, openingDuration, lastDuration, measure, beat, end) in [
            (sixEight, 2, 4, 2, 5.0, 3.0), (sixEight, 6, 6, 3, 1.0, 6.0), (fourFour, 8, 8, 3, 1.0, 8.0)
        ] {
            let xml = """
                <score-partwise><part id="S"><measure number="1"><attributes><divisions>2</divisions>\(meter)</attributes>
                <note><pitch><step>C</step><octave>4</octave></pitch><duration>\(openingDuration)</duration></note></measure>
                <measure number="2"><note><pitch><step>D</step><octave>4</octave></pitch><duration>\(lastDuration)</duration></note></measure>
                </part></score-partwise>
                """
            let score = try MusicXMLScore(data: Data(xml.utf8))
            let resolved = try XCTUnwrap(score.quarter(atWrittenMeasure: measure, beat: beat, includingEnd: true))
            XCTAssertEqual(resolved, end)
            XCTAssertNil(score.quarter(atWrittenMeasure: measure, beat: beat))
            XCTAssertNil(score.quarter(atWrittenMeasure: measure, beat: beat + 0.5, includingEnd: true))
            let plan = try FollowingPlan(score: score, solo: FollowingFixture.solo, waits: [],
                                         freePassages: [.init(start: 0, end: resolved)], cadenzas: [])
            XCTAssertEqual(plan.freePassages.first?.end, end)
        }
    }

    func testLaterDownbeatsRoundTripAtParsedMusicXMLBarlinesAfterATupletPickup() throws {
        let rest = "<note><rest/><duration>9</duration></note>"
        let note = "<note><pitch><step>D</step><octave>4</octave></pitch><duration>9</duration></note>"
        let xml = """
            <score-partwise><part id="S"><measure number="0"><attributes><divisions>3</divisions>
            <time><beats>6</beats><beat-type>8</beat-type></time></attributes><note><rest/><duration>1</duration></note></measure>
            <measure number="1">\(rest)</measure><measure number="2">\(rest)</measure>
            <measure number="3">\(note)</measure><measure number="4">\(rest)</measure></part></score-partwise>
            """
        let score = try MusicXMLScore(data: Data(xml.utf8))
        for (number, bar) in score.measures.enumerated().dropFirst() {
            let q = try XCTUnwrap(score.quarter(atWrittenMeasure: number, beat: 1))
            XCTAssertEqual(q, bar.startQuarter)
            XCTAssertEqual(score.writtenPosition(atQuarter: q)?.measure, number)
            XCTAssertEqual(score.writtenPosition(atQuarter: q)?.beat, 1)
        }
        let begin = try XCTUnwrap(score.quarter(atWrittenMeasure: 3, beat: 1))
        let entrance = try XCTUnwrap(score.staves.first?.notes.first?.startQuarter)
        XCTAssertEqual(begin, entrance)
        let midi = try FollowingFixture.midi().usingWrittenBars(score.barMap)
        let pedal = CadenzaPassage(startMeasure: 2, startBeat: 1, returnMeasure: 3, returnBeat: 1)
        let compiled = try XCTUnwrap(compileCadenzas([pedal], midi: midi, audioDuration: 8).first)
        XCTAssertEqual(compiled.returnQuarter, entrance)
        let free = PassageRange(start: begin, end: score.measures[3].endQuarter)
        let plan = try FollowingPlan(score: score, solo: FollowingFixture.solo, waits: [], freePassages: [free], cadenzas: [compiled])
        XCTAssertEqual(plan.freePassages, [free])
        XCTAssertEqual(score.quarter(atWrittenMeasure: 5, beat: 1, includingEnd: true), score.endQuarter)
        XCTAssertNil(score.quarter(atWrittenMeasure: 5, beat: 1))
    }

    func testTupletPickupCuesUseTheSameNotationTimeAsTheSoloLine() throws {
        let xml = """
            <score-partwise><part id="S"><measure number="0">
            <attributes><divisions>7</divisions><time><beats>6</beats><beat-type>8</beat-type></time></attributes>
            <note><pitch><step>C</step><octave>4</octave></pitch><duration>2</duration></note></measure>
            <measure number="1"><note><pitch><step>D</step><octave>4</octave></pitch><duration>21</duration></note></measure>
            </part></score-partwise>
            """
        let score = try MusicXMLScore(data: Data(xml.utf8))
        let midi = try FollowingFixture.midi().usingWrittenBars(score.barMap)
        let pedal = CadenzaPassage(startMeasure: 0, startBeat: 6.4285714, returnMeasure: 1, returnBeat: 1)
        let compiled = try XCTUnwrap(compileCadenzas([pedal], midi: midi, audioDuration: 8).first)
        let plan = try FollowingPlan(score: score, solo: FollowingFixture.solo,
                                     waits: [.init(measure: 0, beat: 6.4285714), .init(measure: 1, beat: 1)], cadenzas: [])
        XCTAssertEqual(plan.waits, [compiled.startQuarter, compiled.returnQuarter])
        XCTAssertEqual(compiled.returnQuarter, 2.0 / 7)
        XCTAssertEqual(score.writtenPosition(atQuarter: compiled.returnQuarter)?.beat, 1)
        XCTAssertNil(score.quarter(atWrittenMeasure: 0, beat: 6))
    }

    func testLocalStraussWrittenEntrancesWhenExportsAreAvailable() throws {
        guard let path = ProcessInfo.processInfo.environment["VC_SIX_EIGHT_EXPORTS"] else {
            throw XCTSkip("Set VC_SIX_EIGHT_EXPORTS to the folder containing the Andante and Rondo exports.")
        }
        let directory = URL(fileURLWithPath: path)
        func load(_ name: String) throws -> ScorePreparation.Loaded {
            let base = directory.appendingPathComponent(name)
            let midi = try MIDIFile(data: Data(contentsOf: base.appendingPathExtension("mid")))
            return ScorePreparation.Loaded(musicXML: base.appendingPathExtension("musicxml"), identity: nil, midi: midi, midiFingerprint: name)
        }
        let andante = try load("Andante")
        let score = try XCTUnwrap(andante.score)
        let horn = MusicXMLStaffID(partID: "P11", staffNumber: 1)
        let wait = WaitPoint(measure: 23, beat: 4)
        let plan = try FollowingPlan(score: score, solo: horn, waits: [wait], cadenzas: [])
        XCTAssertEqual(plan.waits, [67.5])
        XCTAssertEqual(wait.entrance(in: plan.notes, score: score)?.pitch, 60)
        let rest = try LongRestSchedule(score: score, staffID: horn, threshold: 2)
        XCTAssertEqual(rest.runs.first?.fullMeasureCount, 22)
        XCTAssertEqual(rest.runs.first?.entrance?.quarter, 66)
        let rondo = try load("Rondo")
        XCTAssertTrue(rondo.hasWrittenBars)
        XCTAssertNil(rondo.score)
        XCTAssertNotNil(rondo.unavailable)
    }
}
