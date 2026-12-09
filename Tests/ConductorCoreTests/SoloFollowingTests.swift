import XCTest
import AVFoundation
import ConductorCore
@testable import VirtualConductor

enum FollowingFixture {
    static func score(silentMeasures: Int = 2, silentFrom: Int = 0, transpose: Int = 0, restAcrossReturn: Bool = false, sustainAcrossReturn: Bool = false, soloRestMeasures: Set<Int> = []) throws -> MusicXMLScore {
        let names = ["C", "D", "E", "F"]
        let attributes = "<attributes><divisions>1</divisions><time><beats>4</beats><beat-type>4</beat-type></time><transpose><chromatic>\(transpose)</chromatic></transpose></attributes>"
        let solo = (0..<4).map { m in
            "<measure number=\"\(m+1)\">" + (m == 0 ? attributes : "") + names.enumerated().map { beat, name in
                if soloRestMeasures.contains(m) || (restAcrossReturn && ((m == 1 && beat == 3) || (m == 2 && beat == 0))) { return "<note><rest/><duration>1</duration></note>" }
                if sustainAcrossReturn && ((m == 1 && beat == 3) || (m == 2 && beat == 0)) {
                    return "<note><pitch><step>F</step><octave>4</octave></pitch><duration>1</duration><tie type=\"\(m == 1 ? "start" : "stop")\"/></note>"
                }
                return "<note><pitch><step>\(name)</step><octave>4</octave></pitch><duration>1</duration></note>"
            }.joined() + "</measure>"
        }.joined()
        let orchestra = (0..<4).map { m in
            "<measure number=\"\(m+1)\">" + (m == 0 ? attributes : "") + "<note>" +
            ((silentFrom..<(silentFrom + silentMeasures)).contains(m) ? "<rest/>" : "<pitch><step>C</step><octave>3</octave></pitch>") + "<duration>4</duration></note></measure>"
        }.joined()
        return try MusicXMLScore(data: Data("<score-partwise><part-list><score-part id=\"S\"><part-name>Solo</part-name></score-part><score-part id=\"O\"><part-name>Orchestra</part-name></score-part></part-list><part id=\"S\">\(solo)</part><part id=\"O\">\(orchestra)</part></score-partwise>".utf8))
    }
    static var solo: MusicXMLStaffID { MusicXMLStaffID(partID: "S", staffNumber: 1) }
    static func midi(quarters: Int = 16) throws -> MIDIFile {
        var track: [UInt8] = []
        for _ in 0..<quarters { track += [0, 0x90, 60, 90, 0x83, 0x60, 0x80, 60, 0] }
        track += [0, 0xff, 0x2f, 0]
        let n = track.count
        return try MIDIFile(data: Data(Array("MThd".utf8) + [0,0,0,6,0,0,0,1,1,0xe0] + Array("MTrk".utf8) + [0,0,UInt8(n >> 8),UInt8(n & 255)] + track))
    }
    static func prepared(cadenzas: [CadenzaPassage] = []) throws -> PreparedPerformance {
        let midi = try midi(), format = AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1)!
        let source = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 64000)!
        source.frameLength = 64000; source.floatChannelData![0].initialize(repeating: 0, count: 64000)
        return try PreparedPerformance(midi: midi, source: source, preparation: 0, passages: cadenzas)
    }
}

final class SoloFollowingTests: XCTestCase {
    func testLiveCaptureHearsEitherInterfaceInputAndOppositePolarity() throws {
        let rate = 12000.0
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1200))
        buffer.frameLength = 1200
        let channels = try XCTUnwrap(buffer.floatChannelData)
        let storage = CaptureStorage(rate: rate, streaming: true)
        // One plugged-in microphone just above the analysis floor, followed by
        // the same microphone on the other input and a polarity-inverted pair.
        for (first, second): (Float, Float) in [(1, 0), (0, 1), (1, -1)] {
            for i in 0..<1200 {
                let note = Float(sin(2 * .pi * 220 * Double(i) / rate)) * 0.00024
                channels[0][i] = note * first
                channels[1][i] = note * second
            }
            storage.receiveLive(UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList), frames: 1200,
                                timestamp: AVAudioTime(hostTime: 0).audioTimeStamp, rate: rate)
            let batch = try XCTUnwrap(storage.stream?.drain())
            var analyzer = SoloAudioAnalyzer(sampleRate: rate)
            XCTAssertEqual(analyzer.process(batch.samples).last?.pitch, 57)
        }
    }
    func testLightlyTonguedRepeatUsesTheDipAndBothClocks() throws {
        let midi = try FollowingFixture.midi()
        let notes = [MIDINote(pitch: 69, startQuarter: 0, endQuarter: 1),
                     MIDINote(pitch: 69, startQuarter: 1, endQuarter: 3)]
        // An early dip and a dip at the written repetition, without a silent frame.
        let samples: [Float] = (0..<9000).map { i in
            let t = Double(i) / 12000
            let dipped = (0.18..<0.22).contains(t) || (0.49..<0.53).contains(t)
            return Float((dipped ? 0.10 : 0.20) * sin(2 * .pi * 440 * t))
        }
        var analyzer = SoloAudioAnalyzer(sampleRate: 12000), tracker = SoloTracker()
        var onsets: [Double] = []
        for frame in analyzer.process(samples) {
            let quarter = midi.quarter(atSeconds: frame.time)
            let soft = frame.softAttack && tracker.acceptsSoftRepeat(pitch: frame.pitch, time: frame.time,
                quarter: quarter, notes: notes, midi: midi)
            if tracker.observe(pitch: frame.pitch, time: frame.time, notes: notes, expectedQuarter: quarter,
                               free: false, midi: midi, rearticulated: frame.rearticulated || soft) != nil {
                onsets.append(frame.time)
            }
        }
        XCTAssertEqual(onsets.count, 2)
        XCTAssertEqual(try XCTUnwrap(onsets.last), 0.53, accuracy: 0.03)
    }

    func testHeldPitchDoesNotJumpAcrossInterveningNotesOnAnAmplitudeAccent() throws {
        let notes = [60, 62, 64, 60].enumerated().map { MIDINote(pitch: $1, startQuarter: Double($0), endQuarter: Double($0 + 1)) }
        let midi = try FollowingFixture.midi()
        var tracker = SoloTracker()
        for t in [0.0, 0.03] { _ = tracker.observe(pitch: 60, time: t, notes: notes, expectedQuarter: 0, free: false, midi: midi) }
        _ = tracker.observe(pitch: 60, time: 0.2, notes: notes, expectedQuarter: 0.4, free: false, midi: midi, rearticulated: true)
        XCTAssertEqual(tracker.index, 0)
    }

    func testWrongFreePassagePitchCannotJumpToADistantOrchestralReturn() throws {
        let notes = (0..<7).map { MIDINote(pitch: 60+$0, startQuarter: Double($0), endQuarter: Double($0+1)) }
        let midi = try FollowingFixture.midi()
        var tracker = SoloTracker()
        for t in [0.0, 0.03] {
            _ = tracker.observe(pitch: 65, time: t, notes: notes, expectedQuarter: 0, free: true, midi: midi, throughQuarter: 5)
        }
        XCTAssertNil(tracker.index)
        tracker.reset(notes: notes, quarter: 4)
        for t in [3.0, 3.03] {
            _ = tracker.observe(pitch: 66, time: t, notes: notes, expectedQuarter: 4, free: true, midi: midi, throughQuarter: 5)
        }
        XCTAssertNil(tracker.index)
    }

    func testSteadyLeadInKeepsTheOrchestraAlignedThroughAHeldReturnNote() throws {
        let midi = try FollowingFixture.midi()
        let beats = [0.0, 2, 4, 4 + 1.0/3, 4 + 2.0/3, 5, 9]
        let notes = zip(beats, beats.dropFirst()).enumerated().map {
            MIDINote(pitch: 60 + $0.offset, startQuarter: $0.element.0, endQuarter: $0.element.1)
        }
        for pace in [0.94, 1.06, 1.6] {
            var tracker = SoloTracker(), tempo = FollowingTempo()
            for note in notes {
                let onset = midi.seconds(atQuarter: note.startQuarter) / pace
                for t in [onset, onset + 0.015] {
                    tracker.observe(pitch: note.pitch, time: t, notes: notes, expectedQuarter: note.startQuarter, free: true, midi: midi)
                }
            }
            let scoreTime = midi.seconds(atQuarter: 5)
            tracker.beginAccompaniedPhrase(scoreTime: scoreTime, tolerance: 0.1)
            XCTAssertEqual(tempo.rate, 1)
            if pace > 1.1 {
                XCTAssertEqual(tracker.rate, 1, "Extreme rubato must not set the return tempo")
                continue
            }
            var position = scoreTime
            for frame in 1...90 {
                let elapsed = Double(frame) * 0.02
                let target = scoreTime + (elapsed + 0.035) * pace
                let rate = tempo.update(delta: 0.02, tolerance: 0.1, trackedRate: tracker.rate,
                                        phaseError: target - position, age: 0)
                XCTAssertTrue((0.9...1.1).contains(rate))
                position += 0.02 * rate
                XCTAssertLessThan(abs(position - target), 0.055)
            }
        }
    }

    func testTripletTempoUsesThePhraseDespiteFrameTimingJitter() throws {
        let midi = try FollowingFixture.midi(), pace = 0.94
        let notes = (0..<8).map { MIDINote(pitch: 60 + $0, startQuarter: Double($0)/3, endQuarter: Double($0+1)/3) }
        var tracker = SoloTracker()
        for (i, note) in notes.enumerated() {
            let onset = midi.seconds(atQuarter: note.startQuarter) / pace + (i.isMultiple(of: 2) ? 0 : 0.025)
            for t in [onset, onset + 0.02] { _ = tracker.observe(pitch: note.pitch, time: t, notes: notes, expectedQuarter: note.startQuarter, free: false, midi: midi) }
        }
        XCTAssertEqual(tracker.index, 7)
        XCTAssertEqual(tracker.rate, pace, accuracy: 0.04)
    }
    func testShortMarkedCadenzaUsesTheLastSoundingStaffsFractionalRelease() throws {
        let header = "<attributes><divisions>2</divisions><time><beats>4</beats><beat-type>4</beat-type></time></attributes>"
        let soloNote = "<note><pitch><step>C</step><octave>5</octave></pitch><duration>2</duration></note>"
        let chord = "<note><pitch><step>C</step><octave>3</octave></pitch><duration>1</duration></note>"
        let score = """
        <score-partwise><part id="S"><measure number="1">\(header)\(String(repeating: soloNote, count: 4))</measure></part>
        <part id="O"><measure number="1">\(header)\(chord)<direction><direction-type><words>Cadenza</words></direction-type></direction>
        <note><rest/><duration>6</duration></note>\(chord)</measure></part></score-partwise>
        """
        func detected(_ xml: String) throws -> [PassageRange] {
            try FollowingPlan(score: MusicXMLScore(data: Data(xml.utf8)), solo: FollowingFixture.solo,
                              waits: [], cadenzas: [], followWrittenCadenzas: true).writtenCadenzas
        }
        XCTAssertEqual(try detected(score), [PassageRange(start: 0.5, end: 3.5)])
        XCTAssertTrue(try detected(score.replacingOccurrences(of: "Cadenza", with: "dolce")).isEmpty)
    }

    func testWrittenCadenzaFollowsTheScoreWithSavedPedalBoundaries() throws {
        let score = try FollowingFixture.score()
        let midi = try FollowingFixture.midi()
        let saved = try compileCadenzas([CadenzaPassage(startMeasure: 1, startBeat: 2, returnMeasure: 3, returnBeat: 1)],
                                        midi: midi, audioDuration: 8)
        let plan = try FollowingPlan(score: score, solo: FollowingFixture.solo, waits: [], cadenzas: saved,
                                     followWrittenCadenzas: true)
        XCTAssertEqual(plan.freePassages, [PassageRange(start: 0, end: 8)])
        XCTAssertTrue(plan.cadenzas.isEmpty)
        let manual = try FollowingPlan(score: score, solo: FollowingFixture.solo, waits: [], cadenzas: saved,
                                       followWrittenCadenzas: false)
        XCTAssertEqual(manual.cadenzas, saved)
        XCTAssertTrue(manual.freePassages.isEmpty)
    }

    func testCustomPedalStopsInsideAnInferredPassageAreKeptTogether() throws {
        let saved = try compileCadenzas([
            CadenzaPassage(startMeasure: 1, startBeat: 1.5, returnMeasure: 1, returnBeat: 2),
            CadenzaPassage(startMeasure: 2, startBeat: 1, returnMeasure: 3, returnBeat: 1)
        ], midi: FollowingFixture.midi(), audioDuration: 8)
        let plan = try FollowingPlan(score: FollowingFixture.score(), solo: FollowingFixture.solo, waits: [],
                                     cadenzas: saved, followWrittenCadenzas: true)
        XCTAssertTrue(plan.writtenCadenzas.isEmpty)
        XCTAssertEqual(plan.cadenzas, saved)
    }

    func testUnmarkedSoloSilenceUsesBoundedFollowing() throws {
        let score = try FollowingFixture.score(transpose: -7)
        let plan = try FollowingPlan(score: score, solo: FollowingFixture.solo, waits: [WaitPoint(measure: 1, beat: 2)], cadenzas: [])
        XCTAssertEqual(plan.notes.prefix(4).map(\.pitch), [53,55,57,58])
        XCTAssertEqual(plan.waits, [1])
        XCTAssertTrue(plan.freePassages.isEmpty)
        XCTAssertThrowsError(try FollowingPlan(score: score, solo: FollowingFixture.solo, waits: [WaitPoint(measure: 1, beat: 1.5)], cadenzas: []))
        XCTAssertThrowsError(try FollowingPlan(score: score, solo: FollowingFixture.solo, waits: [WaitPoint(measure: 0, beat: 1)], cadenzas: []))
    }
    func testOldSettingsEnableWrittenCadenzasAndRememberThePedalChoice() throws {
        let data = Data(#"{"enabled":true,"waits":[{"measure":2,"beat":1}]}"#.utf8)
        var config = try JSONDecoder().decode(FollowingConfiguration.self, from: data)
        XCTAssertTrue(config.enabled)
        XCTAssertTrue(config.followWrittenCadenzas)
        config.followWrittenCadenzas = false
        XCTAssertEqual(config.waits, [WaitPoint(measure: 2, beat: 1)])
        XCTAssertTrue(config.freePassages.isEmpty)
        let range = PassageRange(start: 1.5, end: 4)
        config.freePassages = [range]
        let saved = try JSONEncoder().encode(config)
        let restored = try JSONDecoder().decode(FollowingConfiguration.self, from: saved)
        XCTAssertFalse(restored.followWrittenCadenzas)
        XCTAssertEqual(restored.freePassages, [range])
        let score = try FollowingFixture.score()
        func plan(_ ranges: [PassageRange]) throws -> FollowingPlan {
            try FollowingPlan(score: score, solo: FollowingFixture.solo, waits: [], freePassages: ranges, cadenzas: [])
        }
        XCTAssertEqual(try plan([range]).freePassages, [range])
        XCTAssertThrowsError(try plan([range, range]))
        XCTAssertThrowsError(try plan([PassageRange(start: 7, end: 9)]))
        XCTAssertThrowsError(try plan([PassageRange(start: 4, end: 2)]))
    }

    func testCadenzaOverridesConfiguredFreeFollowing() throws {
        let midi = try FollowingFixture.midi()
        let cadenzas = try compileCadenzas([CadenzaPassage(startMeasure: 1, startBeat: 1, returnMeasure: 2, returnBeat: 1)], midi: midi, audioDuration: 8)
        let plan = try FollowingPlan(score: FollowingFixture.score(), solo: FollowingFixture.solo, waits: [], freePassages: [PassageRange(start: 0, end: 8)], cadenzas: cadenzas)
        XCTAssertEqual(plan.freePassages, [PassageRange(start: 4, end: 8)])
    }
    func testDistinctWrittenPhraseRecoversAfterSeveralInaudibleCadenzaNotes() throws {
        let pitches = [60, 61, 62, 63, 64, 65, 66, 70, 69, 67, 68, 72]
        let notes = pitches.enumerated().map { MIDINote(pitch: $1, startQuarter: Double($0), endQuarter: Double($0 + 1)) }
        let midi = try FollowingFixture.midi()
        var tracker = SoloTracker()
        func attack(_ pitch: Int, _ time: Double) -> Int? {
            for offset in [0.0, 0.01] {
                if let match = tracker.observe(pitch: pitch, time: time + offset, notes: notes, expectedQuarter: 1,
                                               free: true, midi: midi, throughQuarter: 11) { return match }
            }
            return nil
        }
        XCTAssertEqual(attack(60, 0), 0)
        XCTAssertNil(attack(70, 1))
        XCTAssertNil(attack(69, 12))
        XCTAssertNil(attack(67, 12.1))
        XCTAssertEqual(attack(68, 13.5), 10)
        XCTAssertEqual(attack(72, 16), 11)
    }

    func testTrackerToleratesWrongAndSkippedNotesWithoutAdvancingOnHeldPitch() throws {
        let notes = try FollowingFixture.score().staves[0].notes, midi = try FollowingFixture.midi()
        var tracker = SoloTracker()
        tracker.reset(notes: notes, quarter: 0)
        func observe(_ pitch: Int?, _ time: Double) -> Int? {
            _ = tracker.observe(pitch: pitch, time: time, notes: notes, expectedQuarter: 0, free: true, midi: midi)
            return tracker.observe(pitch: pitch, time: time + 0.03, notes: notes, expectedQuarter: 0, free: true, midi: midi)
        }
        XCTAssertEqual(observe(60, 0), 0)
        XCTAssertNil(observe(61, 1))
        XCTAssertEqual(observe(64, 2), 2) // missed D
        XCTAssertNil(observe(64, 20)) // held indefinitely, no invented progress
        XCTAssertEqual(tracker.index, 2)
        XCTAssertNil(observe(nil, 21))
        XCTAssertEqual(observe(65, 22), 3)
    }
    func testToleranceAndTrackingLossHoldTheEstablishedPace() {
        var tempo = FollowingTempo()
        for _ in 0..<100 {
            let rate = tempo.update(delta: 0.02, tolerance: 0.1, trackedRate: 0.2, phaseError: -5, age: 0)
            XCTAssertGreaterThanOrEqual(rate, 0.9); XCTAssertLessThanOrEqual(rate, 1.1)
        }
        let slow = tempo.rate
        XCTAssertEqual(tempo.update(delta: 0.02, tolerance: 0.1, trackedRate: 2, phaseError: 3, age: 1), slow)
        for _ in 0..<150 { _ = tempo.update(delta: 0.02, tolerance: 0.1, trackedRate: 2, phaseError: 3, age: 3) }
        XCTAssertEqual(tempo.rate, slow, accuracy: 0.001)
    }
    func testLivePitchDetectsInstrumentDominantOverLeakageAndRejectsSilence() {
        let rate = 48000.0
        for pitch in [48, 53, 60, 69, 77] {
            let frequency = 440 * pow(2, Double(pitch - 69) / 12)
            let samples = (0..<3600).map { i -> Float in
                let t = Double(i) / rate
                return Float(0.15 * sin(2 * .pi * frequency * t) + 0.05 * sin(4 * .pi * frequency * t) + 0.004 * sin(2 * .pi * 233 * t))
            }
            XCTAssertEqual(LivePitch.detect(samples: samples, sampleRate: rate), pitch)
        }
        XCTAssertNil(LivePitch.detect(samples: [Float](repeating: 0, count: 3600), sampleRate: rate))
    }
    func testLiveQueueIsBoundedAndRecoversAfterOverflow() {
        let stream = LiveSampleBuffer(rate: 8000)
        stream.write(count: 32768, start: 0) { Float($0) }
        stream.write(count: 7232, start: 4.096) { Float($0) }
        let first = stream.drain()!.samples
        XCTAssertEqual(first.count, 32768); XCTAssertEqual(first.last, 32767)
        XCTAssertEqual(stream.dropped.load(ordering: .acquiring), 7232)
        stream.write(count: 1, start: 5) { _ in 42 }; XCTAssertEqual(stream.drain()?.samples, [42]); XCTAssertNil(stream.drain())
    }
    func testOnlyAudioAfterTheLastCaptureGapReachesAnalysis() throws {
        let stream = LiveSampleBuffer(rate: 8000)
        stream.write(count: 80, start: 1, sampleTime: 0) { _ in 1 }
        // A missing device block, even with contiguous host timestamps.
        stream.write(count: 80, start: 1.01, sampleTime: 160) { _ in 2 }
        stream.write(count: 80, start: 1.02, sampleTime: 240) { _ in 3 }
        let batch = try XCTUnwrap(stream.drain())
        XCTAssertTrue(batch.followsGap)
        XCTAssertEqual(batch.start, 1.01)
        XCTAssertEqual(batch.samples, Array(repeating: 2, count: 80) + Array(repeating: 3, count: 80))
        // A host clock gap between drains must still be visible to the consumer.
        stream.write(count: 80, start: 1.5, sampleTime: 320) { _ in 4 }
        XCTAssertEqual(stream.drain()?.followsGap, true)
        stream.write(count: 80, start: 1.51, sampleTime: 400) { _ in 5 }
        XCTAssertEqual(stream.drain()?.followsGap, false)
    }

    func testFourSteadyAttacksEstablishTheQuickerPulseAfterAnUnevenEntrance() throws {
        let midi = try FollowingFixture.midi()
        let onsets = [0.0, 0.33, 0.67, 1.0, 1.33, 1.80, 2.05, 2.30, 2.55]
        let notes = onsets.indices.map { index in
            MIDINote(pitch: 60 + index, startQuarter: Double(index) / 2, endQuarter: Double(index + 1) / 2)
        }
        var tracker = SoloTracker()
        for (index, onset) in onsets.enumerated() {
            let note = notes[index]
            for frame in 0..<2 {
                _ = tracker.observe(pitch: note.pitch, time: onset + Double(frame) * 0.01,
                                    notes: notes, expectedQuarter: note.startQuarter, free: false, midi: midi)
            }
            if index == 4 { XCTAssertEqual(tracker.rate, 0.75, accuracy: 0.02) }
        }
        XCTAssertTrue(tracker.hasReliableTempo)
        XCTAssertEqual(tracker.rate, 1, accuracy: 0.02)
    }

    func testNextSparseAttackCanConfirmTempoAcrossABriefUnmatchedPitch() throws {
        let midi = try FollowingFixture.midi()
        let notes = (0..<5).map { i in
            MIDINote(pitch: 60 + i, startQuarter: Double(2 * i), endQuarter: Double(2 * i + 2))
        }
        for (unmatchedFrames, lastIndex, shouldConfirm) in [(2, 3, true), (30, 3, false), (2, 4, false)] {
            var tracker = SoloTracker()
            for frame in 0...376 {
                let index = frame < 375 ? frame / 125 : lastIndex
                let noise = (375 - unmatchedFrames..<375).contains(frame)
                tracker.observe(pitch: noise ? 90 : notes[index].pitch, time: Double(frame) / 100,
                    notes: notes, expectedQuarter: notes[index].startQuarter, free: false, midi: midi)
                if frame == 374 { XCTAssertEqual(tracker.rate, 1) }
            }
            XCTAssertEqual(tracker.index, lastIndex)
            XCTAssertEqual(tracker.hasReliableTempo, shouldConfirm)
            XCTAssertEqual(tracker.rate, shouldConfirm ? 0.8 : 1, accuracy: 0.01)
        }
    }

    func testRecognizingTheSameWrittenNoteAgainPreservesItsOnset() throws {
        let notes = [60, 62, 64, 64].enumerated().map { index, pitch in
            MIDINote(pitch: pitch, startQuarter: Double(index), endQuarter: Double(index + 1))
        }
        let midi = try FollowingFixture.midi()
        var tracker = SoloTracker()
        func frames(_ pitch: Int?, at time: Double, quarter: Double) -> Int? {
            _ = tracker.observe(pitch: pitch, time: time, notes: notes, expectedQuarter: quarter, free: false, midi: midi)
            return tracker.observe(pitch: pitch, time: time + 0.01, notes: notes, expectedQuarter: quarter, free: false, midi: midi)
        }
        XCTAssertEqual(frames(60, at: 0, quarter: 0), 0)
        XCTAssertEqual(frames(62, at: 0.5, quarter: 1), 1)
        let onset = tracker.lastAttack
        _ = frames(nil, at: 0.60, quarter: 1.2)
        XCTAssertNil(frames(62, at: 0.65, quarter: 1.3))
        XCTAssertEqual(tracker.lastAttack, onset)
        XCTAssertEqual(tracker.lastMatch, 0.66, accuracy: 0.001)
        XCTAssertEqual(frames(64, at: 1, quarter: 2), 2)
        XCTAssertTrue(tracker.hasReliableTempo)
        _ = frames(nil, at: 1.45, quarter: 2.9)
        XCTAssertEqual(frames(64, at: 1.5, quarter: 3), 3)
    }

    func testRepeatedPitchNeedsArticulationAndOrdinaryDynamicsDoNotInventAttacks() throws {
        let notes = [MIDINote(pitch: 60, startQuarter: 0, endQuarter: 1), MIDINote(pitch: 60, startQuarter: 1, endQuarter: 2)]
        let midi = try FollowingFixture.midi()
        var tracker = SoloTracker(), articulation = LiveArticulation()
        _ = tracker.observe(pitch: 60, time: 0, notes: notes, expectedQuarter: 0, free: true, midi: midi)
        _ = tracker.observe(pitch: 60, time: 0.03, notes: notes, expectedQuarter: 0, free: true, midi: midi)
        for i in 0..<30 {
            XCTAssertFalse(articulation.observe(rms: i % 2 == 0 ? 0.1 : 0.08, time: Double(i) * 0.01))
        }
        XCTAssertFalse(articulation.observe(rms: 0.01, time: 0.5))
        XCTAssertTrue(articulation.observe(rms: 0.1, time: 0.51))
        XCTAssertNil(tracker.observe(pitch: 60, time: 0.52, notes: notes, expectedQuarter: 1, free: true, midi: midi))
        XCTAssertEqual(tracker.observe(pitch: 60, time: 0.55, notes: notes, expectedQuarter: 1, free: true, midi: midi, rearticulated: true), 1)
    }
}

@MainActor final class FollowingTestInput: FollowingInput {
    var storage: CaptureStorage?
    var sampleRate = 8000.0
    var ready = false
    var interrupted: (() -> Void)?
    func startStreaming(device: UInt32) async throws { ready = true }
    func release() { ready = false }
}
@MainActor final class FollowingTestAudio: FollowingAudio {
    var played: [AudioSegment] = []
    var appended: [AudioSegment] = []
    var sourcePosition = 0.0
    var rates: [Double] = []
    var stops = 0
    func play(_ segment: AudioSegment, immediate: Bool) throws { played.append(segment); sourcePosition = segment.position }
    func append(_ segment: AudioSegment) { appended.append(segment) }
    func stop() { stops += 1 }
    func setRate(_ rate: Double) { rates.append(rate) }
    func position(host: Double) -> Double { sourcePosition }
}

@MainActor final class LiveFollowingTests: XCTestCase {
    func testDelayedDeliveryOnlySteersWhenTheAttacksThemselvesWereLate() async throws {
        let prepared = try FollowingFixture.prepared()
        let plan = try FollowingPlan(score: FollowingFixture.score(silentMeasures: 0), solo: FollowingFixture.solo, waits: [], cadenzas: [])
        for lateness in [0.0, 0.21] {
            let audio = FollowingTestAudio(), diagnostics = makeDiagnostics()
            var now = 0.0
            let following = LiveFollowing(diagnostics: diagnostics, capture: FollowingTestInput(), clock: { now },
                permission: { true }, defaults: UserDefaults(suiteName: UUID().uuidString)!)
            try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
            let onsets = (0..<8).map { i in
                i == 0 ? 0.5 : 0.5 + Double(i) / 2 + (i.isMultiple(of: 2) ? 0.07 : -0.07) + lateness
            }
            for frame in 1...490 {
                now = Double(frame) / 100
                audio.sourcePosition = now
                following.tick()
                let sampleTime = now - 0.18
                let note = onsets.lastIndex { $0 <= sampleTime }
                following.observe(pitch: note.map { plan.notes[$0].pitch }, time: sampleTime)
            }
            following.stop()
            let report = try XCTUnwrap(diagnostics.report)
            XCTAssertGreaterThanOrEqual(report.decisions.compactMap(\.matched).count, 7)
            let correcting = try XCTUnwrap(report.controls).contains { $0.input.isCorrectingPosition }
            XCTAssertEqual(correcting, lateness > 0)
        }
    }

    func testWrittenSoloRestDoesNotConsumeAutomaticProblemReports() async throws {
        let input = FollowingTestInput(), audio = FollowingTestAudio(), diagnostics = makeDiagnostics()
        let prepared = try FollowingFixture.prepared()
        var now = 0.0
        let following = LiveFollowing(diagnostics: diagnostics, capture: input, clock: { now }, permission: { true }, defaults: UserDefaults(suiteName: UUID().uuidString)!)
        let plan = try FollowingPlan(score: FollowingFixture.score(silentMeasures: 0, soloRestMeasures: [1,2]), solo: FollowingFixture.solo, waits: [], cadenzas: [])
        try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
        defer { following.stop() }
        for frame in 50...640 {
            now = Double(frame)*0.01; audio.sourcePosition = now; following.tick()
            let q = Int((now-0.5)*2)
            following.observe(pitch: q < 4 ? [60,62,64,65][q] : nil, time: now)
        }
        while diagnostics.saving { await Task.yield() }
        XCTAssertEqual(following.status, .following)
        XCTAssertNil(diagnostics.savedURL, "Expected silence must leave the incident budget for actual problems")
    }

    private var testDiagnostics: [FollowingDiagnostics] = []
    private func makeDiagnostics() -> FollowingDiagnostics {
        let value = FollowingDiagnostics(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        testDiagnostics.append(value)
        return value
    }
    override func tearDown() async throws {
        for diagnostics in testDiagnostics {
            while diagnostics.saving { await Task.yield() }
            try? FileManager.default.removeItem(at: diagnostics.root)
        }
        testDiagnostics = []
    }

    func testTrackingLossAllowsTimeToEnterAfterPreparationAndWrittenSilence() async throws {
        let base = try FollowingFixture.prepared()
        let prepared = try PreparedPerformance(midi: base.midi, source: base.source, preparation: 2, passages: [])
        let plan = try FollowingPlan(score: FollowingFixture.score(silentMeasures: 0, soloRestMeasures: [1]),
                                     solo: FollowingFixture.solo, waits: [], cadenzas: [])
        let audio = FollowingTestAudio(), diagnostics = makeDiagnostics()
        var now = 0.0
        let following = LiveFollowing(diagnostics: diagnostics, capture: FollowingTestInput(), clock: { now },
                                      permission: { true }, defaults: UserDefaults(suiteName: UUID().uuidString)!)
        try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
        defer { following.stop() }
        func advance(to time: Double) {
            while now < time {
                now = min(time, now + 0.01)
                audio.sourcePosition = now
                following.tick()
            }
        }
        let opening = prepared.timing.prepSeconds
        advance(to: opening + 0.2)
        XCTAssertEqual(following.status, .holding)
        XCTAssertFalse(diagnostics.report!.notices.contains { $0.reason.contains("Tracking lost") })
        advance(to: opening + 1.7)
        XCTAssertEqual(following.status, .lost)
        advance(to: opening + 3.9)
        XCTAssertEqual(following.status, .following)
        advance(to: opening + 4.2)
        XCTAssertEqual(following.status, .holding)
        advance(to: opening + 5.7)
        XCTAssertEqual(following.status, .lost)
    }

    func testUnconfirmedPhraseDisplaysHoldingTempoUntilItCanFollow() async throws {
        let input = FollowingTestInput(), audio = FollowingTestAudio(), prepared = try FollowingFixture.prepared()
        var now = 0.0
        let following = LiveFollowing(diagnostics: makeDiagnostics(), capture: input, clock: { now }, permission: { true }, defaults: UserDefaults(suiteName: UUID().uuidString)!)
        defer { following.stop() }
        let plan = try FollowingPlan(score: FollowingFixture.score(silentMeasures: 0), solo: FollowingFixture.solo, waits: [], cadenzas: [])
        try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
        for (index, pitch) in [60,62,64].enumerated() {
            now = 0.5 + Double(index)*0.5
            audio.sourcePosition = now
            following.tick()
            following.observe(pitch: pitch, time: now)
            following.observe(pitch: pitch, time: now+0.02)
            now += 0.02; following.tick()
            XCTAssertEqual(following.status.rawValue, index < 2 ? "Holding tempo" : "Following")
            XCTAssertTrue(following.hasRecentPitchMatch)
        }
        now += 0.7; audio.sourcePosition = now; following.tick()
        XCTAssertEqual(following.status, .holding)
        XCTAssertFalse(following.hasRecentPitchMatch)
        now += 1; audio.sourcePosition = now; following.tick()
        XCTAssertEqual(following.status, .lost)
    }

    func testUncertainForwardMatchHoldsPlaybackInsteadOfChasingPosition() async throws {
        let input = FollowingTestInput(), audio = FollowingTestAudio(), prepared = try FollowingFixture.prepared()
        var now = 0.0
        let following = LiveFollowing(diagnostics: makeDiagnostics(), capture: input, clock: { now }, permission: { true }, defaults: UserDefaults(suiteName: UUID().uuidString)!)
        defer { following.stop() }
        let plan = try FollowingPlan(score: FollowingFixture.score(silentMeasures: 0), solo: FollowingFixture.solo, waits: [], cadenzas: [])
        following.tolerance = 20
        try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
        let pitches = [60,62,64,65]
        var beforeError: Double?, maximumAfterError = 0.0
        for frame in 1...350 {
            now = Double(frame)*0.01
            audio.sourcePosition += 0.01*(audio.rates.last ?? 1)
            let soloQuarter = (now-0.5)*0.87/0.5
            let wrong = soloQuarter >= 4.25 && soloQuarter < 4.75
            let pitch = soloQuarter < 0 ? nil : wrong ? 65 : pitches[Int(soloQuarter)%4]
            if wrong && beforeError == nil { beforeError = audio.rates.last }
            following.observe(pitch: pitch, time: now)
            following.tick()
            if wrong { maximumAfterError = max(maximumAfterError, audio.rates.last ?? 1) }
        }
        XCTAssertLessThan(try XCTUnwrap(beforeError), 0.95)
        XCTAssertLessThanOrEqual(maximumAfterError, try XCTUnwrap(beforeError)+0.02,
                                 "A doubtful match must not speed up either the tempo estimate or position correction")
    }

    func testHeldPitchCannotReleaseWaitAfterStaleAudioIsDiscarded() async throws {
        for discardOnBoundary in [false, true] {
            let input = FollowingTestInput(), audio = FollowingTestAudio(), prepared = try FollowingFixture.prepared()
            var now = 0.0
            let following = LiveFollowing(diagnostics: makeDiagnostics(), capture: input, clock: { now }, permission: { true })
            let plan = try FollowingPlan(score: FollowingFixture.score(silentMeasures: 0), solo: FollowingFixture.solo,
                                         waits: [WaitPoint(measure: 2, beat: 1)], cadenzas: [])
            try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
            input.storage = CaptureStorage(rate: 8000, streaming: true)
            following.observe(pitch: 60, time: 0.5); following.observe(pitch: 60, time: 0.53)
            audio.sourcePosition = 2.5; now = 2.5
            if !discardOnBoundary { following.tick() }
            input.storage?.stream?.write(count: 2400, start: now) { i in Float(0.1 * sin(2 * .pi * 261.6256 * Double(i) / 8000)) }
            now += 0.3; following.tick()
            let interruption = following.diagnostics.report?.notices.last { $0.kind == .interruption }
            XCTAssertTrue(try XCTUnwrap(interruption).reason.contains("300 ms buffered, end age +0 ms"))
            for block in 0..<10 {
                input.storage?.stream?.write(count: 160, start: now) { i in Float(0.1 * sin(2 * .pi * 261.6256 * Double(block * 160 + i) / 8000)) }
                now += 0.02; following.tick()
                try await Task.sleep(for: .milliseconds(3))
            }
            XCTAssertEqual(audio.played.count, 1, "Continued held sound must not become a new entrance after a discontinuity")
            following.observe(pitch: 60, time: now + 0.02, rearticulated: true)
            XCTAssertEqual(audio.played.count, 2)
            following.stop()
        }
    }

    func testContinuousMicrophonePhraseSurvivesUnevenDelivery() async throws {
        let input = FollowingTestInput(), audio = FollowingTestAudio(), diagnostics = makeDiagnostics()
        let prepared = try FollowingFixture.prepared()
        var now = 1.0
        let following = LiveFollowing(diagnostics: diagnostics, capture: input, clock: { now }, permission: { true })
        defer { following.stop() }
        let plan = try FollowingPlan(score: FollowingFixture.score(silentMeasures: 0), solo: FollowingFixture.solo, waits: [], cadenzas: [])
        try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
        let storage = CaptureStorage(rate: 8000, streaming: true)
        input.storage = storage
        let samples = BeatDetectionFixture.signal(pitches: [60,62,64,65], interval: 0.5, rate: 8000)
        let format = AVAudioFormat(standardFormatWithSampleRate: input.sampleRate, channels: 1)!
        for start in stride(from: 0, to: samples.count, by: 800) {
            let end = min(samples.count, start + 800)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(end - start)))
            buffer.frameLength = buffer.frameCapacity
            for i in start..<end { buffer.floatChannelData![0][i - start] = samples[i] }
            let capturedAt = AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: 1 + Double(start) / 8000),
                                         sampleTime: Int64(start), atRate: input.sampleRate)
            storage.receiveLive(UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList), frames: end - start,
                                timestamp: capturedAt.audioTimeStamp, rate: input.sampleRate)
            let deliveryDelay = start == 9600 ? 0.06 : 0
            now = 1 + Double(end) / 8000 + deliveryDelay
            audio.sourcePosition = now - 0.5
            let decisions = diagnostics.report!.decisions.count
            following.tick()
            for _ in 0..<100 {
                if diagnostics.report!.decisions.count > decisions { break }
                try await Task.sleep(for: .milliseconds(1))
            }
            XCTAssertGreaterThan(diagnostics.report!.decisions.count, decisions)
        }
        following.tick()
        XCTAssertEqual(diagnostics.report?.notices.filter { $0.kind == .interruption }.count, 0)
        XCTAssertEqual(diagnostics.report?.decisions.compactMap(\.matched), [0, 1, 2, 3])
        XCTAssertEqual(following.status, .following)
    }

    func testCaptureGapRebasesClockAndRecoversFreeFollowing() async throws {
        let input = FollowingTestInput(), audio = FollowingTestAudio(), prepared = try FollowingFixture.prepared()
        var now = 0.0
        let following = LiveFollowing(diagnostics: makeDiagnostics(), capture: input, clock: { now }, permission: { true })
        let plan = try FollowingPlan(score: FollowingFixture.score(), solo: FollowingFixture.solo, waits: [],
                                     freePassages: [PassageRange(start: 0, end: 8)], cadenzas: [])
        try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
        input.storage = CaptureStorage(rate: 8000, streaming: true)
        audio.sourcePosition = 0.5; now = 0.5; following.tick()
        for pitch in [60, 62] {
            if pitch == 62 { now += 0.8; following.tick() }
            let hz = 440 * pow(2, Double(pitch - 69) / 12)
            for block in 0..<12 {
                input.storage?.stream?.write(count: 160, start: now) { i in Float(0.1 * sin(2 * .pi * hz * Double(block * 160 + i) / 8000)) }
                now += 0.02; following.tick()
                try await Task.sleep(for: .milliseconds(3))
            }
        }
        following.tick()
        XCTAssertEqual(following.status, .following, "Resumed fresh audio must not stay permanently stale")
        following.stop()
    }

    func testStreamedEntranceLatencyAndStaleBatchRejection() async throws {
        let input = FollowingTestInput(), audio = FollowingTestAudio(), prepared = try FollowingFixture.prepared()
        input.sampleRate = 48000
        var now = 0.0
        let following = LiveFollowing(diagnostics: makeDiagnostics(), capture: input, clock: { now }, permission: { true })
        let plan = try FollowingPlan(score: FollowingFixture.score(silentMeasures: 0), solo: FollowingFixture.solo,
                                     waits: [WaitPoint(measure: 1, beat: 1)], cadenzas: [])
        try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
        input.storage = CaptureStorage(rate: 48000, streaming: true)
        audio.sourcePosition = 0.5; now = 0.5; following.tick()
        func writeTone(_ count: Int) {
            input.storage?.stream?.write(count: count, start: now) { i in Float(0.1 * sin(2 * .pi * 261.6256 * Double(i) / 48000)) }
        }
        writeTone(14400); now += 0.3; following.tick()
        try await Task.sleep(for: .milliseconds(10))
        XCTAssertEqual(audio.played.count, 1, "A stale 300 ms batch cannot release the wait")
        let onset = now
        for block in 0..<16 {
            input.storage?.stream?.write(count: 256, start: now) { i in
                let t = Double(block * 256 + i) / 48000
                return Float(0.1 * sin(2 * .pi * 261.6256 * t))
            }
            now += 256.0 / 48000; following.tick()
            try await Task.sleep(for: .milliseconds(3))
            if audio.played.count == 2 { break }
        }
        XCTAssertEqual(audio.played.count, 2)
        XCTAssertLessThanOrEqual(now - onset, 0.065, "Synthetic capture-to-release latency must stay under 65 ms")
        following.stop()
    }

    func testFastPhraseSurvivesMicrophoneDeliveryInLargeBatches() async throws {
        let input = FollowingTestInput(), audio = FollowingTestAudio(), prepared = try FollowingFixture.prepared()
        var now = 0.0
        let following = LiveFollowing(diagnostics: makeDiagnostics(), capture: input, clock: { now }, permission: { true })
        let plan = try FollowingPlan(score: FollowingFixture.score(), solo: FollowingFixture.solo, waits: [],
                                     freePassages: [PassageRange(start: 0, end: 8)], cadenzas: [])
        try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
        input.storage = CaptureStorage(rate: 8000, streaming: true)
        audio.sourcePosition = 0.5; now = 0.5; following.tick()
        let samples = BeatDetectionFixture.signal(pitches: [60,62,64,65,60,62,64,65], interval: 0.125, gap: 0.01, rate: 8000)
        for start in stride(from: 0, to: samples.count, by: 800) {
            let end = min(samples.count, start + 800)
            input.storage?.stream?.write(count: end - start, start: 0.5 + Double(start) / 8000) { samples[start + $0] }
            now = 0.5 + Double(end) / 8000
            following.tick()
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertGreaterThanOrEqual(following.position, 4.0, "All eight attacks must survive batched delivery")
        following.stop()
    }

    func testRenderedReleaseContinuesWhenConfiguredFreeFollowingBegins() async throws {
        let input = FollowingTestInput(), audio = FollowingTestAudio(), prepared = try FollowingFixture.prepared()
        // The written accompaniment ends at 2 seconds, but its WAV still rings.
        let start = 16000, frames = 2000
        for i in 0..<frames { prepared.source.floatChannelData![0][start+i] = 0.1 * Float(frames-i)/Float(frames) }
        let plan = try FollowingPlan(score: FollowingFixture.score(silentFrom: 1), solo: FollowingFixture.solo, waits: [], freePassages: [PassageRange(start: 4, end: 12)], cadenzas: [])
        let follower = LiveFollowing(diagnostics: makeDiagnostics(), capture: input, permission: { true })
        try await follower.start(prepared: prepared, plan: plan, audio: audio, position: 0)
        let segment = try XCTUnwrap(audio.played.first)
        let boundary = Int(segment.clicks.frameLength)
        XCTAssertGreaterThanOrEqual(Int(segment.music.frameLength), boundary + frames)
        if Int(segment.music.frameLength) > boundary + frames/2 {
            XCTAssertEqual(segment.music.floatChannelData![0][boundary + frames/2], 0.05, accuracy: 0.0001)
        }
        let stops = audio.stops
        audio.sourcePosition = segment.end
        follower.tick()
        XCTAssertEqual(audio.stops, stops)
        XCTAssertEqual(audio.played.count, 1)
    }
    func testReturnInsideHeldNoteRequestsPedalInsteadOfGuessingRubato() async throws {
        let input = FollowingTestInput(), audio = FollowingTestAudio(), prepared = try FollowingFixture.prepared()
        var now = 0.0
        let following = LiveFollowing(diagnostics: makeDiagnostics(), capture: input, clock: { now }, permission: { true })
        let plan = try FollowingPlan(score: FollowingFixture.score(sustainAcrossReturn: true), solo: FollowingFixture.solo, waits: [], freePassages: [PassageRange(start: 0, end: 8)], cadenzas: [])
        try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
        audio.sourcePosition = 0.5; now = 0.5; following.tick()
        for pitch in [60,62,64,65,60,62,64,65] {
            now += 0.4
            following.observe(pitch: pitch, time: now); following.observe(pitch: pitch, time: now + 0.03)
            following.tick()
        }
        XCTAssertEqual(following.status, .waiting)
        XCTAssertTrue(following.detail.contains("Held note")); XCTAssertEqual(audio.played.count, 1)
        following.cue(); XCTAssertEqual(audio.played.last?.position, 4.5)
    }
    func testFreePassageWithSoloRestCountsToReturnAtPlannedTempo() async throws {
        let input = FollowingTestInput(), audio = FollowingTestAudio(), prepared = try FollowingFixture.prepared()
        var now = 0.0
        let following = LiveFollowing(diagnostics: makeDiagnostics(), capture: input, clock: { now }, permission: { true })
        let plan = try FollowingPlan(score: FollowingFixture.score(restAcrossReturn: true), solo: FollowingFixture.solo, waits: [], freePassages: [PassageRange(start: 0, end: 8)], cadenzas: [])
        try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
        audio.sourcePosition = 0.5; now = 0.5; following.tick()
        for pitch in [60,62,64,65,60,62,64] {
            now += 1
            following.observe(pitch: pitch, time: now); following.observe(pitch: pitch, time: now + 0.03)
            following.tick()
        }
        following.observe(pitch: 64, time: 19.9)
        following.observe(pitch: nil, time: 20); following.observe(pitch: nil, time: 20.03)
        now = 20.4; following.observe(pitch: nil, time: now); following.tick()
        XCTAssertEqual(audio.played.count, 1)
        now = 20.6; following.observe(pitch: nil, time: now); following.tick()
        XCTAssertEqual(audio.played.last?.position, 4.5); XCTAssertEqual(audio.rates.last, 1)
    }
    func testExplicitWaitInsideFreePassageCannotBeSkippedByPhraseMatching() async throws {
        let input = FollowingTestInput(), audio = FollowingTestAudio(), prepared = try FollowingFixture.prepared()
        var now = 0.0
        let following = LiveFollowing(diagnostics: makeDiagnostics(), capture: input, clock: { now }, permission: { true })
        let plan = try FollowingPlan(score: FollowingFixture.score(), solo: FollowingFixture.solo,
                                     waits: [WaitPoint(measure: 1, beat: 2)], freePassages: [PassageRange(start: 0, end: 8)], cadenzas: [])
        try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
        audio.sourcePosition = 0.5; now = 0.5; following.tick()
        following.observe(pitch: 60, time: 0.6); following.observe(pitch: 60, time: 0.63)
        following.observe(pitch: 64, time: 1); following.observe(pitch: 64, time: 1.03)
        XCTAssertEqual(following.status, .waiting); XCTAssertEqual(following.position, 1)
        following.observe(pitch: 62, time: 2); following.observe(pitch: 62, time: 2.03)
        XCTAssertEqual(audio.played.count, 1) // still in orchestral silence
        following.cue(); XCTAssertEqual(audio.played.last?.position, 4.5)
    }
    func testSyntheticMicrophoneStreamReleasesExpectedEntrance() async throws {
        let input = FollowingTestInput(), audio = FollowingTestAudio(), prepared = try FollowingFixture.prepared()
        var now = 0.0
        let following = LiveFollowing(diagnostics: makeDiagnostics(), capture: input, clock: { now }, permission: { true })
        let plan = try FollowingPlan(score: FollowingFixture.score(silentMeasures: 0), solo: FollowingFixture.solo,
                                     waits: [WaitPoint(measure: 1, beat: 1)], cadenzas: [])
        try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
        input.storage = CaptureStorage(rate: 8000, streaming: true)
        audio.sourcePosition = 0.5; now = 0.5; following.tick()
        for block in 0..<6 {
            input.storage?.stream?.write(count: 800, start: now) { i in
                let t = Double(block * 800 + i) / 8000
                return Float(0.1 * sin(2 * .pi * 261.6256 * t) + 0.002 * sin(2 * .pi * 233 * t))
            }
            now += 0.1; following.tick()
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(audio.played.count, 2)
        XCTAssertEqual(audio.played.last?.position, 0.5)
        let snapshot = try XCTUnwrap(following.diagnostics.snapshot())
        XCTAssertFalse(snapshot.0.decisions.isEmpty)
        XCTAssertTrue(snapshot.0.replay().isEmpty)
        XCTAssertTrue(snapshot.1.isEmpty, "Ordinary following must not retain microphone audio without opt-in")
        following.stop()
    }
    func testHeldEarlierPitchDoesNotReleaseLaterWait() async throws {
        let input = FollowingTestInput(), audio = FollowingTestAudio(), prepared = try FollowingFixture.prepared()
        var now = 0.0
        let following = LiveFollowing(diagnostics: makeDiagnostics(), capture: input, clock: { now }, permission: { true })
        let plan = try FollowingPlan(score: FollowingFixture.score(silentMeasures: 0), solo: FollowingFixture.solo,
                                     waits: [WaitPoint(measure: 2, beat: 1)], cadenzas: [])
        try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
        following.observe(pitch: 60, time: 0.5); following.observe(pitch: 60, time: 0.53)
        audio.sourcePosition = 2.5; now = 2.5; following.tick()
        following.observe(pitch: 60, time: now); following.observe(pitch: 60, time: now + 0.03)
        XCTAssertEqual(audio.played.count, 1)
        following.observe(pitch: 60, time: now + 0.2, rearticulated: true)
        XCTAssertEqual(audio.played.count, 2)
    }
    func testLostFreeFollowingStaysSilentThroughSubsequentSilenceUntilPedal() async throws {
        let input = FollowingTestInput(), audio = FollowingTestAudio(), prepared = try FollowingFixture.prepared()
        var now = 0.0
        let following = LiveFollowing(diagnostics: makeDiagnostics(), capture: input, clock: { now }, permission: { true })
        let plan = try FollowingPlan(score: FollowingFixture.score(), solo: FollowingFixture.solo, waits: [], freePassages: [PassageRange(start: 0, end: 8)], cadenzas: [])
        try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
        audio.sourcePosition = 0.5; now = 0.5; following.tick()
        following.observe(pitch: 61, time: now); following.observe(pitch: 61, time: now + 0.03)
        now = 1; following.tick(); XCTAssertEqual(following.status, .lost)
        now = 20; following.observe(pitch: nil, time: now); following.tick()
        XCTAssertEqual(following.status, .lost); XCTAssertEqual(audio.played.count, 1)
        following.cue(); XCTAssertEqual(audio.played.last?.position, 4.5)
    }
    func testSilentCadenzaReportsMissingPitchAndAutomaticallyReturnsWhenHornIsHeard() async throws {
        let audio = FollowingTestAudio(), prepared = try FollowingFixture.prepared()
        var now = 0.0
        let following = LiveFollowing(diagnostics: makeDiagnostics(), capture: FollowingTestInput(), clock: { now }, permission: { true })
        defer { following.stop() }
        let plan = try FollowingPlan(score: FollowingFixture.score(), solo: FollowingFixture.solo, waits: [], freePassages: [PassageRange(start: 0, end: 8)], cadenzas: [])
        try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
        now = prepared.timing.prepSeconds; audio.sourcePosition = now; following.tick()
        for _ in 0..<200 {
            now += 0.01
            following.observe(pitch: nil, time: now)
            following.tick()
        }
        XCTAssertEqual(following.status, .lost)
        XCTAssertTrue(following.detail.contains("microphone"))
        XCTAssertTrue(following.canCue)
        XCTAssertEqual(audio.played.count, 1)
        for pitch in [60, 62, 64, 65, 60, 62, 64, 65, 60] {
            now += 0.25
            following.observe(pitch: pitch, time: now - 0.02)
            following.observe(pitch: pitch, time: now)
            following.tick()
        }
        XCTAssertEqual(audio.played.map(\.position), [0, 4.5])
        XCTAssertFalse(following.canCue)
    }
    func testStopWhilePermissionPendingCannotStartMicrophoneOrPlayback() async throws {
        let input = FollowingTestInput(), audio = FollowingTestAudio(), prepared = try FollowingFixture.prepared()
        var permission: CheckedContinuation<Bool, Never>?
        let following = LiveFollowing(diagnostics: makeDiagnostics(), capture: input, permission: { await withCheckedContinuation { permission = $0 } })
        let plan = try FollowingPlan(score: FollowingFixture.score(), solo: FollowingFixture.solo, waits: [], freePassages: [PassageRange(start: 0, end: 8)], cadenzas: [])
        let task = Task { try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0) }
        while permission == nil { await Task.yield() }
        following.stop(); permission?.resume(returning: true)
        do { try await task.value; XCTFail("Cancelled start succeeded") } catch is CancellationError {} catch { XCTFail("\(error)") }
        XCTAssertFalse(input.ready); XCTAssertFalse(following.active); XCTAssertTrue(audio.played.isEmpty)
    }
    func testWaitRequiresExpectedAttackAndPedalOverrides() async throws {
        let input = FollowingTestInput(), audio = FollowingTestAudio(), prepared = try FollowingFixture.prepared()
        var now = 0.0
        let following = LiveFollowing(diagnostics: makeDiagnostics(), capture: input, clock: { now }, permission: { true })
        let plan = try FollowingPlan(score: FollowingFixture.score(silentMeasures: 0), solo: FollowingFixture.solo,
                                     waits: [WaitPoint(measure: 1, beat: 1), WaitPoint(measure: 1, beat: 2)], cadenzas: [])
        try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
        audio.sourcePosition = prepared.timing.prepSeconds; now = 0.5; following.tick()
        XCTAssertEqual(following.status, .waiting)
        following.observe(pitch: 64, time: now); following.observe(pitch: 64, time: now + 0.03)
        XCTAssertEqual(audio.played.count, 1)
        following.observe(pitch: 60, time: now + 0.06); following.observe(pitch: 60, time: now + 0.09)
        XCTAssertEqual(audio.played.count, 2)
        audio.sourcePosition = prepared.timing.prepSeconds + 0.5; now = 1; following.tick()
        XCTAssertEqual(following.status, .waiting)
        // Missing input and sustained wrong notes still warn at an explicit wait.
        now += 1; following.tick()
        XCTAssertEqual(following.status, .lost)
        for _ in 0..<20 {
            now += 0.01
            following.observe(pitch: 64, time: now)
            following.tick()
        }
        XCTAssertEqual(following.status, .lost)
        XCTAssertEqual(audio.played.count, 2)
        following.cue()
        XCTAssertEqual(audio.played.last?.position, 1)
        following.stop(); XCTAssertFalse(input.ready)
    }
    func testFreshAttacksAfterAHeldWaitChooseBetweenThePreviousPulseAndCorrectedPace() async throws {
        let prepared = try FollowingFixture.prepared()
        let plan = try FollowingPlan(score: FollowingFixture.score(silentMeasures: 0), solo: FollowingFixture.solo,
                                     waits: [WaitPoint(measure: 3, beat: 1)], cadenzas: [])
        for resumesPulse in [true, false] {
            let audio = FollowingTestAudio(), diagnostics = makeDiagnostics()
            var now = 0.0
            let following = LiveFollowing(diagnostics: diagnostics, capture: FollowingTestInput(), clock: { now },
                permission: { true }, defaults: UserDefaults(suiteName: UUID().uuidString)!)
            following.tolerance = 30
            try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
            defer { following.stop() }
            // The horn plays a steady pulse behind the orchestra, so playback
            // eases below that pulse to close the gap before the wait.
            let boundary = prepared.timing.performanceTime(scoreSeconds: prepared.midi.seconds(atQuarter: 8))
            for frame in 0..<460 {
                now = Double(frame) / 100
                audio.sourcePosition = min(boundary, prepared.timing.prepSeconds + now * 0.9 + 0.25)
                following.tick()
                if following.canCue { break }
                let index = Int(now * 0.9 * 2)
                following.observe(pitch: plan.notes[index].pitch, time: now)
            }
            XCTAssertTrue(following.canCue)
            let before = try XCTUnwrap(diagnostics.report?.controls?.last)
            XCTAssertTrue(before.input.reliable)
            XCTAssertLessThan(before.rate, before.input.trackedRate - 0.045)
            now += 0.5
            following.observe(pitch: 60, time: now)
            following.observe(pitch: 60, time: now + 0.01)
            XCTAssertFalse(following.canCue)
            XCTAssertEqual(audio.played.last?.position, boundary)
            XCTAssertEqual(try XCTUnwrap(audio.rates.last), before.rate, accuracy: 0.005)
            let playedRate = resumesPulse ? before.input.trackedRate : before.rate
            let cue = now
            // The first note after the cue is missed. The next two supply
            // fresh timing evidence before the tracker can fit a new phrase.
            for frame in 2...Int(100 * (1.5 / playedRate + 0.34)) {
                let elapsed = Double(frame) / 100
                now = cue + elapsed
                audio.sourcePosition += 0.01 * (audio.rates.last ?? 1)
                following.tick()
                let index = 8 + Int(elapsed * playedRate * 2)
                following.observe(pitch: index == 9 ? nil : plan.notes[index].pitch, time: now)
            }
            if resumesPulse {
                XCTAssertGreaterThan(try XCTUnwrap(audio.rates.last), before.rate + 0.05)
            } else {
                XCTAssertEqual(try XCTUnwrap(audio.rates.last), before.rate, accuracy: 0.01)
            }
        }
    }

    func testOnTimeEntranceQueuesContinuousAudio() async throws {
        let input = FollowingTestInput(), audio = FollowingTestAudio(), prepared = try FollowingFixture.prepared()
        var now = 0.0
        let following = LiveFollowing(diagnostics: makeDiagnostics(), capture: input, clock: { now }, permission: { true })
        let plan = try FollowingPlan(score: FollowingFixture.score(silentMeasures: 0), solo: FollowingFixture.solo,
                                     waits: [WaitPoint(measure: 1, beat: 2)], cadenzas: [])
        try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
        audio.sourcePosition = 0.9; now = 0.9; following.tick()
        following.observe(pitch: 62, time: now); following.observe(pitch: 62, time: now + 0.03)
        XCTAssertEqual(audio.appended.count, 1)
        let stops = audio.stops
        audio.sourcePosition = 1; now = 1; following.tick()
        XCTAssertEqual(audio.stops, stops); XCTAssertEqual(audio.played.count, 1)
    }
    func testWrittenCadenzaWaitsForTheFinalPhraseBeforeAcceptingTheSharedAttack() async throws {
        let saved = CadenzaPassage(startMeasure: 1, startBeat: 2, returnMeasure: 3, returnBeat: 1)
        let prepared = try FollowingFixture.prepared(cadenzas: [saved])
        let plan = try FollowingPlan(score: FollowingFixture.score(), solo: FollowingFixture.solo, waits: [],
                                     cadenzas: prepared.passages, followWrittenCadenzas: true)
        let audio = FollowingTestAudio()
        var now = 0.0
        let following = LiveFollowing(diagnostics: makeDiagnostics(), capture: FollowingTestInput(),
                                      clock: { now }, permission: { true })
        defer { following.stop() }
        try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
        now = prepared.timing.prepSeconds
        audio.sourcePosition = now
        following.tick()
        func attack(_ pitch: Int, after delay: Double) {
            now += delay
            following.observe(pitch: pitch, time: now - 0.01)
            following.observe(pitch: pitch, time: now)
            following.tick()
        }
        for (pitch, delay) in [(60, 0.1), (62, 0.1), (64, 0.7), (65, 1.8), (60, 0.3), (62, 2.4)] {
            attack(pitch, after: delay)
        }
        attack(60, after: 0.2) // The return pitch played two notes too early.
        XCTAssertEqual(audio.played.count, 1)
        attack(64, after: 0.2)
        attack(65, after: 0.2)
        now += 10
        following.observe(pitch: 65, time: now)
        following.tick()
        XCTAssertEqual(audio.played.count, 1)
        attack(60, after: 0.1)
        XCTAssertEqual(audio.played.map(\.position), [0, 4.5])
        XCTAssertEqual(audio.rates.last, 1)
    }

    func testFreeFollowingWaitsThroughPauseAndReturnsAtPlannedTempo() async throws {
        let input = FollowingTestInput(), audio = FollowingTestAudio(), prepared = try FollowingFixture.prepared()
        var now = 0.0
        let following = LiveFollowing(diagnostics: makeDiagnostics(), capture: input, clock: { now }, permission: { true })
        let plan = try FollowingPlan(score: FollowingFixture.score(), solo: FollowingFixture.solo, waits: [], freePassages: [PassageRange(start: 0, end: 8)], cadenzas: [])
        try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
        audio.sourcePosition = 0.5; now = 0.5; following.tick()
        XCTAssertEqual(following.status, .following)
        following.observe(pitch: 60, time: now); following.observe(pitch: 60, time: now + 0.03)
        following.observe(pitch: nil, time: 1); following.observe(pitch: nil, time: 1.03)
        now = 1.1; following.tick()
        XCTAssertEqual(following.status, .following)
        now = 40; following.observe(pitch: nil, time: now); following.tick()
        XCTAssertEqual(audio.played.count, 1); XCTAssertEqual(following.status, .waiting)
        for pitch in [62,64,65,60,62,64,65,60] {
            now += 0.3
            following.observe(pitch: pitch, time: now); following.observe(pitch: pitch, time: now + 0.03)
            following.tick()
        }
        XCTAssertEqual(audio.played.count, 2)
        XCTAssertEqual(audio.played.last?.position, 4.5)
        XCTAssertEqual(audio.rates.last, 1)
    }
    func testCadenzaPreservesReleaseTailButPedalReturnsAtPlannedTempo() async throws {
        let input = FollowingTestInput(), audio = FollowingTestAudio(), base = try FollowingFixture.prepared()
        // An eighth-note release, followed by a rendered quarter-second decay.
        for i in 0..<2000 { base.source.floatChannelData![0][2000+i] = 0.1 * Float(2000-i)/2000 }
        let prepared = try PreparedPerformance(midi: base.midi, source: base.source, preparation: 0,
            passages: [CadenzaPassage(startMeasure: 1, startBeat: 1.5, returnMeasure: 3, returnBeat: 1)])
        let plan = try FollowingPlan(score: FollowingFixture.score(), solo: FollowingFixture.solo, waits: [], cadenzas: prepared.passages)
        let following = LiveFollowing(diagnostics: makeDiagnostics(), capture: input, permission: { true })
        defer { following.stop() }
        try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
        let segment = try XCTUnwrap(audio.played.first)
        XCTAssertEqual(segment.end, 0.75)
        XCTAssertEqual(segment.clicks.frameLength, 6000)
        XCTAssertGreaterThan(segment.music.frameLength, 8000)
        XCTAssertEqual(segment.music.floatChannelData![0][7000], 0.05, accuracy: 0.0001)
        let stops = audio.stops
        audio.sourcePosition = segment.end; following.tick()
        XCTAssertEqual(following.status, .cadenza)
        XCTAssertEqual(audio.stops, stops, "The boundary must not stop the prepared release")
        audio.sourcePosition = 10; following.tick()
        XCTAssertEqual(following.position, segment.end, "The conducting clock stays in the cadenza while audio decays")
        following.cue()
        XCTAssertEqual(audio.played.last?.position, 4.5)
        XCTAssertEqual(audio.rates.last, 1)
    }

    func testCadenzaDiscardsInFlightAnalysisBeforeAndAfterPedal() async throws {
        for cueImmediately in [false, true] {
            let input = FollowingTestInput(), audio = FollowingTestAudio()
            let prepared = try FollowingFixture.prepared(cadenzas: [CadenzaPassage(startMeasure: 1, startBeat: 2, returnMeasure: 3, returnBeat: 1)])
            var now = 0.0
            let following = LiveFollowing(diagnostics: makeDiagnostics(), capture: input, clock: { now }, permission: { true })
            defer { following.stop() }
            let plan = try FollowingPlan(score: FollowingFixture.score(), solo: FollowingFixture.solo, waits: [], cadenzas: prepared.passages)
            try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
            input.storage = CaptureStorage(rate: 8000, streaming: true)
            input.storage?.stream?.write(count: 800, start: 0.9) { i in Float(0.1 * sin(2 * .pi * 261.6256 * Double(i)/8000)) }
            // Analysis is launched on the tick that enters the cadenza, then returns late.
            audio.sourcePosition = 1; now = 1; following.tick(); now += 0.5
            if cueImmediately { following.cue() }
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(following.status, cueImmediately ? .following : .cadenza)
            XCTAssertTrue(following.diagnostics.snapshot()!.0.decisions.isEmpty)
            XCTAssertFalse(following.diagnostics.snapshot()!.0.notices.contains { $0.reason.contains("discontinuity") })
            if !cueImmediately { following.cue() }
            XCTAssertEqual(audio.played.last?.position, 4.5)
        }
    }

    func testCadenzaDisplaySurvivesAudioDiscontinuityUntilPedal() async throws {
        let input = FollowingTestInput(), audio = FollowingTestAudio()
        let prepared = try FollowingFixture.prepared(cadenzas: [CadenzaPassage(startMeasure: 1, startBeat: 2, returnMeasure: 3, returnBeat: 1)])
        var now = 0.0
        let following = LiveFollowing(diagnostics: makeDiagnostics(), capture: input, clock: { now }, permission: { true })
        defer { following.stop() }
        let plan = try FollowingPlan(score: FollowingFixture.score(), solo: FollowingFixture.solo, waits: [], cadenzas: prepared.passages)
        try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
        // No recognized notes: losing the soloist in the lead-in cannot block this boundary.
        audio.sourcePosition = 1; now = 2; following.tick()
        XCTAssertEqual(following.status, .cadenza)
        input.storage = CaptureStorage(rate: 8000, streaming: true)
        input.storage?.stream?.write(count: 2400, start: now) { _ in 0.1 }
        now += 0.3; following.tick()
        XCTAssertEqual(following.status, .cadenza, "Microphone recovery must not hide the manual cadenza")
        XCTAssertEqual(following.position, 1)
        XCTAssertEqual(audio.played.count, 1)
        following.cue()
        XCTAssertEqual(audio.played.last?.position, 4.5)
        XCTAssertEqual(following.status, .following)
    }

    func testCadenzaIgnoresMicrophoneAndInputLossStopsCapture() async throws {
        let input = FollowingTestInput(), audio = FollowingTestAudio()
        let prepared = try FollowingFixture.prepared(cadenzas: [CadenzaPassage(startMeasure: 1, startBeat: 1, returnMeasure: 3, returnBeat: 1)])
        var now = 0.0
        let following = LiveFollowing(diagnostics: makeDiagnostics(), capture: input, clock: { now }, permission: { true })
        let plan = try FollowingPlan(score: FollowingFixture.score(), solo: FollowingFixture.solo, waits: [WaitPoint(measure: 1, beat: 1)], freePassages: [PassageRange(start: 0, end: 8)], cadenzas: prepared.passages)
        try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
        audio.sourcePosition = 0.5; now = 0.5; following.tick()
        XCTAssertEqual(following.status, .cadenza)
        following.observe(pitch: 60, time: now); following.observe(pitch: 60, time: now + 0.03)
        XCTAssertEqual(audio.played.count, 1)
        following.cue(); XCTAssertEqual(audio.played.last?.position, 4.5)
        var failed = false; following.failed = { _ in failed = true }
        input.interrupted?()
        XCTAssertTrue(failed); XCTAssertFalse(following.active); XCTAssertFalse(input.ready)
    }
}
