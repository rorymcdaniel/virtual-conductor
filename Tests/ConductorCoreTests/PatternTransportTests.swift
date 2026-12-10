import AVFoundation
import ConductorCore
import XCTest
@testable import VirtualConductor

final class PatternTransportTests: XCTestCase {
    // Rondo-style measure 0 contains two eighths. Measures 17 and 21
    // begin at quarters 49 and 61, or WAV seconds 24.5 and 30.5.
    private func score() throws -> MusicXMLScore {
        let meter = "<attributes><divisions>1</divisions><time><beats>6</beats><beat-type>8</beat-type></time></attributes>"
        let note = "<note><pitch><step>C</step><octave>4</octave></pitch><duration>1</duration></note>"
        let measures = (0...22).map { n in
            "<measure number=\"\(n)\">" + (n == 0 ? meter + note : String(repeating: note, count: 3)) + "</measure>"
        }.joined()
        return try MusicXMLScore(data: Data("<score-partwise><part id=\"S\">\(measures)</part></score-partwise>".utf8))
    }

    private func rehearsal(score: MusicXMLScore, start: Int, preparation: Int) throws -> PreparedPerformance {
        let midi = try FollowingFixture.midi(quarters: 67).usingWrittenScore(score)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1))
        let source = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 268000))
        source.frameLength = source.frameCapacity
        for i in 0..<Int(source.frameLength) { source.floatChannelData![0][i] = Float(i % 997) / 1000 }
        return try PreparedPerformance(midi: midi, source: source, preparation: preparation,
            passages: [], startMeasure: start, patternEdits: .init(openingOverride: .two, changes: [17: .six, 21: .two]))
    }

    func testStartingAtAChangeOrPreparingAcrossItResumesTheSameClickAndWAVFrame() throws {
        let score = try score()
        for (measure, wavFrame, preceding, arriving) in [(17, 196000, ConductingPattern.two, ConductingPattern.six),
                                                          (21, 244000, .six, .two)] {
            // Start on the change, then start one measure later and prepare through it.
            for prep in [0, 2] {
                let prepared = try rehearsal(score: score, start: prep == 0 ? measure : measure + 1, preparation: prep)
                let timing = prepared.timing, segment = prepared.segments[0]
                let landing = timing.performanceTime(scoreSeconds: Double(wavFrame) / 8000)
                let before = timing.position(landing - 0.001), downbeat = timing.position(landing)
                XCTAssertEqual(before.pattern, preceding)
                XCTAssertEqual(before.beat, preceding.pulseCount - 1)
                XCTAssertEqual(before.leadIn, prep == 0)
                if prep > 0 { XCTAssertEqual(before.measure, measure - 1) }
                XCTAssertEqual(downbeat.measure, measure)
                XCTAssertEqual(downbeat.pattern, arriving)
                XCTAssertEqual(downbeat.beat, 0)
                XCTAssertEqual(downbeat.preparing, prep > 0)
                XCTAssertEqual(timing.clicks.filter { $0.time >= landing && $0.time < landing + 1.5 }.map(\.beat),
                               Array(0..<arriving.pulseCount))
                let frame = Int((landing * 8000).rounded())
                XCTAssertEqual(segment.music.floatChannelData![0][frame], prepared.source.floatChannelData![0][wavFrame])
                XCTAssertNotEqual(segment.clicks.floatChannelData![0][frame + 10], 0)
                // A pause just before, on, or during the downbeat click must
                // continue at the same sample without losing or replaying its attack.
                for offset in [-10, 0, 10] {
                    let resumed = try prepared.playbackSegment(0, from: Double(frame + offset) / 8000)
                    for buffer in [\AudioSegment.music, \AudioSegment.clicks] {
                        let expected = UnsafeBufferPointer(start: segment[keyPath: buffer].floatChannelData![0] + frame + offset, count: 320)
                        let actual = UnsafeBufferPointer(start: resumed[keyPath: buffer].floatChannelData![0], count: 320)
                        XCTAssertTrue(actual.elementsEqual(expected), "Resumed m\(measure), frame offset \(offset)")
                    }
                }
            }
        }
    }

    @MainActor func testFollowingResumesItsScheduledAudioOnBothSidesOfThePatternChange() async throws {
        let score = try score()
        let plan = try FollowingPlan(score: score, solo: FollowingFixture.solo, waits: [], cadenzas: [])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let audio = FollowingTestAudio()
        let following = LiveFollowing(diagnostics: FollowingDiagnostics(root: root), capture: FollowingTestInput(),
                                      clock: { audio.sourcePosition }, permission: { true })
        defer { following.stop() }
        let prepared = try rehearsal(score: score, start: 18, preparation: 2)
        let timing = prepared.timing
        try await following.start(prepared: prepared, plan: plan, audio: audio, position: 0)
        for (measure, wavSeconds, pattern) in [(17, 24.5, ConductingPattern.six), (21, 30.5, .two)] {
            let landing = timing.performanceTime(scoreSeconds: wavSeconds)
            for offset in [-10, 0, 10] {
                let time = landing + Double(offset) / 8000
                audio.sourcePosition = time
                following.tick()
                let paused = following.position
                following.stop()
                try await following.start(prepared: prepared, plan: plan, audio: audio, position: paused)
                XCTAssertEqual(following.position, time)
                let resumed = try XCTUnwrap(audio.played.last)
                let display = timing.position(resumed.position)
                XCTAssertEqual(display.measure, offset < 0 ? measure - 1 : measure)
                if offset >= 0 { XCTAssertEqual(display.pattern, pattern) }
                XCTAssertEqual(resumed.music.floatChannelData![0][0],
                               prepared.source.floatChannelData![0][Int(wavSeconds * 8000) + offset])
                let frame = Int((time * 8000).rounded())
                XCTAssertEqual(resumed.clicks.floatChannelData![0][11], prepared.segments[0].clicks.floatChannelData![0][frame + 11])
            }
        }
    }
}
