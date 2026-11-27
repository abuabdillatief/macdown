import Foundation

enum TelemetryParsers {
    private static let isoFormatterWithFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let isoFormatterBasic: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static func parseISO8601(_ string: String?) -> Date? {
        guard let string, !string.isEmpty else { return nil }
        return isoFormatterWithFractional.date(from: string) ?? isoFormatterBasic.date(from: string)
    }

    // MARK: - Antigravity StatusLine JSON

    static func parseAntigravityStatusLine(data: Data, now: Date = Date()) -> ProviderSnapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        var modelName: String?
        var effortLevel: String?

        if let modelDict = root["model"] as? [String: Any] {
            modelName = (modelDict["display_name"] as? String) ?? (modelDict["id"] as? String)
            effortLevel = modelDict["effort"] as? String
        } else if let modelString = root["model"] as? String {
            modelName = modelString
        }

        let ctx = root["context_window"] as? [String: Any]
        let currentUsage = ctx?["current_usage"] as? [String: Any]
        let totalIn = intValue(ctx?["total_input_tokens"]) ?? 0
        let totalOut = intValue(ctx?["total_output_tokens"]) ?? 0
        let cached = intValue(currentUsage?["cache_read_input_tokens"]) ?? 0
        let ctxSize = intValue(ctx?["context_window_size"])
        let ctxUsedPercent = doubleValue(ctx?["used_percentage"])

        let tokens = TokenUsage(
            inputTokens: totalIn,
            outputTokens: totalOut,
            cachedTokens: cached,
            contextUsedPercent: ctxUsedPercent,
            contextWindowSize: (ctxSize ?? 0) > 0 ? ctxSize : nil
        )

        var quotas: [QuotaBucket] = []
        if let quotaDict = root["quota"] as? [String: Any] {
            for key in quotaDict.keys.sorted() {
                guard let bucketObj = quotaDict[key] as? [String: Any] else { continue }
                let remainingFraction = doubleValue(bucketObj["remaining_fraction"])
                let remainingAmount = doubleValue(bucketObj["remaining_amount"])
                let rawResetDate = parseISO8601(bucketObj["reset_time"] as? String)
                // Ignore epoch placeholder dates (e.g. 1970-01-01T00:00:00Z when quota is 100% unused).
                let resetDate = rawResetDate.flatMap { $0.timeIntervalSince1970 > 946_684_800 ? $0 : nil }
                let rawResetSeconds = intValue(bucketObj["reset_in_seconds"])
                let resetInSeconds = rawResetSeconds.flatMap { $0 > 0 ? $0 : nil }
                let disabled = (bucketObj["disabled"] as? Bool) ?? false

                let remainingPercent: Double?
                let usedPercent: Double?
                if let frac = remainingFraction {
                    let clamped = min(max(frac, 0.0), 1.0)
                    remainingPercent = clamped * 100.0
                    usedPercent = (1.0 - clamped) * 100.0
                } else {
                    remainingPercent = nil
                    usedPercent = nil
                }

                let parsedMeta = parseAntigravityQuotaBucketKey(key)
                quotas.append(QuotaBucket(
                    id: key,
                    label: parsedMeta.displayLabel,
                    family: parsedMeta.family,
                    windowLabel: parsedMeta.windowLabel,
                    usedPercent: usedPercent,
                    remainingPercent: remainingPercent,
                    remainingAmount: remainingAmount,
                    resetDate: resetDate,
                    resetInSeconds: resetInSeconds,
                    isDisabled: disabled
                ))
            }
            quotas = sortAntigravityQuotas(quotas)
        }

        let agentStateRaw = (root["agent_state"] as? String) ?? "idle"
        let activityState = mapAntigravityState(agentStateRaw)

        let workspaceObj = root["workspace"] as? [String: Any]
        let projectDir = (workspaceObj?["project_dir"] as? String)
            ?? (workspaceObj?["current_dir"] as? String)
            ?? (root["cwd"] as? String)
        let workspaceName = projectDir.map { URL(fileURLWithPath: $0).lastPathComponent }

        let costObj = root["cost"] as? [String: Any]
        let totalUSD = doubleValue(costObj?["total_usd"])
        let conversationTitle = root["conversation_title"] as? String
        let convID = ((root["conversation_id"] as? String)?.isEmpty == false ? (root["conversation_id"] as? String) : nil)
            ?? ((root["session_id"] as? String)?.isEmpty == false ? (root["session_id"] as? String) : nil)
            ?? "default"

        let session = SessionSnapshot(
            id: convID,
            provider: .antigravity,
            modelName: modelName ?? "Gemini",
            effortLevel: effortLevel,
            workspaceName: workspaceName,
            conversationTitle: conversationTitle,
            activityState: activityState,
            tokens: tokens,
            estimatedCostUSD: totalUSD,
            lastUpdated: now,
            isLive: true
        )

        return ProviderSnapshot(
            provider: .antigravity,
            isRunning: true,
            isFrontmostApp: false,
            activityState: activityState,
            modelName: modelName,
            effortLevel: effortLevel,
            accountEmail: root["email"] as? String,
            planTier: root["plan_tier"] as? String,
            workspaceName: workspaceName,
            conversationTitle: conversationTitle,
            tokens: tokens,
            quotas: quotas,
            estimatedCostUSD: totalUSD,
            lastUpdated: now,
            sourceDescription: "Live statusLine hook",
            sessions: [session]
        )
    }

    static func parseAntigravityQuotaBucketKey(
        _ key: String
    ) -> (family: QuotaFamily, windowLabel: String, displayLabel: String) {
        let lower = key.lowercased()

        let family: QuotaFamily
        if lower.contains("claude") || lower.contains("anthropic")
            || lower.contains("opus") || lower.contains("sonnet") || lower.contains("haiku")
            || lower.hasPrefix("3p") || lower.contains("3p-") || lower.contains("3p_") {
            family = .claude
        } else if lower.contains("gemini") || lower.contains("neon") || lower.contains("hydrogen")
            || lower.contains("carbon") || lower.contains("argon") || lower.contains("flash")
            || lower.contains("pro") {
            family = .gemini
        } else {
            family = .other
        }

        let windowLabel: String
        if lower.contains("5h") || lower.contains("five") || lower.contains("5_hour")
            || lower.contains("5-hour") || lower.contains("300m") {
            windowLabel = "5h"
        } else if lower.contains("weekly") || lower.contains("7d") || lower.contains("seven") || lower.contains("week") {
            windowLabel = "Weekly"
        } else if lower.contains("daily") || lower.contains("24h") || lower.contains("day") {
            windowLabel = "Daily"
        } else if lower.contains("hourly") || lower.contains("1h") {
            windowLabel = "1h"
        } else {
            let cleaned = key
                .replacingOccurrences(of: "-", with: " ")
                .replacingOccurrences(of: "_", with: " ")
                .capitalized
            windowLabel = cleaned.isEmpty ? "Quota" : cleaned
        }

        var prefix = family.displayName
        if family == .gemini {
            if lower.contains("flash") {
                prefix = "Gemini Flash"
            } else if lower.contains("pro") {
                prefix = "Gemini Pro"
            }
        }

        let displayLabel: String
        if family == .other {
            displayLabel = windowLabel
        } else {
            displayLabel = "\(prefix) · \(windowLabel)"
        }

        return (family, windowLabel, displayLabel)
    }

    private static func sortAntigravityQuotas(_ quotas: [QuotaBucket]) -> [QuotaBucket] {
        func familyRank(_ f: QuotaFamily) -> Int {
            switch f {
            case .gemini: return 0
            case .claude: return 1
            case .codex: return 2
            case .other: return 3
            }
        }
        func windowRank(_ w: String) -> Int {
            switch w.lowercased() {
            case "1h": return 0
            case "5h": return 1
            case "daily": return 2
            case "weekly", "7d": return 3
            default: return 4
            }
        }
        return quotas.sorted { lhs, rhs in
            let fl = familyRank(lhs.family)
            let fr = familyRank(rhs.family)
            if fl != fr { return fl < fr }
            let wl = windowRank(lhs.windowLabel)
            let wr = windowRank(rhs.windowLabel)
            if wl != wr { return wl < wr }
            return lhs.label.localizedCaseInsensitiveCompare(rhs.label) == .orderedAscending
        }
    }

    // MARK: - Antigravity Transcript Fallback & Multi-Session Merging

    static func parseAntigravityTranscriptSession(
        conversationID: String,
        lines: [String],
        fallbackModel: String? = nil,
        fileModifiedAt: Date? = nil,
        now: Date = Date()
    ) -> SessionSnapshot? {
        var totalIn = 0
        var totalOut = 0
        var lastCache = 0
        var latestModel: String?
        var latestTimestamp: Date?
        var sawUsage = false

        for line in lines where !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }

            if let model = obj["model"] as? String, !model.isEmpty {
                latestModel = model
            }
            if let ts = parseISO8601(obj["created_at"] as? String) ?? parseISO8601(obj["timestamp"] as? String) {
                latestTimestamp = ts
            }

            let inTok = intValue(obj["input_tokens"])
            let outTok = intValue(obj["output_tokens"])
            let cacheTok = intValue(obj["cache_read_tokens"]) ?? intValue(obj["cache_read_input_tokens"])

            if inTok != nil || outTok != nil {
                sawUsage = true
                totalIn += inTok ?? 0
                totalOut += outTok ?? 0
                if let cacheTok {
                    lastCache = cacheTok
                }
            }
        }

        guard sawUsage || latestModel != nil else {
            return nil
        }

        let effectiveTimestamp = latestTimestamp ?? fileModifiedAt
        let formattedModel = formatAntigravityModelID(latestModel ?? fallbackModel) ?? "Gemini"
        let isRecentlyActive = fileModifiedAt.map { now.timeIntervalSince($0) < 25 } ?? false

        return SessionSnapshot(
            id: conversationID,
            provider: .antigravity,
            modelName: formattedModel,
            activityState: isRecentlyActive ? .working : .idle,
            tokens: TokenUsage(
                inputTokens: totalIn,
                outputTokens: totalOut,
                cachedTokens: lastCache
            ),
            lastUpdated: effectiveTimestamp,
            isLive: false
        )
    }

    static func parseAntigravityTranscript(lines: [String], fallbackModel: String? = nil) -> ProviderSnapshot? {
        guard let session = parseAntigravityTranscriptSession(
            conversationID: "transcript",
            lines: lines,
            fallbackModel: fallbackModel
        ) else {
            return nil
        }

        return ProviderSnapshot(
            provider: .antigravity,
            isRunning: false,
            isFrontmostApp: false,
            activityState: session.activityState,
            modelName: session.modelName,
            tokens: session.tokens,
            lastUpdated: session.lastUpdated,
            sourceDescription: "Transcript fallback",
            sessions: [session]
        )
    }

    static func mergeAntigravitySessions(
        liveSnapshots: [ProviderSnapshot],
        transcriptSessions: [SessionSnapshot],
        configuredModel: String?,
        now: Date = Date()
    ) -> ProviderSnapshot? {
        var sessionsByID: [String: SessionSnapshot] = [:]

        for transcript in transcriptSessions {
            sessionsByID[transcript.id] = transcript
        }

        for liveSnap in liveSnapshots {
            for session in liveSnap.sessions {
                sessionsByID[session.id] = session
            }
        }

        let sortedSessions = sessionsByID.values.sorted { lhs, rhs in
            if lhs.activityState.isActive != rhs.activityState.isActive {
                return lhs.activityState.isActive
            }
            if lhs.isLive != rhs.isLive {
                return lhs.isLive
            }
            return (lhs.lastUpdated ?? .distantPast) > (rhs.lastUpdated ?? .distantPast)
        }

        let newestLive = liveSnapshots.sorted {
            ($0.lastUpdated ?? .distantPast) > ($1.lastUpdated ?? .distantPast)
        }.first

        if let lead = sortedSessions.first {
            let sourceDesc: String
            if !liveSnapshots.isEmpty {
                sourceDesc = sortedSessions.count > 1
                    ? "Live hooks (\(sortedSessions.count) sessions)"
                    : "Live statusLine hook"
            } else {
                sourceDesc = sortedSessions.count > 1
                    ? "Transcripts (\(sortedSessions.count) sessions)"
                    : "Transcript fallback"
            }

            return ProviderSnapshot(
                provider: .antigravity,
                isRunning: !liveSnapshots.isEmpty || lead.activityState.isActive,
                isFrontmostApp: false,
                activityState: lead.activityState,
                modelName: lead.modelName,
                effortLevel: lead.effortLevel,
                accountEmail: newestLive?.accountEmail,
                planTier: newestLive?.planTier,
                workspaceName: lead.workspaceName,
                conversationTitle: lead.conversationTitle,
                tokens: lead.tokens,
                quotas: newestLive?.quotas ?? [],
                estimatedCostUSD: newestLive?.estimatedCostUSD,
                lastUpdated: lead.lastUpdated ?? newestLive?.lastUpdated,
                sourceDescription: sourceDesc,
                sessions: sortedSessions
            )
        }

        if let configuredModel {
            return ProviderSnapshot(
                provider: .antigravity,
                activityState: .idle,
                modelName: configuredModel,
                sourceDescription: "settings.json"
            )
        }

        return nil
    }

    // MARK: - Claude StatusLine & Transcript

    static func parseClaudeStatusLine(data: Data, now: Date = Date()) -> ProviderSnapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        var modelName: String?
        if let modelDict = root["model"] as? [String: Any] {
            modelName = (modelDict["display_name"] as? String) ?? (modelDict["id"] as? String)
        } else if let modelStr = root["model"] as? String {
            modelName = modelStr
        }

        var effortLevel: String?
        if let effortDict = root["effort"] as? [String: Any] {
            effortLevel = effortDict["level"] as? String
        } else if let effortStr = root["effort"] as? String {
            effortLevel = effortStr
        }

        let ctx = root["context_window"] as? [String: Any]
        let totalIn = intValue(ctx?["total_input_tokens"]) ?? 0
        let totalOut = intValue(ctx?["total_output_tokens"]) ?? 0
        let ctxSize = intValue(ctx?["context_window_size"])
        let ctxUsed = doubleValue(ctx?["used_percentage"])

        var quotas: [QuotaBucket] = []
        if let rateLimits = root["rate_limits"] as? [String: Any] {
            if let five = rateLimits["five_hour"] as? [String: Any],
               let used = doubleValue(five["used_percentage"]) {
                let resetsAt = dateFromUnixTimestamp(five["resets_at"])
                quotas.append(QuotaBucket(
                    id: "five_hour",
                    label: "5h window",
                    family: .claude,
                    windowLabel: "5h",
                    usedPercent: clampPercent(used),
                    remainingPercent: clampPercent(100.0 - used),
                    resetDate: resetsAt
                ))
            }
            if let seven = rateLimits["seven_day"] as? [String: Any],
               let used = doubleValue(seven["used_percentage"]) {
                let resetsAt = dateFromUnixTimestamp(seven["resets_at"])
                quotas.append(QuotaBucket(
                    id: "seven_day",
                    label: "7d window",
                    family: .claude,
                    windowLabel: "7d",
                    usedPercent: clampPercent(used),
                    remainingPercent: clampPercent(100.0 - used),
                    resetDate: resetsAt
                ))
            }
        }

        let workspaceObj = root["workspace"] as? [String: Any]
        let projectDir = (workspaceObj?["project_dir"] as? String)
            ?? (workspaceObj?["current_dir"] as? String)
            ?? (root["cwd"] as? String)
        let workspaceName = projectDir.map { URL(fileURLWithPath: $0).lastPathComponent }

        let tokens = TokenUsage(
            inputTokens: totalIn,
            outputTokens: totalOut,
            contextUsedPercent: ctxUsed,
            contextWindowSize: (ctxSize ?? 0) > 0 ? ctxSize : nil
        )
        let sessionID = (root["session_id"] as? String) ?? "live"
        let session = SessionSnapshot(
            id: sessionID,
            provider: .claude,
            modelName: modelName ?? "Claude",
            effortLevel: effortLevel,
            workspaceName: workspaceName,
            activityState: .idle,
            tokens: tokens,
            lastUpdated: now,
            isLive: true
        )

        return ProviderSnapshot(
            provider: .claude,
            isRunning: true,
            isFrontmostApp: false,
            activityState: .idle,
            modelName: modelName,
            effortLevel: effortLevel,
            workspaceName: workspaceName,
            tokens: tokens,
            quotas: quotas,
            lastUpdated: now,
            sourceDescription: "Live statusLine hook",
            sessions: [session]
        )
    }

    static func parseClaudeTranscriptSession(
        sessionID: String,
        lines: [String],
        fileModifiedAt: Date? = nil,
        now: Date = Date()
    ) -> SessionSnapshot? {
        var totalIn = 0
        var totalOut = 0
        var lastCached = 0
        var latestModel: String?
        var latestCwd: String?
        var latestTimestamp: Date?
        var sawUsage = false

        for line in lines where !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }

            if let ts = parseISO8601(obj["timestamp"] as? String) {
                latestTimestamp = ts
            }
            if let cwd = obj["cwd"] as? String, !cwd.isEmpty {
                latestCwd = cwd
            }
            if let msg = obj["message"] as? [String: Any] {
                if let model = msg["model"] as? String, !model.isEmpty {
                    latestModel = model
                }
                if let usage = msg["usage"] as? [String: Any] {
                    sawUsage = true
                    totalIn += intValue(usage["input_tokens"]) ?? 0
                    totalOut += intValue(usage["output_tokens"]) ?? 0
                    lastCached = intValue(usage["cache_read_input_tokens"]) ?? lastCached
                }
            }
        }

        guard sawUsage || latestModel != nil else {
            return nil
        }

        let isRecentlyActive = fileModifiedAt.map { now.timeIntervalSince($0) < 25 } ?? false
        return SessionSnapshot(
            id: sessionID,
            provider: .claude,
            modelName: latestModel ?? "Claude",
            workspaceName: latestCwd.map { URL(fileURLWithPath: $0).lastPathComponent },
            activityState: isRecentlyActive ? .working : .idle,
            tokens: TokenUsage(
                inputTokens: totalIn,
                outputTokens: totalOut,
                cachedTokens: lastCached
            ),
            lastUpdated: latestTimestamp ?? fileModifiedAt,
            isLive: false
        )
    }

    static func parseClaudeProjectTranscript(lines: [String]) -> ProviderSnapshot? {
        guard let session = parseClaudeTranscriptSession(sessionID: "transcript", lines: lines) else {
            return nil
        }
        return ProviderSnapshot(
            provider: .claude,
            isRunning: false,
            isFrontmostApp: false,
            activityState: session.activityState,
            modelName: session.modelName,
            workspaceName: session.workspaceName,
            tokens: session.tokens,
            lastUpdated: session.lastUpdated,
            sourceDescription: "Project transcript",
            sessions: [session]
        )
    }

    // MARK: - Codex Session Transcript

    static func parseCodexSessionTranscript(
        lines: [String],
        sessionID: String = "codex-latest",
        fileModifiedAt: Date? = nil,
        now: Date = Date()
    ) -> ProviderSnapshot? {
        var latestModel: String?
        var latestCwd: String?
        var latestTimestamp: Date?
        var totalIn = 0
        var totalOut = 0
        var totalCached = 0
        var lastTotalTokens = 0
        var modelContextWindow: Int?
        var quotas: [QuotaBucket] = []
        var sawData = false

        for line in lines where !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }

            if let ts = parseISO8601(obj["timestamp"] as? String) {
                latestTimestamp = ts
            }

            let type = obj["type"] as? String
            guard let payload = obj["payload"] as? [String: Any] else { continue }

            if type == "turn_context" {
                if let model = payload["model"] as? String, !model.isEmpty {
                    latestModel = model
                    sawData = true
                }
                if let cwd = payload["cwd"] as? String, !cwd.isEmpty {
                    latestCwd = cwd
                }
            } else if type == "session_meta" {
                if let cwd = payload["cwd"] as? String, !cwd.isEmpty {
                    latestCwd = cwd
                }
            } else if type == "event_msg", (payload["type"] as? String) == "token_count" {
                sawData = true
                if let info = payload["info"] as? [String: Any] {
                    if let totalUsage = info["total_token_usage"] as? [String: Any] {
                        totalIn = intValue(totalUsage["input_tokens"]) ?? totalIn
                        totalOut = intValue(totalUsage["output_tokens"]) ?? totalOut
                        totalCached = intValue(totalUsage["cached_input_tokens"]) ?? totalCached
                    }
                    if let lastUsage = info["last_token_usage"] as? [String: Any] {
                        lastTotalTokens = intValue(lastUsage["total_tokens"])
                            ?? ((intValue(lastUsage["input_tokens"]) ?? 0) + (intValue(lastUsage["output_tokens"]) ?? 0))
                    }
                    if let ctxWindow = intValue(info["model_context_window"]), ctxWindow > 0 {
                        modelContextWindow = ctxWindow
                    }
                }

                if let rateLimits = payload["rate_limits"] as? [String: Any] {
                    var parsedQuotas: [QuotaBucket] = []
                    if let primary = rateLimits["primary"] as? [String: Any],
                       let used = doubleValue(primary["used_percent"]) {
                        let minutes = intValue(primary["window_minutes"]) ?? 300
                        let winShort = formatCodexShortWindow(minutes)
                        parsedQuotas.append(QuotaBucket(
                            id: "primary",
                            label: "\(winShort) window",
                            family: .codex,
                            windowLabel: winShort,
                            usedPercent: clampPercent(used),
                            remainingPercent: clampPercent(100.0 - used),
                            resetDate: dateFromUnixTimestamp(primary["resets_at"])
                        ))
                    }
                    if let secondary = rateLimits["secondary"] as? [String: Any],
                       let used = doubleValue(secondary["used_percent"]) {
                        let minutes = intValue(secondary["window_minutes"]) ?? 10080
                        let winShort = formatCodexShortWindow(minutes)
                        parsedQuotas.append(QuotaBucket(
                            id: "secondary",
                            label: "\(winShort) window",
                            family: .codex,
                            windowLabel: winShort,
                            usedPercent: clampPercent(used),
                            remainingPercent: clampPercent(100.0 - used),
                            resetDate: dateFromUnixTimestamp(secondary["resets_at"])
                        ))
                    }
                    if !parsedQuotas.isEmpty {
                        quotas = parsedQuotas
                    }
                }
            }
        }

        guard sawData else { return nil }

        let contextPercent: Double?
        if let modelContextWindow, modelContextWindow > 0, lastTotalTokens > 0 {
            contextPercent = clampPercent((Double(lastTotalTokens) / Double(modelContextWindow)) * 100.0)
        } else {
            contextPercent = nil
        }

        let tokens = TokenUsage(
            inputTokens: totalIn,
            outputTokens: totalOut,
            cachedTokens: totalCached,
            contextUsedPercent: contextPercent,
            contextWindowSize: modelContextWindow
        )
        let workspaceName = latestCwd.map { URL(fileURLWithPath: $0).lastPathComponent }
        let isRecentlyActive = fileModifiedAt.map { now.timeIntervalSince($0) < 25 } ?? false

        let session = SessionSnapshot(
            id: sessionID,
            provider: .codex,
            modelName: latestModel ?? "Codex",
            workspaceName: workspaceName,
            activityState: isRecentlyActive ? .working : .idle,
            tokens: tokens,
            lastUpdated: latestTimestamp ?? fileModifiedAt,
            isLive: false
        )

        return ProviderSnapshot(
            provider: .codex,
            isRunning: false,
            isFrontmostApp: false,
            activityState: session.activityState,
            modelName: latestModel,
            workspaceName: workspaceName,
            tokens: tokens,
            quotas: quotas,
            lastUpdated: session.lastUpdated,
            sourceDescription: "Session rollout log",
            sessions: [session]
        )
    }

    // MARK: - Active Provider Selection

    static func resolveActiveProvider(
        snapshots: [AIProviderKind: ProviderSnapshot],
        frontmostBundleID: String?,
        pinnedProvider: AIProviderKind?,
        now: Date = Date()
    ) -> AIProviderKind {
        if let pinnedProvider {
            return pinnedProvider
        }

        if let frontmostBundleID {
            switch frontmostBundleID {
            case "com.google.antigravity":
                return .antigravity
            case "com.openai.codex":
                return .codex
            case "com.openai.chat":
                return .chatgptApp
            case "com.anthropic.claudefordesktop":
                return .claude
            default:
                break
            }
        }

        let recentWorkThreshold: TimeInterval = 5 * 60
        let activelyWorking = snapshots.values
            .filter { $0.activityState.isActive }
            .filter { snapshot in
                guard let updated = snapshot.lastUpdated else { return snapshot.isRunning }
                return now.timeIntervalSince(updated) <= recentWorkThreshold
            }
            .sorted { ($0.lastUpdated ?? .distantPast) > ($1.lastUpdated ?? .distantPast) }

        if let working = activelyWorking.first {
            return working.provider
        }

        let recentThreshold: TimeInterval = 10 * 60
        let recentlyUpdated = snapshots.values
            .filter { snapshot in
                guard let updated = snapshot.lastUpdated else { return false }
                return now.timeIntervalSince(updated) <= recentThreshold
            }
            .sorted { ($0.lastUpdated ?? .distantPast) > ($1.lastUpdated ?? .distantPast) }

        if let recent = recentlyUpdated.first {
            return recent.provider
        }

        if let running = AIProviderKind.allCases.first(where: { snapshots[$0]?.isRunning == true }) {
            return running
        }

        return .antigravity
    }

    // MARK: - Helpers

    private static func mapAntigravityState(_ raw: String) -> AgentActivityState {
        switch raw.lowercased() {
        case "working": return .working
        case "tool_use": return .toolUse
        case "reviewing": return .reviewing
        case "authenticating": return .authenticating
        case "initializing": return .initializing
        case "error": return .error
        default: return .idle
        }
    }

    private static func formatCodexShortWindow(_ minutes: Int) -> String {
        if minutes == 10_080 { return "7d" }
        if minutes % 1_440 == 0 { return "\(minutes / 1_440)d" }
        if minutes % 60 == 0 { return "\(minutes / 60)h" }
        return "\(minutes)m"
    }

    private static func formatAntigravityModelID(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        if raw.contains(" ") { return raw }
        return raw
            .split(separator: "-")
            .map { part in
                if part.allSatisfy({ $0.isNumber || $0 == "." }) {
                    return String(part)
                }
                return part.prefix(1).uppercased() + part.dropFirst()
            }
            .joined(separator: " ")
    }

    private static func intValue(_ any: Any?) -> Int? {
        if let int = any as? Int { return int }
        if let double = any as? Double { return Int(double) }
        if let num = any as? NSNumber { return num.intValue }
        return nil
    }

    private static func doubleValue(_ any: Any?) -> Double? {
        if let double = any as? Double { return double }
        if let int = any as? Int { return Double(int) }
        if let num = any as? NSNumber { return num.doubleValue }
        return nil
    }

    private static func dateFromUnixTimestamp(_ any: Any?) -> Date? {
        if let seconds = doubleValue(any), seconds > 0 {
            return Date(timeIntervalSince1970: seconds)
        }
        if let str = any as? String, let iso = parseISO8601(str) {
            return iso
        }
        return nil
    }

    private static func clampPercent(_ value: Double) -> Double {
        min(max(value, 0.0), 100.0)
    }
}
