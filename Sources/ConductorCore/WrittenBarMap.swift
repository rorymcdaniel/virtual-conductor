import Foundation

public enum ScoreMeter: String, Codable, Sendable {
    case fourFour, sixEight

    public var quartersPerBar: Double { self == .sixEight ? 3 : 4 }
    public var quartersPerWrittenBeat: Double { self == .sixEight ? 0.5 : 1 }
}

/// Written measure numbers and positions on the MIDI quarter-note timeline.
public struct WrittenBarMap: Codable, Equatable, Sendable {
    public let meter: ScoreMeter

    /// Zero for a full opening bar. A pickup begins at score quarter zero.
    public let pickupQuarters: Double
    public let firstMeasure: Int

    init(meter: ScoreMeter, pickupQuarters: Double = 0, firstMeasure: Int = 1) {
        self.meter = meter
        self.pickupQuarters = pickupQuarters
        self.firstMeasure = firstMeasure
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

    /// Offset from the nominal downbeat, including the unwritten part of a pickup.
    public func phase(atQuarter quarter: Double) -> Double {
        let offset = quarter - pickupQuarters
        return offset - floor(offset / meter.quartersPerBar) * meter.quartersPerBar
    }
}
