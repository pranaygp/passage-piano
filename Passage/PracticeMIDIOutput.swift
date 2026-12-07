import Combine
import CoreMIDI
import Foundation

/// Routes score-generated notes only. Players' live input is never sent back to a piano.
@MainActor
final class PracticeMIDIOutput: ObservableObject {
    struct Destination: Identifiable, Equatable {
        let id: MIDIUniqueID
        let name: String
        let endpoint: MIDIEndpointRef
        // Virtual destinations don't always publish an associated input.
        let returnSources: Set<MIDIEndpointRef>
    }

    private struct Echo {
        let time: TimeInterval
        let pitch: Int
        let down: Bool
        let sources: Set<MIDIEndpointRef>
    }

    private static let preference = "Passage.playbackMIDIDestination"
    private static let channel: UInt8 = 15 // MIDI channel 16, separate from a piano's usual channel 1.
    @Published private(set) var destinations: [Destination] = []
    @Published private(set) var preferredID: MIDIUniqueID?
    @Published private(set) var outputError: String?

    private let defaults: UserDefaults
    private let send: (MIDIPortRef, MIDIEndpointRef, UInt32) -> OSStatus
    private var client = MIDIClientRef()
    private var port = MIDIPortRef()
    private var networkChanges: AnyCancellable?
    private var route: Destination?
    private var sounding = Set<Int>()
    private var sustain = false
    private var pedalSent = false
    private var echoes: [Echo] = []
    // An unplug can prevent the final releases reaching the piano. Retry only our own
    // notes and pedal on that same destination when Core MIDI reports it again.
    private var pendingReleases: [MIDIUniqueID: Set<Int>] = [:]
    private var pendingPedalUps: Set<MIDIUniqueID> = []

    init(defaults: UserDefaults = .standard,
         send: @escaping (MIDIPortRef, MIDIEndpointRef, UInt32) -> OSStatus = sendPracticeMIDIWord) {
        self.defaults = defaults
        self.send = send
        self.preferredID = (defaults.object(forKey: Self.preference) as? NSNumber)?.int32Value
    }

    func start() {
        guard port == 0 else { return }
        if client == 0 {
            guard MIDIClientCreateWithBlock("Passage playback" as CFString, &client, { @Sendable [weak self] _ in
                DispatchQueue.main.async { self?.refresh() }
            }) == noErr else { return }
        }
        guard MIDIOutputPortCreate(client, "Practice output" as CFString, &port) == noErr else { return }
        networkChanges = NotificationCenter.default.publisher(for: Notification.Name(MIDINetworkNotificationSessionDidChange))
            .sink { [weak self] _ in DispatchQueue.main.async { self?.refresh() } }
        refresh()
    }

    func stop() {
        silence()
        route = nil
        networkChanges = nil
        if port != 0 { MIDIPortDispose(port); port = 0 }
        if client != 0 { MIDIClientDispose(client); client = 0 }
        destinations = []
        outputError = nil
    }

    deinit {
        if port != 0 { MIDIPortDispose(port) }
        if client != 0 { MIDIClientDispose(client) }
    }

    private func refresh() {
        guard port != 0 else { return }
        #if os(iOS) && !targetEnvironment(macCatalyst)
        let network = MIDINetworkSession.default()
        let hasPeers = network.isEnabled && !network.connections().isEmpty
        #endif
        var available: [Destination] = []
        for index in 0..<MIDIGetNumberOfDestinations() {
            let endpoint = MIDIGetDestination(index)
            guard endpoint != 0 else { continue }
            var offline: Int32 = 0
            MIDIObjectGetIntegerProperty(endpoint, kMIDIPropertyOffline, &offline)
            guard offline == 0 else { continue }
            var sources: Set<MIDIEndpointRef> = []
            #if os(iOS) && !targetEnvironment(macCatalyst)
            if endpoint == network.destinationEndpoint() {
                guard hasPeers else { continue }
                sources.insert(network.sourceEndpoint())
            } else if !hasPeers, let driver = Self.stringProperty(kMIDIPropertyDriverOwner, of: endpoint),
                      ["com.apple.AppleMIDINetworkDriver", "com.apple.AppleMIDIRTPDriver"].contains(driver) {
                continue
            }
            #endif
            var entity = MIDIEntityRef()
            if MIDIEndpointGetEntity(endpoint, &entity) == noErr, entity != 0 {
                for index in 0..<MIDIEntityGetNumberOfSources(entity) {
                    sources.insert(MIDIEntityGetSource(entity, index))
                }
            }
            sources.remove(0)
            var id = MIDIUniqueID()
            guard MIDIObjectGetIntegerProperty(endpoint, kMIDIPropertyUniqueID, &id) == noErr else { continue }
            let name = Self.stringProperty(kMIDIPropertyDisplayName, of: endpoint) ?? "MIDI piano"
            available.append(Destination(id: id, name: name, endpoint: endpoint, returnSources: sources))
        }
        available.sort {
            $0.name == $1.name ? $0.id < $1.id : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        updateDestinations(available)
    }

    private static func stringProperty(_ key: CFString, of object: MIDIObjectRef) -> String? {
        var value: Unmanaged<CFString>?
        guard MIDIObjectGetStringProperty(object, key, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    func updateDestinations(_ available: [Destination]) {
        if destinations != available { destinations = available }
        updateRoute()
        for destination in available {
            if pendingPedalUps.contains(destination.id), transmit(0xB0, 64, 0, to: destination) {
                pendingPedalUps.remove(destination.id)
            }
            for pitch in (pendingReleases[destination.id] ?? []).sorted() {
                if transmit(0x80, pitch, 0, to: destination) { pendingReleases[destination.id]?.remove(pitch) }
            }
            if pendingReleases[destination.id]?.isEmpty == true { pendingReleases[destination.id] = nil }
        }
    }

    func select(_ id: MIDIUniqueID?) {
        guard id == nil || destinations.contains(where: { $0.id == id }) else { return }
        preferredID = id
        if let id { defaults.set(id, forKey: Self.preference) }
        else { defaults.removeObject(forKey: Self.preference) }
        updateRoute()
    }

    private func updateRoute() {
        let selected = destinations.first { $0.id == preferredID }
        guard selected != route || outputError != nil else { return }
        silenceEndpoint()
        route = selected
        outputError = nil
    }

    /// The caller plays its local instrument when delivery to the chosen endpoint is unavailable.
    func noteOn(_ pitch: Int, velocity: Int) -> Bool {
        guard let route, (0...127).contains(pitch), velocity > 0 else { return false }
        if sustain != pedalSent { setSustain(sustain) }
        guard self.route != nil else { return false }
        if sounding.contains(pitch) { noteOff(pitch) }
        guard self.route != nil else { return false }
        guard transmit(0x90, pitch, min(velocity, 127), to: route) else {
            deliveryFailed()
            return false
        }
        sounding.insert(pitch)
        return true
    }

    func noteOff(_ pitch: Int) {
        guard let route, sounding.contains(pitch) else { return }
        if transmit(0x80, pitch, 0, to: route) { sounding.remove(pitch) }
        else { deliveryFailed() }
    }

    func setSustain(_ down: Bool) {
        sustain = down
        guard let route, pedalSent != down else { return }
        if transmit(0xB0, 64, down ? 127 : 0, to: route) { pedalSent = down }
        else { deliveryFailed() }
    }

    func silence() {
        sustain = false
        silenceEndpoint()
    }

    private func silenceEndpoint() {
        if let route {
            if pedalSent, !transmit(0xB0, 64, 0, to: route) { pendingPedalUps.insert(route.id) }
            for pitch in sounding.sorted() where !transmit(0x80, pitch, 0, to: route) {
                pendingReleases[route.id, default: []].insert(pitch)
            }
        }
        sounding.removeAll()
        pedalSent = false
    }

    private func deliveryFailed() {
        silenceEndpoint()
        route = nil
        outputError = "MIDI playback is unavailable. Passage is using this device’s audio."
    }

    private func transmit(_ status: UInt8, _ data1: Int, _ data2: Int, to route: Destination) -> Bool {
        let word = 0x2000_0000 | UInt32(status | Self.channel) << 16 | UInt32(data1) << 8 | UInt32(data2)
        guard send(port, route.endpoint, word) == noErr else { return false }
        if status == 0x90 || status == 0x80 {
            let now = ProcessInfo.processInfo.systemUptime
            pruneEchoes(at: now)
            echoes.append(Echo(time: now, pitch: data1, down: status == 0x90, sources: route.returnSources))
        }
        return true
    }

    func isPlaybackEcho(from source: MIDIEndpointRef, channel: UInt8, pitch: Int, down: Bool) -> Bool {
        guard channel == Self.channel else { return false }
        pruneEchoes(at: ProcessInfo.processInfo.systemUptime)
        guard let index = echoes.firstIndex(where: {
            $0.pitch == pitch && $0.down == down && ($0.sources.isEmpty || $0.sources.contains(source))
        }) else { return false }
        echoes.remove(at: index)
        return true
    }

    private func pruneEchoes(at now: TimeInterval) {
        guard let first = echoes.first, first.time < now - 0.5 else { return }
        echoes.removeAll { $0.time < now - 0.5 }
    }
}

private func sendPracticeMIDIWord(_ port: MIDIPortRef, _ endpoint: MIDIEndpointRef, _ word: UInt32) -> OSStatus {
    var list = MIDIEventList()
    var message = word
    return withUnsafeMutablePointer(to: &list) { list in
        let packet = MIDIEventListInit(list, ._1_0)
        _ = MIDIEventListAdd(list, MemoryLayout<MIDIEventList>.size, packet, 0, 1, &message)
        return MIDISendEventList(port, endpoint, list)
    }
}
