import Foundation

enum CaptionSource: String, Equatable {
    case youtubeCaptions
    case lrclibSynced
    case lrclibPlain
    case none

    var badgeLabel: String {
        switch self {
        case .youtubeCaptions: return "YouTube CC"
        case .lrclibSynced: return "Synced Lyrics"
        case .lrclibPlain: return "Lyrics"
        case .none: return "No Captions"
        }
    }
}

struct TimedCaptionLine: Identifiable, Equatable {
    let id: Int
    let startTime: TimeInterval
    let endTime: TimeInterval?
    let text: String
}

struct MediaCaptionTrack: Equatable {
    let trackKey: String
    let source: CaptionSource
    let language: String?
    let lines: [TimedCaptionLine]
    let isSynced: Bool

    var hasLines: Bool { !lines.isEmpty }

    func activeLineIndex(at elapsed: TimeInterval) -> Int? {
        guard isSynced, !lines.isEmpty else { return nil }
        let target = elapsed + 0.25
        var candidate: Int?
        for idx in lines.indices {
            if lines[idx].startTime <= target {
                candidate = idx
            } else {
                break
            }
        }
        return candidate
    }
}
