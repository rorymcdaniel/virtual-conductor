import Foundation

public enum ConductingPattern: String, Codable, CaseIterable, Sendable {
    case four, two, six

    public var pulseCount: Int {
        switch self {
        case .four: 4
        case .two: 2
        case .six: 6
        }
    }

    public var quartersPerPulse: Double {
        switch self {
        case .four: 1
        case .two: 1.5
        case .six: 0.5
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
        guard midi.barMap.meter == .sixEight else { return Self() }
        let range = midi.measureRange
        return Self(openingOverride: openingOverride == .four ? nil : openingOverride,
                    changes: changes.filter { range.contains($0.key) && $0.key > range.lowerBound && $0.value != .four })
    }
}
