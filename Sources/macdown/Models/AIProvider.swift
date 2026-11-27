import Foundation
import SwiftUI

enum AIProviderKind: String, CaseIterable, Identifiable, Codable, Hashable {
    case antigravity
    case claude
    case codex
    case chatgptApp

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .antigravity: return "Antigravity"
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .chatgptApp: return "ChatGPT"
        }
    }

    var shortName: String {
        switch self {
        case .antigravity: return "AGY"
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .chatgptApp: return "ChatGPT"
        }
    }

    var symbolName: String {
        switch self {
        case .antigravity: return "hexagon.fill"
        case .claude: return "asterisk"
        case .codex: return "terminal"
        case .chatgptApp: return "bubble.left.and.bubble.right"
        }
    }

    var accentColor: Color {
        switch self {
        case .antigravity: return Color(red: 0.28, green: 0.65, blue: 1.0)
        case .claude: return Color(red: 0.90, green: 0.52, blue: 0.30)
        case .codex: return Color(red: 0.24, green: 0.84, blue: 0.64)
        case .chatgptApp: return Color(red: 0.50, green: 0.88, blue: 0.68)
        }
    }
}

enum AgentActivityState: String, Codable, Equatable {
    case idle
    case working
    case toolUse
    case reviewing
    case authenticating
    case initializing
    case error
    case offline

    var isActive: Bool {
        switch self {
        case .working, .toolUse, .reviewing, .authenticating, .initializing:
            return true
        case .idle, .error, .offline:
            return false
        }
    }

    var displayLabel: String {
        switch self {
        case .idle: return "Idle"
        case .working: return "Thinking"
        case .toolUse: return "Running tool"
        case .reviewing: return "Reviewing"
        case .authenticating: return "Auth"
        case .initializing: return "Starting"
        case .error: return "Error"
        case .offline: return "Offline"
        }
    }
}

enum QuotaFamily: String, Codable, CaseIterable, Equatable {
    case gemini
    case claude
    case codex
    case other

    var displayName: String {
        switch self {
        case .gemini: return "Gemini"
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .other: return "Quota"
        }
    }

    var accentColor: Color {
        switch self {
        case .gemini: return Color(red: 0.28, green: 0.68, blue: 1.0)
        case .claude: return Color(red: 0.94, green: 0.54, blue: 0.32)
        case .codex: return Color(red: 0.24, green: 0.84, blue: 0.64)
        case .other: return Color(red: 0.58, green: 0.72, blue: 1.0)
        }
    }
}

struct QuotaBucket: Identifiable, Codable, Equatable {
    let id: String
    let label: String
    let family: QuotaFamily
    let windowLabel: String
    /// Percentage used (0...100), nil when only remaining_amount is provided.
    let usedPercent: Double?
    /// Percentage remaining (0...100), nil when only remaining_amount is provided.
    let remainingPercent: Double?
    /// Optional raw remaining amount (when backend reports count instead of fraction).
    let remainingAmount: Double?
    let resetDate: Date?
    let resetInSeconds: Int?
    let isDisabled: Bool

    init(
        id: String,
        label: String,
        family: QuotaFamily = .other,
        windowLabel: String = "",
        usedPercent: Double? = nil,
        remainingPercent: Double? = nil,
        remainingAmount: Double? = nil,
        resetDate: Date? = nil,
        resetInSeconds: Int? = nil,
        isDisabled: Bool = false
    ) {
        self.id = id
        self.label = label
        self.family = family
        self.windowLabel = windowLabel
        self.usedPercent = usedPercent
        self.remainingPercent = remainingPercent
        self.remainingAmount = remainingAmount
        self.resetDate = resetDate
        self.resetInSeconds = resetInSeconds
        self.isDisabled = isDisabled
    }

    func formattedResetCountdown(now: Date = Date()) -> String? {
        let seconds: Int?
        if let resetDate {
            seconds = max(0, Int(resetDate.timeIntervalSince(now)))
        } else {
            seconds = resetInSeconds
        }
        guard let seconds else { return nil }
        if seconds <= 60 { return "soon" }
        let days = seconds / 86_400
        let hours = (seconds % 86_400) / 3_600
        let mins = (seconds % 3_600) / 60
        if days > 0 {
            return "\(days)d \(hours)h"
        } else if hours > 0 {
            return "\(hours)h \(mins)m"
        } else {
            return "\(mins)m"
        }
    }
}

struct TokenUsage: Codable, Equatable {
    var inputTokens: Int
    var outputTokens: Int
    var cachedTokens: Int
    var contextUsedPercent: Double?
    var contextWindowSize: Int?

    init(
        inputTokens: Int = 0,
        outputTokens: Int = 0,
        cachedTokens: Int = 0,
        contextUsedPercent: Double? = nil,
        contextWindowSize: Int? = nil
    ) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cachedTokens = cachedTokens
        self.contextUsedPercent = contextUsedPercent
        self.contextWindowSize = contextWindowSize
    }

    var totalTokens: Int {
        inputTokens + outputTokens
    }

    static func formatCompact(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000.0)
        } else if count >= 1_000 {
            return String(format: "%.0fk", Double(count) / 1_000.0)
        }
        return "\(count)"
    }
}

struct SessionSnapshot: Identifiable, Equatable {
    let id: String
    let provider: AIProviderKind
    var modelName: String
    var effortLevel: String?
    var workspaceName: String?
    var conversationTitle: String?
    var activityState: AgentActivityState
    var tokens: TokenUsage
    var estimatedCostUSD: Double?
    var lastUpdated: Date?
    var isLive: Bool

    init(
        id: String,
        provider: AIProviderKind,
        modelName: String,
        effortLevel: String? = nil,
        workspaceName: String? = nil,
        conversationTitle: String? = nil,
        activityState: AgentActivityState = .idle,
        tokens: TokenUsage = TokenUsage(),
        estimatedCostUSD: Double? = nil,
        lastUpdated: Date? = nil,
        isLive: Bool = false
    ) {
        self.id = id
        self.provider = provider
        self.modelName = modelName
        self.effortLevel = effortLevel
        self.workspaceName = workspaceName
        self.conversationTitle = conversationTitle
        self.activityState = activityState
        self.tokens = tokens
        self.estimatedCostUSD = estimatedCostUSD
        self.lastUpdated = lastUpdated
        self.isLive = isLive
    }

    var shortModelBadge: String {
        let lower = modelName.lowercased()
        if lower.contains("neon") { return "Neon" }
        if lower.contains("hydrogen") { return "Hydrogen" }
        if lower.contains("carbon") { return "Carbon" }
        if lower.contains("argon") { return "Argon" }
        if lower.contains("flash") { return "Flash" }
        if lower.contains("3.1 pro") { return "3.1 Pro" }
        if lower.contains("opus") { return "Opus" }
        if lower.contains("sonnet") { return "Sonnet" }
        if lower.contains("haiku") { return "Haiku" }

        let cleaned = modelName
            .replacingOccurrences(of: "Gemini ", with: "G")
            .replacingOccurrences(of: "Claude ", with: "")
            .replacingOccurrences(of: " (Medium)", with: "")
            .replacingOccurrences(of: " (High)", with: "")
            .replacingOccurrences(of: " (Low)", with: "")
        if cleaned.count > 14 {
            return String(cleaned.prefix(13)) + "…"
        }
        return cleaned
    }

    var modelAccentColor: Color {
        let lower = modelName.lowercased()
        if lower.contains("neon") {
            return Color(red: 0.28, green: 0.68, blue: 1.0)
        }
        if lower.contains("hydrogen") {
            return Color(red: 0.20, green: 0.88, blue: 0.78)
        }
        if lower.contains("carbon") {
            return Color(red: 0.68, green: 0.48, blue: 1.0)
        }
        if lower.contains("argon") {
            return Color(red: 0.44, green: 0.54, blue: 1.0)
        }
        if lower.contains("flash") {
            return Color(red: 1.0, green: 0.74, blue: 0.25)
        }
        return provider.accentColor
    }
}

struct ProviderSnapshot: Identifiable, Equatable {
    var id: AIProviderKind { provider }
    let provider: AIProviderKind
    var isRunning: Bool
    var isFrontmostApp: Bool
    var activityState: AgentActivityState
    var modelName: String?
    var effortLevel: String?
    var accountEmail: String?
    var planTier: String?
    var workspaceName: String?
    var conversationTitle: String?
    var tokens: TokenUsage
    var quotas: [QuotaBucket]
    var estimatedCostUSD: Double?
    var lastUpdated: Date?
    var sourceDescription: String
    var sessions: [SessionSnapshot]

    init(
        provider: AIProviderKind,
        isRunning: Bool = false,
        isFrontmostApp: Bool = false,
        activityState: AgentActivityState = .offline,
        modelName: String? = nil,
        effortLevel: String? = nil,
        accountEmail: String? = nil,
        planTier: String? = nil,
        workspaceName: String? = nil,
        conversationTitle: String? = nil,
        tokens: TokenUsage = TokenUsage(),
        quotas: [QuotaBucket] = [],
        estimatedCostUSD: Double? = nil,
        lastUpdated: Date? = nil,
        sourceDescription: String = "",
        sessions: [SessionSnapshot] = []
    ) {
        self.provider = provider
        self.isRunning = isRunning
        self.isFrontmostApp = isFrontmostApp
        self.activityState = activityState
        self.modelName = modelName
        self.effortLevel = effortLevel
        self.accountEmail = accountEmail
        self.planTier = planTier
        self.workspaceName = workspaceName
        self.conversationTitle = conversationTitle
        self.tokens = tokens
        self.quotas = quotas
        self.estimatedCostUSD = estimatedCostUSD
        self.lastUpdated = lastUpdated
        self.sourceDescription = sourceDescription
        self.sessions = sessions
    }

    var activeSessionCount: Int {
        let activeOrLive = sessions.filter { $0.isLive || $0.activityState.isActive }.count
        if activeOrLive > 0 {
            return activeOrLive
        }
        return sessions.count
    }

    var primaryDisplayGaugePercent: Double? {
        if let firstQuota = quotas.first(where: { !$0.isDisabled }) {
            if provider == .antigravity, let remaining = firstQuota.remainingPercent {
                return remaining
            }
            if let used = firstQuota.usedPercent {
                return used
            }
            if let remaining = firstQuota.remainingPercent {
                return remaining
            }
        }
        return tokens.contextUsedPercent
    }

    var minimumRemainingQuotaPercent: Double? {
        quotas
            .filter { !$0.isDisabled }
            .compactMap { $0.remainingPercent }
            .min()
    }

    var shortModelLabel: String {
        if let leadSession = sessions.first {
            return leadSession.shortModelBadge
        }
        guard let raw = modelName?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return provider.shortName
        }
        let cleaned = raw
            .replacingOccurrences(of: "Gemini ", with: "G")
            .replacingOccurrences(of: "Claude ", with: "")
            .replacingOccurrences(of: " (Medium)", with: "")
            .replacingOccurrences(of: " (High)", with: "")
            .replacingOccurrences(of: " (Low)", with: "")
        if cleaned.count > 16 {
            return String(cleaned.prefix(15)) + "…"
        }
        return cleaned
    }
}

enum AccountAuthKind: String, Codable, Equatable {
    case googleOAuth
    case gcloudADC

    var badgeText: String {
        switch self {
        case .googleOAuth: return "OAuth"
        case .gcloudADC: return "GCP"
        }
    }
}

struct RememberedAccount: Identifiable, Codable, Equatable {
    let id: String
    var email: String
    var label: String?
    var planTier: String?
    var authKind: AccountAuthKind
    var gcloudConfigName: String?
    var lastSeen: Date

    var displayTitle: String {
        if let label, !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "\(label) (\(email))"
        }
        return email
    }
}

struct DesktopAppStatus: Identifiable, Equatable {
    let bundleID: String
    let name: String
    let provider: AIProviderKind
    let isRunning: Bool
    let isFrontmost: Bool

    var id: String { bundleID }
}
