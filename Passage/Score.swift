import Foundation

enum Hand: String, CaseIterable, Codable, Sendable {
    case left, right
}

struct ScoreNote: Codable, Equatable, Sendable {
    let pitch: Int
    let hand: Hand
    /// Duration in quarter-note beats.
    let duration: Double
    private(set) var velocity: Int? = nil
}

struct ScoreStep: Codable, Equatable, Sendable {
    /// Absolute onset in quarter-note beats.
    let beat: Double
    let notes: [ScoreNote]
    let bar: Int
}

struct ScoreMeter: Codable, Equatable, Sendable {
    let beat: Double
    let bar: Int
    let numerator: Int
    let denominator: Int

    static let commonTime = ScoreMeter(beat: 0, bar: 1, numerator: 4, denominator: 4)
    var measureLength: Double { Double(numerator) * 4 / Double(denominator) }
    var pulseLength: Double {
        if denominator == 8, [6, 9, 12].contains(numerator) { return 1.5 }
        return 4 / Double(denominator)
    }
}

struct ScoreTempo: Codable, Equatable, Sendable {
    let beat: Double
    /// Quarter notes per minute, starting at this beat.
    let bpm: Double
}

struct ScoreKeySignature: Codable, Equatable, Sendable {
    let beat: Double
    /// Number of sharps (positive) or flats (negative) in the written signature.
    let fifths: Int
    let isMinor: Bool

    private static let majorTonics = ["C♭", "G♭", "D♭", "A♭", "E♭", "B♭", "F", "C", "G", "D", "A", "E", "B", "F♯", "C♯"]
    private static let minorTonics = ["A♭", "E♭", "B♭", "F", "C", "G", "D", "A", "E", "B", "F♯", "C♯", "G♯", "D♯", "A♯"]

    var name: String {
        guard (-7...7).contains(fifths) else { return "Unknown key" }
        if isMinor { return Self.minorTonics[fifths + 7] + " minor" }
        return Self.majorTonics[fifths + 7] + " major"
    }

    func contains(pitch: Int) -> Bool {
        guard (-7...7).contains(fifths) else { return false }
        // Relative major and minor use the same seven written pitch classes.
        let majorTonic = fifths * 7
        let distance = (pitch % 12 - majorTonic) % 12
        switch (distance + 12) % 12 {
        case 0, 2, 4, 5, 7, 9, 11: return true
        default: return false
        }
    }
}

struct ScorePedal: Codable, Equatable, Sendable {
    let beat: Double
    let down: Bool
}

/// Caches the elapsed time at each change so a moving piano roll can seek in either direction.
struct ScoreTempoMap {
    private struct Segment {
        let beat: Double
        let seconds: Double
        let bpm: Double
    }

    private let segments: [Segment]

    init(bpm: Double, changes: [ScoreTempo]?) {
        var knots = [Segment(beat: 0, seconds: 0, bpm: bpm > 0 && bpm.isFinite ? bpm : 120)]
        for change in (changes ?? []).sorted(by: { $0.beat < $1.beat }) {
            guard change.beat >= 0, change.beat.isFinite, change.bpm > 0, change.bpm.isFinite else { continue }
            let previous = knots[knots.count - 1]
            if change.beat == previous.beat {
                knots[knots.count - 1] = Segment(beat: change.beat, seconds: previous.seconds, bpm: change.bpm)
            } else if change.bpm != previous.bpm {
                let elapsed = previous.seconds + (change.beat - previous.beat) * 60 / previous.bpm
                knots.append(Segment(beat: change.beat, seconds: elapsed, bpm: change.bpm))
            }
        }
        segments = knots
    }

    private func segment(at value: Double, along axis: KeyPath<Segment, Double>) -> Segment {
        var low = 0
        var high = segments.count
        while low < high {
            let mid = (low + high) / 2
            if segments[mid][keyPath: axis] <= value { low = mid + 1 } else { high = mid }
        }
        return segments[max(0, low - 1)]
    }

    func bpm(atBeat beat: Double) -> Double { segment(at: beat, along: \.beat).bpm }

    func seconds(atBeat beat: Double, speed: Double = 1) -> Double {
        let s = segment(at: beat, along: \.beat)
        return (s.seconds + (beat - s.beat) * 60 / s.bpm) / speed
    }

    func beat(atSeconds seconds: Double, speed: Double = 1) -> Double {
        let elapsed = seconds * speed
        let s = segment(at: elapsed, along: \.seconds)
        return s.beat + (elapsed - s.seconds) * s.bpm / 60
    }
}

struct PracticeScore: Codable, Equatable, Sendable {
    let title: String
    let subtitle: String
    /// Quarter notes per minute.
    let bpm: Double
    let steps: [ScoreStep]
    /// Meter changes in ascending beat order. Scores without changes default to 4/4.
    private(set) var meters: [ScoreMeter]? = nil
    /// End of the written piece, including any final rests.
    private(set) var endBeat: Double? = nil
    private(set) var tempos: [ScoreTempo]? = nil
    private(set) var pickup: Bool? = nil
    private(set) var pedals: [ScorePedal]? = nil
    /// Declared key changes in ascending beat order. Some MIDI files omit the signature.
    private(set) var keySignatures: [ScoreKeySignature]? = nil

    var tempoMap: ScoreTempoMap { ScoreTempoMap(bpm: bpm, changes: tempos) }
    func bpm(atBeat beat: Double) -> Double { tempoMap.bpm(atBeat: beat) }

    func keySignatureIndex(atBeat beat: Double) -> Int? {
        guard let keySignatures else { return nil }
        let beat = max(0, beat)
        var low = 0
        var high = keySignatures.count
        while low < high {
            let mid = (low + high) / 2
            if keySignatures[mid].beat <= beat { low = mid + 1 } else { high = mid }
        }
        return low > 0 ? low - 1 : nil
    }

    func keySignature(atBeat beat: Double) -> ScoreKeySignature? {
        guard let index = keySignatureIndex(atBeat: beat) else { return nil }
        return keySignatures?[index]
    }

    func startBeat(ofBar bar: Int) -> Double {
        let bar = max(1, bar)
        let segment = meters?.last(where: { $0.bar <= bar }) ?? .commonTime
        return segment.beat + Double(bar - segment.bar) * segment.measureLength
    }

    func bar(atBeat beat: Double) -> Int {
        let segment = meters?.last(where: { $0.beat <= max(0, beat) }) ?? .commonTime
        return min(65_536, segment.bar + Int(floor(max(0, beat - segment.beat) / segment.measureLength)))
    }

    func pulseLength(atBeat beat: Double) -> Double {
        let segment = meters?.last(where: { $0.beat <= max(0, beat) }) ?? .commonTime
        if pickup == true, segment.bar == 1, segment.numerator == 3, segment.denominator == 8,
           let following = meters?.dropFirst().first, following.numerator == 12, following.denominator == 8 {
            return 1.5
        }
        return segment.pulseLength
    }

    static let demo: PracticeScore = {
        var steps = [ScoreStep]()

        func play(_ bar: Int, _ offset: Double, left: [Int] = [], right: [Int] = [],
                  bassLength: Double = 1.5, melodyLength: Double = 0.8) {
            let bass = left.map { ScoreNote(pitch: $0, hand: .left, duration: bassLength) }
            let melody = right.map { ScoreNote(pitch: $0, hand: .right, duration: melodyLength) }
            steps.append(ScoreStep(beat: Double(bar - 1) * 4 + offset, notes: bass + melody, bar: bar))
        }

        // An original D minor study. The second four bars vary the opening phrase.
        play(1, 0, left: [50], right: [62], melodyLength: 1.3)
        play(1, 1.5, right: [65], melodyLength: 0.4)
        play(1, 2, left: [57], right: [69], melodyLength: 1.3)
        play(1, 3.5, right: [67], melodyLength: 0.4)
        play(2, 0, left: [46], right: [62, 65], melodyLength: 1.8)
        play(2, 2, left: [53], right: [64])
        play(2, 3, right: [62])
        play(3, 0, left: [48], right: [64, 67], melodyLength: 1.3)
        play(3, 1.5, right: [69], melodyLength: 0.4)
        play(3, 2, left: [55], right: [67])
        play(3, 3, right: [64])
        play(4, 0, left: [45, 57], right: [61, 64], bassLength: 2.8, melodyLength: 1.8)
        play(4, 2, right: [69], melodyLength: 1.8)
        play(5, 0, left: [50], right: [65], melodyLength: 1.3)
        play(5, 1.5, right: [69], melodyLength: 0.4)
        play(5, 2, left: [57], right: [74], melodyLength: 1.3)
        play(5, 3.5, right: [72], melodyLength: 0.4)
        play(6, 0, left: [43, 55], right: [67, 70], melodyLength: 1.8)
        play(6, 2, left: [50], right: [69])
        play(6, 3, right: [65])
        play(7, 0, left: [46], right: [62, 65], melodyLength: 1.3)
        play(7, 1.5, right: [64], melodyLength: 0.4)
        play(7, 2, left: [45], right: [61, 64])
        play(7, 3, right: [69])
        play(8, 0, left: [50, 57], right: [62, 65], bassLength: 3.7, melodyLength: 3.7)

        return PracticeScore(title: "Harbor Lights", subtitle: "Original piano study",
                             bpm: 88, steps: steps, endBeat: 32,
                             keySignatures: [ScoreKeySignature(beat: 0, fifths: -1, isMinor: true)])
    }()
}
