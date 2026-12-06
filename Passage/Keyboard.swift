import SwiftUI
import UIKit

enum Studio {
    static let ink = Color(uiColor: .systemGroupedBackground)
    static let panel = Color(uiColor: .secondarySystemGroupedBackground)
    static let paper = Color.primary
    static let line = Color(uiColor: .separator)
    static let mist = Color.secondary
    static let accent = Color.accentColor
    // Fixed chart colors keep pitch and hand legible on the dark musical surface in both appearances.
    static let canvasInk = Color(red: 0.078, green: 0.098, blue: 0.129)
    static let ivory = Color(red: 0.957, green: 0.945, blue: 0.914)
    static let lime = Color(red: 0.475, green: 0.894, blue: 0.729)
    static let lilac = Color(red: 0.769, green: 0.682, blue: 1)
    static let graphite = Color(red: 0.215, green: 0.239, blue: 0.263)
    static let keyEdge = Color(red: 0.69, green: 0.69, blue: 0.66)
    static let pressedKey = Color(red: 0.67, green: 0.73, blue: 0.79)
    static func color(_ hand: Hand) -> Color { hand == .left ? lilac : lime }
}

func noteName(_ pitch: Int, octave: Bool = true) -> String {
    let names = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]
    return names[pitch % 12] + (octave ? String(pitch / 12 - 1) : "")
}

struct KeyLayout {
    let low: Int
    let high: Int
    let whites: [Int]
    let blacks: [Int]
    let indices: [Int: Int]

    static func isBlack(_ pitch: Int) -> Bool { [1, 3, 6, 8, 10].contains(pitch % 12) }

    init(low: Int, high: Int) {
        self.low = low
        self.high = high
        let keys = low...high
        whites = keys.filter { !Self.isBlack($0) }
        blacks = keys.filter(Self.isBlack)
        indices = Dictionary(uniqueKeysWithValues: whites.enumerated().map { ($1, $0) })
    }

    func split(at fraction: CGFloat) -> (lower: KeyLayout, upper: KeyLayout)? {
        guard fraction.isFinite else { return nil }
        let target = fraction * CGFloat(whites.count)
        let boundaries = whites.indices.dropFirst().filter { whites[$0] == whites[$0 - 1] + 1 }
        guard let index = boundaries.min(by: { abs(CGFloat($0) - target) < abs(CGFloat($1) - target) }) else {
            return nil
        }
        let firstUpperKey = whites[index]
        return (KeyLayout(low: low, high: firstUpperKey - 1), KeyLayout(low: firstUpperKey, high: high))
    }

    func rect(for pitch: Int, size: CGSize) -> CGRect {
        let unit = size.width / CGFloat(max(whites.count, 1))
        if let index = indices[pitch] {
            return CGRect(x: CGFloat(index) * unit, y: 0, width: unit, height: size.height)
        }
        let index = indices[pitch + 1] ?? (indices[pitch - 1] ?? 0) + 1
        return CGRect(x: (CGFloat(index) - 0.30) * unit, y: 0, width: 0.60 * unit, height: size.height * 0.61)
    }

    func pitch(at point: CGPoint, size: CGSize) -> Int? {
        guard CGRect(origin: .zero, size: size).contains(point) else { return nil }
        if let black = blacks.first(where: { rect(for: $0, size: size).contains(point) }) { return black }
        guard !whites.isEmpty else { return nil }
        return whites[min(whites.count - 1, Int(point.x / size.width * CGFloat(whites.count)))]
    }

    static func fitting(_ notes: [Int]) -> KeyLayout {
        var low = max(0, (notes.min() ?? 48) - 1)
        var high = min(127, (notes.max() ?? 72) + 1)
        while high - low < 23 && (low > 0 || high < 127) {
            if low > 0 { low -= 1 }
            if high < 127 { high += 1 }
        }
        if isBlack(low) { low -= 1 }
        if isBlack(high) { high += 1 }
        return KeyLayout(low: low, high: high)
    }
}

struct PianoKeyboard: View {
    let low: Int
    let high: Int
    let targets: [Int: Hand]
    let pressed: Set<Int>
    var matchedPitches: Set<Int> = []
    var scale: ScoreKeySignature? = nil
    var keyID = "key"
    let onKey: (Int, Bool) -> Void
    @ScaledMetric(relativeTo: .caption2) private var labelSize: CGFloat = 12

    var body: some View {
        let keys = KeyLayout(low: low, high: high)
        GeometryReader { geo in
            let unit = geo.size.width / CGFloat(max(1, keys.whites.count))
            let needsRuler = unit < 13 && geo.size.height >= 32
            VStack(spacing: 0) {
                keybed(keys, showsOctaves: !needsRuler)
                if needsRuler {
                    octaveRuler(keys).frame(height: min(14, geo.size.height * 0.25))
                }
            }
        }
        .environment(\.layoutDirection, .leftToRight)
    }

    private func keybed(_ keys: KeyLayout, showsOctaves: Bool) -> some View {
        ZStack {
            Canvas { context, size in
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Studio.canvasInk))
                for pitch in keys.whites + keys.blacks {
                    drawKey(pitch, layout: keys, size: size, showsOctaves: showsOctaves, in: context)
                }
            }
            KeySurface(keys: keys, onKey: onKey)
        }
        .accessibilityRepresentation {
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    ForEach(low...high, id: \.self) { pitch in
                        let rect = keys.rect(for: pitch, size: geo.size)
                        let height = KeyLayout.isBlack(pitch) ? rect.height : rect.height * 0.39
                        Button(noteName(pitch)) { onKey(pitch, true); onKey(pitch, false) }
                            .frame(width: rect.width, height: height)
                            .position(x: rect.midX, y: rect.maxY - height / 2)
                            .accessibilityLabel(noteName(pitch).replacingOccurrences(of: "♯", with: " sharp ")
                                .replacingOccurrences(of: "♭", with: " flat "))
                            .accessibilityValue(keyValue(for: pitch))
                            .accessibilitySortPriority(Double(high - pitch))
                            .accessibilityIdentifier("\(keyID)-\(pitch)")
                    }
                }
                .accessibilityElement(children: .contain)
            }
        }
    }

    private func octaveRuler(_ keys: KeyLayout) -> some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Studio.canvasInk))
            let font = Font.system(size: min(11, size.height * 0.86), weight: .semibold, design: .rounded)
            for pitch in keys.whites where pitch.isMultiple(of: 12) {
                let x = keys.rect(for: pitch, size: size).minX
                let tick = CGRect(x: x, y: 0, width: 1, height: size.height * 0.6)
                context.fill(Path(tick), with: .color(Studio.ivory.opacity(0.5)))
                let label = context.resolve(Text(noteName(pitch)).font(font).foregroundStyle(Studio.ivory))
                let width = label.measure(in: size).width
                let labelX = min(x + 2, max(0, size.width - width - 1))
                context.draw(label, at: CGPoint(x: labelX, y: size.height / 2), anchor: .leading)
            }
        }
        .accessibilityHidden(true)
    }

    private func keyValue(for pitch: Int) -> String {
        var values: [String] = []
        if let hand = targets[pitch] { values.append(hand == .left ? "Left hand" : "Right hand") }
        if matchedPitches.contains(pitch) { values.append("Matched") }
        if pressed.contains(pitch) { values.append("Pressed") }
        if let scale { values.append(scale.contains(pitch: pitch) ? "In scale" : "Outside scale") }
        return values.joined(separator: ", ")
    }

    private func drawKey(_ pitch: Int, layout: KeyLayout, size: CGSize, showsOctaves: Bool, in context: GraphicsContext) {
        let black = KeyLayout.isBlack(pitch)
        let down = pressed.contains(pitch)
        let completed = matchedPitches.contains(pitch) && !down
        let hand = targets[pitch]
        let color = hand.map(Studio.color)
        let key = layout.rect(for: pitch, size: size)
        let body = key.insetBy(dx: min(black ? 0.25 : 0.5, key.width * 0.04), dy: 0)
        guard body.width >= 1, body.height >= 4 else { return }

        let radius = min(black ? 2.5 : 3, body.width * 0.16)
        let depth = min(5, max(2, body.height * 0.065))
        let lip = down ? depth * 0.3 : depth
        let top: CGFloat = down ? 1.8 : 0
        let face = CGRect(x: body.minX, y: top, width: body.width, height: max(1, body.height - lip - top))
        let facePath = Path(roundedRect: face, cornerRadius: radius)
        if black {
            let shadow = body.offsetBy(dx: 0.5, dy: down ? 1 : 2)
            context.fill(Path(roundedRect: shadow, cornerRadius: radius), with: .color(.black.opacity(0.33)))
        }
        let restingEdge = black ? Color.black : Studio.keyEdge
        let edge = down ? Studio.canvasInk : (completed ? restingEdge : color ?? restingEdge)
        let bodyPath = Path(roundedRect: body, cornerRadius: radius)
        context.fill(bodyPath, with: .color(edge))
        if down {
            context.fill(facePath, with: .color(color ?? Studio.pressedKey))
        } else {
            let colors = black ? [Studio.graphite, Studio.canvasInk] : [.white, Studio.ivory]
            context.fill(facePath, with: .linearGradient(Gradient(colors: colors),
                         startPoint: CGPoint(x: face.midX, y: face.minY), endPoint: CGPoint(x: face.midX, y: face.maxY)))
            if let color {
                context.fill(facePath, with: .color(color.opacity(completed ? 0.13 : 0.48)))
            }
            if hand == nil, !completed, let scale, !scale.contains(pitch: pitch) {
                // Soften the contrast of resting chromatic keys in either direction.
                let tint = black ? Studio.ivory.opacity(0.24) : Studio.canvasInk.opacity(0.34)
                context.fill(bodyPath, with: .color(tint))
            }
        }

        // A depressed key has a short front lip and a dark strike across its toe.
        let strikeHeight: CGFloat = down ? min(3, max(1.6, face.height * 0.045)) : 0
        if down {
            let strike = CGRect(x: face.minX + 1, y: face.maxY - strikeHeight - 0.5,
                                width: max(1, face.width - 2), height: strikeHeight)
            context.fill(Path(roundedRect: strike, cornerRadius: strikeHeight / 2), with: .color(Studio.canvasInk))
        }

        let labelTop = black ? face.minY + 2 : max(face.minY, size.height * 0.61 + 1)
        let legend = CGRect(x: face.minX + 0.6, y: labelTop, width: max(0, face.width - 1.2),
                            height: max(0, face.maxY - strikeHeight - 1.5 - labelTop))
        let ink = black && !down ? Studio.ivory : Studio.canvasInk
        if hand != nil || down || completed || (showsOctaves && pitch.isMultiple(of: 12)) {
            drawLegend(for: pitch, hand: hand, completed: completed, area: legend, ink: ink, in: context)
        }
    }

    private func drawLegend(for pitch: Int, hand: Hand?, completed: Bool, area: CGRect,
                            ink: Color, in context: GraphicsContext) {
        guard area.width >= 2, area.height >= 2 else { return }
        let hasCue = completed || hand != nil
        let cueSize = hasCue ? min(area.width, area.height, max(4, min(9, area.width * 0.36))) : 0
        let fontSize = min(labelSize, max(8, min(15, area.width * 0.55)))
        let font = Font.system(size: fontSize, weight: .semibold, design: .rounded)
        let inline = hasCue && area.height < cueSize + 1 + fontSize * 1.3
        let cueSpace = hasCue ? cueSize + 1 : 0
        let available = CGSize(width: area.width - (inline ? cueSpace : 0),
                               height: area.height - (inline ? 0 : cueSpace))
        var label: GraphicsContext.ResolvedText?
        var measured = CGSize.zero
        if available.height >= fontSize {
            for text in [noteName(pitch), noteName(pitch, octave: false)] {
                let candidate = context.resolve(Text(text).font(font).foregroundStyle(ink))
                let natural = candidate.measure(in: CGSize(width: CGFloat.infinity, height: CGFloat.infinity))
                if natural.width <= available.width && natural.height <= available.height {
                    label = candidate
                    measured = natural
                    break
                }
            }
        }
        let spacing: CGFloat = hasCue && label != nil ? 1 : 0
        let cueX = area.midX - cueSize / 2 - (inline ? (spacing + measured.width) / 2 : 0)
        let cueY = area.midY - cueSize / 2 - (inline ? 0 : (spacing + measured.height) / 2)
        if hasCue {
            let rect = CGRect(x: cueX, y: cueY, width: cueSize, height: cueSize)
            if completed {
                var check = Path()
                check.move(to: CGPoint(x: rect.minX, y: rect.midY))
                check.addLine(to: CGPoint(x: rect.minX + rect.width * 0.37, y: rect.maxY - rect.height * 0.16))
                check.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + rect.height * 0.13))
                context.stroke(check, with: .color(ink.opacity(0.78)),
                               style: StrokeStyle(lineWidth: max(1, cueSize * 0.20), lineCap: .round, lineJoin: .round))
            } else if let hand {
                context.fill(handCuePath(hand, in: rect), with: .color(ink))
            }
        }
        if let label {
            let point = CGPoint(x: area.midX + (inline ? (cueSize + spacing) / 2 : 0),
                                y: area.midY + (inline ? 0 : (cueSize + spacing) / 2))
            context.draw(label, at: point)
        }
    }
}

private struct KeySurface: UIViewRepresentable {
    let keys: KeyLayout
    let onKey: (Int, Bool) -> Void

    func makeUIView(context: Context) -> KeyTouchView {
        let view = KeyTouchView()
        view.isMultipleTouchEnabled = true
        view.backgroundColor = .clear
        view.isAccessibilityElement = false
        return view
    }

    func updateUIView(_ view: KeyTouchView, context: Context) {
        view.keys = keys
        view.onKey = onKey
    }

    static func dismantleUIView(_ view: KeyTouchView, coordinator: ()) { view.releaseAll() }
}

private final class KeyTouchView: UIView {
    var keys = KeyLayout(low: 48, high: 72)
    var onKey: ((Int, Bool) -> Void)?
    private var active: [UITouch: Int] = [:]

    private func update(_ touches: Set<UITouch>, ended: Bool = false) {
        let before = Set(active.values)
        for touch in touches {
            active[touch] = ended ? nil : keys.pitch(at: touch.location(in: self), size: bounds.size)
        }
        let after = Set(active.values)
        for pitch in before.subtracting(after).sorted() { onKey?(pitch, false) }
        for pitch in after.subtracting(before).sorted() { onKey?(pitch, true) }
    }

    func releaseAll() {
        let pitches = Set(active.values)
        active.removeAll()
        for pitch in pitches { onKey?(pitch, false) }
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { update(touches) }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { update(touches) }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { update(touches, ended: true) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { update(touches, ended: true) }
}
