import AppKit
import SwiftUI

struct MenuBarView: View {
    @Binding var settings: AppSettings
    @ObservedObject var usageMonitor: UsageMonitor
    @ObservedObject var nowPlaying: NowPlayingService
    let onSettingsChanged: (AppSettings) -> Void
    let onOpenSettings: () -> Void

    private var activeSnapshot: ProviderSnapshot? {
        usageMonitor.snapshots[usageMonitor.activeProvider]
    }

    var body: some View {
        if let active = activeSnapshot {
            let countSuffix = active.sessions.count > 1 ? " (\(active.sessions.count) sessions)" : ""
            Text("Active AI: \(active.provider.displayName) · \(active.shortModelLabel)\(countSuffix)")
            if let minRem = active.minimumRemainingQuotaPercent {
                Text("Quota: \(Int(round(minRem)))% remaining")
            }
        }

        if nowPlaying.state.hasActiveMedia {
            Divider()
            if nowPlaying.items.count > 1 {
                ForEach(nowPlaying.items) { item in
                    let src = item.sourceAppName.isEmpty ? "Media" : item.sourceAppName
                    Button("\(item.isPlaying ? "Pause" : "Play") \(src): \(item.title)") {
                        nowPlaying.togglePlayPause(itemID: item.id)
                    }
                }
                Divider()
            }
            let source = nowPlaying.state.sourceAppName.isEmpty ? "" : " [\(nowPlaying.state.sourceAppName)]"
            Text("Media: \(nowPlaying.state.title)\(source)")
            Button(nowPlaying.state.isPlaying ? "Pause Media" : "Play Media") {
                nowPlaying.togglePlayPause()
            }
            Button("Rewind 10s") {
                nowPlaying.rewind(seconds: 10)
            }
            Button("Forward 10s") {
                nowPlaying.fastForward(seconds: 10)
            }
        }

        Divider()

        Button(settings.isNotchVisible ? "Hide Notch Overlay" : "Show Notch Overlay") {
            var updated = settings
            updated.isNotchVisible.toggle()
            settings = updated
            onSettingsChanged(updated)
        }

        Button(settings.autoHideNotch ? "Keep Notch Always Visible" : "Auto-Hide Until Top Hover") {
            var updated = settings
            updated.autoHideNotch.toggle()
            settings = updated
            onSettingsChanged(updated)
        }

        Button(settings.showOnAllMonitors ? "Show on Primary Monitor Only" : "Show on All Monitors") {
            var updated = settings
            updated.showOnAllMonitors.toggle()
            settings = updated
            onSettingsChanged(updated)
        }

        Divider()

        Menu("Pin Active AI") {
            Button("Auto-Detect") {
                usageMonitor.pinnedProvider = nil
            }
            ForEach(AIProviderKind.allCases) { kind in
                Button(kind.displayName) {
                    usageMonitor.pinnedProvider = kind
                }
            }
        }

        Menu("Antigravity Account") {
            Button(usageMonitor.useG1Credits ? "Disable AI Credits Fallback" : "Enable AI Credits Fallback") {
                usageMonitor.toggleUseG1Credits(!usageMonitor.useG1Credits)
            }
            Button("Switch in Antigravity.app") {
                usageMonitor.triggerGuidedAccountSwitch(mode: .antigravityApp)
            }
            Button("CLI /logout in Terminal") {
                usageMonitor.triggerGuidedAccountSwitch(mode: .cliTerminal)
            }
        }

        Divider()

        Button("Refresh Now") {
            usageMonitor.refreshNow()
            nowPlaying.refreshNow()
        }

        Button("Settings...") {
            onOpenSettings()
        }
        .keyboardShortcut(",", modifiers: .command)

        Divider()

        Button("Quit macdown") {
            NSApplication.shared.terminate(nil)
        }
        .keyboardShortcut("q", modifiers: .command)
    }
}
