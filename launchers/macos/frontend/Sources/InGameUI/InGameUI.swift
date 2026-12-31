// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import SwiftUI
import NXLauncher

// 游戏窗口（macos/ingame_panel.m，Objective-C）装载这个库，画面板用的是启动器那一套共用元件。
// 两边只经下面三个 C 函数来往：建视图、送状态、送手柄 / 键盘操作。全部在主线程调用

/// 面板视图：Objective-C 那边只当它是 NSView
@MainActor final class InGameView: NSHostingView<AnyView> {
    var model: PanelModel?
    var apply: ([String: Any]) -> Void = { _ in }
    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { false }
    /// 游戏在别的窗口后面时，点一下开关就算数
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// 搜索框：按 A / 回车停在框上时进去打字
    func editText() { if let field = Self.field(in: self) { window?.makeFirstResponder(field) } }
    private static func field(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable { return field }
        for child in view.subviews { if let found = field(in: child) { return found } }
        return nil
    }
}

@_cdecl("s2a_ingame_view") public func s2aInGameView(_ kind: NSString, _ config: NSDictionary, _ text: @escaping @convention(block) (NSString, NSString) -> NSString,
                                                    _ event: @escaping @convention(block) (NSDictionary) -> Void) -> NSView {
    MainActor.assumeIsolated {
        let words = PanelText { text($0 as NSString, $1 as NSString) as String }
        let send: ([String: Any]) -> Void = { event($0 as NSDictionary) }
        let config = config as? [String: Any] ?? [:]
        let view: InGameView
        switch kind {
        case "cheats":
            let model = CheatsModel(text: words, send: send)
            view = InGameView(rootView: AnyView(CheatsPanel(model: model))); view.model = model
        case "amiibo":
            let model = AmiiboModel(text: words, send: send, config: config)
            view = InGameView(rootView: AnyView(AmiiboPanel(model: model))); view.model = model
            model.edit = { [weak view] in view?.editText() }
            model.window = { [weak view] in view?.window }
        default:
            view = InGameView(rootView: AnyView(InGameBanner(config: config)))
            view.apply = { [weak view] in view?.rootView = AnyView(InGameBanner(config: $0)) }
        }
        if let model = view.model { view.apply = { model.common($0); model.apply($0) }; view.sizingOptions = [] } else { view.sizingOptions = [.intrinsicContentSize] }
        view.appearance = NSAppearance(named: .darkAqua)
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }
}
@_cdecl("s2a_ingame_update") public func s2aInGameUpdate(_ view: NSView, _ state: NSDictionary) {
    MainActor.assumeIsolated { (view as? InGameView)?.apply(state as? [String: Any] ?? [:]) }
}
@_cdecl("s2a_ingame_input") public func s2aInGameInput(_ view: NSView, _ input: Int32) {
    MainActor.assumeIsolated { if let input = PanelInput(rawValue: Int(input)) { (view as? InGameView)?.model?.input(input) } }
}

extension PanelModel {
    /// 两个面板都有的状态：手柄的按键图示
    func common(_ state: [String: Any]) {
        if let glyphs = state["glyphs"] as? [String: String] {
            if glyphs != self.glyphs { self.glyphs = glyphs }
        }
    }
}

/// 画面顶部的提示：游戏在等 amiibo，或面板关掉之后的扫描结果。不接鼠标
struct InGameBanner: View {
    let config: [String: Any]
    var body: some View {
        let icon = config["icon"] as? String ?? "", tone = PanelTone(rawValue: config["tone"] as? String ?? "") ?? .good
        let keys = config["keys"] as? [String] ?? [], detail = config["detail"] as? String ?? ""
        HStack(spacing: LauncherTheme.Space.medium) {
            Image(systemName: icon).font(.system(size: LauncherTheme.IconSize.row, weight: .medium)).foregroundStyle(tone == .plain ? LauncherTheme.Colors.text : tone.color).frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(config["title"] as? String ?? "").font(LauncherTheme.TypeStyle.section).foregroundStyle(LauncherTheme.Colors.text)
                if !detail.isEmpty { Text(detail).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.secondary) }
            }
            if !keys.isEmpty {
                HStack(spacing: 6) {
                    if let pad = config["pad"] as? [String], !pad.isEmpty {   // 这只手柄上的键：Home，或同时按的两颗
                        ForEach(pad, id: \.self) { PadKeyCap(name: $0) }
                        Text(config["or"] as? String ?? "").font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.secondary)
                    }
                    ForEach(keys, id: \.self) { key in
                        Text(key).font(LauncherTheme.TypeStyle.captionStrong).foregroundStyle(LauncherTheme.Colors.text)
                            .frame(minWidth: 24, minHeight: 24)
                            .background(LauncherTheme.Colors.control, in: RoundedRectangle(cornerRadius: LauncherTheme.Radius.small))
                            .overlay { RoundedRectangle(cornerRadius: LauncherTheme.Radius.small).strokeBorder(LauncherTheme.Colors.borderStrong) }
                    }
                }
            }
        }
        .lineLimit(1).fixedSize()
        .padding(.horizontal, LauncherTheme.Space.large).padding(.vertical, LauncherTheme.Space.medium)
        .launcherFloatingSurface(radius: PanelMetrics.radius)
        .background { RoundedRectangle(cornerRadius: PanelMetrics.radius, style: .continuous).fill(LauncherPalette.floating.opacity(0.3)) }
        .overlay { RoundedRectangle(cornerRadius: PanelMetrics.radius, style: .continuous).strokeBorder(LauncherTheme.Colors.border) }
        .allowsHitTesting(false).accessibilityElement(children: .combine)
        .environment(\.colorScheme, .dark)
    }
}

/// 提示里的手柄键：系统符号名，或 `create`（PlayStation 的 Create，系统没有公开的图示）
struct PadKeyCap: View {
    let name: String
    var body: some View {
        Group {
            if name == "create" { CreateRays().stroke(style: StrokeStyle(lineWidth: 1.6, lineCap: .round)).frame(width: 12, height: 9) }
            else { Image(systemName: PadKeyArt.drawable(name)).font(.system(size: LauncherTheme.IconSize.small, weight: .semibold)) }
        }
        .foregroundStyle(LauncherTheme.Colors.text)
        .frame(width: 24, height: 24).background(LauncherTheme.Colors.borderStrong, in: Circle())
    }
}
/// 三道往上散开的短线，跟手柄上印的一样
private struct CreateRays: Shape {
    func path(in r: CGRect) -> Path {
        var path = Path()
        for (from, to) in [(CGPoint(x: 0.27, y: 1), CGPoint(x: 0, y: 0.25)), (CGPoint(x: 0.5, y: 0.85), CGPoint(x: 0.5, y: 0)), (CGPoint(x: 0.73, y: 1), CGPoint(x: 1, y: 0.25))] {
            path.move(to: CGPoint(x: r.minX + from.x * r.width, y: r.minY + from.y * r.height))
            path.addLine(to: CGPoint(x: r.minX + to.x * r.width, y: r.minY + to.y * r.height))
        }
        return path
    }
}
