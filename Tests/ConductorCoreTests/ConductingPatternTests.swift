import XCTest
import ConductorCore
@testable import VirtualConductor

final class ConductingPatternTests: XCTestCase {
    private func midi(tempo: Int?) throws -> MIDIFile { try MIDIFile(data: midiData(tempo: tempo)) }

    // One written attack on each barline.
    private func midiData(tempo: Int?, bars: Int = 2) -> Data {
        var track: [UInt8] = [0, 0xff, 0x58, 4, 6, 3, 36, 8]
        if let tempo {
            track += [0, 0xff, 0x51, 3, UInt8(tempo >> 16), UInt8(truncatingIfNeeded: tempo >> 8), UInt8(truncatingIfNeeded: tempo)]
        }
        for _ in 0..<bars { track += [0, 0x90, 60, 90, 0x8b, 0x20, 0x80, 60, 0] }
        track += [0, 0xff, 0x2f, 0]
        let header = Array("MThd".utf8) + [0,0,0,6,0,0,0,1,1,0xe0] as [UInt8]
        return Data(header + Array("MTrk".utf8) + [0,0,UInt8(track.count >> 8),UInt8(truncatingIfNeeded: track.count)] + track)
    }

    func testOpeningMIDITempoChoosesRehearsalPulse() throws {
        XCTAssertEqual(try midi(tempo: 1_481_481).openingConductingPattern, .six) // dotted quarter = 27
        XCTAssertEqual(try midi(tempo: 322_581).openingConductingPattern, .two)  // dotted quarter = 124
        XCTAssertEqual(try midi(tempo: 1_000_000).openingConductingPattern, .two)
        XCTAssertFalse(try midi(tempo: 1_000_000).usesDefaultConductingPattern)
        XCTAssertEqual(try midi(tempo: nil).openingConductingPattern, .two)
        XCTAssertTrue(try midi(tempo: nil).usesDefaultConductingPattern)
    }

    func testOpeningDirectionsAndMetronomeUnitsChooseThePulseOnlyWhereTheyApply() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        func imported(_ us: Int?, _ words: String, _ marking: String = "", later: String = "", brokenTie: Bool = false) throws -> ScorePreparation.Loaded {
            let note = "<note><pitch><step>C</step><octave>4</octave></pitch><duration>3</duration></note>"
            let xml = """
                <score-partwise><part id="S"><measure number="1">
                <attributes><divisions>1</divisions><time><beats>6</beats><beat-type>8</beat-type></time></attributes>
                <direction><direction-type><words>\(words)</words>\(marking)</direction-type></direction>
                \(note)</measure><measure number="2"><direction><direction-type><words>\(later)</words></direction-type></direction>
                \(note)\(brokenTie ? "<note><chord/><pitch><step>D</step><octave>4</octave></pitch><duration>3</duration><tie type=\"stop\"/></note>" : "")</measure></part></score-partwise>
                """
            try Data(xml.utf8).write(to: url)
            return ScorePreparation.Loaded(musicXML: url, identity: nil, midi: try midi(tempo: us), midiFingerprint: "test")
        }
        let eighth = "<metronome><beat-unit>eighth</beat-unit><per-minute>120</per-minute></metronome>"
        let dotted = "<metronome><beat-unit>quarter</beat-unit><beat-unit-dot/><per-minute>50</per-minute></metronome>"
        XCTAssertEqual(try imported(1_481_481, "In two").midi.openingConductingPattern, .two)
        XCTAssertEqual(try imported(322_581, "In 6").midi.openingConductingPattern, .six)
        XCTAssertEqual(try imported(1_000_000, "", eighth).midi.openingConductingPattern, .six)
        XCTAssertEqual(try imported(800_000, "", eighth).midi.openingConductingPattern, .six)
        XCTAssertEqual(try imported(800_000, "", dotted, later: "in six").midi.openingConductingPattern, .two)
        XCTAssertEqual(try imported(322_581, "", eighth).midi.openingConductingPattern, .two)
        XCTAssertEqual(try imported(322_581, "In 6/8").midi.openingConductingPattern, .two)
        XCTAssertEqual(try imported(322_581, "Allegro (in six)").midi.openingConductingPattern, .six)
        XCTAssertEqual(try imported(322_581, "Allegro in six").midi.openingConductingPattern, .six)
        XCTAssertEqual(try imported(1_481_481, "Andante in due").midi.openingConductingPattern, .two)
        XCTAssertEqual(try imported(322_581, "In ", "<words font-style=\"italic\">six</words>").midi.openingConductingPattern, .six)
        let barlines = try imported(nil, "Conduct in six", brokenTie: true)
        XCTAssertNil(barlines.score)
        XCTAssertTrue(barlines.hasWrittenBars)
        XCTAssertEqual(barlines.midi.openingConductingPattern, .six)
        XCTAssertFalse(barlines.midi.usesDefaultConductingPattern)
    }

    func testPreparatoryBatonAndReferenceClicksFollowTheChosenPulse() throws {
        for (tempo, expectedQuarters) in [(750_000, [0.0, 1.5, 3, 4.5]),
                                          (1_500_000, [0.0, 0.5, 1, 1.5, 2, 2.5, 3, 3.5, 4, 4.5, 5, 5.5])] {
            let score = try midi(tempo: tempo)
            let prepared = try PreparedPerformance(midi: score, source: FollowingFixture.prepared().source,
                                                   preparation: 0, passages: [])
            let timing = prepared.timing, segment = prepared.segments[0]
            XCTAssertEqual(timing.clicks.map(\.quarter), expectedQuarters)
            let pulseCount = expectedQuarters.count / 2
            XCTAssertEqual(timing.position(0).beat, pulseCount - 1)
            for eighth in 0..<12 {
                let quarter = Double(eighth) * 0.5
                let t = timing.performanceTime(scoreSeconds: score.seconds(atQuarter: quarter))
                let position = timing.position(t)
                XCTAssertEqual(position.pattern, score.openingConductingPattern)
                XCTAssertEqual(position.beat, eighth % 6 * pulseCount / 6)
                let frame = Int((t * segment.clicks.format.sampleRate).rounded()) + 2
                XCTAssertEqual(segment.clicks.floatChannelData![0][frame] != 0, expectedQuarters.contains(quarter))
            }
        }
    }

    func testChangesAt17And21ShareOneLandingAndClickWithoutMovingTheScore() throws {
        let score = try FollowingFixture.midi(quarters: 66).usingWrittenBars(midi(tempo: nil).barMap)
        let edits = ConductingPatternEdits(openingOverride: .two, changes: [17: .six, 21: .two])
        let original = try PerformanceTiming(midi: score, preparatoryMeasures: 0)
        let timing = try PerformanceTiming(midi: score, preparatoryMeasures: 0, patternEdits: edits)
        for (measure, quarter, old, new) in [(17, 48.0, ConductingPattern.two, ConductingPattern.six),
                                             (21, 60.0, .six, .two)] {
            let t = timing.performanceTime(scoreSeconds: score.seconds(atQuarter: quarter))
            XCTAssertEqual(t, original.performanceTime(scoreSeconds: score.seconds(atQuarter: quarter)))
            let before = timing.position(t.nextDown), landing = timing.position(t)
            XCTAssertEqual(before.pattern, old)
            XCTAssertEqual(before.beat, old.pulseCount - 1)
            XCTAssertEqual(landing.pattern, new)
            XCTAssertEqual(landing.beat, 0)
            XCTAssertEqual(landing.measure, measure)
            let approach = ConductorGeometry.point(pattern: old, beat: before.beat, phase: before.f)
            let downbeat = ConductorGeometry.point(pattern: new, beat: 0, phase: landing.f)
            XCTAssertEqual(approach.x, downbeat.x, accuracy: 0.001)
            XCTAssertEqual(approach.y, downbeat.y, accuracy: 0.001)
            XCTAssertEqual(timing.clicks.filter { $0.quarter == quarter }.map(\.beat), [0])
            XCTAssertEqual(timing.clicks.filter { (quarter..<(quarter + 3)).contains($0.quarter) }.count, new.pulseCount)
        }
    }

    func testFirstScheduledClickAtAChangeLandsAfterTheSilentUpbeat() throws {
        let score = try MIDIFile(data: midiData(tempo: 322_581, bars: 22))
        let edits = ConductingPatternEdits(openingOverride: .two, changes: [17: .six, 21: .two])
        for (measure, pattern) in [(17, ConductingPattern.six), (21, .two)] {
            let timing = try PerformanceTiming(midi: score, preparatoryMeasures: 0, startMeasure: measure, patternEdits: edits)
            let landing = try XCTUnwrap(timing.clicks.first(where: { $0.beat == 0 }))
            let lift = timing.position(landing.time.nextDown)
            XCTAssertEqual(lift.beat, lift.pattern.pulseCount - 1)
            XCTAssertGreaterThan(lift.f, 0.99)
            XCTAssertEqual(landing.time, timing.leadSeconds)
            XCTAssertEqual(timing.prepSeconds, timing.leadSeconds)
            XCTAssertFalse(timing.position(landing.time).leadIn)
            XCTAssertEqual(timing.position(landing.time).pattern, pattern)
            XCTAssertEqual(timing.position(landing.time).measure, measure)
        }
    }

    @MainActor func testSavedPatternReopensAndCompatibleChangesCarryToIndependentRevisions() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = UUID().uuidString, defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let midi = root.appendingPathComponent("piece.mid"), wav = root.appendingPathComponent("piece.wav")
        try midiData(tempo: 1_500_000, bars: 22).write(to: midi)
        try Interpretation.encodeWAV(samples: Array(repeating: 0, count: 8000), sampleRate: 8000).write(to: wav)
        func session() -> PerformanceModel {
            let model = PerformanceModel(defaults: defaults, versionRoot: root.appendingPathComponent("Versions"))
            model.outputMissing = true
            return model
        }
        let model = session()
        await model.load(midi: midi, wav: wav)?.value
        let edits = ConductingPatternEdits(openingOverride: .two, changes: [17: .six, 21: .two])
        try await model.savePatternEdits(edits)
        XCTAssertTrue(model.chooseStartMeasure("17"))
        while model.state == .loading { await Task.yield() }
        XCTAssertEqual(model.prepared?.timing.patternEdits, edits)
        await model.load(midi: midi, wav: wav, newVersionName: "Original", inherit: true)?.value
        let original = try XCTUnwrap(model.activeVersion)
        let reopened = session()
        reopened.restoreRehearsal()
        while reopened.state == .loading { await Task.yield() }
        XCTAssertEqual(reopened.prepared?.timing.startMeasure, 17)
        XCTAssertEqual(reopened.prepared?.timing.patternEdits, edits)
        let shortened = root.appendingPathComponent("shorter.mid")
        try midiData(tempo: 1_500_000, bars: 19).write(to: shortened)
        await reopened.load(midi: shortened, wav: wav, newVersionName: "Revision", inherit: true)?.value
        XCTAssertEqual(reopened.prepared?.timing.patternEdits, .init(openingOverride: .two, changes: [17: .six]))
        try await reopened.savePatternEdits(.init())
        XCTAssertEqual(reopened.prepared?.timing.pattern(atQuarter: 0), .six)
        reopened.selectVersion(original)
        while reopened.state == .loading { await Task.yield() }
        XCTAssertEqual(reopened.prepared?.timing.patternEdits, edits)
    }

    func testPlayerSeesAnItalianSixAndAnOutwardTwoWithTheSameDownbeat() {
        let downbeat = ConductorGeometry.point(beat: 0, phase: 0)
        for pattern in [ConductingPattern.two, .six] {
            func point(_ beat: Int, _ phase: Double = 0) -> CGPoint {
                ConductorGeometry.point(pattern: pattern, beat: beat, phase: phase)
            }
            XCTAssertEqual(point(0), downbeat)
            let landings = (0..<pattern.pulseCount).map { point($0) }
            for index in landings.indices {
                XCTAssertEqual(point(index, 1), landings[(index + 1) % pattern.pulseCount])
                XCTAssertLessThan(point(index, 0.5).y, min(landings[index].y, point(index, 1).y))
            }
            let reach = landings.map { abs($0.x - downbeat.x) }.max()!
            XCTAssertEqual(downbeat.y - point(pattern.pulseCount - 1, 0.5).y, reach, accuracy: 0.005)
            if pattern == .two {
                XCTAssertLessThan(point(1).x, downbeat.x)
                XCTAssertLessThan(point(1).y, downbeat.y)
            } else {
                XCTAssertGreaterThan(point(1).x, downbeat.x)
                XCTAssertGreaterThan(point(2).x, point(1).x)
                XCTAssertLessThan(point(3).x, downbeat.x)
                XCTAssertLessThan(point(4).x, point(3).x)
                XCTAssertGreaterThan(point(5).x, point(4).x)
                XCTAssertGreaterThan(point(3).y, [1, 2, 4, 5].map { point($0).y }.max()!)
            }
        }
    }

    func testPracticeTempoAndLiveNudgesPreserveTheImportedPattern() throws {
        let score = try midi(tempo: 322_581)
        let slower = try score.applyingTempoMarks([PracticeTempoMark(quarter: 0, bpm: 54)], boundaries: [0])
        XCTAssertEqual(slower.openingBPM, 54, accuracy: 0.001)
        XCTAssertEqual(slower.openingConductingPattern, .two)
        let prepared = try PreparedPerformance(midi: slower, source: FollowingFixture.prepared().source, preparation: 0, passages: [])
        _ = prepared.nudgeTempo(by: 2, at: prepared.timing.prepSeconds, currentRate: 1, time: 1)
        XCTAssertEqual(prepared.timing.pattern(atQuarter: 0), .two)
    }

    func testLocalStraussOpeningsWhenExportsAreAvailable() throws {
        guard let path = ProcessInfo.processInfo.environment["VC_SIX_EIGHT_EXPORTS"] else {
            throw XCTSkip("Set VC_SIX_EIGHT_EXPORTS to the folder containing the Andante and Rondo exports.")
        }
        let directory = URL(fileURLWithPath: path)
        for (name, expectedPattern, dottedQuarter) in [("Andante", ConductingPattern.six, 27.0), ("Rondo", .two, 124.0)] {
            let base = directory.appendingPathComponent(name)
            let midi = try MIDIFile(data: Data(contentsOf: base.appendingPathExtension("mid")))
            let score = ScorePreparation.Loaded(musicXML: base.appendingPathExtension("musicxml"),
                                                identity: nil, midi: midi, midiFingerprint: name)
            XCTAssertTrue(score.hasWrittenBars)
            XCTAssertEqual(score.midi.openingBPM / 1.5, dottedQuarter, accuracy: 0.001)
            XCTAssertEqual(score.midi.openingConductingPattern, expectedPattern)
            if name == "Rondo" {
                let timing = try PerformanceTiming(midi: score.midi, preparatoryMeasures: 0)
                let pickup = timing.position(timing.prepSeconds)
                XCTAssertEqual(pickup.beat, 1)
                XCTAssertEqual(pickup.f, 1.0 / 3, accuracy: 1e-8)
                let downbeat = try XCTUnwrap(timing.clicks.first(where: { $0.beat == 0 }))
                XCTAssertEqual(downbeat.quarter, 1)
                XCTAssertEqual(timing.position(downbeat.time).measure, 1)
            }
        }
    }
}
