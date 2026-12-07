import SwiftUI

extension PracticeMode {
    var displayName: String {
        switch self {
        case .learn: "Wait for notes"
        case .inTime: "Keep tempo"
        case .listen: "Listen"
        }
    }

    var symbol: String {
        switch self {
        case .learn: "pianokeys"
        case .inTime: "metronome"
        case .listen: "headphones"
        }
    }
}

struct PracticeOptionsView: View {
    @ObservedObject var session: PracticeSession
    @ObservedObject var input: PianoInput
    @Binding var showHints: Bool
    @Binding var metronome: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showingInput = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Practice style") {
                    modeChoice(.learn, detail: session.settings.allowIncorrectNotes
                               ? "Play at your pace. Each note or chord you try moves the roll."
                               : "The roll waits for the right notes. If you skip ahead and keep playing, it follows you.")
                    if session.settings.mode == .learn {
                        Toggle("Allow incorrect notes", isOn: Binding(
                            get: { session.settings.allowIncorrectNotes },
                            set: { enabled in change { $0.allowIncorrectNotes = enabled } }
                        ))
                        .accessibilityHint("Advance after each attempted note or chord and count mistakes in the score.")
                        .accessibilityIdentifier("allowIncorrectNotes")
                    }
                    modeChoice(.inTime, detail: "Play through missed notes and see your score at the end.")
                    modeChoice(.listen, detail: "Hear the phrase at your practice tempo.")
                }
                Section {
                    let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
                    layout {
                        handButton(.left)
                        handButton(.right)
                    }
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
                    .listRowBackground(Color.clear)
                    if let other = session.settings.hands.otherHand {
                        Toggle(other == .left ? "Auto-play left hand" : "Auto-play right hand", isOn: Binding(
                            get: { session.settings.playsOtherHand },
                            set: { enabled in change { $0.playsOtherHand = enabled } }
                        ))
                        .accessibilityHint(session.settings.mode == .learn ? "The other hand follows your playing tempo." : "Hear this part at the practice tempo.")
                        .accessibilityIdentifier("playOtherHand")
                        Toggle(other == .left ? "Show left hand" : "Show right hand", isOn: Binding(
                            get: { session.settings.showsOtherHand },
                            set: { enabled in change { $0.showsOtherHand = enabled } }
                        ))
                        .accessibilityHint("Show this part as outlined notes when note hints are on.")
                        .accessibilityIdentifier("showOtherHand")
                    }
                } header: {
                    Text("Hands")
                } footer: {
                    if session.settings.mode == .learn && session.settings.hands != .both &&
                        (session.settings.playsOtherHand || session.settings.showsOtherHand) {
                        Text("The other hand follows your playing tempo.")
                    }
                }
                if session.settings.mode != .learn {
                    Section("Tempo") {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("\(Int((session.settings.speed * 100).rounded()))%").fontWeight(.semibold)
                                Spacer()
                                Text("\(session.pulseBPM) BPM").foregroundStyle(.secondary)
                            }.monospacedDigit()
                            Slider(value: Binding(get: { session.settings.speed }, set: session.setSpeed), in: 0.25...1.25, step: 0.05)
                                .accessibilityLabel("Playback speed")
                                .accessibilityValue("\(Int((session.settings.speed * 100).rounded())) percent")
                        }
                        if session.settings.mode == .inTime { Toggle("Metronome", isOn: $metronome) }
                    }
                }
                Section("Piano roll") {
                    Toggle("Show note hints", isOn: $showHints)
                    if let key = session.score.keySignature(atBeat: session.beat) {
                        LabeledContent("Current key", value: key.name)
                    }
                }
                Section {
                    Button { showingInput = true } label: {
                        HStack {
                            Label("Piano input", systemImage: "pianokeys")
                                .foregroundStyle(.primary)
                            Spacer()
                            Text(input.sourceNames.first ?? "Touch keyboard")
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.trailing)
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                    }.accessibilityIdentifier("input")
                }
            }
            .navigationTitle("Practice settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("doneSettings")
                }
            }
            .sheet(isPresented: $showingInput) { ConnectionView(input: input) }
        }
        .presentationDetents([.large])
    }

    private func modeChoice(_ mode: PracticeMode, detail: String) -> some View {
        let active = session.settings.mode == mode
        return Button { change { $0.mode = mode } } label: {
            HStack(spacing: 12) {
                Image(systemName: mode.symbol).font(.title3).frame(width: 29)
                VStack(alignment: .leading, spacing: 2) {
                    Text(mode.displayName).font(.body.weight(.semibold))
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 6)
                Image(systemName: active ? "checkmark.circle.fill" : "circle")
                    .font(.title3).foregroundStyle(active ? .primary : .tertiary)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(.primary)
            .contentShape(Rectangle()).frame(minHeight: 46)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(mode.displayName)
        .accessibilityHint(detail)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("style-\(mode.rawValue)")
    }

    private func handButton(_ hand: Hand) -> some View {
        let selected = session.settings.hands.includes(hand)
        let left = hand == .left
        return Button {
            let hands: Hands
            switch (hand, session.settings.hands) {
            case (.left, .both): hands = .right
            case (.right, .both): hands = .left
            case (.left, .right), (.right, .left): hands = .both
            default: return
            }
            change { $0.hands = hands }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: "hand.raised.fill")
                    .font(.title2)
                    .scaleEffect(x: left ? -1 : 1, y: 1)
                Text(left ? "Left" : "Right").font(.headline)
                Spacer(minLength: 1)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.body)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
            .foregroundStyle(selected ? Studio.canvasInk : Color.primary)
            .background(selected ? Studio.color(hand) : Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 14))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(left ? "Left hand" : "Right hand")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(selected && session.settings.hands != .both ? "At least one hand stays selected." : "")
        .accessibilityIdentifier(left ? "handLeft" : "handRight")
    }

    private func change(_ edit: (inout PracticeSettings) -> Void) {
        var settings = session.settings
        edit(&settings)
        if settings != session.settings { session.configure(settings) }
    }
}
