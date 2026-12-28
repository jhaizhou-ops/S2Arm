// S2Arm（不是上游文件）：一款游戏的存档弹窗（saveStatus / phoneSaves，见 S2ArmLauncherModel+Saves）。
// 打开就读当前存档；备份和恢复（这台 Mac 的、每台设备的）都在 SaveTransferSheet 里做，做完这里只更新那几行。
// 作业由弹窗自己的 SaveSheetState 发起，不占模型的 session；别的任务在用游戏库时按 model.busy 先把按钮置灰。
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter
import SaveSync

struct SaveManageSheet: View {
    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject var loc: Localizer
    @Environment(\.dismiss) private var dismiss
    let gameID: String
    /// 拖到游戏库这款卡片上的存档（LauncherView+Library）：打开就带着它进恢复
    let source: URL?
    @StateObject private var state = SaveSheetState()
    @State private var status: SaveStatusInfo?
    @State private var saves = PhoneSaves()
    @State private var transfer: SaveTransferSheet.Action?
    /// 正在找设备
    @State private var probing = false
    /// 打开时就定下高度，之后不变：内容多了在里面滚
    @State private var height: CGFloat

    init(model: S2ArmLauncherModel, gameID: String, source: URL? = nil) {
        self.model = model
        self.gameID = gameID
        self.source = source
        _height = State(initialValue: model.saveDevices(gameID, PhoneSaves()).isEmpty ? 476 : LauncherTheme.Metrics.settingsHeight)
    }

    static let backupType = UTType(exportedAs: "org.s2arm.save-backup", conformingTo: .zip)
    private var game: GameSummary? { model.games.first { $0.id == gameID } }
    private var gameName: String { game?.name ?? gameID }
    /// 别的作业（一局、出包、导入……）在跑，或弹窗自己在跑：存档动作先不让点。
    private var blocked: Bool { model.busy || state.busy }

    private func t(_ id: String) -> String { BackendText.launcherText(id, language: loc.lang.sharedCode) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 这台 Mac 的存档和手机上的是两份，分开写（#2066）
            LauncherSheetHeading(t("save.title"), game: gameName).launcherSheetHeader()
            LauncherSheetScroll {
                VStack(alignment: .leading, spacing: LauncherTheme.Space.section) {
                    if hasNotes { notes }
                    LauncherGroups(label: loc.groupLabelNarrow) { currentCard; backupCard; if !devices.isEmpty || !saves.backups.isEmpty { deviceCard } }
                }
            }
            LauncherSheetFooter {
                if state.busy, let note = model.lockWaitNote {
                    Text(loc.backend(note)).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary).launcherWrap()
                } else if model.busy || model.phoneBusy {   // 为什么按钮是灰的：先说状态，再说什么时候能用
                    LauncherStateTag(loc.t(model.playBusy ? "save.state.playing" : "save.state.working"), symbol: model.playBusy ? "gamecontroller.fill" : "hourglass")
                        .layoutPriority(1)
                    Text(loc.t(model.playBusy ? "save.state.playing.note" : "save.state.working.note")).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary).launcherWrap()
                }
                Spacer(minLength: 0)
                Button(loc.t("action.close"), icon: "xmark") { dismiss() }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle()).keyboardShortcut(.cancelAction).controllerShortcut(.rightTrigger, .back)
            }
        }
        .sheet(item: $transfer) { action in
            SaveTransferSheet(model: model, gameID: gameID, gameName: gameName, action: action, size: status.flatMap { $0.hasSave ? $0.totalBytes : nil }, backups: saves.backups, changed: { Task { await reload() } })
                .environmentObject(loc)
        }
        .onAppear {
            refresh(); probe()
            if let source { transfer = .macRestore(source) }
        }
        .onDisappear { state.stop() }
        .launcherSheet(.form, height: height)
    }

    private var devices: [SaveDevice] { model.saveDevices(gameID, saves) }

    private var hasNotes: Bool {
        game.map { model.saveFolderProblem($0) != nil || model.saveSwapFailed($0) } ?? false
    }

    /// 说明跟着内容一起滚，不占固定页头的高度
    private var notes: some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
            if let game, let why = model.saveFolderProblem(game) {   // 上次放进存档位置的没读进来
                Label(t("save.folder.problem").replacingOccurrences(of: "{0}", with: why), systemImage: "exclamationmark.triangle").foregroundStyle(LauncherPalette.danger)
            }
            if let game, model.saveSwapFailed(game) {
                Label(loc.t("save.folder.noBackup"), systemImage: "exclamationmark.triangle").foregroundStyle(LauncherPalette.danger)
            }
        }
        .font(LauncherTheme.TypeStyle.detail).fixedSize(horizontal: false, vertical: true)
    }

    private var currentCard: some View {
        CardGroup(loc.t("save.group.mac")) {
            // 本地玩家（#623）：写明这里的存档位置是谁的，没建过玩家就是「玩家 1」（同顶栏）；备份 / iCloud 是这款所有玩家一起，写在备份那行
            let first = loc.t("s2arm.players.first")
            CardRow(loc.t("save.player")) {
                LauncherStateTag(S2ArmLauncherModel.playerStore(firstDefault: first).current.displayName(firstDefault: first), symbol: "person.crop.circle").frame(maxWidth: LauncherTheme.Metrics.controlWidth, alignment: .trailing)
            }
            if let s = status {
                if s.hasSave {
                    CardRow(t("save.size")) {
                        Text(FreeSpaceView.size(s.totalBytes)).font(LauncherTheme.TypeStyle.detail).monospacedDigit()
                    }
                } else if let pending = s.pendingFiles {   // #2066：待放区有存档，不说「还没有存档」
                    CardRow(t("save.pending").replacingOccurrences(of: "{0}", with: "\(pending)"), warning: state.remark(.discard), dot: LauncherPalette.warning) {
                        Button(t("save.pendingDiscard"), icon: "trash") { discard() }.controllerButtonStyle(LauncherSecondaryButtonStyle()).disabled(blocked)
                            .accessibilityIdentifier("save.pendingDiscard")
                    }
                } else {
                    CardRow(loc.t("save.empty"), dot: LauncherPalette.unbuilt) { EmptyView() }
                }
                if s.recovered {
                    CardRow(t("save.recovered"), dot: LauncherPalette.warning) { EmptyView() }
                }
                if !s.recoveryFailed.isEmpty {
                    CardRow(t("save.recoveryFailed"), dot: LauncherPalette.danger) {
                        Button(t("save.reveal"), icon: "folder") { reveal(s.recoveryFailed) }.controllerButtonStyle(LauncherSecondaryButtonStyle())
                    }
                }
                if !s.previousBackup.isEmpty {
                    CardRow(t("save.previous"), detail: t("save.previousDetail")) {
                        Button(t("save.reveal"), icon: "folder") { reveal(s.previousBackup) }.controllerButtonStyle(LauncherSecondaryButtonStyle())
                    }
                }
            } else {
                CardRow(state.running == .status ? loc.t("save.working.status") : t("save.unknown"), warning: state.remark(.status)) {
                    Button(t("save.recheck"), icon: "arrow.clockwise") { refresh() }.controllerButtonStyle(LauncherSecondaryButtonStyle()).disabled(blocked)
                }
            }
            if let game {   // 存档位置 SaveData：原生存档放进去下次起局就用（services SaveFolder.cs）
                CardRow(t("save.folder.title"), accessory: AnyView(LauncherInfoTip(text: loc.t("save.folder.info.lines"), id: "save.folder.info",
                                                                                  content: LauncherTipContent(title: loc.t("save.folder.info.title"), note: loc.t("save.folder.info.lines"))))) {
                    Button(t("save.reveal"), icon: "folder") { model.openSaveFolder(game) }.accessibilityLabel(t("save.folder.open")).controllerButtonStyle(LauncherSecondaryButtonStyle())
                        .accessibilityIdentifier("save.folder.open")
                }
            }
        }
    }

    private var backupCard: some View {
        CardGroup(loc.t("save.group.macBackup")) {
            CardRow(t("save.backup"), detail: status?.hasSave == false ? loc.t("save.backup.none") : loc.t("save.backup.everyone")) {
                Button(t("save.backupButton"), icon: "square.and.arrow.down") { transfer = .macBackup }.controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerShortcut(.rightTrigger, focused: true)
                    .controllerID("save.mac.backup").disabled(blocked || status?.hasSave != true)
            }
            CardRow(t("save.restore"), detail: loc.t("save.restore.how")) {
                Button(t("save.restoreButton"), icon: "arrow.uturn.backward") { transfer = .macRestore(nil) }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerID("save.mac.restore").disabled(blocked)
            }
        }
    }

    /// 设备上的存档和这台 Mac 的是两份：每台一行，备份都放在这台 Mac 的游戏库里
    private var deviceCard: some View {
        CardGroup(loc.t("save.group.device")) {
            CardRow(loc.t("save.files"), detail: loc.t("save.backup.everyone"),
                    accessory: AnyView(LauncherInfoTip(text: loc.t("save.files.info").replacingOccurrences(of: "{0}", with: "\(saves.keep)"), id: "save.files.info"))) {
                Button(t("save.reveal"), icon: "folder") { NSWorkspace.shared.open(URL(fileURLWithPath: saves.folder)) }.controllerButtonStyle(LauncherSecondaryButtonStyle())
                    .controllerID("save.files.reveal").disabled(saves.folder.isEmpty || saves.backups.isEmpty)
            }
            ForEach(devices) { deviceRow($0) }
        }
    }

    private func deviceRow(_ d: SaveDevice) -> some View {
        let line: (String, Color) = d.online == false ? (loc.t("save.device.offline"), LauncherPalette.warning)
            : !d.hasGame ? (loc.t("save.device.noGame"), LauncherTheme.Colors.secondary)
            : (d.last.map { loc.t("save.device.last").replacingOccurrences(of: "{0}", with: loc.moment($0.at)) } ?? loc.t("save.device.never"), LauncherTheme.Colors.secondary)
        return HStack(spacing: LauncherTheme.Space.section) {
            VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                Text(d.name).font(LauncherTheme.TypeStyle.section).lineLimit(1).truncationMode(.tail).help(d.name)
                Text(line.0).font(LauncherTheme.TypeStyle.caption).foregroundStyle(line.1).launcherWrap()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if d.online == false {   // 没连上：两颗都用不了，只留再找一次
                ExportRefreshButton(title: loc.t("save.device.refresh"), id: "save.device.refresh." + d.id, busy: probing) { probe() }.disabled(probing)
            } else {
                HStack(spacing: LauncherTheme.Space.small) {
                    Button(t("save.backupButton"), icon: "square.and.arrow.down") { transfer = .deviceBackup(d) }
                        .controllerID("save.device.backup." + d.id).disabled(blocked || model.phoneBusy || !d.hasGame)
                    Button(t("save.restoreButton"), icon: "arrow.uturn.backward") { transfer = .deviceRestore(d) }
                        .controllerID("save.device.restore." + d.id).disabled(blocked || model.phoneBusy || !d.hasGame || saves.backups.allSatisfy(\.tv))
                }
                .controllerButtonStyle(LauncherSecondaryButtonStyle()).fixedSize()
            }
        }
        .launcherRow()
    }

    /// 现查连着哪几台
    private func probe() {
        guard !probing else { return }
        probing = true
        Task { await model.loadPhoneOverview(probe: true); probing = false }
    }

    /// 备份 / 恢复做完：只更新那几行，读不到就留着原来的
    private func reload() async {
        if let s = try? await model.saveStatus(gameID) { status = s }
        if let s = try? await model.phoneSaves(gameID) { saves = s }
    }

    private func reason(_ error: Error) -> String { SaveSheetState.reason(error, loc) }

    private func refresh() {
        state.run(.status, failed: reason) { [model, gameID] events in
            if let found = try? await model.phoneSaves(gameID) { saves = found }   // 读不到不挡这台 Mac 的存档
            status = try await model.saveStatus(gameID, events: events)
        }
    }

    /// 「不要了」：删掉待放区里等着的存档，再重读状态（#2066）
    private func discard() {
        state.run(.discard, failed: reason) { [model, gameID] events in
            try await model.saveDiscardSeed(gameID, events: events)
            status = try await model.saveStatus(gameID)
        }
    }

    private func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }
}

extension Localizer {
    /// 「今天 14:20」「12月24日 21:05」；不是今年的带年份
    func moment(_ at: Date) -> String {
        let f = DateFormatter()
        var locale = Locale.Components(identifier: lang.code)
        locale.hourCycle = Locale.current.hourCycle   // 12 / 24 小时制跟系统
        f.locale = Locale(components: locale); f.formattingContext = .beginningOfSentence
        if Calendar.current.isDateInToday(at) || Calendar.current.isDateInYesterday(at) {
            f.dateStyle = .short; f.timeStyle = .short; f.doesRelativeDateFormatting = true
        } else {
            f.setLocalizedDateFormatFromTemplate(Calendar.current.isDate(at, equalTo: Date(), toGranularity: .year) ? "MMMdjmm" : "yMMMd")
        }
        return f.string(from: at)
    }
    /// 680 宽的弹窗，左边组名那一栏
    var groupLabelNarrow: CGFloat { lang.code.hasPrefix("zh") ? LauncherTheme.Metrics.groupLabelNarrow : LauncherTheme.Metrics.groupLabelNarrowWide }
}
