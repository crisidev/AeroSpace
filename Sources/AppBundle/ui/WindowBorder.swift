import AppKit
import Common
import SwiftUI

// Fork-only feature: draw a colored (optionally gradient) border around every visible window,
// with distinct active/inactive styling. Upstream rejects native borders (issue #85), so this
// lives entirely in new files; the only edits to upstream files are two call sites in
// refresh.swift and one line each in Config.swift / parseConfig.swift.
//
// Approach (adapted from the community PR nikitabobko/AeroSpace#2107, focused-only -> all
// windows): one transparent, click-through overlay NSPanel per window, reused across refreshes
// and driven from the end of `layoutWorkspaces()`.

/// A transparent, click-through overlay panel that strokes a border around one window.
/// (Not `NSPanelHud`: that base class enables a shadow and doesn't ignore mouse events.)
final class BorderPanel: NSPanel {
    private var hosting: NSHostingView<WindowBorderView>?
    private var lastFrame: NSRect?
    private var lastFocused: Bool?
    private var lastConfig: WindowBorderConfig?

    init() {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false,
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        ignoresMouseEvents = true
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    @MainActor
    func update(rect: Rect, isFocused: Bool, config: WindowBorderConfig) {
        let w = CGFloat(config.width)
        // `inset` pulls the stroke back into the window so the window's own rounded corner masks
        // any radius mismatch (macOS exposes no per-window corner radius). Clamp to [0, width].
        let inset = CGFloat(min(max(config.inset, 0), config.width))
        let grow = w - inset // net expansion beyond the window edge on every side
        // AeroSpace `Rect` is top-left origin (y grows down). Convert back to Cocoa (bottom-left
        // origin) against the main monitor and expand by `grow` on every side. Global space, so
        // this one flip is correct across all monitors.
        let cocoaY = mainMonitor.height - rect.topLeftY - rect.height
        let frame = NSRect(
            x: rect.topLeftX - grow,
            y: cocoaY - grow,
            width: rect.width + 2 * grow,
            height: rect.height + 2 * grow,
        )

        // Skip redundant work when nothing changed (refresh sessions fire often).
        if lastFrame == frame, lastFocused == isFocused, lastConfig == config { return }
        lastFrame = frame
        lastFocused = isFocused
        lastConfig = config

        // Outer radius = the window's apparent radius plus how far the stroke sits outside the
        // window edge (`grow`), so the outer edge stays concentric with the window corner.
        let view = WindowBorderView(
            style: config.borderStyle(isFocused: isFocused),
            width: w,
            cornerRadius: CGFloat(config.radius) + grow,
        )
        if let hosting {
            hosting.rootView = view
        } else {
            let hostingView = NSHostingView(rootView: view)
            contentView?.addSubview(hostingView)
            hosting = hostingView
        }
        hosting?.frame = NSRect(origin: .zero, size: frame.size)
        setFrame(frame, display: true)
        orderFrontRegardless()
    }
}

struct WindowBorderView: View {
    let style: AnyShapeStyle
    let width: CGFloat
    let cornerRadius: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .strokeBorder(style, lineWidth: width)
    }
}

/// Owns the pool of overlay panels (one per window, keyed by `windowId`) and reconciles it
/// against the set of currently visible windows on each refresh.
@MainActor
final class WindowBorderManager {
    static let shared = WindowBorderManager()
    private var panels: [UInt32: BorderPanel] = [:]

    private init() {}

    func refresh(_ borders: [(windowId: UInt32, rect: Rect, isFocused: Bool)]) {
        let wanted = Set(borders.map(\.windowId))
        // Retire panels for windows that are no longer visible. Snapshot the keys first — never
        // mutate `panels` while iterating it.
        for id in Array(panels.keys) where !wanted.contains(id) {
            panels[id]?.orderOut(nil)
            panels[id]?.close()
            panels[id] = nil
        }
        let cfg = config.border
        for border in borders {
            let panel: BorderPanel
            if let existing = panels[border.windowId] {
                panel = existing
            } else {
                panel = BorderPanel()
                panels[border.windowId] = panel
            }
            panel.update(rect: border.rect, isFocused: border.isFocused, config: cfg)
        }
    }

    func hideAll() {
        for panel in panels.values {
            panel.orderOut(nil)
            panel.close()
        }
        panels.removeAll()
    }
}

/// Recompute all window borders to match the current focus, layout, and config.
/// Called at the end of `layoutWorkspaces()`, which already runs after every focus / move /
/// resize / workspace / space change.
@MainActor
func refreshWindowBorders() async {
    guard config.border.enabled else {
        WindowBorderManager.shared.hideAll()
        return
    }
    let focusedId = focus.windowOrNil?.windowId
    var borders: [(windowId: UInt32, rect: Rect, isFocused: Bool)] = []
    var seen = Set<UInt32>()
    for monitor in monitors {
        // Only the active workspace of each monitor is visible. Off-workspace windows are parked
        // in a corner (`hideInCorner`) and must not get a border.
        for window in monitor.activeWorkspace.allLeafWindowsRecursive {
            if window.isFullscreen { continue } // a screen-filling border is pointless
            if !seen.insert(window.windowId).inserted { continue }
            // Tiling windows have a fresh cached rect (no AX call). Floating / mouse-dragged
            // windows leave it nil, so fall back to a live AX read for those few.
            // (Can't use `??` here: `await` isn't allowed inside its non-async autoclosure.)
            var rect = window.lastAppliedLayoutPhysicalRect
            if rect == nil { rect = try? await window.getAxRect(.cancellable) }
            guard let rect, rect.width > 0, rect.height > 0 else { continue }
            borders.append((window.windowId, rect, window.windowId == focusedId))
        }
    }
    WindowBorderManager.shared.refresh(borders)
}

extension WindowBorderConfig {
    /// Build the SwiftUI stroke style for the given focus state, honoring the opacity percentage
    /// and (when enabled with >= 2 valid colors) the gradient.
    @MainActor
    func borderStyle(isFocused: Bool) -> AnyShapeStyle {
        let opacityFactor = CGFloat(min(max(opacity, 0), 100)) / 100
        func apply(_ color: NSColor) -> Color {
            Color(nsColor: color.withAlphaComponent(color.alphaComponent * opacityFactor))
        }
        if gradient.enabled {
            let hexes = isFocused ? gradient.activeColors : gradient.inactiveColors
            let colors = hexes.compactMap { NSColor(argbHex: $0) }.map(apply)
            if colors.count >= 2 {
                let (start, end) = unitPoints(forAngleDegrees: gradient.angle)
                return AnyShapeStyle(LinearGradient(colors: colors, startPoint: start, endPoint: end))
            }
            if let only = colors.first { return AnyShapeStyle(only) }
            // gradient enabled but no valid colors -> fall through to the solid color
        }
        let hex = isFocused ? activeColor : inactiveColor
        return AnyShapeStyle(apply(NSColor(argbHex: hex) ?? .systemGreen))
    }
}

private func unitPoints(forAngleDegrees angle: Int) -> (start: UnitPoint, end: UnitPoint) {
    let radians = Double(angle) * .pi / 180
    let dx = CGFloat(cos(radians) / 2)
    let dy = CGFloat(sin(radians) / 2)
    return (UnitPoint(x: 0.5 - dx, y: 0.5 - dy), UnitPoint(x: 0.5 + dx, y: 0.5 + dy))
}

extension NSColor {
    /// Parse an `0xAARRGGBB` (or `0xRRGGBB`) hex string, matching the format used by
    /// JankyBorders config (e.g. `0xff12B981`).
    convenience init?(argbHex: String) {
        var str = argbHex.trimmingCharacters(in: .whitespaces).lowercased()
        if str.hasPrefix("0x") { str.removeFirst(2) }
        if str.hasPrefix("#") { str.removeFirst() }
        guard let value = UInt64(str, radix: 16) else { return nil }
        let a: CGFloat
        let r: CGFloat
        let g: CGFloat
        let b: CGFloat
        switch str.count {
            case 8: // AARRGGBB
                a = CGFloat((value >> 24) & 0xFF) / 255
                r = CGFloat((value >> 16) & 0xFF) / 255
                g = CGFloat((value >> 8) & 0xFF) / 255
                b = CGFloat(value & 0xFF) / 255
            case 6: // RRGGBB
                a = 1
                r = CGFloat((value >> 16) & 0xFF) / 255
                g = CGFloat((value >> 8) & 0xFF) / 255
                b = CGFloat(value & 0xFF) / 255
            default:
                return nil
        }
        self.init(srgbRed: r, green: g, blue: b, alpha: a)
    }
}
