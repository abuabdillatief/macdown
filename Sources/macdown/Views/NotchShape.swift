import SwiftUI

private func buildNotchContourPath(
    in rect: CGRect,
    progress: CGFloat,
    isFlush: Bool,
    closeTopEdge: Bool
) -> Path {
    let t = min(max(progress, 0), 1)
    if !isFlush {
        let radius = 17 + (28 - 17) * t
        return RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect)
    }

    let ear = min(12 + (22 - 12) * t, rect.width * 0.14)
    let bottom = min(14 + (28 - 14) * t, min(rect.width * 0.4, rect.height * 0.7))

    var path = Path()
    // Top-left concave Apple-style ear emerging smoothly from y = minY (menu bar)
    path.move(to: CGPoint(x: rect.minX, y: rect.minY))
    path.addCurve(
        to: CGPoint(x: rect.minX + ear, y: rect.minY + ear),
        control1: CGPoint(x: rect.minX + ear * 0.55, y: rect.minY),
        control2: CGPoint(x: rect.minX + ear, y: rect.minY + ear * 0.42)
    )
    // Left vertical edge
    path.addLine(to: CGPoint(x: rect.minX + ear, y: rect.maxY - bottom))
    // Smooth continuous bottom-left corner
    path.addCurve(
        to: CGPoint(x: rect.minX + ear + bottom, y: rect.maxY),
        control1: CGPoint(x: rect.minX + ear, y: rect.maxY - bottom * 0.42),
        control2: CGPoint(x: rect.minX + ear + bottom * 0.42, y: rect.maxY)
    )
    // Bottom horizontal edge
    path.addLine(to: CGPoint(x: rect.maxX - ear - bottom, y: rect.maxY))
    // Smooth continuous bottom-right corner
    path.addCurve(
        to: CGPoint(x: rect.maxX - ear, y: rect.maxY - bottom),
        control1: CGPoint(x: rect.maxX - ear - bottom * 0.42, y: rect.maxY),
        control2: CGPoint(x: rect.maxX - ear, y: rect.maxY - bottom * 0.42)
    )
    // Right vertical edge
    path.addLine(to: CGPoint(x: rect.maxX - ear, y: rect.minY + ear))
    // Top-right concave ear flaring out into the menu bar
    path.addCurve(
        to: CGPoint(x: rect.maxX, y: rect.minY),
        control1: CGPoint(x: rect.maxX - ear, y: rect.minY + ear * 0.42),
        control2: CGPoint(x: rect.maxX - ear * 0.55, y: rect.minY)
    )
    if closeTopEdge {
        path.closeSubpath()
    }
    return path
}

struct MorphingNotchShape: Shape {
    var progress: CGFloat
    let isFlush: Bool

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        buildNotchContourPath(in: rect, progress: progress, isFlush: isFlush, closeTopEdge: true)
    }
}

struct MorphingNotchBorderShape: Shape {
    /// Open-top contour (when flush) so the border fades out of the menu bar with zero top seam.
    var progress: CGFloat
    let isFlush: Bool

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        buildNotchContourPath(in: rect, progress: progress, isFlush: isFlush, closeTopEdge: false)
    }
}

struct TopBezelFrameShape: Shape {
    var barThickness: CGFloat = 3.0
    var cornerRadius: CGFloat = 14.0

    func path(in rect: CGRect) -> Path {
        let bar = min(barThickness, rect.height)
        let r = min(cornerRadius, min(rect.width * 0.1, rect.height - bar))

        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: bar + r))
        path.addCurve(
            to: CGPoint(x: rect.maxX - r, y: bar),
            control1: CGPoint(x: rect.maxX, y: bar + r * 0.4),
            control2: CGPoint(x: rect.maxX - r * 0.4, y: bar)
        )
        path.addLine(to: CGPoint(x: rect.minX + r, y: bar))
        path.addCurve(
            to: CGPoint(x: rect.minX, y: bar + r),
            control1: CGPoint(x: rect.minX + r * 0.4, y: bar),
            control2: CGPoint(x: rect.minX, y: bar + r * 0.4)
        )
        path.closeSubpath()
        return path
    }
}
