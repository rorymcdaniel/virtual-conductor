import Foundation

public struct MusicXMLStaffID: Hashable, Codable, Sendable {
    public let partID: String
    public let staffNumber: Int

    public init(partID: String, staffNumber: Int) {
        self.partID = partID
        self.staffNumber = staffNumber
    }
}

public struct MusicXMLSoundingInterval: Equatable, Sendable {
    public let startQuarter: Double
    public let endQuarter: Double
}

public struct MusicXMLStaff: Equatable, Sendable {
    public let id: MusicXMLStaffID
    public let displayName: String
    public let soundingIntervals: [MusicXMLSoundingInterval]
    /// Concert pitches; -1 denotes a note unsuitable for monophonic following.
    public var notes: [MIDINote] = []
}

public struct MusicXMLMeasure: Equatable, Sendable {
    public let number: String
    public let startQuarter: Double
    public let endQuarter: Double
}

public enum MusicXMLUnsupportedCueReason: Equatable, Sendable {
    case unsupportedMeter
    case changingMeter
    case repeatsOrJumps
    case unestablishedPlayback(String)

    public var message: String {
        switch self {
        case .unsupportedMeter: "Unsupported time signature."
        case .changingMeter: "Time signatures must agree across parts and change at barlines."
        case .repeatsOrJumps: "Repeats and jumps are not supported for cues."
        case .unestablishedPlayback(let detail): "Cue playback mapping is not established: \(detail)"
        }
    }
}

public enum MusicXMLReadError: Error, Equatable, LocalizedError, Sendable {
    case malformed(String)
    case unsupportedCue(MusicXMLUnsupportedCueReason)

    public var errorDescription: String? {
        switch self {
        case .malformed(let detail): "Invalid MusicXML: \(detail)"
        case .unsupportedCue(let reason): reason.message
        }
    }
}

public struct MusicXMLScore: Sendable {
    public let barMap: WrittenBarMap
    let openingDirection: ConductingPattern?
    let openingMetronomePulse: ConductingPattern?
    public let caesuraQuarters: Set<Double>
    /// Additional MIDI attacks MuseScore may render for ornaments, in concert pitch.
    /// These ranges are for export validation, not entrances on the written beat grid.
    public let ornamentAttacks: [MIDINote]
    public let staves: [MusicXMLStaff]
    public let writtenTempoQuarters: Set<Double>
    public let cadenzaDirectionQuarters: Set<Double>
    public let tempoDirectionQuarters: Set<Double>
    public let measures: [MusicXMLMeasure]
    public var endQuarter: Double { measures.last?.endQuarter ?? 0 }

    /// Following compares written attacks before MIDI tick quantization.
    public func quarter(atWrittenMeasure measure: Int, beat: Double, includingEnd: Bool = false) -> Double? {
        barMap.cueQuarter(measure: measure, beat: beat, endQuarter: endQuarter, includingEnd: includingEnd)
    }

    public func writtenPosition(atQuarter quarter: Double) -> (measure: Int, beat: Double)? {
        guard quarter >= 0, quarter < endQuarter,
              let index = measures.lastIndex(where: { $0.startQuarter <= quarter }) else { return nil }
        let measure = barMap.firstMeasure + index
        return (measure, barMap.writtenBeat(offset: quarter - measures[index].startQuarter, measure: measure))
    }

    private var downbeatAttacks = Set<Double>()

    public init(data: Data) throws {
        try self.init(data: data, barlinesOnly: false)
    }

    /// A tie/ornament can defeat staff recognition without changing any barline.
    /// Prove the simpler map against the meter, final measure and every downbeat
    /// attack in both exports. Use the validated bars and their opening directions for rehearsal.
    public static func rehearsalTimeline(data: Data, midi: MIDIFile) throws -> MIDIFile {
        let notation = try MusicXMLScore(data: data, barlinesOnly: true)
        try notation.validateBarExtent(of: midi)
        let ticks = Double(midi.ppqn)
        let played = midi.tracks.flatMap(\.noteEvents).map { $0.startQuarter * ticks }.sorted()
        var index = 0
        var matched = Set<Double>()
        for bar in notation.measures {
            let boundary = bar.startQuarter * ticks
            while index < played.count && played[index] < boundary - 1.001 { index += 1 }
            if index < played.count && played[index] <= boundary + 1.001 { matched.insert(bar.startQuarter) }
        }
        guard !matched.isEmpty, matched == notation.downbeatAttacks else {
            throw MusicalError("MusicXML and MIDI attacks do not establish matching barlines.")
        }
        return midi.usingWrittenScore(notation)
    }

    public func validateBarExtent(of midi: MIDIFile) throws {
        let tolerance = 1.001 / Double(midi.ppqn)
        guard midi.barMap.meter == barMap.meter,
              midi.barMap.changes.count == barMap.changes.count,
              zip(midi.barMap.changes, barMap.changes).allSatisfy({ left, right in
                  left.meter == right.meter && abs(left.quarter - right.quarter) <= tolerance
              }) else {
            throw MusicalError("MusicXML and MIDI have different time signatures. Prepare matching exports again.")
        }
        if let opening = midi.renderedOpeningQuarters, abs(barMap.pickupQuarters - opening) > tolerance {
            throw MusicalError("MusicXML and MIDI have different opening measure lengths. Prepare matching exports again.")
        }
        // An articulated note-off can fall before the score's final barline.
        guard let finalMeasure = measures.last, midi.endQuarter <= endQuarter + tolerance,
              midi.endQuarter > finalMeasure.startQuarter + tolerance else {
            throw MusicalError("MusicXML and MIDI have different musical lengths. Prepare matching exports again.")
        }
    }

    private init(data: Data, barlinesOnly: Bool) throws {
        let document = MusicXMLDocument()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = document
        guard parser.parse(), let root = document.root else {
            throw MusicXMLReadError.malformed(parser.parserError?.localizedDescription ?? "Missing score.")
        }
        if root.name == "score-timewise" {
            throw MusicXMLReadError.unsupportedCue(.unestablishedPlayback("Use an uncompressed score-partwise export."))
        }
        guard root.name == "score-partwise" else {
            throw MusicXMLReadError.malformed("Expected a score-partwise document.")
        }
        try root.checkPlaybackStructure()
        let definitions = root.child("part-list")?.children.filter { $0.name == "score-part" } ?? []
        let definitionIDs = definitions.compactMap { $0.attributes["id"] }
        guard Set(definitionIDs).count == definitionIDs.count else {
            throw MusicXMLReadError.unsupportedCue(.unestablishedPlayback("Duplicate part IDs."))
        }
        var conductingDirections = Set<ConductingPattern>()
        var metronomePulses = Set<ConductingPattern>()
        var writtenTempos = Set<Double>()
        var cadenzaDirections = Set<Double>()
        var tempoDirections = Set<Double>()
        var parsedStaves: [MusicXMLStaff] = []
        var caesuras = Set<Double>()
        var ornaments: [MIDINote] = []
        // Allow up to an eighth note of displacement around an ordinary grace group.
        let graceAllowance = 0.5
        var parsedMeasures: [MusicXMLMeasure] = []
        var meters: [ScoreMeter] = []
        var partIDs: Set<String> = []
        for part in root.children where part.name == "part" {
            guard let id = part.attributes["id"], !id.isEmpty else { throw MusicXMLReadError.malformed("Missing part ID.") }
            guard partIDs.insert(id).inserted else {
                throw MusicXMLReadError.unsupportedCue(.unestablishedPlayback("Duplicate part IDs."))
            }
            let partName = definitions.first { $0.attributes["id"] == id }?.child("part-name")?.text ?? ""
            let name = partName.isEmpty ? id : partName
            var divisions: Double?
            var meter: ScoreMeter?
            var start = 0.0
            var intervals: [Int: [MusicXMLSoundingInterval]] = [:]
            var pitches: [Int: [Int: Int]] = [:]
            var transposition: [Int: Int] = [:]
            var staffNumbers = [1]
            var activeTies: [MusicXMLTieKey: Int] = [:]
            var graceTieStarts: [MusicXMLTieKey: Double] = [:]
            var pendingGraces: [GraceLocation: [Int]] = [:]
            var noteGraces: [Int: [Int: [Int]]] = [:]
            var graceOnsets: [Int: Set<Double>] = [:]
            var tremoloOnsets: [Int: Set<Double>] = [:]
            let partMeasures = part.children.filter { $0.name == "measure" }
            if !parsedStaves.isEmpty, partMeasures.count != parsedMeasures.count {
                throw MusicXMLReadError.unsupportedCue(.unestablishedPlayback("Parts have different measure counts."))
            }
            for (index, measure) in partMeasures.enumerated() {
                var declaredMeter: ScoreMeter?
                var cursor = 0.0
                var extent = 0.0
                var previousOnset: Double?
                for element in measure.children {
                    switch element.name {
                    case "attributes":
                        for transpose in element.children where transpose.name == "transpose" {
                            let staff = Int(transpose.attributes["number"] ?? "0") ?? 0
                            guard let chromatic = Int(transpose.child("chromatic")?.text ?? "0"),
                                  let octave = Int(transpose.child("octave-change")?.text ?? "0"),
                                  (-48...48).contains(chromatic), (-4...4).contains(octave) else {
                                throw MusicXMLReadError.malformed("Invalid transposition.")
                            }
                            transposition[staff] = chromatic + octave * 12
                        }
                        if let value = element.child("divisions") { divisions = try value.positiveNumber() }
                        for time in element.children where time.name == "time" {
                            let beats = time.children.filter { $0.name == "beats" }.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                            let beatTypes = time.children.filter { $0.name == "beat-type" }.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                            guard beats.count == 1, beatTypes.count == 1, time.child("senza-misura") == nil,
                                  let numerator = Int(beats[0]), let denominator = Int(beatTypes[0]),
                                  let current = ScoreMeter.matching(numerator, denominator),
                                  declaredMeter == nil || declaredMeter == current else {
                                throw MusicXMLReadError.unsupportedCue(index == 0 ? .unsupportedMeter : .changingMeter)
                            }
                            guard cursor == 0 || current == meter else { throw MusicXMLReadError.unsupportedCue(.changingMeter) }
                            meter = current
                            declaredMeter = current
                        }
                        if let count = element.child("staves") {
                            for staff in 1...(try count.positiveInteger()) where !staffNumbers.contains(staff) {
                                staffNumbers.append(staff)
                            }
                        }
                    case "direction", "sound":
                        let offset = Double(element.child("offset")?.text ?? "0") ?? 0
                        let q = start + cursor + offset / (divisions ?? 1)
                        let types = element.children.filter { $0.name == "direction-type" }.flatMap(\.children)
                        let sound = element.name == "sound" ? element : element.child("sound")
                        if sound?.attributes["tempo"] != nil || types.contains(where: { $0.name == "metronome" }) {
                            writtenTempos.insert(q)
                        }
                        let words = types.filter { $0.name == "words" }.map(\.text).joined(separator: " ").lowercased()
                        if index == 0, abs(q) < 1e-9 {
                            conductingDirections.formUnion(Self.conductingDirections(in: words))
                            metronomePulses.formUnion(types.compactMap(\.metronomePulse))
                        }
                        if let firstWord = words.split(whereSeparator: { !$0.isLetter }).first,
                           firstWord == "cadenza" || firstWord == "kadenz" {
                            cadenzaDirections.insert(q)
                        }
                        // MusicXML may encode a MuseScore tempo spanner as plain
                        // words, with or without a dashed line. Correlate these
                        // directions with the exported tempo events in MIDI.
                        let tempoWords = ["rall", "rit.", "ritard", "riten", "accel", "stringendo", "allarg", "calando",
                                          "morendo", "smorz", "rubato", "stretto", "tempo", "mosso", "ruhiger",
                                          "breit", "gemächlich", "schneller", "langsamer", "animando", "lentando"]
                        if tempoWords.contains(where: words.contains) { tempoDirections.insert(q) }
                    case "note", "forward", "backup":
                        if let grace = element.child("grace") {
                            guard element.child("duration") == nil, grace.attributes["make-time"] == nil else {
                                throw MusicXMLReadError.unsupportedCue(.unestablishedPlayback("A grace note adds playback time."))
                            }
                            // Grace attacks have no independent position on the written beat grid.
                            let staff = try element.child("staff")?.positiveInteger() ?? 1
                            let anchor = start + cursor
                            graceOnsets[staff, default: []].insert(anchor)
                            let pitch = element.concertPitch(transpose: transposition[staff] ?? transposition[0] ?? 0)
                            if (0...127).contains(pitch), element.child("cue") == nil {
                                let location = GraceLocation(staff: staff, voice: element.child("voice")?.text ?? "1", quarter: anchor)
                                pendingGraces[location, default: []].append(pitch)
                            }
                            ornaments.append(MIDINote(pitch: pitch, startQuarter: max(0, anchor - graceAllowance), endQuarter: anchor + graceAllowance))
                            if element.children.contains(where: { $0.name == "tie" && $0.attributes["type"] == "start" }) {
                                let key = MusicXMLTieKey(staff: staff,
                                                         voice: element.child("voice")?.text ?? "1", pitch: try element.pitchKey())
                                graceTieStarts[key] = start + cursor
                            }
                            continue
                        }
                        guard let divisions, let duration = element.child("duration") else {
                            throw MusicXMLReadError.malformed("Missing divisions or duration.")
                        }
                        let length = try duration.positiveNumber() / divisions
                        guard length.isFinite, length > 0 else { throw MusicXMLReadError.malformed("Invalid note length.") }
                        let staff = try element.child("staff")?.positiveInteger() ?? 1
                        if !staffNumbers.contains(staff) { staffNumbers.append(staff) }
                        let isChord = element.child("chord") != nil
                        let onset: Double
                        if isChord {
                            guard let previousOnset else { throw MusicXMLReadError.malformed("Chord has no preceding note.") }
                            onset = previousOnset
                        } else {
                            onset = cursor
                        }
                        if element.name == "note" {
                            if element.child("notations")?.child("articulations")?.child("caesura") != nil {
                                caesuras.insert(start + onset + length)
                            }
                            if barlinesOnly {
                                if abs(onset) < 1e-9, element.child("rest") == nil, element.child("cue") == nil,
                                   !element.children.contains(where: { $0.name == "tie" && $0.attributes["type"] == "stop" }) {
                                    downbeatAttacks.insert(start)
                                }
                            } else if element.child("rest") == nil, element.child("cue") == nil {
                                if element.child("notations")?.child("ornaments")?.child("tremolo")?.attributes["type"] == "single" {
                                    tremoloOnsets[staff, default: []].insert(start + onset)
                                }
                                let key = MusicXMLTieKey(staff: staff, voice: element.child("voice")?.text ?? "1", pitch: try element.pitchKey())
                                let ties = element.children.filter { $0.name == "tie" }.compactMap { $0.attributes["type"] }
                                let intervalIndex: Int
                                let fromGrace = graceTieStarts.removeValue(forKey: key) == start + onset
                                if ties.contains("stop") && !fromGrace {
                                    let contiguous = activeTies.filter { candidate, index in
                                        candidate.pitch == key.pitch
                                            && abs((intervals[candidate.staff]?[index].endQuarter ?? -.infinity) - (start + onset)) < 1e-9
                                    }
                                    let sameVoice = contiguous.filter { $0.key.voice == key.voice }
                                    let candidates = sameVoice.isEmpty ? contiguous.filter { $0.key.staff == key.staff } : sameVoice
                                    let origin: MusicXMLTieKey
                                    if candidates[key] != nil {
                                        origin = key
                                    } else if candidates.count == 1, let candidate = candidates.keys.first {
                                        origin = candidate
                                    } else if candidates.count > 1 {
                                        throw MusicXMLReadError.unsupportedCue(.unestablishedPlayback("Ambiguous cross-staff tie."))
                                    } else {
                                        throw MusicXMLReadError.malformed("Tie stop has no contiguous start.")
                                    }
                                    guard let existing = activeTies.removeValue(forKey: origin), let interval = intervals[origin.staff]?[existing] else {
                                        throw MusicXMLReadError.malformed("Tie stop has no start.")
                                    }
                                    if origin.staff == staff {
                                        intervalIndex = existing
                                        intervals[staff]?[existing] = MusicXMLSoundingInterval(startQuarter: interval.startQuarter, endQuarter: start + onset + length)
                                    } else {
                                        intervalIndex = intervals[staff, default: []].count
                                        intervals[staff, default: []].append(MusicXMLSoundingInterval(startQuarter: start + onset, endQuarter: start + onset + length))
                                    }
                                } else {
                                    intervalIndex = intervals[staff, default: []].count
                                    intervals[staff, default: []].append(MusicXMLSoundingInterval(startQuarter: start + onset, endQuarter: start + onset + length))
                                }
                                if ties.contains("start") {
                                    guard activeTies[key] == nil else {
                                        throw MusicXMLReadError.unsupportedCue(.unestablishedPlayback("Overlapping ties for the same staff, voice, and pitch."))
                                    }
                                    activeTies[key] = intervalIndex
                                }
                                let location = GraceLocation(staff: staff, voice: key.voice, quarter: start + onset)
                                if let graces = pendingGraces.removeValue(forKey: location),
                                   intervals[staff]?[intervalIndex].startQuarter == location.quarter {
                                    noteGraces[staff, default: [:]][intervalIndex] = graces
                                }
                                pitches[staff, default: [:]][intervalIndex] = element.concertPitch(transpose: transposition[staff] ?? transposition[0] ?? 0)
                            }
                            previousOnset = onset
                        } else {
                            previousOnset = nil
                        }
                        if !isChord { cursor += element.name == "backup" ? -length : length }
                        guard cursor >= -1e-9 else { throw MusicXMLReadError.malformed("Backup moves before the measure start.") }
                        extent = max(extent, cursor, onset + (element.name == "note" ? length : 0))
                    default: break
                    }
                }
                guard let meter else {
                    throw MusicXMLReadError.unsupportedCue(.unestablishedPlayback("Missing initial time signature."))
                }
                if parsedStaves.isEmpty { meters.append(meter) }
                else if meters[index] != meter { throw MusicXMLReadError.unsupportedCue(.changingMeter) }
                let full = meter.quartersPerBar
                let pickup = index == 0 && extent > 0 && extent < full - 1e-9
                // A final shortened bar can complete the partial opening bar.
                let openingLength = parsedMeasures.first?.endQuarter ?? full
                let completesPickup = index > 0 && index == partMeasures.count - 1 && openingLength < full
                    && abs(openingLength + extent - full) < 1e-9
                let length = pickup || completesPickup ? extent : full
                if extent > 0, abs(extent - length) > 1e-9 {
                    throw MusicXMLReadError.unsupportedCue(.unestablishedPlayback("Measure \(measure.attributes["number"] ?? "") does not span a full bar."))
                }
                let written = MusicXMLMeasure(number: measure.attributes["number"] ?? "", startQuarter: start, endQuarter: start + length)
                if parsedStaves.isEmpty {
                    parsedMeasures.append(written)
                } else if abs(parsedMeasures[index].endQuarter - written.endQuarter) > 1e-9
                            || (meter == .sixEight && parsedMeasures[index].number != written.number) {
                    throw MusicXMLReadError.unsupportedCue(.unestablishedPlayback("Parts have different measure boundaries or numbers."))
                }
                start += length
            }
            guard activeTies.isEmpty else {
                throw MusicXMLReadError.unsupportedCue(.unestablishedPlayback("A tie has no ending note."))
            }
            for staff in staffNumbers {
                let displayName = staffNumbers.count == 1 ? name : "\(name) (staff \(staff))"
                let sounding = intervals[staff] ?? []
                let notes = sounding.enumerated().map { index, interval in
                    MIDINote(pitch: pitches[staff]?[index] ?? -1, startQuarter: interval.startQuarter, endQuarter: interval.endQuarter,
                             gracePitches: noteGraces[staff]?[index])
                }.sorted { $0.startQuarter < $1.startQuarter }
                for note in notes {
                    if tremoloOnsets[staff]?.contains(note.startQuarter) == true {
                        // A single tremolo mark applies to every pitch of its chord.
                        ornaments.append(note)
                    } else if graceOnsets[staff]?.contains(note.startQuarter) == true {
                        ornaments.append(MIDINote(pitch: note.pitch, startQuarter: note.startQuarter,
                                                  endQuarter: min(note.endQuarter, note.startQuarter + graceAllowance)))
                    }
                }
                parsedStaves.append(MusicXMLStaff(id: MusicXMLStaffID(partID: id, staffNumber: staff), displayName: displayName, soundingIntervals: sounding, notes: notes))
            }
        }
        guard !parsedStaves.isEmpty, !parsedMeasures.isEmpty else {
            throw MusicXMLReadError.malformed("Missing parts or measures.")
        }
        let meter = meters[0]
        let first = parsedMeasures[0]
        let firstNumber: Int
        if meter == .sixEight || first.endQuarter < meter.quartersPerBar {
            // MuseScore uses X1 for an implicit opening counted as bar 1.
            let implicitFirst = first.number == "X1" && first.endQuarter < meter.quartersPerBar
            guard let number = implicitFirst ? 1 : Int(first.number), number >= 0, number < Int.max - parsedMeasures.count,
                  parsedMeasures.enumerated().dropFirst().allSatisfy({ Int($0.element.number) == number + $0.offset }) else {
                throw MusicXMLReadError.unsupportedCue(.unestablishedPlayback("Choose a score with consecutive written measure numbers."))
            }
            firstNumber = number
        } else { firstNumber = 1 }
        let pickup = first.endQuarter < meter.quartersPerBar ? first.endQuarter : 0
        let fractionalPickup = pickup.truncatingRemainder(dividingBy: meter.quartersPerWrittenBeat) != 0
        let changes = meters.indices.dropFirst().compactMap { index -> WrittenBarMap.Change? in
            guard meters[index] != meters[index - 1] else { return nil }
            return .init(measure: firstNumber + index, quarter: parsedMeasures[index].startQuarter, meter: meters[index])
        }
        barMap = WrittenBarMap(meter: meter, pickupQuarters: pickup, firstMeasure: firstNumber,
                               cueMeasureStarts: fractionalPickup ? parsedMeasures.map(\.startQuarter) : nil, changes: changes)
        openingDirection = conductingDirections.count == 1 ? conductingDirections.first : nil
        openingMetronomePulse = metronomePulses.count == 1 ? metronomePulses.first : nil
        staves = parsedStaves
        writtenTempoQuarters = writtenTempos
        cadenzaDirectionQuarters = cadenzaDirections
        tempoDirectionQuarters = tempoDirections
        caesuraQuarters = caesuras
        ornamentAttacks = ornaments
        measures = parsedMeasures
    }
    private static func conductingDirections(in text: String) -> [ConductingPattern] {
        // Keep a meter like “in 6/8” intact. Styled MusicXML words have already
        // been joined, so “Allegro in six” can be read across text runs.
        let punctuation = CharacterSet(charactersIn: "(),;.[]:—–")
        return text.components(separatedBy: punctuation).compactMap { phrase in
            let words = phrase.split(whereSeparator: { $0.isWhitespace })
            guard words.count >= 2, words.dropLast().last == "in",
                  !words.contains("not"), !words.contains("non") else { return nil }
            switch words.last {
            case "2", "two", "due": return .two
            case "6", "six", "sei": return .six
            default: return nil
            }
        }
    }

}

private struct GraceLocation: Hashable {
    let staff: Int
    let voice: String
    let quarter: Double
}

private struct MusicXMLTieKey: Hashable {
    let staff: Int
    let voice: String
    let pitch: String
}

private final class MusicXMLNode {
    let name: String
    let attributes: [String: String]
    var text = ""
    var children: [MusicXMLNode] = []

    init(name: String, attributes: [String: String]) {
        self.name = name
        self.attributes = attributes
    }

    var metronomePulse: ConductingPattern? {
        guard name == "metronome", child("per-minute") != nil,
              children.filter({ $0.name == "beat-unit" }).count == 1 else { return nil }
        let dots = children.filter { $0.name == "beat-unit-dot" }.count
        switch (child("beat-unit")?.text, dots) {
        case ("eighth", 0): return .six
        case ("quarter", 1): return .two
        default: return nil
        }
    }

    func child(_ name: String) -> MusicXMLNode? { children.first { $0.name == name } }

    func checkPlaybackStructure() throws {
        let repeatElements = ["repeat", "ending", "segno", "coda", "measure-repeat", "beat-repeat"]
        let jumpAttributes = ["dacapo", "dalsegno", "tocoda", "fine", "segno", "coda", "forward-repeat"]
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let jumpDirective = #"^(?:(?:d\.?\s*[cs]\.?|da\s+capo|dal\s+segno)(?:\s+al\s+(?:fine|coda))?|to\s+coda|fine)\.?$"#
        if repeatElements.contains(name)
            || (name == "sound" && jumpAttributes.contains { attributes[$0] != nil })
            || (name == "words" && words.range(of: jumpDirective, options: .regularExpression) != nil) {
            throw MusicXMLReadError.unsupportedCue(.repeatsOrJumps)
        }
        if (name == "measure" && attributes["non-controlling"] == "yes")
            || (name == "note" && ["attack", "release"].contains { attributes[$0] != nil && Double(attributes[$0]!) != 0 })
            || (name == "tremolo" && ["start", "stop"].contains(attributes["type"] ?? "")) {
            throw MusicXMLReadError.unsupportedCue(.unestablishedPlayback("Unsupported timing in \(name)."))
        }
        for child in children { try child.checkPlaybackStructure() }
    }

    func pitchKey() throws -> String {
        if let pitch = child("pitch"), let step = pitch.child("step")?.text,
           ["A", "B", "C", "D", "E", "F", "G"].contains(step),
           let octaveText = pitch.child("octave")?.text, let octave = Int(octaveText),
           let alter = Double(pitch.child("alter")?.text ?? "0"), alter.isFinite {
            return "\(step)|\(octave)|\(alter)"
        }
        if let unpitched = child("unpitched") {
            return "\(child("instrument")?.attributes["id"] ?? "")|\(unpitched.child("display-step")?.text ?? "")|\(unpitched.child("display-octave")?.text ?? "")"
        }
        throw MusicXMLReadError.malformed("Note has no pitch or rest.")
    }

    func concertPitch(transpose: Int) -> Int {
        guard let pitch = child("pitch"), let step = pitch.child("step")?.text,
              let semitone = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11][step],
              let octave = Int(pitch.child("octave")?.text ?? ""), (-1...9).contains(octave),
              let alter = Double(pitch.child("alter")?.text ?? "0"), alter.isFinite,
              abs(alter) <= 12, alter.rounded() == alter else { return -1 }
        let value = (octave + 1) * 12 + semitone + Int(alter) + transpose
        return (0...127).contains(value) ? value : -1
    }


    func positiveNumber() throws -> Double {
        guard let number = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)), number.isFinite, number > 0 else {
            throw MusicXMLReadError.malformed("Invalid \(name).")
        }
        return number
    }

    func positiveInteger() throws -> Int {
        guard let number = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)), number > 0 else {
            throw MusicXMLReadError.malformed("Invalid \(name).")
        }
        return number
    }
}

private final class MusicXMLDocument: NSObject, XMLParserDelegate {
    var root: MusicXMLNode?
    private var stack: [MusicXMLNode] = []

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String]) {
        let node = MusicXMLNode(name: elementName, attributes: attributeDict)
        if let parent = stack.last { parent.children.append(node) } else { root = node }
        stack.append(node)
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { stack.last?.text += string }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        stack.removeLast()
    }
}
