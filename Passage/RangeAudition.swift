import Combine
import Foundation
#if canImport(UIKit)
import UIKit
#endif

@MainActor
final class RangeAudition: ObservableObject {
    @Published private(set) var isPlaying = false
    @Published private(set) var currentBar: Int?

    private let player: PracticeSession
    private let now: () -> TimeInterval
    private var selection: PracticeSettings
    private var applied: PracticeSettings
    private var lastCue: TimeInterval?
    private var trailing: Task<Void, Never>?
    private var interruption: AnyCancellable?
    private static let cueInterval: TimeInterval = 0.16

    /// Read from the timeline canvas's animation clock. Only whole-bar changes are published.
    var visualBeat: Double? { isPlaying ? min(player.rangeEnd, max(player.rangeStart, player.visualBeat)) : nil }

    convenience init(score: PracticeScore, settings: PracticeSettings, input: PianoInput) {
        self.init(score: score, settings: settings, noteOn: input.playbackOn(_:velocity:),
                  noteOff: input.playbackOff, pedal: input.setSustain)
    }

    init(score: PracticeScore, settings: PracticeSettings, noteOn: @escaping (Int, Int) -> Void,
         noteOff: @escaping (Int) -> Void, pedal: @escaping (Bool) -> Void,
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
        var listen = settings
        listen.mode = .listen
        listen.repeats = true
        let player = PracticeSession(score: score, settings: listen, now: now)
        self.player = player
        selection = player.settings
        applied = selection
        player.onPlaybackKey = { [weak player] pitch, down in
            if down {
                guard let player else { return }
                noteOn(pitch, player.playbackVelocity(for: pitch))
            } else { noteOff(pitch) }
        }
        player.onPlaybackPedal = pedal
        player.onPulse = { [weak self] _ in self?.publishBar() }
        player.onPlaybackLoop = { [weak self] in self?.publishBar() }
        #if canImport(UIKit)
        interruption = NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)
            .merge(with: NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification))
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.pause() }
        #endif
    }

    isolated deinit {
        trailing?.cancel()
        if player.transport != .ready { player.restart() }
    }

    func play() {
        guard !isPlaying else { return }
        if player.transport == .paused, selection == applied {
            player.startListening(atBeat: player.beat)
            publishBar()
        } else { replay() }
    }

    func replay() {
        cue(ending: false)
    }

    func pause() {
        cancelTrailingCue()
        player.pause()
        publishBar()
    }

    func stop() {
        cancelTrailingCue()
        if player.transport != .ready { player.restart() }
        lastCue = nil
        publishBar()
    }

    func normalized(_ settings: PracticeSettings) -> PracticeSettings {
        var result = settings
        _ = player.normalizeRange(&result)
        return result
    }

    func update(firstBar: Int, lastBar: Int, startBeat: Double? = nil, endBeat: Double? = nil) {
        var latest = selection
        latest.firstBar = firstBar
        latest.lastBar = lastBar
        latest.startBeat = startBeat
        latest.endBeat = endBeat
        latest = normalized(latest)
        guard latest != selection else { return }
        selection = latest
        guard isPlaying else { return }
        guard selection != applied else { cancelTrailingCue(); return }

        let remaining = Self.cueInterval - (now() - (lastCue ?? -.infinity))
        if remaining <= 0 { cueLatest(); return }
        guard trailing == nil else { return }
        // Leave this deadline in place as the handle moves; the callback always uses the newest bounds.
        let deadline = ContinuousClock.now + .seconds(remaining)
        trailing = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard !Task.isCancelled else { return }
            self?.cueLatest()
        }
    }

    private func cueLatest() {
        let endOnly = selection.firstBar == applied.firstBar && selection.startBeat == applied.startBeat
        cue(ending: endOnly)
    }

    private func cue(ending: Bool) {
        cancelTrailingCue()
        if selection != applied {
            player.configure(selection)
            applied = selection
        }
        lastCue = now()
        var position = player.rangeStart
        if ending, applied.endBeat != nil {
            // Preview the final 1.2 seconds at the selected tempo and speed, including the cut back to the start.
            let seconds = player.tempoMap.seconds(atBeat: player.rangeEnd, speed: applied.speed)
            position = max(position, player.tempoMap.beat(atSeconds: seconds - 1.2, speed: applied.speed))
        } else if ending {
            position = max(position, player.score.startBeat(ofBar: applied.lastBar))
        }
        player.startListening(atBeat: position)
        publishBar()
    }

    private func cancelTrailingCue() {
        trailing?.cancel()
        trailing = nil
    }

    private func publishBar() {
        let playing = player.transport == .playing
        if isPlaying != playing { isPlaying = playing }
        let bar = playing ? player.score.bar(atBeat: player.beat) : nil
        if currentBar != bar { currentBar = bar }
    }

    /// The Listen transport normally schedules its own ticks. This also supports a driven clock.
    func refreshClock() { player.refreshClock() }
}
