import Foundation
import ConductorCore
import ZIPFoundation

/// A validated master score paired with the MusicXML exported from the same snapshot.
struct SoloStaffScore {
    let parts: [ImportedSolo]
    private let source: URL
    private let masterPath: String
    private let reference: URL

    init(score: URL, reference: URL) throws {
        do {
            let archive = try Archive(url: score, accessMode: .read)
            let manifest = try Self.xml("META-INF/container.xml", in: archive)
            let roots = try manifest.nodes(forXPath: "//rootfile/@full-path").compactMap(\.stringValue)
                .filter { $0.hasSuffix(".mscx") && !$0.contains("/") }
            guard roots.count == 1, let path = roots.first else {
                throw MusicalError("Could not identify one master score in this MuseScore file.")
            }
            let master = try Self.xml(path, in: archive)
            self.source = score
            self.masterPath = path
            self.reference = reference
            self.parts = try Self.roster(master, reference: reference)
        } catch let error as MusicalError {
            throw error
        } catch {
            throw MusicalError("Could not prepare the solo staff. \(error.localizedDescription)")
        }
    }

    private static func roster(_ master: XMLDocument, reference: URL) throws -> [ImportedSolo] {
        guard let root = master.rootElement(), root.attribute(forName: "version")?.stringValue?.hasPrefix("4.") == true,
              let body = root.elements(forName: "Score").first else {
            throw MusicalError("Open and save this score in MuseScore Studio 4 before importing.")
        }
        let xml = try XMLDocument(data: Data(contentsOf: reference), options: .nodeLoadExternalEntitiesNever)
        let definitions = xml.rootElement()?.elements(forName: "part-list").first?.elements(forName: "score-part") ?? []
        let ids = definitions.compactMap { $0.attribute(forName: "id")?.stringValue }
        let referenceParts = xml.rootElement()?.elements(forName: "part") ?? []
        let instruments = body.elements(forName: "Part")
        guard definitions.count == instruments.count, ids.count == definitions.count,
              Set(ids).count == ids.count, !ids.contains(""), referenceParts.count == ids.count,
              referenceParts.compactMap({ $0.attribute(forName: "id")?.stringValue }) == ids else {
            throw MusicalError("Could not match the MuseScore parts to the exported reference.")
        }

        let staves = body.elements(forName: "Staff")
        var choices: [ImportedSolo] = []
        var offset = 0
        let invalidStaff = MusicalError("Could not identify the staff to mute in the master score.")
        for (index, part) in instruments.enumerated() {
            let declared = part.elements(forName: "Staff")
            for staff in declared {
                let number = String(offset + 1)
                guard offset < staves.count, staves[offset].attribute(forName: "id")?.stringValue == number,
                      (staff.attribute(forName: "id")?.stringValue ?? number) == number else { throw invalidStaff }
                offset += 1
            }
            guard declared.count == 1, let staff = declared.first else { continue }
            let names = [part.elements(forName: "trackName").first?.stringValue,
                         definitions[index].elements(forName: "part-name").first?.stringValue]
            let name = names.compactMap { $0 }.first { !$0.isEmpty } ?? "Part \(index + 1)"
            choices.append(ImportedSolo(name: name, number: index + 1, staff: offset, referenceID: ids[index],
                                        staffEID: staff.elements(forName: "eid").first?.stringValue,
                                        instrument: part.elements(forName: "Instrument").first?.attribute(forName: "id")?.stringValue ?? ""))
        }
        guard offset == staves.count else { throw invalidStaff }
        guard !choices.isEmpty else {
            throw MusicalError("Choose a score with a solo part written on one dedicated staff.")
        }
        return choices
    }

    private static func xml(_ path: String, in archive: Archive) throws -> XMLDocument {
        let matches = archive.filter { $0.path == path }
        guard matches.count == 1, let entry = matches.first, entry.type == .file else {
            throw MusicalError("Missing or duplicate score data in the MuseScore file.")
        }
        var data = Data()
        let checksum = try archive.extract(entry) { chunk in
            guard data.count + chunk.count <= 256 * 1024 * 1024 else {
                throw MusicalError("The master score is too large to import.")
            }
            data.append(chunk)
        }
        guard checksum == entry.checksum else { throw MusicalError("Damaged score data in the MuseScore file.") }
        return try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever, .nodePreserveWhitespace])
    }

    /// Suppress every attack, including grace notes and chord symbols, before
    /// the mixer starts. Replace only the master in a disposable archive.
    func writeMutedCopy(for solo: ImportedSolo, to destination: URL) throws {
        guard parts.contains(solo) else { throw MusicalError("Choose a solo staff from this score.") }
        do {
            try render(solo, to: destination)
        } catch let error as MusicalError {
            throw error
        } catch {
            throw MusicalError("Could not prepare the solo staff. \(error.localizedDescription)")
        }
    }

    private func render(_ solo: ImportedSolo, to destination: URL) throws {
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try FileManager.default.copyItem(at: source, to: temporary)
        let copy = try Archive(url: temporary, accessMode: .update)
        let document = try Self.xml(masterPath, in: copy)
        guard try Self.roster(document, reference: reference) == parts,
              let staff = try document.nodes(forXPath: "/museScore/Score/Staff[@id='\(solo.staff)']").first else {
            throw MusicalError("The score parts changed during preparation. Choose the saved score again.")
        }
        for case let event as XMLElement in try staff.nodes(forXPath: ".//Note | .//Harmony") {
            let flags = event.elements(forName: "play")
            if flags.isEmpty { event.addChild(XMLElement(name: "play", stringValue: "0")) }
            for flag in flags { flag.stringValue = "0" }
        }
        let data = document.xmlData(options: .nodeCompactEmptyElement)
        guard let entry = copy[masterPath] else { throw MusicalError("Missing master score.") }
        try copy.remove(entry)
        try copy.addEntry(with: masterPath, type: .file, uncompressedSize: Int64(data.count),
                          compressionMethod: .deflate) { position, count in
            data.subdata(in: Int(position)..<(Int(position) + count))
        }
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: temporary, to: destination)
    }
}
