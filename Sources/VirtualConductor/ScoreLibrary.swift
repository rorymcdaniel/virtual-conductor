import Foundation

struct ScorePiece: Codable, Identifiable, Equatable {
    var id = UUID()
    var composer = ""
    var title = ""
    var movement = ""
    var versionIDs: [UUID] = []
    var lastVersionID: UUID?
    var cover = 0

    var displayName: String { [composer, title, movement].filter { !$0.isEmpty }.joined(separator: " · ") }
    var isNamed: Bool { !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    func matches(_ query: String) -> Bool {
        query.split(whereSeparator: \.isWhitespace).allSatisfy { displayName.localizedStandardContains(String($0)) }
    }
}

/// Piece membership and published versions change together. The old flat list
/// is read on first use so existing snapshots keep their identities and paths.
struct ScoreLibrary: Codable {
    var pieces: [ScorePiece] = []
    var setlists: [Setlist] = []
    var versions: [RehearsalVersion] = []

    func piece(for version: RehearsalVersion?) -> ScorePiece? {
        guard let version else { return nil }
        return pieces.first { $0.versionIDs.contains(version.id) }
    }

    func versions(in piece: ScorePiece?) -> [RehearsalVersion] {
        if let piece { return versions.filter { piece.versionIDs.contains($0.id) } }
        let filed = Set(pieces.flatMap(\.versionIDs))
        return versions.filter { !filed.contains($0.id) }
    }

    func preferredVersion(in piece: ScorePiece) -> RehearsalVersion? {
        let members = versions(in: piece)
        return members.first { $0.id == piece.lastVersionID } ?? members.first
    }

    mutating func file(_ members: [UUID], under draft: ScorePiece, preferred: UUID?) {
        let index = pieces.firstIndex { $0.id == draft.id }
        var piece = index.map { pieces[$0] } ?? draft
        if index == nil { piece.cover = pieces.count % 3 }
        for id in members where !piece.versionIDs.contains(id) { piece.versionIDs.append(id) }
        if let preferred, piece.versionIDs.contains(preferred) { piece.lastVersionID = preferred }
        if let index { pieces[index] = piece } else { pieces.append(piece) }
    }
}

extension ScorePiece {
    static func suggested(for xml: URL?, fallback midi: URL?) -> Self {
        let reader = ScoreHeader()
        if let xml, let stream = InputStream(url: xml) {
            let parser = XMLParser(stream: stream)
            parser.delegate = reader
            parser.shouldResolveExternalEntities = false
            _ = parser.parse()
        }
        var piece = reader.piece
        if piece.title.isEmpty { piece.title = midi?.deletingPathExtension().lastPathComponent ?? "" }
        return piece
    }
}

/// Read only the MusicXML header, even for a full orchestral score.
private final class ScoreHeader: NSObject, XMLParserDelegate {
    var piece = ScorePiece()
    private var field: String?
    private var value = ""

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        if name == "part-list" || name == "part" { parser.abortParsing(); return }
        if ["work-title", "movement-title"].contains(name) || (name == "creator" && attributes["type"] == "composer") {
            field = name
            value = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if field != nil { value += string }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        guard name == field else { return }
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "work-title": piece.title = text
        case "movement-title": piece.movement = text
        default: piece.composer = text
        }
        field = nil
    }
}

struct Setlist: Identifiable, Codable, Equatable {
    struct Entry: Identifiable, Codable, Equatable {
        var id = UUID()
        let pieceID: UUID
    }

    var id = UUID()
    var name: String
    var entries: [Entry] = []
}

extension ScoreLibrary {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        pieces = try values.decode([ScorePiece].self, forKey: .pieces)
        versions = try values.decode([RehearsalVersion].self, forKey: .versions)
        setlists = try values.decodeIfPresent([Setlist].self, forKey: .setlists) ?? []
    }

    func piece(for entry: Setlist.Entry) -> ScorePiece? {
        pieces.first { $0.id == entry.pieceID }
    }
}
