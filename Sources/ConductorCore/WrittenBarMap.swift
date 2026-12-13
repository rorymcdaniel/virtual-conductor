import Foundation

public enum ScoreMeter: String, Codable, CaseIterable, Sendable {
    case twoTwo, twoFour, threeFour, fourFour, fiveFour, sixFour, threeEight, sixEight, nineEight

    var signature: (Int, Int) {
        switch self {
        case .twoTwo: (2, 2)
        case .twoFour: (2, 4)
        case .threeFour: (3, 4)
        case .fourFour: (4, 4)
        case .fiveFour: (5, 4)
        case .sixFour: (6, 4)
        case .threeEight: (3, 8)
        case .sixEight: (6, 8)
        case .nineEight: (9, 8)
        }
    }

    static func matching(_ numerator: Int, _ denominator: Int) -> Self? {
        allCases.first { $0.signature == (numerator, denominator) }
    }

    public var label: String { "\(signature.0)/\(signature.1)" }
    public var positionUnit: String {
        switch signature.1 {
        case 2: "Half"
        case 8: "Eighth"
        default: "Quarter"
        }
    }
    public var writtenBeatsPerBar: Int { signature.0 }
    public var quartersPerBar: Double { Double(signature.0) * quartersPerWrittenBeat }
    public var quartersPerWrittenBeat: Double { 4 / Double(signature.1) }

    public var patterns: [ConductingPattern] {
        switch self {
        case .twoTwo: [.cut]
        case .twoFour: [.duple]
        case .threeFour: [.three, .oneBar]
        case .fourFour: [.four]
        case .fiveFour: [.threeTwo, .twoThree]
        case .sixFour: [.threeHalves, .twoDottedHalves, .sixQuarters]
        case .threeEight: [.one, .threeEighths]
        case .sixEight: [.two, .six]
        case .nineEight: [.compoundThree, .nine]
        }
    }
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

    public struct Change: Codable, Equatable, Sendable {
        public let measure: Int
        let quarter: Double
        public let meter: ScoreMeter
    }
    private let meterChanges: [Change]?
    public var changes: [Change] { meterChanges ?? [] }

    public func meter(at measure: Int) -> ScoreMeter {
        changes.last { $0.measure <= measure }?.meter ?? meter
    }

    public var hasPatternChoices: Bool {
        meter.patterns.count > 1 || changes.contains { $0.meter.patterns.count > 1 }
    }

    init(meter: ScoreMeter, pickupQuarters: Double = 0, firstMeasure: Int = 1, cueMeasureStarts: [Double]? = nil, changes: [Change] = []) {
        self.meter = meter
        meterChanges = changes.isEmpty ? nil : changes
        self.pickupQuarters = pickupQuarters
        self.firstMeasure = firstMeasure
        self.cueMeasureStarts = cueMeasureStarts
    }

    private var firstFullMeasure: Int { firstMeasure + (pickupQuarters > 0 ? 1 : 0) }

    public func startQuarter(of measure: Int) -> Double {
        if measure == firstMeasure { return 0 }
        if let change = changes.last(where: { $0.measure <= measure }) {
            return change.quarter + Double(measure - change.measure) * change.meter.quartersPerBar
        }
        return pickupQuarters + (Double(measure) - Double(firstFullMeasure)) * meter.quartersPerBar
    }

    public func measure(atQuarter quarter: Double) -> Int {
        if let change = changes.last(where: { $0.quarter <= quarter }) {
            return change.measure + Int(floor((quarter - change.quarter) / change.meter.quartersPerBar))
        }
        let index = Int(floor((quarter - pickupQuarters) / meter.quartersPerBar))
        // Preserve the 4/4 count-in convention, -1 followed by measure 1.
        if meter == .fourFour && pickupQuarters == 0 && quarter < 0 { return index }
        return firstFullMeasure + index
    }

    public func fitsRecordingLimit(start: Double, end: Double) -> Bool {
        guard start >= 0, end < Double(Int.max / 4), end > start, end - start <= 32 * 6 else { return false }
        let measure = measure(atQuarter: start)
        let span = startQuarter(of: measure + 32) - startQuarter(of: measure)
        return end - start <= span + 1e-8
    }

    private func openingPhase(of measure: Int) -> Double {
        guard measure == firstMeasure, pickupQuarters > 0 else { return 0 }
        return meter.quartersPerBar - pickupQuarters
    }

    /// Unrounded notation time, including the missing opening beats of a pickup.
    func notationQuarter(measure: Int, beat: Double, barStart: Double? = nil) -> Double? {
        let meter = meter(at: measure)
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
        1 + (offset + openingPhase(of: measure)) / meter(at: measure).quartersPerWrittenBeat
    }

    /// Offset from the nominal downbeat, including the unwritten part of a pickup.
    public func phase(atQuarter quarter: Double) -> Double {
        if let change = changes.last(where: { $0.quarter <= quarter }) {
            return (quarter - change.quarter).truncatingRemainder(dividingBy: change.meter.quartersPerBar)
        }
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
        let pickup = onTickGrid(barMap.pickupQuarters)
        let changes = barMap.changes.map {
            WrittenBarMap.Change(measure: $0.measure, quarter: onTickGrid($0.quarter), meter: $0.meter)
        }
        return WrittenBarMap(meter: barMap.meter, pickupQuarters: pickup, firstMeasure: barMap.firstMeasure, changes: changes)
    }

    /// Written positions count the local denominator from one. A pickup begins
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
        let bars = playbackBars
        let measure = bars.measure(atQuarter: min(quarter, endQuarter.nextDown))
        let unit = bars.meter(at: measure).quartersPerWrittenBeat
        let pickup = measure == bars.firstMeasure ? bars.pickupQuarters : bars.startQuarter(of: measure)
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
