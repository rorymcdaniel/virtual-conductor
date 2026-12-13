import XCTest
import ConductorCore

final class QuintetTests: XCTestCase {
    private func score(_ bars: [(UInt8, UInt8, UInt8)]) throws -> MIDIFile {
        var track: [UInt8] = []
        for (beats, power, ticks) in bars {
            track += [0, 255, 88, 4, beats, power, 24, 8, ticks, 128, 60, 0]
        }
        track += [0, 255, 47, 0]
        let header: [UInt8] = Array("MThd".utf8) + [0,0,0,6,0,0,0,1,0,8]
        let data = Data(header + Array("MTrk".utf8) + [0,0,0,UInt8(track.count)] + track)
        return try MIDIFile(data: data)
    }

    func testChangesConductAtWrittenBarlines() throws {
        let midi = try score([(2, 1, 32), (3, 2, 24), (9, 3, 36), (4, 2, 32)])
        let timing = try PerformanceTiming(midi: midi, preparatoryMeasures: 0)
        XCTAssertEqual(timing.clicks.map(\.quarter), [0,2,4,5,6,7,8.5,10,11.5,12.5,13.5,14.5])
        for click in timing.clicks {
            XCTAssertEqual(timing.position(click.time).beat, click.beat)
        }
        XCTAssertEqual(try PerformanceTiming(midi: midi, preparatoryMeasures: 2, startMeasure: 4).preparationStartQuarter, 4)
    }

    func testPatternOverridesEndWhenTheMeterChanges() throws {
        let midi = try score([(3, 3, 12), (2, 2, 16), (5, 2, 40), (6, 2, 48), (6, 3, 24)])
        let timing = try PerformanceTiming(midi: midi, preparatoryMeasures: 0)
        XCTAssertEqual((1...5).map(timing.pattern(atMeasure:)), [.one, .duple, .threeTwo, .threeHalves, .two])
        let edits = ConductingPatternEdits(openingOverride: .threeEighths, changes: [3: .twoThree, 4: .twoDottedHalves])
        let edited = try PerformanceTiming(midi: midi, preparatoryMeasures: 0, patternEdits: edits)
        XCTAssertEqual(edited.clicks.map(\.quarter), [0, 0.5, 1, 1.5, 2.5, 3.5, 4.5, 5.5, 6.5, 7.5, 8.5, 11.5, 14.5, 16])
        XCTAssertEqual(edited.pattern(atMeasure: 3), .twoThree)
        XCTAssertThrowsError(try PerformanceTiming(midi: midi, preparatoryMeasures: 0, patternEdits: .init(changes: [3: .two])))
    }

    func testMusicXMLAgreesWithMIDIThroughAOneBarExtension() throws {
        let xml = """
        <score-partwise><part id="S">
        <measure number="1"><attributes><divisions>2</divisions><time><beats>6</beats><beat-type>8</beat-type></time></attributes>
        <note><rest/><duration>6</duration></note></measure>
        <measure number="2"><attributes><time><beats>9</beats><beat-type>8</beat-type></time></attributes>
        <note><rest/><duration>9</duration></note></measure>
        <measure number="3"><attributes><time><beats>6</beats><beat-type>8</beat-type></time></attributes>
        <note><rest/><duration>6</duration></note></measure></part></score-partwise>
        """
        let written = try MusicXMLScore(data: Data(xml.utf8))
        let midi = try score([(6, 3, 24), (9, 3, 36), (6, 3, 24)])
        try written.validateBarExtent(of: midi)
        let mapped = midi.usingWrittenScore(written)
        XCTAssertEqual(mapped.quarter(atWrittenMeasure: 2, beat: 9), 7)
        XCTAssertEqual(mapped.writtenPosition(atQuarter: 7.5)?.measure, 3)
        XCTAssertThrowsError(try written.validateBarExtent(of: score([(6, 3, 24), (6, 3, 24), (9, 3, 36)])))
    }
}
