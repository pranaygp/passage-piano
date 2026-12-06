import SwiftUI

/// Indexed once when the editor opens. A prefix of maximum note ends keeps sustained notes visible
/// across the left edge without walking the entire score during a pinch or scroll.
@MainActor
final class RangeEditorData: ObservableObject {
    let timeline: PracticeTimeline
    let score: PracticeScore
    let hands: Hands
    let pitchRange: ClosedRange<Int>
    private let latestEnds: [Double]

    init(score: PracticeScore, count: Int, hands: Hands) {
        self.score = score
        self.hands = hands
        timeline = PracticeTimeline(score: score, barCount: count, hands: hands)
        var low = 127, high = 0, latest = 0.0
        var ends: [Double] = []
        ends.reserveCapacity(score.steps.count)
        for step in score.steps {
            for note in step.notes {
                low = min(low, note.pitch)
                high = max(high, note.pitch)
                latest = max(latest, step.beat + note.duration)
            }
            ends.append(latest)
        }
        latestEnds = ends
        let middle = (low + high) / 2
        pitchRange = max(0, min(low - 1, middle - 6))...min(127, max(high + 1, middle + 6))
    }

    func visibleSteps(in beats: Range<Double>) -> ArraySlice<ScoreStep> {
        var low = 0, high = latestEnds.count
        while low < high {
            let mid = (low + high) / 2
            if latestEnds[mid] <= beats.lowerBound { low = mid + 1 } else { high = mid }
        }
        let first = low
        high = latestEnds.count
        while low < high {
            let mid = (low + high) / 2
            if score.steps[mid].beat < beats.upperBound { low = mid + 1 } else { high = mid }
        }
        return score.steps[first..<low]
    }
}

struct RangeNoteRoll: View {
    let data: RangeEditorData
    let viewport: TimelineViewport
    let startCut: Double?
    let endCut: Double?

    var body: some View {
        Canvas(opaque: true) { context, size in
            let timeline = data.timeline, score = data.score
            let visible = timeline.beat(atFraction: viewport.lower)..<timeline.beat(atFraction: viewport.upper)
            let bars = timeline.bars(for: visible)
            let steps = data.visibleSteps(in: visible)
            func x(_ beat: Double) -> CGFloat {
                CGFloat(viewport.local(at: timeline.fraction(atBeat: beat))) * size.width
            }
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Studio.canvasInk))
            for bar in bars {
                let beats = timeline.beats(for: bar...bar)
                let left = x(beats.lowerBound), right = x(beats.upperBound)
                if right - left > 66 {
                    var beat = beats.lowerBound + score.pulseLength(atBeat: beats.lowerBound)
                    while beat < beats.upperBound {
                        let x = x(beat)
                        context.fill(Path(CGRect(x: x, y: 0, width: 0.7, height: size.height)), with: .color(.white.opacity(0.13)))
                        beat += score.pulseLength(atBeat: beat)
                    }
                }
                context.fill(Path(CGRect(x: left, y: 0, width: 1, height: size.height)), with: .color(.white.opacity(0.32)))
            }

            var low = 127, high = 0
            for step in steps {
                for note in step.notes where data.hands.includes(note.hand) && step.beat + note.duration > visible.lowerBound {
                    low = min(low, note.pitch)
                    high = max(high, note.pitch)
                }
            }
            let mid = (low + high) / 2
            let pitches = high >= low ? max(0, min(low - 2, mid - 8))...min(127, max(high + 2, mid + 8)) : data.pitchRange
            let top: CGFloat = 20
            let slot = max(1, (size.height - top - 8) / CGFloat(pitches.count))
            for step in steps {
                let left = x(step.beat)
                for note in step.notes {
                    guard pitches.contains(note.pitch) else { continue }
                    let end = x(step.beat + note.duration)
                    guard end > 0 else { continue }
                    let y = top + CGFloat(pitches.upperBound - note.pitch) * slot
                    let rect = CGRect(x: max(-2, left), y: y, width: max(1.4, min(size.width + 2, end) - max(-2, left) - 0.7),
                                      height: max(1.4, slot * 0.8))
                    let path = Path(roundedRect: rect, cornerRadius: min(2, rect.height / 3))
                    let enabled = data.hands.includes(note.hand)
                    context.fill(path, with: .color(Studio.color(note.hand).opacity(enabled ? 0.95 : 0.26)))
                    if enabled && (step.beat == startCut || step.beat == endCut) {
                        context.stroke(path, with: .color(.white), lineWidth: 1.5)
                    }
                    if enabled, rect.width >= 25, slot >= 10 {
                        context.draw(Text(noteName(note.pitch)).font(.system(size: min(12, slot * 0.73), weight: .semibold))
                            .foregroundStyle(Studio.canvasInk), at: CGPoint(x: rect.midX, y: rect.midY))
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }
}
