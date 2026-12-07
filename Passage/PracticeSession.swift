import Foundation
import Combine

enum PracticeMode: String, CaseIterable, Codable {
    case learn = "Learn"
    case inTime = "In Time"
    case listen = "Listen"
}

enum Hands: String, CaseIterable, Codable {
    case both = "Both", left = "Left", right = "Right"

    var otherHand: Hand? {
        switch self { case .left: .right; case .right: .left; case .both: nil }
    }

    func includes(_ hand: Hand) -> Bool {
        self == .both || (self == .left && hand == .left) || (self == .right && hand == .right)
    }
}

struct PracticeSettings: Codable, Equatable {
    var mode: PracticeMode = .learn
    var hands: Hands = .both
    var firstBar = 1
    var lastBar = 2
    var repeats = false
    var speed = 0.5
    var allowIncorrectNotes = false
    /// Optional absolute quarter-beat cuts within the first and last selected measures.
    var startBeat: Double? = nil
    var endBeat: Double? = nil
    var playsOtherHand = false
    var showsOtherHand = false
}

extension PracticeSettings {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        mode = try values.decode(PracticeMode.self, forKey: .mode)
        hands = try values.decode(Hands.self, forKey: .hands)
        firstBar = try values.decode(Int.self, forKey: .firstBar)
        lastBar = try values.decode(Int.self, forKey: .lastBar)
        repeats = try values.decode(Bool.self, forKey: .repeats)
        speed = try values.decode(Double.self, forKey: .speed)
        allowIncorrectNotes = try values.decodeIfPresent(Bool.self, forKey: .allowIncorrectNotes) ?? false
        startBeat = try values.decodeIfPresent(Double.self, forKey: .startBeat)
        endBeat = try values.decodeIfPresent(Double.self, forKey: .endBeat)
        playsOtherHand = try values.decodeIfPresent(Bool.self, forKey: .playsOtherHand) ?? false
        showsOtherHand = try values.decodeIfPresent(Bool.self, forKey: .showsOtherHand) ?? false
    }
}

extension PracticeScore {
    var writtenEndBeat: Double {
        if let endBeat, endBeat.isFinite, endBeat >= 0 { return endBeat }
        return steps.reduce(0) { end, step in max(end, step.beat + (step.notes.map(\.duration).max() ?? 0)) }
    }

    var measureCount: Int { max(bar(atBeat: max(0, writtenEndBeat.nextDown)), steps.last?.bar ?? 1) }

    func normalizeRange(_ value: inout PracticeSettings, barCount: Int, writtenEnd: Double) -> Range<Double> {
        value.firstBar = min(max(1, value.firstBar), barCount)
        value.lastBar = min(max(value.firstBar, value.lastBar), barCount)
        let start = startBeat(ofBar: value.firstBar)
        let nextBar = startBeat(ofBar: value.lastBar + 1)
        let end = value.lastBar == barCount ? max(start, min(nextBar, writtenEnd)) : nextBar
        let firstBarEnd = min(startBeat(ofBar: value.firstBar + 1), end)
        let lastBarStart = startBeat(ofBar: value.lastBar)
        // A bar change, edited MIDI, or legacy bookmark can leave an endpoint outside its own bar.
        if let cut = value.startBeat, !(cut > start && cut < firstBarEnd) { value.startBeat = nil }
        if let cut = value.endBeat, !(cut >= lastBarStart && cut > start && cut < end) { value.endBeat = nil }
        if (value.startBeat ?? start) >= (value.endBeat ?? end) {
            value.startBeat = nil
            value.endBeat = nil
        }
        return (value.startBeat ?? start)..<(value.endBeat ?? end)
    }

    /// Imported and hand-entered scores store attacks in chronological order.
    func firstStepIndex(atOrAfter beat: Double) -> Int {
        var low = 0, high = steps.count
        while low < high {
            let mid = (low + high) / 2
            if steps[mid].beat < beat { low = mid + 1 } else { high = mid }
        }
        return low
    }

    func steps(in range: Range<Double>) -> ArraySlice<ScoreStep> {
        steps[firstStepIndex(atOrAfter: range.lowerBound)..<firstStepIndex(atOrAfter: range.upperBound)]
    }
}

struct LearnScore: Codable, Equatable {
    fileprivate(set) var correct = 0
    fileprivate(set) var mistakes = 0
    // Across a pause, the chord must be played afresh but each pitch earns credit only once.
    fileprivate var creditedPitches: Set<Int>?
    // Older strict-mode bookmarks have no per-attempt target or extra counts.
    private var completedTargets: Int?
    private var extraPitches: Int?

    var attempts: Int { correct + mistakes }
    var percent: Int? { attempts > 0 ? Int((100 * Double(correct) / Double(attempts)).rounded()) : nil }
    var targetNotes: Int { completedTargets ?? 0 }
    var missed: Int { max(0, targetNotes - correct) }
    var extras: Int { extraPitches ?? 0 }

    fileprivate mutating func credit(_ pitch: Int) {
        if creditedPitches == nil { creditedPitches = [] }
        if creditedPitches?.insert(pitch).inserted == true { correct += 1 }
    }

    fileprivate mutating func record(expected: Set<Int>, played: Set<Int>) {
        let hits = expected.intersection(played).count
        correct += hits
        // A wrong key substituting for an expected key counts as one mistake on this attack.
        mistakes += max(expected.count, played.count) - hits
        completedTargets = targetNotes + expected.count
        extraPitches = extras + played.count - hits
    }
}

struct TempoScore: Codable, Equatable {
    fileprivate(set) var correct = 0
    fileprivate(set) var total = 0
    fileprivate(set) var extras = 0
    // Older bookmarks only stored the displayed target. Nearby early and late
    // matches need their identities too, so a reattack cannot claim them twice.
    fileprivate var creditedPitches: Set<Int>?
    fileprivate var stepCredits: [Int: Set<Int>]?

    var percent: Int? {
        guard total > 0 else { return nil }
        return Int((100 * Double(correct) / Double(max(total, correct + extras))).rounded())
    }

    fileprivate mutating func credit(_ pitch: Int, at step: Int) -> Bool {
        if stepCredits == nil { stepCredits = [:] }
        if stepCredits?[step, default: []].insert(pitch).inserted == true {
            correct += 1
            return true
        }
        extras += 1
        return false
    }
}

struct Bookmark: Codable, Equatable {
    let settings: PracticeSettings
    let index: Int
    var learnScore: LearnScore? = nil
    var tempoScore: TempoScore? = nil
    var listenBeat: Double? = nil
    var paceState: PaceState? = nil
}

enum Transport { case ready, playing, paused, finished }

@MainActor
final class PracticeSession: ObservableObject {
    @Published private(set) var score: PracticeScore
    @Published private(set) var settings: PracticeSettings
    @Published private(set) var steps: [ScoreStep] = []
    @Published private(set) var index = 0
    @Published private(set) var transport: Transport = .ready
    private(set) var beat = 0.0
    @Published private(set) var pressed: Set<Int> = []
    @Published private(set) var matched: Set<Int> = []
    @Published private(set) var wrongPitch: Int?
    @Published private(set) var hits = 0
    @Published private(set) var passes = 0
    @Published private(set) var learnScore = LearnScore()
    @Published private(set) var tempoScore = TempoScore()
    @Published private(set) var lastTempoScore: TempoScore?
    @Published private(set) var lastPaceReport: PaceReport?
    private var pace = PlayerPace()
    private var targetOnset: TimeInterval?
    private var timedInputStart = 0.0
    private var lastTimedPaceIndex: Int?
    var livePaceRatio: Double? { pace.state.liveRatio }
    private var clockRate: Double { settings.mode == .learn ? pace.guideRate : settings.speed }
    @Published private(set) var playbackPitches: Set<Int> = []
    private var hardware: Set<Int> = []
    private var touch: Set<Int> = []
    private var timer: AnyCancellable?
    private var anchorBeat = 0.0
    private var anchorTime = 0.0
    private var credited = false
    private var attackPitches: Set<Int> = []
    private var attackStartedAt = 0.0
    private var follower: ScoreFollower?
    // A final wrong attack finishes immediately. One fresh, exact attack can
    // still identify it as an insertion while the player is finishing the phrase.
    private struct TerminalCorrection {
        let scoreBefore: LearnScore
        let paceBefore: PlayerPace
        let extra: Set<Int>
        let expected: Set<Int>
        let beat: Double
        let window: ClosedRange<TimeInterval>
    }
    private var terminalCorrection: TerminalCorrection?
    // A wrong note followed by the requested note can also be two correct notes
    // later in a repeated motif. Keep both readings until the next attack.
    private var ambiguousOnset: (index: Int, time: TimeInterval)?
    private var attackHadRelease = false
    private var attackTimer: Task<Void, Never>?
    private static let chordWindow: TimeInterval = 0.045
    private(set) var barCount = 1
    private(set) var pitchBounds: [Int] = [48, 72]
    var didChange: (() -> Void)?
    var onPulse: ((Bool) -> Void)?
    var onPlaybackKey: ((Int, Bool) -> Void)?
    var onPlaybackPedal: ((Bool) -> Void)?
    var onPlaybackLoop: (() -> Void)?
    private let now: () -> TimeInterval
    private let checkpointInterval: Duration
    private var checkpointTask: Task<Void, Never>?
    private(set) var tempoMap: ScoreTempoMap
    private var phraseSteps: [ScoreStep] = []
    private var otherSteps: [ScoreStep] = []
    private var rollSteps: [ScoreStep] = []
    @Published private(set) var isPlayingLearnGuide = false
    private var learnIntroPending = false
    private var hasAudibleGuide: Bool { settings.playsOtherHand && !otherSteps.isEmpty }
    var hasLearnGuide: Bool {
        settings.mode == .learn && (settings.playsOtherHand || settings.showsOtherHand) && !otherSteps.isEmpty
    }
    private var playbackSteps: [ScoreStep] {
        if settings.mode == .listen { return hasAudibleGuide ? phraseSteps : steps }
        return otherSteps
    }
    var canPlayPhrase: Bool { !steps.isEmpty || (settings.mode == .listen && hasAudibleGuide) }
    private var nextPlaybackStep = 0
    private struct SoundingNote {
        let onset: Double
        let velocity: Int
        var selectedEnd: Double
        var otherEnd: Double
        var end: Double { max(selectedEnd, otherEnd) }
    }
    private var playbackNotes: [Int: SoundingNote] = [:]
    private var nextPlaybackPedal = 0
    private var pedalSeek: Double?
    private var pedalDown = false
    private(set) var rangeStart = 0.0
    private(set) var rangeEnd = 4.0
    private(set) var writtenEnd = 0.0
    private var latestEndThroughStep: [Double] = []
    private var nextPulse = 0.0
    private var pulseBar = 1
    private var playFrom = 0.0

    init(score: PracticeScore = .demo, settings: PracticeSettings = .init(), checkpointInterval: Duration = .seconds(2),
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
        self.checkpointInterval = checkpointInterval
        self.score = score
        self.settings = settings
        self.tempoMap = score.tempoMap
        load(score, settings: settings)
    }

    var target: ScoreStep? { steps.indices.contains(index) ? steps[index] : nil }
    var expected: Set<Int> { Set(target?.notes.map(\.pitch) ?? []) }
    func visibleRollSteps(lookAhead: Double) -> ArraySlice<ScoreStep> {
        var low = 0
        var high = rollSteps.count
        // Discard a prefix only once every note it contains has ended.
        while low < high {
            let mid = (low + high) / 2
            if latestEndThroughStep[mid] <= beat { low = mid + 1 } else { high = mid }
        }
        let first = low
        let horizon = beat + max(0, lookAhead)
        high = rollSteps.count
        while low < high {
            let mid = (low + high) / 2
            if rollSteps[mid].beat <= horizon { low = mid + 1 } else { high = mid }
        }
        return rollSteps[first..<low]
    }

    func playbackVelocity(for pitch: Int) -> Int { playbackNotes[pitch]?.velocity ?? 82 }
    private var tempoPosition: Double {
        transport == .playing && settings.mode != .learn ? max(beat, playFrom) : beat
    }
    var effectiveBPM: Double { tempoMap.bpm(atBeat: tempoPosition) * clockRate }
    var secondsPerBeat: Double { 60 / effectiveBPM }
    var visualBeat: Double {
        if isPlayingLearnGuide { return min(clockBeat(), target?.beat ?? rangeEnd) }
        return transport == .playing && settings.mode != .learn ? clockBeat() : beat
    }
    var pulseBPM: Int { Int((effectiveBPM / score.pulseLength(atBeat: tempoPosition)).rounded()) }
    var countIn: Int {
        guard transport == .playing, settings.mode == .inTime, beat < playFrom else { return 0 }
        return Int(ceil((playFrom - beat) / score.pulseLength(atBeat: playFrom)))
    }

    var bookmark: Bookmark {
        var finished = transport == .finished || (isPlayingLearnGuide && target == nil)
        var listenBeat: Double?
        if settings.mode == .listen, rangeEnd > rangeStart {
            if transport == .paused { listenBeat = beat }
            if transport == .playing {
                let position = clockBeat()
                if position < rangeEnd { listenBeat = max(rangeStart, position) }
                else if settings.repeats { listenBeat = wrappedBeat(after: position) }
                else { finished = true }
            }
        }
        let result = settings.mode == .learn && !finished && learnScore.attempts > 0 ? learnScore : nil
        let timed = settings.mode == .inTime && !finished && (tempoScore.correct + tempoScore.extras > 0 || index > 0)
        let savedIndex = finished ? 0 : listenBeat.map(listenIndex(at:)) ?? index
        var savedPace = pace.state
        if finished && settings.mode != .listen {
            var next = PlayerPace()
            let completed = transport == .finished ? lastPaceReport : makePaceReport()
            next.startPass(seed: livePaceRatio, previous: completed)
            savedPace = next.state
        }
        return Bookmark(settings: settings, index: savedIndex, learnScore: result, tempoScore: timed ? tempoScore : nil,
                        listenBeat: listenBeat, paceState: savedPace.hasProgress ? savedPace : nil)
    }

    private func listenIndex(at position: Double) -> Int {
        var low = 0, high = steps.count
        while low < high {
            let mid = (low + high) / 2
            if steps[mid].beat <= position { low = mid + 1 } else { high = mid }
        }
        return max(0, low - 1)
    }

    func load(_ score: PracticeScore, settings: PracticeSettings, index: Int = 0, learnScore: LearnScore? = nil,
              tempoScore: TempoScore? = nil, listenBeat: Double? = nil, paceState: PaceState? = nil) {
        self.score = score
        tempoMap = score.tempoMap
        writtenEnd = score.writtenEndBeat
        barCount = score.measureCount
        configure(settings, loadingScore: true)
        if canPlayPhrase {
            // An edited folder MIDI may now have a shorter phrase than the saved position.
            self.index = max(0, min(index, steps.count - 1))
            beat = target?.beat ?? rangeStart
            if self.index == index, settings.mode != .listen, let paceState {
                pace = PlayerPace(restoring: paceState)
                lastPaceReport = paceState.previous
            }
            if settings.mode == .learn, let learnScore {
                self.learnScore = learnScore
                if self.index == index { self.learnScore.creditedPitches?.formIntersection(expected) }
                else { self.learnScore.creditedPitches = nil }
            }
            if settings.mode == .inTime, let tempoScore, tempoScore.total == self.tempoScore.total {
                self.tempoScore = tempoScore
                self.tempoScore.creditedPitches?.formIntersection(expected)
                if self.tempoScore.stepCredits == nil, let pitches = self.tempoScore.creditedPitches {
                    self.tempoScore.stepCredits = [self.index: pitches]
                }
                syncTimedTarget()
            }
            if settings.mode != .learn, self.index > 0 || tempoScore != nil { transport = .paused }
            if settings.mode == .listen, let listenBeat, listenBeat.isFinite, rangeEnd > rangeStart {
                beat = min(max(rangeStart, listenBeat), rangeEnd.nextDown)
                self.index = listenIndex(at: beat)
                transport = .paused
            }
        }
        armLearn(playIntro: false)
    }

    /// Start the deadline on the first change so continuous playing still generates checkpoints.
    private func scheduleCheckpoint() {
        guard didChange != nil, checkpointTask == nil else { return }
        let deadline = ContinuousClock.now + checkpointInterval
        checkpointTask = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.checkpointTask = nil
            self.didChange?()
        }
    }

    private func checkpointNow() {
        checkpointTask?.cancel()
        checkpointTask = nil
        didChange?()
    }

    func normalizeRange(_ value: inout PracticeSettings) -> Range<Double> {
        score.normalizeRange(&value, barCount: barCount, writtenEnd: writtenEnd)
    }

    func configure(_ newValue: PracticeSettings, loadingScore: Bool = false) {
        var value = newValue
        let range = normalizeRange(&value)
        value.speed = min(max(0.25, value.speed), 1.25)
        if !loadingScore, value.mode == settings.mode, value.hands == settings.hands,
           value.allowIncorrectNotes == settings.allowIncorrectNotes,
           value.firstBar == settings.firstBar, value.lastBar == settings.lastBar,
           value.startBeat == settings.startBeat, value.endBeat == settings.endBeat {
            if value.speed != settings.speed { setSpeed(value.speed) }
            if value.repeats != settings.repeats { setRepeat(value.repeats) }
            if settings.showsOtherHand != value.showsOtherHand || settings.playsOtherHand != value.playsOtherHand {
                let audioChanged = settings.playsOtherHand != value.playsOtherHand
                let hadGuide = hasLearnGuide
                settings = value
                if !hadGuide && hasLearnGuide && index == 0 && learnScore.attempts == 0 { learnIntroPending = true }
                updateRoll()
                if audioChanged {
                    stopPlayback()
                    nextPlaybackStep = 0
                    if transport == .playing, settings.mode == .listen || hasAudibleGuide {
                        if settings.mode != .learn || isPlayingLearnGuide {
                            pedalSeek = max(beat, playFrom)
                            refreshClock()
                        }
                    }
                }
                if isPlayingLearnGuide && !hasLearnGuide {
                    if let target { endLearnSpan(); beat = target.beat }
                    else { finishPass(after: steps.last) }
                }
                checkpointNow()
            }
            return
        }
        settings = value
        rangeStart = range.lowerBound
        rangeEnd = range.upperBound
        phraseSteps = score.steps(in: range).map { step in
            guard value.endBeat != nil else { return step }
            let remaining = range.upperBound - step.beat
            let clipped = step.notes.map { note in
                ScoreNote(pitch: note.pitch, hand: note.hand, duration: min(note.duration, remaining), velocity: note.velocity)
            }
            return ScoreStep(beat: step.beat, notes: clipped, bar: step.bar)
        }
        func part(including hand: Hand) -> [ScoreStep] {
            phraseSteps.compactMap { step in
                let notes = step.notes.filter { $0.hand == hand }
                return notes.isEmpty ? nil : ScoreStep(beat: step.beat, notes: notes, bar: step.bar)
            }
        }
        if let other = value.hands.otherHand {
            steps = part(including: other == .left ? .right : .left)
            otherSteps = part(including: other)
        } else {
            steps = phraseSteps
            otherSteps = []
        }
        updateRoll()
        resetPass(arm: !loadingScore)
    }

    private func updateRoll() {
        rollSteps = settings.showsOtherHand && settings.hands != .both ? phraseSteps : steps
        var latestEnd = -Double.infinity
        latestEndThroughStep = rollSteps.map { step in
            for note in step.notes { latestEnd = max(latestEnd, step.beat + note.duration) }
            return latestEnd
        }
        let pitches = rollSteps.flatMap { $0.notes.map(\.pitch) }
        pitchBounds = [pitches.min() ?? 48, pitches.max() ?? 72]
    }

    func restart() {
        let restartClock = settings.mode == .inTime && (transport == .playing || transport == .finished)
        resetPass(guideSeed: livePaceRatio ?? lastPaceReport?.speedRatio)
        armLearn()
        if restartClock { start() }
    }

    private func resetPass(arm: Bool = true, guideSeed: Double? = nil) {
        endLearnSpan()
        nextPlaybackStep = 0
        clearAttack()
        terminalCorrection = nil
        follower = nil
        ambiguousOnset = nil
        stopPlayback()
        index = 0
        beat = steps.first?.beat ?? rangeStart
        transport = .ready
        learnScore = LearnScore()
        tempoScore = TempoScore(total: settings.mode == .inTime ? steps.reduce(0) { $0 + $1.notes.count } : 0)
        lastTempoScore = nil
        lastPaceReport = nil
        pace.startPass(seed: guideSeed)
        resetTarget()
        hits = 0
        passes = 0
        learnIntroPending = true
        if arm { armLearn(playIntro: false) }
        checkpointNow()
    }

    func armLearn(playIntro: Bool = true) {
        guard settings.mode == .learn, !steps.isEmpty, transport != .finished else { return }
        if transport != .playing { transport = .playing }
        // Loading a song or editing its settings can happen behind a sheet. Only the
        // active workspace starts the audible lead-in when its MIDI outputs are connected.
        guard playIntro, learnIntroPending else { return }
        learnIntroPending = false
        if hasLearnGuide, index == 0, learnScore.attempts == 0, let target, target.beat > rangeStart {
            nextPlaybackStep = 0
            beginLearnSpan(at: rangeStart)
        }
    }

    func start() {
        guard canPlayPhrase, transport != .playing else { return }
        if transport == .finished {
            guard settings.mode != .learn else { return }
            resetPass()
        }
        if settings.mode == .learn { armLearn(); return }
        let resumeListening = settings.mode == .listen && transport == .paused
        transport = .playing
        startClock(resumeListening: resumeListening)
    }

    /// Start Listen at a beat inside the configured interval. Subsequent loops use the whole interval.
    func startListening(atBeat position: Double) {
        guard settings.mode == .listen, rangeEnd > rangeStart else { return }
        timer = nil
        stopPlayback()
        beat = min(max(rangeStart, position), rangeEnd.nextDown)
        transport = .playing
        startClock(resumeListening: true)
    }

    func pause() {
        defer { discardTerminalCorrection() }
        guard transport == .playing else { return }
        if !attackPitches.isEmpty { finishAttack() }
        guard transport == .playing else { return }
        if isPlayingLearnGuide && target == nil { finishPass(after: steps.last) }
        guard transport == .playing else { return }
        if settings.mode == .listen {
            // Snapshot the pause position without sounding a new attack between the last tick and Pause.
            beat = clockBeat()
            if beat >= rangeEnd { finishPass(after: steps.last) }
            guard transport == .playing else { return }
        }
        endLearnSpan()
        settleFollower()
        pace.breakContinuity()
        targetOnset = nil
        transport = .paused
        stopPlayback()
        if settings.mode != .listen { beat = target?.beat ?? beat }
        if !credited { matched.removeAll() }
        checkpointNow()
    }

    func setSpeed(_ newValue: Double) {
        if transport == .playing && (settings.mode != .learn || isPlayingLearnGuide) {
            beat = visualBeat
            anchorBeat = beat
            anchorTime = now()
        }
        settings.speed = min(max(newValue, 0.25), 1.25)
        checkpointNow()
    }

    func setRepeat(_ value: Bool) {
        if value != settings.repeats { discardTerminalCorrection() }
        settings.repeats = value
        checkpointNow()
    }

    func clearKeys() {
        if !attackPitches.isEmpty { finishAttack() }
        discardTerminalCorrection()
        settleFollower()
        pace.breakContinuity()
        targetOnset = nil
        hardware.removeAll()
        touch.removeAll()
        pressed.removeAll()
        wrongPitch = nil
        if !credited { matched.removeAll() }
    }

    func key(_ pitch: Int, down: Bool, fromTouch: Bool, performedAt: TimeInterval? = nil) {
        let timestamp = performedAt.flatMap { $0.isFinite ? $0 : nil } ?? now()
        if fromTouch {
            if down { touch.insert(pitch) } else { touch.remove(pitch) }
        } else {
            if down { hardware.insert(pitch) } else { hardware.remove(pitch) }
        }
        // MIDI and touch may both hold the same pitch. Only the first down and final up change it.
        let isDown = hardware.contains(pitch) || touch.contains(pitch)
        guard isDown != pressed.contains(pitch) else { return }
        if isDown { pressed.insert(pitch) } else { pressed.remove(pitch) }
        if terminalCorrection != nil {
            collectAttack(pitch, down: down, at: timestamp)
            return
        }
        if down, settings.mode == .inTime, transport == .ready || transport == .paused, target != nil {
            transport = .playing
            startClock(resumeListening: false, firstAttack: true, startTime: timestamp)
        }
        guard transport == .playing, settings.mode != .listen, target != nil else { return }
        if settings.mode == .inTime {
            gradeTimedKey(pitch, down: down, at: timestamp)
            return
        }
        if settings.allowIncorrectNotes {
            collectAttack(pitch, down: down, at: timestamp)
            return
        }
        if !down {
            follower?.release(pitch)
            if wrongPitch == pitch { wrongPitch = nil }
            if !fromTouch && !credited {
                matched.remove(pitch)
                if matched.isEmpty { targetOnset = nil }
            }
            return
        }
        guard let target else { return }
        let notes = expected
        let correct = notes.contains(pitch)
        if !correct || notes.count > 1 || follower != nil || mayHaveSkippedRepeat(at: timestamp) {
            if follower == nil || (follower?.attacks.count ?? 0) >= ScoreFollower.capacity {
                settleFollower()
                var baseline = learnScore
                let partial = baseline.creditedPitches ?? []
                baseline.correct -= partial.count
                baseline.creditedPitches = nil
                follower = ScoreFollower(at: index, steps: steps, score: baseline, hits: hits,
                                         tempo: tempoMap, pace: pace)
                if !partial.isEmpty {
                    follower?.append(partial, at: targetOnset ?? .nan)
                    if partial.isDisjoint(with: pressed), let pitch = partial.first { follower?.release(pitch) }
                }
            }
            follower?.collect(pitch, at: timestamp, chordWindow: Self.chordWindow)
        }
        if correct {
            wrongPitch = nil
            if targetOnset == nil { targetOnset = timestamp }
            learnScore.credit(pitch)
            matched.insert(pitch)
            if matched.isSuperset(of: notes) {
                let onset = targetOnset ?? timestamp
                if let follower, let path = follower.confirmed(strict: true) {
                    let next = follower.start + path.targets
                    if next > index + 1, ambiguousOnset == nil, next < steps.count {
                        ambiguousOnset = (index, onset)
                    } else {
                        follow(path, in: follower)
                        return
                    }
                } else if (follower?.attacks.count == 1 && mayHaveSkippedRepeat(at: onset)) ||
                            (ambiguousOnset == nil && follower?.mayBeBuildingLaterChord == true) {
                    ambiguousOnset = (index, onset)
                } else {
                    settleFollower()
                    pace.observe(beat: target.beat, at: onset, score: score, tempo: tempoMap)
                }
                credited = true
                hits += 1
                scheduleCheckpoint()
                advance(after: target)
                return
            }
        } else {
            wrongPitch = pitch
            learnScore.mistakes += 1
        }
        scheduleCheckpoint()
        if let follower, let continuation = follower.confirmed(strict: true) {
            follow(continuation, in: follower)
        }
    }

    /// Equal neighboring chords cannot be distinguished by pitch alone. Keep the
    /// apparently late hit provisional until the following notes identify it.
    private func mayHaveSkippedRepeat(at time: TimeInterval) -> Bool {
        guard index + 1 < steps.count,
              let current = pace.predictedTime(at: steps[index].beat, tempo: tempoMap),
              let next = pace.predictedTime(at: steps[index + 1].beat, tempo: tempoMap) else { return false }
        let spacing = next - current
        guard spacing > 0, time - current > spacing * 0.65,
              abs(time - next) <= max(0.03, spacing * 0.35) else { return false }
        return expected == Set(steps[index + 1].notes.map(\.pitch))
    }

    private func gradeTimedKey(_ pitch: Int, down: Bool, at timestamp: TimeInterval) {
        if !down {
            if wrongPitch == pitch { wrongPitch = nil }
            return
        }
        // Advance a loop before interpreting a fresh onset at or beyond its end.
        // A slightly delayed MIDI packet inside this pass is graded by its source timestamp.
        if clockBeat(at: timestamp) >= rangeEnd { refreshClock() }
        guard transport == .playing, timestamp >= timedInputStart else { return }
        let hitBeat = clockBeat(at: timestamp)
        let hitTime = hitBeat < playFrom
            ? tempoMap.seconds(atBeat: playFrom) - (playFrom - hitBeat) * 60 / tempoMap.bpm(atBeat: playFrom)
            : tempoMap.seconds(atBeat: hitBeat)
        let earliest = tempoMap.beat(atSeconds: hitTime - 0.22 * settings.speed)
        let latest = tempoMap.beat(atSeconds: hitTime + 0.20 * settings.speed)
        guard latest >= playFrom else { return } // Notes in the count-in are ungraded.
        var low = 0, high = steps.count
        let lowerBound = max(earliest, playFrom)
        while low < high {
            let mid = (low + high) / 2
            if steps[mid].beat < lowerBound { low = mid + 1 } else { high = mid }
        }
        var best: Int?
        var distance = Double.infinity
        for i in low..<steps.count {
            let step = steps[i]
            if step.beat > latest { break }
            guard step.notes.contains(where: { $0.pitch == pitch }) else { continue }
            let offset = abs(tempoMap.seconds(atBeat: step.beat) - hitTime)
            // For repeated notes, use the nearest written onset even if already hit.
            // A double tap on one note must not also earn a future occurrence.
            if offset < distance { best = i; distance = offset }
        }
        if let i = best {
            wrongPitch = nil
            if tempoScore.credit(pitch, at: i) {
                let notes = Set(steps[i].notes.map(\.pitch))
                if tempoScore.stepCredits?[i] == notes { hits += 1 }
                if lastTimedPaceIndex.map({ i > $0 }) ?? true {
                    // Missing a whole target breaks the chain of performed intervals.
                    if let prior = lastTimedPaceIndex, i > prior + 1 { pace.breakContinuity() }
                    pace.observe(beat: steps[i].beat, at: timestamp, score: score, tempo: tempoMap)
                    lastTimedPaceIndex = i
                }
                if i == index { syncTimedTarget() }
            }
        } else {
            wrongPitch = pitch
            tempoScore.extras += 1
        }
        refreshClock()
    }

    private func syncTimedTarget() {
        let pitches = tempoScore.stepCredits?[index] ?? []
        tempoScore.creditedPitches = pitches.isEmpty ? nil : pitches
        matched = pitches
        credited = !pitches.isEmpty && pitches.isSuperset(of: expected)
    }

    private func collectAttack(_ pitch: Int, down: Bool, at timestamp: TimeInterval) {
        if !attackPitches.isEmpty, timestamp - attackStartedAt >= Self.chordWindow || (down && attackHadRelease) {
            finishAttack()
            guard terminalCorrection != nil || (transport == .playing && target != nil) else { return }
        }
        if !down {
            if attackPitches.contains(pitch) {
                attackHadRelease = true
                if attackPitches.isDisjoint(with: pressed) { finishAttack() }
            }
            return
        }
        if attackPitches.isEmpty {
            if let correction = terminalCorrection, !correction.window.contains(timestamp) {
                terminalCorrection = nil
                return
            }
            attackStartedAt = timestamp
            let deadline = ContinuousClock.now + .seconds(Self.chordWindow)
            // A held chord closes once, without advancing any subsequent step until a new attack.
            attackTimer = Task { [weak self] in
                do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                guard !Task.isCancelled else { return }
                self?.finishAttack()
            }
        }
        attackPitches.insert(pitch)
        guard terminalCorrection == nil else { return }
        if expected.contains(pitch) { matched.insert(pitch) } else { wrongPitch = pitch }
    }

    private func finishAttack() {
        guard !attackPitches.isEmpty else { return }
        let pitches = attackPitches
        let time = attackStartedAt
        clearAttack()
        if let correction = terminalCorrection {
            terminalCorrection = nil
            if pitches == correction.expected { applyTerminalCorrection(correction, at: time) }
            return
        }
        guard let target else { return }
        let notes = expected
        if follower == nil, pitches != notes || mayHaveSkippedRepeat(at: time) {
            follower = ScoreFollower(at: index, steps: steps, score: learnScore, hits: hits,
                                     tempo: tempoMap, pace: pace)
        }
        follower?.append(pitches, at: time)
        if let follower, let continuation = follower.confirmed(strict: false) {
            follow(continuation, in: follower)
            return
        }

        if let follower, !settings.repeats, index == steps.count - 1, pitches.isDisjoint(with: notes) {
            var preceding = follower.direct()
            preceding.pairs.removeLast()
            observe(preceding, in: follower)
            self.follower = nil
            let spacing = index > 0 ? target.beat - steps[index - 1].beat : score.pulseLength(atBeat: target.beat)
            let grace = min(1.25, max(0.35, spacing * secondsPerBeat))
            terminalCorrection = TerminalCorrection(scoreBefore: learnScore, paceBefore: pace, extra: pitches,
                                                    expected: notes, beat: target.beat, window: time...(time + grace))
        }
        // Advance on every attack, even while its musical position is still ambiguous.
        if follower == nil {
            pace.observe(beat: target.beat, at: time, score: score, tempo: tempoMap)
        } else if follower?.attacks.count == ScoreFollower.capacity || index == steps.count - 1 {
            settleFollower()
        }
        learnScore.record(expected: notes, played: pitches)
        scheduleCheckpoint()
        if notes == pitches { hits += 1 }
        advance(after: target)
    }

    private func applyTerminalCorrection(_ correction: TerminalCorrection, at time: TimeInterval) {
        var repaired = correction.scoreBefore
        repaired.record(expected: [], played: correction.extra)
        repaired.record(expected: correction.expected, played: correction.expected)
        learnScore = repaired
        hits += 1
        wrongPitch = nil
        if isPlayingLearnGuide {
            // Preserve the coda's playhead when the revised tempo takes effect.
            anchorBeat = visualBeat
            anchorTime = now()
        }
        pace = correction.paceBefore
        pace.observe(beat: correction.beat, at: time, score: score, tempo: tempoMap)
        if transport == .finished {
            matched = correction.expected
            lastPaceReport = makePaceReport()
        }
        checkpointNow()
    }

    private func observe(_ path: ScoreFollower.Alignment, in window: ScoreFollower) {
        for pair in path.pairs {
            guard let target = pair.target, let attack = pair.attack else { continue }
            pace.observe(beat: steps[window.start + target].beat, at: window.attacks[attack].time,
                         score: score, tempo: tempoMap)
        }
    }

    private func settleFollower() {
        if settings.allowIncorrectNotes, let follower { observe(follower.direct(), in: follower) }
        if let pending = ambiguousOnset {
            pace.observe(beat: steps[pending.index].beat, at: pending.time, score: score, tempo: tempoMap)
        }
        ambiguousOnset = nil
        follower = nil
    }

    private func follow(_ path: ScoreFollower.Alignment, in window: ScoreFollower) {
        var result = window.scoreBefore
        var fullHits = window.hitsBefore
        for pair in path.pairs {
            let notes = pair.target.map { Set(steps[window.start + $0].notes.map(\.pitch)) } ?? []
            let played = pair.attack.map { window.attacks[$0].pitches } ?? []
            result.record(expected: notes, played: played)
            if !notes.isEmpty && notes == played { fullHits += 1 }
        }
        learnScore = result
        hits = fullHits
        ambiguousOnset = nil
        follower = nil
        observe(path, in: window)
        resetTarget()
        scheduleCheckpoint()
        let last = window.start + path.targets - 1
        // A spurious insertion can leave us waiting on the very same note. Let
        // its backing span continue instead of striking that accompaniment twice.
        if last + 1 == index { return }
        if last + 1 < index, hasLearnGuide {
            endLearnSpan()
            stopPlayback()
            nextPlaybackStep = 0
        }
        index = last
        advance(after: steps[last])
    }

    private func clearAttack() {
        attackTimer?.cancel()
        attackTimer = nil
        attackPitches.removeAll()
        attackHadRelease = false
    }

    private func discardTerminalCorrection() {
        if terminalCorrection != nil {
            terminalCorrection = nil
            clearAttack()
        }
    }

    private func resetTarget() {
        targetOnset = nil
        matched.removeAll()
        wrongPitch = nil
        credited = false
        if learnScore.creditedPitches != nil { learnScore.creditedPitches = nil }
        if tempoScore.creditedPitches != nil { tempoScore.creditedPitches = nil }
    }

    private var earlyWindow: Double {
        let tolerance = 0.20 / secondsPerBeat
        guard index > 0 else { return tolerance }
        return min(tolerance, (steps[index].beat - steps[index - 1].beat) / 2)
    }

    private var lateWindow: Double {
        let tolerance = 0.22 / secondsPerBeat
        guard index + 1 < steps.count else { return tolerance }
        return min(tolerance, (steps[index + 1].beat - steps[index].beat) / 2)
    }

    private func startClock(resumeListening: Bool, firstAttack: Bool = false, startTime: TimeInterval? = nil) {
        if resumeListening { playFrom = beat }
        else if index == 0 && !firstAttack { playFrom = rangeStart }
        else if let target { playFrom = target.beat }
        else { return }
        pulseBar = score.bar(atBeat: playFrom)
        let barStart = score.startBeat(ofBar: pulseBar)
        let pulse = score.pulseLength(atBeat: playFrom)
        let grid = barStart + floor((playFrom - barStart) / pulse) * pulse
        if settings.mode == .inTime {
            anchorBeat = firstAttack ? playFrom : playFrom - 2 * pulse
            // Even for an offbeat cut the count-in lasts two pulses and clicks on the written meter.
            let firstWrittenPulse = grid < playFrom ? grid + pulse : grid
            nextPulse = firstAttack ? firstWrittenPulse : firstWrittenPulse - 2 * pulse
        } else {
            anchorBeat = playFrom
            nextPulse = grid < playFrom ? grid + pulse : grid
        }
        nextPlaybackStep = 0
        if settings.mode == .listen || hasAudibleGuide { pedalSeek = playFrom }
        beat = anchorBeat
        anchorTime = startTime ?? now()
        timedInputStart = anchorTime
        lastTimedPaceIndex = nil
        refreshClock()
        startTimer()
    }

    private func startTimer() {
        // Short MIDI ornaments need a finer audio clock than scoring alone.
        let interval = settings.mode == .listen || hasAudibleGuide ? 1.0 / 120 : 1.0 / 45
        timer = Timer.publish(every: interval, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.refreshClock() }
    }

    private func clockBeat(at time: TimeInterval? = nil) -> Double {
        let elapsed = ((time ?? now()) - anchorTime) * clockRate
        // A count-in for a selected passage uses its opening tempo even if the preceding bar differs.
        let leadIn = max(0, playFrom - anchorBeat) * 60 / tempoMap.bpm(atBeat: playFrom)
        if elapsed < leadIn { return anchorBeat + elapsed * tempoMap.bpm(atBeat: playFrom) / 60 }
        let start = tempoMap.seconds(atBeat: max(playFrom, anchorBeat))
        return tempoMap.beat(atSeconds: start + elapsed - leadIn)
    }

    private func stopPlayback() {
        for pitch in playbackNotes.keys.sorted() { onPlaybackKey?(pitch, false) }
        playbackNotes.removeAll()
        if !playbackPitches.isEmpty { playbackPitches = [] }
        if pedalDown { onPlaybackPedal?(false); pedalDown = false }
        pedalSeek = nil
    }

    private func preparePedal(at position: Double) {
        let pedals = score.pedals ?? []
        nextPlaybackPedal = pedals.firstIndex { $0.beat >= position } ?? pedals.count
        if nextPlaybackPedal > 0, pedals[nextPlaybackPedal - 1].down {
            onPlaybackPedal?(true)
            pedalDown = true
        }
    }

    private func playNotes(before boundary: Double = .infinity) {
        let source = playbackSteps
        if let position = pedalSeek {
            pedalSeek = nil
            preparePedal(at: position)
        }
        let expired = playbackNotes.filter { $0.value.end <= beat }.keys.sorted()
        for pitch in expired {
            playbackNotes.removeValue(forKey: pitch)
            onPlaybackKey?(pitch, false)
        }
        if let pedals = score.pedals {
            while nextPlaybackPedal < pedals.count, pedals[nextPlaybackPedal].beat <= beat, pedals[nextPlaybackPedal].beat < boundary {
                pedalDown = pedals[nextPlaybackPedal].down
                onPlaybackPedal?(pedalDown)
                nextPlaybackPedal += 1
            }
        }
        while nextPlaybackStep < source.count, source[nextPlaybackStep].beat <= beat, source[nextPlaybackStep].beat < boundary {
            let step = source[nextPlaybackStep]
            nextPlaybackStep += 1
            for note in step.notes {
                let end = min(rangeEnd, step.beat + note.duration)
                guard end > beat else { continue }
                let previous = playbackNotes[note.pitch]
                let selected = settings.hands.includes(note.hand)
                var voice = SoundingNote(onset: step.beat, velocity: note.velocity ?? 82,
                                         selectedEnd: previous?.selectedEnd ?? -.infinity,
                                         otherEnd: previous?.otherEnd ?? -.infinity)
                if selected { voice.selectedEnd = end } else { voice.otherEnd = end }
                // A later attack by the other hand shares this key, but the visual cue
                // still lasts for the selected hand's written duration.
                if previous?.onset == step.beat {
                    playbackNotes[note.pitch] = voice
                    continue
                }
                if previous != nil { onPlaybackKey?(note.pitch, false) }
                playbackNotes[note.pitch] = voice
                onPlaybackKey?(note.pitch, true)
            }
        }
        let sounding = Set(playbackNotes.compactMap { $0.value.selectedEnd > beat ? $0.key : nil })
        if playbackPitches != sounding { playbackPitches = sounding }
    }

    func refreshClock() {
        guard transport == .playing else { return }
        if settings.mode == .learn {
            guard isPlayingLearnGuide else { return }
            let boundary = target?.beat ?? rangeEnd
            beat = min(clockBeat(), boundary)
            if hasAudibleGuide { playNotes(before: boundary) }
            if beat >= boundary {
                endLearnSpan()
                stopPlayback()
                if target == nil { finishPass(after: steps.last) }
            }
            return
        }
        beat = clockBeat()
        if settings.mode == .listen {
            if beat >= rangeEnd { finishPass(after: steps.last) }
            if transport == .playing {
                playNotes()
                let current = listenIndex(at: beat)
                if current != index { index = current }
            }
        } else {
            while transport == .playing, let target {
                if index == steps.count - 1 {
                    if beat < rangeEnd { break }
                } else if beat <= target.beat + lateWindow { break }
                advance(after: target)
            }
            if transport == .playing, hasAudibleGuide, beat >= playFrom { playNotes() }
        }
        guard transport == .playing else { return }
        scheduleCheckpoint()
        // Skip stale clicks if the main run loop stalls.
        var pulseToPlay: Bool?
        while nextPulse <= beat {
            let barStart = score.startBeat(ofBar: pulseBar)
            pulseToPlay = abs(nextPulse - barStart) < 0.0001
            let boundary = score.startBeat(ofBar: pulseBar + 1)
            let length = score.pulseLength(atBeat: max(barStart, nextPulse))
            nextPulse = min(boundary, nextPulse + length)
            if nextPulse >= boundary { pulseBar += 1 }
        }
        if let pulseToPlay {
            objectWillChange.send()
            onPulse?(pulseToPlay)
        }
    }

    private func beginLearnSpan(at start: Double) {
        playFrom = start
        anchorBeat = start
        anchorTime = now()
        beat = start
        if !isPlayingLearnGuide {
            isPlayingLearnGuide = true
            if hasAudibleGuide { pedalSeek = start }
            startTimer()
        }
        refreshClock()
    }

    private func endLearnSpan() {
        timer = nil
        isPlayingLearnGuide = false
    }

    private func advance(after step: ScoreStep) {
        if hasLearnGuide {
            learnIntroPending = false
            index += 1
            resetTarget()
            beginLearnSpan(at: step.beat)
            return
        }
        if index + 1 < steps.count {
            index += 1
            resetTarget()
            if settings.mode == .learn { beat = steps[index].beat }
            if settings.mode == .inTime { syncTimedTarget() }
        } else { finishPass(after: step) }
    }

    private func makePaceReport() -> PaceReport {
        if settings.mode == .inTime {
            return pace.report(correct: tempoScore.correct, scored: max(tempoScore.total, tempoScore.correct + tempoScore.extras),
                               targets: tempoScore.total, extras: tempoScore.extras)
        }
        return pace.report(correct: learnScore.correct, scored: learnScore.attempts,
                           targets: settings.allowIncorrectNotes ? learnScore.targetNotes : nil,
                           extras: settings.allowIncorrectNotes ? learnScore.extras : nil)
    }

    private func finishPass(after step: ScoreStep?) {
        settleFollower()
        passes += 1
        if settings.mode != .listen { lastPaceReport = makePaceReport() }
        if settings.mode == .learn { endLearnSpan() }
        stopPlayback()
        if settings.mode == .inTime { lastTempoScore = tempoScore }
        guard settings.repeats else {
            timer = nil
            index = max(0, steps.count - 1)
            transport = .finished
            beat = step?.beat ?? rangeEnd
            checkpointNow()
            return
        }
        index = 0
        nextPlaybackStep = 0
        hits = 0
        if settings.mode != .listen {
            pace.startPass(seed: livePaceRatio ?? lastPaceReport?.speedRatio, previous: lastPaceReport,
                           initialCorrect: learnScore.correct, initialAttempts: learnScore.attempts,
                           initialTargets: learnScore.targetNotes, initialExtras: learnScore.extras)
        }
        if settings.mode == .inTime { tempoScore = TempoScore(total: tempoScore.total) }
        resetTarget()
        guard settings.mode != .learn else {
            beat = steps[0].beat
            if hasLearnGuide && rangeStart < beat { beginLearnSpan(at: rangeStart) }
            return
        }
        anchorBeat = wrappedBeat(after: beat)
        anchorTime = now()
        lastTimedPaceIndex = nil
        timedInputStart = anchorTime - (tempoMap.seconds(atBeat: anchorBeat) - tempoMap.seconds(atBeat: rangeStart)) / settings.speed
        beat = anchorBeat
        playFrom = rangeStart
        pulseBar = score.bar(atBeat: rangeStart)
        let barStart = score.startBeat(ofBar: pulseBar)
        let pulse = score.pulseLength(atBeat: rangeStart)
        nextPulse = min(score.startBeat(ofBar: pulseBar + 1),
                        barStart + ceil((rangeStart - barStart) / pulse) * pulse)
        if settings.mode == .listen || hasAudibleGuide { pedalSeek = rangeStart }
        if settings.mode == .listen { onPlaybackLoop?() }
    }

    private func wrappedBeat(after position: Double) -> Double {
        let startSeconds = tempoMap.seconds(atBeat: rangeStart)
        let endSeconds = tempoMap.seconds(atBeat: rangeEnd)
        let overflow = max(0, tempoMap.seconds(atBeat: position) - endSeconds)
        let length = max(0.000001, endSeconds - startSeconds)
        let wrapped = tempoMap.beat(atSeconds: startSeconds + overflow.truncatingRemainder(dividingBy: length))
        return min(max(rangeStart, wrapped), rangeEnd.nextDown)
    }
}
