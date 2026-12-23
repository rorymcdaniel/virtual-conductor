import Foundation
import ConductorCore

enum ScoreProcess {
    static let museScore = URL(fileURLWithPath: "/Applications/MuseScore 4.app/Contents/MacOS/mscore")

    static func run(_ executable: URL, _ arguments: [String], log: URL) async throws {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let errors = try FileHandle(forWritingTo: log)
        defer { try? errors.close() }
        process.standardOutput = errors
        process.standardError = errors
        try Task.checkCancellation()
        try process.run()
        do {
            let deadline = ContinuousClock.now + .seconds(180)
            while process.isRunning {
                guard ContinuousClock.now < deadline else { throw MusicalError("MuseScore preparation timed out.") }
                try await Task.sleep(for: .milliseconds(100))
            }
        } catch {
            if process.isRunning { process.terminate(); process.waitUntilExit() }
            throw error
        }
        guard process.terminationStatus == 0 else {
            let detail = executable == museScore ? "MuseScore could not export the score."
                : (try? String(contentsOf: log, encoding: .utf8)) ?? "Could not prepare the score."
            throw MusicalError(detail.trimmingCharacters(in: .whitespacesAndNewlines) + " Check the saved score and try again.")
        }
    }
}

struct ImportedSolo: Codable, Hashable, Identifiable {
    let name: String
    let number: Int
    let staff: Int
    let referenceID: String
    let staffEID: String?
    let instrument: String
    var id: Int { staff }
    var reference: MusicXMLStaffID { MusicXMLStaffID(partID: referenceID, staffNumber: 1) }
}

enum ScoreImportDestination {
    case piece(ScorePiece)
    case revision(of: RehearsalVersion, samePart: Bool)
}

extension ImportedSolo {
    /// Staff EIDs survive renaming and reordering in Studio. A different EID
    /// may be a replacement player, even when the two labels are identical.
    static func previous(in parts: [Self], saved: Self?, uniquePreviousName: String?) -> Self? {
        let matches: [Self]
        if let id = saved?.staffEID, !id.isEmpty {
            matches = parts.filter { $0.staffEID == id }
        } else if let name = uniquePreviousName {
            matches = parts.filter { $0.name == name && (saved == nil || $0.instrument == saved?.instrument) }
        } else { return nil }
        return matches.count == 1 ? matches.first : nil
    }
}

/// One immutable input snapshot owns the roster and all three exports until
/// the library copies them into a published revision.
final class MuseScoreImport {
    private let score: SoloStaffScore
    var parts: [ImportedSolo] { score.parts }
    let piece: ScorePiece
    let files: RehearsalFiles
    private let directory: URL

    private init(directory: URL, files: RehearsalFiles, score: SoloStaffScore, piece: ScorePiece) {
        self.directory = directory
        self.files = files
        self.score = score
        self.piece = piece
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    static func open(_ source: URL) async throws -> MuseScoreImport {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            let files = RehearsalFiles(score: directory.appendingPathComponent("score.mscz"),
                                       midi: directory.appendingPathComponent("score.mid"),
                                       wav: directory.appendingPathComponent("accompaniment.wav"),
                                       musicXML: directory.appendingPathComponent("score.musicxml"))
            try FileManager.default.copyItem(at: source.resolvingSymlinksInPath(), to: files.score)
            try await export(files.score, to: files.musicXML)
            let score = try SoloStaffScore(score: files.score, reference: files.musicXML)
            return MuseScoreImport(directory: directory, files: files, score: score,
                                   piece: .suggested(for: files.musicXML, fallback: source))
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    func render(_ solo: ImportedSolo) async throws {
        let working = directory.appendingPathComponent("muted.mscz")
        try Task.checkCancellation()
        try score.writeMutedCopy(for: solo, to: working)
        try await Self.export(files.score, to: files.midi)
        try await Self.export(working, to: files.wav)
    }

    private static func export(_ score: URL, to output: URL) async throws {
        guard FileManager.default.isExecutableFile(atPath: ScoreProcess.museScore.path) else {
            throw MusicalError("Install MuseScore Studio 4 in Applications to prepare this score.")
        }
        if FileManager.default.fileExists(atPath: output.path) { try FileManager.default.removeItem(at: output) }
        try await ScoreProcess.run(ScoreProcess.museScore, [score.path, "-o", output.path],
                                   log: output.appendingPathExtension("log"))
        guard FileManager.default.fileExists(atPath: output.path) else {
            throw MusicalError("MuseScore did not produce the requested " + output.pathExtension.uppercased() + " export.")
        }
    }
}
