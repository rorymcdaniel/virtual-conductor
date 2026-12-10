import Foundation

public enum ScoreMeter: String, Codable, Sendable {
    case fourFour, sixEight

    public var positionUnit: String { self == .sixEight ? "Eighth" : "Quarter" }
    public var writtenBeatsPerBar: Int { self == .sixEight ? 6 : 4 }
    public var quartersPerBar: Double { self == .sixEight ? 3 : 4 }
    public var quartersPerWrittenBeat: Double { self == .sixEight ? 0.5 : 1 }
}

/// Written measure numbers and positions on the MIDI quarter-note timeline.
public struct WrittenBarMap: Codable, Equatable, Sendable {
    public static let commonTime = WrittenBarMap(meter: .fourFour)
    public let meter: ScoreMeter

    /// Zero for a full opening bar. A pickup begins at score quarter zero.
    public let pickupQuarters: Double
    public let firstMeasure: Int
    // MusicXML adds measure lengths sequentially. For a fractional pickup that
    // can put a later downbeat one ulp away from the uniform MIDI calculation.
    private let cueMeasureStarts: [Double]?

    init(meter: ScoreMeter, pickupQuarters: Double = 0, firstMeasure: Int = 1, cueMeasureStarts: [Double]? = nil) {
        self.meter = meter
        self.pickupQuarters = pickupQuarters
        self.firstMeasure = firstMeasure
        self.cueMeasureStarts = cueMeasureStarts
    }

    private var firstFullMeasure: Int { firstMeasure + (pickupQuarters > 0 ? 1 : 0) }

    public func startQuarter(of measure: Int) -> Double {
        if measure == firstMeasure { return 0 }
        return pickupQuarters + (Double(measure) - Double(firstFullMeasure)) * meter.quartersPerBar
    }

    public func measure(atQuarter quarter: Double) -> Int {
        let index = Int(floor((quarter - pickupQuarters) / meter.quartersPerBar))
        // Preserve the 4/4 count-in convention, -1 followed by measure 1.
        if meter == .fourFour && quarter < 0 { return index }
        return firstFullMeasure + index
    }

    private func openingPhase(of measure: Int) -> Double {
        guard measure == firstMeasure, pickupQuarters > 0 else { return 0 }
        return meter.quartersPerBar - pickupQuarters
    }

    /// Unrounded notation time, including the missing opening beats of a pickup.
    func notationQuarter(measure: Int, beat: Double, barStart: Double? = nil) -> Double? {
        let offset = (beat - 1) * meter.quartersPerWrittenBeat
        guard offset >= 0, offset < meter.quartersPerBar else { return nil }
        return (barStart ?? startQuarter(of: measure)) + offset - openingPhase(of: measure)
    }

    /// Waits and pedal boundaries use continuous score time. Preserve fractional
    /// settings, allowing the seven-decimal editor representation of a pickup onset.
    func cueQuarter(measure: Int, beat: Double, endQuarter: Double, includingEnd: Bool = false) -> Double? {
        guard measure >= firstMeasure else { return nil }
        let index = measure - firstMeasure
        let anchor = cueMeasureStarts.flatMap { $0.indices.contains(index) ? $0[index] : nil }
        guard let q = notationQuarter(measure: measure, beat: beat, barStart: anchor), q >= -1e-7 else { return nil }
        if includingEnd && abs(q - endQuarter) <= 1e-7 { return endQuarter }
        if let cueMeasureStarts, index >= cueMeasureStarts.count { return nil }
        return q < endQuarter ? max(0, q) : nil
    }

    func writtenBeat(offset: Double, measure: Int) -> Double {
        1 + (offset + openingPhase(of: measure)) / meter.quartersPerWrittenBeat
    }

    /// Offset from the nominal downbeat, including the unwritten part of a pickup.
    public func phase(atQuarter quarter: Double) -> Double {
        let offset = quarter - pickupQuarters
        return offset - floor(offset / meter.quartersPerBar) * meter.quartersPerBar
    }
}

public extension MIDIFile {
    private func onTickGrid(_ quarter: Double) -> Double {
        (quarter * Double(ppqn)).rounded() / Double(ppqn)
    }

    /// Full bars span an integral number of MIDI ticks. Snapping their shared
    /// pickup offset once keeps playback, conducting and take labels on the same grid.
    var playbackBars: WrittenBarMap {
        WrittenBarMap(meter: barMap.meter, pickupQuarters: onTickGrid(barMap.pickupQuarters), firstMeasure: barMap.firstMeasure)
    }

    /// One-based written eighths in 6/8 and quarters in 4/4. A pickup begins
    /// partway through its nominal bar, even though its first MIDI tick is zero.
    func writtenPosition(atQuarter quarter: Double, includingEnd: Bool = false) -> (measure: Int, beat: Double)? {
        guard quarter >= 0, quarter < endQuarter || (includingEnd && quarter == endQuarter) else { return nil }
        var measure = barMap.measure(atQuarter: quarter)
        // A written tuplet barline may fall between MIDI ticks. Classify its
        // nearest tick as the downbeat in both directions of the conversion.
        if quarter >= onTickGrid(barMap.startQuarter(of: measure + 1)) {
            measure += 1
        } else if quarter < onTickGrid(barMap.startQuarter(of: measure)) {
            measure -= 1
        }
        let offset = quarter - onTickGrid(barMap.startQuarter(of: measure))
        return (measure, barMap.writtenBeat(offset: offset, measure: measure))
    }

    /// Anchor the editor to the current written beat, including while paused
    /// in the trailing WAV after the final written note.
    func writtenBeatQuarter(containing quarter: Double) -> Double {
        let unit = barMap.meter.quartersPerWrittenBeat
        let pickup = onTickGrid(barMap.pickupQuarters)
        let lastBeat = ceil((endQuarter - pickup) / unit) - 1
        let beat = min(lastBeat, floor((quarter - pickup) / unit + 1e-8))
        return max(0, pickup + beat * unit)
    }

    /// Snap an editable written position to the MIDI grid inside the same bar.
    func quarter(atWrittenMeasure measure: Int, beat: Double, includingEnd: Bool = false) -> Double? {
        guard measureRange.contains(measure) || (includingEnd && measure == measureRange.upperBound + 1),
              beat.isFinite, let notation = barMap.notationQuarter(measure: measure, beat: beat) else { return nil }
        let start = barMap.startQuarter(of: measure)
        let q = onTickGrid(notation)
        guard q >= onTickGrid(start), q < onTickGrid(barMap.startQuarter(of: measure + 1)),
              q < endQuarter || (includingEnd && q == endQuarter) else { return nil }
        return q
    }
}
