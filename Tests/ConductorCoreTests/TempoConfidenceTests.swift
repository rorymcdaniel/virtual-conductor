import XCTest
import ConductorCore

final class TempoConfidenceTests: XCTestCase {
    private let pitches = [60,62,64,65,60,62,64,65,60,62,64,65]
    private var notes: [MIDINote] {
        pitches.enumerated().map { MIDINote(pitch: $1, startQuarter: Double($0), endQuarter: Double($0+1)) }
    }

    func testTripletPickupAfterHeldNoteFollowsThePlayedSequence() throws {
        let midi = try FollowingFixture.midi()
        let pitches = [60, 62, 64, 61, 72, 69, 66, 63, 66, 70, 68, 63, 70, 65, 59]
        let notes = pitches.enumerated().map { i, pitch in
            let quarter = i < 3 ? Double(i) : 3 + Double(i - 3) / 3
            return MIDINote(pitch: pitch, startQuarter: quarter, endQuarter: quarter + (i < 3 ? 1 : 1.0 / 3))
        }
        let onsets = pitches.indices.map { $0 <= 3 ? Double($0) * 0.625 : 2.80 + Double($0 - 4) / 6 }
        var tracker = SoloTracker(), tempo = FollowingTempo(), history = AccompanimentPositions()
        var position = 0.0, matches: [Int] = []
        for frame in 0...460 {
            let time = Double(frame) / 100
            let i = onsets.lastIndex { $0 <= time }!
            if frame > 0 { position += 0.01 * tempo.rate }
            history.record(host: time, score: position)
            if let match = tracker.observe(pitch: pitches[i], time: time, notes: notes,
                expectedQuarter: midi.quarter(atSeconds: position), free: false, midi: midi,
                accompanimentAtOnset: history.scoreTime) {
                matches.append(match)
            }
            _ = tempo.update(.accompanied(delta: 0.01, tolerance: 0.3, tracker: tracker,
                notes: notes, midi: midi, scoreTime: position, time: time))
        }
        XCTAssertEqual(matches, Array(pitches.indices))
        XCTAssertGreaterThan(tempo.rate, 0.92, "The orchestra should pick up the pulse of the continuing triplets")
    }

    func testRepeatedPitchAfterAnEarlyEntranceFollowsTwoPlayedIntervals() throws {
        let midi = try FollowingFixture.midi()
        let notes = [63, 62, 63, 60].enumerated().map { index, pitch in
            let q = 4 + Double(index) / 4
            return MIDINote(pitch: pitch, startQuarter: q, endQuarter: q + 0.25)
        }
        var tracker = SoloTracker(), matches: [Int] = []
        let onsets = [0, 0.17, 0.31, 0.47]
        for frame in 0..<55 {
            let time = Double(frame) / 100
            let index = onsets.lastIndex { $0 <= time }!
            if let match = tracker.observe(pitch: notes[index].pitch, time: time, notes: notes,
                expectedQuarter: 3.45 + time * 1.6, free: false, midi: midi) {
                matches.append(match)
            }
        }
        XCTAssertEqual(matches, Array(notes.indices))
    }

    func testMissedTripletsCanStillMatchALaterOccurrenceOfThePitch() throws {
        let midi = try FollowingFixture.midi()
        let notes = [60, 62, 64, 65, 64].enumerated().map { i, pitch in
            MIDINote(pitch: pitch, startQuarter: Double(i) / 3, endQuarter: Double(i + 1) / 3)
        }
        var tracker = SoloTracker()
        for i in [0, 1, 4] {
            let quarter = notes[i].startQuarter
            for offset in [0.0, 0.01] {
                tracker.observe(pitch: notes[i].pitch, time: midi.seconds(atQuarter: quarter) + offset,
                                notes: notes, expectedQuarter: quarter, free: false, midi: midi)
            }
            XCTAssertEqual(tracker.index, i)
        }
        XCTAssertFalse(tracker.hasReliableTempo)
    }

    func testBriefPitchOnTheWayToALateEntranceDoesNotSkipThatEntrance() throws {
        let midi = try FollowingFixture.midi()
        let pitches = [60, 65, 62, 59, 57]
        let notes = pitches.enumerated().map { i, pitch in
            MIDINote(pitch: pitch, startQuarter: Double(i), endQuarter: Double(i + 1))
        }
        var tracker = SoloTracker()
        func play(_ pitch: Int, onset: Double, quarter: Double, frames: Int) -> [Int] {
            (0..<frames).compactMap { frame in
                let elapsed = Double(frame) / 100
                return tracker.observe(pitch: pitch, time: onset + elapsed, notes: notes,
                    expectedQuarter: quarter + elapsed * 2, free: false, midi: midi)
            }
        }
        XCTAssertEqual(play(60, onset: 0, quarter: 0, frames: 4), [0])
        // The orchestra is nearly one beat ahead. This 40 ms transition
        // resembles the note after the intended entrance.
        XCTAssertEqual(play(62, onset: 0.54, quarter: 1.85, frames: 4), [])
        for i in 1..<pitches.count {
            XCTAssertEqual(play(pitches[i], onset: Double(i) * 0.6,
                                quarter: Double(i) + 0.95, frames: 10), [i])
        }
        XCTAssertTrue(tracker.hasReliableTempo)
        XCTAssertEqual(tracker.rate, 0.5 / 0.6, accuracy: 0.02)
    }

    func testShortPitchChangesAtTheStartOfASixteenthFigureKeepItsWrittenOrder() throws {
        let midi = try FollowingFixture.midi()
        let notes = [66, 65, 66, 63].enumerated().map { index, pitch in
            MIDINote(pitch: pitch, startQuarter: Double(index) / 4, endQuarter: Double(index + 1) / 4)
        }
        // At 120 BPM each sixteenth lasts 125 ms. The pitch briefly dips
        // immediately after the downbeat, then overshoots the second note.
        let readings = [(66, 2), (65, 3), (66, 6), (63, 4), (65, 10), (66, 13), (63, 12)]
        var tracker = SoloTracker(), frame = 0
        var matches: [Int] = []
        for (pitch, count) in readings {
            for _ in 0..<count {
                let time = Double(frame) / 100
                if let match = tracker.observe(pitch: pitch, time: time, notes: notes,
                    expectedQuarter: 2 * time, free: false, midi: midi) {
                    matches.append(match)
                }
                frame += 1
            }
        }
        XCTAssertEqual(matches, Array(notes.indices))
    }

    func testBriefDropoutOnAnEarlyNoteDoesNotAdvanceToItsLaterRepetition() throws {
        let midi = try FollowingFixture.midi()
        let notes = [60, 62, 64, 66, 65, 66].enumerated().map { i, pitch in
            let q = i < 3 ? Double(i) : 3 + Double(i - 3) / 4
            return MIDINote(pitch: pitch, startQuarter: q, endQuarter: q + (i < 3 ? 1 : 0.25))
        }
        var tracker = SoloTracker(), matches: [Int] = []
        for frame in 0..<200 {
            let time = Double(frame) / 100
            let pitch: Int?
            switch frame {
            case 0..<50: pitch = 60
            case 50..<100: pitch = 62
            case 100..<150: pitch = 64
            case 166..<169: pitch = nil
            case 180..<193: pitch = 65
            default: pitch = 66
            }
            if let match = tracker.observe(pitch: pitch, time: time, notes: notes,
                expectedQuarter: 2 * time - 0.45, free: false, midi: midi) {
                matches.append(match)
            }
        }
        XCTAssertEqual(matches, Array(notes.indices))
    }

    func testSustainedSkipCanStillAdvanceAfterAnEarlyPitchTransition() throws {
        let midi = try FollowingFixture.midi()
        let notes = [60, 65, 62].enumerated().map { i, pitch in
            MIDINote(pitch: pitch, startQuarter: Double(i), endQuarter: Double(i + 1))
        }
        var tracker = SoloTracker()
        for frame in 0..<54 {
            let time = Double(frame) / 100
            tracker.observe(pitch: 60, time: time, notes: notes, expectedQuarter: 2 * time, free: false, midi: midi)
        }
        let matches = (0..<12).compactMap { frame in
            tracker.observe(pitch: 62, time: 0.54 + Double(frame) / 100, notes: notes,
                            expectedQuarter: 1.85 + Double(frame) / 50, free: false, midi: midi)
        }
        XCTAssertEqual(matches, [2])
        XCTAssertEqual(tracker.lastAttack, 0.54, accuracy: 0.01, "Use the original pitch onset after confirmation")
        XCTAssertFalse(tracker.hasReliableTempo)
    }

    func testOneStretchedBeatBetweenSteadyAttacksDoesNotSetASlowerPulse() throws {
        let midi = try FollowingFixture.midi()
        var tracker = SoloTracker()
        let phrase = notes
        var establishedRate = 0.0
        // Only the fourth interval stretches, then the player resumes the pulse.
        for (i, onset) in [0.0, 0.55, 1.12, 1.64, 2.34, 2.89].enumerated() {
            for offset in [0.0, 0.01] {
                tracker.observe(pitch: phrase[i].pitch, time: onset + offset, notes: phrase,
                                expectedQuarter: Double(i), free: false, midi: midi)
            }
            XCTAssertEqual(tracker.index, i)
            if i == 3 { establishedRate = tracker.rate }
            if i >= 4 { XCTAssertEqual(tracker.rate, establishedRate) }
        }
    }

    func testSlowerPhraseAfterAStretchedNoteNeedsCorroboratingLateAttacks() throws {
        let midi = try FollowingFixture.midi()
        // Three late attacks can confirm a modest slowdown. An isolated
        // stretch or a large proposed change still needs more evidence.
        for (spacing, lag, shouldFollow) in [(0.55, 0.25, true), (0.55, 0.0, false), (0.58, 0.25, false)] {
            var tracker = SoloTracker()
            for (i, onset) in [0, 0.95, 0.95 + spacing, 0.95 + 2 * spacing].enumerated() {
                let scoreTime = midi.seconds(atQuarter: Double(i))
                for offset in [0.0, 0.01] {
                    tracker.observe(pitch: notes[i].pitch, time: onset + offset, notes: notes,
                        expectedQuarter: midi.quarter(atSeconds: scoreTime + lag), free: false, midi: midi,
                        accompanimentAtOnset: { _ in scoreTime + lag })
                }
            }
            XCTAssertEqual(tracker.hasReliableTempo, shouldFollow)
            XCTAssertEqual(tracker.rate, shouldFollow ? 0.5 / spacing : 1, accuracy: 0.015)
        }
    }

    func testWrongForwardMatchDoesNotBecomeTempoEvidence() throws {
        let midi = try FollowingFixture.midi()
        var tracker = SoloTracker()
        func attack(_ pitch: Int, quarter: Double, time: Double) {
            for offset in [0.0, 0.02] {
                tracker.observe(pitch: pitch, time: time+offset, notes: notes,
                                expectedQuarter: quarter, free: false, midi: midi)
            }
        }
        for q in 0...4 { attack(pitches[q], quarter: Double(q), time: Double(q)*0.5/0.87) }
        let trusted = tracker.rate
        XCTAssertEqual(trusted, 0.87, accuracy: 0.02)
        // A spurious F resembles a note three beats ahead. It is not faster playing.
        attack(65, quarter: 4.25, time: 4.25*0.5/0.87)
        XCTAssertEqual(tracker.rate, trusted, accuracy: 0.001)
        // The next actual note must remain reachable after that false lead.
        attack(62, quarter: 5, time: 5*0.5/0.87)
        XCTAssertEqual(tracker.index, 5)
        XCTAssertEqual(tracker.rate, trusted, accuracy: 0.001)
    }
    func testGenuineTempoChangesAreLearnedFromAConsistentPhrase() throws {
        let midi = try FollowingFixture.midi()
        for newPace in [0.82, 1.18] {
            var tracker = SoloTracker(), time = 0.0
            for q in pitches.indices {
                if q > 0 { time += 0.5 / (q < 4 ? 0.95 : newPace) }
                for offset in [0.0, 0.02] {
                    tracker.observe(pitch: pitches[q], time: time+offset, notes: notes,
                                    expectedQuarter: Double(q), free: false, midi: midi)
                }
                if q >= 7 {
                    XCTAssertTrue(tracker.hasReliableTempo)
                    XCTAssertEqual(tracker.rate, newPace, accuracy: 0.03)
                }
            }
        }
    }

    func testSkippedNotesRequireFreshConfirmationWithoutLosingTheEstablishedPace() throws {
        let midi = try FollowingFixture.midi()
        var tracker = SoloTracker()
        for q in [0,1,2,3,4,6,7,8] {
            for offset in [0.0, 0.02] {
                tracker.observe(pitch: pitches[q], time: Double(q)*0.5/0.87+offset, notes: notes,
                                expectedQuarter: Double(q), free: false, midi: midi)
            }
            if q >= 4 { XCTAssertEqual(tracker.rate, 0.87, accuracy: 0.02) }
            if q == 6 || q == 7 { XCTAssertFalse(tracker.hasReliableTempo) }
        }
        XCTAssertEqual(tracker.index, 8)
        XCTAssertTrue(tracker.hasReliableTempo)
    }

    func testLongNoteTempoChangesAreLearnedAgainstTheMovingAccompaniment() throws {
        let midi = try FollowingFixture.midi(quarters: 32)
        for spacing in [2.0, 4.0] {
            for pace in [0.82, 0.9, 1.18] {
                let notes = (0..<8).map { MIDINote(pitch: 60+$0, startQuarter: Double($0)*spacing, endQuarter: Double($0+1)*spacing) }
                var tracker = SoloTracker(), tempo = FollowingTempo(), position = 0.0, matched: [Int] = []
                let duration = midi.seconds(atQuarter: notes.last!.startQuarter)/pace + 0.8
                for frame in 0...Int(duration*100) {
                    let time = Double(frame)*0.01
                    if frame > 0 { position += 0.01*tempo.rate }
                    let quarter = midi.quarter(atSeconds: position)
                    let solo = min(notes.count-1, Int(time*pace/(spacing*0.5)))
                    if let match = tracker.observe(pitch: notes[solo].pitch, time: time, notes: notes,
                        expectedQuarter: quarter, free: false, midi: midi) { matched.append(match) }
                    let error = tracker.index.map { i in
                        min(midi.seconds(atQuarter: notes[i].endQuarter), midi.seconds(atQuarter: notes[i].startQuarter)+(time-tracker.lastAttack)*tracker.rate)-position
                    } ?? 0
                    _ = tempo.update(delta: 0.01, tolerance: 0.2, trackedRate: tracker.rate, phaseError: error,
                                     age: time-tracker.lastMatch, reliable: tracker.hasReliableTempo)
                }
                XCTAssertEqual(matched, Array(notes.indices), "spacing \(spacing), pace \(pace)")
                XCTAssertTrue(tracker.hasReliableTempo)
                XCTAssertEqual(tracker.rate, pace, accuracy: 0.02)
                XCTAssertEqual(tempo.rate, pace, accuracy: 0.04)
            }
        }
    }

    func testLargeLongNoteTempoChangeNeedsAnotherConsistentAttack() throws {
        let midi = try FollowingFixture.midi()
        let notes = (0..<5).map { MIDINote(pitch: 60+$0, startQuarter: Double($0)*2, endQuarter: Double($0+1)*2) }
        for pace in [0.78, 1.25] {
            var tracker = SoloTracker()
            for i in 0..<4 {
                for offset in [0.0, 0.02] {
                    tracker.observe(pitch: notes[i].pitch, time: Double(i)/pace+offset,
                                    notes: notes, expectedQuarter: notes[i].startQuarter, free: false, midi: midi)
                }
                XCTAssertEqual(tracker.index, i)
                if i == 2 {
                    XCTAssertFalse(tracker.hasReliableTempo)
                    XCTAssertEqual(tracker.rate, 1)
                    // A saved excerpt can begin while confirmation is pending.
                    tracker = try JSONDecoder().decode(SoloTracker.self, from: JSONEncoder().encode(tracker))
                }
            }
            XCTAssertTrue(tracker.hasReliableTempo, "A deliberate sustained change must still be followed")
            XCTAssertEqual(tracker.rate, pace, accuracy: 0.01)
        }
    }

    func testContradictoryLongNoteTimingCannotConfirmAPendingTempoChange() throws {
        let midi = try FollowingFixture.midi()
        let notes = (0..<4).map { MIDINote(pitch: 60+$0, startQuarter: Double($0)*2, endQuarter: Double($0+1)*2) }
        var tracker = SoloTracker()
        // Two slow intervals propose a new pace; the next interval contradicts it.
        for (i, time) in [0.0, 1.3, 2.6, 3.4].enumerated() {
            for offset in [0.0, 0.02] {
                tracker.observe(pitch: notes[i].pitch, time: time+offset, notes: notes,
                                expectedQuarter: notes[i].startQuarter, free: false, midi: midi)
            }
        }
        XCTAssertEqual(tracker.index, 3)
        XCTAssertFalse(tracker.hasReliableTempo)
        XCTAssertEqual(tracker.rate, 1, "Confirmation needs consistent timing, not merely another note")
    }

    func testRecoveryCanMoveBehindAnUnconfirmedMatch() throws {
        let midi = try FollowingFixture.midi()
        var tracker = SoloTracker()
        for q in 0...4 {
            for offset in [0.0, 0.02] {
                tracker.observe(pitch: pitches[q], time: Double(q)*0.5/0.87+offset, notes: notes,
                                expectedQuarter: Double(q), free: false, midi: midi)
            }
        }
        // A nearby but early next note is not yet a trustworthy tempo change.
        for offset in [0.0, 0.02] {
            tracker.observe(pitch: 62, time: 4.4*0.5/0.87+offset, notes: notes, expectedQuarter: 4.4, free: false, midi: midi)
        }
        XCTAssertFalse(tracker.hasReliableTempo)
        for offset in [0.0, 0.02] {
            tracker.observe(pitch: 60, time: 4.7*0.5/0.87+offset, notes: notes, expectedQuarter: 4.7, free: false, midi: midi)
        }
        XCTAssertEqual(tracker.index, 4)
        XCTAssertEqual(tracker.rate, 0.87, accuracy: 0.02)
    }

    func testRepeatedEarlyAttacksBringTheAccompanimentBackIntoPhase() throws {
        let midi = try FollowingFixture.midi()
        let notes = (0..<16).map { MIDINote(pitch: 60 + $0, startQuarter: Double($0), endQuarter: Double($0 + 1)) }
        var tracker = SoloTracker(), tempo = FollowingTempo(), history = AccompanimentPositions()
        // The soloist has settled into the written pulse, three quarters of a beat ahead.
        tracker.reset(notes: notes, quarter: 4)
        var position = midi.seconds(atQuarter: 3.25)
        var matched: [Int] = []
        for frame in 0...400 {
            let time = Double(frame) / 100
            if frame > 0 { position += 0.01 * tempo.rate }
            history.record(host: time, score: position)
            let index = 4 + frame / 50
            if let match = tracker.observe(pitch: notes[index].pitch, time: time, notes: notes,
                expectedQuarter: midi.quarter(atSeconds: position), free: false, midi: midi,
                accompanimentAtOnset: history.scoreTime) { matched.append(match) }
            let input = FollowingTempoInput.accompanied(delta: 0.01, tolerance: 0.2, tracker: tracker,
                notes: notes, midi: midi, scoreTime: position, time: time)
            _ = tempo.update(input)
        }
        XCTAssertEqual(matched, Array(4..<12))
        XCTAssertEqual(midi.quarter(atSeconds: position), 12, accuracy: 0.30)
    }

    func testUncertainAndStaleEvidenceHoldPlaybackButStillRespectTolerance() {
        var tempo = FollowingTempo()
        for _ in 0..<150 { _ = tempo.update(delta: 0.02, tolerance: 0.2, trackedRate: 0.87, phaseError: 0, age: 0) }
        let trusted = tempo.rate
        for _ in 0..<500 {
            XCTAssertEqual(tempo.update(delta: 0.02, tolerance: 0.2, trackedRate: 4, phaseError: 5, age: 0, reliable: false), trusted)
            XCTAssertEqual(tempo.update(delta: 0.02, tolerance: 0.2, trackedRate: 4, phaseError: 5, age: 100), trusted)
        }
        XCTAssertEqual(tempo.update(delta: 0.02, tolerance: 0.05, trackedRate: 4, phaseError: 5, age: 0, reliable: false), 0.95)
        for _ in 0..<100 { _ = tempo.update(delta: 0.02, tolerance: 0.2, trackedRate: 1.1, phaseError: 0, age: 0) }
        XCTAssertEqual(tempo.rate, 1.1, accuracy: 0.001)
    }

    func testShortRecoveryBurstCannotSetANewTempo() throws {
        let midi = try FollowingFixture.midi()
        let beats = [0.0, 1, 2, 3, 4, 4.333333, 4.666667, 5, 5.333333]
        let reference = beats.enumerated().map { MIDINote(pitch: 60+$0, startQuarter: $1, endQuarter: $1+0.3) }
        var tracker = SoloTracker()
        for i in 0...2 {
            for offset in [0.0, 0.02] {
                tracker.observe(pitch: reference[i].pitch, time: Double(i)*0.5/0.87+offset, notes: reference,
                                expectedQuarter: beats[i], free: false, midi: midi)
            }
        }
        let trusted = tracker.rate
        // Reacquire after a missed note, then hear just two short intervals.
        for (i,time) in [(4,2.3),(5,2.45),(6,2.77)] {
            for offset in [0.0, 0.02] {
                tracker.observe(pitch: reference[i].pitch, time: time+offset, notes: reference,
                                expectedQuarter: beats[i], free: false, midi: midi)
            }
        }
        XCTAssertFalse(tracker.hasReliableTempo)
        XCTAssertEqual(tracker.rate, trusted)
    }

    func testUnevenRecoveryCannotUseItsAverageAsTempo() throws {
        let midi = try FollowingFixture.midi()
        let beats = [0.0, 1, 2, 3, 4, 4+1.0/3, 4+2.0/3, 5, 5+1.0/3]
        let reference = beats.enumerated().map { MIDINote(pitch: 60+$0, startQuarter: $1, endQuarter: $1+0.3) }
        var tracker = SoloTracker()
        for i in 0...2 {
            for offset in [0.0, 0.02] {
                tracker.observe(pitch: reference[i].pitch, time: Double(i)*0.5/0.87+offset, notes: reference,
                                expectedQuarter: beats[i], free: false, midi: midi)
            }
        }
        let trusted = tracker.rate
        // The average fits a faster pace, but the intervals contradict each other.
        for (i,time) in [(4,2.3),(5,2.4),(6,2.66),(7,2.77),(8,2.97)] {
            for offset in [0.0, 0.02] {
                tracker.observe(pitch: reference[i].pitch, time: time+offset, notes: reference,
                                expectedQuarter: beats[i], free: false, midi: midi)
            }
        }
        XCTAssertFalse(tracker.hasReliableTempo)
        XCTAssertEqual(tracker.rate, trusted)
    }

}
