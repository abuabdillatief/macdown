import AppKit
import Foundation
import SwiftUI

struct NowPlayingState: Identifiable, Equatable {
    var id: String = "default"
    var title: String = ""
    var artist: String = ""
    var album: String = ""
    var artwork: NSImage? = nil
    var artworkHash: Int = 0
    var dominantColor: Color = Color(red: 0.35, green: 0.65, blue: 1.0)
    var isPlaying: Bool = false
    var playbackRate: Double = 0
    var duration: TimeInterval = 0
    var elapsedTime: TimeInterval = 0
    var elapsedTimestamp: Date = Date()
    var sourceAppName: String = ""
    var sourceBundleID: String? = nil
    var sourceAppIcon: NSImage? = nil
    var supportedCommands: Set<UInt32> = []

    var hasActiveMedia: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Command 4 = NextTrack. True when either advertised or command list wasn't reported.
    var canNextTrack: Bool {
        supportedCommands.isEmpty || supportedCommands.contains(4)
    }

    /// Command 5 = PreviousTrack.
    var canPreviousTrack: Bool {
        supportedCommands.isEmpty || supportedCommands.contains(5)
    }

    var subtitleText: String {
        let trimmedArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAlbum = album.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedArtist.isEmpty && !trimmedAlbum.isEmpty && trimmedAlbum != trimmedArtist {
            return "\(trimmedArtist) · \(trimmedAlbum)"
        }
        if !trimmedArtist.isEmpty {
            return trimmedArtist
        }
        if !trimmedAlbum.isEmpty {
            return trimmedAlbum
        }
        return sourceAppName.isEmpty ? "Now Playing" : sourceAppName
    }

    func liveElapsedTime(at now: Date = Date()) -> TimeInterval {
        let rate = playbackRate > 0 ? playbackRate : 1.0
        let delta = isPlaying ? max(0, now.timeIntervalSince(elapsedTimestamp)) * rate : 0
        let raw = max(0, elapsedTime + delta)
        if duration > 0 {
            return min(raw, duration)
        }
        return raw
    }

    static func formatTime(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let totalSeconds = Int(floor(seconds))
        let hours = totalSeconds / 3600
        let mins = (totalSeconds % 3600) / 60
        let secs = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, mins, secs)
        }
        return String(format: "%d:%02d", mins, secs)
    }

    static func sortPlayers(_ items: [NowPlayingState], primaryID: String?) -> [NowPlayingState] {
        items
            .filter { $0.hasActiveMedia }
            .sorted { lhs, rhs in
                if lhs.isPlaying != rhs.isPlaying {
                    return lhs.isPlaying
                }
                let lhsPrimary = (primaryID != nil && lhs.id == primaryID)
                let rhsPrimary = (primaryID != nil && rhs.id == primaryID)
                if lhsPrimary != rhsPrimary {
                    return lhsPrimary
                }
                if lhs.elapsedTimestamp != rhs.elapsedTimestamp {
                    return lhs.elapsedTimestamp > rhs.elapsedTimestamp
                }
                return lhs.sourceAppName.localizedCaseInsensitiveCompare(rhs.sourceAppName) == .orderedAscending
            }
    }

    static func == (lhs: NowPlayingState, rhs: NowPlayingState) -> Bool {
        lhs.id == rhs.id &&
        lhs.title == rhs.title &&
        lhs.artist == rhs.artist &&
        lhs.album == rhs.album &&
        lhs.artworkHash == rhs.artworkHash &&
        lhs.isPlaying == rhs.isPlaying &&
        lhs.playbackRate == rhs.playbackRate &&
        lhs.duration == rhs.duration &&
        lhs.elapsedTime == rhs.elapsedTime &&
        lhs.elapsedTimestamp == rhs.elapsedTimestamp &&
        lhs.sourceAppName == rhs.sourceAppName &&
        lhs.sourceBundleID == rhs.sourceBundleID &&
        lhs.supportedCommands == rhs.supportedCommands
    }
}
