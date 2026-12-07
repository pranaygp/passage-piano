import AVFAudio
import CoreMIDI
import XCTest
@testable import Passage

final class PianoInputTests: XCTestCase {
    func testPerformanceTimingUsesIndividualMIDIPacketsInABatch() throws {
        var list = MIDIEventList()
        let start = AVAudioTime.hostTime(forSeconds: 421)
        let next = AVAudioTime.hostTime(forSeconds: 421.375)
        let events = try withUnsafeMutablePointer(to: &list) { pointer in
            let capacity = MemoryLayout<MIDIEventList>.size
            let packet = MIDIEventListInit(pointer, ._1_0)
            var chord: [UInt32] = [0x20903C64, 0x20904064]
            let afterChord = try XCTUnwrap(MIDIEventListAdd(pointer, capacity, packet, start, 2, &chord))
            var note: UInt32 = 0x20904364
            _ = try XCTUnwrap(MIDIEventListAdd(pointer, capacity, afterChord, next, 1, &note))
            return readPianoEvents(pointer)
        }
        XCTAssertEqual(events, [
            .note(channel: 0, pitch: 60, down: true, timestamp: AVAudioTime.seconds(forHostTime: start)),
            .note(channel: 0, pitch: 64, down: true, timestamp: AVAudioTime.seconds(forHostTime: start)),
            .note(channel: 0, pitch: 67, down: true, timestamp: AVAudioTime.seconds(forHostTime: next))
        ])
    }

    @MainActor
    func testKeyboardHotPlugAndNoteDelivery() async throws {
        let input = PianoInput()
        input.start()
        defer { input.stop() }
        XCTAssertNil(input.inputError)

        var client = MIDIClientRef()
        XCTAssertEqual(MIDIClientCreateWithBlock("Passage test" as CFString, &client, nil), noErr)
        defer { MIDIClientDispose(client) }
        let name = "Test piano \(UUID().uuidString)"
        var source = MIDIEndpointRef()
        let status = MIDISourceCreateWithProtocol(client, name as CFString, ._1_0, &source)
        try XCTSkipUnless(status == noErr, "Core MIDI could not publish a virtual keyboard (\(status)).")
        defer { if source != 0 { MIDIEndpointDispose(source) } }
        try await waitUntil { input.sourceNames.contains { $0.contains(name) } }

        var pressed: [Int] = []
        var released: [Int] = []
        input.onNote = { pitch, down, _ in
            if down { pressed.append(pitch) } else { released.append(pitch) }
        }
        // A chord, velocity-zero note-off, ordinary note-off, and a held G.
        let messages: [UInt32] = [0x20903C64, 0x20904064, 0x20903C00, 0x20804000, 0x20904364]
        var list = MIDIEventList()
        withUnsafeMutablePointer(to: &list) { pointer in
            let packet = MIDIEventListInit(pointer, ._1_0)
            _ = MIDIEventListAdd(pointer, MemoryLayout<MIDIEventList>.size, packet, 0, messages.count, messages)
            XCTAssertEqual(MIDIReceivedEventList(source, pointer), noErr)
        }
        try await waitUntil { pressed.count == 3 }
        XCTAssertEqual(pressed, [60, 64, 67])
        XCTAssertEqual(released, [60, 64])

        XCTAssertEqual(MIDIEndpointDispose(source), noErr)
        source = 0
        try await waitUntil { !input.sourceNames.contains { $0.contains(name) } }
        XCTAssertEqual(released, [60, 64, 67])
    }

    @MainActor
    func testIdleNetworkSessionIsHiddenWhileUSBAndPeerChangesRemainDiscoverable() async throws {
        var client = MIDIClientRef()
        XCTAssertEqual(MIDIClientCreateWithBlock("Passage connection test" as CFString, &client, nil), noErr)
        defer { MIDIClientDispose(client) }
        var network = MIDIEndpointRef()
        var keyboard = MIDIEndpointRef()
        let suffix = UUID().uuidString
        let networkName = "RTP test \(suffix)"
        // A physical or software keyboard's display name should never decide whether it is a network endpoint.
        let keyboardName = "Network Session Keyboard \(suffix)"
        let networkStatus = MIDISourceCreateWithProtocol(client, networkName as CFString, ._1_0, &network)
        try XCTSkipUnless(networkStatus == noErr, "Core MIDI could not publish the test network source.")
        defer { MIDIEndpointDispose(network) }
        let keyboardStatus = MIDISourceCreateWithProtocol(client, keyboardName as CFString, ._1_0, &keyboard)
        try XCTSkipUnless(keyboardStatus == noErr, "Core MIDI could not publish the test keyboard.")
        defer { MIDIEndpointDispose(keyboard) }

        var hasPeer = false
        let input = PianoInput(networkSession: { .init(source: network, hasPeers: hasPeer) })
        input.start()
        defer { input.stop() }
        try await waitUntil { input.sourceNames.contains { $0.contains(keyboardName) } }
        XCTAssertFalse(input.sourceNames.contains { $0.contains(networkName) })

        let changed = Notification.Name(MIDINetworkNotificationSessionDidChange)
        hasPeer = true
        NotificationCenter.default.post(name: changed, object: nil)
        try await waitUntil { input.sourceNames.contains { $0.contains(networkName) } }

        hasPeer = false
        NotificationCenter.default.post(name: changed, object: nil)
        try await waitUntil { !input.sourceNames.contains { $0.contains(networkName) } }
        XCTAssertTrue(input.sourceNames.contains { $0.contains(keyboardName) })
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), "Timed out waiting for Core MIDI", file: file, line: line)
    }
}
