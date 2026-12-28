// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 备份和恢复共用的一个弹窗（这台 Mac 的、设备的）：确认 → 执行 → 结果，换步骤只换内容，大小不变。
// 盖在存档弹窗上面；停止前在同一个弹窗里问一句，问的时候照常往下做，先做完就直接换成结果。
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

/// 弹窗里正在跑的存档作业、它的进度，和最近一次的失败。
@MainActor
final class SaveSheetState: ObservableObject {
    enum Op: String { case status, backup, inspect, restore, discard, phoneBackup, phoneRestore }

    @Published private(set) var running: Op?
    @Published private(set) var progress = JobProgress()
    /// 停下来等玩家解锁 / 重新连上
    @Published private(set) var wait: JobWait?
    @Published private(set) var stopping = false
    /// 最近一次跑的是哪个：失败原因写在它那一行下面
    @Published private(set) var last: Op?
    /// 最近一次失败：作业层原话，或界面自己的一句（都已按界面语言给出）。
    @Published private(set) var failure: String?
    private var work: Task<Void, Never>?

    var busy: Bool { running != nil }
    /// 开始往存档里写了：不让停、不让关。恢复到设备时，等解锁那一段还没动设备上的存档，可以停
    var writing: Bool { running == .restore || running == .phoneRestore && (wait == nil || progress.total != nil) }

    /// 起一个作业：清掉上一次的失败，事件转回主线程按顺序进进度。`stopped`：玩家停掉了
    func run(_ op: Op, failed: @escaping (Error) -> String, stopped: @escaping () -> Void = {}, _ body: @escaping @MainActor (EventSink) async throws -> Void) {
        guard running == nil else { return }
        running = op; last = op; progress = JobProgress(); failure = nil; wait = nil; stopping = false
        let sink = EventSink { [weak self] event in
            DispatchQueue.main.async { self?.ingest(event) }
        }
        work = Task { [weak self] in
            var cancelled = false
            do { try await body(sink) } catch is CancellationError { cancelled = true
            } catch let f as JobFailure where f.state == .cancelled { cancelled = true
            } catch { self?.failure = failed(error) }
            self?.running = nil; self?.work = nil; self?.wait = nil; self?.stopping = false
            if cancelled { stopped() }
        }
    }

    private func ingest(_ event: EngineEvent) {
        guard running != nil, event.ev != "heartbeat" else { return }
        progress.ingest(event)
        if let w = event.fields["waiting"] as? [String: Any] { wait = JobWait(w) }
    }

    /// 停掉读状态 / 备份 / 检查；已经在写存档的不停：作业层自己做完或回退。
    func stop() {
        guard let work, !writing else { return }
        stopping = true; work.cancel()
    }

    /// 失败原因：作业层原话按界面语言显示；读不全 / 起不来给界面自己的话。
    static func reason(_ error: Error, _ loc: Localizer) -> String {
        func t(_ id: String) -> String { BackendText.launcherText(id, language: loc.lang.sharedCode) }
        if error is SaveResultIncomplete { return t("save.incomplete") }
        if let f = error as? JobFailure {
            return f.state == .interrupted || (f.errorDescription ?? "").isEmpty ? t("save.interrupted") : loc.backend(f.errorDescription ?? "")
        }
        if let e = error as? JobClientError { return loc.backend(e.message) }
        return t("save.interrupted")
    }
    /// 这个作业那一行下面的黄字：没成的原因
    func remark(_ op: Op) -> String { last == op ? failure ?? "" : "" }
}

/// Mac 备份放在哪：默认文件夹「文稿」，记住上次选的；那个文件夹不在了就回到文稿
enum SaveBackupPlace {
    private static let key = "S2ASaveBackupFolder"
    static var folder: URL {
        get {
            var dir: ObjCBool = false
            if let path = UserDefaults.standard.string(forKey: key), FileManager.default.fileExists(atPath: path, isDirectory: &dir), dir.boolValue { return URL(fileURLWithPath: path, isDirectory: true) }
            return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first ?? FileManager.default.homeDirectoryForCurrentUser
        }
        set { UserDefaults.standard.set(newValue.path, forKey: key) }
    }

    /// 「游戏名 20261228-1420.s2asave」；已经有同名的就加编号，不碰原来那份
    static func file(game: String, in folder: URL, at now: Date = Date()) -> URL {
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX"); stamp.dateFormat = "yyyyMMdd-HHmm"
        var safe = game.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters)).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        while safe.utf8.count > 200 { safe.removeLast() }   // 文件名最长 255 字节
        let base = "\(safe) \(stamp.string(from: now))"
        var n = 1
        while true {
            let url = folder.appendingPathComponent(n == 1 ? "\(base).s2asave" : "\(base) \(n).s2asave")
            if !FileManager.default.fileExists(atPath: url.path) { return url }
            n += 1
        }
    }

    /// 在 `roots`（游戏库、这款所在的位置）里面：作业层不收
    static func inside(_ folder: URL, _ roots: [String]) -> Bool {
        let at = folder.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
        return roots.contains { root in
            guard !root.isEmpty else { return false }
            let path = URL(fileURLWithPath: root).resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
            return at == path || at.hasPrefix(path + "/")
        }
    }

    /// 「文稿 › 备份」：用访达里看得到的名字
    @MainActor static func label(_ folder: URL, _ loc: Localizer) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path, path = folder.path
        if path.contains("/Library/Mobile Documents/com~apple~CloudDocs") { return ShortPath.parts(path, cloud: loc.t("s2arm.path.icloud")).joined(separator: " › ") }
        guard path.hasPrefix(home + "/") else { return path }
        var at = URL(fileURLWithPath: home), parts: [String] = []
        for name in path.dropFirst(home.count).split(separator: "/") { at.appendPathComponent(String(name)); parts.append(FileManager.default.displayName(atPath: at.path)) }
        if path == home + "/Documents" || path.hasPrefix(home + "/Documents/") { parts[0] = loc.t("save.to.documents") }   // 跟界面语言，不跟系统语言
        return parts.joined(separator: " › ")
    }
}

struct SaveTransferSheet: View {
    enum Action: Identifiable, Equatable {
        case macBackup, macRestore(URL?), deviceBackup(SaveDevice), deviceRestore(SaveDevice)
        var id: String {
            switch self {
            case .macBackup: return "macBackup"
            case .macRestore: return "macRestore"
            case .deviceBackup(let d): return "backup:" + d.id
            case .deviceRestore(let d): return "restore:" + d.id
            }
        }
        var backsUp: Bool { switch self { case .macBackup, .deviceBackup: return true; default: return false } }
        var device: SaveDevice? { switch self { case .deviceBackup(let d), .deviceRestore(let d): return d; default: return nil } }
    }

    /// 结果页：标题、颜色、一两行说明，下面的资料行按动作另算
    private enum Ending: Equatable {
        case done(note: String = "")
        case same, none, lost(partial: Bool), failed(FailureCopy)
        /// 这份备份用不了（检查没过）
        case unusable(String)
    }

    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject var loc: Localizer
    @Environment(\.dismiss) private var dismiss
    let gameID: String
    let gameName: String
    let action: Action
    /// 这台 Mac 上的存档多大（A1 写的）；没读到为 nil
    let size: Int64?
    /// 各台设备留在这台 Mac 上的备份，新的在前
    let backups: [PhoneSaveInfo]
    /// 做完、存档或备份变了：存档弹窗重读那几行
    let changed: () -> Void
    @StateObject private var state = SaveSheetState()
    @State private var ending: Ending?
    /// 按了停止，在问要不要停
    @State private var asking = false
    @State private var folder = SaveBackupPlace.folder
    /// Mac 备份实际写下的文件 / 这次给设备留下的那一份
    @State private var written: URL?
    @State private var kept: PhoneSaveInfo?
    @State private var source: URL?
    @State private var preview: SavePreviewInfo?
    @State private var pick: String?
    @State private var hadOriginal = false
    @State private var dropping = false

    init(model: S2ArmLauncherModel, gameID: String, gameName: String, action: Action, size: Int64? = nil, backups: [PhoneSaveInfo] = [], changed: @escaping () -> Void = {}) {
        self.model = model; self.gameID = gameID; self.gameName = gameName; self.action = action; self.size = size; self.backups = backups; self.changed = changed
        if case .macRestore(let url) = action { _source = State(initialValue: url) }
        _pick = State(initialValue: backups.first { !$0.tv }?.id)
    }

    private func t(_ id: String) -> String { BackendText.launcherText(id, language: loc.lang.sharedCode) }
    private func named(_ key: String, _ name: String) -> String { loc.t(key).replacingOccurrences(of: "{0}", with: name) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LauncherSheetHeading(asking ? loc.t(action.backsUp ? "save.sheet.stop" : "save.sheet.stopRestore") : title, game: gameName, titleMax: 290).launcherSheetHeader()
            Group {
                if asking { stopAsk }
                else if working { running }
                else if let ending { result(ending) }
                else { confirm }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            LauncherSheetFooter { footer }
        }
        .onAppear { if source != nil { inspect() } }
        .onChange(of: state.running) { if $0 == nil { asking = false } }   // 问的时候先做完了：直接换成结果
        .onChange(of: state.writing) { if $0 { asking = false } }
        .interactiveDismissDisabled(working)
        .launcherSheet(.small, height: LauncherTheme.Metrics.smallHeight)
    }

    /// 检查备份在确认那一页就地做，不算执行中
    private var working: Bool { state.busy && state.running != .inspect }

    private var title: String {
        switch action {
        case .macBackup: return loc.t("save.sheet.macBackup")
        case .macRestore: return loc.t("save.sheet.macRestore")
        case .deviceBackup(let d): return named("save.sheet.deviceBackup", d.name)
        case .deviceRestore(let d): return named("save.sheet.deviceRestore", d.name)
        }
    }

    // ---- 确认 ----

    @ViewBuilder private var confirm: some View {
        switch action {
        case .macBackup:
            page {
                placeField
                facts([(t("save.size"), size.map(FreeSpaceView.size) ?? "—"), (loc.t("save.scope.backup"), loc.t("save.scope.all"))])
            }
        case .deviceBackup(let d):
            page { facts([(loc.t("save.last"), d.last.map(when) ?? loc.t("save.device.never")), (loc.t("save.scope.backup"), loc.t("save.scope.all")), (loc.t("save.to"), loc.t("save.to.library"))]) }
        case .macRestore:
            page {
                fileField
                if let notice = preview?.notice, !notice.isEmpty { LauncherWarning(loc.backend(notice), loc.t("save.keep.both")) }   // 版本对不上、目录结构存疑：讲清楚，照样能恢复
                facts([(loc.t("save.time"), state.running == .inspect ? loc.t("save.file.checking") : preview.map { $0.createdAt.map { loc.moment($0) } ?? loc.t("save.time.unknown") } ?? "—"),
                       (loc.t("save.bytes"), preview.map { FreeSpaceView.size($0.totalBytes) } ?? "—"),
                       (loc.t("save.scope"), preview.map(scope) ?? "—")])
            }
        case .deviceRestore: picker
        }
    }

    /// 各台设备的备份都能选；备份多时只滚清单，恢复范围留在原位
    private var picker: some View {
        VStack(alignment: .leading, spacing: 0) {
            LauncherScroll {
                VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) {
                    ForEach(backups) { b in
                        LauncherRadioRow(selected: pick == b.id, action: { pick = b.id }) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(owner(b)).font(LauncherTheme.TypeStyle.body).lineLimit(1).truncationMode(.tail).help(owner(b))
                                Text([when(b), FreeSpaceView.size(b.bytes), b.tv ? loc.t("save.pick.tv") : ""].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary).launcherWrap()
                                if pick == b.id, !b.device.isEmpty, b.device != action.device?.id {   // 存档索引按设备各记各的，换一台不一定对得上：讲清楚，照样能恢复
                                    Text(loc.t("save.pick.other")).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherPalette.warning).launcherWrap()
                                }
                            }
                        }
                        .disabled(b.tv).controllerID("save.pick." + b.id)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, LauncherTheme.Space.section).launcherScrollContent()
            }
            .launcherScrollGutter()
            LauncherSheetRule()
            facts([(loc.t("save.scope"), loc.t("save.scope.all"))])
        }
        .padding(.horizontal, LauncherTheme.Space.page)
    }

    private func page<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let content = content()
        return LauncherScroll {
            VStack(alignment: .leading, spacing: LauncherTheme.Space.small) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, LauncherTheme.Space.page).padding(.vertical, LauncherTheme.Space.section)
        }
    }

    /// 标题和值各自对齐：比设备名、备份名小一级
    private func facts(_ rows: [(String, String)]) -> some View {
        VStack(spacing: 0) {
            ForEach(rows, id: \.0) { row in
                HStack(spacing: LauncherTheme.Space.section) {
                    Text(row.0).font(LauncherTheme.TypeStyle.captionStrong).fixedSize()
                    Text(row.1).font(LauncherTheme.TypeStyle.caption).monospacedDigit().lineLimit(1).truncationMode(.middle).help(row.1)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding(.vertical, LauncherTheme.Space.medium).accessibilityElement(children: .combine)
            }
        }
    }

    // ---- 选位置、选文件 ----

    private var insideLibrary: Bool { SaveBackupPlace.inside(folder, [model.provider.client.environment.library, model.games.first { $0.id == gameID }?.location.folder ?? ""]) }

    private var placeField: some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
            SaveField(symbol: "folder", label: loc.t("save.to"), value: SaveBackupPlace.label(folder, loc), help: folder.path, action: loc.t("save.to.change"), id: "save.place") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
                panel.title = t("save.backupPanel"); panel.prompt = loc.t("save.folder.panel"); panel.directoryURL = folder
                guard LauncherWindowPresenter.current.runPanel(panel) == .OK, let url = panel.url else { return }
                folder = url
                if !insideLibrary { SaveBackupPlace.folder = url }
            }
            if insideLibrary { Text(loc.t("save.to.inside")).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherPalette.danger).launcherWrap() }
        }
    }

    /// 自家备份不写扩展名（同访达），宽度留给名字和日期；完整路径在悬停提示里
    private func fileName(_ url: URL) -> String { url.pathExtension == "s2asave" ? url.deletingPathExtension().lastPathComponent : url.lastPathComponent }

    private var fileField: some View {
        SaveField(symbol: "doc", label: loc.t("save.file"), value: source.map(fileName) ?? loc.t("save.file.empty"), help: source?.path ?? "", muted: source == nil,
                  action: loc.t(source == nil ? "save.file.pick" : "save.file.repick"), id: "save.file", lit: dropping, press: chooseFile)
            .onDrop(of: [UTType.fileURL], isTargeted: $dropping) { providers in
                LauncherView.fileURLs(providers) { if let url = $0.first { take(url) } }
                return true
            }
            .disabled(state.busy)
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.title = t("save.choosePanel")
        panel.message = loc.t("save.restore.accepts").replacingOccurrences(of: "{0}", with: "S2Arm、JKSV、Checkpoint、yuzu、Ryujinx".replacingOccurrences(of: "、", with: loc.t("s2arm.punct.list")))
        panel.allowedContentTypes = [SaveManageSheet.backupType, .zip, .folder]
        panel.canChooseFiles = true; panel.canChooseDirectories = true
        if let auto = model.games.first(where: { $0.id == gameID }).flatMap(Self.autoBackups) { panel.directoryURL = auto }
        guard LauncherWindowPresenter.current.runPanel(panel) == .OK, let url = panel.url else { return }
        take(url)
    }

    /// 换上存档位置里的存档之前自动留的备份：有就先打开那个文件夹
    static func autoBackups(_ game: GameSummary) -> URL? {
        guard !game.location.folder.isEmpty else { return nil }
        let url = URL(fileURLWithPath: game.location.folder).appendingPathComponent("save-backups/auto", isDirectory: true)
        return (try? FileManager.default.contentsOfDirectory(atPath: url.path))?.contains { $0.hasSuffix(".s2asave") } == true ? url : nil
    }

    private func take(_ url: URL) {
        guard !state.busy else { return }
        source = url; inspect()
    }

    private func scope(_ p: SavePreviewInfo) -> String {
        if p.allPlayers { return loc.t("save.scope.all") }
        let first = loc.t("s2arm.players.first")
        return loc.t("save.scope.one").replacingOccurrences(of: "{0}", with: S2ArmLauncherModel.playerStore(firstDefault: first).current.displayName(firstDefault: first))
    }

    private var picked: PhoneSaveInfo? { backups.first { $0.id == pick } }
    private func when(_ b: PhoneSaveInfo) -> String { loc.moment(b.at) }
    /// 备份时记下的名字；旧备份没记，写 iPhone
    private func owner(_ b: PhoneSaveInfo) -> String { b.deviceName.isEmpty ? "iPhone" : b.deviceName }

    // ---- 执行中 ----

    private var running: some View {
        TimelineView(.periodic(from: .now, by: 1)) { now in
            page {
                if let wait = state.wait {
                    headline(wait.reason == .unlock ? "lock" : "cable.connector", LauncherPalette.warning, loc.t("task.wait." + wait.reason.rawValue))
                    note(named("task.wait.\(wait.reason.rawValue).next", action.device?.name ?? ""))
                    facts([(loc.t("task.wait.left"), TaskFigure.exact(max(0, wait.until.timeIntervalSince(now.date)), loc))] + about)
                } else {
                    Text(state.stopping ? loc.t("task.stopping") : fraction.map { "\(Int($0 * 100))%" } ?? loc.t(action.backsUp ? "save.run.backup" : "save.run.restore"))
                        .font(LauncherTheme.TypeStyle.title).monospacedDigit().frame(minHeight: 30, alignment: .leading)
                    LauncherProgressBar(value: fraction)
                    note(doing).padding(.top, LauncherTheme.Space.small)
                    facts(about)
                }
            }
        }
    }

    /// 设备备份一个文件都没到之前不写 0%：工具可能不是一个一个写下来的，那样只来回流动
    private var fraction: Double? {
        guard let f = state.progress.fraction, !(state.running == .phoneBackup && f == 0) else { return nil }
        return f
    }

    private var doing: String {
        guard action.device != nil else { return fraction == nil ? "" : loc.t(action.backsUp ? "save.run.backup" : "save.run.restore") }
        return loc.t(fraction == nil ? "save.run.unlocked" : action.backsUp ? "save.run.backup.device" : "save.run.restore.device")
    }

    private var about: [(String, String)] {
        switch action {
        case .macBackup: return [(loc.t("save.scope.backup"), loc.t("save.scope.all")), (loc.t("save.to"), SaveBackupPlace.label(folder, loc))]
        case .deviceBackup: return [(loc.t("save.scope.backup"), loc.t("save.scope.all")), (loc.t("save.to"), loc.t("save.to.library"))]
        case .macRestore: return preview.map { [(loc.t("save.time"), $0.createdAt.map { loc.moment($0) } ?? loc.t("save.time.unknown")), (loc.t("save.scope"), scope($0))] } ?? []
        case .deviceRestore: return (picked.map { [(loc.t("save.one"), owner($0) + " " + when($0))] } ?? []) + [(loc.t("save.scope"), loc.t("save.scope.all"))]
        }
    }

    private var stopAsk: some View {
        let key = action.backsUp ? "save.stop.kept" : "save.stop.untouched"
        return page {
            Text(loc.t(key)).font(LauncherTheme.TypeStyle.section).launcherWrap()
            note(loc.t(key + ".note"))
        }
    }

    // ---- 结果 ----

    private func headline(_ symbol: String, _ color: Color, _ title: String) -> some View {
        HStack(spacing: LauncherTheme.Space.medium) {
            Image(systemName: symbol).font(.system(size: LauncherTheme.IconSize.row, weight: .semibold)).frame(width: LauncherTheme.IconSize.status).accessibilityHidden(true)
            Text(title).font(LauncherTheme.TypeStyle.title).launcherWrap()
        }
        .foregroundStyle(color).frame(minHeight: 30, alignment: .leading)
        .accessibilityElement(children: .combine).accessibilityIdentifier("save.result")
    }

    @ViewBuilder private func note(_ text: String, _ color: Color = LauncherTheme.Colors.secondary) -> some View {
        if !text.isEmpty { Text(text).font(LauncherTheme.TypeStyle.caption).foregroundStyle(color).launcherWrap() }
    }

    private func result(_ ending: Ending) -> some View {
        page {
            switch ending {
            case .done(let more):
                headline("checkmark.circle", LauncherPalette.ready, loc.t(action.backsUp ? "save.end.backup" : "save.end.restore"))
                note(more, LauncherPalette.warning)
                facts(outcome)
            case .same:
                headline("checkmark.circle", LauncherPalette.ready, loc.t("save.end.same"))
                note(loc.t("save.end.same.note"))
                facts([(loc.t("save.last"), kept.map(when) ?? "—"), (loc.t("save.bytes"), kept.map { FreeSpaceView.size($0.bytes) } ?? "—"), (loc.t("save.to"), loc.t("save.to.library"))])
            case .none:
                headline("exclamationmark.triangle", LauncherPalette.warning, loc.t("save.end.none"))
                note(loc.t("save.end.none.note"))
            case .lost(let partial):
                headline("exclamationmark.triangle", LauncherPalette.warning, loc.t("task.wait.lost"))
                note(loc.t("save.lost.next"))
                if partial { note(loc.t("save.lost.partial"), LauncherPalette.warning) }
                if case .deviceBackup(let d) = action { facts(d.last.map { [(loc.t("save.last"), when($0))] } ?? []) } else { facts(about) }
            case .failed(let why):
                headline("exclamationmark.triangle", LauncherPalette.danger, loc.t(action.backsUp ? "save.end.backupFailed" : "save.end.restoreFailed"))
                note(why.reason, LauncherPalette.danger)
                note(why.next)
                if case .macBackup = action { placeField } else if case .deviceBackup(let d) = action { facts(d.last.map { [(loc.t("save.last"), when($0))] } ?? []) } else { facts(about) }
            case .unusable(let why):
                headline("exclamationmark.triangle", LauncherPalette.danger, loc.t("save.restore.cannot"))
                note(why, LauncherPalette.danger)
                note(loc.t("save.bad.note"))
                fileField
            }
        }
    }

    private var outcome: [(String, String)] {
        switch action {
        case .macBackup:
            guard let written else { return [] }
            let bytes = (try? FileManager.default.attributesOfItem(atPath: written.path)[.size] as? NSNumber)?.int64Value
            return [(loc.t("save.name"), fileName(written)), (loc.t("save.bytes"), bytes.map(FreeSpaceView.size) ?? size.map(FreeSpaceView.size) ?? "—"),
                    (loc.t("save.to"), SaveBackupPlace.label(written.deletingLastPathComponent(), loc))]
        case .deviceBackup:
            return [(loc.t("save.at"), kept.map(when) ?? "—"), (loc.t("save.bytes"), kept.map { FreeSpaceView.size($0.bytes) } ?? "—"), (loc.t("save.to"), loc.t("save.to.library"))]
        case .macRestore, .deviceRestore:
            return about + [(loc.t("save.original"), loc.t(hadOriginal ? "save.original.kept" : "save.original.none"))]
        }
    }

    // ---- 底栏 ----

    @ViewBuilder private var footer: some View {
        if asking {
            Spacer(minLength: 0)
            Button(loc.t("task.goOn"), icon: "play.fill") { asking = false }
                .controllerButtonStyle(LauncherSecondaryButtonStyle()).keyboardShortcut(.cancelAction).controllerShortcut(.rightTrigger, .back, focused: true).controllerID("save.goOn")
            stopButton { state.stop() }.controllerID("save.stop.sure").disabled(state.stopping)
        } else if working {
            if state.writing || state.running == .phoneRestore && state.wait == nil {
                LauncherSheetNote(loc.t("save.run.noStop")).frame(minHeight: LauncherTheme.Metrics.controlHeight)   // 没有按钮，底栏一样高
            } else {
                Spacer(minLength: 0)
                if action.backsUp {
                    stopButton { asking = true }.keyboardShortcut(.cancelAction).controllerShortcut(.rightTrigger, .back).controllerID("save.stop").disabled(state.stopping)
                } else {
                    Button(t("save.cancel"), icon: "xmark") { asking = true }.controllerButtonStyle(LauncherSecondaryButtonStyle())
                        .keyboardShortcut(.cancelAction).controllerShortcut(.rightTrigger, .back).controllerID("save.stop").disabled(state.stopping)
                }
            }
        } else if let ending {
            Spacer(minLength: 0)
            switch ending {
            case .done, .same, .none:
                if let place = reveals {
                    Button(t("save.reveal"), icon: "folder") { NSWorkspace.shared.activateFileViewerSelecting([place]) }.controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerID("save.reveal")
                }
                Button(t("save.done"), icon: "checkmark") { dismiss() }
                    .controllerButtonStyle(LauncherPrimaryButtonStyle()).keyboardShortcut(.defaultAction).controllerShortcut(.rightTrigger, .back).controllerID("save.close")
            case .lost, .failed:
                closeButton(loc.t("action.close"))
                Button(t("export.fail.retry"), icon: "arrow.clockwise") { retry() }
                    .controllerButtonStyle(LauncherPrimaryButtonStyle()).keyboardShortcut(.defaultAction).controllerShortcut(.rightTrigger, focused: true).controllerID("save.retry")
                    .disabled(blocked || !ready)
            case .unusable:
                closeButton(t("save.cancel"))
                startButton
            }
        } else {
            if action.backsUp { Spacer(minLength: 0) } else { LauncherSheetNote(loc.t("save.before")) }
            closeButton(t("save.cancel"))
            startButton
        }
    }

    private func stopButton(_ press: @escaping () -> Void) -> some View {
        Button(t("save.stop"), icon: "stop.fill", action: press).controllerButtonStyle(LauncherSecondaryButtonStyle(accent: LauncherPalette.danger))
    }

    private func closeButton(_ title: String) -> some View {
        Button(title, icon: "xmark") { state.stop(); dismiss() }.fixedSize()
            .controllerButtonStyle(LauncherSecondaryButtonStyle()).keyboardShortcut(.cancelAction).controllerShortcut(.rightTrigger, .back).controllerID("save.close")
    }

    private var startButton: some View {
        Button(loc.t(action.backsUp ? "save.do.backup" : "save.do.restore"), icon: action.backsUp ? "square.and.arrow.down" : "arrow.uturn.backward") { start() }.fixedSize()
            .controllerButtonStyle(LauncherPrimaryButtonStyle()).keyboardShortcut(.defaultAction).controllerShortcut(.rightTrigger, focused: true).controllerID("save.start")
            .disabled(blocked || !ready)
    }

    /// 别的作业在跑（设备那几种还看手机作业）
    private var blocked: Bool { state.busy || model.busy || action.device != nil && model.phoneBusy }
    private var ready: Bool {
        switch action {
        case .macBackup: return !insideLibrary
        case .deviceBackup: return true
        case .macRestore: return preview != nil
        case .deviceRestore: return picked != nil
        }
    }

    private var reveals: URL? {
        switch action {
        case .macBackup: return written
        case .deviceBackup: return kept.flatMap { k in model.games.first { $0.id == gameID }.map { URL(fileURLWithPath: $0.location.folder).appendingPathComponent("save_backup/" + k.id) } }.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        case .macRestore, .deviceRestore: return nil
        }
    }

    // ---- 做 ----

    /// 恢复到 Mac 没成：备份或当前存档可能已经变了，重新检查一次再让玩家按恢复
    private func retry() { if case .macRestore = action { ending = nil; inspect() } else { start() } }

    private func inspect() {
        guard let source else { return }
        preview = nil; ending = nil
        state.run(.inspect, failed: { error in
            let why = (error as? JobFailure)?.code == "save_wrong_game" ? loc.t("save.bad.game") : LauncherCopy.note(SaveSheetState.reason(error, loc))
            ending = .unusable(why)
            return why
        }) { [model, gameID] events in
            preview = try await model.saveInspect(gameID, source: source, events: events)
        }
    }

    private func start() {
        guard !blocked, ready else { return }
        ending = nil; asking = false
        switch action {
        case .macBackup:
            let to = SaveBackupPlace.file(game: gameName, in: folder)
            state.run(.backup, failed: failed, stopped: { dismiss() }) { [model, gameID] events in
                written = URL(fileURLWithPath: try await model.saveBackup(gameID, to: to, events: events))
                finish(.done())
            }
        case .deviceBackup(let d):
            state.run(.phoneBackup, failed: failed, stopped: { dismiss() }) { [model, gameID] events in
                guard let r = try await model.phoneSaveBackup(gameID, device: d.id, events: events) else { return finish(.none) }
                kept = (try? await model.phoneSaves(gameID))?.backups.first { $0.id == r.id }
                finish(r.added ? .done() : .same)
            }
        case .macRestore:
            guard let preview else { return }
            let waiting = t("save.restoreDonePending")
            state.run(.restore, failed: failed) { [model, gameID, loc] events in   // 覆盖前作业层自动留一份当前存档
                let r = try await model.saveRestore(gameID, preview: preview, events: events)
                hadOriginal = r.hadOriginal
                finish(.done(note: r.cleanupWarning.isEmpty ? (r.pending ? waiting : "") : LauncherCopy.note(loc.backend(r.cleanupWarning))))   // #2066：只放进了待放区，那句说清什么时候生效
            }
        case .deviceRestore(let d):
            guard let picked else { return }
            state.run(.phoneRestore, failed: failed, stopped: { dismiss() }) { [model, gameID, loc] events in
                let r = try await model.phoneSaveRestore(gameID, backup: picked.id, device: d.id, events: events)
                hadOriginal = r.hadOriginal
                finish(.done(note: r.indexed ? "" : loc.t("save.phone.done.unindexed")))
            }
        }
    }

    private func finish(_ how: Ending) { ending = how; changed() }

    static let lost: Set<String> = ["device_disconnected", "device_not_connected", "device_not_ready", "device_tunnel_unavailable"]

    private func failed(_ error: Error) -> String {
        let f = error as? JobFailure, code = f?.code, name = action.device?.name ?? ""
        let why: FailureCopy
        if action.device != nil, let code, Self.lost.contains(code) {
            ending = .lost(partial: !action.backsUp && state.progress.total != nil)
            changed()
            return ""
        } else if code == "phone_app_running" {
            why = FailureCopy(reason: named("save.fail.running", name), next: loc.t("save.fail.running.next"))
        } else if case .macBackup = action, code == "disk_full" || code == "save_backup" && outOfSpace {
            why = FailureCopy(reason: loc.t("save.fail.space"), next: loc.t("save.fail.space.next"))
        } else if f == nil || f?.state == .interrupted {
            why = FailureCopy(reason: LauncherCopy.note(SaveSheetState.reason(error, loc)), next: "")
        } else {
            why = FailureCopy(code: code, message: f?.errorDescription ?? "", suggestion: f?.outcome.failureDiagnostic?["suggestion"] as? String ?? "", loc: loc)
        }
        ending = .failed(why)
        changed()
        return why.reason
    }

    private var outOfSpace: Bool {
        guard let size, let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity else { return false }
        return Int64(free) < size + (1 << 20)
    }
}

/// 选位置、选文件的一整块：左边图标，中间上小下大两行，右边写按下去做什么。整块是一颗按钮
struct SaveField: View {
    let symbol: String, label: String, value: String, help: String
    var muted = false
    let action: String, id: String
    /// 文件正拖到这块上面
    var lit = false
    let press: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: LauncherTheme.Radius.control, style: .continuous)
        Button(action: press) {
            HStack(spacing: LauncherTheme.Space.medium) {
                Image(systemName: symbol).font(.system(size: LauncherTheme.IconSize.row, weight: .medium)).foregroundStyle(.secondary).frame(width: LauncherTheme.IconSize.status)
                VStack(alignment: .leading, spacing: 2) {
                    Text(label).font(LauncherTheme.TypeStyle.sheetNote).foregroundStyle(.secondary).lineLimit(1)
                    Text(value).font(LauncherTheme.TypeStyle.detailStrong).foregroundStyle(muted ? LauncherTheme.Colors.secondary : LauncherTheme.Colors.text).lineLimit(1).truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: LauncherTheme.Space.xSmall) {
                    Text(action).font(LauncherTheme.TypeStyle.captionStrong)
                    Image(systemName: "chevron.right").font(.system(size: LauncherTheme.IconSize.tiny, weight: .semibold))
                }
                .foregroundStyle(.secondary).fixedSize()
            }
            .padding(.horizontal, LauncherTheme.Space.large).frame(height: 56)
            .background(LauncherTheme.Colors.control, in: shape)
            .overlay(shape.strokeBorder(lit ? LauncherPalette.cream : LauncherTheme.Colors.border, lineWidth: 1))
            .launcherControlHover()
            .opacity(enabled ? 1 : 0.55)
        }
        .controllerButtonStyle(.launcherSteady).controllerRingRadius(LauncherTheme.Radius.control).controllerID(id)
        .help(help.isEmpty ? value : help)
        .accessibilityLabel([label, value, action].joined(separator: " "))
    }
}
