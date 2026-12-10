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
