import AppKit
import Combine
import SwiftUI

enum NotchTab: String, CaseIterable, Identifiable {
    case nook
    case antigravity
    case claude
    case codex
    case todo
    case terminal
    case apps

    var id: String { rawValue }

    var title: String {
        switch self {
        case .nook: return "Nook"
        case .antigravity: return "AGY"
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .todo: return "Todo"
        case .terminal: return "Term"
        case .apps: return "Apps"
        }
    }

    var symbolName: String {
        switch self {
        case .nook: return "play.fill"
        case .antigravity: return "hexagon.fill"
        case .claude: return "asterisk"
        case .codex: return "chevron.left.forwardslash.chevron.right"
        case .todo: return "checklist"
        case .terminal: return "apple.terminal"
        case .apps: return "square.grid.2x2"
        }
    }

    var providerKind: AIProviderKind? {
        switch self {
        case .nook, .todo, .terminal, .apps: return nil
        case .antigravity: return .antigravity
        case .claude: return .claude
        case .codex: return .codex
        }
    }

    static func from(provider: AIProviderKind) -> NotchTab {
        switch provider {
        case .antigravity: return .antigravity
        case .claude: return .claude
        case .codex: return .codex
        case .chatgptApp: return .apps
        }
    }
}

@MainActor
final class NotchViewState: ObservableObject {
    @Published var isExpanded: Bool = false
    @Published var isPinned: Bool = false
    @Published var isHovering: Bool = false
    @Published var isTerminalInputFocused: Bool = false
    @Published var selectedTab: NotchTab = .nook
    @Published var hasHardwareNotch: Bool = false
    @Published var displayStyle: NotchDisplayStyle = .alwaysFlush
    @Published var autoHideNotch: Bool = true
    @Published var showTopBezelCap: Bool = true

    var topOffset: CGFloat {
        NotchGeometry.topOffset(hasHardwareNotch: hasHardwareNotch, style: displayStyle)
    }

    var isFlushTop: Bool {
        NotchGeometry.isFlush(hasHardwareNotch: hasHardwareNotch, style: displayStyle)
    }
}

final class NotchPanel: NSPanel {
    var allowsKeyFocus: Bool = false
    override var canBecomeKey: Bool { allowsKeyFocus }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        // Never let AppKit push the notch panel below the menu bar (visibleFrame.maxY).
        frameRect
    }
}

@MainActor
final class NotchWindowController {
    let displayID: CGDirectDisplayID
    let panel: NotchPanel
    let viewState = NotchViewState()

    private var screenFrame: CGRect
    private var visibleFrame: CGRect
    private var hoverExpandWorkItem: DispatchWorkItem?
    private var hoverCollapseWorkItem: DispatchWorkItem?
    private var isPointerCurrentlyInside = false
    private var resignKeyObserver: NSObjectProtocol?

    init(
        screen: NSScreen,
        displayID: CGDirectDisplayID,
        settings: AppSettings,
        usageMonitor: UsageMonitor,
        nowPlayingService: NowPlayingService,
        captionService: CaptionAndLyricsService,
        terminalService: QuickTerminalService,
        todoStore: TodoStore,
        onOpenSettings: @escaping () -> Void
    ) {
        self.displayID = displayID
        self.screenFrame = screen.frame
        self.visibleFrame = screen.visibleFrame
        let frame = NotchGeometry.panelFrame(for: screen.frame)

        let panel = NotchPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        // NOTE: Do NOT set `panel.isFloatingPanel = true` — NSPanel resets `level` to .floating (3)
        // when isFloatingPanel is toggled on, placing the notch behind the layer-24 macOS Menubar!
        let aboveMenuBarLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 3)
        panel.level = aboveMenuBarLevel
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .stationary,
            .ignoresCycle
        ]

        self.panel = panel
        updateScreenGeometry(screen: screen, settings: settings)

        let rootView = NotchOverlayView(
            viewState: viewState,
            usageMonitor: usageMonitor,
            nowPlaying: nowPlayingService,
            captions: captionService,
            terminal: terminalService,
            todoStore: todoStore,
            onOpenSettings: onOpenSettings,
            onRequestKeyFocus: { [weak self] shouldFocus in
                self?.setKeyFocus(shouldFocus)
            }
        )
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.frame = NSRect(origin: .zero, size: frame.size)
        hostingView.autoresizingMask = [.width, .height]
        panel.contentView = hostingView

        if settings.isNotchVisible {
            panel.orderFrontRegardless()
        }

        resignKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.viewState.isTerminalInputFocused = false
                if !self.isPointerCurrentlyInside {
                    self.scheduleHoverCollapseIfNeeded()
                }
            }
        }
    }

    func setKeyFocus(_ focus: Bool) {
        panel.allowsKeyFocus = focus
        if focus {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.makeFirstResponder(nil)
            if panel.isKeyWindow {
                panel.resignKey()
            }
        }
    }

    func handleExternalClick(location: NSPoint, settings: AppSettings, hasActiveMedia: Bool) {
        guard settings.isNotchVisible, viewState.isExpanded, !viewState.isPinned else { return }
        let inside = isLocationInsideInteractiveArea(
            location: location,
            settings: settings,
            hasActiveMedia: hasActiveMedia
        )
        guard !inside else { return }

        hoverExpandWorkItem?.cancel()
        hoverExpandWorkItem = nil
        hoverCollapseWorkItem?.cancel()
        hoverCollapseWorkItem = nil
        isPointerCurrentlyInside = false
        viewState.isHovering = false
        viewState.isTerminalInputFocused = false
        setKeyFocus(false)
        withAnimation(.spring(response: 0.24, dampingFraction: 0.96)) {
            viewState.isExpanded = false
        }
    }

    private func isLocationInsideInteractiveArea(
        location: NSPoint,
        settings: AppSettings,
        hasActiveMedia: Bool
    ) -> Bool {
        if settings.autoHideNotch {
            let triggerRect = NotchGeometry.topTriggerRectInScreen(
                for: screenFrame,
                visibleFrame: visibleFrame
            )
            if viewState.isExpanded {
                let revealedRect = NotchGeometry.revealedInteractiveRectInScreen(
                    for: screenFrame,
                    topOffset: viewState.topOffset
                ).insetBy(dx: -12, dy: -10)
                return revealedRect.contains(location) || triggerRect.contains(location)
            } else {
                return triggerRect.contains(location)
            }
        } else {
            let activeRect = NotchGeometry.interactiveRectInScreen(
                panelFrame: panel.frame,
                isExpanded: viewState.isExpanded,
                hasActiveMedia: hasActiveMedia,
                topOffset: viewState.topOffset
            )
            let hitMargin: CGFloat = viewState.isExpanded ? 12 : 4
            return activeRect.insetBy(dx: -hitMargin, dy: -hitMargin).contains(location)
        }
    }

    private func scheduleHoverCollapseIfNeeded() {
        guard viewState.isExpanded,
              !viewState.isPinned,
              !viewState.isTerminalInputFocused,
              NSEvent.pressedMouseButtons == 0,
              hoverCollapseWorkItem == nil else {
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.hoverCollapseWorkItem = nil
            guard !self.isPointerCurrentlyInside,
                  !self.viewState.isPinned,
                  !self.viewState.isTerminalInputFocused,
                  NSEvent.pressedMouseButtons == 0 else { return }
            withAnimation(.spring(response: 0.28, dampingFraction: 0.96)) {
                self.viewState.isExpanded = false
            }
        }
        hoverCollapseWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }

    func updateScreenGeometry(screen: NSScreen, settings: AppSettings) {
        self.screenFrame = screen.frame
        self.visibleFrame = screen.visibleFrame
        let frame = NotchGeometry.panelFrame(for: screen.frame)
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 3)
        panel.setFrame(frame, display: true)
        viewState.hasHardwareNotch = NotchGeometry.hasHardwareNotch(screen: screen)
        viewState.displayStyle = settings.displayStyle
        viewState.autoHideNotch = settings.autoHideNotch
        viewState.showTopBezelCap = settings.showTopBezelCap
        if settings.isNotchVisible {
            panel.orderFrontRegardless()
        } else {
            panel.orderOut(nil)
        }
    }

    func handleMouseMoved(
        location: NSPoint,
        settings: AppSettings,
        hasActiveMedia: Bool
    ) {
        guard settings.isNotchVisible else {
            panel.ignoresMouseEvents = true
            return
        }

        panel.allowsKeyFocus = viewState.isExpanded && (viewState.selectedTab == .terminal || viewState.selectedTab == .todo || viewState.selectedTab == .antigravity)

        let inside = isLocationInsideInteractiveArea(
            location: location,
            settings: settings,
            hasActiveMedia: hasActiveMedia
        )
        if settings.autoHideNotch {
            panel.ignoresMouseEvents = viewState.isExpanded ? !inside : true
        } else {
            panel.ignoresMouseEvents = !inside
        }

        if inside == isPointerCurrentlyInside {
            if !inside {
                // Re-check collapse eligibility whenever the cursor is already outside
                // (e.g., after submitting a todo/command or releasing a mouse drag).
                scheduleHoverCollapseIfNeeded()
            }
            return
        }
        isPointerCurrentlyInside = inside

        if inside {
            hoverCollapseWorkItem?.cancel()
            hoverCollapseWorkItem = nil

            withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                viewState.isHovering = true
            }

            if settings.expandOnHover && !viewState.isExpanded {
                let delaySeconds = Double(max(25, settings.hoverDelayMs)) / 1000.0
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.isPointerCurrentlyInside else { return }
                    withAnimation(.spring(response: 0.36, dampingFraction: 0.88)) {
                        self.viewState.isExpanded = true
                    }
                }
                hoverExpandWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + delaySeconds, execute: work)
            }
        } else {
            hoverExpandWorkItem?.cancel()
            hoverExpandWorkItem = nil

            withAnimation(.spring(response: 0.22, dampingFraction: 0.90)) {
                viewState.isHovering = false
            }

            scheduleHoverCollapseIfNeeded()
        }
    }

    func close() {
        if let resignKeyObserver {
            NotificationCenter.default.removeObserver(resignKeyObserver)
            self.resignKeyObserver = nil
        }
        hoverExpandWorkItem?.cancel()
        hoverCollapseWorkItem?.cancel()
        panel.orderOut(nil)
        panel.close()
    }
}

@MainActor
final class NotchWindowManager: ObservableObject {
    private var controllers: [CGDirectDisplayID: NotchWindowController] = [:]
    private var screenObserver: NSObjectProtocol?
    private var globalMouseMonitor: Any?
    private var globalClickMonitor: Any?
    private var localMouseMonitor: Any?
    private var localScrollMonitor: Any?
    private var mousePollTimer: Timer?
    private var lastSwipeSkipTime: Date = .distantPast
    private var settings: AppSettings
    private let usageMonitor: UsageMonitor
    private let nowPlayingService: NowPlayingService
    private let captionService: CaptionAndLyricsService
    private let terminalService: QuickTerminalService
    private let todoStore: TodoStore
    private let onOpenSettings: () -> Void

    init(
        settings: AppSettings,
        usageMonitor: UsageMonitor,
        nowPlayingService: NowPlayingService,
        captionService: CaptionAndLyricsService,
        terminalService: QuickTerminalService,
        todoStore: TodoStore,
        onOpenSettings: @escaping () -> Void
    ) {
        self.settings = settings
        self.usageMonitor = usageMonitor
        self.nowPlayingService = nowPlayingService
        self.captionService = captionService
        self.terminalService = terminalService
        self.todoStore = todoStore
        self.onOpenSettings = onOpenSettings

        syncScreens()
        registerObservers()
    }

    deinit {
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
        }
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
        }
        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
        }
        if let localScrollMonitor {
            NSEvent.removeMonitor(localScrollMonitor)
        }
        mousePollTimer?.invalidate()
    }

    func updateSettings(_ newSettings: AppSettings) {
        self.settings = newSettings
        syncScreens()
    }

    func syncScreens() {
        let targetScreens: [NSScreen]
        if settings.showOnAllMonitors {
            targetScreens = NSScreen.screens
        } else if let primary = NSScreen.main ?? NSScreen.screens.first {
            targetScreens = [primary]
        } else {
            targetScreens = []
        }

        var activeIDs = Set<CGDirectDisplayID>()
        for screen in targetScreens {
            guard let displayID = NotchGeometry.displayID(for: screen) else { continue }
            activeIDs.insert(displayID)
            if let existing = controllers[displayID] {
                existing.updateScreenGeometry(screen: screen, settings: settings)
            } else {
                let controller = NotchWindowController(
                    screen: screen,
                    displayID: displayID,
                    settings: settings,
                    usageMonitor: usageMonitor,
                    nowPlayingService: nowPlayingService,
                    captionService: captionService,
                    terminalService: terminalService,
                    todoStore: todoStore,
                    onOpenSettings: onOpenSettings
                )
                controllers[displayID] = controller
            }
        }

        let staleIDs = controllers.keys.filter { !activeIDs.contains($0) }
        for id in staleIDs {
            controllers[id]?.close()
            controllers.removeValue(forKey: id)
        }
    }

    private func registerObservers() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncScreens()
            }
        }

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.dispatchMouseMoved(NSEvent.mouseLocation)
            }
        }

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.dispatchExternalClick(NSEvent.mouseLocation)
            }
        }

        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
            Task { @MainActor [weak self] in
                self?.dispatchMouseMoved(NSEvent.mouseLocation)
            }
            return event
        }

        localScrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleScrollGesture(event)
            }
            return event
        }

        mousePollTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.dispatchMouseMoved(NSEvent.mouseLocation)
            }
        }
    }

    private func dispatchMouseMoved(_ location: NSPoint) {
        let hasMedia = nowPlayingService.state.hasActiveMedia
        for controller in controllers.values {
            controller.handleMouseMoved(
                location: location,
                settings: settings,
                hasActiveMedia: hasMedia
            )
        }
    }

    private func dispatchExternalClick(_ location: NSPoint) {
        let hasMedia = nowPlayingService.state.hasActiveMedia
        for controller in controllers.values {
            controller.handleExternalClick(
                location: location,
                settings: settings,
                hasActiveMedia: hasMedia
            )
        }
    }

    private func handleScrollGesture(_ event: NSEvent) {
        guard nowPlayingService.state.hasActiveMedia,
              controllers.values.contains(where: { $0.viewState.isExpanded && $0.viewState.isHovering && $0.viewState.selectedTab == .nook }),
              abs(event.scrollingDeltaX) > 14,
              abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) * 1.6 else {
            return
        }
        let now = Date()
        guard now.timeIntervalSince(lastSwipeSkipTime) > 0.65 else { return }
        lastSwipeSkipTime = now
        if event.scrollingDeltaX < 0 {
            nowPlayingService.nextTrack()
        } else {
            nowPlayingService.previousTrack()
        }
    }
}
