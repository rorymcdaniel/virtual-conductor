public enum LongRestScheduleError: Error, Equatable, Sendable {
    case invalidThreshold
    case unknownStaff(MusicXMLStaffID)
}

public struct LongRestSchedule: Equatable, Sendable {
    public struct Position: Equatable, Sendable {
        public let measureIndex: Int
        public let measureNumber: String
        public let beat: Double
        public let quarter: Double
    }

    public struct Run: Equatable, Sendable {
        public let fullRestMeasures: [MusicXMLMeasure]
        public let startQuarter: Double
        public let endQuarter: Double
        public let entrance: Position?
        public let cue: Position?
        public var fullMeasureCount: Int { fullRestMeasures.count }
    }

    public struct Progress: Equatable, Sendable {
        public let run: Run
        public let currentMeasure: Int
    }

    public let staffID: MusicXMLStaffID
    public let threshold: Int
    public let runs: [Run]

    public init(score: MusicXMLScore, staffID: MusicXMLStaffID, threshold: Int) throws {
        guard threshold > 0 else { throw LongRestScheduleError.invalidThreshold }
        guard let staff = score.staves.first(where: { $0.id == staffID }) else {
            throw LongRestScheduleError.unknownStaff(staffID)
        }
        self.staffID = staffID
        self.threshold = threshold
        let bars = score.barMap
        let pickup = score.barMap.pickupQuarters
        func beatBoundaryQuarter(_ quarter: Double) -> Double {
            let measure = bars.measure(atQuarter: quarter)
            let unit = bars.meter(at: measure).quartersPerWrittenBeat
            let anchor = measure == bars.firstMeasure ? pickup : bars.startQuarter(of: measure)
            let beat = anchor + ((quarter - anchor) / unit).rounded() * unit
            return abs(quarter - beat) < 1e-9 ? beat : quarter
        }
        let soundingIntervals = staff.soundingIntervals.map {
            let start = beatBoundaryQuarter($0.startQuarter)
            let end = beatBoundaryQuarter($0.endQuarter)
            return start < end ? MusicXMLSoundingInterval(startQuarter: start, endQuarter: end) : $0
        }
        var runs: [Run] = []
        var fullRestMeasures: [MusicXMLMeasure] = []
        for (index, written) in score.measures.enumerated() {
            // MusicXML accumulates measure lengths. Put barlines on the same
            // grid as attacks before applying the half-open interval comparisons.
            let measure = MusicXMLMeasure(number: written.number, startQuarter: beatBoundaryQuarter(written.startQuarter),
                                          endQuarter: beatBoundaryQuarter(written.endQuarter))
            let sounding = soundingIntervals.contains {
                $0.startQuarter < measure.endQuarter && measure.startQuarter < $0.endQuarter
            }
            let meter = bars.meter(at: bars.firstMeasure + index)
            let unit = meter.quartersPerWrittenBeat
            if !sounding {
                if abs(measure.endQuarter - measure.startQuarter - meter.quartersPerBar) < 1e-9 {
                    fullRestMeasures.append(measure)
                }
            } else {
                if fullRestMeasures.count >= threshold {
                    let entranceQuarter = soundingIntervals
                        .filter { $0.startQuarter >= measure.startQuarter }
                        .map(\.startQuarter).min()!
                    let offset = (entranceQuarter - measure.startQuarter) / unit
                    let onBeat = abs(offset - offset.rounded()) <= 4 * entranceQuarter.ulp / unit
                    let beatOffset = onBeat ? offset.rounded() : offset
                    let entrance = Position(measureIndex: index, measureNumber: measure.number,
                                            beat: beatOffset + 1, quarter: entranceQuarter)
                    let cueQuarter = onBeat ? entranceQuarter : beatBoundaryQuarter(measure.startQuarter + beatOffset.rounded(.down) * unit)
                    let cue = Position(measureIndex: entrance.measureIndex, measureNumber: measure.number,
                                       beat: beatOffset.rounded(.down) + 1, quarter: cueQuarter)
                    runs.append(Run(fullRestMeasures: fullRestMeasures, startQuarter: fullRestMeasures[0].startQuarter,
                                    endQuarter: entranceQuarter, entrance: entrance, cue: cue))
                }
                fullRestMeasures.removeAll()
            }
        }
        if fullRestMeasures.count >= threshold {
            runs.append(Run(fullRestMeasures: fullRestMeasures, startQuarter: fullRestMeasures[0].startQuarter,
                            endQuarter: score.endQuarter, entrance: nil, cue: nil))
        }
        self.runs = runs
    }

    public func progress(atQuarter quarter: Double) -> Progress? {
        guard let run = runs.first(where: { $0.startQuarter <= quarter && quarter < $0.endQuarter }) else { return nil }
        let currentMeasure = run.fullRestMeasures.filter { $0.startQuarter <= quarter }.count
        return Progress(run: run, currentMeasure: currentMeasure)
    }
}
