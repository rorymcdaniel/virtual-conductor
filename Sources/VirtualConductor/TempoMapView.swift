import SwiftUI
import Charts
import ConductorCore

struct TempoMapView: View {
    let entries: [PracticeTempo.Entry]
    let midi: MIDIFile
    let selected: Double?
    let select: (PracticeTempo.Entry) -> Void
    let delete: (PracticeTempo.Entry, Bool) -> Void
    let hasFollowingSteps: (PracticeTempo.Entry) -> Bool

    private var active: PracticeTempo.Entry? {
        selected.flatMap { q in entries.last { $0.quarter <= q } }
    }

    private var measureTicks: [Double] {
        let measures = midi.measures
        let target = max(1, Double(measures) / 6)
        let scale = pow(10, floor(log10(target)))
        let step = Int(([1.0, 2, 5, 10].first { $0 * scale >= target } ?? 10) * scale)
        let first = midi.measureRange.lowerBound
        let labels = stride(from: first, through: midi.measureRange.upperBound, by: step)
        return labels.map { midi.playbackBars.startQuarter(of: $0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Tempo map").font(.headline)
                Spacer()
                if entries.contains(where: { $0.source == .practice || $0.source == .fixed }) {
                    Label("Practice marking", systemImage: "diamond.fill").font(.caption).foregroundStyle(.orange)
                }
            }
            Chart {
                ForEach(entries) { entry in
                    LineMark(x: .value("Score quarter", entry.quarter), y: .value("BPM", entry.bpm))
                        .interpolationMethod(.stepEnd)
                        .foregroundStyle(Color.mint)
                    if entry.source == .practice || entry.source == .fixed {
                        PointMark(x: .value("Score quarter", entry.quarter), y: .value("BPM", entry.bpm))
                            .symbol(.diamond).foregroundStyle(Color.orange)
                    }
                }
                if let last = entries.last {
                    LineMark(x: .value("Score quarter", midi.endQuarter), y: .value("BPM", last.bpm))
                        .interpolationMethod(.stepEnd).foregroundStyle(Color.mint)
                }
                if let selected {
                    RuleMark(x: .value("Selected score quarter", selected))
                        .foregroundStyle(.secondary).lineStyle(StrokeStyle(lineWidth: 1, dash: [3]))
                }
            }
            .chartXScale(domain: 0...midi.endQuarter)
            .chartXAxis { AxisMarks(values: measureTicks) { value in
                AxisGridLine(); AxisTick()
                if let m = value.as(Double.self) { AxisValueLabel { Text(String(midi.playbackBars.measure(atQuarter: m))) } }
            } }
            .chartXAxisLabel("Measure · \(midi.measureRange.lowerBound)–\(midi.measureRange.upperBound)")
            .chartYAxisLabel("Quarter notes per minute")
            .chartYScale(domain: .automatic(includesZero: false))
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    Color.clear.contentShape(Rectangle()).onTapGesture { point in
                        guard let frame = proxy.plotFrame else { return }
                        let plot = geometry[frame]
                        guard plot.contains(point), let quarter: Double = proxy.value(atX: point.x - plot.minX),
                              let entry = entries.last(where: { $0.quarter <= quarter }) else { return }
                        select(entry)
                    }
                }
            }
            .frame(height: 150)
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(entries) { entry in
                            HStack(spacing: 6) {
                                Button { select(entry) } label: {
                                    HStack {
                                        Text(PracticeTempoView.location(entry.quarter, in: midi)).monospacedDigit()
                                        Spacer()
                                        Text(entry.source.rawValue).foregroundStyle(.secondary)
                                        Text("♩ = \(entry.bpm.formatted(.number.precision(.fractionLength(0...3))))")
                                            .monospacedDigit().frame(minWidth: 100, alignment: .trailing)
                                    }
                                    .padding(.horizontal, 8).padding(.vertical, 4)
                                    .background(active?.id == entry.id ? Color.mint.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 4))
                                    .contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                if hasFollowingSteps(entry) && entry.quarter > 0 {
                                    Menu {
                                        Button("Delete this entry") { delete(entry, false) }
                                        Button("Delete this entry and following tempo steps") { delete(entry, true) }
                                    } label: {
                                        Text("Delete")
                                    } primaryAction: { delete(entry, false) }
                                    .fixedSize()
                                } else {
                                    Button("Delete") { delete(entry, false) }.disabled(entry.quarter == 0)
                                }
                            }.id(entry.id)
                        }
                    }
                }
                .onAppear { if let id = active?.id { reader.scrollTo(id, anchor: .center) } }
                .onChange(of: active?.id) { _, id in if let id { reader.scrollTo(id, anchor: .center) } }
            }
            .frame(height: 120)
        }
    }
}
