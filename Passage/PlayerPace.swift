import Foundation

struct PacePoint: Codable, Equatable {
    let beat: Double
    let speedRatio: Double
    let segment: Int
}

struct PaceReport: Codable, Equatable {
    let speedRatio: Double?
    let averageBPM: Double?
    let steadyFraction: Double?
    /// Fractional change from the first to the last third of the measured passage.
    let endingChangeRatio: Double?
    let points: [PacePoint]
    let intervalCount: Int
    let skippedPauses: Int
    let correctNotes: Int
    let scoredNotes: Int
    var targetNotes: Int? = nil
    var extraNotes: Int? = nil
    var accuracy: Int? {
        scoredNotes > 0 ? Int((100 * Double(correctNotes) / Double(scoredNotes)).rounded()) : nil
    }
}

private struct PaceInterval: Codable, Equatable {
    let midpoint: Double
    let writtenSeconds: Double
    let playedSeconds: Double
    let pulses: Double
    let segment: Int
    var ratio: Double { writtenSeconds / playedSeconds }
}

/// Persist musical measurements, never a wall-clock timestamp from a previous session.
struct PaceState: Codable, Equatable {
    fileprivate var intervals: [PaceInterval] = []
    fileprivate var skippedPauses = 0
    fileprivate var initialCorrect = 0
    fileprivate var initialAttempts = 0
    fileprivate var initialTargets = 0
    fileprivate var initialExtras = 0
    fileprivate(set) var liveRatio: Double?
    fileprivate var seed: Double?
    fileprivate(set) var previous: PaceReport?

    var hasProgress: Bool {
        !intervals.isEmpty || skippedPauses > 0 || previous != nil || seed != nil || initialAttempts > 0
    }
}

struct PlayerPace {
    private(set) var state: PaceState
    private var anchor: (beat: Double, time: TimeInterval)?
    private var recent: [Double] = []
    private var segment: Int

    init(restoring state: PaceState = PaceState()) {
        self.state = state
        segment = (state.intervals.last?.segment ?? -1) + 1
    }

    var guideRate: Double { state.liveRatio ?? state.seed ?? 1 }

    func predictedTime(at beat: Double, tempo: ScoreTempoMap) -> TimeInterval? {
        guard let anchor, let rate = state.liveRatio, recent.count >= 2 else { return nil }
        return anchor.time + (tempo.seconds(atBeat: beat) - tempo.seconds(atBeat: anchor.beat)) / rate
    }

    mutating func startPass(seed: Double? = nil, previous: PaceReport? = nil,
                            initialCorrect: Int = 0, initialAttempts: Int = 0,
                            initialTargets: Int = 0, initialExtras: Int = 0) {
        self = PlayerPace()
        state.seed = seed
        state.previous = previous
        state.initialCorrect = initialCorrect
        state.initialAttempts = initialAttempts
        state.initialTargets = initialTargets
        state.initialExtras = initialExtras
    }

    /// Keep completed measurements on both sides of a pause, without timing across it.
    mutating func breakContinuity() {
        if anchor != nil { segment += 1 }
        anchor = nil
        recent.removeAll(keepingCapacity: true)
    }

    mutating func observe(beat: Double, at time: TimeInterval, score: PracticeScore, tempo: ScoreTempoMap) {
        guard time.isFinite, beat.isFinite else { return }
        guard let previous = anchor else { anchor = (beat, time); return }
        guard beat > previous.beat, time > previous.time else { return }

        let written = tempo.seconds(atBeat: beat) - tempo.seconds(atBeat: previous.beat)
        let played = time - previous.time
        // Join closely spaced ornaments into a longer interval; tiny input jitter should
        // not become an enormous tempo swing or a separate point on the chart.
        guard written >= 0.10, played >= 0.065 else { return }
        let ratio = written / played
        let pauseLimit = recent.count >= 2 ? max(3, written / guideRate * 3.5) : max(8, written * 8)
        if played > pauseLimit || !(0.04...8).contains(ratio) {
            if played > pauseLimit { state.skippedPauses += 1 }
            breakContinuity()
            anchor = (beat, time)
            return
        }
        let pulses = score.pulses(from: previous.beat, to: beat)
        state.intervals.append(PaceInterval(midpoint: (previous.beat + beat) / 2,
                                            writtenSeconds: written, playedSeconds: played,
                                            pulses: pulses, segment: segment))
        anchor = (beat, time)
        recent.append(ratio)
        if recent.count > 3 { recent.removeFirst() }
        guard recent.count >= 2 else { return }

        let sorted = recent.sorted()
        let candidate: Double
        if sorted.count == 2 {
            // Two contradictory early intervals aren't enough evidence to set the backing tempo.
            guard sorted[1] < sorted[0] * 1.8 else { return }
            candidate = sqrt(sorted[0] * sorted[1])
        } else {
            candidate = sorted[1]
        }
        if let current = state.liveRatio {
            // A short grace note gets less say than a full pulse. A median of the
            // three most recent observations keeps a single hesitation from steering.
            let weight = 1 - pow(0.35, min(2, max(0.4, pulses)))
            state.liveRatio = exp(log(current) + weight * log(candidate / current))
        } else {
            state.liveRatio = candidate
        }
    }

    func report(correct: Int, scored: Int, targets: Int? = nil, extras: Int? = nil) -> PaceReport {
        let intervals = state.intervals
        let count = intervals.count
        let correctNotes = max(0, correct - state.initialCorrect)
        let scoredNotes = max(0, scored - state.initialAttempts)
        let targetNotes = targets.map { max(0, $0 - state.initialTargets) }
        let extraNotes = extras.map { max(0, $0 - state.initialExtras) }
        guard count >= 2 else {
            return PaceReport(speedRatio: nil, averageBPM: nil, steadyFraction: nil, endingChangeRatio: nil,
                              points: [], intervalCount: count, skippedPauses: state.skippedPauses,
                              correctNotes: correctNotes, scoredNotes: scoredNotes, targetNotes: targetNotes, extraNotes: extraNotes)
        }

        let totalWritten = intervals.reduce(0) { $0 + $1.writtenSeconds }
        let totalPlayed = intervals.reduce(0) { $0 + $1.playedSeconds }
        let ratio = totalWritten / totalPlayed
        let pulses = intervals.reduce(0) { $0 + $1.pulses }
        var steadyWritten = 0.0, firstPlayed = 0.0, lastPlayed = 0.0
        let third = totalWritten / 3
        var position = 0.0
        var points: [PacePoint] = []
        // Bucket dense passages by measured score duration. Preserve discontinuities in the line.
        var bucket = -1, bucketSegment = -1
        var groupWritten = 0.0, groupPlayed = 0.0, groupBeat = 0.0
        func appendGroup() {
            guard groupWritten > 0 else { return }
            points.append(PacePoint(beat: groupBeat / groupWritten, speedRatio: groupWritten / groupPlayed,
                                    segment: bucketSegment))
        }

        for interval in intervals {
            let end = position + interval.writtenSeconds
            if abs(interval.ratio / ratio - 1) <= 0.1 { steadyWritten += interval.writtenSeconds }
            firstPlayed += max(0, min(end, third) - position) / interval.ratio
            lastPlayed += max(0, end - max(position, totalWritten - third)) / interval.ratio

            let nextBucket = Int((position + interval.writtenSeconds / 2) / totalWritten * 48)
            if nextBucket != bucket || interval.segment != bucketSegment {
                appendGroup()
                bucket = nextBucket
                bucketSegment = interval.segment
                groupWritten = 0; groupPlayed = 0; groupBeat = 0
            }
            groupWritten += interval.writtenSeconds
            groupPlayed += interval.playedSeconds
            groupBeat += interval.midpoint * interval.writtenSeconds
            position = end
        }
        appendGroup()
        return PaceReport(speedRatio: ratio, averageBPM: 60 * pulses / totalPlayed,
                          steadyFraction: count >= 3 ? steadyWritten / totalWritten : nil,
                          endingChangeRatio: count >= 4 ? firstPlayed / lastPlayed - 1 : nil,
                          points: points, intervalCount: count, skippedPauses: state.skippedPauses,
                          correctNotes: correctNotes, scoredNotes: scoredNotes, targetNotes: targetNotes, extraNotes: extraNotes)
    }
}

private extension PracticeScore {
    /// Meter changes can alter the written pulse inside an observed interval (for example 12/8 → 3/4).
    func pulses(from start: Double, to end: Double) -> Double {
        var position = start
        var total = 0.0
        for meter in meters ?? [] where meter.beat > start && meter.beat < end {
            total += (meter.beat - position) / pulseLength(atBeat: position)
            position = meter.beat
        }
        return total + (end - position) / pulseLength(atBeat: position)
    }
}
