// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// S2Arm（不是上游文件）：导出确认页（0.6.4 维护者：游戏详情区 iPhone 这一侧只有「更新」「导出」两件事）。
//   ① 怎么签名（Apple ID / 我的证书〔导入过才可选〕/ 自签）② 出法（通用 S2Arm / 独立 App）③ 导到哪（设备多选，一项都没勾不能导出；一台都没接时先勾上导出到文件夹）→［取消］［开始］。
//   开始之后关掉这页、打开任务页：每台装置一件（失败的那台单独重试）。作业与参数见 S2ArmLauncherModel+ExportSheet
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

struct ExportSheetView: View {
    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject var loc: Localizer
    @Environment(\.dismiss) private var dismiss
    let request: ExportSheetRequest
    /// 出现时现查设备、签名方式、证书、Apple ID；离屏截图测试关掉（测试环境没有作业入口）
    var refreshOnAppear = true
    @State private var sign: String
    @State private var layout: String
    @State private var picked: Set<String>
    @State private var seeded: Bool
    /// nil = 玩家没动过：一台设备都没接时先勾上「导出到文件夹」
    @State private var toFolder: Bool?
    @State private var folder = ExportFolder.chosen

    init(model: S2ArmLauncherModel, request: ExportSheetRequest, refreshOnAppear: Bool = true, sign: String? = nil, layout: String? = nil, picked: Set<String>? = nil) {
        self.model = model; self.request = request; self.refreshOnAppear = refreshOnAppear
        _sign = State(initialValue: sign ?? "appleId")
        _layout = State(initialValue: layout ?? "shell")
        _picked = State(initialValue: picked ?? Set([request.preselect].compactMap { $0 }))
        _seeded = State(initialValue: sign != nil)
    }

    private var id: String { request.gameID }
    private var game: GameSummary? { model.games.first { $0.id == id } }
    private func t(_ key: String) -> String { BackendText.launcherText(key, language: loc.lang.sharedCode) }

    /// 设备的称呼：类型照实写（iPhone / iPad；读不到写「设备」）+ 名字
    static func deviceLabel(kind: String?, name: String, language: String) -> String {
        let k = kind.flatMap { $0.isEmpty ? nil : $0 } ?? BackendText.launcherText("exportsheet.device.generic", language: language)
        return S2ArmLauncherModel.named(k, name)
    }

    /// 这次能勾的设备行（顺序同作业给的）
    var rows: [ExportDeviceRow] {
        (model.exportPhones ?? []).map { S2ArmLauncherModel.exportDeviceRow($0, gameId: id, sign: sign, layout: layout) }
    }
    /// 真正会导入的那几台：勾了、而且按现在的签名 / 出法还能勾（换了签名后不能勾的自动不算）
    var chosen: [ExportDeviceRow] { rows.filter { $0.selectable && picked.contains($0.device) } }
    /// 一项都没勾：没有地方可放，「导出」停用，底栏说先选
    private var nothingChosen: Bool { chosen.isEmpty && !exportsFolder }
    private var exportsFolder: Bool { toFolder ?? (model.exportPhones != nil && rows.isEmpty) }
    /// 没另选过时成品放哪：通用 S2Arm 在游戏库的「S2Arm 游戏包」，独立 App 在这款自己的文件夹（作业层 install.S2ARM_DIRS / app_folder）
    private var folderHome: String {
        let library = model.provider.client.environment.library as NSString
        return layout == "standalone" ? library as String : library.appendingPathComponent(loc.lang.code.hasPrefix("zh") ? "S2Arm 游戏包" : "S2Arm Game Packs")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LauncherSheetHeading(t("exportsheet.title").replacingOccurrences(of: "{0}", with: game?.name ?? ""))
                .launcherSheetHeader()
            LauncherSheetScroll { form }
            LauncherSheetFooter { footer }
        }
        .onAppear {
            guard refreshOnAppear else { return }
            model.loadExportPhones(); model.refreshInstallMode(); model.refreshDevCert(); model.refreshAppleAccount()
            seed()
        }
        .onChange(of: model.installMode) { _ in seed() }
        .onExitCommand { dismiss() }
        .appleLoginSheet(model, host: "exportSheet")   // ① 选了 Apple ID 还没登录：就地登录，不离开这页
        .launcherSheet(.form, height: LauncherTheme.Metrics.settingsHeight)
        .font(LauncherTheme.TypeStyle.detail)
        .preferredColorScheme(.dark)
        .tint(LauncherPalette.cream)
    }

    /// 缺省：签名 = 设置里当前的；出法 = 这款现在按哪种推。玩家动过就不再改
    private func seed() {
        guard !seeded else { return }
        sign = model.defaultExportSign()
        layout = model.installMode.layout(for: id)
        if model.installMode.loaded { seeded = true }
    }

    // ---- 确认页 ----

    private var form: some View {
            VStack(alignment: .leading, spacing: 0) {
            LauncherFormStep(t("exportsheet.sign.title")) {
                SignChoiceList(model: model, selection: sign, id: "exportsheet.sign", host: "exportSheet", installing: true) { sign = $0; seeded = true }
            }
            InstallLayoutRow(model: model, gameId: id, refreshOnAppear: false, selection: $layout, exportSign: sign, title: t("exportsheet.layout.title"))
            LauncherFormStep(t("exportsheet.devices.title"), last: true) {
                if model.exportPhones == nil {
                    HStack(spacing: 8) { LauncherSpinner(); Text(t("exportsheet.devices.loading")).launcherProcessing() }
                }
                VStack(spacing: 0) {
                    if model.exportPhones?.isEmpty == true { noDeviceRow; CardDivider(full: true) }
                    ForEach(rows) { row in deviceRow(row); CardDivider(full: true) }
                    ExportFolderRow(on: exportsFolder, folder: exportsFolder ? $folder : Binding(get: { nil }, set: { folder = $0 }), home: folderHome, id: "exportsheet.folder") { toFolder = $0 }
                }
                .padding(.vertical, -LauncherTheme.Space.small)
            }
            }
    }

    /// 一台都没接：版面同下面的勾选行，图标占勾选框那一格
    private var noDeviceRow: some View {
        HStack(spacing: LauncherTheme.Space.medium) {
            HStack(alignment: .top, spacing: LauncherTheme.Space.medium) {
                Image(systemName: "iphone.slash").font(.system(size: LauncherTheme.IconSize.row)).foregroundStyle(LauncherTheme.Colors.secondary).frame(width: 16, height: 20).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t("exportsheet.devices.none")).font(LauncherTheme.TypeStyle.section).foregroundStyle(LauncherTheme.Colors.text).frame(minHeight: 20)
                    Text(loc.t("exportsheet.devices.connect")).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary).launcherWrap()
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            ExportRefreshButton(title: t("export.android.refresh"), id: "exportsheet.refresh") { model.loadExportPhones() }
        }
        .padding(.vertical, LauncherTheme.Space.medium)
    }

    private func gameStateText(_ s: ExportDeviceRow.GameState) -> String {
        switch s {
        case .latest: return loc.t("exportsheet.state.latest")
        case .old: return t("exportsheet.game.old")
        case .none: return loc.t("exportsheet.state.none")
        case .present: return t("console.game.present")
        case .unknown: return t("console.game.unknown")
        case .pending: return t("console.game.pending")
        case .removed: return t("console.game.removed")
        }
    }

    /// 设备自己的提醒：读不出来的写作业层原句，别的写两级（什么事、怎么办）
    @ViewBuilder private func noteView(_ n: ExportDeviceRow.Note, selectable: Bool) -> some View {
        let key: String? = switch n {
        case .offline, .deviceAccess: nil
        case .needCert: "needCert"
        case .launcherSigned: "launcherSigned"
        case .noShell: sign == "none" ? "noShellSelfSign" : "noShell"
        case .shellOld: "shellOld"
        case .standaloneSelfSign: "standaloneSelfSign"
        }
        if let key { LauncherWarning(loc.t("exportsheet.warn." + key + ".title"), loc.t("exportsheet.warn." + key)).padding(.top, LauncherTheme.Space.xSmall) }
        else if case .deviceAccess(let error) = n { Text(loc.backend(error)) }
        else { Text(t("exportsheet.note.offline")) }
    }

    private func linkTitle(_ n: ExportDeviceRow.Note?) -> String {
        n == .shellOld ? t("exportsheet.link.updateShell") : t("exportsheet.link.installShell")
    }

    /// 去首位 S2Arm 卡（总控台）管这台：装 / 更新 S2Arm、别的工具装的 S2Arm 怎么导入证书都在那里
    private func openConsole(_ device: String) {
        model.consoleDevice = device
        dismiss()
        model.openConsoleFromTopBar()
    }

    private func deviceRow(_ row: ExportDeviceRow) -> some View {
        let on = row.selectable && picked.contains(row.device)
        return ExportCheckRow(title: Self.deviceLabel(kind: row.kind, name: row.name, language: loc.lang.sharedCode), on: on, enabled: row.selectable,
                              id: "exportsheet.device." + row.device, toggle: { if on { picked.remove(row.device) } else { picked.insert(row.device) } }) {
            Text(gameStateText(row.game))
            if let note = row.note { noteView(note, selectable: row.selectable) }
        } trailing: {
            if row.hasLink {
                Button(linkTitle(row.note), icon: "iphone") { openConsole(row.device) }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerID("exportsheet.link." + row.device)
            }
        }
    }

    // ---- 底栏 ----

    @ViewBuilder private var footer: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                if let game, !game.iphoneExportable {   // 没做好 iPhone 版：开始后先在电脑上做好再导出，按钮不擅自开始
                    Label(loc.t("exportsheet.prepare.mac"), systemImage: "exclamationmark.triangle")
                        .font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherPalette.warning).launcherWrap()
                        .accessibilityIdentifier("exportsheet.prepare")
                }
                if nothingChosen, model.exportPhones != nil {
                    Text(loc.t("exportsheet.pick")).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary).launcherWrap()
                        .accessibilityIdentifier("exportsheet.pick")
                }
            }
            Spacer(minLength: 8)
                Button(t("exportsheet.cancel"), icon: "xmark") { dismiss() }.controllerButtonStyle(LauncherSecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction).controllerShortcut(.back).accessibilityIdentifier("exportsheet.cancel")
                Button { start() } label: { Label(loc.t("exportsheet.go"), systemImage: "square.and.arrow.up") }
                    .controllerButtonStyle(LauncherPrimaryButtonStyle()).keyboardShortcut(.defaultAction).controllerShortcut(.rightTrigger)
                    .disabled(game == nil || nothingChosen).accessibilityIdentifier("exportsheet.start")
        }
    }

    private func start() {
        guard let game else { return }
        let devices = chosen.map { ExportPlan.Device(key: $0.device, kind: $0.kind, name: $0.name) }
        model.startExportSheet(game, sign: sign, layout: layout, devices: devices,
                               alsoFolder: exportsFolder, folder: exportsFolder ? folder : nil)
        dismiss()
        if game.iphoneExportable { model.openTasks(kind: .install, gameID: game.id) }   // 要先出 iPhone 包的，export() 已经打开那件出包
    }
}
