// Added by the Lagoon fork of Inco AI's Splash (Apache-2.0); see NOTICE.

import AppKit
import SwiftUI

/// Lagoon's mark, as the app icon draws it (app/AppIcon.icon/Assets/mark.svg, written from this
/// shape by dev/tools/lagoon_mark): a ring of reef open at its upper right, a pearl in the opening,
/// and two calm waves on the water it holds. `spread` is how far the water has settled, from 0, the
/// reef alone, to 1, the icon's pose; the mark keeps its place and size at every spread.
struct LagoonMark: Shape {
    var spread = 1.0

    var animatableData: Double {
        get { spread }
        set { spread = newValue }
    }

    /// The mark's center and the reef's radius on the icon's 1024-point canvas.
    private static let center = CGPoint(x: 512, y: 512)
    private static let radius: CGFloat = 300
    /// The reef's opening, centered on its upper right, in degrees either side of that center.
    private static let opening: Double = 22
    private static let reefWidth: CGFloat = 72
    private static let waveWidth: CGFloat = 52
    private static let pearlRadius: CGFloat = 44

    /// The reef: the whole ring but its opening, drawn clockwise from the opening's lower end.
    private static let reef = Path { path in
        path.addArc(center: center, radius: radius, startAngle: .degrees(-45 + opening),
                    endAngle: .degrees(315 - opening), clockwise: false)
    }

    /// A calm wave of `humps` humps, each `length` points long and `lift` high, from `start`, the
    /// first one up.
    private static func wave(from start: CGPoint, humps: Int, length: CGFloat = 64, lift: CGFloat = 24) -> Path {
        Path { path in
            path.move(to: start)
            for hump in 0..<humps {
                let x = start.x + CGFloat(hump) * length
                let rise = hump.isMultiple(of: 2) ? -lift : lift
                path.addCurve(to: CGPoint(x: x + length, y: start.y),
                              control1: CGPoint(x: x + length / 3, y: start.y + rise),
                              control2: CGPoint(x: x + 2 * length / 3, y: start.y + rise))
            }
        }
    }

    /// A long wave across the water and a shorter one below it, set off to the right.
    private static let waves = [wave(from: CGPoint(x: 352, y: 492), humps: 5),
                                wave(from: CGPoint(x: 448, y: 600), humps: 3)]

    private static var pearlCenter: CGPoint {
        CGPoint(x: center.x + radius * cos(-.pi / 4), y: center.y + radius * sin(-.pi / 4))
    }

    /// The icon's pose, by which the mark is placed: the reef's outer edge.
    private static let bounds = CGRect(x: center.x - radius - reefWidth / 2, y: center.y - radius - reefWidth / 2,
                                       width: 2 * radius + reefWidth, height: 2 * radius + reefWidth)

    /// The mark at `spread` on the icon's canvas, filled: the outline of every stroke.
    static func canvasPath(spread: Double = 1) -> Path {
        var mark = reef.strokedPath(StrokeStyle(lineWidth: reefWidth, lineCap: .round))
        let stroke = StrokeStyle(lineWidth: waveWidth, lineCap: .round)
        for wave in waves where spread > 0 {
            mark = mark.union(wave.trimmedPath(from: 0, to: spread).strokedPath(stroke))
        }
        // The pearl comes as the waves reach their full length.
        let pearl = min(max((spread - 0.75) / 0.25, 0), 1)
        if pearl > 0 {
            let r = pearlRadius * pearl
            let c = pearlCenter
            mark = mark.union(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)))
        }
        return mark
    }

    func path(in rect: CGRect) -> Path {
        let bounds = Self.bounds
        let scale = min(rect.width / bounds.width, rect.height / bounds.height)
        return Self.canvasPath(spread: spread).applying(CGAffineTransform(translationX: -bounds.midX, y: -bounds.midY)
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: rect.midX, y: rect.midY)))
    }

    /// The mark as the menu bar shows the app: in the menu bar's own color, faint until a model
    /// serves.
    static func menuBarImage(serving: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { rect in
            NSColor.black.withAlphaComponent(serving ? 1 : 0.45).setFill()
            NSBezierPath(cgPath: LagoonMark().path(in: rect.insetBy(dx: 1, dy: 1)).cgPath).fill()
            return true
        }
        image.isTemplate = true
        return image
    }
}
