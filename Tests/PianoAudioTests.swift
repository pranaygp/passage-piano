import AVFAudio
import UIKit
import XCTest
@testable import Passage

@MainActor
final class PianoAudioTests: XCTestCase {
    func testBundledPianoSoundsTheSameAfterRestartAndDiffersFromTheDefaultSampler() throws {
        let engine = AVAudioEngine()
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        let click = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4_096)
        let graph = PianoAudioGraph(engine: engine, clickFormat: click)
        defer { engine.stop() }
        let sample = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).caf")
        try XCTUnwrap(NSDataAsset(name: "PracticePiano")).data.write(to: sample)
        defer { try? FileManager.default.removeItem(at: sample) }
        var loads = 0
        func sampleURL() -> URL {
            XCTAssertTrue(engine.isRunning)
            loads += 1
            return sample
        }

        try graph.start {}
        let factoryTone = try renderMiddleC(graph, format: format)
        engine.stop()
        try graph.start {}
        XCTAssertThrowsError(try graph.preparePiano(voice: .touch, sample: { throw CocoaError(.fileNoSuchFile) }, sustain: false))
        try graph.preparePiano(voice: .touch, sample: sampleURL, sustain: false)
        try graph.preparePiano(voice: .touch, sample: sampleURL, sustain: false)
        XCTAssertEqual(loads, 1)
        let first = try renderMiddleC(graph, format: format)

        engine.stop()
        try graph.start {}
        try graph.preparePiano(voice: .touch, sample: sampleURL, sustain: false)
        let resumed = try renderMiddleC(graph, format: format)
        XCTAssertEqual(loads, 2)
        XCTAssertGreaterThan(first.map(abs).max() ?? 0, 0.01)
        XCTAssertGreaterThan(correlation(first, resumed), 0.99)
        XCTAssertLessThan(abs(correlation(factoryTone, resumed)), 0.99)
    }

    func testStoppingAccompanimentLeavesAHeldTouchNoteAudibleAtTheSamePitch() throws {
        let engine = AVAudioEngine()
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        let click = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
        let graph = PianoAudioGraph(engine: engine, clickFormat: click)
        defer { engine.stop() }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).caf")
        try XCTUnwrap(NSDataAsset(name: "PracticePiano")).data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        try graph.start {}
        for voice in PianoVoice.allCases { try graph.preparePiano(voice: voice, sample: { url }, sustain: false) }
        let touch = graph.sampler(for: .touch)
        let score = graph.sampler(for: .score)
        XCTAssertFalse(touch === score)
        touch.startNote(60, withVelocity: 100, onChannel: 0)
        score.startNote(60, withVelocity: 72, onChannel: 0)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
        XCTAssertEqual(try engine.renderOffline(512, to: buffer), .success)
        score.stopNote(60, onChannel: 0)
        score.sendController(120, withValue: 0, onChannel: 0)
        for _ in 0..<8 { XCTAssertEqual(try engine.renderOffline(512, to: buffer), .success) }
        let samples = UnsafeBufferPointer(start: try XCTUnwrap(buffer.floatChannelData)[0], count: Int(buffer.frameLength))
        XCTAssertGreaterThan(samples.map(abs).max() ?? 0, 0.01)
    }

    private func renderMiddleC(_ graph: PianoAudioGraph, format: AVAudioFormat) throws -> [Float] {
        graph.sampler(for: .touch).startNote(60, withVelocity: 90, onChannel: 0)
        defer { graph.sampler(for: .touch).stopNote(60, onChannel: 0) }
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_096))
        var samples = [Float]()
        for _ in 0..<3 {
            XCTAssertEqual(try graph.engine.renderOffline(4_096, to: buffer), .success)
            let channels = try XCTUnwrap(buffer.floatChannelData)
            samples.append(contentsOf: UnsafeBufferPointer(start: channels[0], count: Int(buffer.frameLength)))
        }
        return samples
    }

    private func correlation(_ lhs: [Float], _ rhs: [Float]) -> Double {
        var product = 0.0, leftPower = 0.0, rightPower = 0.0
        for (left, right) in zip(lhs, rhs) {
            let a = Double(left), b = Double(right)
            product += a * b
            leftPower += a * a
            rightPower += b * b
        }
        guard leftPower > 0, rightPower > 0 else { return 0 }
        return product / sqrt(leftPower * rightPower)
    }
}
