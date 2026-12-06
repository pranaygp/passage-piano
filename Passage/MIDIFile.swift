import Foundation

enum MIDIFile {
    enum ImportError: LocalizedError {
        case invalid, format, timing, empty, tooLarge

        var errorDescription: String? {
            switch self {
            case .invalid: "This file is damaged or isn't a Standard MIDI File."
            case .format: "Choose a format 0 or format 1 MIDI file."
            case .timing: "Choose a MIDI file saved with ticks per quarter note instead of SMPTE timecode."
            case .empty: "This file has no pitched notes to practice."
            case .tooLarge: "This MIDI file is too large to open on the practice roll."
            }
        }
    }

    static func read(data: Data, title: String) throws -> PracticeScore {
        guard data.count <= 16 * 1024 * 1024 else { throw ImportError.tooLarge }
        var file = Cursor(bytes: Array(data), offset: 0, end: data.count)
        guard try file.integer(4) == 0x4D546864 else { throw ImportError.invalid } // MThd
        let headerSize = try file.integer(4)
        var header = try file.take(headerSize)
        let format = try header.integer(2)
        let tracks = try header.integer(2)
        let division = try header.integer(2)
        guard format == 0 || format == 1 else { throw ImportError.format }
        guard tracks > 0, format != 0 || tracks == 1 else { throw ImportError.invalid }
        guard division & 0x8000 == 0, division > 0 else { throw ImportError.timing }

        var song = FileContents()
        var trackIndex = 0
        while trackIndex < tracks {
            let kind = try file.integer(4)
            let count = try file.integer(4)
            var chunk = try file.take(count)
            guard kind == 0x4D54726B else { continue } // Ignore extension chunks.
            try song.readTrack(&chunk, track: trackIndex, division: division)
            trackIndex += 1
        }
        return try song.score(fallbackTitle: title, division: division)
    }
}

private struct Cursor {
    let bytes: [UInt8]
    var offset: Int
    let end: Int

    mutating func take(_ count: Int) throws -> Cursor {
        guard count <= end - offset else { throw MIDIFile.ImportError.invalid }
        defer { offset += count }
        return Cursor(bytes: bytes, offset: offset, end: offset + count)
    }

    mutating func byte() throws -> Int {
        guard offset < end else { throw MIDIFile.ImportError.invalid }
        defer { offset += 1 }
        return Int(bytes[offset])
    }

    mutating func dataByte() throws -> Int {
        let value = try byte()
        guard value < 0x80 else { throw MIDIFile.ImportError.invalid }
        return value
    }

    mutating func integer(_ count: Int) throws -> Int {
        var value = 0
        for _ in 0..<count { value = try value << 8 | byte() }
        return value
    }

    mutating func variableLength() throws -> Int {
        var value = 0
        for _ in 0..<4 {
            let next = try byte()
            value = value << 7 | (next & 0x7F)
            if next < 0x80 { return value }
        }
        throw MIDIFile.ImportError.invalid
    }
}

private struct Voice: Hashable {
    let track: Int
    let channel: Int
}

private struct RawNote {
    let start: Int
    var end: Int
    let pitch: Int
    let voice: Voice
    let velocity: Int
}

private struct Meter {
    let tick: Int
    let numerator: Int
    let denominator: Int

    func measureNumber(at tick: Int, division: Int, roundingUp: Bool = false) -> Int {
        let length = division * 4 * numerator
        let elapsed = (tick - self.tick) * denominator
        return (elapsed + (roundingUp ? length - 1 : 0)) / length
    }
}

private struct FileContents {
    var notes = [RawNote]()
    var names = [Int: String]()
    var meters = [Meter]()
    var tempos = [(tick: Int, microseconds: Int)]()
    var endTick = 0
    var pickup = false
    var pedals = [(tick: Int, channel: Int, value: Int)]()
    var keySignaturesByTick = [Int: ScoreKeySignature]()

    mutating func readTrack(_ chunk: inout Cursor, track: Int, division: Int) throws {
        // A key may be struck again before its previous note-off. Pair releases in onset order.
        var pending = [Int: ArraySlice<Int>]()
        var tick = 0
        var previousStatus: Int?
        while chunk.offset < chunk.end {
            tick += try chunk.variableLength()
            guard chunk.offset < chunk.end else { throw MIDIFile.ImportError.invalid }
            let status: Int
            if chunk.bytes[chunk.offset] >= 0x80 {
                status = try chunk.byte()
                previousStatus = status < 0xF0 ? status : nil
            } else if let previousStatus {
                status = previousStatus
            } else {
                throw MIDIFile.ImportError.invalid
            }

            if status == 0xFF {
                let type = try chunk.byte()
                let length = try chunk.variableLength()
                var value = try chunk.take(length)
                switch type {
                case 0x03 where length > 0 && names[track] == nil:
                    let text = value.bytes[value.offset..<min(value.end, value.offset + 256)]
                    let name = String(bytes: text, encoding: .utf8) ?? String(bytes: text, encoding: .isoLatin1)
                    names[track] = name?.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
                case 0x51 where length == 3:
                    let micros = try value.integer(3)
                    guard micros > 0 else { throw MIDIFile.ImportError.invalid }
                    tempos.append((tick, micros))
                case 0x06 where tick == 0 && length == 6:
                    if value.bytes[value.offset..<value.end].elementsEqual("Pickup".utf8) { pickup = true }
                case 0x58 where length == 4:
                    let numerator = try value.byte()
                    let exponent = try value.byte()
                    guard numerator > 0, exponent <= 8 else { throw MIDIFile.ImportError.invalid }
                    meters.append(Meter(tick: tick, numerator: numerator, denominator: 1 << exponent))
                case 0x59 where length == 2:
                    let fifths = Int(Int8(bitPattern: UInt8(try value.byte())))
                    let mode = try value.byte()
                    if (-7...7).contains(fifths), mode <= 1 {
                        keySignaturesByTick[tick] = ScoreKeySignature(beat: Double(tick) / Double(division),
                                                                     fifths: fifths, isMinor: mode == 1)
                    }
                default:
                    break
                }
                if type == 0x2F { break }
            } else if status == 0xF0 || status == 0xF7 {
                let length = try chunk.variableLength()
                _ = try chunk.take(length)
            } else {
                guard status < 0xF0 else { throw MIDIFile.ImportError.invalid }
                let command = status >> 4
                let channel = status & 0x0F
                let pitch = try chunk.dataByte()
                if command == 0xC || command == 0xD { continue }
                let velocity = try chunk.dataByte()
                if channel != 9, command == 0xB, pitch == 64 { pedals.append((tick, channel, velocity)) }
                guard channel != 9, command == 0x8 || command == 0x9 else { continue }

                let key = channel * 128 + pitch
                if command == 0x9 && velocity > 0 {
                    guard notes.count < 250_000 else { throw MIDIFile.ImportError.tooLarge }
                    pending[key, default: []].append(notes.count)
                    notes.append(RawNote(start: tick, end: tick, pitch: pitch, voice: Voice(track: track, channel: channel),
                                         velocity: velocity))
                } else if let index = pending[key]?.popFirst() {
                    notes[index].end = max(notes[index].start + 1, tick)
                    if pending[key]?.isEmpty == true { pending.removeValue(forKey: key) }
                }
            }
        }
        for indices in pending.values {
            for index in indices {
                let start = notes[index].start
                notes[index].end = tick > start ? tick : start + division
            }
        }
        endTick = max(endTick, tick)
    }

    /// A new signature starts a measure, even when the previous measure was partial.
    private func meterSegments(division: Int) -> [(meter: Meter, bar: Int)] {
        let ordered = meters.sorted { $0.tick < $1.tick }
        let initial = Meter(tick: 0, numerator: 4, denominator: 4)
        var segments = [(meter: initial, bar: 1)]
        for (index, change) in ordered.enumerated() {
            // Prefer the final declaration when several tracks specify the same tick.
            if index + 1 < ordered.count, ordered[index + 1].tick == change.tick { continue }
            let previous = segments[segments.count - 1]
            if previous.meter.numerator == change.numerator, previous.meter.denominator == change.denominator { continue }
            if change.tick == 0 {
                segments[0] = (change, 1)
            } else {
                let delta = previous.meter.measureNumber(at: change.tick, division: division, roundingUp: true)
                segments.append((change, previous.bar + delta))
            }
        }
        return segments
    }

    func score(fallbackTitle: String, division: Int) throws -> PracticeScore {
        let ordered = notes.sorted { $0.start < $1.start }
        guard !ordered.isEmpty else { throw MIDIFile.ImportError.empty }
        let orderedTempos = tempos.sorted { $0.tick < $1.tick }
        var changes = [ScoreTempo]()
        for (index, tempo) in orderedTempos.enumerated() {
            if index + 1 < orderedTempos.count, orderedTempos[index + 1].tick == tempo.tick { continue }
            let bpm = 60_000_000 / Double(tempo.microseconds)
            if changes.last?.bpm != bpm {
                changes.append(ScoreTempo(beat: Double(tempo.tick) / Double(division), bpm: bpm))
            }
        }
        let bpm = changes.first?.beat == 0 ? changes[0].bpm : 120
        let voiceHands = assignedHands()
        let signatures = meterSegments(division: division)
        var signatureIndex = 0
        var index = 0
        var steps = [ScoreStep]()
        while index < ordered.count {
            let tick = ordered[index].start
            while signatureIndex + 1 < signatures.count, signatures[signatureIndex + 1].meter.tick <= tick {
                signatureIndex += 1
            }
            let segment = signatures[signatureIndex]
            let bar = segment.bar + segment.meter.measureNumber(at: tick, division: division)
            guard bar <= 65_536 else { throw MIDIFile.ImportError.tooLarge }
            var chord = [Int: ScoreNote]()
            repeat {
                let raw = ordered[index]
                let hand = voiceHands[raw.voice] ?? (raw.pitch < 60 ? .left : .right)
                let duration = Double(raw.end - raw.start) / Double(division)
                // Layered patches sometimes double a pitch at precisely the same tick.
                if chord[raw.pitch].map({ $0.duration < duration }) ?? true {
                    chord[raw.pitch] = ScoreNote(pitch: raw.pitch, hand: hand, duration: duration, velocity: raw.velocity)
                }
                index += 1
            } while index < ordered.count && ordered[index].start == tick
            steps.append(ScoreStep(beat: Double(tick) / Double(division),
                                   notes: chord.values.sorted { $0.pitch < $1.pitch }, bar: bar))
        }
        let timeline = signatures.map { segment in
            ScoreMeter(beat: Double(segment.meter.tick) / Double(division), bar: segment.bar,
                       numerator: segment.meter.numerator, denominator: segment.meter.denominator)
        }
        let lastTick = notes.reduce(endTick) { max($0, $1.end) }
        var pedalChanges = [ScorePedal]()
        var downChannels = Set<Int>()
        // A physical piano has a single damper pedal. Coalesce copies sent to both hand channels.
        for pedal in pedals.sorted(by: { ($0.tick, $0.value >= 64 ? 1 : 0) < ($1.tick, $1.value >= 64 ? 1 : 0) }) {
            let wasDown = !downChannels.isEmpty
            if pedal.value >= 64 { downChannels.insert(pedal.channel) } else { downChannels.remove(pedal.channel) }
            if wasDown != !downChannels.isEmpty {
                pedalChanges.append(ScorePedal(beat: Double(pedal.tick) / Double(division), down: !downChannels.isEmpty))
            }
        }
        var keyChanges = [ScoreKeySignature]()
        for key in keySignaturesByTick.values.sorted(by: { $0.beat < $1.beat }) {
            if key.fifths != keyChanges.last?.fifths || key.isMinor != keyChanges.last?.isMinor {
                keyChanges.append(key)
            }
        }
        return PracticeScore(title: songTitle(fallbackTitle), subtitle: "Imported MIDI", bpm: bpm,
                             steps: steps, meters: timeline, endBeat: Double(lastTick) / Double(division),
                             tempos: changes.isEmpty ? nil : changes, pickup: pickup ? true : nil,
                             pedals: pedalChanges.isEmpty ? nil : pedalChanges,
                             keySignatures: keyChanges.isEmpty ? nil : keyChanges)
    }

    private func namedHand(_ track: Int) -> Hand? {
        let words = (names[track] ?? "").lowercased().replacingOccurrences(of: ".", with: "")
            .split(whereSeparator: { !$0.isLetter })
        let left = words.contains { ["left", "lh", "lefthand", "bass"].contains($0) }
        let right = words.contains { ["right", "rh", "righthand", "treble"].contains($0) }
        guard left != right else { return nil }
        return left ? .left : .right
    }

    private func assignedHands() -> [Voice: Hand] {
        var registers = [Voice: (sum: Int, count: Int)]()
        for note in notes {
            registers[note.voice, default: (0, 0)].sum += note.pitch
            registers[note.voice, default: (0, 0)].count += 1
        }
        var hands = [Voice: Hand]()
        for voice in registers.keys { hands[voice] = namedHand(voice.track) }
        guard registers.count == 2 else { return hands }

        let voices = registers.map { (voice: $0.key, average: Double($0.value.sum) / Double($0.value.count)) }
            .sorted { $0.average < $1.average }
        let low = voices[0].voice
        let high = voices[1].voice
        switch (hands[low], hands[high]) {
        case (nil, let known?): hands[low] = known == .left ? .right : .left
        case (let known?, nil): hands[high] = known == .left ? .right : .left
        case (nil, nil) where voices[1].average - voices[0].average >= 4:
            hands[low] = .left
            hands[high] = .right
        default: break
        }
        return hands
    }

    private func songTitle(_ fallback: String) -> String {
        if let name = names[0], !name.isEmpty, namedHand(0) == nil,
           !["piano", "acoustic grand piano", "conductor", "control track", "tempo", "tempo track", "untitled"].contains(name.lowercased()),
           !name.lowercased().hasPrefix("track ") {
            return name
        }
        var name = fallback.trimmingCharacters(in: .whitespacesAndNewlines)
        if ["mid", "midi"].contains((name as NSString).pathExtension.lowercased()) {
            name = (name as NSString).deletingPathExtension
        }
        return name.isEmpty ? "Imported piece" : name
    }
}
