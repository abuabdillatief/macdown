import Foundation

enum NotchDisplayStyle: String, CaseIterable, Identifiable, Codable {
    case alwaysFlush
    case adaptive
    case floatingIsland

    var id: String { rawValue }

    var label: String {
        switch self {
        case .alwaysFlush: return "Attached to Top Edge (All Monitors)"
        case .adaptive: return "Adaptive (Notch on built-in, Floating on external)"
        case .floatingIsland: return "Floating Island"
        }
    }
}

struct AppSettings: Codable, Equatable {
    var isNotchVisible: Bool = true
    var autoHideNotch: Bool = true
    var showTopBezelCap: Bool = true
    var showMediaCaptions: Bool = true
    var displayStyle: NotchDisplayStyle = .alwaysFlush
    var showOnAllMonitors: Bool = true
    var lowQuotaThresholdPercent: Double = 15.0
    var notificationsEnabled: Bool = true
    var expandOnHover: Bool = true
    var hoverDelayMs: Int = 40
    var launchAtLogin: Bool = false

    init(
        isNotchVisible: Bool = true,
        autoHideNotch: Bool = true,
        showTopBezelCap: Bool = true,
        showMediaCaptions: Bool = true,
        displayStyle: NotchDisplayStyle = .alwaysFlush,
        showOnAllMonitors: Bool = true,
        lowQuotaThresholdPercent: Double = 15.0,
        notificationsEnabled: Bool = true,
        expandOnHover: Bool = true,
        hoverDelayMs: Int = 40,
        launchAtLogin: Bool = false
    ) {
        self.isNotchVisible = isNotchVisible
        self.autoHideNotch = autoHideNotch
        self.showTopBezelCap = showTopBezelCap
        self.showMediaCaptions = showMediaCaptions
        self.displayStyle = displayStyle
        self.showOnAllMonitors = showOnAllMonitors
        self.lowQuotaThresholdPercent = lowQuotaThresholdPercent
        self.notificationsEnabled = notificationsEnabled
        self.expandOnHover = expandOnHover
        self.hoverDelayMs = hoverDelayMs
        self.launchAtLogin = launchAtLogin
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.isNotchVisible = try c.decodeIfPresent(Bool.self, forKey: .isNotchVisible) ?? true
        self.autoHideNotch = try c.decodeIfPresent(Bool.self, forKey: .autoHideNotch) ?? true
        self.showTopBezelCap = try c.decodeIfPresent(Bool.self, forKey: .showTopBezelCap) ?? true
        self.showMediaCaptions = try c.decodeIfPresent(Bool.self, forKey: .showMediaCaptions) ?? true
        self.displayStyle = try c.decodeIfPresent(NotchDisplayStyle.self, forKey: .displayStyle) ?? .alwaysFlush
        self.showOnAllMonitors = try c.decodeIfPresent(Bool.self, forKey: .showOnAllMonitors) ?? true
        self.lowQuotaThresholdPercent = try c.decodeIfPresent(Double.self, forKey: .lowQuotaThresholdPercent) ?? 15.0
        self.notificationsEnabled = try c.decodeIfPresent(Bool.self, forKey: .notificationsEnabled) ?? true
        self.expandOnHover = try c.decodeIfPresent(Bool.self, forKey: .expandOnHover) ?? true
        self.hoverDelayMs = try c.decodeIfPresent(Int.self, forKey: .hoverDelayMs) ?? 40
        self.launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? false
    }

    static var defaultFileURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("macdown", isDirectory: true)
            .appendingPathComponent("settings.json")
    }

    static func load(from url: URL = defaultFileURL) -> AppSettings {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            return AppSettings()
        }
        return decoded
    }

    func save(to url: URL = defaultFileURL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        try data.write(to: url, options: .atomic)
    }
}
