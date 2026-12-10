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

    public static func point(pattern: ConductingPattern = .four, beat: Int, phase: Double) -> CGPoint {
        let strokes: [Stroke] = switch pattern {
        case .four: four
        case .two: two
        case .six: six
        }
        let index = ((beat % strokes.count) + strokes.count) % strokes.count
        let (a, b, c) = strokes[index]
        let d = strokes[(index + 1) % strokes.count].landing
        let t = phase, u = 1 - t
        return CGPoint(x: u*u*u*a.x + 3*u*u*t*b.x + 3*u*t*t*c.x + t*t*t*d.x,
                       y: u*u*u*a.y + 3*u*u*t*b.y + 3*u*t*t*c.y + t*t*t*d.y)
    }
}
