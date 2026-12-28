// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 任务整页：左边清单（出包、装置两页），右边选中那一件的进度、结果和详细记录。离开这一页不会停任务。
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

/// 任务上写的字：清单、详情、停止确认共用
@MainActor struct TaskText {
    let loc: Localizer

    static func verb(_ t: LauncherTask) -> String {
        switch t.kind {
        case .export, .prepare: return t.device == nil ? "pack" : "send"
        case .install: return t.device == nil ? "export" : "install"
        case .pushSelected: return "update"
        case .installUpdate: return t.device == nil ? "export" : "update"
        case .installRemove: return "remove"
        case .installRestore: return "restore"
        case .installTV: return "install"
        case .exportTV: return "export"
        case .phoneIdentity: return "identity"
        case .delete: return "delete"
        case .moveGame: return "move"
        case .clearCache: return "clear"
        case .importGames: return "import"
        case .setupLibrary: return "library"
        default: return "tool"
        }
    }
    func noun(_ t: LauncherTask) -> String { loc.t("task.verb." + Self.verb(t)) }
    /// 「{0}」换成这件事的名字；拼音文字的动作名放在句子中间时小写
    func about(_ key: String, _ t: LauncherTask) -> String {
        let s = loc.t(key), n = noun(t)
        return s.replacingOccurrences(of: "{0}", with: s.hasPrefix("{0}") ? n : n.prefix(1).lowercased() + n.dropFirst())
    }
    func name(_ t: LauncherTask) -> String {
        switch t.kind {
        case .installUpdate, .installRestore, .phoneIdentity: return "S2Arm"
        case .downloadMetal, .downloadIosPlatform, .installDotnet: return loc.backend(t.name)
        default: return t.name.isEmpty ? noun(t) : t.name
        }
    }
    /// 清单那一行小字
    func status(_ t: LauncherTask) -> String {
        let pack = Self.verb(t) == "pack"
        switch t.state {
        case .running: return t.fraction.map { (pack ? "" : noun(t) + " ") + "\(Int($0 * 100))%" } ?? about("task.doing", t)
        case .stopping: return loc.t("task.stopping")
        case .waiting(let w): return loc.t("task.wait." + w.reason.rawValue)
        case .queued: return loc.t(t.note.isEmpty ? "task.queued" : t.note)
        case .completed: return pack ? loc.t("task.done") : about("task.done.verb", t)
        case .failed: return t.session?.wrong(in: t) == .reconnect ? loc.t("task.wait.lost") : about("task.failed", t)
        case .cancelled: return loc.t(t.note.isEmpty ? "task.cancelled" : t.note)
        }
    }
    func color(_ t: LauncherTask) -> Color {
        switch t.state {
        case .waiting: return LauncherPalette.warning
        case .failed: return LauncherPalette.danger
        case .completed: return LauncherPalette.ready
        default: return LauncherTheme.Colors.secondary
        }
    }
    /// 详情标题旁边：做什么、做到哪台
    func sub(_ t: LauncherTask) -> String {
        guard let device = t.device else {
            return ([noun(t)] + (t.platforms.isEmpty ? [] : [t.platforms.map { $0.title(loc) }.joined(separator: loc.t("task.and"))])).joined(separator: " · ")
        }
        return loc.t("task.sub." + Self.verb(t)).replacingOccurrences(of: "{0}", with: deviceName(device))
            .replacingOccurrences(of: "{1}", with: restoreLabel(t.session?.version ?? "", loc))
    }
    func deviceName(_ d: TaskDevice) -> String { d.name.isEmpty ? (d.kind.isEmpty ? "iPhone / iPad" : d.kind) : d.name }
}

private extension JobSession {
    /// 等重新连线等到超时才没成的
    func wrong(in t: LauncherTask) -> JobWait.Reason? {
        let code = t.push?.code ?? failureCode
        return code == "device_disconnected" ? .reconnect : nil
    }
}

extension ExportPlatform {
    /// 任务里的小图标：Android 用机器人，其余同平台卡
    var mark: String { self == .android ? "android" : symbol }
}

@MainActor extension TaskDevice {
    var symbol: String { tv ? "appletv" : android ? "android" : S2ArmLauncherModel.deviceSymbol(kind) }
}

/// 平台、装置的小图标：一律白灰，不拿来表示做没做完
struct PlatformMark: View {
    let symbol: String
    var size = LauncherTheme.IconSize.small
    var body: some View {
        Group {
            if symbol == "appletv" { AppleTVGlyph(width: size + 6) }
            else if symbol == "android" { AndroidGlyph().scaleEffect((size + 2) / 22).frame(width: size + 2, height: size) }
            else { Image(systemName: symbol).font(.system(size: size, weight: .medium)) }
        }
        .foregroundStyle(LauncherTheme.Colors.secondary)
    }
}

struct TaskPage: View {
    @ObservedObject var model: S2ArmLauncherModel
    @ObservedObject var covers: CoverCache
    @EnvironmentObject var loc: Localizer
    let install: (String) -> Void
    let freeSpace: (String) -> Void
    let uiLanguage: String
    /// 窄窗口：先看清单，点一行才进详情
    @State private var opened = false

    static let listWidth: CGFloat = 376
    static let twoColumns: CGFloat = 1040
    private var text: TaskText { TaskText(loc: loc) }

    var body: some View {
        let all = model.tasks, selected = model.selectedTask(all)
        GeometryReader { area in
            let narrow = area.size.width < Self.twoColumns
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: LauncherTheme.Space.section) {
                    header(all, back: narrow && opened && selected != nil)
                    if all.isEmpty { empty }
                    else if narrow {
                        if opened, let selected { detail(selected) } else { list(all, selected: nil) }
                    } else {
                        HStack(alignment: .top, spacing: 0) {
                            list(all, selected: selected?.id).frame(width: Self.listWidth)
                            Rectangle().fill(LauncherTheme.Colors.divider).frame(width: 1).frame(maxHeight: .infinity)
                                .padding(.horizontal, LauncherTheme.Space.page).accessibilityHidden(true)
                            if let selected { detail(selected) }
                        }
                    }
                }
                .padding(.horizontal, LauncherTheme.Metrics.libraryInset).padding(.top, LauncherTheme.Space.page).padding(.bottom, LauncherTheme.Space.section)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                Rectangle().fill(LauncherTheme.Colors.border).frame(height: 1)
                footer(narrow && !opened ? nil : selected)
            }
        }
        .sheet(item: Binding(get: { all.first { $0.id == model.taskConfirm && $0.action != .none } }, set: { if $0 == nil { model.taskConfirm = nil } })) { task in
            TaskConfirmSheet(model: model, task: task).environmentObject(loc)
        }
        .onChange(of: all.first { $0.id == model.taskConfirm }?.action == LauncherTask.Action.none) { over in if over { model.taskConfirm = nil } }   // 问着的时候它做完了，或开始装进手机
        .accessibilityElement(children: .contain).accessibilityIdentifier("tasks.page")
    }

    private func header(_ all: [LauncherTask], back: Bool) -> some View {
        HStack(spacing: LauncherTheme.Space.medium) {
            if back {
                Button { opened = false } label: { Image(systemName: "chevron.left") }.controllerButtonStyle(LauncherIconButtonStyle())
                    .accessibilityLabel(loc.t("task.back")).controllerID("tasks.back").controllerShortcut(.back)
            }
            VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                Text(loc.t("task.title")).font(LauncherTheme.TypeStyle.page).accessibilityAddTraits(.isHeader)
                if !all.isEmpty { Text(loc.t("task.keep")).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: LauncherTheme.Space.medium)
            if !all.isEmpty {
                Button(loc.t("task.clear"), icon: "trash") { model.clearFinishedTasks() }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle(capsule: true, size: .compact)).disabled(model.taskHistory.isEmpty)
                    .launcherTooltip(loc.t("task.clear.tip")).controllerID("tasks.clear")
            }
        }
    }

    private var empty: some View {
        VStack(spacing: LauncherTheme.Space.medium) {
            Image(systemName: "square.stack.3d.up").font(.system(size: LauncherTheme.IconSize.large, weight: .light)).foregroundStyle(LauncherTheme.Colors.secondary).accessibilityHidden(true)
            Text(loc.t("task.empty")).font(LauncherTheme.TypeStyle.panelTitle)
            Text(loc.t("task.empty.note")).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button { model.openBatchSetup() } label: { Label(loc.t("task.batch"), systemImage: "shippingbox") }
                .controllerButtonStyle(LauncherPrimaryButtonStyle()).disabled(model.games.isEmpty)
                .controllerID("tasks.batch").padding(.top, LauncherTheme.Space.small)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // ---- 清单 ----

    private func list(_ all: [LauncherTask], selected: String?) -> some View {
        let pages = [LauncherTask.Page.pack, .device].filter { p in all.contains { $0.page == p } }
        let page = pages.contains(model.taskPage) ? model.taskPage : pages.first ?? .pack
        let shown = all.filter { $0.page == page }
        return VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) {
            if pages.count > 1 {
                LauncherTabs(options: pages.map { ($0.rawValue, loc.t("task.tab." + $0.rawValue)) }, selection: page.rawValue, idPrefix: "tasks.tab.",
                             symbols: ["pack": "shippingbox", "device": "iphone"],
                             counts: Dictionary(uniqueKeysWithValues: pages.map { p in (p.rawValue, all.filter { $0.page == p }.count) }),
                             alerts: Set(pages.filter { p in all.contains { $0.page == p && $0.state == .failed } }.map(\.rawValue))) { model.showTaskPage(LauncherTask.Page(rawValue: $0) ?? .pack) }
            }
            LauncherScroll {
                VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                    if page == .pack { ForEach(shown) { row($0, selected: $0.id == selected) } }
                    else {
                        ForEach(devices(shown), id: \.self) { device in
                            deviceTitle(device, lost: shown.contains { $0.device?.id == device.id && $0.state.lostDevice })
                            ForEach(shown.filter { $0.device?.id == device.id }) { row($0, selected: $0.id == selected) }
                        }
                    }
                }
                .padding(.bottom, LauncherTheme.Space.section)
            }
        }
    }

    /// 有任务的各台：iPhone 和 iPad、Android、Apple TV；同一台的名字可能前后读到的不一样，按号认
    private func devices(_ tasks: [LauncherTask]) -> [TaskDevice] {
        var seen = Set<String>()
        return tasks.compactMap(\.device).filter { seen.insert($0.id).inserted }.enumerated().sorted { ($0.element.order, $0.offset) < ($1.element.order, $1.offset) }.map(\.element)
    }

    private func deviceTitle(_ d: TaskDevice, lost: Bool) -> some View {
        HStack(spacing: LauncherTheme.Space.small) {
            PlatformMark(symbol: lost ? "iphone.slash" : d.symbol).accessibilityLabel(d.kind.isEmpty ? "iPhone / iPad" : d.kind)
            Text(text.deviceName(d)).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail).help(text.deviceName(d))
        }
        .padding(.horizontal, LauncherTheme.Space.small).padding(.top, LauncherTheme.Space.small).frame(height: 28, alignment: .bottom)
    }

    private func row(_ t: LauncherTask, selected: Bool) -> some View {
        HStack(spacing: LauncherTheme.Space.small) {
            Button { model.taskSelection = t.id; opened = true } label: {
                HStack(spacing: LauncherTheme.Space.medium) {
                    artwork(t)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(text.name(t)).font(LauncherTheme.TypeStyle.detailStrong).foregroundStyle(LauncherTheme.Colors.text).lineLimit(1).truncationMode(.tail)
                        HStack(spacing: 6) {
                            if t.state == .running, t.fraction == nil { LauncherSpinner(size: 10) }
                            ForEach(t.platforms.filter { _ in t.page == .pack }, id: \.self) { PlatformMark(symbol: $0.mark, size: LauncherTheme.IconSize.tiny).accessibilityLabel($0.title(loc)) }
                            Text(text.status(t)).font(LauncherTheme.TypeStyle.caption).monospacedDigit().foregroundStyle(text.color(t)).lineLimit(1)
                        }
                        if let f = t.fraction, t.state.rank == 0 { LauncherProgressBar(value: f).frame(height: 2).padding(.top, 2) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .controllerButtonStyle(.plain).help(text.name(t)).controllerID("task." + t.id).controllerRingRadius(LauncherTheme.Metrics.controlRadius)
            .accessibilityAddTraits(selected ? .isSelected : [])
            Group {
                if t.action == .stop { rowButton("stop.fill", framed: true, loc.t("task.stop"), t) { model.taskConfirm = t.id } }
                else if t.action == .cancel { rowButton("xmark", framed: false, loc.t("task.cancel"), t) { model.taskConfirm = t.id } }
                else if !t.state.live, t.place == .history { rowButton("xmark", framed: false, loc.t("task.forget"), t) { model.clearTask(t.id) } }
            }
            .frame(width: 28, height: 28)
        }
        .padding(LauncherTheme.Space.small)
        .background { if selected { RoundedRectangle(cornerRadius: LauncherTheme.Metrics.controlRadius, style: .continuous).fill(LauncherTheme.Colors.active) } }
    }

    private func rowButton(_ symbol: String, framed: Bool, _ title: String, _ t: LauncherTask, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }.controllerButtonStyle(TaskRowButtonStyle(framed: framed))
            .launcherTooltip(title).accessibilityLabel(title + " · " + text.name(t)).controllerID("task.end." + t.id)
    }

    private func artwork(_ t: LauncherTask) -> some View {
        let game = t.gameID.flatMap { id in model.games.first { $0.id.uppercased() == id.uppercased() } }
        return Group {
            if game == nil {
                ZStack { LauncherPalette.emptyArt; Image(nsImage: BrandArt.mark).resizable().scaledToFit().frame(height: 20) }
            } else { GameArtwork(covers: covers, cover: game?.cover) }
        }
        .frame(width: 70, height: 40).clipShape(RoundedRectangle(cornerRadius: LauncherTheme.Radius.small, style: .continuous)).accessibilityHidden(true)
    }

    // ---- 详情 ----

    private func detail(_ t: LauncherTask) -> some View {
        TaskDetail(model: model, task: t, install: install, freeSpace: freeSpace, uiLanguage: uiLanguage).id(t.id)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // ---- 底栏 ----

    private func footer(_ t: LauncherTask?) -> some View {
        HStack(spacing: LauncherTheme.Space.small) {
            if t?.state == .failed { ContactLinks() }
            Spacer(minLength: LauncherTheme.Space.medium)
            Button { model.closeTasks() } label: { Label(loc.t("s2arm.play.back"), systemImage: "square.grid.2x2") }
                .controllerButtonStyle(LauncherSecondaryButtonStyle(prominent: true)).keyboardShortcut(.cancelAction)
                .controllerID("tasks.library").controllerShortcut(.back, focused: opened)
            if let t { actions(t) }
        }
        .launcherPageFooter().frame(maxWidth: .infinity)
    }

    @ViewBuilder private func actions(_ t: LauncherTask) -> some View {
        switch t.action {
        case .stop:
            Button { model.taskConfirm = t.id } label: { Label(loc.t("task.stop"), systemImage: "stop.fill") }
                .controllerButtonStyle(LauncherSecondaryButtonStyle(accent: LauncherPalette.danger, prominent: true)).controllerID("tasks.stop")
        case .cancel:
            Button(loc.t("task.cancel"), icon: "xmark") { model.taskConfirm = t.id }
                .controllerButtonStyle(LauncherSecondaryButtonStyle(prominent: true)).controllerID("tasks.cancel")
        case .none:
            if t.state == .stopping {
                Button(loc.t("task.stopping"), icon: "stop.fill") {}.controllerButtonStyle(LauncherSecondaryButtonStyle(prominent: true)).disabled(true)
            } else if t.state.live == false, let run = t.session?.export { results(t, run) }
        }
    }

    /// 出好的包接下来做什么：只有一颗奶油色
    @ViewBuilder private func results(_ t: LauncherTask, _ run: ExportRun) -> some View {
        let done = Set(run.platforms.filter { run.outcomes[$0]?.state == .completed })
        let game = model.games.first { $0.id == t.gameID }
        let main: ExportPlatform? = t.state == .completed ? [.ios, .tvos, .android, .mac].first(where: done.contains) : nil
        if done.contains(.mac), let game {
            Button { model.closeTasks(); model.play(game, uiLanguage: uiLanguage) } label: { Label(loc.t("library.play"), systemImage: "play.fill") }
                .modifier(MainButton(main == .mac)).disabled(!model.canPlay(game.id)).controllerID("result.mac.play")
        }
        if done.contains(.android), t.device == nil {
            let o = run.outcomes[.android]
            Button { model.revealAndroidFiles(AndroidResult.folder(folder: o?.folder, s2arm: o?.s2arm)) } label: { Label(loc.t("task.reveal"), systemImage: "folder") }
                .modifier(MainButton(main == .android)).controllerID("result.android.reveal")
        }
        if done.contains(.tvos), let game {
            Button { model.deviceExport = DeviceExportRequest(kind: .appleTV, gameID: game.id) } label: { Label(loc.t("task.installTV"), systemImage: "appletv") }
                .modifier(MainButton(main == .tvos)).controllerID("result.tvos.install")
        }
        if done.contains(.ios), let id = t.gameID {
            Button { install(id) } label: { Label(loc.t("task.verb.install"), systemImage: "iphone") }
                .modifier(MainButton(main == .ios)).controllerID("result.ios.install")
        }
    }

    private struct MainButton: ViewModifier {
        let main: Bool
        init(_ main: Bool) { self.main = main }
        func body(content: Content) -> some View {
            if main { content.controllerButtonStyle(LauncherPrimaryButtonStyle(prominent: true)).keyboardShortcut(.defaultAction).controllerShortcut(.rightTrigger) }
            else { content.controllerButtonStyle(LauncherSecondaryButtonStyle(prominent: true)) }
        }
    }
}

private extension LauncherTask.State {
    var lostDevice: Bool { if case .waiting(let w) = self { return w.reason == .reconnect }; return false }
}

/// 清单行右边的小按钮：停止是有圆框的方块，取消和清掉是没有框的 ×，指到才有底
private struct TaskRowButtonStyle: ButtonStyle {
    let framed: Bool
    @State private var over = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: framed ? LauncherTheme.IconSize.tiny : LauncherTheme.IconSize.small, weight: .semibold))
            .foregroundStyle(LauncherTheme.Colors.text).frame(width: 28, height: 28)
            .background(framed ? LauncherTheme.Colors.control : over ? LauncherTheme.Colors.hover : .clear, in: Circle())
            .overlay { if framed { Circle().strokeBorder(LauncherTheme.Colors.border) } }
            .launcherHoverEdge(Circle(), on: over && framed)
            .opacity(configuration.isPressed ? 0.6 : 1).contentShape(Circle()).onHover { over = $0 }
    }
}

/// 失败时底栏左边：去哪里找人
struct ContactLinks: View {
    @EnvironmentObject var loc: Localizer
    private func x(_ id: String) -> String { BackendText.launcherText("export." + id, language: loc.lang.sharedCode) }
    var body: some View {
        HStack(spacing: LauncherTheme.Space.large) {
            LauncherWebLink(x("fail.github"), url: URL(string: "https://github.com/jhaizhou-ops/S2Arm/issues")!)
            LauncherWebLink(x("fail.x"), url: URL(string: "https://x.com/happyjoejiang")!)
        }
    }
}

/// 停止、取消前问一句：只写停下来会怎样。预设是继续执行
struct TaskConfirmSheet: View {
    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject var loc: Localizer
    let task: LauncherTask
    private var text: TaskText { TaskText(loc: loc) }
    private var stops: Bool { task.action == .stop }

    /// 第一句是后果，第二句是之后怎么办；`warn`：停下后这款不能玩
    static func lines(_ t: LauncherTask, installed: Bool) -> (first: String, second: String, warn: Bool) {
        let verb = TaskText.verb(t)
        if t.state == .queued { return (verb == "delete" ? "task.end.keepGame" : "task.end.notStarted", "", false) }
        switch verb {
        case "pack":
            return (t.session?.export?.outcomes.values.contains { $0.state == .completed } == true ? "task.end.packs" : "task.end.steps", "", false)
        case "install", "update":
            if t.kind == .installUpdate { return ("task.end.app", "task.end.appNote", false) }
            let update = verb == "update" || installed
            if t.session?.wrote == true { return (update ? "task.end.cut" : "task.end.half", update ? "task.end.cutNote" : "task.end.halfNote", true) }
            return (update ? "task.end.old" : "task.end.device", "task.end.noData", false)
        case "restore": return ("task.end.app", "task.end.appNote", false)
        case "remove": return ("task.end.remove", "", false)
        case "send": return ("task.end.send", "", false)
        default: return ("task.end.part", "", false)
        }
    }

    var body: some View {
        let installed = model.phoneOverview?.phones.first { $0.device == task.device?.id }?.games.contains { $0.gameId == task.gameID?.uppercased() && [.latest, .suggested, .present].contains($0.state) } == true
        let l = Self.lines(task, installed: installed)
        let chained = task.page == .pack && task.gameID.map { id in model.tasks.contains { $0.gameID == id && $0.note == "task.after.pack" } } == true
        VStack(alignment: .leading, spacing: 0) {
            LauncherSheetHeading(text.about(stops ? "task.stop.title" : "task.cancel.title", task),
                                 game: task.name == "S2Arm" || task.kind == .installUpdate ? task.device.map(text.deviceName) ?? "" : text.name(task)).launcherSheetHeader()
            VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
                Text(loc.t(l.first)).font(LauncherTheme.TypeStyle.section).foregroundStyle(l.warn ? LauncherPalette.warning : LauncherTheme.Colors.text).launcherWrap()
                ForEach([l.second, chained ? "task.end.chained" : ""].filter { !$0.isEmpty }, id: \.self) {
                    Text(loc.t($0)).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary).launcherWrap()
                }
            }
            .launcherSheetBody()
            LauncherSheetFooter {
                Spacer()
                Button(loc.t("task.goOn"), icon: "play.fill") { model.taskConfirm = nil }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle()).keyboardShortcut(.cancelAction).controllerID("task.goOn").controllerShortcut(.back)
                Button { let id = task.id; model.taskConfirm = nil; model.endTask(id) } label: {
                    if stops { Label(loc.t("task.stop"), systemImage: "stop.fill") } else { Label(text.about("task.cancel.title", task), systemImage: "xmark") }
                }
                .controllerButtonStyle(LauncherSecondaryButtonStyle(accent: stops ? LauncherPalette.danger : nil)).controllerID("task.end")
            }
        }
        .launcherSheet(.compact, height: nil)
        .accessibilityElement(children: .contain).accessibilityIdentifier("task.confirm")
    }
}

/// 删除一款还有任务的游戏：等它们做完再删，或先停下
struct DeleteGameSheet: View {
    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject var loc: Localizer
    @Environment(\.dismiss) private var dismiss
    let game: GameSummary
    @State private var stopping = false
    private var text: TaskText { TaskText(loc: loc) }

    var body: some View {
        let left = model.gameTasks(game.id)
        VStack(alignment: .leading, spacing: 0) {
            LauncherSheetHeading(loc.t("task.delete.title"), game: game.name).launcherSheetHeader()
            VStack(alignment: .leading, spacing: LauncherTheme.Space.large) {
                Text(left.count == 1 ? loc.t("task.delete.left.one") : loc.t("task.delete.left").replacingOccurrences(of: "{0}", with: "\(left.count)")).font(LauncherTheme.TypeStyle.section)
                option(false, "task.delete.wait", loc.t("task.delete.wait.note").replacingOccurrences(of: "{0}", with: names(left)))
                option(true, "task.delete.stop", loc.t("task.delete.stop.note").replacingOccurrences(of: "{0}", with: names(left)))
                if game.onPhone { Text(loc.t("home.delete.onPhone")).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary).launcherWrap() }
            }
            .launcherSheetBody()
            LauncherSheetFooter {
                Text(loc.t("home.delete.body")).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary).launcherWrap()
                Spacer(minLength: LauncherTheme.Space.medium)
                Button(loc.t("task.cancel"), icon: "xmark") { dismiss() }.controllerButtonStyle(LauncherSecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction).controllerShortcut(.back).controllerID("delete.cancel")
                Button(loc.t("task.delete.go"), icon: "trash") { model.deleteGame(game, stopping: stopping); dismiss() }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle(accent: LauncherPalette.danger)).controllerID("delete.go")
            }
        }
        .launcherSheet(.compact, height: nil)
        .accessibilityElement(children: .contain).accessibilityIdentifier("delete.sheet")
    }

    /// 出包、安装到 iPhone……同一句的不重复写
    private func names(_ tasks: [LauncherTask]) -> String {
        var seen = Set<String>()
        return tasks.map { $0.device == nil ? text.noun($0) : text.sub($0) }.filter { seen.insert($0).inserted }.joined(separator: loc.t("task.and"))
    }
    private func option(_ value: Bool, _ key: String, _ note: String) -> some View {
        LauncherRadioRow(selected: stopping == value, action: { stopping = value }) {
            VStack(alignment: .leading, spacing: 2) {
                Text(loc.t(key)).font(LauncherTheme.TypeStyle.body)
                Text(note).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary).launcherWrap()
            }
        }
        .controllerID(key)
    }
}

/// 顶栏的任务入口：最左边，每一页都在。有进行中或排着的写件数；有没成的带红点，打开过就收掉
struct TaskToolbarButton: View {
    @ObservedObject var model: S2ArmLauncherModel
    let title: String
    var body: some View {
        let live = model.liveTaskCount
        Button { model.openTasks() } label: {
            if live > 0 {
                Label { Text(title + " \(live)").monospacedDigit() } icon: { icon }
            } else { icon }
        }
        .modifier(TaskToolbarStyle(live: live > 0))
        .launcherTooltip(title, placement: .below).accessibilityLabel(title).accessibilityValue(live > 0 ? "\(live)" : "").controllerID("top.tasks")
    }
    private var icon: some View { Image(systemName: "square.stack.3d.up").modifier(StatusDot(on: model.taskAlert, color: LauncherPalette.danger)) }

    private struct TaskToolbarStyle: ViewModifier {
        let live: Bool
        func body(content: Content) -> some View {
            if live { content.controllerButtonStyle(LauncherSecondaryButtonStyle(size: .compact, shape: .capsule)) }
            else { content.controllerButtonStyle(ConsoleIconButtonStyle(backgroundless: true)) }
        }
    }
}
