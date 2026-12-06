import Foundation

extension PracticeScore {
    func barLabel(_ index: Int) -> String {
        guard pickup == true else { return String(index) }
        return index == 1 ? "Pickup" : String(index - 1)
    }

    func rangeLabel(_ first: Int, _ last: Int) -> String {
        first == last ? barLabel(first) : "\(barLabel(first))–\(barLabel(last))"
    }

    /// A chord and a single key at a given onset each occupy one position in the practice roll.
    func notePosition(at beat: Double) -> (step: ScoreStep, ordinal: Int)? {
        let index = firstStepIndex(atOrAfter: beat)
        guard steps.indices.contains(index), steps[index].beat == beat else { return nil }
        let first = firstStepIndex(atOrAfter: startBeat(ofBar: steps[index].bar))
        return (steps[index], index - first + 1)
    }

    func boundaryName(at beat: Double) -> String {
        if let position = notePosition(at: beat) {
            if position.step.notes.count == 1, let note = position.step.notes.first {
                return "\(noteName(note.pitch)) (note \(position.ordinal))"
            }
            return "note group \(position.ordinal)"
        }
        let bar = bar(atBeat: beat)
        let offset = beat - startBeat(ofBar: bar)
        return "bar \(barLabel(bar)) + \(offset.formatted(.number.precision(.fractionLength(0...2))))"
    }
}
