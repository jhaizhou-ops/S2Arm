// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import SwiftUI

package extension View {
    /// 点弹窗外面（压暗的窗口）就关，和 Esc、手柄 B、「关闭」一样；上面还叠着一层时只关最上面那层。
    /// 弹窗里开着下拉选单时先收选单。写在 `launcherSheet()` 前面，才拿得到选单的状态
    /// 只给看的、改了立刻生效的弹窗用：填了一半的、要按「保存」的、要玩家做决定的、正在跑的都不要加，免得误点丢掉
    func launcherClickOutsideCloses(_ close: @escaping () -> Void) -> some View { modifier(ClickOutsideCloses(close: close)) }
}

private struct ClickOutsideCloses: ViewModifier {
    let close: () -> Void
    @Environment(\.launcherDropdownHost) private var dropdown
    func body(content: Content) -> some View {
        content.background(SheetClickOutside { if let dropdown, dropdown.request != nil { dropdown.close() } else { close() } })
    }
}

/// 弹窗开着时，系统不把点击交给下面的窗口，所以用本机监听看；事件照样往下传，不吞
private struct SheetClickOutside: NSViewRepresentable {
    let close: () -> Void
    func makeCoordinator() -> SheetOutsideClick { SheetOutsideClick() }
    func makeNSView(context: Context) -> Host { let host = Host(); host.click = context.coordinator; return host }
    func updateNSView(_ view: Host, context: Context) { context.coordinator.close = close }
    static func dismantleNSView(_ view: Host, coordinator: SheetOutsideClick) { coordinator.watch(nil) }

    final class Host: NSView {
        weak var click: SheetOutsideClick?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); click?.watch(window) }
    }
}

/// 按下和放开在屏幕上同一处才算点：按着底下的窗口拖动、拉大小，不算。窗口按背景就能拖，点的时候手一晃它也跟着走一两点，所以不能要求窗口没动
@MainActor package final class SheetOutsideClick {
    package var close: () -> Void = {}
    private weak var sheet: NSWindow?
    private var monitor: Any?
    private var pressed: (window: NSWindow, size: CGSize, at: CGPoint)?
    package init() {}

    package func watch(_ window: NSWindow?) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil; pressed = nil; sheet = window
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event.type, in: event.window, at: event.locationInWindow) }
            return event
        }
    }

    package func handle(_ type: NSEvent.EventType, in window: NSWindow?, at point: CGPoint) {
        let press = pressed; pressed = nil
        guard let sheet, let window, sheet.attachedSheet == nil, isBelow(window, sheet) else { return }
        let spot = window.convertPoint(toScreen: point)
        if type == .leftMouseDown {
            // 弹窗不是按键窗口：这一下是把 App 点回前面，或是收掉弹出面板
            if sheet.isKeyWindow, !onWindowButton(window, point) { pressed = (window, window.frame.size, spot) }
        } else if let press, press.window === window, press.size == window.frame.size, hypot(spot.x - press.at.x, spot.y - press.at.y) < 4 {
            close()
        }
    }

    private func isBelow(_ window: NSWindow, _ sheet: NSWindow) -> Bool {
        var next = sheet.sheetParent
        while let parent = next { if parent === window { return true }; next = parent.sheetParent }
        return false
    }
    private func onWindowButton(_ window: NSWindow, _ point: CGPoint) -> Bool {
        [.closeButton, .miniaturizeButton, .zoomButton].contains { kind in
            window.standardWindowButton(kind).map { $0.convert($0.bounds, to: nil).contains(point) } ?? false
        }
    }
}
