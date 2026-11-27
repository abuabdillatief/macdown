import AppKit
import CoreGraphics
import Foundation

enum NotchGeometry {
    static let compactPillSize = CGSize(width: 280, height: 34)
    static let compactMediaPillSize = CGSize(width: 332, height: 34)
    static let expandedCardSize = CGSize(width: 620, height: 390)
    static let panelHeight: CGFloat = 424
    static let topEdgeTriggerWidth: CGFloat = 480
    static let topEdgeTriggerHeight: CGFloat = 28

    static func hasHardwareNotch(
        safeAreaTop: CGFloat,
        auxLeft: CGRect?,
        auxRight: CGRect?
    ) -> Bool {
        if safeAreaTop > 0 {
            return true
        }
        if let auxLeft, let auxRight, !auxLeft.isEmpty, !auxRight.isEmpty {
            return true
        }
        return false
    }

    @MainActor
    static func hasHardwareNotch(screen: NSScreen) -> Bool {
        hasHardwareNotch(
            safeAreaTop: screen.safeAreaInsets.top,
            auxLeft: screen.auxiliaryTopLeftArea,
            auxRight: screen.auxiliaryTopRightArea
        )
    }

    @MainActor
    static func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    static func panelFrame(
        for screenFrame: CGRect,
        height: CGFloat = panelHeight
    ) -> CGRect {
        CGRect(
            x: round(screenFrame.minX),
            y: round(screenFrame.maxY - height),
            width: round(screenFrame.width),
            height: round(height)
        )
    }

    static func topOffset(hasHardwareNotch: Bool, style: NotchDisplayStyle) -> CGFloat {
        switch style {
        case .alwaysFlush:
            return 0
        case .floatingIsland:
            return 6
        case .adaptive:
            return hasHardwareNotch ? 0 : 6
        }
    }

    static func isFlush(hasHardwareNotch: Bool, style: NotchDisplayStyle) -> Bool {
        topOffset(hasHardwareNotch: hasHardwareNotch, style: style) == 0
    }

    static func topTriggerRectInScreen(
        for screenFrame: CGRect,
        visibleFrame: CGRect? = nil
    ) -> CGRect {
        let width = min(topEdgeTriggerWidth, screenFrame.width * 0.45)
        let menuBarHeight = visibleFrame.map { max(0, screenFrame.maxY - $0.maxY) } ?? 0
        let height = max(topEdgeTriggerHeight, menuBarHeight)
        return CGRect(
            x: screenFrame.midX - width / 2.0,
            y: screenFrame.maxY - height,
            width: width,
            height: height
        )
    }

    static func revealedInteractiveRectInScreen(
        for screenFrame: CGRect,
        topOffset: CGFloat
    ) -> CGRect {
        CGRect(
            x: screenFrame.midX - expandedCardSize.width / 2.0,
            y: screenFrame.maxY - topOffset - expandedCardSize.height,
            width: expandedCardSize.width,
            height: expandedCardSize.height
        )
    }

    static func interactiveRectInScreen(
        panelFrame: CGRect,
        isExpanded: Bool,
        hasActiveMedia: Bool = false,
        topOffset: CGFloat,
        compactWidth: CGFloat? = nil,
        compactHeight: CGFloat = compactPillSize.height
    ) -> CGRect {
        if isExpanded {
            return revealedInteractiveRectInScreen(for: panelFrame, topOffset: topOffset)
        }
        let defaultCompactWidth = hasActiveMedia ? compactMediaPillSize.width : compactPillSize.width
        let width = compactWidth ?? defaultCompactWidth
        let x = panelFrame.midX - width / 2.0
        let y = panelFrame.maxY - topOffset - compactHeight
        return CGRect(x: x, y: y, width: width, height: compactHeight)
    }
}
