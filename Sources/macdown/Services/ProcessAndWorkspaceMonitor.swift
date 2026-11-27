import AppKit
import Foundation

struct ProcessScanResult: Sendable {
    let runningCLIs: Set<AIProviderKind>
}

@MainActor
final class ProcessAndWorkspaceMonitor: ObservableObject {
    @Published private(set) var frontmostBundleID: String?
    @Published private(set) var desktopApps: [DesktopAppStatus] = []
    @Published private(set) var runningCLIs: Set<AIProviderKind> = []

    private var observers: [NSObjectProtocol] = []
    private var cliPollTimer: Timer?

    private static let trackedApps: [(bundleID: String, name: String, provider: AIProviderKind)] = [
        ("com.google.antigravity", "Antigravity", .antigravity),
        ("com.openai.codex", "Codex", .codex),
        ("com.openai.chat", "ChatGPT", .chatgptApp),
        ("com.anthropic.claudefordesktop", "Claude", .claude)
    ]

    init() {
        registerWorkspaceNotifications()
        refreshWorkspaceState()
        startCLIPolling()
    }

    deinit {
        for observer in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        cliPollTimer?.invalidate()
    }

    func refreshNow() {
        refreshWorkspaceState()
        Task.detached(priority: .utility) { [weak self] in
            let result = Self.scanRunningCLIProcesses()
            await MainActor.run { [weak self] in
                self?.runningCLIs = result.runningCLIs
            }
        }
    }

    func focusApp(bundleID: String) {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            app.activate(options: [.activateAllWindows])
            return
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    private func registerWorkspaceNotifications() {
        let center = NSWorkspace.shared.notificationCenter
        let names: [NSNotification.Name] = [
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification
        ]
        for name in names {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshWorkspaceState()
                }
            }
            observers.append(token)
        }
    }

    private func refreshWorkspaceState() {
        let frontBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        self.frontmostBundleID = frontBundle

        let runningApps = NSWorkspace.shared.runningApplications
        let runningBundleIDs = Set(runningApps.compactMap { $0.bundleIdentifier })

        self.desktopApps = Self.trackedApps.map { entry in
            DesktopAppStatus(
                bundleID: entry.bundleID,
                name: entry.name,
                provider: entry.provider,
                isRunning: runningBundleIDs.contains(entry.bundleID),
                isFrontmost: frontBundle == entry.bundleID
            )
        }
    }

    private func startCLIPolling() {
        refreshNow()
        cliPollTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshNow()
            }
        }
    }

    private nonisolated static func scanRunningCLIProcesses() -> ProcessScanResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-eo", "comm="]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        var detected = Set<AIProviderKind>()
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            if let output = String(data: data, encoding: .utf8) {
                for line in output.split(separator: "\n") {
                    let name = URL(fileURLWithPath: String(line).trimmingCharacters(in: .whitespaces))
                        .lastPathComponent
                        .lowercased()
                    if name == "agy" || name == "antigravity" {
                        detected.insert(.antigravity)
                    } else if name == "claude" {
                        detected.insert(.claude)
                    } else if name == "codex" {
                        detected.insert(.codex)
                    }
                }
            }
        } catch {
            // Non-fatal: CLI process scan best-effort.
        }
        return ProcessScanResult(runningCLIs: detected)
    }
}
