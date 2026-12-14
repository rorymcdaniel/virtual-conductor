import ConductorCore
import Foundation

/// Transport positions always index the original WAV. Recognition uses the
/// edited musical timeline, and playback stretches the original to that pace.
struct PracticeTempo {
    struct Edits: Codable {
        var marks: [PracticeTempoMark] = []
        var deleted: Set<Double> = []
        // Absent in rehearsals saved before whole-piece practice speed.
        var speedPercent: Int?
        var isEmpty: Bool { marks.isEmpty && deleted.isEmpty && (speedPercent ?? 100) == 100 }

        func carried(to midi: MIDIFile, boundaries: Set<Double>) -> Edits {
            let withinScore = marks.filter { $0.quarter < midi.endQuarter }
            let deletions = deleted.intersection(boundaries.union(midi.segments.map(\.quarter)))
            func fits(_ marks: [PracticeTempoMark], _ deleted: Set<Double>) -> Bool {
                (try? midi.applyingTempoMarks(marks, boundaries: boundaries, deleted: deleted)) != nil
            }
            if fits(withinScore, deletions) { return Edits(marks: withinScore, deleted: deletions, speedPercent: speedPercent) }
            // Later marks bound earlier ones. Keep fitting instructions when
            // one passage exceeds the time-stretch range of the edited audio.
            var kept = Edits(speedPercent: speedPercent)
            for mark in withinScore.sorted(by: { $0.quarter > $1.quarter }) {
                let candidate = [mark] + kept.marks
                if fits(candidate, []) { kept.marks = candidate }
            }
            for quarter in deletions.sorted(by: >) {
                let candidate = kept.deleted.union([quarter])
                if fits(kept.marks, candidate) { kept.deleted = candidate }
            }
            return kept
        }
    }

    let speedPercent: Int
    var speed: Double { Double(speedPercent) / 100 }
    let marks: [PracticeTempoMark]
    let deleted: Set<Double>
    let boundaries: Set<Double>
    private let remainingBoundaries: Set<Double>
    private let fixedPassages: [Range<Double>]
    let planned: MIDIFile
    let timing: PerformanceTiming

    init(timing: PerformanceTiming, marks: [PracticeTempoMark], boundaries: Set<Double>, deleted: Set<Double> = [],
         speedPercent: Int = 100) throws {
        self.speedPercent = speedPercent
        self.deleted = deleted
        self.timing = timing
        self.marks = marks.sorted { $0.quarter < $1.quarter }
        self.boundaries = boundaries
        remainingBoundaries = timing.midi.remainingTempoBoundaries(boundaries, deleted: deleted)
        planned = try timing.midi.applyingTempoMarks(marks, boundaries: boundaries, deleted: deleted, speedPercent: speedPercent)
        let stops = remainingBoundaries.union(marks.map(\.quarter)).sorted()
        fixedPassages = marks.filter { $0.fixed == true }.map { mark in
            mark.quarter..<(stops.first { $0 > mark.quarter } ?? timing.midi.endQuarter)
        }
    }

    struct Entry: Identifiable {
        enum Source: String { case score = "Score", practice = "Practice", fixed = "Fixed BPM", playback = "Tempo change" }
        let quarter: Double
        let bpm: Double
        let source: Source
        var id: Double { quarter }
    }

    /// Include written markings even when they repeat the preceding BPM. Between
    /// markings, show each actual change rendered by the planned playback map.
    var entries: [Entry] {
        let local = Set(marks.map(\.quarter))
        let locations = boundaries.subtracting(deleted).union(local).union(planned.segments.map(\.quarter)).union([0])
        var result = [Entry]()
        for q in locations.sorted() where q >= 0 && q < planned.endQuarter {
            let bpm = bpm(atQuarter: q)
            let source: Entry.Source
            if local.contains(q) { source = isFixed(atQuarter: q) ? .fixed : .practice }
            else { source = boundaries.contains(q) || q == 0 ? .score : .playback }
            if source != .playback || result.last?.bpm != bpm {
                result.append(Entry(quarter: q, bpm: bpm, source: source))
            }
        }
        return result
    }

    var edits: Edits { Edits(marks: marks, deleted: deleted, speedPercent: speedPercent) }

    func hasFollowingSteps(_ entry: Entry) -> Bool {
        let stop = nextMark(after: entry.quarter) ?? planned.endQuarter
        return timing.midi.segments.contains {
            $0.quarter > entry.quarter && $0.quarter < stop && !deleted.contains($0.quarter)
        }
    }

    func deleting(_ entry: Entry, includingTempoSteps: Bool) -> Edits {
        guard entry.quarter > 0 else { return edits }
        var positions: Set<Double> = [entry.quarter]
        if includingTempoSteps {
            let stop = nextMark(after: entry.quarter) ?? planned.endQuarter
            // Include redundant and currently overridden steps too, so removing
            // a practice marking cannot uncover the ramp being deleted.
            for segment in timing.midi.segments where segment.quarter > entry.quarter && segment.quarter < stop {
                positions.insert(segment.quarter)
            }
        }
        let scoreLocations = boundaries.union(timing.midi.segments.map(\.quarter))
        return Edits(marks: marks.filter { !positions.contains($0.quarter) },
                     deleted: deleted.union(positions.intersection(scoreLocations)), speedPercent: speedPercent)
    }

    func nextMark(after q: Double) -> Double? {
        remainingBoundaries.union(marks.map(\.quarter)).filter { $0 > q && $0 < planned.endQuarter }.min()
    }

    func quarter(at position: Double) -> Double {
        if position < timing.leadSeconds { return timing.preparationStartQuarter }
        return timing.midi.quarter(atSeconds: timing.scoreTime(performanceSeconds: position))
    }

    func bpm(atQuarter q: Double) -> Double { planned.tempo(atQuarter: q) }

    func isFixed(atQuarter q: Double) -> Bool { fixedPassages.contains { $0.contains(q) } }

    func sourceRate(at position: Double) -> Double {
        guard !marks.isEmpty || !deleted.isEmpty else { return speed }
        let q = quarter(at: position)
        return bpm(atQuarter: q) / timing.midi.tempo(atQuarter: q)
    }
}
