// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import SwiftUI

/// 主窗口的大小和位置由 App 自己记：场景用了 `.restorationBehavior(.disabled)`（启动时一定开主窗口），SwiftUI 就不再存取窗口 frame，
/// `setFrameAutosaveName` / `saveFrame(usingName:)` 在这种窗口上也不写入（macOS 27.3 实测）。
enum LauncherWindowFrame {
    static let key = "launcher.windowFrame"

    static func save(_ frame: CGRect, to defaults: UserDefaults = .standard) { defaults.set(NSStringFromRect(frame), forKey: key) }

    static func saved(in defaults: UserDefaults = .standard) -> CGRect? {
        guard let text = defaults.string(forKey: key) else { return nil }
        let frame = NSRectFromString(text)
        return frame.width > 0 && frame.height > 0 ? frame : nil
    }

    /// 上次的 frame 放回现在的屏幕：缩到放得下、整个挪进可见范围。上次那块屏幕已经不在，或比默认窗口小时返回 nil，按默认大小和位置开
    static func fitted(_ frame: CGRect, visibleFrames: [CGRect], minSize: CGSize = .zero) -> CGRect? {
        func overlap(_ screen: CGRect) -> CGFloat { let r = screen.intersection(frame); return r.isNull ? 0 : r.width * r.height }
        guard let screen = visibleFrames.max(by: { overlap($0) < overlap($1) }), overlap(screen) > 0 else { return nil }
        let width = min(frame.width, screen.width), height = min(frame.height, screen.height)
        if width + 1 < minSize.width || height + 1 < minSize.height { return nil }
        return CGRect(x: min(max(frame.minX, screen.minX), screen.maxX - width),
                      y: min(max(frame.minY, screen.minY), screen.maxY - height), width: width, height: height)
    }

    /// `WindowPlacement` 的位置以主屏左上角为原点、往下为正；AppKit 的 frame 以主屏左下角为原点
    static func topLeft(_ frame: CGRect, primaryHeight: CGFloat) -> CGPoint { CGPoint(x: frame.minX, y: primaryHeight - frame.maxY) }

    @MainActor static func restored() -> WindowPlacement? {
        guard let primary = NSScreen.screens.first, let last = saved() else { return nil }
        func overlap(_ screen: CGRect) -> CGFloat { let r = screen.intersection(last); return r.isNull ? 0 : r.width * r.height }
        guard let target = NSScreen.screens.max(by: { overlap($0.visibleFrame) < overlap($1.visibleFrame) }),
              overlap(target.visibleFrame) > 0 else { return nil }
        let defaultSize = AppSetup.defaultWindowSize(displaySize: target.frame.size, visibleSize: target.visibleFrame.size)
        guard let frame = fitted(last, visibleFrames: NSScreen.screens.map(\.visibleFrame), minSize: defaultSize) else { return nil }
        return WindowPlacement(topLeft(frame, primaryHeight: primary.frame.height), size: frame.size)
    }
}

/// 放在主窗口内容后面：窗口移动、缩放后存下 frame。没显示出来（系统还在摆放）和全屏时不存，退出全屏后仍是原来的大小
struct LauncherWindowFrameKeeper: NSViewRepresentable {
    final class KeeperView: NSView {
        var save: (CGRect) -> Void = { LauncherWindowFrame.save($0) }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            for name in [NSWindow.didResizeNotification, NSWindow.didMoveNotification] {
                if let window { NotificationCenter.default.removeObserver(self, name: name, object: window) }
                if let newWindow { NotificationCenter.default.addObserver(self, selector: #selector(frameChanged), name: name, object: newWindow) }
            }
        }

        @objc private func frameChanged() {
            guard let window, window.isVisible, !window.styleMask.contains(.fullScreen) else { return }
            save(window.frame)
        }
    }
    func makeNSView(context: Context) -> KeeperView { KeeperView() }
    func updateNSView(_ nsView: KeeperView, context: Context) {}
}
