import Foundation

public struct ConductingPosition: Equatable, Sendable {
    public let pattern: ConductingPattern
    public let beat: Int
    public let f: Double
    public let measure: Int?
    public let preparing: Bool
    public let leadIn: Bool
    public let ended: Bool
    public let bpm: Double
}

public struct ConductingClick: Sendable {
    public let quarter: Double
    public let time: Double
    public let beat: Int
}

public struct PerformanceTiming: Sendable {
    public let midi: MIDIFile
    public let startMeasure: Int
    public let startQuarter: Double
    public let startSeconds: Double
    public let startingBPM: Double
    public let prepBeats: Int
    public let preparationStartQuarter: Double
    public let leadSeconds: Double
    public let prepSeconds: Double
    public let musicalEnd: Double
    public let totalBeats: Int
    public let patternEdits: ConductingPatternEdits
    private let playbackBars: WrittenBarMap
    private let openingPattern: ConductingPattern
    private let patternChanges: [(quarter: Double, pattern: ConductingPattern)]
    private let preparationStartSeconds: Double
    private let gridUnit: Double
    private let firstBeatQuarter: Double

    public init(midi: MIDIFile, preparatoryMeasures: Int, startMeasure selectedMeasure: Int? = nil,
                patternEdits: ConductingPatternEdits = .init()) throws {
        guard (0...99).contains(preparatoryMeasures) else { throw MusicalError("Choose 0–99 whole preparatory measures.") }
        let range = midi.measureRange
        let startMeasure = selectedMeasure ?? range.lowerBound
        guard range.contains(startMeasure) else { throw MusicalError("Choose a start measure from \(range.lowerBound) to \(range.upperBound).") }
        guard patternEdits == patternEdits.carried(to: midi) else {
            throw MusicalError("Choose a conducting pattern that fits the written meter.")
        }
        let bars = midi.playbackBars
        self.playbackBars = bars
        self.patternEdits = patternEdits
        openingPattern = patternEdits.openingOverride ?? midi.openingConductingPattern
        var patterns = patternEdits.changes
        for change in bars.changes where patterns[change.measure] == nil {
            patterns[change.measure] = midi.defaultPattern(for: change.meter, at: change.quarter)
        }
        patternChanges = patterns.sorted { $0.key < $1.key }.map {
            (bars.startQuarter(of: $0.key), $0.value)
        }
        self.midi = midi
        self.startMeasure = startMeasure
        startQuarter = bars.startQuarter(of: startMeasure)
        startSeconds = midi.seconds(atQuarter: startQuarter)
        startingBPM = midi.tempo(atSeconds: startSeconds)
        let meter = bars.meter
        // Count the preceding written measures, including a shortened pickup.
        // A count-in extending before the score uses full nominal bars.
        let firstMeasure = startMeasure - preparatoryMeasures
        preparationStartQuarter = startMeasure == range.lowerBound
            ? -Double(preparatoryMeasures) * meter.quartersPerBar
            : bars.startQuarter(of: firstMeasure)
        preparationStartSeconds = midi.seconds(atQuarter: preparationStartQuarter)
        let firstQuarter = preparationStartQuarter
        let liftPattern = patternChanges.last { $0.quarter < firstQuarter }?.pattern ?? openingPattern
        leadSeconds = liftPattern.quartersPerPulse * 60 / midi.tempo(atSeconds: preparationStartSeconds)
        prepSeconds = leadSeconds + (startSeconds - preparationStartSeconds)
        musicalEnd = leadSeconds + (midi.duration - preparationStartSeconds)
        let unit = bars.changes.reduce(meter.quartersPerWrittenBeat) { min($0, $1.meter.quartersPerWrittenBeat) }
        gridUnit = unit
        let pickup = bars.pickupQuarters
        firstBeatQuarter = pickup + ceil((preparationStartQuarter - pickup) / unit) * unit
        prepBeats = max(0, Int(ceil((startQuarter - firstBeatQuarter) / unit)))
        totalBeats = max(0, Int(ceil((midi.endQuarter - firstBeatQuarter) / unit)))
    }

    public func performanceTime(scoreSeconds: Double) -> Double { leadSeconds + (scoreSeconds - preparationStartSeconds) }
    public func scoreTime(performanceSeconds: Double) -> Double { preparationStartSeconds + (performanceSeconds - leadSeconds) }

    public func pattern(atQuarter quarter: Double) -> ConductingPattern {
        patternChanges.last { $0.quarter <= quarter }?.pattern ?? openingPattern
    }

    public func pattern(atMeasure measure: Int) -> ConductingPattern {
        pattern(atQuarter: playbackBars.startQuarter(of: measure))
    }

    /// Freeze the effective opening along with the changes for a recorded take.
    public var patternSnapshot: ConductingPatternEdits {
        guard playbackBars.hasPatternChoices else { return .init() }
        return ConductingPatternEdits(openingOverride: openingPattern, changes: patternEdits.changes)
    }

    /// The conducting landing at a written boundary, including a boundary rounded to a MIDI tick.
    public func clickBeat(atQuarter quarter: Double) -> Int? {
        let pickup = playbackBars.pickupQuarters
        let unit = gridUnit
        let nearest = pickup + ((quarter - pickup) / unit).rounded() * unit
        guard abs(nearest - quarter) <= 0.5 / Double(midi.ppqn) + 1e-8 else { return nil }
        let pattern = pattern(atQuarter: nearest)
        let pulse = playbackBars.phase(atQuarter: nearest) / pattern.quartersPerPulse
        guard abs(pulse - pulse.rounded()) < 1e-8 else { return nil }
        return Int(pulse.rounded()) % pattern.pulseCount
    }

    /// Thin the written grid to the conducting pulses. A pickup can begin inside a pulse.
    public var clicks: some Sequence<ConductingClick> {
        (0..<totalBeats).lazy.compactMap { index -> ConductingClick? in
            let writtenUnit = gridUnit
            let quarter = firstBeatQuarter + Double(index) * writtenUnit
            guard let beat = clickBeat(atQuarter: quarter) else { return nil }
            return ConductingClick(quarter: quarter, time: beatTime(index), beat: beat)
        }
    }

    /// Position of a written beat on the original score timeline.
    public func beatTime(_ beat: Int) -> Double {
        performanceTime(scoreSeconds: midi.seconds(atQuarter: firstBeatQuarter + Double(beat) * gridUnit))
    }

    public func position(_ time: Double) -> ConductingPosition {
        if time < leadSeconds {
            let pattern = pattern(atQuarter: preparationStartQuarter.nextDown)
            let unit = pattern.quartersPerPulse
            let target = playbackBars.phase(atQuarter: preparationStartQuarter) / unit
            let landing = target < 1 ? target + Double(pattern.pulseCount) : target
            let phase = min(landing.nextDown, landing - 1 + max(0, time) / leadSeconds)
            return ConductingPosition(pattern: pattern, beat: Int(floor(phase)) % pattern.pulseCount, f: phase - floor(phase), measure: nil,
                preparing: true, leadIn: true, ended: false, bpm: unit * 60 / leadSeconds)
        }
        let seconds = scoreTime(performanceSeconds: time)
        let unit = gridUnit
        let raw = midi.quarter(atSeconds: seconds)
        let nearest = playbackBars.pickupQuarters + ((raw - playbackBars.pickupQuarters) / unit).rounded() * unit
        // Converting between seconds and quarters can round across a landing.
        // Its scheduled time determines which side owns the display frame.
        var quarter = raw
        if abs(raw - nearest) < 1e-9 {
            let landing = performanceTime(scoreSeconds: midi.seconds(atQuarter: nearest))
            quarter = time >= landing ? nearest : min(raw, nearest.nextDown)
        }
        quarter = min(midi.endQuarter - 1e-8, quarter)
        let pattern = pattern(atQuarter: quarter)
        let phase = playbackBars.phase(atQuarter: quarter) / pattern.quartersPerPulse
        return ConductingPosition(pattern: pattern, beat: Int(floor(phase)), f: phase - floor(phase),
            measure: playbackBars.measure(atQuarter: quarter), preparing: time < prepSeconds,
            leadIn: false, ended: seconds >= midi.duration, bpm: midi.tempo(atSeconds: min(seconds, midi.duration)))
    }
}
