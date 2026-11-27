import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @Binding var settings: AppSettings
    @ObservedObject var usageMonitor: UsageMonitor
    let onSettingsChanged: (AppSettings) -> Void

    @State private var launchError: String?

    var body: some View {
        Form {
            Section("Notch Display") {
                Toggle("Show Notch Overlay", isOn: binding(\.isNotchVisible))
                Toggle("Auto-Hide Until Cursor Moves to Top", isOn: binding(\.autoHideNotch))
                Toggle("Seamless Top Bezel & Corner Frame", isOn: binding(\.showTopBezelCap))
                Toggle("Show on All Connected Monitors", isOn: binding(\.showOnAllMonitors))
                Picker("Notch Style", selection: binding(\.displayStyle)) {
                    ForEach(NotchDisplayStyle.allCases) { style in
                        Text(style.label).tag(style)
                    }
                }
                Toggle("Expand Smoothly on Hover", isOn: binding(\.expandOnHover))
                Toggle("Show Live Captions & Synced Lyrics", isOn: binding(\.showMediaCaptions))
            }

            Section("Antigravity Quota & Account Controls") {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Low-Quota Alert Threshold")
                        Spacer()
                        Text("\(Int(settings.lowQuotaThresholdPercent))% remaining")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(value: binding(\.lowQuotaThresholdPercent), in: 5...50, step: 5)
                }

                Toggle("macOS Low-Quota Notifications", isOn: binding(\.notificationsEnabled))

                Toggle(
                    "Use AI Credits Fallback (useG1Credits)",
                    isOn: Binding(
                        get: { usageMonitor.useG1Credits },
                        set: { usageMonitor.toggleUseG1Credits($0) }
                    )
                )
                Text("Writes `useG1Credits` in `~/.gemini/antigravity-cli/settings.json` so Antigravity uses AI credits when plan quota runs out.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack {
                    Button("Switch Account in Antigravity.app") {
                        usageMonitor.triggerGuidedAccountSwitch(mode: .antigravityApp)
                    }
                    Button("CLI /logout in Terminal") {
                        usageMonitor.triggerGuidedAccountSwitch(mode: .cliTerminal)
                    }
                }
            }

            Section("Live Telemetry Hooks (Optional & Reversible)") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Antigravity CLI StatusLine Hook")
                            .fontWeight(.medium)
                        Text("Streams live model, quota %, reset countdown, and account email while preserving any existing hook.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if usageMonitor.agyHookInstalled {
                        Button("Restore") {
                            usageMonitor.uninstallAntigravityHook()
                        }
                    } else {
                        Button("Enable Live Hook") {
                            usageMonitor.installAntigravityHook()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Claude Code StatusLine Hook")
                            .fontWeight(.medium)
                        Text("Chains cleanly in front of your existing Claude statusLine hook without overwriting it.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if usageMonitor.claudeHookInstalled {
                        Button("Restore") {
                            usageMonitor.uninstallClaudeHook()
                        }
                    } else {
                        Button("Enable Live Hook") {
                            usageMonitor.installClaudeHook()
                        }
                    }
                }
            }

            Section("General") {
                Toggle(
                    "Launch at Login",
                    isOn: Binding(
                        get: { settings.launchAtLogin },
                        set: { newValue in
                            var updated = settings
                            updated.launchAtLogin = newValue
                            settings = updated
                            onSettingsChanged(updated)
                            updateLaunchAtLogin(enabled: newValue)
                        }
                    )
                )
                if let launchError {
                    Text(launchError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 520)
    }

    private func binding<T>(_ keyPath: WritableKeyPath<AppSettings, T>) -> Binding<T> {
        Binding(
            get: { settings[keyPath: keyPath] },
            set: { newValue in
                var updated = settings
                updated[keyPath: keyPath] = newValue
                settings = updated
                onSettingsChanged(updated)
            }
        )
    }

    private func updateLaunchAtLogin(enabled: Bool) {
        guard Bundle.main.bundleURL.pathExtension == "app",
              Bundle.main.bundleIdentifier != nil else {
            launchError = "Launch at Login requires running from macdown.app bundle."
            return
        }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchError = nil
        } catch {
            launchError = error.localizedDescription
        }
    }
}
