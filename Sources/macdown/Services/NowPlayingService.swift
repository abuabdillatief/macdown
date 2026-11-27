import AppKit
import CoreGraphics
import Foundation
import ObjectiveC
import SwiftUI

private struct RawMediaPayload: @unchecked Sendable {
    let id: String
    let title: String
    let artist: String
    let album: String
    let artworkData: Data?
    let duration: TimeInterval
    let elapsedTime: TimeInterval
    let elapsedTimestamp: Date
    let playbackRate: Double
    let isPlaying: Bool
    let pid: Int32
    let clientBundleID: String?
    let clientDisplayName: String?
    let destination: AnyObject?
    let supportedCommands: Set<UInt32>
}

@MainActor
final class NowPlayingService: ObservableObject {
    @Published private(set) var items: [NowPlayingState] = []
    @Published var selectedItemID: String?
    @Published private(set) var state = NowPlayingState()

    private let mediaQueue = DispatchQueue(label: "com.macdown.mediaremote", qos: .userInitiated)
    private var frameworkHandle: UnsafeMutableRawPointer?
    private var notificationObservers: [NSObjectProtocol] = []
    private var refreshTimer: Timer?

    // Resolved C MediaRemote symbols
    private typealias FnRegister = @convention(c) (DispatchQueue) -> Void
    private typealias FnGetInfo = @convention(c) (DispatchQueue, @escaping @convention(block) (CFDictionary?) -> Void) -> Void
    private typealias FnGetIsPlaying = @convention(c) (DispatchQueue, @escaping @convention(block) (Bool) -> Void) -> Void
    private typealias FnGetPID = @convention(c) (DispatchQueue, @escaping @convention(block) (Int32) -> Void) -> Void
    private typealias FnGetClient = @convention(c) (DispatchQueue, @escaping @convention(block) (UnsafeRawPointer?) -> Void) -> Void
    private typealias FnGetClients = @convention(c) (DispatchQueue, @escaping @convention(block) (CFArray?) -> Void) -> Void
    private typealias FnClientGetPID = @convention(c) (UnsafeRawPointer) -> Int32
    private typealias FnClientGetStr = @convention(c) (UnsafeRawPointer) -> Unmanaged<CFString>?
    private typealias FnSendCommand = @convention(c) (UInt32, CFDictionary?) -> Bool
    private typealias FnSetElapsed = @convention(c) (Double) -> Void

    private var fnRegister: FnRegister?
    private var fnGetInfo: FnGetInfo?
    private var fnGetIsPlaying: FnGetIsPlaying?
    private var fnGetPID: FnGetPID?
    private var fnGetClient: FnGetClient?
    private var fnGetClients: FnGetClients?
    private var fnClientGetPID: FnClientGetPID?
    private var fnClientBundleID: FnClientGetStr?
    private var fnClientDisplayName: FnClientGetStr?
    private var fnSendCommand: FnSendCommand?
    private var fnSetElapsed: FnSetElapsed?

    // Resolved ObjC MediaRemote classes for multi-player queries & targeted commands
    private var clsOrigin: AnyClass?
    private var clsPlayerPath: AnyClass?
    private var clsDestination: AnyClass?
    private var clsConfig: AnyClass?
    private var clsController: AnyClass?

    private var destinationsByID: [String: AnyObject] = [:]
    private var artworkCache: [Int: (image: NSImage, color: Color)] = [:]
    private var iconCache: [String: NSImage] = [:]

    init() {
        loadMediaRemote()
        registerNotifications()
        refreshNow()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshNow()
            }
        }
    }

    deinit {
        for observer in notificationObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        refreshTimer?.invalidate()
        if let frameworkHandle {
            dlclose(frameworkHandle)
        }
    }

    // MARK: - Selection & Transport Controls

    func selectItem(id: String) {
        selectedItemID = id
        syncSelectedState()
    }

    func togglePlayPause(itemID: String? = nil) {
        let targetID = resolveTargetID(itemID)
        sendCommand(2, options: nil, to: targetID)
        mutateOptimistically(id: targetID) { item in
            item.elapsedTime = item.liveElapsedTime()
            item.elapsedTimestamp = Date()
            item.isPlaying.toggle()
            item.playbackRate = item.isPlaying ? 1.0 : 0.0
        }
        scheduleDelayedRefresh()
    }

    func nextTrack(itemID: String? = nil) {
        let targetID = resolveTargetID(itemID)
        sendCommand(4, options: nil, to: targetID)
        scheduleDelayedRefresh()
    }

    func previousTrack(itemID: String? = nil) {
        let targetID = resolveTargetID(itemID)
        let targetItem = items.first(where: { $0.id == targetID }) ?? state
        if !targetItem.supportedCommands.isEmpty && !targetItem.supportedCommands.contains(5) {
            // Standalone video players (e.g. single YouTube video) don't expose PreviousTrack; restart from 0:00.
            seek(to: 0, itemID: targetID)
            return
        }
        sendCommand(5, options: nil, to: targetID)
        scheduleDelayedRefresh()
    }

    func rewind(seconds: Double = 10, itemID: String? = nil) {
        let targetID = resolveTargetID(itemID)
        let targetItem = items.first(where: { $0.id == targetID }) ?? state
        if targetItem.duration > 0 {
            let targetTime = max(0, targetItem.liveElapsedTime() - seconds)
            seek(to: targetTime, itemID: targetID)
        } else {
            sendCommand(18, options: ["kMRMediaRemoteOptionSkipInterval": seconds], to: targetID)
            scheduleDelayedRefresh()
        }
    }

    func fastForward(seconds: Double = 10, itemID: String? = nil) {
        let targetID = resolveTargetID(itemID)
        let targetItem = items.first(where: { $0.id == targetID }) ?? state
        if targetItem.duration > 0 {
            let targetTime = min(targetItem.duration, targetItem.liveElapsedTime() + seconds)
            seek(to: targetTime, itemID: targetID)
        } else {
            sendCommand(17, options: ["kMRMediaRemoteOptionSkipInterval": seconds], to: targetID)
            scheduleDelayedRefresh()
        }
    }

    func seek(to seconds: TimeInterval, itemID: String? = nil) {
        let targetID = resolveTargetID(itemID)
        let targetItem = items.first(where: { $0.id == targetID }) ?? state
        let clamped: TimeInterval
        if targetItem.duration > 0 {
            clamped = min(max(0, seconds), targetItem.duration)
        } else {
            clamped = max(0, seconds)
        }

        if let targetID, let dest = destinationsByID[targetID], clsController != nil {
            // Command 24 = SeekToPlaybackPosition
            sendObjCCommand(24, to: dest, options: ["kMRMediaRemoteOptionPlaybackPosition": NSNumber(value: clamped)])
        } else {
            fnSetElapsed?(clamped)
        }

        mutateOptimistically(id: targetID) { item in
            item.elapsedTime = clamped
            item.elapsedTimestamp = Date()
        }
        scheduleDelayedRefresh()
    }

    func focusSourceApp(itemID: String? = nil) {
        let targetID = resolveTargetID(itemID)
        let targetItem = items.first(where: { $0.id == targetID }) ?? state
        let bundleID = targetItem.sourceBundleID
        let appName = targetItem.sourceAppName
        let trackTitle = targetItem.title
        let trackArtist = targetItem.artist

        if let browserKind = Self.detectBrowser(bundleID: bundleID, appName: appName) {
            DispatchQueue.global(qos: .userInitiated).async {
                let focusedTab = Self.focusBrowserMediaTab(
                    browser: browserKind,
                    title: trackTitle,
                    artist: trackArtist
                )
                if !focusedTab {
                    DispatchQueue.main.async {
                        Self.activateApp(bundleID: bundleID)
                    }
                }
            }
            return
        }

        Self.activateApp(bundleID: bundleID)
    }

    private static func activateApp(bundleID: String?) {
        guard let bundleID, !bundleID.isEmpty else { return }
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            running.activate(options: [.activateAllWindows])
            return
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    private enum SupportedBrowser {
        case dia
        case arc
        case chromium(appName: String)
        case safari
    }

    private nonisolated static func detectBrowser(bundleID: String?, appName: String) -> SupportedBrowser? {
        let lowerBundle = (bundleID ?? "").lowercased()
        let lowerName = appName.lowercased()

        if lowerBundle == "company.thebrowser.dia" || lowerName == "dia" {
            return .dia
        }
        if lowerBundle == "company.thebrowser.browser" || lowerName == "arc" {
            return .arc
        }
        if lowerBundle == "com.apple.safari" || lowerName == "safari" {
            return .safari
        }
        if lowerBundle == "com.google.chrome" || lowerName == "google chrome" || lowerName == "chrome" {
            return .chromium(appName: "Google Chrome")
        }
        if lowerBundle == "com.brave.browser" || lowerName == "brave browser" || lowerName == "brave" {
            return .chromium(appName: "Brave Browser")
        }
        if lowerBundle == "com.microsoft.edgemac" || lowerName == "microsoft edge" || lowerName == "edge" {
            return .chromium(appName: "Microsoft Edge")
        }
        if lowerBundle == "com.vivaldi.vivaldi" || lowerName == "vivaldi" {
            return .chromium(appName: "Vivaldi")
        }
        return nil
    }

    private nonisolated static func appleScriptEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
    }

    /// Finds the exact browser tab playing the media (by track title, artist, or media domain)
    /// and focuses/selects that tab while bringing its window to the front.
    private nonisolated static func focusBrowserMediaTab(
        browser: SupportedBrowser,
        title: String,
        artist: String
    ) -> Bool {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        // Also take a shorter prefix of the title (e.g. before " - " or " (" or first 24 chars)
        let shortTitle: String = {
            if let range = cleanTitle.range(of: " (") {
                return String(cleanTitle[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            }
            if cleanTitle.count > 26 {
                return String(cleanTitle.prefix(26))
            }
            return cleanTitle
        }()

        let q1 = appleScriptEscape(cleanTitle)
        let q2 = appleScriptEscape(shortTitle)
        let q3 = appleScriptEscape(cleanArtist)

        let script: String
        switch browser {
        case .dia:
            script = """
            tell application "Dia"
                set q1 to "\(q1)"
                set q2 to "\(q2)"
                set q3 to "\(q3)"
                set fallbackTab to missing value
                repeat with w in windows
                    repeat with t in tabs of w
                        try
                            set tt to (title of t) as text
                            set uu to (URL of t) as text
                            ignoring case
                                if (q1 is not "" and tt contains q1) or (q2 is not "" and tt contains q2) then
                                    focus t
                                    activate
                                    return "matched-title"
                                end if
                                if q3 is not "" and tt contains q3 and (uu contains "youtube.com" or uu contains "spotify.com" or uu contains "soundcloud.com" or uu contains "music.apple.com" or uu contains "vimeo.com" or uu contains "twitch.tv") then
                                    focus t
                                    activate
                                    return "matched-artist"
                                end if
                                if fallbackTab is missing value and (uu contains "youtube.com/watch" or uu contains "music.youtube.com" or uu contains "open.spotify.com" or uu contains "soundcloud.com") then
                                    set fallbackTab to t
                                end if
                            end ignoring
                        end try
                    end repeat
                end repeat
                if fallbackTab is not missing value then
                    focus fallbackTab
                    activate
                    return "matched-fallback"
                end if
                activate
                return "activated"
            end tell
            """
        case .arc:
            script = """
            tell application "Arc"
                set q1 to "\(q1)"
                set q2 to "\(q2)"
                set q3 to "\(q3)"
                set fallbackTab to missing value
                repeat with w in windows
                    repeat with t in tabs of w
                        try
                            set tt to (title of t) as text
                            set uu to (URL of t) as text
                            ignoring case
                                if (q1 is not "" and tt contains q1) or (q2 is not "" and tt contains q2) then
                                    select t
                                    activate
                                    return "matched-title"
                                end if
                                if q3 is not "" and tt contains q3 and (uu contains "youtube.com" or uu contains "spotify.com" or uu contains "soundcloud.com") then
                                    select t
                                    activate
                                    return "matched-artist"
                                end if
                                if fallbackTab is missing value and (uu contains "youtube.com/watch" or uu contains "music.youtube.com" or uu contains "open.spotify.com") then
                                    set fallbackTab to t
                                end if
                            end ignoring
                        end try
                    end repeat
                end repeat
                if fallbackTab is not missing value then
                    select fallbackTab
                    activate
                    return "matched-fallback"
                end if
                activate
                return "activated"
            end tell
            """
        case .chromium(let appName):
            let escapedApp = appleScriptEscape(appName)
            script = """
            tell application "\(escapedApp)"
                set q1 to "\(q1)"
                set q2 to "\(q2)"
                set q3 to "\(q3)"
                set fallbackWin to missing value
                set fallbackIdx to 0
                repeat with w in windows
                    set idx to 1
                    repeat with t in tabs of w
                        try
                            set tt to (title of t) as text
                            set uu to (URL of t) as text
                            ignoring case
                                if (q1 is not "" and tt contains q1) or (q2 is not "" and tt contains q2) then
                                    set active tab index of w to idx
                                    set index of w to 1
                                    activate
                                    return "matched-title"
                                end if
                                if q3 is not "" and tt contains q3 and (uu contains "youtube.com" or uu contains "spotify.com" or uu contains "soundcloud.com") then
                                    set active tab index of w to idx
                                    set index of w to 1
                                    activate
                                    return "matched-artist"
                                end if
                                if fallbackWin is missing value and (uu contains "youtube.com/watch" or uu contains "music.youtube.com" or uu contains "open.spotify.com") then
                                    set fallbackWin to w
                                    set fallbackIdx to idx
                                end if
                            end ignoring
                        end try
                        set idx to idx + 1
                    end repeat
                end repeat
                if fallbackWin is not missing value then
                    set active tab index of fallbackWin to fallbackIdx
                    set index of fallbackWin to 1
                    activate
                    return "matched-fallback"
                end if
                activate
                return "activated"
            end tell
            """
        case .safari:
            script = """
            tell application "Safari"
                set q1 to "\(q1)"
                set q2 to "\(q2)"
                set q3 to "\(q3)"
                set fallbackWin to missing value
                set fallbackTab to missing value
                repeat with w in windows
                    repeat with t in tabs of w
                        try
                            set tt to (name of t) as text
                            set uu to (URL of t) as text
                            ignoring case
                                if (q1 is not "" and tt contains q1) or (q2 is not "" and tt contains q2) then
                                    set current tab of w to t
                                    set index of w to 1
                                    activate
                                    return "matched-title"
                                end if
                                if q3 is not "" and tt contains q3 and (uu contains "youtube.com" or uu contains "spotify.com" or uu contains "soundcloud.com") then
                                    set current tab of w to t
                                    set index of w to 1
                                    activate
                                    return "matched-artist"
                                end if
                                if fallbackTab is missing value and (uu contains "youtube.com/watch" or uu contains "music.youtube.com" or uu contains "open.spotify.com") then
                                    set fallbackWin to w
                                    set fallbackTab to t
                                end if
                            end ignoring
                        end try
                    end repeat
                end repeat
                if fallbackTab is not missing value then
                    set current tab of fallbackWin to fallbackTab
                    set index of fallbackWin to 1
                    activate
                    return "matched-fallback"
                end if
                activate
                return "activated"
            end tell
            """
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", script]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        do {
            try proc.run()
            let deadline = Date().addingTimeInterval(1.8)
            while proc.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.03)
            }
            if proc.isRunning {
                proc.terminate()
                return false
            }
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }

    private func resolveTargetID(_ explicit: String?) -> String? {
        explicit ?? selectedItemID ?? (state.hasActiveMedia ? state.id : nil)
    }

    private func mutateOptimistically(id: String?, transform: (inout NowPlayingState) -> Void) {
        if let id, let idx = items.firstIndex(where: { $0.id == id }) {
            transform(&items[idx])
        }
        if id == nil || state.id == id {
            transform(&state)
        }
    }

    private func sendCommand(_ command: UInt32, options: [String: Any]?, to targetID: String?) {
        if let targetID, let dest = destinationsByID[targetID], clsController != nil {
            sendObjCCommand(command, to: dest, options: options)
        } else {
            _ = fnSendCommand?(command, options as CFDictionary?)
        }
    }

    private func sendObjCCommand(_ command: UInt32, to destination: AnyObject, options: [String: Any]?) {
        guard let ctrlCls = clsController else {
            _ = fnSendCommand?(command, options as CFDictionary?)
            return
        }
        let sel = NSSelectorFromString("sendCommand:toDestination:options:appOptions:withCompletion:")
        guard let method = class_getClassMethod(ctrlCls, sel) else {
            _ = fnSendCommand?(command, options as CFDictionary?)
            return
        }
        typealias FnSendToDest = @convention(c) (
            AnyClass, Selector, UInt32, AnyObject, NSDictionary?, UInt32, @escaping @convention(block) (AnyObject?) -> Void
        ) -> Void
        let imp = method_getImplementation(method)
        let fn = unsafeBitCast(imp, to: FnSendToDest.self)
        // MediaRemote unconditionally invokes the completion block; passing nil causes SIGSEGV at 0x10.
        let completion: @convention(block) (AnyObject?) -> Void = { _ in }
        fn(ctrlCls, sel, command, destination, options as NSDictionary?, 0, completion)
    }

    // MARK: - MediaRemote Setup & Multi-Client Polling

    private func loadMediaRemote() {
        let path = "/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote"
        guard let handle = dlopen(path, RTLD_NOW) else {
            return
        }
        frameworkHandle = handle

        fnRegister = resolveSymbol(handle, "MRMediaRemoteRegisterForNowPlayingNotifications")
        fnGetInfo = resolveSymbol(handle, "MRMediaRemoteGetNowPlayingInfo")
        fnGetIsPlaying = resolveSymbol(handle, "MRMediaRemoteGetNowPlayingApplicationIsPlaying")
        fnGetPID = resolveSymbol(handle, "MRMediaRemoteGetNowPlayingApplicationPID")
        fnGetClient = resolveSymbol(handle, "MRMediaRemoteGetNowPlayingClient")
        fnGetClients = resolveSymbol(handle, "MRMediaRemoteGetNowPlayingClients")
        fnClientGetPID = resolveSymbol(handle, "MRNowPlayingClientGetProcessIdentifier")
        fnClientBundleID = resolveSymbol(handle, "MRNowPlayingClientGetBundleIdentifier")
        fnClientDisplayName = resolveSymbol(handle, "MRNowPlayingClientGetDisplayName")
        fnSendCommand = resolveSymbol(handle, "MRMediaRemoteSendCommand")
        fnSetElapsed = resolveSymbol(handle, "MRMediaRemoteSetElapsedTime")

        clsOrigin = NSClassFromString("MROrigin")
        clsPlayerPath = NSClassFromString("MRPlayerPath")
        clsDestination = NSClassFromString("MRDestination")
        clsConfig = NSClassFromString("MRNowPlayingControllerConfiguration")
        clsController = NSClassFromString("MRNowPlayingController")

        fnRegister?(mediaQueue)
    }

    private func resolveSymbol<T>(_ handle: UnsafeMutableRawPointer, _ name: String) -> T? {
        guard let sym = dlsym(handle, name) else { return nil }
        return unsafeBitCast(sym, to: T.self)
    }

    private func registerNotifications() {
        let names = [
            "kMRMediaRemoteNowPlayingInfoDidChangeNotification",
            "kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
            "kMRMediaRemoteNowPlayingApplicationDidChangeNotification",
            "kMRMediaRemoteNowPlayingPlaybackQueueChangedNotification"
        ]
        for rawName in names {
            let token = NotificationCenter.default.addObserver(
                forName: NSNotification.Name(rawName),
                object: nil,
                queue: nil
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshNow()
                }
            }
            notificationObservers.append(token)
        }
    }

    private func scheduleDelayedRefresh() {
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            self?.refreshNow()
        }
    }

    func refreshNow() {
        let queue = mediaQueue
        let fnGetInfo = self.fnGetInfo
        let fnGetIsPlaying = self.fnGetIsPlaying
        let fnGetPID = self.fnGetPID
        let fnGetClient = self.fnGetClient
        let fnGetClients = self.fnGetClients
        let fnClientGetPID = self.fnClientGetPID
        let fnClientBundleID = self.fnClientBundleID
        let fnClientDisplayName = self.fnClientDisplayName

        let clsOrigin: AnyClass? = self.clsOrigin
        let clsPlayerPath: AnyClass? = self.clsPlayerPath
        let clsDestination: AnyClass? = self.clsDestination
        let clsConfig: AnyClass? = self.clsConfig
        let clsController: AnyClass? = self.clsController

        let group = DispatchGroup()
        let lock = NSLock()
        var payloads: [RawMediaPayload] = []
        var primaryPayload: RawMediaPayload?

        // 1. Global active system Now Playing (used for primaryID + fallback)
        if let fnGetInfo, let fnGetIsPlaying {
            group.enter()
            fnGetInfo(queue) { cfInfo in
                let infoDict = (cfInfo as? [String: Any]) ?? [:]
                fnGetIsPlaying(queue) { isPlaying in
                    let innerGroup = DispatchGroup()
                    var pid: Int32 = 0
                    var clientBundle: String?
                    var clientName: String?

                    if let fnGetPID {
                        innerGroup.enter()
                        fnGetPID(queue) { resolvedPID in
                            pid = resolvedPID
                            innerGroup.leave()
                        }
                    }
                    if let fnGetClient {
                        innerGroup.enter()
                        fnGetClient(queue) { clientPtr in
                            if let clientPtr {
                                if let fnClientBundleID, let unmanaged = fnClientBundleID(clientPtr) {
                                    clientBundle = unmanaged.takeUnretainedValue() as String
                                }
                                if let fnClientDisplayName, let unmanaged = fnClientDisplayName(clientPtr) {
                                    clientName = unmanaged.takeUnretainedValue() as String
                                }
                            }
                            innerGroup.leave()
                        }
                    }
                    innerGroup.notify(queue: queue) {
                        let title = (infoDict["kMRMediaRemoteNowPlayingInfoTitle"] as? String) ?? ""
                        let artist = (infoDict["kMRMediaRemoteNowPlayingInfoArtist"] as? String) ?? ""
                        let album = (infoDict["kMRMediaRemoteNowPlayingInfoAlbum"] as? String) ?? ""
                        let artworkData = infoDict["kMRMediaRemoteNowPlayingInfoArtworkData"] as? Data
                        let duration = (infoDict["kMRMediaRemoteNowPlayingInfoDuration"] as? NSNumber)?.doubleValue ?? 0
                        let elapsed = (infoDict["kMRMediaRemoteNowPlayingInfoElapsedTime"] as? NSNumber)?.doubleValue ?? 0
                        let rate = (infoDict["kMRMediaRemoteNowPlayingInfoPlaybackRate"] as? NSNumber)?.doubleValue ?? (isPlaying ? 1.0 : 0.0)
                        let infoDate = (infoDict["kMRMediaRemoteNowPlayingInfoTimestamp"] as? Date) ?? Date()
                        let itemID = Self.makeClientID(bundleID: clientBundle, pid: pid, fallback: "primary")

                        let p = RawMediaPayload(
                            id: itemID,
                            title: title,
                            artist: artist,
                            album: album,
                            artworkData: artworkData,
                            duration: duration,
                            elapsedTime: elapsed,
                            elapsedTimestamp: infoDate,
                            playbackRate: rate,
                            isPlaying: isPlaying || rate > 0.01,
                            pid: pid,
                            clientBundleID: clientBundle,
                            clientDisplayName: clientName,
                            destination: nil,
                            supportedCommands: []
                        )
                        lock.lock()
                        primaryPayload = p
                        lock.unlock()
                        group.leave()
                    }
                }
            }
        }

        // 2. Enumerate ALL active media clients on this Mac via MRMediaRemoteGetNowPlayingClients + MRNowPlayingController
        if let fnGetClients,
           let clsOrigin, let clsPlayerPath, let clsDestination, let clsConfig, let clsController {
            group.enter()
            fnGetClients(queue) { cfClients in
                let clientObjects = (cfClients as? [AnyObject]) ?? []
                if clientObjects.isEmpty {
                    group.leave()
                    return
                }
                let localOrigin = Self.objcCallNoArgClass(clsOrigin, "localOrigin")
                let clientsGroup = DispatchGroup()

                for clientObj in clientObjects {
                    let clientPtr = Unmanaged.passUnretained(clientObj).toOpaque()
                    let pid = fnClientGetPID?(clientPtr) ?? 0
                    let bundleID = fnClientBundleID?(clientPtr)?.takeUnretainedValue() as String?
                    let displayName = fnClientDisplayName?(clientPtr)?.takeUnretainedValue() as String?

                    guard let playerPath = Self.makePlayerPath(
                        clsPlayerPath,
                        origin: localOrigin,
                        client: clientObj
                    ),
                    let destination = Self.objcInit1Arg(clsDestination, "initWithPlayerPath:", playerPath),
                    let config = Self.objcInit1Arg(clsConfig, "initWithDestination:", destination),
                    let controller = Self.objcInit1Arg(clsController, "initWithConfiguration:", config) else {
                        continue
                    }

                    (config as? NSObject)?.setValue(true, forKey: "requestPlaybackQueue")
                    (config as? NSObject)?.setValue(true, forKey: "requestPlaybackState")
                    (config as? NSObject)?.setValue(true, forKey: "requestClientProperties")
                    (config as? NSObject)?.setValue(true, forKey: "requestSupportedCommands")

                    clientsGroup.enter()
                    Self.performControllerRequest(clsController, controller: controller) { responseObj in
                        defer { clientsGroup.leave() }
                        guard let resp = responseObj as? NSObject else { return }

                        // Use the resolved playerPath (including /player-MediaRemote-DefaultPlayer) so Seek/Skip/Next succeed!
                        let resolvedDest: AnyObject
                        if let resolvedPath = Self.safeKVC(resp, "playerPath") as AnyObject?,
                           let builtDest = Self.objcInit1Arg(clsDestination, "initWithPlayerPath:", resolvedPath) {
                            resolvedDest = builtDest
                        } else {
                            resolvedDest = destination
                        }

                        var supportedCmds = Set<UInt32>()
                        if let cmdInfos = Self.safeKVC(resp, "supportedCommands") as? [NSObject] {
                            for info in cmdInfos {
                                let enabled = (Self.safeKVC(info, "isEnabled") as? NSNumber)?.boolValue ?? true
                                if enabled, let cmdNum = Self.safeKVC(info, "command") as? NSNumber {
                                    supportedCmds.insert(cmdNum.uint32Value)
                                }
                            }
                        }

                        let pbState = (Self.safeKVC(resp, "playbackState") as? NSNumber)?.uint32Value ?? 0
                        let pbRateFromResp = (Self.safeKVC(resp, "playbackRate") as? NSNumber)?.doubleValue ?? 0

                        guard let playbackQueue = Self.safeKVC(resp, "playbackQueue") as? NSObject,
                              let contentItems = Self.safeKVC(playbackQueue, "contentItems") as? [NSObject],
                              let firstItem = contentItems.first,
                              let metadata = Self.safeKVC(firstItem, "metadata") as? NSObject else {
                            return
                        }

                        let title = (Self.safeKVC(metadata, "title") as? String) ?? ""
                        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

                        let artist = (Self.safeKVC(metadata, "trackArtistName") as? String)
                            ?? (Self.safeKVC(metadata, "albumArtistName") as? String)
                            ?? ""
                        let album = (Self.safeKVC(metadata, "albumName") as? String) ?? ""
                        let duration = (Self.safeKVC(metadata, "duration") as? NSNumber)?.doubleValue ?? 0
                        let elapsed = (Self.safeKVC(metadata, "elapsedTime") as? NSNumber)?.doubleValue ?? 0
                        let metaRate = (Self.safeKVC(metadata, "playbackRate") as? NSNumber)?.doubleValue ?? pbRateFromResp
                        let isPlaying = (pbState == 1) || (metaRate > 0.01)

                        let timestamp = Self.parseTimestamp(Self.safeKVC(metadata, "elapsedTimeTimestamp"))
                            ?? Self.parseTimestamp(Self.safeKVC(metadata, "inferredTimestamp"))
                            ?? Date()

                        var artworkData: Data?
                        if let artworkObj = Self.safeKVC(firstItem, "artwork") as? NSObject {
                            artworkData = Self.safeKVC(artworkObj, "imageData") as? Data
                        }

                        let id = Self.makeClientID(bundleID: bundleID, pid: pid, fallback: "client-\(pid)")
                        let payload = RawMediaPayload(
                            id: id,
                            title: title,
                            artist: artist,
                            album: album,
                            artworkData: artworkData,
                            duration: duration,
                            elapsedTime: elapsed,
                            elapsedTimestamp: timestamp,
                            playbackRate: metaRate > 0 ? metaRate : (isPlaying ? 1.0 : 0.0),
                            isPlaying: isPlaying,
                            pid: pid,
                            clientBundleID: bundleID,
                            clientDisplayName: displayName,
                            destination: resolvedDest,
                            supportedCommands: supportedCmds
                        )
                        lock.lock()
                        payloads.append(payload)
                        lock.unlock()
                    }
                }

                clientsGroup.notify(queue: queue) {
                    group.leave()
                }
            }
        }

        group.notify(queue: queue) { [weak self] in
            lock.lock()
            let capturedPayloads = payloads
            let capturedPrimary = primaryPayload
            lock.unlock()

            Task { @MainActor [weak self] in
                self?.applyPayloads(capturedPayloads, primary: capturedPrimary)
            }
        }
    }

    private func applyPayloads(_ clientPayloads: [RawMediaPayload], primary: RawMediaPayload?) {
        var mergedByID: [String: RawMediaPayload] = [:]

        for p in clientPayloads {
            mergedByID[p.id] = p
        }

        if let primary, !primary.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let existing = mergedByID[primary.id] {
                // Keep per-client MRDestination while filling any missing artwork/metadata from global.
                mergedByID[primary.id] = RawMediaPayload(
                    id: existing.id,
                    title: existing.title.isEmpty ? primary.title : existing.title,
                    artist: existing.artist.isEmpty ? primary.artist : existing.artist,
                    album: existing.album.isEmpty ? primary.album : existing.album,
                    artworkData: existing.artworkData ?? primary.artworkData,
                    duration: existing.duration > 0 ? existing.duration : primary.duration,
                    elapsedTime: existing.elapsedTime > 0 ? existing.elapsedTime : primary.elapsedTime,
                    elapsedTimestamp: existing.elapsedTimestamp,
                    playbackRate: existing.playbackRate,
                    isPlaying: primary.isPlaying || existing.isPlaying,
                    pid: existing.pid != 0 ? existing.pid : primary.pid,
                    clientBundleID: existing.clientBundleID ?? primary.clientBundleID,
                    clientDisplayName: existing.clientDisplayName ?? primary.clientDisplayName,
                    destination: existing.destination,
                    supportedCommands: existing.supportedCommands
                )
            } else {
                mergedByID[primary.id] = primary
            }
        }

        var nextDestinations: [String: AnyObject] = [:]
        var builtItems: [NowPlayingState] = []

        for payload in mergedByID.values {
            if let dest = payload.destination {
                nextDestinations[payload.id] = dest
            }
            builtItems.append(buildState(from: payload))
        }

        let sorted = NowPlayingState.sortPlayers(builtItems, primaryID: primary?.id)
        self.destinationsByID = nextDestinations
        self.items = sorted

        if let selected = selectedItemID, !sorted.contains(where: { $0.id == selected }) {
            selectedItemID = nil
        }
        syncSelectedState()
    }

    private func syncSelectedState() {
        if let selected = selectedItemID, let match = items.first(where: { $0.id == selected }) {
            state = match
        } else if let first = items.first {
            selectedItemID = first.id
            state = first
        } else {
            state = NowPlayingState()
        }
    }

    private func buildState(from payload: RawMediaPayload) -> NowPlayingState {
        let newArtworkHash = payload.artworkData?.hashValue ?? 0
        var artworkImage: NSImage?
        var dominantColor = Color(red: 0.35, green: 0.65, blue: 1.0)

        if let data = payload.artworkData, newArtworkHash != 0 {
            if let cached = artworkCache[newArtworkHash] {
                artworkImage = cached.image
                dominantColor = cached.color
            } else if let img = NSImage(data: data) {
                let color = Self.extractDominantColor(from: img)
                if artworkCache.count > 16 {
                    artworkCache.removeAll()
                }
                artworkCache[newArtworkHash] = (img, color)
                artworkImage = img
                dominantColor = color
            }
        }

        var resolvedName = payload.clientDisplayName ?? ""
        var resolvedBundle = payload.clientBundleID
        var resolvedIcon: NSImage?

        if payload.pid > 0, let runningApp = NSRunningApplication(processIdentifier: payload.pid) {
            if let name = runningApp.localizedName, !name.isEmpty {
                resolvedName = name
            }
            if let bundle = runningApp.bundleIdentifier, !bundle.isEmpty {
                resolvedBundle = bundle
            }
            resolvedIcon = runningApp.icon
        }

        if resolvedIcon == nil, let bundle = resolvedBundle, !bundle.isEmpty {
            if let cached = iconCache[bundle] {
                resolvedIcon = cached
            } else if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
                let icon = NSWorkspace.shared.icon(forFile: appURL.path)
                iconCache[bundle] = icon
                resolvedIcon = icon
                if resolvedName.isEmpty {
                    resolvedName = FileManager.default.displayName(atPath: appURL.path)
                        .replacingOccurrences(of: ".app", with: "")
                }
            }
        }

        if resolvedName.isEmpty, let bundle = resolvedBundle {
            resolvedName = bundle.split(separator: ".").last.map(String.init)?.capitalized ?? "Media"
        }

        return NowPlayingState(
            id: payload.id,
            title: payload.title,
            artist: payload.artist,
            album: payload.album,
            artwork: artworkImage,
            artworkHash: newArtworkHash,
            dominantColor: dominantColor,
            isPlaying: payload.isPlaying,
            playbackRate: payload.playbackRate,
            duration: payload.duration,
            elapsedTime: payload.elapsedTime,
            elapsedTimestamp: payload.elapsedTimestamp,
            sourceAppName: resolvedName,
            sourceBundleID: resolvedBundle,
            sourceAppIcon: resolvedIcon,
            supportedCommands: payload.supportedCommands
        )
    }

    // MARK: - Objective-C Bridging Helpers

    private nonisolated static func makeClientID(bundleID: String?, pid: Int32, fallback: String) -> String {
        if let bundleID, !bundleID.isEmpty {
            return pid > 0 ? "\(bundleID)#\(pid)" : bundleID
        }
        return pid > 0 ? "pid-\(pid)" : fallback
    }

    private nonisolated static func objcCallNoArgClass(_ cls: AnyClass, _ selName: String) -> AnyObject? {
        let sel = NSSelectorFromString(selName)
        guard let m = class_getClassMethod(cls, sel) else { return nil }
        typealias Fn = @convention(c) (AnyClass, Selector) -> AnyObject?
        return unsafeBitCast(method_getImplementation(m), to: Fn.self)(cls, sel)
    }

    private nonisolated static func objcInit1Arg(_ cls: AnyClass, _ selName: String, _ arg: AnyObject) -> AnyObject? {
        let allocSel = NSSelectorFromString("alloc")
        guard let allocMethod = class_getClassMethod(cls, allocSel) else { return nil }
        typealias FnAlloc = @convention(c) (AnyClass, Selector) -> AnyObject
        let instance = unsafeBitCast(method_getImplementation(allocMethod), to: FnAlloc.self)(cls, allocSel)

        let initSel = NSSelectorFromString(selName)
        guard let initMethod = class_getInstanceMethod(cls, initSel) else { return nil }
        typealias FnInit = @convention(c) (AnyObject, Selector, AnyObject) -> AnyObject?
        return unsafeBitCast(method_getImplementation(initMethod), to: FnInit.self)(instance, initSel, arg)
    }

    private nonisolated static func makePlayerPath(_ cls: AnyClass, origin: AnyObject?, client: AnyObject?) -> AnyObject? {
        let allocSel = NSSelectorFromString("alloc")
        guard let allocMethod = class_getClassMethod(cls, allocSel) else { return nil }
        typealias FnAlloc = @convention(c) (AnyClass, Selector) -> AnyObject
        let instance = unsafeBitCast(method_getImplementation(allocMethod), to: FnAlloc.self)(cls, allocSel)

        let initSel = NSSelectorFromString("initWithOrigin:client:player:")
        guard let initMethod = class_getInstanceMethod(cls, initSel) else { return nil }
        typealias FnInit3 = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject?, AnyObject?) -> AnyObject?
        return unsafeBitCast(method_getImplementation(initMethod), to: FnInit3.self)(instance, initSel, origin, client, nil)
    }

    private nonisolated static func performControllerRequest(
        _ cls: AnyClass,
        controller: AnyObject,
        completion: @escaping (AnyObject?) -> Void
    ) {
        let sel = NSSelectorFromString("performRequestWithCompletion:")
        guard let method = class_getInstanceMethod(cls, sel) else {
            completion(nil)
            return
        }
        typealias FnPerform = @convention(c) (
            AnyObject, Selector, @escaping @convention(block) (AnyObject?, AnyObject?) -> Void
        ) -> Void
        let fn = unsafeBitCast(method_getImplementation(method), to: FnPerform.self)
        fn(controller, sel) { resp, _ in
            completion(resp)
        }
    }

    private nonisolated static func safeKVC(_ object: NSObject, _ key: String) -> Any? {
        guard object.responds(to: NSSelectorFromString(key)) else { return nil }
        return object.value(forKey: key)
    }

    private nonisolated static func parseTimestamp(_ value: Any?) -> Date? {
        if let date = value as? Date {
            return date
        }
        if let num = value as? NSNumber {
            let v = num.doubleValue
            if v <= 0 { return nil }
            // CoreFoundation absolute time vs Unix epoch heuristic
            return v < 1_000_000_000 ? Date(timeIntervalSinceReferenceDate: v) : Date(timeIntervalSince1970: v)
        }
        return nil
    }

    // MARK: - Artwork Dominant Color Extraction

    static func extractDominantColor(from image: NSImage) -> Color {
        let size = 12
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return Color(red: 0.35, green: 0.65, blue: 1.0)
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        var rawBytes = [UInt8](repeating: 0, count: size * size * 4)
        guard let context = CGContext(
            data: &rawBytes,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return Color(red: 0.35, green: 0.65, blue: 1.0)
        }

        context.interpolationQuality = .low
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))

        var bestR: Double = 0.35
        var bestG: Double = 0.65
        var bestB: Double = 1.0
        var bestScore: Double = -1.0

        for idx in stride(from: 0, to: rawBytes.count, by: 4) {
            let r = Double(rawBytes[idx]) / 255.0
            let g = Double(rawBytes[idx + 1]) / 255.0
            let b = Double(rawBytes[idx + 2]) / 255.0
            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let chroma = maxC - minC
            let luma = 0.299 * r + 0.587 * g + 0.114 * b

            guard luma > 0.14 && luma < 0.90 else { continue }
            let score = chroma * 2.2 + (1.0 - abs(luma - 0.52)) * 0.4
            if score > bestScore {
                bestScore = score
                bestR = r
                bestG = g
                bestB = b
            }
        }

        return Color(red: bestR, green: bestG, blue: bestB)
    }
}
