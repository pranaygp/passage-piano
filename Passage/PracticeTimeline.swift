import Foundation

/// The viewport occupies part of a normalized song overview. All pan deltas are in viewport widths.
struct TimelineViewport: Equatable {
    let lower: Double
    let span: Double
    var upper: Double { lower + span }

    init(lower: Double = 0, span: Double = 1) {
        self.span = min(1, max(Double.ulpOfOne * 8, span.isFinite ? span : 1))
        self.lower = min(1 - self.span, max(0, lower.isFinite ? lower : 0))
    }

    func global(at localFraction: Double) -> Double {
        lower + span * min(1, max(0, localFraction))
    }

    /// Offscreen boundaries deliberately map outside 0...1, so they can be clipped or hidden.
    func local(at globalFraction: Double) -> Double { (globalFraction - lower) / span }

    func zoomed(by factor: Double, around localFraction: Double, minimumSpan: Double) -> Self {
        guard factor.isFinite, factor > 0 else { return self }
        let anchor = min(1, max(0, localFraction))
        let newSpan = min(1, max(minimumSpan, span / factor))
        return Self(lower: global(at: anchor) - anchor * newSpan, span: newSpan)
    }

    func panned(by viewportWidths: Double) -> Self {
        guard viewportWidths.isFinite else { return self }
        return Self(lower: lower + viewportWidths * span, span: span)
    }
}

/// Maps the equal-width printed bars to real quarter-note beats. Onsets are sorted, unique attacks
/// from the enabled hands. A chord is one boundary. An end boundary excludes the attack at that beat.
struct PracticeTimeline {
    enum Edge { case start, end }

    let barCount: Int
    let endBeat: Double
    let onsets: [Double]
    let minimumViewportSpan: Double
    private let barStarts: [Double]
    private let boundaries: [Double]

    init(score: PracticeScore, barCount: Int, hands: Hands = .both) {
        let count = min(65_536, max(1, barCount))
        self.barCount = count
        var starts = [Double]()
        starts.reserveCapacity(count + 1)
        let meters = score.meters ?? []
        var meter = ScoreMeter.commonTime
        var nextMeter = meters.startIndex
        for bar in 1...(count + 1) {
            while nextMeter < meters.count, meters[nextMeter].bar <= bar {
                meter = meters[nextMeter]
                nextMeter += 1
            }
            starts.append(meter.beat + Double(bar - meter.bar) * meter.measureLength)
        }
        let lastStart = starts[count - 1]
        let writtenEnd = score.writtenEndBeat
        let end = writtenEnd > lastStart ? min(writtenEnd, starts[count]) : starts[count]
        starts[count] = end
        endBeat = end
        barStarts = starts

        let attacks = score.steps.compactMap { step -> Double? in
            guard step.beat >= 0, step.beat < end, step.notes.contains(where: { hands.includes($0.hand) }) else { return nil }
            return step.beat
        }.sorted()
        var unique = [Double]()
        unique.reserveCapacity(attacks.count)
        for beat in attacks where beat != unique.last { unique.append(beat) }
        onsets = unique
        var edges = unique
        if edges.first != 0 { edges.insert(0, at: 0) }
        edges.append(end)
        boundaries = edges
        // Allow even unusually close attacks to be separated on screen. Sparse scores can zoom
        // to a quarter of a bar, and the shortest interval can always occupy a useful fraction.
        let widestBar = zip(starts, starts.dropFirst()).reduce(0.0) { max($0, $1.1 - $1.0) }
        let shortestGap = zip(edges, edges.dropFirst()).reduce(Double.infinity) { min($0, $1.1 - $1.0) }
        minimumViewportSpan = min(0.25, 8 * shortestGap / widestBar) / Double(count)
    }

    func beat(atFraction fraction: Double) -> Double {
        if fraction >= 1 { return endBeat }
        let position = max(0, fraction.isFinite ? fraction : 0) * Double(barCount)
        let index = min(barCount - 1, Int(position))
        return barStarts[index] + (position - Double(index)) * (barStarts[index + 1] - barStarts[index])
    }

    func fraction(atBeat beat: Double) -> Double {
        if beat >= endBeat { return 1 }
        let beat = max(0, beat.isFinite ? beat : 0)
        let index = barIndex(at: beat)
        let inBar = (beat - barStarts[index]) / (barStarts[index + 1] - barStarts[index])
        return (Double(index) + inBar) / Double(barCount)
    }

    func beats(for bars: ClosedRange<Int>) -> Range<Double> {
        let first = min(barCount, max(1, bars.lowerBound))
        let last = min(barCount, max(first, bars.upperBound))
        return barStarts[first - 1]..<barStarts[last]
    }

    func bars(for beats: Range<Double>) -> ClosedRange<Int> {
        let first = barIndex(at: beats.lowerBound) + 1
        let last = barIndex(at: beats.upperBound.nextDown) + 1
        return first...max(first, last)
    }

    func onset(before beat: Double) -> Double? {
        let index = onsets.lowerBound(beat)
        return index > 0 ? onsets[index - 1] : nil
    }

    func onset(atOrAfter beat: Double) -> Double? {
        let index = onsets.lowerBound(beat)
        return index < onsets.count ? onsets[index] : nil
    }

    func onset(after beat: Double) -> Double? { onset(atOrAfter: beat.nextUp) }

    func adjusting(_ edge: Edge, of beats: Range<Double>, to proposedBeat: Double) -> Range<Double> {
        let snapped = nearestBoundary(to: proposedBeat)
        switch edge {
        case .start:
            // Leave one playable attack before the existing exclusive end when possible.
            let lastStart = onset(before: beats.upperBound) ?? 0
            return min(lastStart, snapped)..<beats.upperBound
        case .end:
            guard let first = onset(atOrAfter: beats.lowerBound) else { return beats.lowerBound..<endBeat }
            let firstEnd = onset(after: first) ?? endBeat
            return beats.lowerBound..<max(firstEnd, snapped)
        }
    }

    func nudging(_ edge: Edge, of beats: Range<Double>, by steps: Int) -> Range<Double> {
        guard steps != 0 else { return beats }
        let current = edge == .start ? beats.lowerBound : beats.upperBound
        let distance = min(boundaries.count, max(-boundaries.count, steps))
        let index = distance > 0
            ? boundaries.lowerBound(current.nextUp) + distance - 1
            : boundaries.lowerBound(current) + distance
        let target = boundaries[min(boundaries.count - 1, max(0, index))]
        return adjusting(edge, of: beats, to: target)
    }

    /// Translate a note-snapped phrase without losing a chord at either end of the song.
    func moving(_ beats: Range<Double>, toStartBeat proposedBeat: Double) -> Range<Double> {
        let original = onsets.lowerBound(beats.lowerBound)
        let count = onsets.lowerBound(beats.upperBound) - original
        guard count > 0 else {
            let duration = min(endBeat, beats.upperBound - beats.lowerBound)
            let start = min(endBeat - duration, max(0, proposedBeat))
            return start..<(start + duration)
        }
        let proposed = nearestBoundary(to: proposedBeat)
        let first = min(onsets.count - count, onsets.lowerBound(proposed))
        if first == original {
            if first == 0, proposed == 0 { return 0..<beats.upperBound }
            return beats
        }
        let next = first + count
        let start = proposed == 0 && first == 0 ? 0 : onsets[first]
        let end = next < onsets.count ? onsets[next] : endBeat
        return start..<end
    }

    private func barIndex(at beat: Double) -> Int {
        min(barCount - 1, max(0, barStarts.lowerBound(beat.nextUp) - 1))
    }

    private func nearestBoundary(to beat: Double) -> Double {
        let index = boundaries.lowerBound(beat)
        if index == 0 { return boundaries[0] }
        if index == boundaries.count { return endBeat }
        let before = boundaries[index - 1], after = boundaries[index]
        // Across meter changes or a short pickup, equal beat distances can have different widths.
        let position = fraction(atBeat: beat)
        return position - fraction(atBeat: before) <= fraction(atBeat: after) - position ? before : after
    }
}

private extension Array where Element == Double {
    /// Index of the first value greater than or equal to the target, or endIndex.
    func lowerBound(_ target: Double) -> Int {
        var low = 0, high = count
        while low < high {
            let mid = low + (high - low) / 2
            if self[mid] < target { low = mid + 1 } else { high = mid }
        }
        return low
    }
}
