import XCTest
import ConductorCore

final class NaturalFollowingTests: XCTestCase {
    func testConfirmedPickupRespondsWithinAnEighthNoteWhenTheOrchestraFallsBehind() {
        // At 100 BPM the soloist's next eighth note arrives in 300 ms.
        func paceAfterPickup(phaseError: Double, reliable: Bool) -> Double {
            var tempo = FollowingTempo()
            _ = tempo.update(delta: 10, tolerance: 0.3, trackedRate: 0.82, phaseError: 0, age: 0)
            for _ in 0..<30 {
                _ = tempo.update(delta: 0.01, tolerance: 0.3, trackedRate: 1,
                                 phaseError: phaseError, age: 0, reliable: reliable)
            }
            return tempo.rate
        }
        XCTAssertGreaterThanOrEqual(paceAfterPickup(phaseError: 0.09, reliable: true), 0.97)
        XCTAssertLessThan(paceAfterPickup(phaseError: -0.09, reliable: true), 0.92)
        XCTAssertEqual(paceAfterPickup(phaseError: 0.09, reliable: false), 0.82, accuracy: 0.001)
    }

    func testConsecutiveOffsetsCanSteerAnUnevenPhraseWithoutChangingItsEstablishedPulse() throws {
        let midi = try FollowingFixture.midi()
        let notes = (0..<6).map { i in
            MIDINote(pitch: 60 + i, startQuarter: Double(2 * i + 2), endQuarter: Double(2 * i + 4))
        }
        for offset in [-0.32, 0.32] {
            var tracker = SoloTracker(), tempo = FollowingTempo()
            let onsets = [0.0, 0.7, 2.1, 2.8, 4.2]
            for (i, onset) in onsets.enumerated() {
                for frame in 0..<50 {
                    let time = onset + Double(frame) / 100
                    let scoreTime = midi.seconds(atQuarter: notes[i].startQuarter) + offset + time - onset
                    tracker.observe(pitch: notes[i].pitch, time: time, notes: notes,
                        expectedQuarter: midi.quarter(atSeconds: scoreTime), free: false, midi: midi,
                        accompanimentAtOnset: { scoreTime + $0 - time })
                    let input = FollowingTempoInput.accompanied(delta: 0.01, tolerance: 0.3, tracker: tracker,
                        notes: notes, midi: midi, scoreTime: scoreTime, time: time)
                    _ = tempo.update(input)
                    XCTAssertFalse(tracker.hasReliableTempo)
                    if i < 2 { XCTAssertEqual(tempo.rate, 1) }
                    XCTAssertTrue((0.96...1.04).contains(tempo.rate))
                }
            }
            XCTAssertGreaterThan((1 - tempo.rate) * (offset > 0 ? 1 : -1), 0.02)
            for time in [4.70, 4.71] {
                tracker.observe(pitch: 90, time: time, notes: notes, expectedQuarter: 11, free: false, midi: midi)
            }
            let unmatched = FollowingTempoInput.accompanied(delta: 0.01, tolerance: 0.3, tracker: tracker,
                notes: notes, midi: midi, scoreTime: midi.seconds(atQuarter: 11), time: 4.71)
            XCTAssertTrue(unmatched.isHolding)
            for _ in 0..<200 { _ = tempo.update(unmatched) }
            XCTAssertEqual(tempo.rate, 1, accuracy: 0.001)
        }
    }

    func testTwoLateLongNotesAtTheEstablishedPulseCanEasePlaybackBeforeANewTempoIsKnown() throws {
        let midi = try FollowingFixture.midi()
        let notes = (0..<4).map {
            MIDINote(pitch: 60 + $0, startQuarter: Double(2 * $0), endQuarter: Double(2 * $0 + 2))
        }
        func rateAfterSecondAttack(spacing: Double, secondIndex: Int, offset: Double) -> Double {
            var tracker = SoloTracker(), tempo = FollowingTempo()
            for (index, onset) in [(0, 0.0), (secondIndex, spacing)] {
                for frame in 0..<40 {
                    let elapsed = Double(frame) / 100
                    let time = onset + elapsed
                    let position = midi.seconds(atQuarter: notes[index].startQuarter) + offset + elapsed
                    tracker.observe(pitch: notes[index].pitch, time: time, notes: notes,
                        expectedQuarter: midi.quarter(atSeconds: position), free: false, midi: midi,
                        accompanimentAtOnset: { position + $0 - time })
                    let input = FollowingTempoInput.accompanied(delta: 0.01, tolerance: 0.3,
                        tracker: tracker, notes: notes, midi: midi, scoreTime: position, time: time)
                    _ = tempo.update(input)
                    XCTAssertFalse(tracker.hasReliableTempo)
                    if index == 0 { XCTAssertEqual(tempo.rate, 1) }
                }
            }
            return tempo.rate
        }
        XCTAssertLessThan(rateAfterSecondAttack(spacing: 1, secondIndex: 1, offset: 0.30), 0.98)
        XCTAssertEqual(rateAfterSecondAttack(spacing: 1.45, secondIndex: 1, offset: 0.30), 1)
        XCTAssertEqual(rateAfterSecondAttack(spacing: 2, secondIndex: 2, offset: 0.30), 1)
        XCTAssertEqual(rateAfterSecondAttack(spacing: 1, secondIndex: 1, offset: 0.05), 1)
    }

    func testPositionRecoveryCannotTurnSteadyPlayingIntoALargeTempoChange() {
        for error in [-0.5, 0.5] {
            var tempo = FollowingTempo()
            for _ in 0..<200 {
                let rate = tempo.update(delta: 0.01, tolerance: 0.2, trackedRate: 1,
                                        phaseError: error, age: 0)
                XCTAssertTrue((0.96...1.04).contains(rate), "Position recovery has its own small allowance")
            }
        }
    }
}
