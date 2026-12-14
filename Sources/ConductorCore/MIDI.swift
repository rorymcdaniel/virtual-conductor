import Foundation

public struct MusicalError: Error, LocalizedError, Equatable, Codable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public struct MIDINote: Equatable, Codable, Sendable {
    public let pitch: Int
    public let startQuarter: Double
    public let endQuarter: Double
    /// Optional written ornament leading into this attack, in concert pitch.
    /// MIDI-only notes and older diagnostic recordings have no grace metadata.
    public let gracePitches: [Int]?
    public init(pitch: Int, startQuarter: Double, endQuarter: Double, gracePitches: [Int]? = nil) {
        self.gracePitches = gracePitches
        self.pitch = pitch; self.startQuarter = startQuarter; self.endQuarter = endQuarter
    }
}

public struct MIDITrack: Equatable, Codable, Sendable {
    public let name: String
    public let notes: Int
    public let noteEvents: [MIDINote]
}

public struct TempoSegment: Equatable, Codable, Sendable {
    public let quarter: Double
    public let seconds: Double
    public let secondsPerQuarter: Double
}

/// A standard format 0/1 MIDI file with a musical timeline.
public struct MIDIFile: Codable, Sendable {
    public let ppqn: Int
    public let tracks: [MIDITrack]
    public let segments: [TempoSegment]
    public let endQuarter: Double
    public var duration: Double { seconds(atQuarter: endQuarter) }
    public var openingBPM: Double { 60 / segments[0].secondsPerQuarter }
    // Older saved timelines predate explicit meter and were always in 4/4.
    public private(set) var renderedOpeningQuarters: Double?
    private var writtenBars: WrittenBarMap?
    public var barMap: WrittenBarMap { writtenBars ?? WrittenBarMap(meter: .fourFour) }
    // Capture the source opening once. Practice edits can replace the tempo timeline.
    private var sourceOpeningBPM: Double?
    private var sectionTempos: [Double: Double]?
    private static let conductingCrossover = 40.0...50.0
    private var openingDottedQuarterBPM: Double? { sourceOpeningBPM.map { $0 / 1.5 } }
    private var notatedOpeningPattern: ConductingPattern?
    public var usesDefaultConductingPattern: Bool {
        barMap.meter == .sixEight && notatedOpeningPattern == nil && sourceOpeningBPM == nil
    }
    public var openingConductingPattern: ConductingPattern {
        guard barMap.meter == .sixEight else { return defaultPattern(for: barMap.meter, at: 0) }
        if let notatedOpeningPattern { return notatedOpeningPattern }
        guard let openingDottedQuarterBPM else { return .two }
        return openingDottedQuarterBPM < Self.conductingCrossover.lowerBound ? .six : .two
    }

    func defaultPattern(for meter: ScoreMeter, at quarter: Double) -> ConductingPattern {
        let bpm = sectionTempos?[quarter] ?? tempo(atQuarter: quarter)
        switch meter {
        case .threeFour where bpm >= 180: return .oneBar
        case .threeEight where bpm < 60: return .threeEighths
        case .sixEight where bpm < 60: return .six
        default: return meter.patterns[0]
        }
    }

    public var measureRange: ClosedRange<Int> {
        playbackBars.firstMeasure...playbackBars.measure(atQuarter: endQuarter.nextDown)
    }
    public var measures: Int { measureRange.count }

    public func usingWrittenBars(_ bars: WrittenBarMap) -> MIDIFile {
        var mapped = self
        mapped.writtenBars = bars
        return mapped
    }

    public func usingWrittenScore(_ score: MusicXMLScore) -> MIDIFile {
        var mapped = usingWrittenBars(score.barMap)
        mapped.notatedOpeningPattern = score.openingDirection
        if mapped.notatedOpeningPattern == nil, let openingDottedQuarterBPM,
           Self.conductingCrossover.contains(openingDottedQuarterBPM) {
            mapped.notatedOpeningPattern = score.openingMetronomePulse
        }
        return mapped
    }

    public init(data: Data) throws {
        var reader = MIDIReader(bytes: Array(data))
        guard try reader.tag() == "MThd" else { throw MusicalError("Choose a standard MIDI file.") }
        let headerLength = try reader.integer(4)
        guard headerLength >= 6 else { throw MusicalError("Invalid MIDI header.") }
        let format = try reader.integer(2), trackCount = try reader.integer(2), division = try reader.integer(2)
        guard format <= 1, division > 0, division & 0x8000 == 0 else {
            throw MusicalError("This prototype needs a format 0 or 1 MIDI file with musical beat timing.")
        }
        ppqn = division
        try reader.seek(8 + headerLength)
        var parsedTracks: [MIDITrack] = []
        // Assignment order preserves the browser's last tempo at a shared tick.
        var tempos: [Int: Int] = [:]
        var lastTick = 0
        var meters: [Int: MIDIMeter] = [:]
        for _ in 0..<trackCount {
            guard try reader.tag() == "MTrk" else { throw MusicalError("Invalid MIDI track.") }
            let length = try reader.integer(4)
            try reader.require(length)
            let end = reader.position + length
            reader.limit = end
            var tick = 0, running = 0, name = ""
            var events: [MIDINote] = []
            var active: [Int: Int] = [:]
            func finish(_ key: Int) {
                guard let index = active.removeValue(forKey: key) else { return }
                let note = events[index]
                events[index] = MIDINote(pitch: note.pitch, startQuarter: note.startQuarter, endQuarter: Double(tick) / Double(division))
            }
            while reader.position < end {
                let delta = try reader.vlq()
                let (nextTick, overflow) = tick.addingReportingOverflow(delta)
                guard !overflow else { throw MusicalError("Invalid MIDI event length.") }
                tick = nextTick
                var status = try reader.byte()
                if status < 128 {
                    guard running != 0 else { throw MusicalError("Invalid MIDI running status.") }
                    reader.position -= 1
                    status = running
                }
                if status == 255 {
                    let type = try reader.byte(), count = try reader.vlq()
                    let payload = Array(try reader.payload(count, message: "Incomplete MIDI metadata."))
                    switch type {
                    case 81:
                        guard count == 3 else { throw MusicalError("Invalid MIDI tempo.") }
                        let us = Int(payload[0]) * 65536 + Int(payload[1]) * 256 + Int(payload[2])
                        guard us > 0 else { throw MusicalError("MIDI tempo must be positive.") }
                        tempos[tick] = us
                    case 88:
                        guard count >= 2 else { throw MusicalError("Invalid MIDI meter.") }
                        let meter = MIDIMeter(numerator: Int(payload[0]), denominatorPower: Int(payload[1]))
                        if let existing = meters[tick], existing != meter {
                            throw MusicalError("Different simultaneous time signatures are unsupported.")
                        }
                        meters[tick] = meter
                    case 3: name = String(decoding: payload, as: UTF8.self)
                    default: break
                    }
                    if type == 47 { break }
                } else if status == 240 || status == 247 {
                    let count = try reader.vlq()
                    _ = try reader.payload(count, message: "Incomplete MIDI data.")
                    running = 0
                } else if status >= 128 && status < 240 {
                    running = status
                    let a = try reader.byte()
                    let kind = status >> 4
                    let b = (kind == 12 || kind == 13) ? 0 : try reader.byte()
                    guard a <= 127, b <= 127 else { throw MusicalError("Invalid MIDI channel event.") }
                    let key = (status & 15) * 128 + a
                    if kind == 9 && b > 0 {
                        finish(key)
                        active[key] = events.count
                        let quarter = Double(tick) / Double(division)
                        events.append(MIDINote(pitch: a, startQuarter: quarter, endQuarter: quarter))
                    } else if kind == 8 || (kind == 9 && b == 0) { finish(key) }
                } else { throw MusicalError("Unsupported MIDI event.") }
            }
            for key in Array(active.keys) { finish(key) }
            lastTick = max(lastTick, tick)
            parsedTracks.append(MIDITrack(name: name, notes: events.count, noteEvents: events))
            reader.limit = reader.bytes.count
            try reader.seek(end)
        }
        guard lastTick > 0 else { throw MusicalError("The MIDI file has no musical duration.") }
        let initial = meters[0] ?? .commonTime
        let events = meters.sorted { $0.key < $1.key }
        var opening = initial.scoreMeter
        // MuseScore can encode the pickup as a short, otherwise unsupported signature.
        if opening == nil, let next = events.first(where: { $0.value != initial }),
           let full = next.value.scoreMeter, initial.quarters > 0, initial.quarters < full.quartersPerBar,
           abs(initial.quarters * Double(division) - Double(next.key)) <= 0.5 {
            renderedOpeningQuarters = Double(next.key) / Double(division)
            opening = full
        }
        guard let opening else { throw MusicalError("Unsupported opening time signature.") }
        let pickup = renderedOpeningQuarters ?? 0
        var current = opening
        var anchor = pickup
        var measure = 1
        var changes: [WrittenBarMap.Change] = []
        for (tick, signature) in events {
            let quarter = Double(tick) / Double(division)
            guard quarter >= pickup else { continue }
            guard let meter = signature.scoreMeter else { throw MusicalError("Unsupported time signature.") }
            guard meter != current else { continue }
            let bars = ((quarter - anchor) / current.quartersPerBar).rounded()
            guard bars > 0, abs(anchor + bars * current.quartersPerBar - quarter) <= 0.5 / Double(division) else {
                throw MusicalError("A time signature changes inside a measure.")
            }
            measure += Int(bars)
            changes.append(.init(measure: measure, quarter: quarter, meter: meter))
            current = meter
            anchor = quarter
        }
        writtenBars = WrittenBarMap(meter: opening, pickupQuarters: pickup, firstMeasure: pickup > 0 ? 0 : 1, changes: changes)
        sourceOpeningBPM = tempos[0].map { 60_000_000 / Double($0) }
        if tempos[0] == nil { tempos[0] = 500_000 }
        tracks = parsedTracks
        var previousTick = 0, previousUS = 500_000
        var elapsed = 0.0
        var timeline: [TempoSegment] = []
        for tick in tempos.keys.sorted() {
            let us = tempos[tick]!
            elapsed += Double(tick - previousTick) / Double(division) * Double(previousUS) / 1e6
            timeline.append(TempoSegment(quarter: Double(tick) / Double(division), seconds: elapsed, secondsPerQuarter: Double(us) / 1e6))
            previousTick = tick; previousUS = us
        }
        segments = timeline
        let raw = Double(lastTick) / Double(division), nearest = raw.rounded()
        endQuarter = abs(raw - nearest) <= 1.001 / Double(division) ? nearest : raw
        sectionTempos = [:]
        for quarter in [0] + changes.map(\.quarter) {
            let bpm = tempo(atQuarter: quarter)
            sectionTempos?[quarter] = bpm
        }
        // A one-tick file may round to zero in the reference; reject it here
        // because a nonpositive score cannot produce a conducting position.
        guard endQuarter > 0 else { throw MusicalError("The MIDI file has no musical duration.") }
    }

    private func segmentIndex(at value: Double, key: KeyPath<TempoSegment, Double>) -> Int {
        var low = 0, high = segments.count
        while low + 1 < high {
            let middle = (low + high) / 2
            if segments[middle][keyPath: key] <= value { low = middle } else { high = middle }
        }
        return low
    }
    private func segment(at value: Double, key: KeyPath<TempoSegment, Double>) -> TempoSegment {
        segments[segmentIndex(at: value, key: key)]
    }
    public func seconds(atQuarter quarter: Double) -> Double {
        let s = segment(at: quarter, key: \.quarter)
        return s.seconds + (quarter - s.quarter) * s.secondsPerQuarter
    }
    public func quarter(atSeconds seconds: Double) -> Double {
        let index = segmentIndex(at: seconds, key: \.seconds)
        let s = segments[index]
        let extrapolated = s.quarter + (seconds - s.seconds) / s.secondsPerQuarter
        // The next attack can be delayed by a rendered caesura. Hold the
        // conducting position on its approach until that attack's source time.
        guard index + 1 < segments.count else { return extrapolated }
        return min(extrapolated, segments[index + 1].quarter.nextDown)
    }
    public func tempo(atQuarter quarter: Double) -> Double { 60 / segment(at: quarter, key: \.quarter).secondsPerQuarter }
    public func tempo(atSeconds seconds: Double) -> Double { 60 / segment(at: seconds, key: \.seconds).secondsPerQuarter }
}

private struct MIDIMeter: Equatable {
    let numerator: Int
    let denominatorPower: Int
    static let commonTime = MIDIMeter(numerator: 4, denominatorPower: 2)
    var quarters: Double { Double(numerator) * 4 / pow(2, Double(denominatorPower)) }
    var scoreMeter: ScoreMeter? {
        guard denominatorPower <= 3 else { return nil }
        return ScoreMeter.matching(numerator, 1 << denominatorPower)
    }
}

private struct MIDIReader {
    let bytes: [UInt8]
    var position = 0
    var limit: Int
    init(bytes: [UInt8]) { self.bytes = bytes; limit = bytes.count }
    func require(_ count: Int, message: String = "Incomplete MIDI file.") throws {
        guard count >= 0, position <= limit, count <= limit - position else { throw MusicalError(message) }
    }
    mutating func seek(_ offset: Int) throws {
        guard offset >= 0, offset <= limit else { throw MusicalError("Incomplete MIDI file.") }
        position = offset
    }
    mutating func integer(_ count: Int) throws -> Int {
        try require(count)
        var value = 0
        for _ in 0..<count { value = value * 256 + Int(bytes[position]); position += 1 }
        return value
    }
    mutating func tag() throws -> String { String(decoding: try payload(4, message: "Incomplete MIDI file."), as: UTF8.self) }
    mutating func byte() throws -> Int {
        try require(1, message: "Incomplete MIDI event.")
        defer { position += 1 }
        return Int(bytes[position])
    }
    mutating func payload(_ count: Int, message: String) throws -> ArraySlice<UInt8> {
        try require(count, message: message)
        defer { position += count }
        return bytes[position..<(position + count)]
    }
    mutating func vlq() throws -> Int {
        var value = 0
        for _ in 0..<4 {
            let b = try byte(); value = value * 128 + (b & 127)
            if b & 128 == 0 { return value }
        }
        throw MusicalError("Invalid MIDI event length.")
    }
}

/// Merge local quarter-note BPM markings into the exported tempo events.
public extension MIDIFile {
    /// MuseScore encodes a caesura as one inserted 4/4 bar with its own
    /// tempo. Remove those playback beats while retaining absolute WAV times.
    func mappingCaesuras(at writtenEnds: Set<Double>) -> MIDIFile? {
        guard !writtenEnds.isEmpty else { return nil }
        let tempoTicks = Set(segments.map(\.quarter))
        let attacks = tracks.flatMap(\.noteEvents).map(\.startQuarter)
        var pauses: [Range<Double>] = []
        for q in writtenEnds.sorted() {
            let start = (q * Double(ppqn)).rounded() / Double(ppqn) + Double(pauses.count * 4)
            let gap = start..<(start + 4)
            if start > 0, tempoTicks.contains(start), tempoTicks.contains(gap.upperBound),
               !attacks.contains(where: gap.contains) {
                pauses.append(gap)
            }
        }
        guard !pauses.isEmpty else { return nil }
        func written(_ q: Double) -> Double {
            q - pauses.reduce(0) { $0 + max(0, min(4, q - $1.lowerBound)) }
        }
        let timeline = segments.compactMap { segment -> TempoSegment? in
            guard !pauses.contains(where: { $0.contains(segment.quarter) }) else { return nil }
            return TempoSegment(quarter: written(segment.quarter), seconds: segment.seconds, secondsPerQuarter: segment.secondsPerQuarter)
        }
        let mapped = tracks.map { track in
            MIDITrack(name: track.name, notes: track.notes, noteEvents: track.noteEvents.map {
                MIDINote(pitch: $0.pitch, startQuarter: written($0.startQuarter), endQuarter: written($0.endQuarter))
            })
        }
        return MIDIFile(source: self, timeline: timeline, tracks: mapped, end: written(endQuarter))
    }

    func practiceTempoBoundaries(score: MusicXMLScore?) -> Set<Double> {
        let exported = Set(segments.map(\.quarter))
        guard let score else { return exported }
        func tick(_ q: Double) -> Double { (q * Double(ppqn)).rounded() / Double(ppqn) }
        let explicit = score.writtenTempoQuarters.map(tick).filter { $0 >= 0 && $0 < endQuarter }
        let directions = exported.intersection(score.tempoDirectionQuarters.map(tick))
        let written = directions.union(explicit)
        return written.isEmpty ? exported : written.union([0])
    }

    /// When one score marking is deleted, its next surviving ramp step can
    /// still take over from a preceding practice marking.
    func remainingTempoBoundaries(_ boundaries: Set<Double>, deleted: Set<Double>) -> Set<Double> {
        var remaining = boundaries.subtracting(deleted)
        guard !boundaries.isDisjoint(with: deleted) else { return remaining }
        var needsNextStep = false
        var preceding: Double?
        for q in boundaries.union(segments.map(\.quarter)).sorted() {
            let recorded = tempo(atQuarter: q)
            if boundaries.contains(q) {
                needsNextStep = deleted.contains(q)
            } else if needsNextStep && recorded != preceding && !deleted.contains(q) {
                remaining.insert(q)
                needsNextStep = false
            }
            preceding = recorded
        }
        return remaining
    }

    func applyingTempoMarks(_ marks: [PracticeTempoMark], boundaries: Set<Double>, deleted: Set<Double> = [],
                            speedPercent: Int = 100) throws -> MIDIFile {
        guard (50...150).contains(speedPercent) else { throw MusicalError("Choose a practice speed from 50% to 150%.") }
        if speedPercent != 100 {
            // Scale the completed map, including rendered pauses. The WAV and
            // written positions remain on the original transport timeline.
            let base = try applyingTempoMarks(marks, boundaries: boundaries, deleted: deleted)
            let rate = Double(speedPercent) / 100
            let scaled = base.segments.map {
                TempoSegment(quarter: $0.quarter, seconds: $0.seconds / rate, secondsPerQuarter: $0.secondsPerQuarter / rate)
            }
            return MIDIFile(source: base, timeline: scaled)
        }
        guard !marks.isEmpty || !deleted.isEmpty else { return self }
        var local: [Double: Double] = [:]
        for mark in marks {
            guard mark.quarter.isFinite, mark.quarter >= 0, mark.quarter < endQuarter,
                  mark.bpm.isFinite, mark.bpm > 0 else { throw MusicalError("Choose a position within the piece and a positive tempo.") }
            local[mark.quarter] = mark.bpm
        }
        let remaining = remainingTempoBoundaries(boundaries, deleted: deleted)
        let positions = Set(segments.map(\.quarter)).union(boundaries).union(local.keys)
        var timeline: [TempoSegment] = []
        var followsLocalMark = false
        var effective = segments[0].secondsPerQuarter
        var previousRecorded: Double?
        for quarter in positions.sorted() {
            let recorded = segment(at: quarter, key: \.quarter).secondsPerQuarter
            let preceding = effective
            if let bpm = local[quarter] {
                effective = 60 / bpm
                followsLocalMark = true
            } else if !deleted.contains(quarter) {
                if remaining.contains(quarter) { followsLocalMark = false }
                if !followsLocalMark && (remaining.contains(quarter) || recorded != previousRecorded) {
                    effective = recorded
                }
            }
            previousRecorded = recorded
            guard (0.25...4).contains(recorded / effective) else {
                throw MusicalError("This tempo exceeds the accompaniment’s playback range in this passage (¼× to 4× its recorded tempo).")
            }
            let i = segmentIndex(at: quarter, key: \.quarter)
            var pause = 0.0
            if i > 0 && segments[i].quarter == quarter {
                let prior = segments[i - 1]
                let arrival = prior.seconds + (quarter - prior.quarter) * prior.secondsPerQuarter
                let gap = segments[i].seconds - arrival
                if gap > 1e-7 { pause = gap * preceding / prior.secondsPerQuarter }
            }
            if !timeline.isEmpty && effective == preceding && pause == 0 { continue }
            let seconds = timeline.last.map { $0.seconds + (quarter - $0.quarter) * $0.secondsPerQuarter } ?? 0
            timeline.append(TempoSegment(quarter: quarter, seconds: seconds + pause, secondsPerQuarter: effective))
        }
        return MIDIFile(source: self, timeline: timeline)
    }

    private init(source: MIDIFile, timeline: [TempoSegment], tracks: [MIDITrack]? = nil, end: Double? = nil) {
        notatedOpeningPattern = source.notatedOpeningPattern
        sourceOpeningBPM = source.sourceOpeningBPM
        sectionTempos = source.sectionTempos
        renderedOpeningQuarters = source.renderedOpeningQuarters
        writtenBars = source.writtenBars
        ppqn = source.ppqn; self.tracks = tracks ?? source.tracks; endQuarter = end ?? source.endQuarter; segments = timeline
    }
}

public struct PracticeTempoMark: Codable, Equatable, Sendable {
    public let quarter: Double
    public let bpm: Double
    /// Older saved practice marks permit live following.
    public let fixed: Bool?
    public init(quarter: Double, bpm: Double, fixed: Bool = false) {
        self.quarter = quarter; self.bpm = bpm; self.fixed = fixed ? true : nil
    }
}
