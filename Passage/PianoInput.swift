import AVFAudio
import Combine
import CoreMIDI
import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

@MainActor
final class PianoInput: ObservableObject {
    @Published private(set) var sourceNames: [String] = []
    @Published private(set) var inputError: String?
    @Published private(set) var audioError: String?
    var onNote: ((Int, Bool, TimeInterval) -> Void)?
    let midiOutput = PracticeMIDIOutput()

    private var client = MIDIClientRef()
    private var port = MIDIPortRef()
    private var sources = Set<MIDIEndpointRef>()
    private let networkSession: () -> NetworkSession
    private var networkChanges: AnyCancellable?
    private var held = Set<HardwareKey>()
    private var generation = 0
    private var audio: PianoAudioGraph?
    private var engineChanges: AnyCancellable?
    private var audioNotifications = Set<AnyCancellable>()
    private lazy var clickFormat = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    private lazy var beatClick = Self.makeClick(frequency: 1_120, volume: 0.27, format: clickFormat)
    private lazy var accentClick = Self.makeClick(frequency: 1_760, volume: 0.38, format: clickFormat)
    private var sounding: [PianoVoice: [Int: Int]] = [:]
    private var sustainDown = false
    private var sampleURL: URL?
    private var audioSessionActive = false
    private var suspended = false
    private var interrupted = false
    private var mediaServicesLost = false
    private var audioAvailable: Bool { !suspended && !interrupted && !mediaServicesLost }

    struct NetworkSession {
        let source: MIDIEndpointRef
        let hasPeers: Bool

        static var current: Self {
            #if os(iOS) && !targetEnvironment(macCatalyst)
            let session = MIDINetworkSession.default()
            return Self(source: session.sourceEndpoint(), hasPeers: session.isEnabled && !session.connections().isEmpty)
            #else
            return Self(source: 0, hasPeers: false)
            #endif
        }
    }

    init(networkSession: @escaping () -> NetworkSession = { .current }) {
        self.networkSession = networkSession
        #if os(iOS)
        observeAudioSession()
        #endif
    }

    #if os(iOS)
    private func observeAudioSession() {
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        center.publisher(for: AVAudioSession.interruptionNotification, object: session)
            .receive(on: DispatchQueue.main).sink { [weak self] message in
                guard let self, let value = message.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      let type = AVAudioSession.InterruptionType(rawValue: value) else { return }
                self.interrupted = type == .began
                if self.interrupted {
                    self.discardAudio()
                    self.audioSessionActive = false
                }
            }.store(in: &audioNotifications)
        for name in [AVAudioSession.mediaServicesWereLostNotification, AVAudioSession.mediaServicesWereResetNotification] {
            center.publisher(for: name)
                .receive(on: DispatchQueue.main).sink { [weak self] _ in
                    guard let self else { return }
                    self.mediaServicesLost = name == AVAudioSession.mediaServicesWereLostNotification
                    self.interrupted = false
                    self.audioSessionActive = false
                    // Units from the lost media service must be replaced, even if isRunning still reads true.
                    self.discardAudio(serviceReset: true)
                }.store(in: &audioNotifications)
        }
        center.publisher(for: AVAudioSession.routeChangeNotification, object: session)
            .receive(on: DispatchQueue.main).sink { [weak self] message in
                guard let reason = message.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                      reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
                self?.discardAudio()
            }.store(in: &audioNotifications)
    }
    #endif

    private func discardAudio(serviceReset: Bool = false) {
        engineChanges = nil
        if serviceReset {
            midiOutput.silence()
        } else {
            silence()
            audio?.engine.stop()
        }
        audio = nil
        sounding.removeAll()
        sustainDown = false
    }

    deinit {
        if port != 0 { MIDIPortDispose(port) }
        if client != 0 { MIDIClientDispose(client) }
        if let sampleURL { try? FileManager.default.removeItem(at: sampleURL) }
    }

    func start() {
        if suspended {
            suspended = false
            // iOS can suspend an interrupted app without sending an interruption-ended notification.
            interrupted = false
        }
        midiOutput.start()
        guard port == 0 else { return }
        generation += 1
        let run = generation
        // Connect the hardware first. Preload the touch instrument on the next main-queue turn.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == run else { return }
            do {
                _ = try self.pianoSampleURL()
            } catch {
                self.audioError = error.localizedDescription
            }
        }
        if client == 0 {
            let status = MIDIClientCreateWithBlock("Passage" as CFString, &client) { @Sendable [weak self] _ in
                DispatchQueue.main.async { self?.refreshSources() }
            }
            guard status == noErr else {
                inputError = "MIDI is unavailable (\(status))."
                return
            }
        }
        // Core MIDI translates the device's wire protocol to MIDI 1.0 UMP for this port.
        let status = MIDIInputPortCreateWithProtocol(client, "Piano input" as CFString, ._1_0, &port) {
            @Sendable [weak self] list, connection in
            guard let connection else { return }
            let source = MIDIEndpointRef(UInt(bitPattern: connection))
            let events = readPianoEvents(list)
            guard !events.isEmpty else { return }
            DispatchQueue.main.async {
                guard let self, self.generation == run, self.sources.contains(source) else { return }
                self.receive(events, from: source)
            }
        }
        guard status == noErr else {
            inputError = "The MIDI input port could not open (\(status))."
            return
        }
        // Peer changes do not add or remove the system's persistent network endpoint.
        networkChanges = NotificationCenter.default.publisher(for: Notification.Name(MIDINetworkNotificationSessionDidChange))
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.refreshSources() }
            }
        refreshSources()
    }

    func stop() {
        networkChanges = nil
        generation += 1
        for source in sources { MIDIPortDisconnectSource(port, source) }
        sources.removeAll()
        releaseKeys { _ in true }
        if port != 0 {
            MIDIPortDispose(port)
            port = 0
        }
        sourceNames = []
        suspended = true
        discardAudio()
        midiOutput.stop()
        #if os(iOS)
        if audioSessionActive {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            audioSessionActive = false
        }
        #endif
    }

    private func refreshSources() {
        guard port != 0 else { return }
        let network = networkSession()
        let available = Set((0..<MIDIGetNumberOfSources()).map(MIDIGetSource).filter { source in
            guard source != 0 else { return false }
            if source == network.source, !network.hasPeers { return false }
            #if os(iOS) && !targetEnvironment(macCatalyst)
            // A disabled RTP session can leave its driver endpoint published while returning no
            // sourceEndpoint. Distinguish the system driver's endpoint from USB and virtual keyboards.
            if network.source == 0, !network.hasPeers, isAppleNetworkSource(source) { return false }
            #endif
            var offline: Int32 = 0
            MIDIObjectGetIntegerProperty(source, kMIDIPropertyOffline, &offline)
            return offline == 0
        })
        for source in sources.subtracting(available) {
            MIDIPortDisconnectSource(port, source)
            sources.remove(source)
            releaseKeys { $0.source == source }
        }
        var connectionError: String?
        for source in available.subtracting(sources) {
            let context = UnsafeMutableRawPointer(bitPattern: UInt(source))
            let status = MIDIPortConnectSource(port, source, context)
            if status == noErr {
                sources.insert(source)
            } else {
                connectionError = "Could not connect to \(sourceName(source)) (\(status))."
            }
        }
        let names = sources.map(sourceName).sorted()
        if names != sourceNames { sourceNames = names }
        if connectionError != inputError { inputError = connectionError }
    }

    private func isAppleNetworkSource(_ source: MIDIEndpointRef) -> Bool {
        var owner: Unmanaged<CFString>?
        guard MIDIObjectGetStringProperty(source, kMIDIPropertyDriverOwner, &owner) == noErr,
              let owner else { return false }
        let driver = owner.takeRetainedValue() as String
        return driver == "com.apple.AppleMIDINetworkDriver" || driver == "com.apple.AppleMIDIRTPDriver"
    }

    private func sourceName(_ source: MIDIEndpointRef) -> String {
        var value: Unmanaged<CFString>?
        guard MIDIObjectGetStringProperty(source, kMIDIPropertyDisplayName, &value) == noErr,
              let value else { return "MIDI keyboard" }
        return value.takeRetainedValue() as String
    }

    private func receive(_ events: [PianoEvent], from source: MIDIEndpointRef) {
        for event in events {
            switch event {
            case let .note(channel, pitch, down, timestamp):
                if midiOutput.isPlaybackEcho(from: source, channel: channel, pitch: pitch, down: down) { continue }
                let key = HardwareKey(source: source, channel: channel, pitch: pitch)
                if down {
                    held.insert(key)
                    onNote?(pitch, true, timestamp)
                } else if held.remove(key) != nil, !held.contains(where: { $0.pitch == pitch }) {
                    onNote?(pitch, false, timestamp)
                }
            case let .allOff(channel):
                releaseKeys { $0.source == source && $0.channel == channel }
            }
        }
    }

    private func releaseKeys(where shouldRelease: (HardwareKey) -> Bool) {
        let removed = held.filter(shouldRelease)
        held.subtract(removed)
        let pitches = Set(removed.map(\.pitch)).subtracting(held.map(\.pitch))
        let now = ProcessInfo.processInfo.systemUptime
        for pitch in pitches.sorted() { onNote?(pitch, false, now) }
    }

    private func pianoSampleURL() throws -> URL {
        if let sampleURL, FileManager.default.fileExists(atPath: sampleURL.path) { return sampleURL }
        guard let asset = NSDataAsset(name: "PracticePiano") else { throw CocoaError(.fileNoSuchFile) }
        // Keep this file alive for streaming and recreate it if iOS cleared the temporary directory.
        let url = sampleURL ?? FileManager.default.temporaryDirectory.appendingPathComponent("passage-\(UUID().uuidString).caf")
        try asset.data.write(to: url, options: .atomic)
        sampleURL = url
        return url
    }

    private func startAudio() throws -> PianoAudioGraph {
        let graph: PianoAudioGraph
        if let audio {
            graph = audio
            if !graph.engine.isRunning { sustainDown = false }
        } else {
            graph = PianoAudioGraph(clickFormat: clickFormat)
            audio = graph
            engineChanges = NotificationCenter.default.publisher(for: .AVAudioEngineConfigurationChange, object: graph.engine)
                .receive(on: DispatchQueue.main).sink { [weak self, weak graph] _ in
                    // A key may already have restarted this graph after the route changed.
                    guard let self, let graph, self.audio === graph, !graph.engine.isRunning else { return }
                    self.discardAudio()
                }
        }
        if !graph.engine.isRunning {
            sounding.removeAll()
            try graph.start {
                #if os(iOS)
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .default, options: .mixWithOthers)
                try session.setActive(true)
                audioSessionActive = true
                #endif
            }
        }
        return graph
    }

    func soundOn(_ pitch: Int) {
        startLocalNote(pitch, velocity: 92, voice: .touch)
    }

    func soundOff(_ pitch: Int) {
        stopLocalNote(pitch, voice: .touch)
    }

    func playbackOn(_ pitch: Int, velocity: Int) {
        guard audioAvailable, (0...127).contains(pitch) else { return }
        guard velocity > 0 else { playbackOff(pitch); return }
        if !midiOutput.noteOn(pitch, velocity: velocity) {
            startLocalNote(pitch, velocity: velocity, voice: .score)
        }
    }

    func playbackOff(_ pitch: Int) {
        midiOutput.noteOff(pitch)
        stopLocalNote(pitch, voice: .score)
    }

    private func startLocalNote(_ pitch: Int, velocity: Int, voice: PianoVoice) {
        guard audioAvailable, (0...127).contains(pitch) else { return }
        do {
            let graph = try startAudio()
            try graph.preparePiano(voice: voice, sample: pianoSampleURL, sustain: voice == .score && sustainDown)
            let sampler = graph.sampler(for: voice)
            if sounding[voice]?[pitch] != nil { sampler.stopNote(UInt8(pitch), onChannel: 0) }
            sounding[voice, default: [:]][pitch, default: 0] += 1
            sampler.startNote(UInt8(pitch), withVelocity: UInt8(min(velocity, 127)), onChannel: 0)
            if audioError != nil { audioError = nil }
        } catch {
            audioError = "Piano audio is unavailable. \(error.localizedDescription)"
        }
    }

    private func stopLocalNote(_ pitch: Int, voice: PianoVoice) {
        guard let count = sounding[voice]?[pitch] else { return }
        if count > 1 {
            sounding[voice]?[pitch] = count - 1
        } else {
            sounding[voice]?.removeValue(forKey: pitch)
            audio?.sampler(for: voice).stopNote(UInt8(pitch), onChannel: 0)
        }
    }

    func setSustain(_ down: Bool) {
        guard !down || audioAvailable else { return }
        sustainDown = down
        midiOutput.setSustain(down)
        if let audio, audio.engine.isRunning {
            audio.sampler(for: .score).sendController(64, withValue: down ? 127 : 0, onChannel: 0)
        }
    }

    func silence() {
        sustainDown = false
        midiOutput.silence()
        if let audio, audio.engine.isRunning {
            audio.metronome.stop()
            for voice in PianoVoice.allCases {
                let sampler = audio.sampler(for: voice)
                sampler.sendController(64, withValue: 0, onChannel: 0)
                if let notes = sounding[voice] {
                    for pitch in notes.keys { sampler.stopNote(UInt8(pitch), onChannel: 0) }
                }
                sampler.sendController(120, withValue: 0, onChannel: 0)
            }
        }
        sounding.removeAll()
    }

    func click(accented: Bool) {
        guard audioAvailable else { return }
        do {
            let metronome = try startAudio().metronome
            metronome.scheduleBuffer(accented ? accentClick : beatClick, at: nil, options: .interrupts)
            if !metronome.isPlaying { metronome.play() }
            if audioError != nil { audioError = nil }
        } catch {
            audioError = "The metronome is unavailable. \(error.localizedDescription)"
        }
    }

    private static func makeClick(frequency: Double, volume: Double, format: AVAudioFormat) -> AVAudioPCMBuffer {
        let frames = AVAudioFrameCount(format.sampleRate * 0.036)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        let samples = buffer.floatChannelData![0]
        for frame in 0..<Int(frames) {
            let time = Double(frame) / format.sampleRate
            let phase = 2 * Double.pi * time * frequency
            let value = (sin(phase) + 0.28 * sin(phase * 2.56)) * exp(-time * 190)
            samples[frame] = Float(value * volume)
        }
        return buffer
    }
}

enum PianoVoice: CaseIterable { case touch, score }

/// A sampler's instrument belongs to one running engine configuration. Starting the engine can
/// reinitialize its Audio Units, so install the piano *after* startup, before the first note.
@MainActor
final class PianoAudioGraph {
    let engine: AVAudioEngine
    private let touchSampler = AVAudioUnitSampler()
    private let scoreSampler = AVAudioUnitSampler()
    let metronome = AVAudioPlayerNode()
    private var prepared = Set<PianoVoice>()

    func sampler(for voice: PianoVoice) -> AVAudioUnitSampler {
        voice == .touch ? touchSampler : scoreSampler
    }

    init(engine: AVAudioEngine = AVAudioEngine(), clickFormat: AVAudioFormat) {
        self.engine = engine
        for voice in PianoVoice.allCases {
            let unit = sampler(for: voice)
            engine.attach(unit)
            engine.connect(unit, to: engine.mainMixerNode, format: nil)
        }
        engine.attach(metronome)
        engine.connect(metronome, to: engine.mainMixerNode, format: clickFormat)
    }

    func start(activateSession: () throws -> Void) throws {
        guard !engine.isRunning else { return }
        prepared.removeAll()
        try activateSession()
        engine.prepare()
        try engine.start()
    }

    func preparePiano(voice: PianoVoice, sample: () throws -> URL, sustain: Bool) throws {
        guard !prepared.contains(voice) else { return }
        let sampler = sampler(for: voice)
        try sampler.loadAudioFiles(at: [try sample()])
        sampler.sendController(64, withValue: sustain ? 127 : 0, onChannel: 0)
        prepared.insert(voice)
    }
}

private struct HardwareKey: Hashable {
    let source: MIDIEndpointRef
    let channel: UInt8
    let pitch: Int
}

enum PianoEvent: Equatable, Sendable {
    case note(channel: UInt8, pitch: Int, down: Bool, timestamp: TimeInterval)
    case allOff(channel: UInt8)
}

nonisolated func readPianoEvents(_ list: UnsafePointer<MIDIEventList>) -> [PianoEvent] {
    var events: [PianoEvent] = []
    withUnsafeMutablePointer(to: &events) { output in
        MIDIEventListForEachEvent(list, { context, hostTime, message in
            guard message.type == .channelVoice1, let context else { return }
            let event = message.channelVoice1
            let eventList = context.assumingMemoryBound(to: [PianoEvent].self)
            switch event.status {
            case .noteOn, .noteOff:
                // Packets can reach the main actor in a batch. Measure when the piano played them.
                let timestamp = hostTime == 0 ? ProcessInfo.processInfo.systemUptime : AVAudioTime.seconds(forHostTime: hostTime)
                eventList.pointee.append(.note(channel: event.channel, pitch: Int(event.note.number),
                                              down: event.status == .noteOn && event.note.velocity != 0,
                                              timestamp: timestamp))
            case .controlChange where event.controlChange.index == 120 || event.controlChange.index == 123:
                eventList.pointee.append(.allOff(channel: event.channel))
            default:
                break
            }
        }, output)
    }
    return events
}
