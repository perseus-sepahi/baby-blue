// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.

import AppKit
import Observation
import SwiftUI

/// The zoom now, which every view that sizes its text by it (`Zoom.callout` and the like) reads, and
/// so draws again as it changes.
@Observable
final class ZoomLevel: @unchecked Sendable {
    static let shared = ZoomLevel()
    var factor: Double = 1
}

/// How large the app draws: every text and the sidebar and panels with them, the conversation and
/// the composer's text, in steps from 75% to 200%, kept between launches. ⌘+ (or ⌘=) makes it
/// larger, ⌘− smaller, ⌘0 actual size.
enum Zoom {
    /// `size`, a size at actual size, at the zoom now.
    static func scaled(_ size: CGFloat) -> CGFloat { size * ZoomLevel.shared.factor }

    // The system's text styles at the zoom: their macOS sizes at actual size.
    static var largeTitle: Font { .system(size: scaled(26)) }
    static var title2: Font { .system(size: scaled(17)) }
    static var title3: Font { .system(size: scaled(15)) }
    static var headline: Font { .system(size: scaled(13), weight: .bold) }
    static var body: Font { .system(size: scaled(13)) }
    static var callout: Font { .system(size: scaled(12)) }
    static var subheadline: Font { .system(size: scaled(11)) }
    static var footnote: Font { .system(size: scaled(10)) }
    static var caption: Font { .system(size: scaled(10)) }
    static var caption2: Font { .system(size: scaled(10)) }

    /// A width at the zoom, grown less than text past 140% so that the window keeps room for the
    /// conversation.
    static func width(_ width: CGFloat) -> CGFloat { width * min(ZoomLevel.shared.factor, 1.4) }

    static let steps: [Double] = [0.75, 0.85, 1, 1.15, 1.3, 1.5, 1.75, 2]
    static let key = "zoom"

    static func larger(than zoom: Double) -> Double { steps.first { $0 > zoom + 0.001 } ?? steps.last! }
    static func smaller(than zoom: Double) -> Double { steps.last { $0 < zoom - 0.001 } ?? steps.first! }

    /// The zoom kept in `defaults`, one of the steps; actual size where none is.
    static func kept(_ defaults: UserDefaults) -> Double {
        let kept = defaults.double(forKey: key)
        return steps.min { abs($0 - kept) < abs($1 - kept) }.flatMap { abs($0 - kept) < 0.01 ? $0 : nil } ?? 1
    }

    /// What a key press asks of the zoom, if it is one of its keys: +1 larger, -1 smaller, 0 actual
    /// size. ⌘= is ⌘+ unshifted, as browsers take it; the keypad's + and − count too.
    static func change(for event: NSEvent) -> Int? {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard modifiers == .command || modifiers == [.command, .shift] else { return nil }
        switch event.charactersIgnoringModifiers {
        case "=", "+": return 1
        case "-", "_": return modifiers == .command ? -1 : nil
        case "0": return modifiers == .command ? 0 : nil
        default: return nil
        }
    }
}

extension AppState {
    func zoomIn() { zoom = Zoom.larger(than: zoom) }
    func zoomOut() { zoom = Zoom.smaller(than: zoom) }
    func actualSize() { zoom = 1 }

    /// Takes the zoom's keys before the menus do, so that ⌘= works as ⌘+ does on every keyboard.
    func watchZoomKeys() -> Any? {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let change = Zoom.change(for: event) else { return event }
            switch change {
            case 1: zoomIn()
            case -1: zoomOut()
            default: actualSize()
            }
            return nil
        }
    }
}
