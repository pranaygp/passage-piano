import SwiftUI

@main
struct PassageApp: App {
    var body: some Scene {
        WindowGroup {
            StudioView().defaultAppStorage(preferences)
        }
    }

    private var preferences: UserDefaults {
        #if DEBUG
        if let value = ProcessInfo.processInfo.environment["PASSAGE_UI_TEST_LIBRARY"],
           let id = UUID(uuidString: value), let suite = UserDefaults(suiteName: "PassageUITests." + id.uuidString) {
            return suite
        }
        #endif
        return .standard
    }
}

enum StudioSheet: String, Identifiable {
    case library, connection, editor, settings
    var id: String { rawValue }
}

private struct RangeDestination: Hashable {
    let songID: UUID
    let revision: Int
}

@MainActor
struct StudioView: View {
    @StateObject private var session = PracticeSession()
    @StateObject private var input = PianoInput()
    @StateObject private var library = SongLibrary()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var headerHeight: CGFloat = 48
    @State private var sheet: StudioSheet?
    @State private var rangeDestination: RangeDestination?
    @State private var showingEditorNext = false
    @State private var initialized = false
    @State private var loadedSongID: UUID?
    @AppStorage("Passage.showNoteHints") private var showHints = true
    @AppStorage("Passage.metronome") private var metronome = true

    var body: some View {
        NavigationStack {
            pianoWorkspace
                .background(Studio.canvasInk.ignoresSafeArea())
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { present(.library) } label: { Label("Library", systemImage: "books.vertical") }
                            .accessibilityIdentifier("library")
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { present(.settings) } label: { Label("Practice settings", systemImage: "gearshape") }
                            .accessibilityIdentifier("settings")
                    }
                    if #available(iOS 27.1, *) {
                        hintTool.visibilityPriority(.low)
                    } else {
                        hintTool
                    }
                    ToolbarItem(placement: .topBarTrailing) { modeMenu }
                    transportTools
                }
                .toolbarColorScheme(.dark, for: .navigationBar, .bottomBar)
                .navigationDestination(item: $rangeDestination) { destination in
                    PracticeRangeView(settings: session.settings, score: session.score, barCount: session.barCount,
                                      songID: destination.songID, input: input) { settings in
                        rememberRange(settings, in: destination)
                    }
                    .environmentObject(library)
                }
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onAppear(perform: initializeStudio)
        .task(id: scenePhase) {
            library.setFolderActive(scenePhase == .active)
            guard scenePhase == .active else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            connectInput()
            if sheet == nil && rangeDestination == nil { session.armLearn() }
        }
        .onChange(of: library.folderSongRevision) { _, _ in
            guard initialized else { return }
            input.silence()
            session.clearKeys()
            rangeDestination = nil
            if sheet == .settings { sheet = nil }
            restore()
            if sheet == nil && scenePhase == .active { session.armLearn() }
        }
        .onChange(of: rangeDestination) { previous, destination in
            guard destination == nil, let previous, isCurrent(previous) else { return }
            if let settings = library.bookmark?.settings, settings != session.settings {
                session.configure(settings)
            }
            if scenePhase == .active { session.armLearn() }
            else { session.pause() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                input.onNote = nil
                session.pause()
                session.clearKeys()
                input.silence()
                if initialized { savePosition() }
            }
            if phase == .background { input.stop() }
        }
        .accessibilityHidden(sheet != nil)
        .sheet(item: $sheet, onDismiss: {
            if showingEditorNext {
                showingEditorNext = false
                sheet = .editor
            } else if rangeDestination == nil && scenePhase == .active {
                session.armLearn()
            }
        }) { route in
            Group {
                switch route {
                case .library:
                    LibraryView(library: library, choose: { id in
                        library.select(id)
                        restore()
                        sheet = nil
                    }, add: { score in
                        library.add(score)
                        restore()
                        sheet = nil
                    }, makePhrase: {
                        showingEditorNext = true
                        sheet = nil
                    })
                case .editor:
                    PhraseEditor(input: input) { score in
                        library.add(score)
                        restore()
                        sheet = nil
                    }
                case .connection:
                    ConnectionView(input: input)
                case .settings:
                    PracticeOptionsView(session: session, input: input, showHints: $showHints,
                                        metronome: $metronome)
                }
            }
            .presentationDragIndicator(.visible)
        }
        .alert("Library", isPresented: Binding(get: { library.error != nil }, set: { if !$0 { library.error = nil } })) {
            Button("OK") { library.error = nil }
        } message: { Text(library.error ?? "") }
    }

    private var hintTool: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) { hintsButton }
    }

    private var modeMenu: some View {
        Menu {
            Picker("Practice mode", selection: Binding(get: { session.settings.mode }, set: { selectMode($0) })) {
                ForEach(PracticeMode.allCases, id: \.self) { mode in
                    Label(mode.displayName, systemImage: mode.symbol).tag(mode)
                }
            }
            .pickerStyle(.inline)
            if session.settings.mode == .learn {
                Divider()
                Toggle("Allow incorrect notes", isOn: Binding(get: { session.settings.allowIncorrectNotes }, set: { enabled in
                    var settings = session.settings
                    settings.allowIncorrectNotes = enabled
                    session.clearKeys()
                    session.configure(settings)
                    session.armLearn()
                }))
            }
        } label: {
            Label("Practice mode", systemImage: session.settings.mode.symbol)
        }
        .accessibilityLabel("Practice mode, " + session.settings.mode.displayName)
        .accessibilityIdentifier("quickPracticeMode")
    }

    private func selectMode(_ mode: PracticeMode) {
        guard mode != session.settings.mode else { return }
        session.pause()
        input.silence()
        session.clearKeys()
        var settings = session.settings
        settings.mode = mode
        session.configure(settings)
        if mode == .listen { session.start() }
        if mode == .learn { session.armLearn() }
    }

    @ToolbarContentBuilder
    private var transportTools: some ToolbarContent {
        ToolbarItemGroup(placement: .bottomBar) {
            Button { input.silence(); session.restart() } label: {
                Label("Restart phrase", systemImage: "backward.end.fill")
            }
            .accessibilityIdentifier("fullscreenRestart")
            Spacer()
            if session.settings.mode != .learn {
                playButton
                Spacer()
            }
            Button { session.setRepeat(!session.settings.repeats) } label: {
                Label(session.settings.repeats ? "Turn repeat off" : "Repeat phrase",
                      systemImage: session.settings.repeats ? "repeat.circle.fill" : "repeat")
            }
            .accessibilityValue(session.settings.repeats ? "On" : "Off")
            .accessibilityIdentifier("fullscreenRepeat")
        }
    }

    private func foldFrame(in geo: GeometryProxy) -> CGRect? {
        if #available(iOS 27.1, *) {
            let bounds = CGRect(origin: .zero, size: geo.size)
            return geo.reservedRegions(kind: .division, layoutDirectionBehavior: .fixed)
                .map { $0.frame.intersection(bounds) }
                .first { !$0.isNull && !$0.isEmpty }
        }
        return nil
    }

    private var pianoWorkspace: some View {
        VStack(spacing: 0) {
            workspaceHeader
            GeometryReader { geo in
                let keys = KeyLayout.fitting(session.pitchBounds)
                let height = min(154, max(52, geo.size.height * 0.22))
                let fold = foldFrame(in: geo)
                if let fold, fold.height > fold.width,
                   let halves = keys.split(at: fold.minX / max(1, geo.size.width - fold.width)) {
                    HStack(spacing: 0) {
                        instrumentPane(halves.lower, keyboardHeight: height)
                            .frame(width: fold.minX)
                        Color.clear.frame(width: fold.width)
                        instrumentPane(halves.upper, keyboardHeight: height, showsMessage: false)
                            .frame(width: geo.size.width - fold.maxX)
                    }
                    .environment(\.layoutDirection, .leftToRight)
                } else if let fold, fold.width >= fold.height {
                    VStack(spacing: 0) {
                        pianoRoll(keys).frame(height: fold.minY)
                        Color.clear.frame(height: fold.height)
                        keyboard(keys).frame(height: geo.size.height - fold.maxY)
                    }
                } else {
                    instrumentPane(keys, keyboardHeight: height)
                }
            }
        }
    }

    private func instrumentPane(_ keys: KeyLayout, keyboardHeight: CGFloat, showsMessage: Bool = true) -> some View {
        VStack(spacing: 0) {
            pianoRoll(keys, showsMessage: showsMessage)
            keyboard(keys).frame(height: keyboardHeight)
        }
    }

    @ViewBuilder
    private var workspaceHeader: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 2) {
                songTitle
                HStack(spacing: 8) {
                    barLabel
                    Spacer(minLength: 0)
                    inputButton(compact: true)
                    overviewButton.frame(width: 76)
                }
            }
            .padding(.horizontal, 12)
            .foregroundStyle(Studio.ivory)
        } else {
            GeometryReader { geo in
                let width = geo.size.width
                let compact = width < 480
                let inset: CGFloat = compact ? 8 : 16
                let mapWidth = min(200, max(52, width * (compact ? 0.18 : 0.24)))
                let fold = foldFrame(in: geo)
                if let fold, fold.width < width / 4, fold.height >= geo.size.height * 0.7 {
                    HStack(spacing: 0) {
                        HStack(spacing: 8) {
                            songTitle
                            barLabel
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, inset)
                        .frame(width: fold.minX)
                        Color.clear.frame(width: fold.width)
                        HStack(spacing: 8) {
                            Spacer(minLength: 0)
                            inputButton(compact: width - fold.maxX < 240)
                            overviewButton.frame(maxWidth: mapWidth)
                        }
                        .padding(.horizontal, inset)
                        .frame(width: width - fold.maxX)
                    }
                } else {
                    HStack(spacing: compact ? 4 : 12) {
                        songTitle
                        barLabel
                        Spacer(minLength: 0)
                        inputButton(compact: compact)
                        overviewButton.frame(width: mapWidth)
                    }
                    .padding(.horizontal, inset)
                }
            }
            .frame(height: max(48, headerHeight))
            .foregroundStyle(Studio.ivory)
        }
    }

    private var songTitle: some View {
        Text(library.current.score.title)
            .font(.headline)
            .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            .allowsTightening(true)
            .minimumScaleFactor(typeSize.isAccessibilitySize ? 1 : 0.9)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("songTitle")
    }

    private func inputButton(compact: Bool) -> some View {
        let connected = !input.sourceNames.isEmpty
        return Button { present(.connection) } label: {
            HStack(spacing: 5) {
                Image(systemName: connected ? "cable.connector" : "hand.tap")
                    .font(.body.weight(.medium))
                if !compact {
                    Text(connected ? "MIDI" : "Touch").font(.subheadline.weight(.medium))
                }
            }
            .foregroundStyle(connected ? Studio.lime : Studio.ivory)
            .padding(.horizontal, compact ? 0 : 9)
            .frame(minWidth: compact ? 38 : 0, minHeight: 34)
            .modifier(InputControlBackground())
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel(connected ? "MIDI connected, " + input.sourceNames.joined(separator: ", ") : "Touch keyboard, no MIDI input")
        .accessibilityHint("Shows piano inputs and cable instructions.")
        .accessibilityIdentifier("currentInput")
    }

    private var overviewButton: some View {
        let settings = session.settings
        let first = settings.firstBar, last = settings.lastBar
        let bars = session.score.rangeLabel(first, last)
        let bounds = PracticeRangeBounds(settings)
        let cuts = bounds.cutLabels(in: session.score)
        let section = library.sections(for: library.selected).first {
            $0.bounds == bounds || $0.bounds.normalized(in: session.score, barCount: session.barCount,
                                                        writtenEnd: session.writtenEnd) == bounds
        }
        return Button {
            pauseForNavigation()
            rangeDestination = RangeDestination(songID: library.selected, revision: library.folderSongRevision)
        } label: {
            SongOverview(score: session.score, barCount: session.barCount, firstBar: first, lastBar: last,
                         currentBar: currentBar, startBeat: settings.startBeat, endBeat: settings.endBeat)
                .frame(height: 30)
                .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(Studio.ivory.opacity(0.30), lineWidth: 1) }
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel((["Practice range", section?.name, bars].compactMap { $0 } + cuts).joined(separator: ", "))
        .accessibilityHint("Edit the bars or note boundaries of this passage.")
        .accessibilityIdentifier("bars")
    }

    private var currentBar: Int {
        let settings = session.settings
        if settings.mode == .learn && !session.isPlayingLearnGuide { return session.target?.bar ?? settings.firstBar }
        if session.transport == .ready { return settings.firstBar }
        if session.transport == .finished { return settings.lastBar }
        let beat = max(session.rangeStart, min(session.beat, session.rangeEnd.nextDown))
        return session.score.bar(atBeat: beat)
    }

    private var barLabel: some View {
        let bar = currentBar
        let title = session.score.pickup == true && bar == 1 ? "Pickup" : "Bar \(session.score.barLabel(bar))"
        return Text(title)
            .font(.subheadline.weight(.medium).monospacedDigit())
            .foregroundStyle(Studio.ivory.opacity(0.82))
            .fixedSize()
            .accessibilityIdentifier("currentBar")
    }

    private var hintsButton: some View {
        Button { showHints.toggle() } label: {
            Label(showHints ? "Hide notes for memory practice" : "Show note hints",
                  systemImage: showHints ? "eye" : "eye.slash")
        }
    }

    private func pianoRoll(_ keys: KeyLayout, showsMessage: Bool = true) -> some View {
        let settings = session.settings
        let followsClock = session.transport == .playing && (settings.mode != .learn || session.isPlayingLearnGuide)
        return ZStack {
            TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !followsClock)) { _ in
                let steps = showHints ? session.visibleRollSteps(lookAhead: 9) : []
                RollCanvas(steps: steps, keys: keys, score: session.score, position: session.visualBeat,
                           targetBeat: session.settings.mode == .listen || session.transport == .finished ? nil : session.target?.beat,
                           matchedPitches: session.matched, showsBarNumbers: showsMessage,
                           guideHand: settings.showsOtherHand ? settings.hands.otherHand : nil)
            }
            .animation(!reduceMotion && settings.mode == .learn && !session.hasLearnGuide && session.transport == .playing
                       ? .easeOut(duration: 0.17) : nil, value: session.index)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(feedback)
            .accessibilityAddTraits(.isStaticText)
            .accessibilityIdentifier("feedback")
            .accessibilityHidden(!showsMessage)
            if showsMessage && session.countIn > 0 {
                Text("\(session.countIn)")
                    .font(.largeTitle.bold().monospacedDigit())
                    .foregroundStyle(Studio.ivory)
                    .padding(12).background(Studio.canvasInk.opacity(0.88), in: Circle())
                    .accessibilityLabel("Count in, \(session.countIn)")
            } else if showsMessage && session.transport == .finished && session.settings.mode != .listen {
                completionBadge
            } else if showsMessage && !showHints && session.canPlayPhrase {
                Label("Play from memory", systemImage: "eye.slash")
                    .font(.subheadline.weight(.medium)).foregroundStyle(Studio.ivory)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(Studio.canvasInk.opacity(0.82), in: Capsule())
            }
            if showsMessage && !session.canPlayPhrase {
                Text("No notes for this hand in the selected bars.")
                    .foregroundStyle(.primary)
                    .font(.callout).multilineTextAlignment(.center)
                    .padding().background(Studio.ink.opacity(0.92), in: RoundedRectangle(cornerRadius: 10))
                    .padding()
            }
        }
        .overlay(alignment: .topTrailing) {
            if showsMessage { accuracyLabel.padding(6).allowsHitTesting(false) }
        }
        .clipped()
    }

    private func keyboard(_ keys: KeyLayout) -> some View {
        let targets = Dictionary((session.target?.notes ?? []).map { ($0.pitch, $0.hand) }, uniquingKeysWith: { first, _ in first })
        return PianoKeyboard(low: keys.low, high: keys.high, targets: showHints && session.transport != .finished ? targets : [:],
                             pressed: session.pressed.union(session.playbackPitches),
                             matchedPitches: showHints ? session.matched : []) { pitch, down in
            if down { input.soundOn(pitch) } else { input.soundOff(pitch) }
            session.key(pitch, down: down, fromTouch: true)
        }
    }

    @ViewBuilder
    private var accuracyLabel: some View {
        if session.settings.mode == .inTime, session.transport != .finished,
           let percent = session.lastTempoScore?.percent {
            Text("Last pass · \(percent)%")
                .modifier(RollScoreStyle())
                .accessibilityIdentifier("lastTempoScore")
        } else if session.settings.mode == .learn, session.transport != .finished,
                  let percent = session.learnScore.percent {
            let score = session.learnScore
            Text("\(score.correct)/\(score.attempts) · \(percent)%")
                .modifier(RollScoreStyle())
                .accessibilityLabel("Learn score")
                .accessibilityValue("\(score.correct) out of \(score.attempts) correct, \(percent) percent")
                .accessibilityIdentifier("learnScore")
        }
    }

    private var completionBadge: some View {
        let timed = session.settings.mode == .inTime
        let percent = timed ? session.tempoScore.percent : session.learnScore.percent
        let detail: String
        if timed {
            let score = session.tempoScore
            let extra = score.extras > 0 ? " · \(score.extras) extra" : ""
            detail = "\(score.correct)/\(score.total) notes hit" + extra
        } else if session.settings.allowIncorrectNotes {
            let score = session.learnScore
            let extra = score.extras > 0 ? " · \(score.extras) extra" : ""
            detail = "\(score.correct)/\(score.targetNotes) notes hit" + extra
        } else {
            detail = "\(session.learnScore.correct)/\(session.learnScore.attempts) correct"
        }
        return VStack(spacing: 3) {
            Text("Phrase complete").font(.subheadline.weight(.semibold))
            Text(percent.map { "\($0)%" } ?? "—")
                .font(.largeTitle.bold().monospacedDigit())
            Text(detail).font(.footnote.monospacedDigit())
        }
        .foregroundStyle(Studio.ivory)
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(Studio.canvasInk.opacity(0.96), in: RoundedRectangle(cornerRadius: 17))
        .overlay { RoundedRectangle(cornerRadius: 17).strokeBorder(Studio.ivory.opacity(0.22)) }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("phraseResult")
    }

    private var feedback: String {
        if !session.canPlayPhrase { return "Choose different bars or hands" }
        if session.transport == .finished {
            if session.settings.mode == .listen { return "End of phrase" }
            return "Restart to play again"
        }
        if session.settings.mode == .listen {
            guard session.transport == .playing else { return "Listen to this phrase" }
            return showHints && !session.expected.isEmpty ? "Listening  ·  \(pitchList)" : "Listening"
        }
        if session.isPlayingLearnGuide && session.target == nil { return "Finishing the accompaniment" }
        if session.countIn > 0 { return "Count in  ·  \(session.countIn)" }
        if session.settings.mode == .inTime {
            switch session.transport {
            case .ready: return showHints ? "Start on " + pitchList : "Play to start"
            case .paused: return showHints ? "Resume on " + pitchList : "Play to resume"
            default: return showHints ? pitchList : "Step \(session.index + 1) of \(session.steps.count)"
            }
        }
        if session.settings.allowIncorrectNotes {
            return showHints ? "Play  " + pitchList : "Step \(session.index + 1) of \(session.steps.count)"
        }
        if !showHints { return session.wrongPitch == nil ? "Step \(session.index + 1) of \(session.steps.count)" : "Try that step again" }
        if let wrong = session.wrongPitch { return "Heard \(noteName(wrong))  ·  Find \(pitchList)" }
        if session.matched.count > 0 && session.matched != session.expected {
            return "Next  " + session.expected.subtracting(session.matched).sorted().map { noteName($0) }.joined(separator: " + ")
        }
        return "Play  " + pitchList
    }
    private var pitchList: String { session.expected.sorted().map { noteName($0) }.joined(separator: " + ") }

    @ViewBuilder
    private var playButton: some View {
        let button = Button {
            if session.transport == .playing { session.pause() } else { session.start() }
        } label: {
            Label(transportTitle, systemImage: session.transport == .playing ? "pause.fill" : "play.fill")
        }
        .accessibilityIdentifier("transport")
        .disabled(!session.canPlayPhrase)
        if #available(iOS 26.0, *) {
            button.buttonStyle(.glassProminent)
        } else {
            button.buttonStyle(.borderedProminent)
        }
    }

    private var transportTitle: String {
        switch session.transport {
        case .playing: "Pause"
        case .ready: session.settings.mode == .listen ? "Listen to phrase" : "Start count-in"
        case .paused: "Resume"
        case .finished: "Practice again"
        }
    }

    private func present(_ destination: StudioSheet) {
        pauseForNavigation()
        sheet = destination
    }

    private func pauseForNavigation() {
        session.pause()
        session.clearKeys()
        input.silence()
        savePosition()
    }

    private func initializeStudio() {
        guard !initialized else { return }
        library.willChangeCurrentFolderSong = { [weak library, weak session, route = $rangeDestination] in
            guard let library, let session else { return }
            session.pause()
            if route.wrappedValue == nil { library.remember(session.bookmark) }
            session.didChange = nil
        }
        restore()
        initialized = true
    }

    private func isCurrent(_ destination: RangeDestination) -> Bool {
        destination.songID == loadedSongID && destination.songID == library.selected &&
            destination.revision == library.folderSongRevision
    }

    private func rememberRange(_ settings: PracticeSettings, in destination: RangeDestination) {
        guard rangeDestination == destination, isCurrent(destination) else { return }
        // The audition owns playback here. Keep each cut durable and rebuild the practice roll once on return.
        let mark = settings == session.settings ? session.bookmark : Bookmark(settings: settings, index: 0)
        library.remember(mark)
    }

    private func savePosition() {
        guard rangeDestination == nil, loadedSongID == library.selected else { return }
        library.remember(session.bookmark)
    }

    private func restore() {
        let mark = library.bookmark
        session.didChange = nil
        let song = library.current
        loadedSongID = song.id
        let score = song.score
        var initial = PracticeSettings()
        initial.firstBar = score.steps.first?.bar ?? 1
        initial.lastBar = initial.firstBar + 1
        session.load(score, settings: mark?.settings ?? initial, index: mark?.index ?? 0,
                     learnScore: mark?.learnScore, tempoScore: mark?.tempoScore, listenBeat: mark?.listenBeat)
        let id = song.id
        session.didChange = { [weak session, weak library, route = $rangeDestination] in
            guard let session, let library, library.selected == id, route.wrappedValue == nil else { return }
            library.remember(session.bookmark)
        }
    }

    private func connectInput() {
        input.onNote = { pitch, down in
            if sheet == .editor {
                if down { NotificationCenter.default.post(name: .init("PassagePhraseKey"), object: NSNumber(value: pitch)) }
            } else if sheet == nil && rangeDestination == nil { session.key(pitch, down: down, fromTouch: false) }
        }
        session.onPlaybackKey = { [weak input, weak session] pitch, down in
            if down { input?.playbackOn(pitch, velocity: session?.playbackVelocity(for: pitch) ?? 82) }
            else { input?.playbackOff(pitch) }
        }
        session.onPlaybackPedal = { [weak input] down in input?.setSustain(down) }
        session.onPulse = { accent in if metronome && session.settings.mode == .inTime { input.click(accented: accent) } }
        input.start()
    }

}

private struct InputControlBackground: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Capsule())
                .environment(\.colorScheme, .dark)
        } else {
            content.background(Studio.ivory.opacity(0.12), in: Capsule())
        }
    }
}

private struct RollScoreStyle: ViewModifier {
    func body(content: Content) -> some View {
        content.font(.footnote.weight(.semibold).monospacedDigit())
            .foregroundStyle(Studio.ivory)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Studio.canvasInk.opacity(0.90), in: Capsule())
    }
}
