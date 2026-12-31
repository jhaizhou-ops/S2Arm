// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import SwiftUI
import NXLauncher

struct CheatLine: PanelLine, Equatable {
    var id = "", height: CGFloat = 0
    /// 组名（文件、文件里的分组）
    var header = false
    var title = "", count: Int? = nil, note = ""
    /// 条目
    var on = false, busy = false, enabled = true
    var state = "", tone = PanelTone.plain, hint = ""
}

/// 文件、开关、生效状态都由游戏窗口（macos/cheat_panel.m）读写；这里只画和选
@MainActor final class CheatsModel: PanelModel {
    /// 目前分页看得到的
    @Published private(set) var lines: [CheatLine] = []
    enum Tab: String, CaseIterable { case all, on }
    @Published private(set) var tab = Tab.all
    private var all: [CheatLine] = []
    /// 换到「已开启」那一刻开着的：在这一页关掉也先留在原位，换分页才拿掉，免得清单一跳按到别的
    private var kept: Set<String> = []
    private var rows: [CheatLine] { all.filter { !$0.header } }
    func count(_ tab: Tab) -> Int { tab == .all ? rows.count : rows.filter(\.on).count }
    @Published private(set) var status = PanelStatus()
    @Published private(set) var failed = false
    /// 没有条目可开关：停在关闭
    override var initial: String? { usable ? lines.first { !$0.header }?.id ?? "tab " + tab.rawValue : "close" }
    /// 一直是这两个，不跟着停在哪里变；换手柄只换图标
    var hints: [(String, String)] { [("a", text("ingame.cheats.toggle", "Toggle")), ("b", text("ingame.close", "Close"))] }
    var usable: Bool { !failed && !rows.isEmpty }
    override var stops: [[String]] {
        (usable ? [Tab.allCases.map { "tab " + $0.rawValue }] + lines.filter { !$0.header }.map { [$0.id] } : []) + [["info"], ["close"]]
    }
    /// 从清单往上走，停在现在这个分页
    override func entry(_ row: [String]) -> String? { row.first?.hasPrefix("tab ") == true ? "tab " + tab.rawValue : row.first }
    func choose(_ next: Tab) {
        guard next != tab else { return }
        tab = next; kept = Set(rows.filter(\.on).map(\.id)); show(); scroller.top()
    }
    private func show() {
        var made: [CheatLine] = []
        if tab == .all { made = all } else {
            var head: CheatLine?
            for line in all {
                if line.header { head = line; continue }
                guard line.on || kept.contains(line.id) else { continue }
                if var group = head {
                    group.height = 22 + PanelMetrics.gap + (made.isEmpty ? 0 : PanelMetrics.group); group.count = 0
                    made.append(group); head = nil
                }
                if let at = made.lastIndex(where: \.header) { made[at].count = (made[at].count ?? 0) + 1 }
                made.append(line)
            }
        }
        if made != lines { lines = made }
    }

    override func apply(_ state: [String: Any]) {
        guard let groups = state["groups"] as? [[String: Any]] else { return }   // 只换按键图示的那种更新
        var made: [CheatLine] = []
        for group in groups {
            var head = CheatLine(id: "group \(made.count)", height: 22 + PanelMetrics.gap, header: true)
            head.title = group["title"] as? String ?? ""; head.count = group["count"] as? Int; head.note = group["error"] as? String ?? ""
            if !made.isEmpty { head.height += PanelMetrics.group }
            made.append(head)
            for row in group["rows"] as? [[String: Any]] ?? [] {
                var line = CheatLine(id: row["key"] as? String ?? "")
                line.title = row["name"] as? String ?? ""; line.hint = row["hint"] as? String ?? ""; line.state = row["state"] as? String ?? ""
                line.tone = PanelTone(rawValue: row["tone"] as? String ?? "") ?? .plain
                line.on = row["on"] as? Bool ?? false; line.busy = row["busy"] as? Bool ?? false; line.enabled = row["enabled"] as? Bool ?? true
                line.height = (line.hint.isEmpty ? PanelMetrics.row : PanelMetrics.tallRow) + PanelMetrics.gap
                made.append(line)
            }
        }
        if made != all { all = made; objectWillChange.send() }
        show()
        let now = PanelStatus(text: state["status"] as? String ?? "", tone: PanelTone(rawValue: state["tone"] as? String ?? "") ?? .plain,
                              dot: state["tone"] as? String != "plain")
        if now != status { status = now }
        if failed != (state["failed"] as? Bool ?? false) { failed.toggle() }
        if let toast = state["toast"] as? [String: String] { self.toast = PanelToast(title: toast["title"] ?? "", detail: toast["detail"] ?? "") }
    }
    override func press(_ id: String) {
        if id == "close" { close(); return }
        if let next = Tab.allCases.first(where: { "tab " + $0.rawValue == id }) { choose(next); return }
        if let line = lines.first(where: { $0.id == id && !$0.header }) { toggle(line) }
    }
    func toggle(_ line: CheatLine) {
        guard line.enabled, !line.busy else { return }
        toast = nil
        send(["type": "toggle", "key": line.id, "on": !line.on])
    }
    override func reveal(_ id: String) { reveal(id, in: lines) }
}

struct CheatsPanel: View {
    @ObservedObject var model: CheatsModel
    var body: some View {
        let t = model.text
        PanelFrame(model: model, title: t("cheats.title", "Cheats"), status: model.usable && model.status.tone == .plain ? PanelStatus() : model.status, busy: false,
                   tabbed: model.usable, hints: model.hints) {
            if model.usable { tabs }
            if model.failed {
                PanelEmpty(symbol: LauncherIcon.cheats, title: t("cheats.mac.readError", "Couldn’t read cheats"),
                           detail: t("ingame.cheats.readError.detail", "The file won’t open. Close and reopen this panel to try again"))
            } else if !model.usable {
                PanelEmpty(symbol: LauncherIcon.cheats, title: t("cheats.mac.empty", "No cheats for this game"),
                           detail: t("ingame.cheats.empty.detail", "Import them in S2Arm first, then reopen this panel"))
            } else if model.lines.isEmpty {
                PanelEmpty(symbol: LauncherIcon.cheats, title: t("ingame.cheats.noneOn", "No cheats turned on"), detail: t("ingame.cheats.noneOn.detail", "Turn on the ones you want under All"))
            } else {
                PanelList(lines: model.lines, scroller: model.scroller) { CheatRow(model: model, line: $0) }.padding(.top, LauncherTheme.Space.medium)
            }
        } extra: {
            Rectangle().fill(LauncherTheme.Colors.divider).frame(height: 1)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: LauncherTheme.Space.info) {
                    Text(t("ingame.cheats.note", "Takes effect in about 1 second")).font(LauncherTheme.TypeStyle.section).foregroundStyle(LauncherTheme.Colors.text).lineLimit(1)
                    PanelInfo(model: model, content: LauncherTipContent(points: [
                        t("ingame.cheats.info.saved", "Switches are remembered for the next time you play"),
                        t("ingame.cheats.info.off", "Turning one off stops further changes; values already changed may stay"),
                        t("ingame.cheats.info.import", "Newly imported files appear after you reopen this panel")]),
                              id: "ingame.cheats.info", leading: -200)
                }
                Text(t("ingame.cheats.risk", "May affect your save, so back it up first")).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.secondary).lineLimit(1)
            }
            .padding(.horizontal, PanelMetrics.inset).frame(maxWidth: .infinity, alignment: .leading).frame(height: 65)
        }
    }
}

extension CheatsPanel {
    /// 数量就是开了几项，右上只在有没生效的时候写
    private var tabs: some View {
        let t = model.text, all = CheatsModel.Tab.all, on = CheatsModel.Tab.on
        return VStack(spacing: 0) {
            LauncherTabs(options: [(all.rawValue, t("ingame.cheats.tab.all", "All")), (on.rawValue, t("ingame.cheats.tab.on", "On"))],
                         selection: model.tab.rawValue, idPrefix: "ingame.cheats.tab.", counts: [all.rawValue: model.count(all), on.rawValue: model.count(on)],
                         focused: CheatsModel.Tab.allCases.first { model.focused("tab " + $0.rawValue) }?.rawValue) { value in
                CheatsModel.Tab(rawValue: value).map(model.choose)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Rectangle().fill(LauncherTheme.Colors.divider).frame(height: 1)
        }
        .padding(.horizontal, PanelMetrics.inset)
    }
}

private struct CheatRow: View {
    @ObservedObject var model: CheatsModel
    let line: CheatLine
    @State private var hovered = false
    @State private var cut = false
    var body: some View {
        if line.header {
            PanelGroupTitle(title: line.title, count: line.count, note: line.note, noteColor: LauncherPalette.danger) { EmptyView() }
                .frame(height: line.height - PanelMetrics.gap, alignment: .bottom).padding(.bottom, PanelMetrics.gap)
        } else { row }
    }
    private var row: some View {
        let nav = model.focused(line.id), over = hovered && !model.navigating, lit = over || nav, usable = line.enabled
        return HStack(spacing: LauncherTheme.Space.medium) {
            VStack(alignment: .leading, spacing: 2) {
                PanelLineText(text: line.title, font: LauncherTheme.TypeStyle.body, color: usable ? LauncherTheme.Colors.text : LauncherTheme.Colors.disabled, measure: lit, cut: $cut)
                if !line.hint.isEmpty { Text(line.hint).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.secondary).lineLimit(1) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !line.state.isEmpty { Text(line.state).font(LauncherTheme.TypeStyle.caption).foregroundStyle(line.tone.color).lineLimit(1).fixedSize() }
            Toggle(line.title, isOn: Binding(get: { line.on }, set: { _ in model.toggle(line) }))
                .labelsHidden().toggleStyle(LauncherSwitchStyle()).disabled(!usable)
                .launcherFocusRing(nav, radius: LauncherTheme.Metrics.switchHeight / 2, outset: LauncherTheme.Focus.creamOutset)
                .accessibilityIdentifier("ingame.cheat." + line.id)
        }
        .padding(.horizontal, LauncherTheme.Metrics.rowInset).frame(height: line.height - PanelMetrics.gap)
        .launcherHighlight(hovered: over, focused: false)   // 框只画在开关上：只有开关能按
        .contentShape(Rectangle()).onHover { hovered = $0 }
        .panelTip(lit && cut, LauncherTipContent(name: line.title, points: line.hint.isEmpty ? [] : [[line.state, line.hint].filter { !$0.isEmpty }.joined(separator: model.text("ingame.comma", ", "))]))
    }
}
