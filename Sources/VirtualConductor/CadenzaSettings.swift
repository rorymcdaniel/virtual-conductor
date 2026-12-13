import Foundation
import ConductorCore

/// This store belongs to Virtual Conductor; browser storage is imported only
/// through an explicit export file for the currently loaded MIDI fingerprint.
final class CadenzaSettings {
    private struct Store: Codable {
        var schemaVersion = 1
        var writtenBars: [String: WrittenBarMap]?
        var sixEightFingerprints: Set<String>?
        var passagesByFingerprint: [String: [CadenzaPassage]] = [:]
    }
    private struct Bridge: Codable {
        let schemaVersion: Int
        let midiSHA256: String
        let passages: [CadenzaPassage]
    }
    private let fileURL: URL
    private let lock = NSLock()

    init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VirtualConductor", isDirectory: true)
            .appendingPathComponent("cadenzas-v1.json")
    }

    func load(fingerprint: String) throws -> [CadenzaPassage] {
        try Self.validateFingerprint(fingerprint)
        return try lock.withLock { try readStore().passagesByFingerprint[fingerprint] ?? [] }
    }

    func save(_ passages: [CadenzaPassage], fingerprint: String, meter: ScoreMeter = .fourFour, bars: WrittenBarMap? = nil) throws {
        try Self.validateFingerprint(fingerprint)
        try Self.validatePassages(passages, meter: meter, bars: bars)
        try lock.withLock {
            var store = try readStore()
            if let bars, !passages.isEmpty {
                if store.writtenBars == nil { store.writtenBars = [:] }
                store.writtenBars?[fingerprint] = bars
            } else {
                store.writtenBars?.removeValue(forKey: fingerprint)
            }
            var sixEight = store.sixEightFingerprints ?? []
            if meter == .sixEight { sixEight.insert(fingerprint) } else { sixEight.remove(fingerprint) }
            store.sixEightFingerprints = sixEight.isEmpty ? nil : sixEight
            store.passagesByFingerprint[fingerprint] = passages
            let directory = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(store).write(to: fileURL, options: .atomic)
        }
    }

    /// Validate the complete incoming document and musical bounds before any write.
    @discardableResult
    func importBridge(data: Data, fingerprint: String, midi: MIDIFile, audioDuration: Double) throws -> [CadenzaPassage] {
        try Self.validateFingerprint(fingerprint)
        let document: Bridge
        do { document = try JSONDecoder().decode(Bridge.self, from: data) }
        catch { throw MusicalError("Choose a valid Virtual Conductor cadenza settings export.") }
        guard document.schemaVersion == 1 else { throw MusicalError("This cadenza settings export uses an unsupported schema version.") }
        try Self.validateFingerprint(document.midiSHA256)
        guard document.midiSHA256 == fingerprint else { throw MusicalError("These cadenza settings belong to a different MIDI export.") }
        let compiled = try compileCadenzas(document.passages, midi: midi, audioDuration: audioDuration)
        let passages = compiled.map(\.passage)
        try save(passages, fingerprint: fingerprint, bars: midi.barMap)
        return passages
    }

    func exportBridge(_ passages: [CadenzaPassage], fingerprint: String, meter: ScoreMeter = .fourFour) throws -> Data {
        try Self.validateFingerprint(fingerprint)
        try Self.validatePassages(passages, meter: meter)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(Bridge(schemaVersion: 1, midiSHA256: fingerprint, passages: passages))
    }

    private func readStore() throws -> Store {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return Store() }
        let store: Store
        do { store = try JSONDecoder().decode(Store.self, from: Data(contentsOf: fileURL)) }
        catch { throw MusicalError("Saved cadenza settings could not be read: \(error.localizedDescription)") }
        guard store.schemaVersion == 1 else { throw MusicalError("Saved cadenza settings use an unsupported schema version.") }
        for (fingerprint, passages) in store.passagesByFingerprint {
            try Self.validateFingerprint(fingerprint)
            let meter: ScoreMeter = store.sixEightFingerprints?.contains(fingerprint) == true ? .sixEight : .fourFour
            try Self.validatePassages(passages, meter: meter, bars: store.writtenBars?[fingerprint])
        }
        return store
    }

    private static func validateFingerprint(_ fingerprint: String) throws {
        guard fingerprint.utf8.count == 64, fingerprint.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw MusicalError("Cadenza settings require a SHA-256 fingerprint of the exact MIDI export.")
        }
    }

    private static func validatePassages(_ passages: [CadenzaPassage], meter: ScoreMeter, bars: WrittenBarMap? = nil) throws {
        let firstMeasure = bars?.firstMeasure ?? (meter == .sixEight ? 0 : 1)
        func valid(_ measure: Int, _ beat: Double) -> Bool {
            let local = bars?.meter(at: measure) ?? meter
            return measure >= firstMeasure && beat >= 1 && beat < Double(1 + local.writtenBeatsPerBar)
        }
        let ordered = passages.sorted { ($0.startMeasure, $0.startBeat) < ($1.startMeasure, $1.startBeat) }
        for (index, passage) in ordered.enumerated() {
            guard valid(passage.startMeasure, passage.startBeat), valid(passage.returnMeasure, passage.returnBeat) else {
                throw MusicalError("Passage \(index + 1): choose valid written measures and beat positions.")
            }
            let start = (passage.startMeasure, passage.startBeat)
            guard start < (passage.returnMeasure, passage.returnBeat) else {
                throw MusicalError("Passage \(index + 1): return must be after the start.")
            }
            if index > 0 {
                let previous = ordered[index - 1]
                guard start > (previous.returnMeasure, previous.returnBeat) else {
                    throw MusicalError("Cadenza passages cannot overlap or share a return/start beat.")
                }
            }
        }
    }
}
