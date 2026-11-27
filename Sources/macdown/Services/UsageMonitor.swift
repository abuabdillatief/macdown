import Foundation
import UserNotifications

@MainActor
final class UsageMonitor: ObservableObject {
    @Published private(set) var snapshots: [AIProviderKind: ProviderSnapshot] = [:]
    @Published private(set) var activeProvider: AIProviderKind = .antigravity
    @Published var pinnedProvider: AIProviderKind? {
        didSet { recomputeActiveProvider() }
    }
    @Published private(set) var useG1Credits: Bool = false
    @Published private(set) var agyHookInstalled: Bool = false
    @Published private(set) var claudeHookInstalled: Bool = false
    @Published private(set) var rememberedAccounts: [RememberedAccount] = []
    @Published private(set) var statusBannerMessage: String?

    let configService: AntigravityConfigService
    let workspaceMonitor: ProcessAndWorkspaceMonitor

    private var settings: AppSettings
    private var pollTimer: Timer?
    private var fileCache: [URL: CachedParsedValue] = [:]
    private var lastAlertedResetKey: String?
    private var isRefreshing = false

    private struct CachedParsedValue {
        let modifiedAt: Date
        let size: UInt64
        let snapshot: ProviderSnapshot?
        let session: SessionSnapshot?
    }

    init(
        settings: AppSettings,
        configService: AntigravityConfigService = AntigravityConfigService(),
        workspaceMonitor: ProcessAndWorkspaceMonitor? = nil
    ) {
        self.settings = settings
        self.configService = configService
        self.workspaceMonitor = workspaceMonitor ?? ProcessAndWorkspaceMonitor()
        for kind in AIProviderKind.allCases {
            snapshots[kind] = ProviderSnapshot(provider: kind, sourceDescription: "Waiting for activity")
        }
        configService.upgradeInstalledHookIfNeeded()
        refreshConfigFlags()
        refreshNow()
        startPolling()
    }

    deinit {
        pollTimer?.invalidate()
    }

    func updateSettings(_ newSettings: AppSettings) {
        self.settings = newSettings
        evaluateLowQuotaAlert()
    }

    func refreshConfigFlags() {
        useG1Credits = configService.readUseG1Credits()
        agyHookInstalled = configService.isAntigravityStatusLineHookInstalled()
        claudeHookInstalled = configService.isClaudeStatusLineHookInstalled()
        rememberedAccounts = configService.loadRememberedAccounts()
    }

    func toggleUseG1Credits(_ enabled: Bool) {
        do {
            try configService.setUseG1Credits(enabled)
            useG1Credits = enabled
            statusBannerMessage = enabled
                ? "Antigravity AI Credits fallback enabled"
                : "Antigravity AI Credits fallback disabled"
        } catch {
            statusBannerMessage = "Failed to update settings.json: \(error.localizedDescription)"
        }
    }

    func installAntigravityHook() {
        do {
            try configService.installAntigravityStatusLineHook()
            refreshConfigFlags()
            statusBannerMessage = "Antigravity live multi-session hook enabled"
        } catch {
            statusBannerMessage = "Hook install failed: \(error.localizedDescription)"
        }
    }

    func uninstallAntigravityHook() {
        do {
            try configService.uninstallAntigravityStatusLineHook()
            refreshConfigFlags()
            statusBannerMessage = "Antigravity hook restored"
        } catch {
            statusBannerMessage = "Hook uninstall failed: \(error.localizedDescription)"
        }
    }

    func installClaudeHook() {
        do {
            try configService.installClaudeStatusLineHook()
            refreshConfigFlags()
            statusBannerMessage = "Claude live hook enabled (existing hook chained)"
        } catch {
            statusBannerMessage = "Claude hook install failed: \(error.localizedDescription)"
        }
    }

    func uninstallClaudeHook() {
        do {
            try configService.uninstallClaudeStatusLineHook()
            refreshConfigFlags()
            statusBannerMessage = "Claude hook restored"
        } catch {
            statusBannerMessage = "Claude hook uninstall failed: \(error.localizedDescription)"
        }
    }

    func triggerGuidedAccountSwitch(mode: AntigravitySwitchMode) {
        statusBannerMessage = configService.triggerGuidedAccountSwitch(mode: mode)
    }

    func addRememberedAccount(email: String, label: String?) {
        do {
            try configService.addRememberedAccount(email: email, label: label)
            rememberedAccounts = configService.loadRememberedAccounts()
            statusBannerMessage = "Saved \(email) to remembered accounts"
        } catch {
            statusBannerMessage = "Failed to save account: \(error.localizedDescription)"
        }
    }

    func removeRememberedAccount(id: String) {
        do {
            try configService.removeRememberedAccount(id: id)
            rememberedAccounts = configService.loadRememberedAccounts()
        } catch {
            statusBannerMessage = "Failed to remove account: \(error.localizedDescription)"
        }
    }

    func switchToAccount(_ account: RememberedAccount, mode: AntigravitySwitchMode = .cliTerminal) {
        statusBannerMessage = configService.switchToRememberedAccount(account, mode: mode)
    }

    func refreshNow() {
        guard !isRefreshing else { return }
        isRefreshing = true
        workspaceMonitor.refreshNow()

        let agyLiveURL = configService.agyLiveJSONURL
        let agySessionsDir = configService.agyLiveSessionsDir
        let claudeLiveURL = configService.claudeLiveJSONURL
        let configuredModel = configService.readConfiguredModel()
        let currentCache = fileCache

        Task.detached(priority: .utility) { [weak self] in
            let scanned = Self.collectTelemetryOffMain(
                agyLiveURL: agyLiveURL,
                agySessionsDir: agySessionsDir,
                claudeLiveURL: claudeLiveURL,
                configuredAgyModel: configuredModel,
                cache: currentCache
            )
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.fileCache = scanned.updatedCache
                self.applyTelemetry(scanned.snapshots)
                self.refreshConfigFlags()
                self.isRefreshing = false
            }
        }
    }

    private func startPolling() {
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshNow()
            }
        }
    }

    private func applyTelemetry(_ parsed: [AIProviderKind: ProviderSnapshot]) {
        let runningCLIs = workspaceMonitor.runningCLIs
        let desktopApps = workspaceMonitor.desktopApps

        for kind in AIProviderKind.allCases {
            var snap = parsed[kind] ?? ProviderSnapshot(provider: kind, sourceDescription: "No recent session")
            let appStatus = desktopApps.first(where: { $0.provider == kind })
            let isDesktopRunning = appStatus?.isRunning ?? false
            let isFrontmost = appStatus?.isFrontmost ?? false
            let isCLIRunning = runningCLIs.contains(kind)

            snap.isRunning = isDesktopRunning || isCLIRunning
            snap.isFrontmostApp = isFrontmost

            if kind == .chatgptApp {
                snap.activityState = isDesktopRunning ? (isFrontmost ? .working : .idle) : .offline
                snap.modelName = snap.modelName ?? "ChatGPT Desktop"
                snap.sourceDescription = isDesktopRunning ? "Desktop App Active" : "Not running"
            } else if !snap.isRunning && snap.lastUpdated == nil {
                snap.activityState = .offline
            } else if !snap.isRunning && snap.activityState.isActive {
                snap.activityState = .idle
            }

            if kind == .antigravity, let email = snap.accountEmail, !email.isEmpty {
                configService.recordSeenAccount(email: email, planTier: snap.planTier)
            }

            snapshots[kind] = snap
        }

        recomputeActiveProvider()
        evaluateLowQuotaAlert()
    }

    private func recomputeActiveProvider() {
        activeProvider = TelemetryParsers.resolveActiveProvider(
            snapshots: snapshots,
            frontmostBundleID: workspaceMonitor.frontmostBundleID,
            pinnedProvider: pinnedProvider
        )
    }

    private func evaluateLowQuotaAlert() {
        guard let agy = snapshots[.antigravity],
              let minRemaining = agy.minimumRemainingQuotaPercent else {
            return
        }
        guard minRemaining <= settings.lowQuotaThresholdPercent else {
            return
        }

        let resetKey = agy.quotas.first?.resetDate?.ISO8601Format() ?? "current"
        guard lastAlertedResetKey != resetKey else { return }
        lastAlertedResetKey = resetKey

        let formatted = String(format: "%.0f%%", minRemaining)
        statusBannerMessage = "Antigravity quota low (\(formatted) left)"

        if settings.notificationsEnabled {
            postLowQuotaNotification(remainingText: formatted)
        }
    }

    private func postLowQuotaNotification(remainingText: String) {
        guard Bundle.main.bundleURL.pathExtension == "app",
              Bundle.main.bundleIdentifier != nil else {
            return
        }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "Antigravity Quota Low"
            content.body = "Only \(remainingText) quota remaining. Enable AI Credits or switch account from the macdown notch."
            content.sound = .default
            let request = UNNotificationRequest(
                identifier: "macdown.low-quota",
                content: content,
                trigger: nil
            )
            center.add(request)
        }
    }

    // MARK: - Off-Main File Scanning

    private struct ScanOutput {
        let snapshots: [AIProviderKind: ProviderSnapshot]
        let updatedCache: [URL: CachedParsedValue]
    }

    private nonisolated static func collectTelemetryOffMain(
        agyLiveURL: URL,
        agySessionsDir: URL,
        claudeLiveURL: URL,
        configuredAgyModel: String?,
        cache: [URL: CachedParsedValue]
    ) -> ScanOutput {
        var updatedCache = cache
        var result: [AIProviderKind: ProviderSnapshot] = [:]
        let home = FileManager.default.homeDirectoryForCurrentUser
        let now = Date()

        // 1. Antigravity: all per-session live JSONs + legacy single file + up to 8 recent brain transcripts
        var liveAgySnapshots: [ProviderSnapshot] = []
        let perSessionFiles = recentMatchingFiles(
            root: agySessionsDir,
            pathExtension: "json",
            maxDepth: 1,
            maxCount: 12,
            maxAgeSeconds: 2 * 3600,
            now: now
        )
        for fileURL in perSessionFiles {
            if let snap = readCachedSnapshot(url: fileURL, cache: &updatedCache, parser: { data, modDate in
                TelemetryParsers.parseAntigravityStatusLine(data: data, now: modDate)
            }) {
                liveAgySnapshots.append(snap)
            }
        }
        if liveAgySnapshots.isEmpty {
            if let legacyLive = readCachedSnapshot(url: agyLiveURL, cache: &updatedCache, parser: { data, modDate in
                TelemetryParsers.parseAntigravityStatusLine(data: data, now: modDate)
            }), now.timeIntervalSince(legacyLive.lastUpdated ?? .distantPast) <= 3600 {
                liveAgySnapshots.append(legacyLive)
            }
        }

        let recentAgyTranscripts = recentMatchingFiles(
            root: home.appendingPathComponent(".gemini/antigravity-cli/brain"),
            filename: "transcript.jsonl",
            maxDepth: 4,
            maxCount: 8,
            maxAgeSeconds: 24 * 3600,
            now: now
        )
        var agyTranscriptSessions: [SessionSnapshot] = []
        for transcriptURL in recentAgyTranscripts {
            let convID = transcriptURL
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .lastPathComponent
            if let session = readCachedSession(url: transcriptURL, cache: &updatedCache, parser: { data, modDate in
                let text = String(data: data, encoding: .utf8) ?? ""
                return TelemetryParsers.parseAntigravityTranscriptSession(
                    conversationID: convID,
                    lines: text.components(separatedBy: .newlines),
                    fallbackModel: configuredAgyModel,
                    fileModifiedAt: modDate,
                    now: now
                )
            }) {
                agyTranscriptSessions.append(session)
            }
        }

        if let mergedAgy = TelemetryParsers.mergeAntigravitySessions(
            liveSnapshots: liveAgySnapshots,
            transcriptSessions: agyTranscriptSessions,
            configuredModel: configuredAgyModel,
            now: now
        ) {
            result[.antigravity] = mergedAgy
        }

        // 2. Claude Code: live hook + up to 4 recent project transcripts (14d window)
        let recentClaudeFiles = recentMatchingFiles(
            root: home.appendingPathComponent(".claude/projects"),
            pathExtension: "jsonl",
            maxDepth: 3,
            maxCount: 4,
            maxAgeSeconds: 14 * 86_400,
            now: now
        )
        var claudeSessions: [SessionSnapshot] = []
        for fileURL in recentClaudeFiles {
            let sid = fileURL.deletingPathExtension().lastPathComponent
            if let sess = readCachedSession(url: fileURL, cache: &updatedCache, parser: { data, modDate in
                let text = String(data: data, encoding: .utf8) ?? ""
                return TelemetryParsers.parseClaudeTranscriptSession(
                    sessionID: sid,
                    lines: text.components(separatedBy: .newlines),
                    fileModifiedAt: modDate,
                    now: now
                )
            }) {
                claudeSessions.append(sess)
            }
        }

        if var claudeLive = readCachedSnapshot(url: claudeLiveURL, cache: &updatedCache, parser: { data, modDate in
            TelemetryParsers.parseClaudeStatusLine(data: data, now: modDate)
        }), now.timeIntervalSince(claudeLive.lastUpdated ?? .distantPast) <= 3600 {
            var merged = claudeLive.sessions
            for sess in claudeSessions where !merged.contains(where: { $0.id == sess.id }) {
                merged.append(sess)
            }
            claudeLive.sessions = merged
            result[.claude] = claudeLive
        } else if let lead = claudeSessions.first {
            result[.claude] = ProviderSnapshot(
                provider: .claude,
                isRunning: false,
                activityState: lead.activityState,
                modelName: lead.modelName,
                workspaceName: lead.workspaceName,
                tokens: lead.tokens,
                lastUpdated: lead.lastUpdated,
                sourceDescription: claudeSessions.count > 1 ? "Transcripts (\(claudeSessions.count) sessions)" : "Project transcript",
                sessions: claudeSessions
            )
        }

        // 3. Codex: up to 4 recent rollout-*.jsonl sessions (14d window so 5h/7d rate limits stay visible)
        let recentCodexFiles = recentMatchingFiles(
            root: home.appendingPathComponent(".codex/sessions"),
            pathExtension: "jsonl",
            maxDepth: 5,
            maxCount: 4,
            maxAgeSeconds: 14 * 86_400,
            now: now
        )
        var codexLead: ProviderSnapshot?
        var codexSessions: [SessionSnapshot] = []
        for fileURL in recentCodexFiles {
            let sid = fileURL.deletingPathExtension().lastPathComponent
            if let snap = readCachedSnapshot(url: fileURL, cache: &updatedCache, parser: { data, modDate in
                let text = String(data: data, encoding: .utf8) ?? ""
                return TelemetryParsers.parseCodexSessionTranscript(
                    lines: text.components(separatedBy: .newlines),
                    sessionID: sid,
                    fileModifiedAt: modDate,
                    now: now
                )
            }) {
                if codexLead == nil {
                    codexLead = snap
                }
                codexSessions.append(contentsOf: snap.sessions)
            }
        }
        if var lead = codexLead {
            lead.sessions = codexSessions
            result[.codex] = lead
        }

        return ScanOutput(snapshots: result, updatedCache: updatedCache)
    }

    private nonisolated static func readCachedSnapshot(
        url: URL,
        cache: inout [URL: CachedParsedValue],
        parser: (Data, Date) -> ProviderSnapshot?
    ) -> ProviderSnapshot? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let modDate = attrs[.modificationDate] as? Date,
              let size = (attrs[.size] as? NSNumber)?.uint64Value else {
            return nil
        }

        if let existing = cache[url], existing.modifiedAt == modDate, existing.size == size, existing.snapshot != nil {
            return existing.snapshot
        }

        guard let data = try? Data(contentsOf: url) else {
            return nil
        }
        let parsed = parser(data, modDate)
        cache[url] = CachedParsedValue(modifiedAt: modDate, size: size, snapshot: parsed, session: nil)
        return parsed
    }

    private nonisolated static func readCachedSession(
        url: URL,
        cache: inout [URL: CachedParsedValue],
        parser: (Data, Date) -> SessionSnapshot?
    ) -> SessionSnapshot? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let modDate = attrs[.modificationDate] as? Date,
              let size = (attrs[.size] as? NSNumber)?.uint64Value else {
            return nil
        }

        if let existing = cache[url], existing.modifiedAt == modDate, existing.size == size, existing.session != nil {
            return existing.session
        }

        guard let data = try? Data(contentsOf: url) else {
            return nil
        }
        let parsed = parser(data, modDate)
        cache[url] = CachedParsedValue(modifiedAt: modDate, size: size, snapshot: nil, session: parsed)
        return parsed
    }

    private nonisolated static func recentMatchingFiles(
        root: URL,
        filename: String? = nil,
        pathExtension: String? = nil,
        maxDepth: Int,
        maxCount: Int,
        maxAgeSeconds: TimeInterval,
        now: Date = Date()
    ) -> [URL] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return [] }
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsPackageDescendants]
        ) else {
            return []
        }

        let rootComponents = root.pathComponents.count
        var matches: [(url: URL, modDate: Date)] = []

        for case let fileURL as URL in enumerator {
            let depth = fileURL.pathComponents.count - rootComponents
            if depth > maxDepth {
                enumerator.skipDescendants()
                continue
            }
            if let filename, fileURL.lastPathComponent != filename {
                continue
            }
            if let pathExtension, fileURL.pathExtension != pathExtension {
                continue
            }
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
                  values.isRegularFile == true,
                  let modDate = values.contentModificationDate,
                  now.timeIntervalSince(modDate) <= maxAgeSeconds else {
                continue
            }
            matches.append((fileURL, modDate))
        }

        matches.sort { $0.modDate > $1.modDate }
        return Array(matches.prefix(maxCount).map(\.url))
    }
}
