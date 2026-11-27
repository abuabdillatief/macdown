import AppKit
import Combine
import SwiftUI

@MainActor
final class AppStateCoordinator: ObservableObject {
    @Published var settings: AppSettings
    let usageMonitor: UsageMonitor
    let nowPlayingService: NowPlayingService
    let captionService: CaptionAndLyricsService
    let terminalService: QuickTerminalService
    let todoStore: TodoStore
    private var notchWindowManager: NotchWindowManager?
    private var cancellables = Set<AnyCancellable>()
    var openSettingsAction: (() -> Void)?

    init() {
        let loaded = AppSettings.load()
        self.settings = loaded
        self.usageMonitor = UsageMonitor(settings: loaded)
        self.nowPlayingService = NowPlayingService()
        self.captionService = CaptionAndLyricsService()
        self.terminalService = QuickTerminalService()
        self.todoStore = TodoStore()

        self.nowPlayingService.$state
            .sink { [weak self] media in
                guard let self else { return }
                self.captionService.update(for: media, enabled: self.settings.showMediaCaptions)
            }
            .store(in: &cancellables)
    }

    func startIfNeeded() {
        guard notchWindowManager == nil else { return }
        notchWindowManager = NotchWindowManager(
            settings: settings,
            usageMonitor: usageMonitor,
            nowPlayingService: nowPlayingService,
            captionService: captionService,
            terminalService: terminalService,
            todoStore: todoStore,
            onOpenSettings: { [weak self] in
                self?.openSettingsWindow()
            }
        )
    }

    func applySettings(_ updated: AppSettings) {
        self.settings = updated
        try? updated.save()
        usageMonitor.updateSettings(updated)
        notchWindowManager?.updateSettings(updated)
        captionService.update(for: nowPlayingService.state, enabled: updated.showMediaCaptions)
    }

    func openSettingsWindow() {
        NSApp.activate(ignoringOtherApps: true)
        openSettingsAction?()
    }
}

final class MacdownAppDelegate: NSObject, NSApplicationDelegate {
    weak var coordinator: AppStateCoordinator?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        Task { @MainActor in
            coordinator?.startIfNeeded()
        }
    }
}

@main
struct MacdownApp: App {
    @NSApplicationDelegateAdaptor(MacdownAppDelegate.self) private var appDelegate
    @StateObject private var coordinator = AppStateCoordinator()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("macdown Settings", id: "settings") {
            SettingsView(
                settings: $coordinator.settings,
                usageMonitor: coordinator.usageMonitor,
                onSettingsChanged: { updated in
                    coordinator.applySettings(updated)
                }
            )
            .onAppear {
                wireCoordinator()
            }
        }
        .windowResizability(.contentSize)

        MenuBarExtra {
            MenuBarView(
                settings: $coordinator.settings,
                usageMonitor: coordinator.usageMonitor,
                nowPlaying: coordinator.nowPlayingService,
                onSettingsChanged: { updated in
                    coordinator.applySettings(updated)
                },
                onOpenSettings: {
                    wireCoordinator()
                    coordinator.openSettingsWindow()
                }
            )
            .onAppear {
                wireCoordinator()
            }
        } label: {
            Image(nsImage: Self.menuBarTemplateIcon)
        }
    }

    /// Crisp 18x18 monochrome template icon mirroring macdown's minimalist screen + top-notch + down-arrow icon.
    private static let menuBarTemplateIcon: NSImage = {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: true) { rect in
            NSColor.black.setStroke()
            NSColor.black.setFill()

            // Minimal macOS display bezel outline
            let frameRect = NSRect(x: 1.5, y: 2.5, width: 15, height: 12)
            let framePath = NSBezierPath(roundedRect: frameRect, xRadius: 3.0, yRadius: 3.0)
            framePath.lineWidth = 1.4
            framePath.stroke()

            // Solid top-center notch dropping down
            let notchPath = NSBezierPath(roundedRect: NSRect(x: 6.0, y: 2.5, width: 6.0, height: 3.6), xRadius: 1.4, yRadius: 1.4)
            notchPath.fill()

            // Crisp downward chevron arrow centered below notch
            let arrow = NSBezierPath()
            arrow.move(to: NSPoint(x: 9.0, y: 8.2))
            arrow.line(to: NSPoint(x: 9.0, y: 12.2))
            arrow.move(to: NSPoint(x: 6.9, y: 10.3))
            arrow.line(to: NSPoint(x: 9.0, y: 12.4))
            arrow.line(to: NSPoint(x: 11.1, y: 10.3))
            arrow.lineWidth = 1.45
            arrow.lineCapStyle = .round
            arrow.lineJoinStyle = .round
            arrow.stroke()

            return true
        }
        image.isTemplate = true
        return image
    }()

    private func wireCoordinator() {
        appDelegate.coordinator = coordinator
        coordinator.openSettingsAction = {
            openWindow(id: "settings")
        }
        coordinator.startIfNeeded()
    }
}
