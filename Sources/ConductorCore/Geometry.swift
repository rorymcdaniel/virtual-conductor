import Foundation

public enum ConductorGeometry {
    // Each stroke travels from its landing to the next landing through two Bézier controls.
    private typealias Stroke = (landing: CGPoint, departure: CGPoint, approach: CGPoint)
    private static let downbeat = CGPoint(x: 0, y: 0.60)
    private static let four: [Stroke] = [
        (downbeat, CGPoint(x: 0.08, y: 0.43), CGPoint(x: 0.66, y: 0.43)),
        (CGPoint(x: 0.66, y: 0.58), CGPoint(x: 0.43, y: 0.34), CGPoint(x: -0.43, y: 0.34)),
        (CGPoint(x: -0.66, y: 0.58), CGPoint(x: -0.66, y: 0.35), CGPoint(x: -0.10, y: 0.39)),
        (CGPoint(x: -0.06, y: 0.56), CGPoint(x: 0.18, y: -0.2733333333), CGPoint(x: 0, y: -0.2733333333))
    ]
    private static let two: [Stroke] = [
        (downbeat, CGPoint(x: -0.05, y: 0.22), CGPoint(x: -0.66, y: 0.28)),
        (CGPoint(x: -0.66, y: 0.54), CGPoint(x: -0.66, y: -0.27), CGPoint(x: 0, y: -0.27))
    ]
    private static let six: [Stroke] = [
        (downbeat, CGPoint(x: 0.02, y: 0.33), CGPoint(x: 0.23, y: 0.39)),
        (CGPoint(x: 0.25, y: 0.54), CGPoint(x: 0.28, y: 0.38), CGPoint(x: 0.51, y: 0.39)),
        (CGPoint(x: 0.53, y: 0.53), CGPoint(x: 0.48, y: 0.23), CGPoint(x: -0.35, y: 0.23)),
        (CGPoint(x: -0.38, y: 0.59), CGPoint(x: -0.39, y: 0.32), CGPoint(x: -0.66, y: 0.38)),
        (CGPoint(x: -0.66, y: 0.54), CGPoint(x: -0.64, y: 0.36), CGPoint(x: -0.25, y: 0.35)),
        (CGPoint(x: -0.23, y: 0.52), CGPoint(x: -0.17, y: -0.2666666667), CGPoint(x: 0, y: -0.2666666667))
    ]

    private static let one: [Stroke] = [
        (downbeat, CGPoint(x: -0.28, y: -0.29), CGPoint(x: 0.12, y: -0.29))
    ]
    private static let three: [Stroke] = [
        (downbeat, CGPoint(x: 0.15, y: 0.22), CGPoint(x: -0.65, y: 0.29)),
        (CGPoint(x: -0.65, y: 0.55), CGPoint(x: -0.65, y: 0.30), CGPoint(x: -0.12, y: 0.34)),
        four[3]
    ]
    // Repeat the inward or outward stroke, placing the second group
    // at the broad outward landing. All patterns share the downbeat.
    private static let threeTwo: [Stroke] = [
        six[0], six[1],
        (six[2].landing, CGPoint(x: 0.48, y: 0.16), CGPoint(x: -0.66, y: 0.20)),
        four[2], four[3]
    ]
    private static let twoThree: [Stroke] = [
        four[0], (four[1].landing, four[1].departure, six[2].approach),
        six[3], six[4], six[5]
    ]

    private static let nine: [Stroke] = [
        six[0], six[1], six[2], six[3], six[4],
        (six[5].landing, CGPoint(x: -0.2, y: 0.36), CGPoint(x: 0.12, y: 0.32)),
        (CGPoint(x: 0.12, y: 0.56), CGPoint(x: 0.16, y: 0.32), CGPoint(x: 0.19, y: 0.31)),
        (CGPoint(x: 0.19, y: 0.48), CGPoint(x: 0.16, y: 0.27), CGPoint(x: 0.01, y: 0.24)),
        (CGPoint(x: 0.01, y: 0.39), CGPoint(x: -0.15, y: -0.25), CGPoint(x: 0, y: -0.25))
    ]

    public static func point(pattern: ConductingPattern = .four, beat: Int, phase: Double) -> CGPoint {
        let strokes: [Stroke] = switch pattern {
        case .four: four
        case .nine: nine
        case .one, .oneBar: one
        case .two, .cut, .duple, .twoDottedHalves: two
        case .three, .threeHalves, .threeEighths, .compoundThree: three
        case .threeTwo: threeTwo
        case .twoThree: twoThree
        case .six, .sixQuarters: six
        }
        let index = ((beat % strokes.count) + strokes.count) % strokes.count
        let (a, b, c) = strokes[index]
        let d = strokes[(index + 1) % strokes.count].landing
        let t = phase, u = 1 - t
        return CGPoint(x: u*u*u*a.x + 3*u*u*t*b.x + 3*u*t*t*c.x + t*t*t*d.x,
                       y: u*u*u*a.y + 3*u*u*t*b.y + 3*u*t*t*c.y + t*t*t*d.y)
    }
}
