import Charts
import SwiftUI

private extension Double {
    var pacePercent: String { formatted(.percent.precision(.fractionLength(0))) }
    var paceFactor: String { formatted(.number.precision(.fractionLength(0...2))) + "×" }
    var roundedTempo: String { formatted(.number.precision(.fractionLength(0))) }
}

private extension PaceReport {
    var noteDetail: String {
        guard let targetNotes else { return "\(correctNotes)/\(scoredNotes) correct" }
        let hits = "\(correctNotes)/\(targetNotes) notes hit"
        if let extraNotes, extraNotes > 0 { return hits + " · \(extraNotes) extra" }
        return hits
    }
}

/// A finished pass stays on the roll until restart. Short rolls keep a compact button to the same report.
struct PaceResultCard: View {
    let report: PaceReport
    let range: Range<Double>
    let score: PracticeScore
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            ViewThatFits {
                card(includesChart: true)
                card(includesChart: false)
                Label("Results", systemImage: "chart.xyaxis.line")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .foregroundStyle(Studio.ivory)
            .background(Studio.canvasInk.opacity(0.97), in: RoundedRectangle(cornerRadius: 16))
            .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(Studio.ivory.opacity(0.25)) }
        }
        .environment(\.colorScheme, .dark)
        .buttonStyle(.plain)
        .accessibilityLabel("Phrase complete, \(report.accuracy.map { "\($0)% accuracy, " } ?? "")\(report.noteDetail)")
        .accessibilityValue(spokenTempo)
        .accessibilityHint("Open the passage tempo chart and accuracy details.")
        .accessibilityIdentifier("phraseResult")
        .padding(4)
    }

    private var spokenTempo: String {
        guard let average = report.averageBPM, let ratio = report.speedRatio else { return "" }
        return "\(average.roundedTempo) beats per minute, \(ratio.pacePercent) of written tempo"
    }

    @ViewBuilder
    private func card(includesChart: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                Label("Phrase complete", systemImage: "checkmark.circle")
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
            }
            if let bpm = report.averageBPM, let ratio = report.speedRatio {
                Text("\(bpm.roundedTempo) BPM · \(ratio.paceFactor) score tempo")
                    .font(.headline.monospacedDigit())
            }
            if includesChart && !report.points.isEmpty {
                PaceChart(report: report, range: range, score: score, compact: true)
                    .frame(height: 34)
            }
            if let accuracy = report.accuracy {
                Text("\(accuracy)% accuracy").font(.footnote.monospacedDigit())
            }
        }
        .frame(maxWidth: 260, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct PaceResultsView: View {
    let report: PaceReport
    let score: PracticeScore
    let range: Range<Double>
    let firstBar: Int
    let lastBar: Int
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.colorScheme) private var appearance

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(score.title).font(.title2.bold())
                        Text(rangeTitle)
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    if let bpm = report.averageBPM, let ratio = report.speedRatio, ratio > 0 {
                        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                            : AnyLayout(HStackLayout(alignment: .top, spacing: 24))
                        layout {
                            metric("Your average", bpm: bpm, color: appearance == .dark ? Studio.lime : .indigo)
                            metric("Written average", bpm: bpm / ratio, color: .primary)
                                .accessibilityIdentifier("writtenTempo")
                        }
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Tempo across the passage").font(.headline)
                        if !report.points.isEmpty {
                            PaceChart(report: report, range: range, score: score, compact: false)
                                .frame(height: size.isAccessibilitySize ? 195 : 155)
                            HStack(spacing: 6) {
                                Path { path in
                                    path.move(to: CGPoint(x: 0, y: 4))
                                    path.addLine(to: CGPoint(x: 21, y: 4))
                                }
                                .stroke(style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                                .frame(width: 22, height: 8)
                                Text("1× = written tempo")
                            }
                            .font(.caption).foregroundStyle(.secondary)
                        }
                        if let ratio = report.speedRatio {
                            Text("You played at \(ratio.paceFactor) the written tempo on average.")
                                .font(.subheadline)
                                .accessibilityIdentifier("paceComparison")
                        } else {
                            Text("Play three successive note groups to measure your average tempo.")
                                .font(.subheadline).foregroundStyle(.secondary)
                                .accessibilityIdentifier("paceInsufficient")
                        }
                    }
                    if report.steadyFraction != nil || report.endingChangeRatio != nil {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Steadiness").font(.headline)
                            if let fraction = report.steadyFraction {
                                Text("\(fraction.pacePercent) of the measured passage was within 10% of your average pace.")
                            }
                            if let change = report.endingChangeRatio {
                                Text(changeText(change))
                            }
                        }
                        .font(.subheadline)
                    }
                    if report.skippedPauses > 0 {
                        Text(report.skippedPauses == 1 ? "One long pause was excluded." : "\(report.skippedPauses) long pauses were excluded.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if let accuracy = report.accuracy {
                        Divider()
                        VStack(alignment: .leading, spacing: 4) {
                            LabeledContent("Note accuracy", value: "\(accuracy)%").font(.headline)
                            Text(report.noteDetail).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(maxWidth: 570, alignment: .leading)
                .padding(20)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Passage results")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("closePaceResults")
                }
            }
        }
        .presentationDetents([.large])
    }

    private var rangeTitle: String {
        if score.pickup == true && firstBar == 1 {
            return lastBar == 1 ? "Pickup" : "Pickup through bar \(score.barLabel(lastBar))"
        }
        return "\(firstBar == lastBar ? "Bar" : "Bars") \(score.rangeLabel(firstBar, lastBar))"
    }

    private func metric(_ title: String, bpm: Double, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            (Text(bpm.roundedTempo).font(.title.bold()) + Text(" BPM").font(.subheadline.weight(.semibold)))
                .foregroundStyle(color).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    private func changeText(_ ratio: Double) -> String {
        if abs(ratio) < 0.05 { return "Your opening and closing thirds were within 5% of each other." }
        return "The final third was \(abs(ratio).pacePercent) \(ratio > 0 ? "faster" : "slower") than the opening third."
    }
}

private struct PaceChart: View {
    let report: PaceReport
    let range: Range<Double>
    let score: PracticeScore
    let compact: Bool
    @Environment(\.colorScheme) private var appearance

    private var barTicks: [Double] {
        let first = score.bar(atBeat: range.lowerBound)
        let last = score.bar(atBeat: max(range.lowerBound, range.upperBound.nextDown))
        if first == last { return [range.lowerBound, range.upperBound] }
        let middle = first + (last - first) / 2
        return Set([first, middle, last]).sorted().map { max(range.lowerBound, score.startBeat(ofBar: $0)) }
    }

    private func barTitle(at beat: Double) -> String {
        let bar = score.bar(atBeat: beat)
        return score.pickup == true && bar == 1 ? "Pickup" : "Bar \(score.barLabel(bar))"
    }

    var body: some View {
        let tint: Color = appearance == .dark ? Studio.lime : .indigo
        let minimum = min(report.points.map(\.speedRatio).min() ?? 1, 1)
        let maximum = max(report.points.map(\.speedRatio).max() ?? 1, 1)
        let padding = max(0.10, (maximum - minimum) * 0.15)
        Chart {
            RuleMark(y: .value("Written tempo", 1.0))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                .foregroundStyle(appearance == .dark ? Color.white.opacity(0.48) : Color.black.opacity(0.48))
                .accessibilityHidden(true)
            ForEach(report.points.indices, id: \.self) { index in
                let point = report.points[index]
                LineMark(x: .value("Beat", point.beat), y: .value("Pace", point.speedRatio),
                         series: .value("Phrase segment", point.segment))
                    .lineStyle(StrokeStyle(lineWidth: compact ? 1.8 : 2.5, lineCap: .round, lineJoin: .round))
                    .foregroundStyle(tint)
                    .symbol(.circle)
                    .symbolSize(report.points.count < 32 ? (compact ? 8 : 20) : 3)
                    .accessibilityLabel(barTitle(at: point.beat))
                    .accessibilityValue("\(point.speedRatio.pacePercent) of written tempo")
            }
        }
        .chartXScale(domain: range.lowerBound...max(range.lowerBound + 0.001, range.upperBound))
        .chartYScale(domain: max(0, minimum - padding)...(maximum + padding))
        .chartXAxis {
            if !compact {
                AxisMarks(values: barTicks) { value in
                    AxisGridLine().foregroundStyle(.secondary.opacity(0.16))
                    if let beat = value.as(Double.self) {
                        AxisValueLabel(anchor: beat == range.upperBound ? .topTrailing : .topLeading) {
                            if beat == range.upperBound { Text("End") }
                            else if score.bar(atBeat: range.lowerBound) == score.bar(atBeat: range.upperBound.nextDown) {
                                Text("Start")
                            } else { Text(barTitle(at: beat)) }
                        }
                    }
                }
            }
        }
        .chartYAxis {
            if !compact {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine().foregroundStyle(.secondary.opacity(0.16))
                    if let ratio = value.as(Double.self) { AxisValueLabel { Text(ratio.paceFactor) } }
                }
            }
        }
        .accessibilityLabel("Your tempo across the passage. The dashed line is the written tempo at 100 percent.")
        .accessibilityHidden(compact)
    }
}
