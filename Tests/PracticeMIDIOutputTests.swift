import CoreMIDI
import XCTest
@testable import Passage

@MainActor
final class PracticeMIDIOutputTests: XCTestCase {
    private let piano = PracticeMIDIOutput.Destination(id: 321, name: "Piano", endpoint: 31, returnSources: [32])
    private let keyboard = PracticeMIDIOutput.Destination(id: 421, name: "Keyboard", endpoint: 41, returnSources: [42])

    func testOnlyAnExplicitDestinationPlaysAndItsEchoNeverCountsAsAnAttack() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var words: [UInt32] = []
        var endpoints: [MIDIEndpointRef] = []
        let output = PracticeMIDIOutput(defaults: defaults) { _, endpoint, word in
            words.append(word)
            endpoints.append(endpoint)
            return noErr
        }
        output.updateDestinations([piano, keyboard])
        XCTAssertFalse(output.noteOn(60, velocity: 105))
        XCTAssertTrue(words.isEmpty)

        output.select(piano.id)
        output.setSustain(true)
        XCTAssertTrue(output.noteOn(60, velocity: 105))
        XCTAssertFalse(output.isPlaybackEcho(from: 32, channel: 0, pitch: 60, down: true))
        XCTAssertFalse(output.isPlaybackEcho(from: 42, channel: 15, pitch: 60, down: true))
        XCTAssertFalse(output.isPlaybackEcho(from: 32, channel: 15, pitch: 61, down: true))
        XCTAssertTrue(output.isPlaybackEcho(from: 32, channel: 15, pitch: 60, down: true))
        XCTAssertFalse(output.isPlaybackEcho(from: 32, channel: 15, pitch: 60, down: true))

        output.select(keyboard.id)
        XCTAssertEqual(words, [0x20BF407F, 0x209F3C69, 0x20BF4000, 0x208F3C00])
        XCTAssertTrue(endpoints.allSatisfy { $0 == piano.endpoint })
        XCTAssertTrue(output.noteOn(65, velocity: 71))
        output.setSustain(false)
        output.noteOff(65)
        XCTAssertEqual(Array(words.suffix(4)), [0x20BF407F, 0x209F4147, 0x20BF4000, 0x208F4100])
        XCTAssertEqual(Array(endpoints.suffix(4)), Array(repeating: keyboard.endpoint, count: 4))

        let reopened = PracticeMIDIOutput(defaults: defaults) { _, _, _ in noErr }
        reopened.updateDestinations([piano])
        XCTAssertEqual(reopened.preferredID, keyboard.id)
        XCTAssertFalse(reopened.noteOn(65, velocity: 71))
        reopened.updateDestinations([piano, keyboard])
        XCTAssertTrue(reopened.noteOn(65, velocity: 71))
        reopened.select(nil)
        XCTAssertFalse(reopened.noteOn(60, velocity: 105))
        XCTAssertNil(PracticeMIDIOutput(defaults: defaults).preferredID)
    }

    func testUnplugFallsBackAndReleasesPianoAndPedalWhenItReturns() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var available = true
        var words: [UInt32] = []
        let output = PracticeMIDIOutput(defaults: defaults) { _, _, word in
            guard available else { return kMIDIUnknownEndpoint }
            words.append(word)
            return noErr
        }
        output.updateDestinations([piano])
        output.select(piano.id)
        output.setSustain(true)
        XCTAssertTrue(output.noteOn(62, velocity: 77))
        available = false
        XCTAssertFalse(output.noteOn(64, velocity: 77))
        XCTAssertNotNil(output.outputError)
        output.updateDestinations([])
        XCTAssertFalse(output.noteOn(64, velocity: 77))
        available = true
        output.updateDestinations([piano])
        XCTAssertNil(output.outputError)
        XCTAssertEqual(words, [0x20BF407F, 0x209F3E4D, 0x20BF4000, 0x208F3E00])
        XCTAssertTrue(output.noteOn(64, velocity: 77))
        output.silence()
        XCTAssertEqual(Array(words.suffix(4)), [0x20BF407F, 0x209F404D, 0x20BF4000, 0x208F4000])
    }
}
