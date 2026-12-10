import Foundation

/// Only entries published in the version list are visible in the picker.
struct RehearsalVersion: Codable, Identifiable, Equatable {
    let id: UUID
    let name: String
    let midi: URL
    let wav: URL
    let musicXML: URL?

    var importedSolo: ImportedSolo?

    var directory: URL { midi.deletingLastPathComponent() }
    var settingsKey: String { "version-" + id.uuidString }
    var cadenzas: CadenzaSettings { CadenzaSettings(fileURL: directory.appendingPathComponent("passages.json")) }

    static func snapshot(name: String, midi: URL, wav: URL, musicXML: URL?, root: URL) throws -> Self {
        let id = UUID()
        let directory = root.appendingPathComponent(id.uuidString)
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        func copy(_ source: URL) throws -> URL {
            let target = directory.appendingPathComponent(source.lastPathComponent)
            try files.copyItem(at: source, to: target)
            return target
        }
        do {
            return try Self(id: id, name: name, midi: copy(midi), wav: copy(wav), musicXML: musicXML.map(copy))
        } catch {
            try? files.removeItem(at: directory)
            throw error
        }
    }
}

extension RehearsalVersion {
    var missingExports: [URL] {
        [midi, wav, musicXML].compactMap { $0 }.filter { !FileManager.default.fileExists(atPath: $0.path) }
    }

    func repairMissingExports(from folder: URL) throws -> [URL] {
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        var restored: [URL] = []
        do {
            for target in missingExports {
                let source = folder.appendingPathComponent(target.lastPathComponent)
                guard files.fileExists(atPath: source.path) else {
                    throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: source.path])
                }
                try files.copyItem(at: source, to: target)
                restored.append(target)
            }
            return restored
        } catch {
            for file in restored { try? files.removeItem(at: file) }
            throw error
        }
    }
}
