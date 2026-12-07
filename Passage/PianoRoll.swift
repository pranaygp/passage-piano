import SwiftUI

/// The keyboard, roll, and hand legend use an angular mark for left and a round mark for right.
func handCuePath(_ hand: Hand, in rect: CGRect) -> Path {
    if hand == .right { return Path(ellipseIn: rect) }
    return Path { path in
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
        path.closeSubpath()
    }
}

struct RollCanvas: View, Animatable {
    let steps: ArraySlice<ScoreStep>
    let keys: KeyLayout
    let score: PracticeScore
    var position: Double
    var targetBeat: Double? = nil
    var matchedPitches: Set<Int> = []
    var showsBarNumbers = true
    var guideHand: Hand? = nil
    @Environment(\.colorSchemeContrast) var contrast
    @ScaledMetric(relativeTo: .body) var labelSize: CGFloat = 19

    var animatableData: Double {
        get { position }
        set { position = newValue }
    }

    private let visibleBeats = 7.2

    var body: some View {
        Canvas(opaque: true) { context, size in
            guard size.width > 0, size.height > 0, !keys.whites.isEmpty else { return }
            let bounds = CGRect(origin: .zero, size: size)
            let beatHeight = size.height / visibleBeats
            let unit = size.width / CGFloat(keys.whites.count)
            context.fill(Path(bounds), with: .color(Studio.canvasInk))
            drawLanes(in: context, size: size, unit: unit)
            drawRhythm(in: context, size: size, beatHeight: beatHeight)
            let strikeLine = CGRect(x: 0, y: size.height - 1.5, width: size.width, height: 1.5)
            context.fill(Path(strikeLine), with: .color(.white.opacity(contrast == .increased ? 0.74 : 0.50)))

            // Paint the reference part first so a shared pitch always has a clear playable target.
            if guideHand != nil {
                drawNotes(in: context, size: size, beatHeight: beatHeight, unit: unit, guideLayer: true)
            }
            drawNotes(in: context, size: size, beatHeight: beatHeight, unit: unit, guideLayer: false)
        }
        .accessibilityHidden(true)
    }

    private func drawNotes(in context: GraphicsContext, size: CGSize, beatHeight: CGFloat, unit: CGFloat, guideLayer: Bool) {
        let bounds = CGRect(origin: .zero, size: size)
        for step in steps {
            let onset = size.height - (step.beat - position) * beatHeight
            let target = targetBeat.map { abs($0 - step.beat) < 0.000_01 } ?? false
            for note in step.notes where (keys.low...keys.high).contains(note.pitch) {
                let isGuide = note.hand == guideHand
                guard isGuide == guideLayer else { continue }
                let key = keys.rect(for: note.pitch, size: size)
                // White and black lanes sit half a white key apart. Narrow both faces of a chromatic chord.
                let adjacent = step.notes.contains {
                    abs($0.pitch - note.pitch) == 1 && (KeyLayout.isBlack($0.pitch) || KeyLayout.isBlack(note.pitch))
                }
                let width = max(1, min(key.width * 0.86, unit * (adjacent ? 0.47 : 0.84)))
                let duration = note.duration * beatHeight
                let height = max(2, duration - min(2, duration * 0.09))
                let rect = CGRect(x: key.midX - width / 2, y: onset - height, width: width, height: height)
                let visible = rect.intersection(bounds)
                guard !visible.isNull, visible.height > 0 else { continue }
                let color = Studio.color(note.hand)
                let shape = noteShape(rect, hand: note.hand)
                if guideLayer {
                    context.fill(shape, with: .color(color.opacity(0.12)))
                    context.stroke(shape, with: .color(color.opacity(contrast == .increased ? 0.85 : 0.62)),
                                   lineWidth: min(1.4, width * 0.15))
                    drawPitch(note, in: visible, context: context, ink: color.opacity(0.85))
                    continue
                }
                let awaiting = target && !matchedPitches.contains(note.pitch)
                let elapsed = (target && !awaiting) || (!target && step.beat < position - 0.001)
                context.fill(shape, with: .color(color.opacity(elapsed ? 0.43 : awaiting ? 1 : 0.84)))
                if awaiting {
                    context.stroke(shape, with: .color(.white.opacity(0.92)), lineWidth: min(1.4, width * 0.12))
                    if abs(onset - size.height) < 1.5 {
                        let cap = CGRect(x: rect.minX, y: size.height - 3, width: width, height: 3)
                        context.fill(Path(cap), with: .color(color))
                    }
                }
                if !elapsed { drawPitch(note, in: visible, context: context) }
            }
        }
    }

    private func drawLanes(in context: GraphicsContext, size: CGSize, unit: CGFloat) {
        var alternatingOctaves = Path()
        var laneLines = Path()
        var octaveLines = Path()
        for (index, pitch) in keys.whites.enumerated() {
            let x = CGFloat(index) * unit
            if (pitch / 12).isMultiple(of: 2) {
                alternatingOctaves.addRect(CGRect(x: x, y: 0, width: unit, height: size.height))
            }
            let top = CGPoint(x: x, y: 0)
            let bottom = CGPoint(x: x, y: size.height)
            if pitch.isMultiple(of: 12) {
                octaveLines.move(to: top)
                octaveLines.addLine(to: bottom)
            } else {
                laneLines.move(to: top)
                laneLines.addLine(to: bottom)
            }
        }
        let increased = contrast == .increased
        context.fill(alternatingOctaves, with: .color(.white.opacity(0.035)))
        context.stroke(laneLines, with: .color(.white.opacity(increased ? 0.18 : 0.095)), lineWidth: 0.6)
        context.stroke(octaveLines, with: .color(.white.opacity(increased ? 0.35 : 0.23)), lineWidth: 1)
    }

    private func drawRhythm(in context: GraphicsContext, size: CGSize, beatHeight: CGFloat) {
        var bar = score.bar(atBeat: position)
        let barStart = score.startBeat(ofBar: bar)
        let firstPulse = score.pulseLength(atBeat: barStart)
        var beat = barStart + floor((position - barStart) / firstPulse) * firstPulse
        var measures = Path()
        var pulses = Path()
        var subdivisions = Path()
        func addLine(at beat: Double, to path: inout Path) {
            let y = size.height - (beat - position) * beatHeight
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: size.width, y: y))
        }
        while beat <= position + visibleBeats {
            let downbeat = abs(beat - score.startBeat(ofBar: bar)) < 0.000_01
            if downbeat {
                addLine(at: beat, to: &measures)
                let y = size.height - (beat - position) * beatHeight
                if showsBarNumbers, size.width >= 170, size.height >= 155, y > 15, y < size.height - 24 {
                    let label = Text(score.barLabel(bar))
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.70))
                    context.draw(label, at: CGPoint(x: 5, y: y - 2), anchor: .bottomLeading)
                }
            } else {
                addLine(at: beat, to: &pulses)
            }
            let pulse = score.pulseLength(atBeat: beat)
            let boundary = score.startBeat(ofBar: bar + 1)
            let next = min(beat + pulse, boundary)
            guard next > beat else { break }
            // Compound-meter pulses contain three eighths. Expose subdivisions only when there is room to read them.
            let parts = abs(pulse - 1.5) < 0.000_01 ? 3 : 2
            if pulse * beatHeight / CGFloat(parts) >= 23 {
                for part in 1..<parts {
                    let subBeat = beat + Double(part) * pulse / Double(parts)
                    if subBeat < next { addLine(at: subBeat, to: &subdivisions) }
                }
            }
            beat = next
            if beat >= boundary { bar += 1 }
        }
        let increased = contrast == .increased
        context.stroke(subdivisions, with: .color(.white.opacity(increased ? 0.13 : 0.06)), lineWidth: 0.55)
        context.stroke(pulses, with: .color(.white.opacity(increased ? 0.30 : 0.17)),
                       style: StrokeStyle(lineWidth: 0.75, dash: [3, 4]))
        context.stroke(measures, with: .color(.white.opacity(increased ? 0.54 : 0.36)), lineWidth: 1.25)
    }

    private func noteShape(_ rect: CGRect, hand: Hand) -> Path {
        let radius = min(6, rect.width * 0.22, rect.height * 0.32)
        if hand == .right { return Path(roundedRect: rect, cornerRadius: radius) }
        // The bevel remains visible even on a sixteenth note too short for text or a hand marker.
        return Path { path in
            path.move(to: CGPoint(x: rect.minX + radius, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - radius))
            path.addLine(to: CGPoint(x: rect.maxX - radius, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + radius))
            path.closeSubpath()
        }
    }

    private func drawPitch(_ note: ScoreNote, in rect: CGRect, context: GraphicsContext, ink: Color = Studio.canvasInk) {
        let text = noteName(note.pitch, octave: false)
        let glyphWidth = CGFloat(text.count) * 0.65
        let markerSpace: CGFloat = rect.width >= 33 && rect.height >= 14 ? 10 : 0
        let fontSize = min(labelSize, rect.height * 0.70, (rect.width - markerSpace - 3) / glyphWidth)
        guard fontSize >= 9 else { return }
        let label = Text(text).font(.system(size: fontSize, weight: .bold, design: .rounded))
            .foregroundStyle(ink)
        let center = CGPoint(x: rect.midX + markerSpace / 2, y: rect.midY)
        context.draw(label, at: center)
        if markerSpace > 0 {
            let side = min(6, fontSize * 0.40)
            let marker = CGRect(x: center.x - glyphWidth * fontSize / 2 - side - 3,
                                y: center.y - side / 2, width: side, height: side)
            context.fill(handCuePath(note.hand, in: marker), with: .color(ink.opacity(0.85)))
        }
    }
}

struct PassageMark: View {
    var size: CGFloat = 28
    var body: some View {
        Canvas { ctx, s in
            let k = s.width / 30
            for (x, y, h, hand) in [(2.0, 11.0, 15.0, Hand.left), (10.6, 5, 17.5, .right), (19.2, 1, 15, .right), (19.2, 19, 7.0, .left)] {
                ctx.fill(Path(roundedRect: CGRect(x: x*k, y: y*k, width: 6.2*k, height: h*k), cornerRadius: 1.9*k), with: .color(Studio.color(hand)))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
