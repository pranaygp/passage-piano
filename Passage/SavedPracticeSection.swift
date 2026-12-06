import Foundation

struct PracticeRangeBounds: Codable, Equatable {
    let firstBar: Int
    let lastBar: Int
    let startBeat: Double?
    let endBeat: Double?

    init(_ settings: PracticeSettings) {
        firstBar = settings.firstBar
        lastBar = settings.lastBar
        startBeat = settings.startBeat
        endBeat = settings.endBeat
    }

    func applying(to settings: PracticeSettings) -> PracticeSettings {
        var result = settings
        result.firstBar = firstBar
        result.lastBar = lastBar
        result.startBeat = startBeat
        result.endBeat = endBeat
        return result
    }

    func normalized(in score: PracticeScore, barCount: Int, writtenEnd: Double) -> Self {
        var settings = applying(to: PracticeSettings())
        _ = score.normalizeRange(&settings, barCount: barCount, writtenEnd: writtenEnd)
        return Self(settings)
    }

    func label(in score: PracticeScore) -> String {
        let bars = score.rangeLabel(firstBar, lastBar)
        let prefix = firstBar == 1 && score.pickup == true ? "" : (firstBar == lastBar ? "Bar " : "Bars ")
        return ([prefix + bars] + cutLabels(in: score)).joined(separator: " · ")
    }

    func cutLabels(in score: PracticeScore) -> [String] {
        [startBeat.map { "From " + score.boundaryName(at: $0) },
         endBeat.map { "Before " + score.boundaryName(at: $0) }].compactMap { $0 }
    }
}

struct SavedPracticeSection: Identifiable, Equatable, Codable {
    let id: UUID
    var name: String
    var bounds: PracticeRangeBounds
}
