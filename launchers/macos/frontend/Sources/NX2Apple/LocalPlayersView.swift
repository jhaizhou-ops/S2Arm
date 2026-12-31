// S2Arm addition (not in upstream NX2Apple): local players (#623), the same rules as the iPhone / iPad library
// (launchers/shared/SaveSync LocalPlayers). The top bar shows who the next game starts as; its popover picks, adds, renames
// and removes players. The launch job gets the current player (S2ArmLauncherModel.startPlay → pack/jobs/build.py runtime_env).
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import SaveSync

/// 本地玩家（#623）：Mac 启动器顶栏的玩家按钮 + 弹出面板。玩家表存在本机 App 偏好（UserDefaults.standard，同 iOS 的键），不在游戏库文件夹里
struct PlayerToolbarButton: View {
    /// 显式传入：按钮放在标题栏里（UnifiedTitlebar 另起的视图树），环境对象传不进去，用 @EnvironmentObject 起 App 当场崩（11-11 实机发现）
    @ObservedObject var loc: Localizer
    var playing = false
    var deleteSaves: ((LocalPlayer) async throws -> Void)? = nil
    var explainError: ((Error) -> String)? = nil
    @State private var show = false
    @State private var removalPresented = false
    @State private var players: [LocalPlayer] = []
    @State private var current = ""
    private var store: LocalPlayers { S2ArmLauncherModel.playerStore(firstDefault: loc.t("s2arm.players.first")) }
    private func name(_ p: LocalPlayer) -> String { p.displayName(firstDefault: loc.t("s2arm.players.first")) }
    private var currentPlayer: LocalPlayer? { players.first { $0.uid == current } }

    var body: some View {
        Button { reload(); show.toggle() } label: {
            Label(currentPlayer.map(name) ?? loc.t("s2arm.players.first"), systemImage: "person.crop.circle")
                .lineLimit(1).frame(maxWidth: 140)
        }
        .controllerButtonStyle(ConsoleIconButtonStyle(backgroundless: true))
        .launcherTooltip((currentPlayer.map(name) ?? loc.t("s2arm.players.first")) + " · " + loc.t("s2arm.players.help"), placement: .below)
        .accessibilityLabel(loc.t("s2arm.players.player") + "：" + (currentPlayer.map(name) ?? ""))
        .controllerID("top.player")
        .onAppear(perform: reload)
        .launcherPopover(isPresented: $show, stayOpen: { removalPresented }) {
            LocalPlayersPanel(loc: loc, close: { show = false }, changed: reload, playing: playing, deleteSaves: deleteSaves, explainError: explainError,
                              removalChanged: { removalPresented = $0 })
        }
        .onChange(of: show) { if !$0 { removalPresented = false } }
    }
    private func reload() { players = store.all; current = store.current.uid }
}

/// 弹出面板：标题和一句说明、玩家列表、添加。改名和添加时输入框占整行，按钮在它下面靠右
struct LocalPlayersPanel: View {
    @ObservedObject var loc: Localizer
    let close: () -> Void
    let changed: () -> Void
    var playing = false
    var deleteSaves: ((LocalPlayer) async throws -> Void)? = nil
    var explainError: ((Error) -> String)? = nil
    var removalChanged: (Bool) -> Void = { _ in }
    private static var rowHeight: CGFloat { LauncherTextSize.current.box(44, lines: 1) }
    @State private var players: [LocalPlayer]   // 打开前就取好：第一次量到的高度就是对的
    @State private var current: String
    @State var editing: Editing = .none
    @State private var text = ""
    @State private var error: String?
    @State private var hoveredRow: String?
    @State private var deleteAllSaves = false
    @State private var deletingSaves = false
    @State private var deleteError: String?
    @FocusState private var typing: Bool
    @Environment(\.padControls) private var padControls
    enum Editing: Equatable { case none, adding, renaming(String), removing(String) }
    init(loc: Localizer, close: @escaping () -> Void, changed: @escaping () -> Void, editing: Editing = .none, playing: Bool = false,
         deleteSaves: ((LocalPlayer) async throws -> Void)? = nil, explainError: ((Error) -> String)? = nil,
         removalChanged: @escaping (Bool) -> Void = { _ in }) {
        self.loc = loc; self.close = close; self.changed = changed; self.playing = playing; self.deleteSaves = deleteSaves; self.explainError = explainError
        self.removalChanged = removalChanged; _editing = State(initialValue: editing)
        let store = S2ArmLauncherModel.playerStore(firstDefault: loc.t("s2arm.players.first"))
        _players = State(initialValue: store.all); _current = State(initialValue: store.current.uid)
    }

    private var store: LocalPlayers { S2ArmLauncherModel.playerStore(firstDefault: loc.t("s2arm.players.first")) }
    private func name(_ p: LocalPlayer) -> String { p.displayName(firstDefault: loc.t("s2arm.players.first")) }

    private var removingPlayer: LocalPlayer? {
        if case .removing(let uid) = editing { return players.first { $0.uid == uid } }
        return nil
    }
    private var removingBinding: Binding<Bool> {
        Binding(get: { removingPlayer != nil }, set: { if !$0, removingPlayer != nil, !deletingSaves { finish() } })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.large) {
            VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                Text(loc.t("s2arm.players.title")).font(LauncherTheme.TypeStyle.panelTitle).accessibilityAddTraits(.isHeader)
                if playing {
                    Label(loc.t("s2arm.players.inGameLocked"), systemImage: LauncherIcon.lock)
                        .font(LauncherTheme.TypeStyle.caption)
                        .labelStyle(LauncherLabelStyle(iconSize: LauncherTheme.IconSize.small, hugsIcon: true))
                        .foregroundStyle(LauncherPalette.warning)
                        .launcherWrap()
                        .accessibilityIdentifier("players.inGameLocked")
                } else {
                    HStack(spacing: LauncherTheme.Space.info) {
                        Text(loc.t("s2arm.players.intro")).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary)
                            .launcherWrap()
                        LauncherInfoTip(text: loc.t("s2arm.players.intro.tip"), id: "players.info")
                    }
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(players) { p in divider; row(p).padding(.vertical, LauncherTheme.Space.small) }
                divider
                Group {
                    if editing == .adding, !playing { field(loc.t("s2arm.players.add.confirm"), prompt: loc.t("s2arm.players.name")) { commit { try store.add(text) } } }
                    else {
                        Button { start(.adding, "") } label: {
                            line("plus", LauncherTheme.Colors.secondary, loc.t("s2arm.players.add")).modifier(LauncherRowBox(height: Self.rowHeight, hoverable: !playing))
                        }
                        .controllerButtonStyle(.launcherRow).launcherRowRingBox(height: Self.rowHeight).controllerID("players.add")
                        .disabled(playing).opacity(playing ? 0.45 : 1)
                    }
                }
                .padding(.top, LauncherTheme.Space.small)
            }
        }
        .frame(width: 320).padding(LauncherTheme.Space.xLarge).launcherText().background(LauncherSheetGlass())
        .preferredColorScheme(.dark)   // 弹出面板是独立窗口，不跟主窗口的深色；不写时系统控件按浅色画
        .controllerButtonStyle(LauncherSecondaryButtonStyle())
        .disabled(deletingSaves)
        .controllerBackAction("players.back") { if !deletingSaves { if editing != .none { finish() } else { close() } } }
        .launcherPopover(isPresented: removingBinding, stayOpen: { deletingSaves }) {
            if let player = removingPlayer { removeConfirmation(player) }
        }
    }

    private func removeConfirmation(_ player: LocalPlayer) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: LauncherTheme.Space.small) {
                Text(loc.t("s2arm.players.remove.title").replacingOccurrences(of: "{0}", with: name(player)))
                    .font(LauncherTheme.TypeStyle.panelTitle)
                    .foregroundStyle(LauncherTheme.Colors.text)
                    .lineLimit(2)
                    .launcherWrap()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                if deletingSaves {
                    HStack(spacing: LauncherTheme.Space.xSmall) {
                        LauncherSpinner(size: LauncherTheme.IconSize.button)
                        Text(loc.t("s2arm.players.remove.deleting"))
                            .font(LauncherTheme.TypeStyle.captionStrong)
                            .lineLimit(1)
                            .launcherProcessing()
                    }
                    .fixedSize()
                    .padding(.top, 2)
                    .accessibilityIdentifier("players.remove.deleting")
                } else if deleteError != nil {
                    LauncherSheetStatus(text: loc.t("s2arm.players.remove.failed"), id: "players.remove.failed")
                        .padding(.top, 2)
                }
            }
            .launcherSheetHeader()
            VStack(alignment: .leading, spacing: LauncherTheme.Space.large) {
                let bodyText = deleteError.map { loc.backend($0) }
                    ?? loc.t(deleteAllSaves ? "s2arm.players.remove.body.deleteSaves" : "s2arm.players.remove.body")
                Text(bodyText)
                    .font(LauncherTheme.TypeStyle.detail)
                    .foregroundStyle(deleteError != nil || deleteAllSaves ? LauncherPalette.danger : LauncherTheme.Colors.secondary)
                    .launcherWrap()
                if deleteSaves != nil {
                    Toggle(isOn: $deleteAllSaves) {
                        Text(loc.t("s2arm.players.remove.deleteSaves"))
                            .font(LauncherTheme.TypeStyle.detail)
                            .foregroundStyle(LauncherTheme.Colors.text)
                            .launcherWrap()
                    }
                    .toggleStyle(LauncherCheckboxStyle())
                    .disabled(deletingSaves)
                    .controllerControl(id: "players.remove.deleteSaves", activate: { if !deletingSaves { deleteAllSaves.toggle() } }).controllerRingOnCheckmark()
                    .accessibilityIdentifier("players.remove.deleteSaves")
                }
            }
            .launcherSheetBody()
            Spacer(minLength: 0)
            LauncherSheetFooter {
                Spacer()
                Button(loc.t("s2arm.players.cancel"), icon: LauncherIcon.close) { if !deletingSaves { finish() } }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle()).disabled(deletingSaves).keyboardShortcut(.cancelAction).controllerShortcut(.back).controllerPreferredFocus(true).controllerID("players.cancel")
                Button(loc.t(deleteError != nil ? "fail.retry" : "s2arm.players.remove"), icon: deleteError != nil ? LauncherIcon.retry : LauncherIcon.delete) {
                    let uid = player.uid
                    if deleteAllSaves, let deleteSaves {
                        deletingSaves = true; deleteError = nil
                        Task {
                            do {
                                try await deleteSaves(player)
                                deletingSaves = false
                                store.remove(uid); finish(removed: true); reload(); changed()
                            } catch {
                                deletingSaves = false
                                deleteError = explainError?(error) ?? error.localizedDescription
                            }
                        }
                    } else {
                        store.remove(uid); finish(removed: true); reload(); changed()
                    }
                }
                .controllerButtonStyle(LauncherSecondaryButtonStyle(accent: LauncherPalette.danger)).disabled(deletingSaves).controllerShortcut(.rightTrigger, focused: true).controllerID("players.remove.confirm")
            }
        }
        .frame(width: LauncherSheetSize.confirm.width).frame(minHeight: 204)
        .launcherText().background(LauncherSheetGlass())
        .onExitCommand { if !deletingSaves { finish() } }
        .preferredColorScheme(.dark)
        .onAppear { deleteAllSaves = false; deletingSaves = false; deleteError = nil; land("players.cancel") }
    }


    /// 这个面板没有行内缩，线和标题一样宽
    private var divider: some View { CardDivider().launcherList() }

    /// 一行：图标那一栏一样宽，玩家名和「添加」的字对齐；「正在玩」同行绿色小徽章，切人不跳动
    private func line(_ symbol: String, _ color: Color, _ title: String, badge: String = "") -> some View {
        HStack(spacing: LauncherTheme.Space.small) {
            Image(systemName: symbol).font(.system(size: LauncherTheme.IconSize.button, weight: .medium)).foregroundStyle(color).frame(width: 20, alignment: .leading)
            Text(title).font(badge.isEmpty ? LauncherTheme.TypeStyle.body : LauncherTheme.TypeStyle.section).lineLimit(1).truncationMode(.tail)
            if !badge.isEmpty {
                HStack(spacing: LauncherTheme.Space.xSmall) {
                    Circle().fill(LauncherPalette.ready).frame(width: 5, height: 5).accessibilityHidden(true)
                    Text(badge).font(LauncherTheme.TypeStyle.badge).foregroundStyle(LauncherPalette.ready).lineLimit(1)
                }
                .padding(.horizontal, 6).frame(height: 18)
                .background(LauncherPalette.ready.opacity(0.14), in: Capsule(style: .circular))
                .fixedSize()
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 32).contentShape(Rectangle())
    }

    @ViewBuilder private func row(_ p: LocalPlayer) -> some View {
        switch editing {
        case .renaming(let uid) where uid == p.uid && !playing:
            field(loc.t("s2arm.players.rename.confirm"), prompt: name(p)) { commit { try store.rename(p.uid, to: text) } }
        default:
            let now = p.uid == current
            let hasDeleteSlot = !p.isFirst && !playing
            let showDelete = hasDeleteSlot && (hoveredRow == p.uid || padControls?.presentation.focusedToken != nil)
            LauncherActionRow(height: Self.rowHeight, id: "players.row." + (p.isFirst ? "first" : p.uid), accessibilityLabel: name(p),
                              accessibilityValue: now ? loc.t("s2arm.players.now") : "",
                              action: playing ? nil : { store.select(p.uid); reload(); changed() }) {   // 选了不关面板：点外面或按返回才关；游戏中锁切换
                line(now ? "checkmark.circle.fill" : "circle", now ? LauncherTheme.Colors.text : LauncherTheme.Colors.secondary, name(p), badge: now ? loc.t("s2arm.players.now") : "")
                    .allowsHitTesting(false).accessibilityHidden(true)
            } actions: {
                if !playing {
                    HStack(spacing: LauncherTheme.Space.xSmall) {
                        if hasDeleteSlot {
                            icon(LauncherIcon.delete, loc.t(now ? "s2arm.players.remove.activeBlocked" : "s2arm.players.remove"),
                                 id: "players.remove." + p.uid, tint: now ? nil : LauncherPalette.danger, disabled: now) { start(.removing(p.uid), "") }
                                .opacity(showDelete ? (now ? 0.38 : 1) : 0)
                        }
                        icon(LauncherIcon.edit, loc.t("s2arm.players.rename"), id: "players.rename." + p.uid) { start(.renaming(p.uid), p.name) }
                    }
                }
            }
            .opacity(playing && !now ? 0.45 : 1)
            .onHover { hoveredRow = $0 ? p.uid : (hoveredRow == p.uid ? nil : hoveredRow) }
        }
    }

    private func icon(_ symbol: String, _ title: String, id: String, tint: Color? = nil, disabled: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: LauncherTheme.IconSize.button, weight: .medium)) }
            .controllerButtonStyle(LauncherRowIconStyle(tint: tint)).disabled(disabled).controllerID(id)
            .contentShape(Rectangle()).launcherTooltip(title).accessibilityLabel(title)
    }

    private func field(_ confirm: String, prompt: String, _ action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) {
            TextField("", text: $text).launcherPrompt(prompt, shown: text.isEmpty)
                .textFieldStyle(LauncherTextFieldStyle()).focused($typing).onSubmit(action).accessibilityLabel(loc.t("s2arm.players.name")).controllerID("players.name")
            if let error { Text(error).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherPalette.warning).launcherWrap() }
            actions(confirm, ready: !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, action)
        }
        .padding(.vertical, LauncherTheme.Space.xSmall)
    }
    /// 小面板里用小一号的按钮。`form`：填名字的确认用主按钮、Return 也能按；移除用危险色
    private func actions(_ confirm: String, form: Bool = true, ready: Bool = true, _ action: @escaping () -> Void) -> some View {
        HStack(spacing: LauncherTheme.Space.small) {
            Spacer(minLength: 0)
            Button(loc.t("s2arm.players.cancel"), icon: "xmark") { finish() }.controllerButtonStyle(LauncherSecondaryButtonStyle(size: .compact)).controllerShortcut(.back).controllerID("players.cancel")
            if form {
                Button(confirm, icon: "checkmark", action: action).controllerButtonStyle(LauncherPrimaryButtonStyle(size: .compact)).disabled(!ready)
                    .keyboardShortcut(.defaultAction).controllerShortcut(.rightTrigger)
            } else {
                Button(confirm, icon: "trash", action: action).controllerButtonStyle(LauncherSecondaryButtonStyle(accent: LauncherPalette.danger, size: .compact)).controllerShortcut(.rightTrigger, focused: true).controllerID("players.remove.confirm")   // 焦点走到它上面才能按，确认键不会直接删
            }
        }
    }
    private func commit(_ body: () throws -> Void) {
        do { try body(); finish(); reload(); changed() }
        catch {
            switch error as? LocalPlayers.NameError ?? .empty {
            case .empty: self.error = loc.t("s2arm.players.error.empty")
            case .taken: self.error = loc.t("s2arm.players.error.taken")
            }
        }
    }
    private func start(_ mode: Editing, _ initial: String) {
        editing = mode; text = initial; error = nil
        if case .removing = mode { removalChanged(true); land("players.cancel") } else { land("players.name", field: true) }
    }
    /// 收起后回到刚才按的那一颗；玩家移除了就落在「添加」
    private func finish(removed: Bool = false) {
        let back = switch editing {
        case .renaming(let uid): "players.rename." + uid
        case .removing(let uid) where !removed: "players.remove." + uid
        default: "players.add"
        }
        if case .removing = editing { removalChanged(false) }
        editing = .none; text = ""; error = nil; land(back)
    }
    /// 等新的一行画出来再落焦点。用手柄时移焦点框；用键盘鼠标时光标直接进输入框
    private func land(_ id: String, field: Bool = false) {
        DispatchQueue.main.async {
            if let pad = padControls as? LauncherPadNavigation, pad.driving { pad.focus(id) } else if field { typing = true }
        }
    }
    private func reload() { players = store.all; current = store.current.uid }
}
