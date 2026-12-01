import Foundation

/// Maps microphone-clock onsets onto recent measured playback positions.
/// A sample outside the observed transport interval supplies no position evidence.
public struct AccompanimentPositions {
    private var samples: [(host: Double, score: Double)] = []

    public init() {}

    public mutating func record(host: Double, score: Double) {
        if let last = samples.last, host < last.host || host - last.host > 0.25 || score < last.score {
            samples.removeAll(keepingCapacity: true)
        }
        if samples.last?.host == host { samples.removeLast() }
        if let first = samples.firstIndex(where: { host - $0.host <= 0.6 }) {
            samples.removeFirst(first)
        }
        samples.append((host, score))
    }

    public func scoreTime(at host: Double) -> Double? {
        guard let last = samples.last, host <= last.host,
              let i = samples.lastIndex(where: { $0.host <= host }) else { return nil }
        let start = samples[i]
        if start.host == host { return start.score }
        let end = samples[i + 1]
        return start.score + (end.score - start.score) * (host - start.host) / (end.host - start.host)
    }
}

/// The evidence used for one accompaniment adjustment. Times are seconds on
/// the original MIDI timeline, excluding count-in/preparation.
public struct FollowingTempoInput: Codable, Sendable {
    public let delta: Double
    public let tolerance: Double
    public let trackedRate: Double
    public let phaseError: Double
    public let age: Double
    public let reliable: Bool
    public let manualRate: Double?
    public let matchedAttackError: Double?

    public init(delta: Double, tolerance: Double, trackedRate: Double, phaseError: Double, age: Double,
                reliable: Bool, matchedAttackError: Double? = nil, manualRate: Double? = nil) {
        self.manualRate = manualRate
        self.delta = delta; self.tolerance = tolerance; self.trackedRate = trackedRate
        self.phaseError = phaseError; self.age = age; self.reliable = reliable
        self.matchedAttackError = matchedAttackError
    }

    public static func accompanied(delta: Double, tolerance: Double, tracker: SoloTracker,
                                   notes: [MIDINote], midi: MIDIFile, scoreTime: Double, time: Double, manualRate: Double? = nil) -> Self {
        let quarter = midi.quarter(atSeconds: scoreTime)
        let note = tracker.index.map { notes[$0] }
        let expectingSound = notes.contains { $0.startQuarter <= quarter && quarter < $0.endQuarter }
        let age = time - tracker.lastMatch
        let error = note.map {
            min(midi.seconds(atQuarter: $0.endQuarter), midi.seconds(atQuarter: $0.startQuarter) +
                (time - tracker.lastAttack) * tracker.rate) - scoreTime
        } ?? 0
        // Carry the established pace through a written rest without steering
        // back toward the preceding note's end.
        return Self(delta: delta, tolerance: tolerance, trackedRate: tracker.rate,
                    phaseError: expectingSound ? error : 0,
                    age: !expectingSound && note != nil && age < 1.5 ? 0 : age,
                    reliable: tracker.hasReliableTempo,
                    matchedAttackError: expectingSound ? tracker.corroboratedAttackError(for: note, at: time) : nil,
                    manualRate: manualRate)
    }

    public var reason: String {
        if manualRate != nil { return "Holding manually adjusted tempo" }
        if isCorrectingPosition { return "Aligning with consecutive solo attacks" }
        if !reliable { return "Holding tempo: uncertain phrase" }
        if age >= FollowingTempo.recentMatchWindow { return "Holding tempo: no recent match" }
        if abs(phaseError) > FollowingTempo.timingAllowance { return "Following phrase with gentle position correction" }
        return "Following phrase tempo"
    }

    public var isCorrectingPosition: Bool {
        manualRate == nil && !reliable && matchedAttackError != nil && age < FollowingTempo.recentMatchWindow
    }
    public var isFollowingTempo: Bool { manualRate == nil && reliable && age < FollowingTempo.recentMatchWindow }
    public var isHolding: Bool { !isFollowingTempo && !isCorrectingPosition }
    public var valid: Bool {
        (manualRate.map { $0.isFinite && $0 > 0 } ?? true) &&
        delta.isFinite && delta >= 0 && tolerance.isFinite && (0...0.75).contains(tolerance) &&
        trackedRate.isFinite && (0.1...4).contains(trackedRate) && phaseError.isFinite &&
            (age.isFinite || age == .infinity) && (matchedAttackError?.isFinite ?? true)
    }
}

/// Records commanded playback, not a measurement of acoustic output latency.
public struct FollowingControlDecision: Codable, Sendable {
    public let time: Double
    public let scoreTime: Double
    public let plannedBPM: Double
    public let before: FollowingTempo
    public let input: FollowingTempoInput
    public let rate: Double
    public let reason: String

    public init(time: Double, scoreTime: Double, plannedBPM: Double, before: FollowingTempo,
                input: FollowingTempoInput, rate: Double) {
        self.time = time; self.scoreTime = scoreTime; self.plannedBPM = plannedBPM
        self.before = before; self.input = input; self.rate = rate
        self.reason = input.reason
    }
}
