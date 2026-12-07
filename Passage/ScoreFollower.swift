import Foundation

/// A bounded edit-distance window for mistakes, partial chords and ambiguous repeats.
/// Align whole onsets; the resulting score still counts every individual pitch.
struct ScoreFollower {
    struct Attack {
        var pitches: Set<Int>
        let time: TimeInterval
    }

    struct Pairing {
        let target: Int?
        let attack: Int?
    }

    struct Alignment {
        var pairs: [Pairing] = []
        var cost = 0.0
        var timingError = 0.0
        var errors = 0
        var exact = 0
        var edits = 0
        var targets = 0

        func preferred(to other: Self) -> Bool {
            // A consistent beat can distinguish two similar repeated chords.
            // Each timestamp carries at most a quarter of one pitch-edit decision.
            let difference = (cost - other.cost) + 0.25 * (timingError - other.timingError)
            if abs(difference) > 0.000001 { return difference < 0 }
            if exact != other.exact { return exact > other.exact }
            if errors != other.errors { return errors < other.errors }
            if edits != other.edits { return edits < other.edits }
            return timingError + 0.001 < other.timingError
        }

        func appending(target: Int?, attack: Int?, expected: Set<Int>, played: Set<Int>, timing: Double = 0) -> Self {
            var result = self
            result.pairs.append(Pairing(target: target, attack: attack))
            let width = max(expected.count, played.count)
            let wrong = width - expected.intersection(played).count
            // Skipping a three-note chord shifts the sequence by one onset, just
            // like skipping a single note. Its three misses still count in accuracy.
            result.cost += Double(wrong) / Double(max(1, width))
            result.errors += wrong
            result.timingError += timing
            if target != nil { result.targets += 1 }
            if target == nil || attack == nil { result.edits += 1 }
            else if expected == played { result.exact += 1 }
            return result
        }
    }

    static let capacity = 6
    let start: Int
    let scoreBefore: LearnScore
    let hitsBefore: Int
    private let expected: [Set<Int>]
    private let estimatedTimes: [Double]?
    private(set) var attacks: [Attack] = []
    private var hadRelease = false

    init(at index: Int, steps: [ScoreStep], score: LearnScore, hits: Int, tempo: ScoreTempoMap, pace: PlayerPace) {
        start = index
        scoreBefore = score
        hitsBefore = hits
        let span = steps[index...].prefix(Self.capacity + 2)
        estimatedTimes = pace.predictedTime(at: steps[index].beat, tempo: tempo).map { startTime in
            let startSeconds = tempo.seconds(atBeat: steps[index].beat)
            return span.map { startTime + (tempo.seconds(atBeat: $0.beat) - startSeconds) / pace.guideRate }
        }
        expected = span.map { Set($0.notes.map(\.pitch)) }
    }

    mutating func append(_ pitches: Set<Int>, at time: TimeInterval) {
        attacks.append(Attack(pitches: pitches, time: time))
        hadRelease = false
    }

    mutating func collect(_ pitch: Int, at time: TimeInterval, chordWindow: TimeInterval) {
        if let last = attacks.last, !hadRelease, time - last.time < chordWindow, !last.pitches.contains(pitch) {
            attacks[attacks.count - 1].pitches.insert(pitch)
        } else { append([pitch], at: time) }
    }

    mutating func release(_ pitch: Int) {
        if attacks.last?.pitches.contains(pitch) == true { hadRelease = true }
    }

    private func timingError(_ time: TimeInterval, at target: Int) -> Double {
        guard let times = estimatedTimes, time.isFinite else { return 0 }
        guard times.count > 1 else { return 0 }
        let neighbor = target == 0 ? 1 : target - 1
        let spacing = max(0.06, abs(times[target] - times[neighbor]))
        return min(1, abs(time - times[target]) / spacing)
    }

    /// MIDI sends a chord one key at a time. A literal match can still be the
    /// beginning of a larger nearby chord after a clearly recognizable bass note.
    var mayBeBuildingLaterChord: Bool {
        guard attacks.count >= 2, let last = attacks.last else { return false }
        let preceding = attacks[attacks.count - 2].pitches
        return expected.indices.dropFirst().contains { j in
            expected[j - 1] == preceding && last.pitches.isStrictSubset(of: expected[j])
        }
    }

    func direct() -> Alignment {
        var path = Alignment()
        for (i, attack) in attacks.enumerated() {
            if i < expected.count {
                path = path.appending(target: i, attack: i, expected: expected[i], played: attack.pitches,
                                      timing: timingError(attack.time, at: i))
            } else {
                path = path.appending(target: nil, attack: i, expected: [], played: attack.pitches)
            }
        }
        return path
    }

    /// The score may continue past this window. Choose a prefix, never penalize its unseen suffix.
    func confirmed(strict: Bool) -> Alignment? {
        guard attacks.count >= 2 else { return nil }
        let count = min(expected.count, attacks.count + 2)
        var row = [Alignment()]
        for j in 0..<count {
            row.append(row[j].appending(target: j, attack: nil, expected: expected[j], played: []))
        }
        for (i, attack) in attacks.enumerated() {
            var next = [row[0].appending(target: nil, attack: i, expected: [], played: attack.pitches)]
            for j in 0..<count {
                var best = row[j].appending(target: j, attack: i, expected: expected[j], played: attack.pitches,
                                                 timing: timingError(attack.time, at: j))
                let extra = row[j + 1].appending(target: nil, attack: i, expected: [], played: attack.pitches)
                if extra.preferred(to: best) { best = extra }
                let missed = next[j].appending(target: j, attack: nil, expected: expected[j], played: [])
                if missed.preferred(to: best) { best = missed }
                next.append(best)
            }
            row = next
        }

        let straight = direct()
        // In an ambiguous repeated pattern, keep the literal order. Otherwise the
        // nearest equally good continuation wins, without jumping across a phrase.
        var best = straight
        for candidate in row.dropFirst() where candidate.preferred(to: best) { best = candidate }
        var tail: [Set<Int>] = []
        for pair in best.pairs.reversed() {
            guard let i = pair.attack, let j = pair.target, attacks[i].pitches == expected[j] else { break }
            tail.append(expected[j])
        }
        if tail.count >= 2 {
            if Set(tail).count > 1 || tail.count >= 3 { return best }
            // Repeated waltz chords offer little pitch evidence. A second full
            // chord at the learned spacing can corroborate a cheaper alignment.
            if let times = estimatedTimes, best.exact > straight.exact {
                let spacing = times[best.targets - 1] - times[best.targets - 2]
                let performed = attacks[attacks.count - 1].time - attacks[attacks.count - 2].time
                if abs(spacing - performed) <= max(0.025, 0.20 * spacing) { return best }
            }
        }
        if !strict, !tail.isEmpty {
            // The literal next note confirms a substitution. Replaying the previous
            // target after an extra confirms an insertion before the cursor can run away.
            if best.edits == 0 || best.targets < attacks.count { return best }
        }
        return nil
    }
}
