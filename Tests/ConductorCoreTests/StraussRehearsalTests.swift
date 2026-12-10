import XCTest
import ConductorCore
@testable import VirtualConductor

@MainActor final class StraussRehearsalTests: XCTestCase {
    func testNativeSixEightRehearsalsReopenAtTheirWrittenBarlines() async throws {
        guard let path = ProcessInfo.processInfo.environment["VC_SIX_EIGHT_SCORES"] else {
            throw XCTSkip("Set VC_SIX_EIGHT_SCORES to a folder containing Andante.mscz and Rondo.mscz.")
        }
        let scores = URL(fileURLWithPath: path, isDirectory: true)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "StraussRehearsalTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func launch() -> PerformanceModel {
            PerformanceModel(defaults: defaults, takeLibrary: TakeLibrary(root: root.appendingPathComponent("takes")),
                             versionRoot: root.appendingPathComponent("versions"))
        }
        for (movement, opening, firstFullQuarter) in [("Andante", ConductingPattern.six, 0.0), ("Rondo", .two, 1.0)] {
            let source = scores.appendingPathComponent(movement + ".mscz")
            let original = try Data(contentsOf: source)
            let draft = try await MuseScoreImport.open(source)
            let horn = try XCTUnwrap(draft.parts.first { $0.name == "Solo Horn in E♭" })
            let model = launch()
            try await model.importScore(draft, solo: horn, destination: .piece(draft.piece), name: "Original")
            let version = try XCTUnwrap(model.activeVersion)
            let prepared = try XCTUnwrap(model.prepared)
            XCTAssertEqual(model.state, .ready)
            XCTAssertEqual(prepared.midi.openingConductingPattern, opening)
            XCTAssertEqual(prepared.midi.barMap.startQuarter(of: 1), firstFullQuarter)
            XCTAssertEqual(model.scorePreparation.selectedStaffID, horn.reference)
            try await model.savePatternEdits(.init(openingOverride: .two, changes: [17: .six, 21: .two]))
            let reopened = launch()
            reopened.openFromLibrary(version)
            while reopened.state == .loading { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertEqual(reopened.state, .ready, reopened.message)
            let timing = try XCTUnwrap(reopened.prepared?.timing)
            XCTAssertEqual(timing.patternEdits.openingOverride, .two)
            for (measure, expectedQuarter, pattern) in [(17, 48.0, ConductingPattern.six), (21, 60.0, .two)] {
                let quarter = firstFullQuarter + expectedQuarter
                let position = timing.position(timing.performanceTime(scoreSeconds: timing.midi.seconds(atQuarter: quarter)))
                XCTAssertEqual(position.measure, measure)
                XCTAssertEqual(position.pattern, pattern)
                XCTAssertEqual(position.beat, 0)
                XCTAssertEqual(timing.clicks.filter { abs($0.quarter - quarter) < 1e-8 }.count, 1)
            }
            XCTAssertEqual(try Data(contentsOf: source), original)
        }
    }
}
