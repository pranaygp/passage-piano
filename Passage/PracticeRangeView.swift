import SwiftUI

/// Bar indices are one-based and inclusive throughout practice, including a pickup.
struct BarSelection: Equatable {
    let count: Int
    private(set) var first: Int
    private(set) var last: Int

    init(first: Int, last: Int, count: Int) {
        self.count = max(1, count)
        self.first = min(max(1, first), self.count)
        self.last = min(max(self.first, last), self.count)
    }

    var length: Int { last - first + 1 }
    var isWholeSong: Bool { length == count }

    func bar(at fraction: CGFloat) -> Int {
        min(count, 1 + Int((min(1, max(0, fraction)) * CGFloat(count)).rounded(.down)))
    }

    mutating func setFirst(_ bar: Int) { first = min(last, max(1, bar)) }
    mutating func setLast(_ bar: Int) { last = max(first, min(count, bar)) }

    mutating func move(toStart bar: Int) {
        let length = length
        first = min(max(1, bar), count - length + 1)
        last = first + length - 1
    }

    func placed(at bar: Int) -> Self {
        // A full-width range has nowhere to move. Tapping starts a new one-bar phrase.
        if isWholeSong { return Self(first: bar, last: bar, count: count) }
        var moved = self
        moved.move(toStart: bar - (length - 1) / 2)
        return moved
    }

    enum DragPart { case start, end, selection, newSelection }

    func dragPart(at point: CGPoint, size: CGSize, visibleSelection: ClosedRange<Double>? = nil,
                  hasExactCuts: Bool = false) -> DragPart {
        let left = (visibleSelection?.lowerBound ?? Double(first - 1) / Double(count)) * size.width
        let right = (visibleSelection?.upperBound ?? Double(last) / Double(count)) * size.width
        let visible = -0.1...(size.width + 0.1)
        // Opposite corners keep both handles reachable when a single bar is just two pixels wide.
        if visible.contains(left), abs(point.x - left) <= 24, point.y < size.height * 0.43 { return .start }
        if visible.contains(right), abs(point.x - right) <= 24, point.y > size.height * 0.57 { return .end }
        if isWholeSong && !hasExactCuts { return .newSelection }
        return point.x >= left && point.x < right ? .selection : .newSelection
    }

    func dragged(_ part: DragPart, from start: CGFloat, to end: CGFloat, width: CGFloat) -> Self {
        guard width > 0 else { return self }
        let delta = Int(((end - start) / width * CGFloat(count)).rounded())
        var result = self
        switch part {
        case .start: result.setFirst(first + delta)
        case .end: result.setLast(last + delta)
        case .selection: result.move(toStart: first + delta)
        case .newSelection:
            let anchor = bar(at: start / width)
            let target = bar(at: end / width)
            return Self(first: min(anchor, target), last: max(anchor, target), count: count)
        }
        return result
    }
}

private struct PhraseDraft: Equatable {
    var bars: BarSelection
    var startBeat: Double?
    var endBeat: Double?

    func beats(in timeline: PracticeTimeline) -> Range<Double> {
        let whole = timeline.beats(for: bars.first...bars.last)
        let start = max(whole.lowerBound, startBeat ?? whole.lowerBound)
        let end = min(whole.upperBound, endBeat ?? whole.upperBound)
        return start < end ? start..<end : whole
    }
}

struct PracticeRangeView: View {
    let settings: PracticeSettings
    let score: PracticeScore
    let songID: UUID
    let onRangeChange: (PracticeSettings) -> Void
    @EnvironmentObject private var library: SongLibrary
    @ObservedObject private var input: PianoInput
    @StateObject private var audition: RangeAudition
    @StateObject private var editor: RangeEditorData
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("Passage.rangePreviewEnabled") private var wantsPreview = true
    @AppStorage private var savedEditor: Data
    @State private var didRestore = false
    @State private var showsSections = false
    @State private var draft: PhraseDraft
    @State private var startUsesNotes: Bool
    @State private var endUsesNotes: Bool
    @State private var viewport = TimelineViewport()
    @State private var drag: Drag?
    @State private var pinchOrigin: TimelineViewport?
    @State private var scrubOrigin: TimelineViewport?

    private var range: BarSelection { draft.bars }
    private var timeline: PracticeTimeline { editor.timeline }
    private var beats: Range<Double> { draft.beats(in: timeline) }

    private struct Drag {
        let draft: PhraseDraft
        let viewport: TimelineViewport
        let part: BarSelection.DragPart
        let pansViewport: Bool
    }

    init(settings: PracticeSettings, score: PracticeScore, barCount: Int, songID: UUID, input: PianoInput,
         onRangeChange: @escaping (PracticeSettings) -> Void) {
        self.settings = settings
        self.score = score
        self.songID = songID
        self.onRangeChange = onRangeChange
        _savedEditor = AppStorage(wrappedValue: Data(), "Passage.rangeEditor.\(songID.uuidString)")
        _input = ObservedObject(wrappedValue: input)
        _audition = StateObject(wrappedValue: RangeAudition(score: score, settings: settings, input: input))
        _editor = StateObject(wrappedValue: RangeEditorData(score: score, count: barCount, hands: settings.hands))
        let bars = BarSelection(first: settings.firstBar, last: settings.lastBar, count: barCount)
        _draft = State(initialValue: PhraseDraft(bars: bars, startBeat: settings.startBeat, endBeat: settings.endBeat))
        _startUsesNotes = State(initialValue: settings.startBeat != nil)
        _endUsesNotes = State(initialValue: settings.endBeat != nil)
    }

    private var rangeTitle: String {
        if score.pickup == true && range.first == 1 {
            return range.length == 1 ? "Pickup" : "Pickup to bar \(score.barLabel(range.last))"
        }
        return range.length == 1 ? "Bar \(score.barLabel(range.first))" : "Bars \(score.rangeLabel(range.first, range.last))"
    }

    @State private var showsAdjustments = false

    var body: some View {
        GeometryReader { geo in
            let compactPalette = typeSize.isAccessibilitySize || geo.size.width < 290
            ZStack(alignment: .bottom) {
                chart.ignoresSafeArea(.container, edges: .vertical)
                if let crease = foldingRegion(in: geo) {
                    Rectangle().fill(Studio.canvasInk)
                        .frame(width: crease.width, height: crease.height)
                        .position(x: crease.midX, y: crease.midY)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 0) {
                    readout
                    Spacer(minLength: 0)
                    VStack(spacing: 4) {
                        if viewport.span < 0.999999 { navigationStrip }
                        if compactPalette {
                            Button { showsAdjustments = true } label: {
                                Label("Edit boundaries", systemImage: "slider.horizontal.3")
                                    .padding(.horizontal, 10).frame(minHeight: 44)
                            }
                            .modifier(FloatingPanel()).accessibilityIdentifier("rangeAdjustments")
                            .popover(isPresented: $showsAdjustments) {
                                VStack(alignment: .leading, spacing: 8) {
                                    floatingStepper(.start)
                                    floatingStepper(.end)
                                    Button("Done") { showsAdjustments = false }
                                }
                                .padding().presentationCompactAdaptation(.popover)
                            }
                        } else {
                            HStack(spacing: 6) {
                                floatingStepper(.start)
                                floatingStepper(.end)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Studio.canvasInk)
            .environment(\.colorScheme, .dark)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("rangeWorkspace")
        }
        .background(Studio.canvasInk.ignoresSafeArea())
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar, .bottomBar)
        .toolbarColorScheme(.dark, for: .navigationBar, .bottomBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showsSections = true } label: { Label("Sections", systemImage: activeSection == nil ? "bookmark" : "bookmark.fill") }
                    .accessibilityIdentifier("rangeSections")
                    .popover(isPresented: $showsSections) {
                        SavedSectionsView(library: library, songID: songID, selection: selectedSettings, score: score) { recall($0) }
                            .frame(idealWidth: 390, idealHeight: 500).presentationCompactAdaptation(.sheet)
                    }
            }
            ToolbarItemGroup(placement: .bottomBar) {
                Button {
                    wantsPreview = !audition.isPlaying
                    if wantsPreview { audition.play() } else { audition.pause() }
                } label: {
                    Label(audition.isPlaying ? "Pause preview" : "Play preview", systemImage: audition.isPlaying ? "pause.fill" : "play.fill")
                }
                .accessibilityIdentifier("rangePreviewToggle")
                Spacer()
                Button {
                    wantsPreview = true
                    audition.replay()
                } label: { Label("Replay from start", systemImage: "backward.end.fill") }
                .accessibilityIdentifier("rangePreviewReplay")
                Spacer()
                Button {
                    startUsesNotes = false
                    endUsesNotes = false
                    publish(PhraseDraft(bars: BarSelection(first: 1, last: range.count, count: range.count)))
                    viewport = TimelineViewport()
                } label: { Label("Use whole song", systemImage: "arrow.left.and.right") }
                .disabled(range.isWholeSong && draft.startBeat == nil && draft.endBeat == nil)
                .accessibilityIdentifier("wholeSongRange")
            }
        }
        .onAppear { restoreEditor() }
        .onChange(of: editorPreferences) { _, preferences in
            guard didRestore, let bytes = try? JSONEncoder().encode(preferences) else { return }
            savedEditor = bytes
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase != .active { audition.stop() }
            else {
                input.start()
                if wantsPreview { audition.replay() }
            }
        }
        .onDisappear { audition.stop() }
    }

    private struct EditorPreferences: Codable, Equatable {
        let lower: Double
        let span: Double
        let startNotes: Bool
        let endNotes: Bool
    }

    private var editorPreferences: EditorPreferences {
        EditorPreferences(lower: viewport.lower, span: viewport.span, startNotes: startUsesNotes, endNotes: endUsesNotes)
    }

    private func restoreEditor() {
        guard !didRestore else { return }
        didRestore = true
        guard let saved = try? JSONDecoder().decode(EditorPreferences.self, from: savedEditor) else { return }
        let restored = TimelineViewport(lower: saved.lower, span: max(timeline.minimumViewportSpan, saved.span))
        let start = timeline.fraction(atBeat: beats.lowerBound), end = timeline.fraction(atBeat: beats.upperBound)
        viewport = end < restored.lower || start > restored.upper
            ? TimelineViewport(lower: start - 0.25 * restored.span, span: restored.span) : restored
        startUsesNotes = draft.startBeat != nil || saved.startNotes
        endUsesNotes = draft.endBeat != nil || saved.endNotes
    }

    private func foldingRegion(in geo: GeometryProxy) -> CGRect? {
        if #available(iOS 27.1, *) {
            let bounds = CGRect(origin: .zero, size: geo.size)
            return geo.reservedRegions(kind: .division, layoutDirectionBehavior: .fixed)
                .map { $0.frame.intersection(bounds) }
                .first {
                    guard !$0.isNull && !$0.isEmpty else { return false }
                    return $0.height > $0.width ? $0.minX > 140 && bounds.width - $0.maxX > 140
                                               : $0.minY > 130 && bounds.height - $0.maxY > 110
                }
        }
        return nil
    }

    private func recall(_ bounds: PracticeRangeBounds) {
        let chosen = audition.normalized(bounds.applying(to: settings))
        let bars = BarSelection(first: chosen.firstBar, last: chosen.lastBar, count: range.count)
        startUsesNotes = chosen.startBeat != nil
        endUsesNotes = chosen.endBeat != nil
        audition.pause()
        let recalled = PhraseDraft(bars: bars, startBeat: chosen.startBeat, endBeat: chosen.endBeat)
        publish(recalled)
        let span = recalled.beats(in: timeline)
        let first = timeline.fraction(atBeat: span.lowerBound), last = timeline.fraction(atBeat: span.upperBound)
        let width = min(1, max(timeline.minimumViewportSpan, (last - first) * 1.25))
        viewport = TimelineViewport(lower: (first + last - width) / 2, span: width)
        showsSections = false
        if wantsPreview && scenePhase == .active { audition.replay() }
    }

    private var readout: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let section = activeSection { Label(section.name, systemImage: "bookmark.fill").font(.caption.weight(.medium)) }
            Text(rangeTitle).font(.headline).monospacedDigit()
                .accessibilityAddTraits(.isHeader).accessibilityIdentifier("selectedBarRange")
            Text(windowTitle).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .accessibilityLabel("Visible bars, \(windowTitle)").accessibilityIdentifier("rangeViewport")
            if startUsesNotes {
                Text(noteDescription(.start)).font(.caption).accessibilityIdentifier("rangeStartNoteValue")
            }
            if endUsesNotes {
                Text(noteDescription(.end)).font(.caption).accessibilityIdentifier("rangeEndNoteValue")
            }
            if let message = input.audioError { Text(message).font(.caption) }
        }
        .foregroundStyle(.white)
        .padding(.vertical, 7).padding(.horizontal, 10)
        .modifier(FloatingPanel())
        .allowsHitTesting(false)
    }

    private var windowTitle: String {
        let window = timeline.beat(atFraction: viewport.lower)..<timeline.beat(atFraction: viewport.upper)
        let bars = timeline.bars(for: window)
        let labels = score.rangeLabel(bars.lowerBound, bars.upperBound)
        if viewport.span > 0.999999 { return "Whole song · \(labels)" }
        let factor = (1 / viewport.span).formatted(.number.precision(.fractionLength(0...1)))
        return "\(labels) · \(factor)×"
    }

    private func zoom(by factor: Double) {
        let middle = (timeline.fraction(atBeat: beats.lowerBound) + timeline.fraction(atBeat: beats.upperBound)) / 2
        let position = viewport.local(at: middle)
        viewport = viewport.zoomed(by: factor, around: (0...1).contains(position) ? position : 0.5,
                                   minimumSpan: timeline.minimumViewportSpan)
    }

    private var navigationStrip: some View {
        GeometryReader { g in
            let width = max(1, g.size.width)
            ZStack(alignment: .leading) {
                OverviewNotes(score: score, count: range.count)
                Rectangle().fill(.white.opacity(0.16))
                    .overlay { Rectangle().strokeBorder(.white, lineWidth: 1.4) }
                    .frame(width: max(2, width * viewport.span))
                    .offset(x: width * viewport.lower)
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                guard pinchOrigin == nil else { return }
                let origin = scrubOrigin ?? viewport
                if scrubOrigin == nil { scrubOrigin = origin }
                let start = value.startLocation.x / width
                let touchedWindow = start >= origin.lower && start <= origin.upper
                let lower = touchedWindow ? origin.lower + value.translation.width / width : value.location.x / width - origin.span / 2
                viewport = TimelineViewport(lower: lower, span: origin.span)
            }.onEnded { _ in scrubOrigin = nil })
        }
        .frame(height: 24)
        .padding(.horizontal, 2)
        .padding(.vertical, 5)
        .modifier(FloatingPanel())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pan timeline").accessibilityValue(windowTitle)
        .accessibilityAdjustableAction { direction in
            if direction == .increment { viewport = viewport.panned(by: 0.75) }
            if direction == .decrement { viewport = viewport.panned(by: -0.75) }
        }
        .accessibilityIdentifier("rangePanOverview")
    }

    private var chart: some View {
        GeometryReader { proxy in
            let inset: CGFloat = 0
            let width = max(1, proxy.size.width - 2 * inset)
            let size = CGSize(width: width, height: proxy.size.height)
            let first = viewport.local(at: timeline.fraction(atBeat: beats.lowerBound))
            let last = viewport.local(at: timeline.fraction(atBeat: beats.upperBound))
            ZStack(alignment: .topLeading) {
                ZStack {
                    if Double(range.count) * viewport.span <= 22 {
                        RangeNoteRoll(data: editor, viewport: viewport, startCut: startUsesNotes ? beats.lowerBound : nil,
                                      endCut: endUsesNotes ? beats.upperBound : nil)
                    } else {
                        OverviewNotes(score: score, count: range.count, viewport: viewport)
                    }
                    PhraseHighlight(first: first, last: last)
                    TimelineView(.animation(minimumInterval: 1.0 / 12, paused: !audition.isPlaying)) { _ in
                        if let beat = audition.visualBeat {
                            let x = viewport.local(at: timeline.fraction(atBeat: beat)) * width
                            Rectangle().fill(.white).frame(width: 2)
                                .shadow(color: .black, radius: 1).position(x: x, y: size.height / 2)
                        }
                    }
                }
                .frame(width: width, height: size.height).clipped()
                ruler(width: width, height: size.height)

                let gripTop = min(size.height * 0.36, 105)
                let gripBottom = size.height - min(size.height * 0.34, viewport.span < 1 ? 102 : 72)

                if (-0.000001...1.000001).contains(first) {
                    handle(note: startUsesNotes).position(x: min(width - 11, max(11, first * width)), y: gripTop)
                }
                if (-0.000001...1.000001).contains(last) {
                    handle(note: endUsesNotes).position(x: min(width - 11, max(11, last * width)), y: gripBottom)
                }
                RangeTimelineGestures(
                    allowsPinch: !showsSections && !showsAdjustments,
                    tap: { point in place(at: (point.x - inset) / width) },
                    doubleTap: { viewport = TimelineViewport() },
                    pan: { phase, start, point in
                        dragTimeline(phase, start: CGPoint(x: start.x - inset, y: start.y),
                                     point: CGPoint(x: point.x - inset, y: point.y), size: size)
                    },
                    canHold: { point in
                        handleAt(CGPoint(x: point.x - inset, y: point.y), size: size) != nil
                    },
                    hold: { phase, start, point in
                        let start = CGPoint(x: start.x - inset, y: start.y)
                        if phase == .began, let edge = handleAt(start, size: size) {
                            enableNotes(edge, at: start.x / width)
                        }
                        dragTimeline(phase, start: start, point: CGPoint(x: point.x - inset, y: point.y), size: size)
                    },
                    pinch: { phase, start, point, scale in
                        if phase == .cancelled || phase == .ended { pinchOrigin = nil; return }
                        if phase == .began { drag = nil; scrubOrigin = nil; pinchOrigin = viewport }
                        guard let origin = pinchOrigin else { return }
                        let anchor = (start.x - inset) / width
                        let scaled = origin.zoomed(by: scale, around: anchor, minimumSpan: timeline.minimumViewportSpan)
                        viewport = scaled.panned(by: (start.x - point.x) / width)
                    })
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Whole-song overview").accessibilityValue(rangeTitle + ", " + windowTitle)
        .accessibilityHint("Pinch to zoom, double-tap to fit, or hold an edge to select notes.")
        .accessibilityAction(named: "Zoom in") { zoom(by: 2) }
        .accessibilityAction(named: "Zoom out") { zoom(by: 0.5) }
        .accessibilityAction(named: "Fit whole song") { viewport = TimelineViewport() }
        .accessibilityIdentifier("practiceRangeOverview")
    }

    private func ruler(width: CGFloat, height: CGFloat) -> some View {
        Canvas { context, _ in
            let from = timeline.beat(atFraction: viewport.lower), to = timeline.beat(atFraction: viewport.upper)
            let bars = timeline.bars(for: from..<to)
            let minimum = Int(ceil(Double(bars.count) / max(1, width / 50)))
            let steps = [1, 2, 4, 8, 16, 32, 64, 128, 256, 512, 1024, 2048, 4096, 8192, 16384]
            let every = steps.first { $0 >= minimum } ?? minimum
            let y = min(height * 0.23, 84)
            let firstNumberedBar = score.pickup == true ? 2 : 1
            let intervals = max(0, bars.lowerBound - firstNumberedBar + every - 1) / every
            let firstTick = firstNumberedBar + intervals * every
            var nextLabelX = -CGFloat.infinity
            func drawTick(_ bar: Int) {
                let position = Double(bar - 1) / Double(range.count)
                let x = viewport.local(at: position) * width
                guard x >= -0.1, x < width else { return }
                context.fill(Path(CGRect(x: x, y: y + 1, width: 1, height: 5)), with: .color(.white.opacity(0.54)))
                let title = Text(score.barLabel(bar)).font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white.opacity(0.80))
                let label = context.resolve(title)
                let labelWidth = label.measure(in: CGSize(width: width, height: height)).width
                guard x >= nextLabelX, x + 4 + labelWidth <= width else { return }
                context.draw(label, at: CGPoint(x: x + 4, y: y), anchor: .bottomLeading)
                nextLabelX = x + max(40, labelWidth + 10)
            }
            if firstNumberedBar == 2 && bars.contains(1) { drawTick(1) }
            for bar in stride(from: firstTick, through: bars.upperBound, by: every) { drawTick(bar) }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }

    private func handle(note: Bool) -> some View {
        Group {
            if note { Image(systemName: "music.note").font(.system(size: 10, weight: .bold)) }
            else {
                HStack(spacing: 2) {
                    Capsule().frame(width: 1.5, height: 7)
                    Capsule().frame(width: 1.5, height: 7)
                }
            }
        }
            .foregroundStyle(Studio.canvasInk)
            .frame(width: 22, height: 18).background(.white, in: Capsule())
            .overlay { Capsule().strokeBorder(.black.opacity(0.3), lineWidth: 1) }
            .accessibilityHidden(true)
    }

    private func dragPart(at point: CGPoint, size: CGSize) -> BarSelection.DragPart {
        let start = viewport.local(at: timeline.fraction(atBeat: beats.lowerBound))
        let end = viewport.local(at: timeline.fraction(atBeat: beats.upperBound))
        return range.dragPart(at: point, size: size, visibleSelection: start...end,
                              hasExactCuts: draft.startBeat != nil || draft.endBeat != nil)
    }

    private func handleAt(_ point: CGPoint, size: CGSize) -> PracticeTimeline.Edge? {
        switch dragPart(at: point, size: size) {
        case .start: .start
        case .end: .end
        default: nil
        }
    }

    private func dragTimeline(_ phase: RangeTimelineGestures.Phase, start: CGPoint, point: CGPoint, size: CGSize) {
        if phase == .cancelled { drag = nil; return }
        guard pinchOrigin == nil else { return }
        if phase == .began {
            let part = dragPart(at: start, size: size)
            drag = Drag(draft: draft, viewport: viewport, part: part, pansViewport: viewport.span < 1 && part == .newSelection)
        }
        guard let origin = drag else { return }
        defer { if phase == .ended { drag = nil } }
        let delta = (point.x - start.x) / size.width
        if origin.pansViewport {
            viewport = origin.viewport.panned(by: -delta)
            return
        }
        let from = origin.viewport.global(at: start.x / size.width)
        let to = origin.viewport.global(at: point.x / size.width)
        let original = origin.draft.beats(in: timeline)
        if origin.part == .start && startUsesNotes || origin.part == .end && endUsesNotes {
            let edge: PracticeTimeline.Edge = origin.part == .start ? .start : .end
            let boundary = edge == .start ? original.lowerBound : original.upperBound
            let proposed = timeline.beat(atFraction: timeline.fraction(atBeat: boundary) + delta * origin.viewport.span)
            useNotes(timeline.adjusting(edge, of: original, to: proposed))
        } else if origin.part == .selection && (origin.draft.startBeat != nil || origin.draft.endBeat != nil) {
            let proposed = timeline.beat(atFraction: timeline.fraction(atBeat: original.lowerBound) + to - from)
            useNotes(timeline.moving(original, toStartBeat: proposed))
        } else {
            let changed = origin.draft.bars.dragged(origin.part, from: from, to: to, width: 1)
            changeBars(changed, from: origin.draft, part: origin.part)
        }
    }

    private func place(at fraction: Double) {
        let wholeFraction = viewport.global(at: fraction)
        if draft.startBeat != nil || draft.endBeat != nil {
            useNotes(timeline.moving(beats, toStartBeat: timeline.beat(atFraction: wholeFraction)))
        } else {
            changeBars(range.placed(at: range.bar(at: wholeFraction)), from: draft, part: .selection)
        }
    }

    private func changeBars(_ bars: BarSelection, from original: PhraseDraft, part: BarSelection.DragPart) {
        var result = PhraseDraft(bars: bars)
        if part == .start { result.endBeat = original.endBeat }
        if part == .end { result.startBeat = original.startBeat }
        if part == .newSelection { startUsesNotes = false; endUsesNotes = false }
        publish(result)
    }

    private func useNotes(_ position: Range<Double>) {
        let bars = timeline.bars(for: position), coarse = timeline.beats(for: bars)
        let selected = BarSelection(first: bars.lowerBound, last: bars.upperBound, count: range.count)
        if position.lowerBound != coarse.lowerBound { startUsesNotes = true }
        if position.upperBound != coarse.upperBound { endUsesNotes = true }
        publish(PhraseDraft(bars: selected, startBeat: position.lowerBound == coarse.lowerBound ? nil : position.lowerBound,
                            endBeat: position.upperBound == coarse.upperBound ? nil : position.upperBound))
    }

    private func publish(_ updated: PhraseDraft) {
        guard draft != updated else { return }
        draft = updated
        audition.update(firstBar: updated.bars.first, lastBar: updated.bars.last,
                        startBeat: updated.startBeat, endBeat: updated.endBeat)
        onRangeChange(selectedSettings)
    }

    private var selectedSettings: PracticeSettings {
        var value = settings
        value.firstBar = draft.bars.first
        value.lastBar = draft.bars.last
        value.startBeat = draft.startBeat
        value.endBeat = draft.endBeat
        return value
    }

    private var activeSection: SavedPracticeSection? {
        let current = PracticeRangeBounds(selectedSettings)
        return library.sections(for: songID).first {
            PracticeRangeBounds(audition.normalized($0.bounds.applying(to: settings))) == current
        }
    }

    private func enableNotes(_ edge: PracticeTimeline.Edge, at finger: Double? = nil) {
        guard !timeline.onsets.isEmpty else { return }
        if edge == .start { startUsesNotes = true } else { endUsesNotes = true }
        let boundary = edge == .start ? beats.lowerBound : beats.upperBound
        let next = timeline.adjusting(edge, of: beats, to: boundary)
        useNotes(next)
        let at = timeline.fraction(atBeat: edge == .start ? next.lowerBound : next.upperBound)
        let span = min(viewport.span, 2 / Double(range.count))
        let anchor = finger ?? (edge == .start ? 0.24 : 0.76)
        viewport = TimelineViewport(lower: at - min(1, max(0, anchor)) * span, span: span)
    }

    private func focus(_ edge: PracticeTimeline.Edge) {
        guard viewport.span < 1 else { return }
        let position = timeline.fraction(atBeat: edge == .start ? beats.lowerBound : beats.upperBound)
        let local = viewport.local(at: position)
        if local < 0.04 || local > 0.96 {
            viewport = TimelineViewport(lower: position - 0.5 * viewport.span, span: viewport.span)
        }
    }

    private func floatingStepper(_ edge: PracticeTimeline.Edge) -> some View {
        let start = edge == .start
        let notes = start ? startUsesNotes : endUsesNotes
        let value = notes ? noteValue(edge) : score.barLabel(start ? range.first : range.last)
        let title = notes ? (start ? "Start at" : "End before") : (start ? "Start bar" : "End bar")
        return HStack(spacing: 0) {
            stepButton(edge, delta: -1, notes: notes)
            Button {
                if notes {
                    var updated = draft
                    if start { startUsesNotes = false; updated.startBeat = nil }
                    else { endUsesNotes = false; updated.endBeat = nil }
                    publish(updated)
                } else { enableNotes(edge) }
            } label: {
                VStack(spacing: 1) {
                    HStack(spacing: 3) {
                        Text(title)
                        Image(systemName: notes ? "music.note" : "chevron.up.chevron.down").imageScale(.small)
                    }.font(.caption2)
                    Text(value).font(.subheadline.weight(.semibold).monospacedDigit())
                        .accessibilityIdentifier(start ? "rangeStartValue" : "rangeEndValue")
                }.frame(maxWidth: .infinity, minHeight: 44)
            }
            .disabled(timeline.onsets.isEmpty)
            .accessibilityLabel(notes ? (start ? "Snap start to bars" : "Snap end to bars") : (start ? "Choose start note" : "Choose end note"))
            .accessibilityValue(notes ? noteDescription(edge) : value)
            .accessibilityIdentifier(start ? "rangeStartNotes" : "rangeEndNotes")
            stepButton(edge, delta: 1, notes: notes)
        }
        .frame(maxWidth: 285)
        .buttonStyle(.plain)
        .modifier(FloatingPanel())
    }

    private func noteValue(_ edge: PracticeTimeline.Edge) -> String {
        let beat = edge == .start ? beats.lowerBound : beats.upperBound
        if beat >= timeline.endBeat { return "Song end" }
        guard let point = score.notePosition(at: beat) else { return score.barLabel(score.bar(atBeat: beat)) }
        return "\(score.barLabel(point.step.bar)) · \(point.ordinal)"
    }

    private func noteDescription(_ edge: PracticeTimeline.Edge) -> String {
        let beat = edge == .start ? beats.lowerBound : beats.upperBound
        if beat >= timeline.endBeat { return "End of song" }
        guard let point = score.notePosition(at: beat) else { return edge == .start ? "Start of bar \(score.barLabel(range.first))" : "End of bar \(score.barLabel(range.last))" }
        let enabled = point.step.notes.filter { settings.hands.includes($0.hand) }
        let keys = (enabled.isEmpty ? point.step.notes : enabled).map { noteName($0.pitch) }.joined(separator: " + ")
        let bar = score.pickup == true && point.step.bar == 1 ? "pickup" : "bar \(score.barLabel(point.step.bar))"
        let action = edge == .start ? "Start at" : "End before"
        if keys.isEmpty { return "\(action) note \(point.ordinal), \(bar)" }
        return "\(action) \(keys), \(bar), note \(point.ordinal)"
    }

    private func stepButton(_ edge: PracticeTimeline.Edge, delta: Int, notes: Bool) -> some View {
        let start = edge == .start, up = delta > 0
        let letter = start ? "Start" : "End"
        let enabled: Bool
        if notes { enabled = timeline.nudging(edge, of: beats, by: delta) != beats }
        else if start { enabled = up ? range.first < range.last : range.first > 1 }
        else { enabled = up ? range.last < range.count : range.last > range.first }
        return Button {
            if notes { useNotes(timeline.nudging(edge, of: beats, by: delta)) }
            else {
                var changed = range
                if start { changed.setFirst(range.first + delta) } else { changed.setLast(range.last + delta) }
                changeBars(changed, from: draft, part: start ? .start : .end)
            }
            focus(edge)
        } label: {
            Image(systemName: up ? "plus" : "minus").font(.body.weight(.semibold)).frame(minWidth: 44, minHeight: 44)
        }
        .disabled(!enabled)
        .accessibilityLabel(notes ? "\(up ? "Next" : "Previous") \(letter.lowercased()) note" : "\(up ? "Increase" : "Decrease") \(letter.lowercased()) bar")
        .accessibilityIdentifier(notes ? "range\(letter)\(up ? "NextNote" : "PreviousNote")" : "range\(letter)\(up ? "Increase" : "Decrease")")
    }
}

private struct FloatingPanel: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.glassEffect(.regular, in: .rect(cornerRadius: 13))
        } else {
            content.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 13))
        }
    }
}

private struct PhraseHighlight: View {
    let first: Double
    let last: Double
    var body: some View {
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            let left = max(0, min(size.width, first * size.width))
            let right = max(left, min(size.width, last * size.width))
            let selection = CGRect(x: left, y: 0, width: right - left, height: size.height)
            var outside = Path(bounds)
            outside.addRect(selection)
            context.fill(outside, with: .color(.black.opacity(0.33)), style: FillStyle(eoFill: true))
            context.fill(Path(selection), with: .color(.white.opacity(0.12)))
            for edge in [first, last] where (0...1).contains(edge) {
                let x = min(max(0, edge * size.width - 0.75), max(0, size.width - 1.5))
                context.fill(Path(CGRect(x: x, y: 0, width: 1.5, height: size.height)), with: .color(.white.opacity(0.88)))
            }
        }
        .accessibilityHidden(true)
    }
}

struct SongOverview: View {
    let score: PracticeScore
    let barCount: Int
    let firstBar: Int
    let lastBar: Int
    let currentBar: Int?
    var startBeat: Double? = nil
    var endBeat: Double? = nil

    private func fraction(at beat: Double) -> Double {
        let bar = min(barCount, score.bar(atBeat: beat))
        let start = score.startBeat(ofBar: bar)
        let nominalEnd = score.startBeat(ofBar: bar + 1)
        let end = bar == barCount ? min(nominalEnd, max(start, score.writtenEndBeat)) : nominalEnd
        let phase = min(1, max(0, (beat - start) / max(0.000001, end - start)))
        return (Double(bar - 1) + phase) / Double(max(1, barCount))
    }

    var body: some View {
        let count = Double(max(1, barCount))
        let first = startBeat.map(fraction) ?? Double(firstBar - 1) / count
        let last = endBeat.map(fraction) ?? Double(lastBar) / count
        ZStack {
            OverviewNotes(score: score, count: max(1, barCount)).equatable()
            PhraseHighlight(first: first, last: last)
            if let currentBar {
                GeometryReader { g in
                    let center = (Double(currentBar) - 0.5) / count
                    let x = min(last, max(first, center)) * g.size.width
                    Rectangle().fill(.white).frame(width: 2)
                        .shadow(color: .black, radius: 1).position(x: x, y: g.size.height / 2)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .accessibilityHidden(true)
    }
}

private struct OverviewNotes: View, Equatable {
    let score: PracticeScore
    let count: Int
    var viewport = TimelineViewport()
    @State private var drawing: OverviewDrawing?

    private struct Source: Equatable {
        let score: PracticeScore
        let count: Int
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.count == rhs.count && lhs.viewport == rhs.viewport && lhs.score == rhs.score }

    var body: some View {
        Canvas(opaque: true) { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            context.fill(Path(bounds), with: .color(Studio.canvasInk))
            var guides = Path()
            for row in 1...3 {
                let y = size.height * CGFloat(row) / 4
                guides.move(to: CGPoint(x: 0, y: y))
                guides.addLine(to: CGPoint(x: size.width, y: y))
            }
            let spacing = max(1, Int(ceil(viewport.span * Double(count) / max(1, size.width / 48))))
            let first = Int(viewport.lower * Double(count)) / spacing * spacing
            let last = min(count, Int(ceil(viewport.upper * Double(count))))
            for index in stride(from: first, through: last, by: spacing) {
                let x = size.width * viewport.local(at: Double(index) / Double(count))
                guides.move(to: CGPoint(x: x, y: 0))
                guides.addLine(to: CGPoint(x: x, y: size.height))
            }
            context.stroke(guides, with: .color(.white.opacity(0.11)), lineWidth: 0.8)
            if let drawing {
                var ink = context
                ink.translateBy(x: -viewport.lower / viewport.span * size.width, y: size.height * 0.09)
                ink.scaleBy(x: size.width / (CGFloat(OverviewDrawing.columns) * viewport.span), y: size.height * 0.82 / CGFloat(OverviewDrawing.rows))
                ink.fill(drawing.left, with: .color(Studio.color(.left)))
                ink.fill(drawing.right, with: .color(Studio.color(.right).opacity(0.92)))
            }
        }
        .task(id: Source(score: score, count: count)) {
            let score = score, count = count
            let result = await Task.detached(priority: .userInitiated) { OverviewDrawing(score: score, count: count) }.value
            if !Task.isCancelled { drawing = result }
        }
    }
}

/// Two bounded occupancy grids capture short attacks and held notes. Marking interval endpoints keeps
/// work linear in the number of notes even for overlapping long notes. The paths survive playhead updates.
private struct OverviewDrawing {
    static let columns = 768
    static let rows = 36
    let left: Path
    let right: Path

    init(score: PracticeScore, count: Int) {
        var low = 127, high = 0
        for step in score.steps {
            for note in step.notes {
                low = min(low, note.pitch)
                high = max(high, note.pitch)
            }
        }
        let pitchSpan = max(12, high - low + 1)
        let bottom = low - max(0, pitchSpan - (high - low + 1)) / 2
        let stride = Self.columns + 1
        var left = [Int](repeating: 0, count: stride * Self.rows)
        var right = left
        var lastBar = 0
        var start = 0.0, length = 4.0
        for step in score.steps where !step.notes.isEmpty {
            if lastBar != step.bar {
                lastBar = step.bar
                start = score.startBeat(ofBar: step.bar)
                length = max(0.0001, score.startBeat(ofBar: step.bar + 1) - start)
            }
            let fraction = min(1, max(0, (step.beat - start) / length))
            let position = Double(step.bar - 1) + fraction
            let scale = Double(Self.columns) / Double(count)
            let x = min(Self.columns - 1, max(0, Int((position * scale).rounded(.down))))
            for note in step.notes {
                let endBeat = step.beat + note.duration
                let endPosition: Double
                if endBeat <= start + length {
                    endPosition = position + note.duration / length
                } else {
                    let endBar = score.bar(atBeat: endBeat)
                    let endStart = score.startBeat(ofBar: endBar)
                    let endLength = max(0.0001, score.startBeat(ofBar: endBar + 1) - endStart)
                    endPosition = Double(endBar - 1) + min(1, max(0, (endBeat - endStart) / endLength))
                }
                let endX = min(Self.columns, max(x + 1, Int((endPosition * scale).rounded(.up))))
                let row = Self.rows - 1 - min(Self.rows - 1, max(0, (note.pitch - bottom) * Self.rows / pitchSpan))
                let base = row * stride
                if note.hand == .left {
                    left[base + x] += 1
                    left[base + endX] -= 1
                } else {
                    right[base + x] += 1
                    right[base + endX] -= 1
                }
            }
        }
        self.left = Self.path(for: left)
        self.right = Self.path(for: right)
    }

    private static func path(for grid: [Int]) -> Path {
        var path = Path()
        for row in 0..<rows {
            let base = row * (columns + 1)
            var active = 0, start = 0
            for column in 0...columns {
                let previous = active
                active += grid[base + column]
                if previous == 0 && active > 0 { start = column }
                if previous > 0 && active == 0 {
                    path.addRect(CGRect(x: start, y: row, width: column - start, height: 1))
                }
            }
        }
        return path
    }
}
