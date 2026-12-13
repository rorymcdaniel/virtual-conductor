import Foundation

public enum ConductingPattern: String, Codable, CaseIterable, Sendable {
    case four, two, six
    case cut, duple, three, oneBar, threeTwo, twoThree, threeHalves, twoDottedHalves, sixQuarters
    case one, threeEighths, compoundThree, nine

    public var pulseCount: Int {
        switch self {
        case .one, .oneBar: 1
        case .two, .cut, .duple, .twoDottedHalves: 2
        case .three, .threeHalves, .threeEighths, .compoundThree: 3
        case .four: 4
        case .threeTwo, .twoThree: 5
        case .six, .sixQuarters: 6
        case .nine: 9
        }
    }

    public var label: String {
        switch self {
        case .threeTwo: "3+2"
        case .twoThree: "2+3"
        default: "In \(pulseCount)"
        }
    }

    public var quartersPerPulse: Double {
        switch self {
        case .oneBar, .twoDottedHalves: 3
        case .cut, .threeHalves: 2
        case .two, .one, .compoundThree: 1.5
        case .six, .threeEighths, .nine: 0.5
        default: 1
        }
    }
}

/// A rehearsal's explicit choices. An absent opening follows the imported score.
public struct ConductingPatternEdits: Equatable, Codable, Sendable {
    public var openingOverride: ConductingPattern?
    public var changes: [Int: ConductingPattern]

    public init(openingOverride: ConductingPattern? = nil, changes: [Int: ConductingPattern] = [:]) {
        self.openingOverride = openingOverride
        self.changes = changes
    }

    public func carried(to midi: MIDIFile) -> Self {
        let range = midi.measureRange
        let opening = openingOverride.flatMap { midi.barMap.meter.patterns.contains($0) ? $0 : nil }
        return Self(openingOverride: opening, changes: changes.filter { measure, pattern in
            range.contains(measure) && measure > range.lowerBound && midi.barMap.meter(at: measure).patterns.contains(pattern)
        })
    }
}
