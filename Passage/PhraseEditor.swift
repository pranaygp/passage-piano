import SwiftUI

@MainActor
struct PhraseEditor: View {
    @ObservedObject var input: PianoInput
    let onSave: (PracticeScore) -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var editingTitle: Bool
    @State private var title = ""
    @State private var meter = PhraseMeter.twelveEight
    @State private var tempo = 60
    @State private var length = PhraseLength.eighth
    @State private var hand = Hand.right
    @State private var octave = 4
    @State private var draft: [Int: Hand] = [:]
    @State private var touched: Set<Int> = []
    @State private var entries: [PhraseEntry] = []

    private let ink = Studio.ink
    private let panel = Studio.panel
    private let lime = Color.accentColor
    private let lavender = Studio.lilac

    private var cursor: Double { entries.reduce(0) { $0 + $1.length.beats } }
    private var low: Int { (octave + 1) * 12 }
    private var high: Int { min(low + 11, 127) }
    private var canSave: Bool {
        !draft.isEmpty || entries.contains { !$0.pitches.isEmpty }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("Enter a phrase")
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)

                    VStack(alignment: .leading, spacing: 10) {
                        TextField("Phrase name", text: $title)
                            .textFieldStyle(.plain)
                            .focused($editingTitle)
                            .submitLabel(.done)
                            .padding(12)
                            .background(panel, in: RoundedRectangle(cornerRadius: 10))
                            .accessibilityLabel("Phrase name")
                        HStack {
                            Menu {
                                Picker("Time signature", selection: $meter) {
                                    ForEach(PhraseMeter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                                }
                            } label: {
                                Label(meter.rawValue, systemImage: "chevron.up.chevron.down")
                                    .labelStyle(.titleAndIcon)
                            }
                            .accessibilityLabel("Time signature, \(meter.rawValue)")
                            Spacer()
                            Stepper(value: $tempo, in: 20...240) {
                                Text("\(meter.tempoUnit) = \(tempo)")
                                    .monospacedDigit()
                            }
                            .fixedSize()
                            .accessibilityLabel("\(meter.compound ? "Dotted quarter" : "Quarter") notes per minute")
                            .accessibilityValue("\(tempo)")
                        }
                        .font(.subheadline)
                    }

                    Divider()
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Bar \(Int(cursor / meter.beatsPerBar) + 1)")
                                    .font(.title3.weight(.semibold))
                                let offset = cursor.truncatingRemainder(dividingBy: meter.beatsPerBar)
                                let position = 1 + (meter.compound ? offset * 2 : offset)
                                Text("\(meter.compound ? "Eighth" : "Quarter") \(position.formatted()) of \(meter.unitsPerBar)")
                                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Menu {
                                Picker("Note length", selection: $length) {
                                    ForEach(PhraseLength.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Text(length.rawValue)
                                    Image(systemName: "chevron.down").font(.caption2.bold())
                                }
                            }
                            .accessibilityLabel("Step length, \(length.rawValue)")
                        }
                        Picker("Hand for new notes", selection: $hand) {
                            Text("Left hand").tag(Hand.left)
                            Text("Right hand").tag(Hand.right)
                        }
                        .pickerStyle(.segmented)
                        Text("Tap or play the notes that sound together. Switch hands to add both parts to a chord.")
                            .font(.footnote).foregroundStyle(.secondary)

                        HStack {
                            octaveButton(delta: -1)
                            Spacer()
                            Text("\(name(low)) – \(name(high))")
                                .font(.subheadline.monospacedDigit())
                            Spacer()
                            octaveButton(delta: 1)
                        }
                        PianoKeyboard(low: low, high: high, targets: draft, pressed: touched, keyID: "entry-key",
                                      onKey: { pitch, down, _ in touch(pitch, down) })
                            .frame(height: 92)

                        if !draft.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(draft.keys.sorted(), id: \.self) { pitch in
                                        Button {
                                            draft.removeValue(forKey: pitch)
                                        } label: {
                                            HStack(spacing: 4) {
                                                Text("\(draft[pitch] == .left ? "L" : "R") · \(name(pitch))")
                                                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                                            }
                                            .font(.caption.bold()).foregroundStyle(Studio.canvasInk)
                                            .padding(.horizontal, 8).frame(minHeight: 30)
                                            .background(draft[pitch] == .right ? Studio.lime : lavender, in: Capsule())
                                        }
                                        .accessibilityLabel("Remove \(name(pitch)), \(draft[pitch] == .left ? "left" : "right") hand")
                                    }
                                }
                            }
                        }

                        HStack(spacing: 10) {
                            Button {
                                appendDraft()
                            } label: {
                                Label(draft.count > 1 ? "Add chord" : "Add note", systemImage: "plus")
                                    .font(.subheadline.bold())
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .foregroundStyle(.white)
                                    .background(lime, in: RoundedRectangle(cornerRadius: 10))
                            }
                            .disabled(draft.isEmpty).opacity(draft.isEmpty ? 0.45 : 1)
                            Button {
                                editingTitle = false
                                entries.append(PhraseEntry(pitches: [:], length: length))
                            } label: {
                                Text("Add rest")
                                    .font(.subheadline.weight(.medium))
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .background(panel, in: RoundedRectangle(cornerRadius: 10))
                            }
                            .disabled(!draft.isEmpty).opacity(draft.isEmpty ? 1 : 0.45)
                        }
                    }
                    if let last = entries.last {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(entries.count) \(entries.count == 1 ? "step" : "steps") entered").font(.subheadline.bold())
                                let noteText = last.pitches.isEmpty ? "Rest" : last.pitches.keys.sorted().map(name).joined(separator: " + ")
                                Text("\(noteText) · \(last.length.rawValue)").font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Undo last") { entries.removeLast() }
                                .font(.subheadline).frame(minHeight: 44)
                        }
                    }
                }
                .padding(.horizontal, 20).padding(.top, 6).padding(.bottom, 22)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(ink.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save).disabled(!canSave)
                }
            }
            .toolbarBackground(ink, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
        }
        .buttonStyle(.plain)
        .tint(lime)
        .onReceive(NotificationCenter.default.publisher(for: .init("PassagePhraseKey"))) { event in
            guard let note = event.object as? NSNumber, (0...127).contains(note.intValue) else { return }
            let pitch = note.intValue
            draft[pitch] = hand
            octave = pitch / 12 - 1
        }
        .onDisappear {
            for pitch in touched { input.soundOff(pitch) }
        }
    }

    private func octaveButton(delta: Int) -> some View {
        Button {
            octave += delta
        } label: {
            Image(systemName: delta < 0 ? "chevron.left" : "chevron.right")
                .font(.subheadline.bold()).frame(width: 44, height: 36)
                .background(panel, in: RoundedRectangle(cornerRadius: 8))
        }
        .accessibilityLabel(delta < 0 ? "Lower octave" : "Higher octave")
        .disabled(!(-1...9).contains(octave + delta))
    }

    private func touch(_ pitch: Int, _ down: Bool) {
        if down {
            editingTitle = false
            guard touched.insert(pitch).inserted else { return }
            input.soundOn(pitch)
            if draft[pitch] == hand {
                draft.removeValue(forKey: pitch)
            } else {
                draft[pitch] = hand
            }
        } else {
            touched.remove(pitch)
            input.soundOff(pitch)
        }
    }

    private func appendDraft() {
        guard !draft.isEmpty else { return }
        editingTitle = false
        entries.append(PhraseEntry(pitches: draft, length: length))
        draft.removeAll()
    }

    private func save() {
        var final = entries
        if !draft.isEmpty { final.append(PhraseEntry(pitches: draft, length: length)) }
        var beat = 0.0
        var steps: [ScoreStep] = []
        for entry in final {
            if !entry.pitches.isEmpty {
                let notes = entry.pitches.sorted { $0.key < $1.key }.map { pitch, hand in
                    ScoreNote(pitch: pitch, hand: hand, duration: entry.length.beats)
                }
                steps.append(ScoreStep(beat: beat, notes: notes, bar: Int(beat / meter.beatsPerBar) + 1))
            }
            beat += entry.length.beats
        }
        guard !steps.isEmpty else { return }
        let displayName = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let signature = ScoreMeter(beat: 0, bar: 1, numerator: meter.unitsPerBar,
                                   denominator: meter.compound ? 8 : 4)
        onSave(PracticeScore(title: displayName.isEmpty ? "Untitled phrase" : displayName,
                             subtitle: "Entered phrase · \(meter.rawValue)",
                             bpm: Double(tempo) * signature.pulseLength, steps: steps,
                             meters: [signature], endBeat: beat))
    }

    private func name(_ pitch: Int) -> String {
        let names = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]
        return "\(names[pitch % 12])\(pitch / 12 - 1)"
    }
}

private struct PhraseEntry {
    let pitches: [Int: Hand]
    let length: PhraseLength
}

private enum PhraseLength: String, CaseIterable {
    case thirtySecond = "Thirty-second", sixteenth = "Sixteenth", eighth = "Eighth"
    case dottedEighth = "Dotted eighth", quarter = "Quarter", dottedQuarter = "Dotted quarter"
    case half = "Half", dottedHalf = "Dotted half", whole = "Whole"

    var beats: Double {
        switch self {
        case .thirtySecond: 0.125
        case .sixteenth: 0.25
        case .eighth: 0.5
        case .dottedEighth: 0.75
        case .quarter: 1
        case .dottedQuarter: 1.5
        case .half: 2
        case .dottedHalf: 3
        case .whole: 4
        }
    }
}

private enum PhraseMeter: String, CaseIterable {
    case twoFour = "2/4", threeFour = "3/4", fourFour = "4/4"
    case sixEight = "6/8", nineEight = "9/8", twelveEight = "12/8"

    var compound: Bool { self == .sixEight || self == .nineEight || self == .twelveEight }
    var tempoUnit: String { compound ? "♩." : "♩" }
    var unitsPerBar: Int { Int(beatsPerBar * (compound ? 2 : 1)) }
    var beatsPerBar: Double {
        switch self {
        case .twoFour: 2
        case .threeFour, .sixEight: 3
        case .fourFour: 4
        case .nineEight: 4.5
        case .twelveEight: 6
        }
    }
}
