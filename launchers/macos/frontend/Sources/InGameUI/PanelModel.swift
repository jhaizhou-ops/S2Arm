// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import SwiftUI
import NXLauncher

/// 游戏窗口给的界面文字：键和英文兜底写在用到的地方，译文在 ios/l10n 的 S2ArmHost.strings（与 iOS 宿主同一份）
@MainActor struct PanelText {
    let lookup: (String, String) -> String
    func callAsFunction(_ key: String, _ fallback: String) -> String { lookup(key, fallback) }
    func callAsFunction(_ key: String, _ fallback: String, _ value: String) -> String { lookup(key, fallback).replacingOccurrences(of: "%@", with: value) }
}

/// 状态的颜色；名字由游戏窗口那边给
enum PanelTone: String {
    case plain, good, warning, bad
    var color: Color {
        switch self {
        case .plain: return LauncherTheme.Colors.secondary
        case .good: return LauncherPalette.ready
        case .warning: return LauncherPalette.warning
        case .bad: return LauncherPalette.danger
        }
    }
}

struct PanelStatus: Equatable { var text = "", tone = PanelTone.plain, dot = true }
struct PanelToast: Equatable { var title = "", detail = "", tone = PanelTone.bad }

/// 列表里的一行（组名、条目）：高度固定，滚到哪一行直接算得出来，不用等那一行画出来
protocol PanelLine: Identifiable where ID == String { var height: CGFloat { get } }

/// 游戏窗口送来的操作（手柄、键盘共用）
enum PanelInput: Int { case up = 1, down, left, right, accept, back, scan }

/// 两个面板共用：焦点在哪、上下左右怎么走、现在用的是手柄 / 键盘还是鼠标
@MainActor class PanelModel: ObservableObject {
    let text: PanelText
    let send: ([String: Any]) -> Void
    @Published var focus: String? { didSet { if focus != oldValue { tipOpen = false } } }
    /// 打开时什么都不选，用方向键走动了才画导航框；动鼠标就收起来，再按方向键从原来那一格接着走
    @Published var navigating = false { didSet { if !navigating { tipOpen = false } } }
    /// 导航停在 ⓘ 上按了确认：说明开着。再按一次、移开都收起（同启动器 LauncherInfoTip）
    @Published private(set) var tipOpen = false
    /// 底部的按键提示：没接手柄就不画
    @Published var glyphs: [String: String] = [:]
    /// 成功的说一声就收；没成功的留着，看完自己按 ×
    @Published var toast: PanelToast? {
        didSet {
            fading?.cancel(); fading = nil
            guard toast?.tone == .good else { return }
            fading = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                if !Task.isCancelled { withAnimation(.easeOut(duration: 0.2)) { self?.toast = nil } }
            }
        }
    }
    private var fading: Task<Void, Never>?
    let scroller = PanelScroller()
    init(text: PanelText, send: @escaping ([String: Any]) -> Void) { self.text = text; self.send = send }

    /// 从上到下一排一排，每排从左到右
    var stops: [[String]] { [] }
    /// 从别处走进这一排时先停在哪一格
    func entry(_ row: [String]) -> String? { row.first }
    func press(_ id: String) {}
    func scan() {}
    func close() { send(["type": "close"]) }
    func back() { close() }
    /// 焦点移动之后：列表滚到看得见
    func reveal(_ id: String) {}
    func apply(_ state: [String: Any]) {}

    func focused(_ id: String) -> Bool { navigating && focus == id }
    /// 上次按方向键时鼠标停在哪。清单自己滚动也会报「鼠标在上面」，真的挪了才算动鼠标
    private var pointer = NSPoint.zero
    func input(_ input: PanelInput) {
        pointer = NSEvent.mouseLocation
        switch input {
        case .back: back()
        case .scan: scan()
        case .accept:
            guard navigating, let focus, stops.joined().contains(focus) else { settle(); return }
            if focus == "info" { tipOpen.toggle() } else { press(focus) }
        default: move(input)
        }
    }
    /// 还没有焦点，或者焦点那一格不见了（删掉、搜索过滤）
    private func settle() {
        navigating = true
        if let focus, stops.joined().contains(focus) { return }
        focus = initial
        if let focus { reveal(focus) }
    }
    var initial: String? { stops.first.flatMap(entry) }
    private func move(_ input: PanelInput) {
        let rows = stops.filter { !$0.isEmpty }
        guard navigating, let focus, let row = rows.firstIndex(where: { $0.contains(focus) }), let column = rows[row].firstIndex(of: focus) else { settle(); return }
        var next: String?
        switch input {
        case .left: next = column > 0 ? rows[row][column - 1] : nil
        case .right: next = column + 1 < rows[row].count ? rows[row][column + 1] : nil
        case .up: next = row > 0 ? entry(rows[row - 1]) : nil
        default: next = row + 1 < rows.count ? entry(rows[row + 1]) : nil
        }
        if let next { self.focus = next; reveal(next) }
    }
    func pointed() {
        guard navigating else { return }
        let now = NSEvent.mouseLocation
        if hypot(now.x - pointer.x, now.y - pointer.y) > 2 { navigating = false }
    }
    func reveal<L: PanelLine>(_ id: String, in lines: [L]) {
        var y: CGFloat = 0
        for line in lines {
            if line.id == id { scroller.show(top: y, bottom: y + line.height); return }
            y += line.height
        }
    }
}

/// 列表的滚动区。直接滚它底下的 NSScrollView：行高都已知，不用等 LazyVStack 把那一行排出来
@MainActor final class PanelScroller {
    weak var view: NSScrollView?
    /// 上下各留出淡出的那一段，焦点那一行整行看得清
    func show(top: CGFloat, bottom: CGFloat) {
        guard let view, let document = view.documentView else { return }
        let clip = view.contentView, length = clip.bounds.height, limit = max(0, document.frame.height - length), room = LauncherScroll<EmptyView>.edge
        var y = clip.bounds.minY
        if top - room < y { y = top - room } else if bottom + room > y + length { y = bottom + room - length }
        y = min(max(0, y), limit)
        guard abs(y - clip.bounds.minY) > 0.5 else { return }
        clip.setBoundsOrigin(NSPoint(x: clip.bounds.minX, y: y)); view.reflectScrolledClipView(clip)
    }
    func top() { if let view { view.contentView.setBoundsOrigin(.zero); view.reflectScrolledClipView(view.contentView) } }
}
struct PanelScrollProbe: NSViewRepresentable {
    let scroller: PanelScroller
    final class Probe: NSView {
        weak var scroller: PanelScroller?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in if let self, let view = self.enclosingScrollView { self.scroller?.view = view } }
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Probe { let probe = Probe(); probe.scroller = scroller; return probe }
    func updateNSView(_ probe: Probe, context: Context) { probe.scroller = scroller }
}
