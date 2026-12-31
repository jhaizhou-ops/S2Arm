// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import NXLauncher

/// 可以放上去扫的一个：内建型号，或导入的备份
struct AmiiboTag: Equatable {
    var id = "", file = "", name = "", effects: [String] = []
    /// 用过的记录存的就是它：型号，或 file:档名
    var key: String { file.isEmpty ? id : "file:" + file }
}
struct AmiiboLine: PanelLine, Equatable {
    enum Kind: Equatable { case header, used, imported, builtIn, pasted }
    var id = "", height: CGFloat = 0, kind = Kind.header
    var title = "", count: Int? = nil, note = "", clears = false
    var tag = AmiiboTag()
}

@MainActor final class AmiiboModel: PanelModel {
    /// 游戏那边走到哪了（macos/amiibo_panel.m 每拍问一次）
    enum Phase: String { case idle, waiting, scanning, done, failed }
    enum Origin { case last, chosen, random }

    @Published private(set) var lines: [AmiiboLine] = []
    @Published private(set) var phase = Phase.idle
    @Published private(set) var selected: AmiiboTag?
    @Published private(set) var origin = Origin.last
    @Published private(set) var deleting: AmiiboTag?
    @Published private(set) var importing = false
    @Published var search = "" { didSet { if search != oldValue { rebuild(); scroller.top() } } }
    var edit: () -> Void = {}
    var window: () -> NSWindow? = { nil }

    private let catalog: AmiiboCatalog, store: AmiiboImports
    private var imports: [AmiiboImports.Item] = []
    private var used: [String] = []
    private var byKeys = false   // 确认框是用方向键走过去打开的：关掉后框回到原处
    private var before: String?   // 确认框打开前的焦点

    init(text: PanelText, send: @escaping ([String: Any]) -> Void, config: [String: Any], data: Data? = AmiiboCatalog.embedded()) {
        catalog = AmiiboCatalog(game: config["game"] as? String ?? "", language: config["language"] as? String ?? "en", data: data)
        store = AmiiboImports(folder: (config["folder"] as? String).flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) })
        super.init(text: text, send: send)
        used = config["used"] as? [String] ?? []
        imports = store.list()
        selected = used.lazy.compactMap(tag).first
        rebuild()
    }

    var locked: Bool { phase == .scanning || phase == .done }
    var choosable: Bool { phase == .waiting || phase == .failed }
    var hasBuiltIn: Bool { !catalog.models.isEmpty }
    var status: PanelStatus {
        switch phase {
        case .idle: return PanelStatus(text: text("ingame.amiibo.start", "Start scanning in the game first"), tone: .warning)
        case .waiting: return PanelStatus(text: text("ingame.amiibo.ready", "Ready to scan"), tone: .good)
        case .scanning: return PanelStatus(text: text("ingame.amiibo.scanning", "Scanning"), tone: .plain, dot: false)
        case .done: return PanelStatus(text: text("ingame.amiibo.done", "Scanned"), tone: .good)
        case .failed: return PanelStatus(text: text("ingame.amiibo.unread", "The game didn’t read it"), tone: .bad)
        }
    }

    // MARK: 清单
    private func tag(_ key: String) -> AmiiboTag? {
        if key.hasPrefix("file:") { return imports.first { "file:" + $0.file == key }.map(tag) }
        return catalog.model(key).map { AmiiboTag(id: $0.id, name: $0.name, effects: $0.effects) } ?? AmiiboTag(id: key, name: key)
    }
    /// 认不出型号的导入档只显示档名，照样能扫
    private func tag(_ item: AmiiboImports.Item) -> AmiiboTag {
        let model = catalog.model(item.id)
        return AmiiboTag(id: item.id, file: item.file, name: model?.name ?? item.file, effects: model?.effects ?? [])
    }
    private func rebuild() {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let hex = query.lowercased().hasPrefix("0x") ? String(query.dropFirst(2)) : query
        var made: [AmiiboLine] = []
        func group(_ kind: AmiiboLine.Kind, _ title: String, _ tags: [AmiiboTag], note: String = "") {
            guard !tags.isEmpty else { return }
            made.append(AmiiboLine(id: "group \(kind)", height: 22 + PanelMetrics.gap + (made.isEmpty ? 0 : PanelMetrics.group), title: title, count: tags.count, note: note, clears: kind == .used))
            for tag in tags {
                made.append(AmiiboLine(id: "\(kind) \(tag.key)", height: (tag.effects.isEmpty && kind != .pasted ? PanelMetrics.row : PanelMetrics.tallRow) + PanelMetrics.gap, kind: kind, tag: tag))
            }
        }
        func matches(_ tag: AmiiboTag) -> Bool {
            query.isEmpty || tag.name.localizedStandardContains(query) || tag.file.localizedStandardContains(query) || tag.id.hasPrefix(hex.lowercased())
        }
        if hex.count == 16, hex.allSatisfy(\.isHexDigit) {
            let id = hex.lowercased()
            group(.pasted, text("ingame.amiibo.model", "Model ID"), [AmiiboTag(id: id, name: catalog.model(id)?.name ?? id)])
        } else {
            if query.isEmpty { group(.used, text("ingame.amiibo.used", "Used"), Array(used.compactMap(tag).prefix(5))) }
            group(.imported, text("ingame.amiibo.imported", "Imported"), imports.map(tag).filter(matches))
            group(.builtIn, text("ingame.amiibo.builtIn", "Built in"), catalog.models.map { AmiiboTag(id: $0.id, name: $0.name, effects: $0.effects) }.filter(matches),
                  note: catalog.known ? "" : text("ingame.amiibo.noData", "No effect data for this game"))
        }
        if made != lines { lines = made }
    }
    func deletable(_ line: AmiiboLine) -> Bool { line.kind == .imported && line.tag != selected }

    // MARK: 操作
    override func apply(_ state: [String: Any]) {
        if let next = (state["phase"] as? String).flatMap(Phase.init), next != phase { phase = next }
        if let used = state["used"] as? [String], used != self.used { self.used = used; rebuild() }
    }
    func choose(_ tag: AmiiboTag) { guard choosable else { return }; selected = tag; origin = .chosen }
    /// 不连着选到同一个；只选，不扫
    func random() {
        guard !locked, let pick = catalog.models.filter({ $0.id != selected?.id || selected?.file != "" }).randomElement() else { return }
        selected = AmiiboTag(id: pick.id, name: pick.name, effects: pick.effects); origin = .random
    }
    override func scan() {
        guard choosable, deleting == nil, let selected else { return }
        toast = nil; origin = .last
        send(["type": "scan", "key": selected.key, "id": selected.id, "file": selected.file, "name": selected.name])
    }
    func clearUsed() { focus = nil; send(["type": "clear"]) }
    func importFiles() {
        guard !locked, !importing, let window = window() else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true; panel.canChooseDirectories = true
        panel.allowedContentTypes = [UTType(filenameExtension: "bin") ?? .data]
        panel.message = text("ingame.amiibo.pick", "Choose .bin backups or a folder. You can pick more than one")
        panel.beginSheetModal(for: window) { [weak self] answer in
            MainActor.assumeIsolated { if answer == .OK { self?.add(panel.urls) } }
        }
    }
    /// 文件夹可能很大，在后台找和复制。至少转半秒：一闪就过看不出做了什么
    func add(_ picked: [URL]) {
        guard !importing else { return }
        toast = nil; importing = true
        let store = store, started = Date()
        DispatchQueue.global(qos: .userInitiated).async {
            var result = AmiiboImported()
            for source in picked {
                let folder = (try? source.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
                let files = folder ? AmiiboImports.backups(in: source) : [source]
                if folder, files.isEmpty { result.failed.append((source.lastPathComponent, .empty)) }
                for file in files {
                    do {
                        if let made = try store.add(file) { if made.new { result.added.append(made.file) } else { result.same += 1 } }
                        else { result.failed.append((file.lastPathComponent, .notBackup)) }
                    } catch { result.failed.append((file.lastPathComponent, .other(error.localizedDescription))) }
                }
            }
            let done = result
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, 0.5 - Date().timeIntervalSince(started))) { [weak self] in
                guard let self else { return }
                self.importing = false; self.imports = store.list(); self.rebuild(); self.toast = self.report(done)
                if let first = self.lines.first(where: { $0.kind == .imported && done.added.contains($0.tag.file) }) { self.reveal(first.id, in: self.lines) }
            }
        }
    }
    func report(_ result: AmiiboImported) -> PanelToast? {
        let added = result.added.count
        guard let (name, why) = result.failed.first else {
            if added > 0 { return PanelToast(title: text("ingame.amiibo.importedCount", "Backups imported: %@", String(added)), tone: .good) }
            return result.same == 0 ? nil : PanelToast(title: text("ingame.amiibo.already", "Already imported"), detail: text("ingame.amiibo.already.detail", "They’re in the list and won’t be added twice"), tone: .plain)
        }
        guard added > 0 else {
            let detail: String
            switch why {
            case .notBackup: detail = text("ingame.amiibo.badFile", "This isn’t a complete amiibo backup. Try another file")
            case .empty: detail = text("ingame.amiibo.emptyFolder", "No amiibo backups in this folder. Try another one")
            case .other(let error): detail = error
            }
            return PanelToast(title: text("ingame.amiibo.notImported", "Couldn’t import %@", name), detail: detail)
        }
        let title = text("ingame.amiibo.importedSome", "Backups imported: %1$@, failed: %2$@")
            .replacingOccurrences(of: "%1$@", with: String(added)).replacingOccurrences(of: "%2$@", with: String(result.failed.count))
        let detail: String
        switch why {
        case .notBackup: detail = text("ingame.amiibo.badFile.name", "%@ isn’t a complete amiibo backup", name)
        case .empty: detail = text("ingame.amiibo.emptyFolder.name", "%@ has no amiibo backups", name)
        case .other(let error): detail = error
        }
        return PanelToast(title: title, detail: detail, tone: .warning)
    }
    func ask(_ line: AmiiboLine) { guard deletable(line), !locked else { return }; before = "row " + line.id; byKeys = navigating; deleting = line.tag; focus = nil; navigating = false }
    func answer(delete: Bool) {
        guard let tag = deleting else { return }
        deleting = nil; focus = before; navigating = byKeys
        guard delete else { return }
        do { try store.remove(tag.file) } catch { toast = PanelToast(title: text("ingame.amiibo.notDeleted", "Couldn’t delete %@", tag.name), detail: error.localizedDescription) }
        imports = store.list(); rebuild()
        focus = nil
    }

    // MARK: 导航
    override var stops: [[String]] {
        if deleting != nil { return [["cancel", "delete"]] }
        if locked { return [["close"]] }
        let top = (hasBuiltIn ? ["random"] : []) + (choosable && selected != nil ? ["scan"] : [])
        var rows = (top.isEmpty ? [] : [top]) + [
                    search.isEmpty ? ["search", "import", "info"] : ["search", "clear search", "import", "info"]]
        for line in lines {
            if line.kind == .header { if line.clears { rows.append(["clear used"]) }; continue }
            let row = (choosable ? ["row " + line.id] : []) + (deletable(line) ? ["delete " + line.id] : [])
            if !row.isEmpty { rows.append(row) }
        }
        return rows + [["close"]]
    }
    /// 第一次按方向键先停在哪：选好了停在扫描，还没选停在清单第一个，不停在随机上
    override var initial: String? {
        if deleting != nil || locked { return super.initial }
        if choosable, selected != nil { return "scan" }
        return stops.joined().first { $0.hasPrefix("row ") } ?? "search"
    }
    override func entry(_ row: [String]) -> String? { row.contains("scan") ? "scan" : row.first }
    /// 扫描中只剩关闭能按，清单变淡时不留着框
    override func focused(_ id: String) -> Bool { locked ? navigating && id == "close" : super.focused(id) }
    override func press(_ id: String) {
        switch id {
        case "close": close()
        case "random": random()
        case "scan": scan()
        case "search": edit()
        case "clear search": search = ""; focus = "search"
        case "clear used": clearUsed()
        case "import": importFiles()
        case "cancel": answer(delete: false)
        case "delete": answer(delete: true)
        default:
            if let line = lines.first(where: { "row " + $0.id == id }) { choose(line.tag) }
            else if let line = lines.first(where: { "delete " + $0.id == id }) { ask(line) }
        }
    }
    override func back() { if deleting != nil { answer(delete: false) } else { close() } }
    override func reveal(_ id: String) {
        if id == "clear used" { scroller.top(); return }
        for prefix in ["row ", "delete "] where id.hasPrefix(prefix) { reveal(String(id.dropFirst(prefix.count)), in: lines) }
    }
    /// 一直是这三个，不跟着停在哪里变；换手柄只换图标
    var hints: [(String, String)] {
        [("a", text("ingame.amiibo.choose", "Choose")), ("x", text("ingame.amiibo.scan", "Scan")), ("b", text("ingame.close", "Close"))]
    }
}

/// 一次导入的结果
struct AmiiboImported {
    enum Reason { case notBackup, empty, other(String) }
    var added: [String] = [], same = 0, failed: [(String, Reason)] = []
}

struct AmiiboPanel: View {
    @ObservedObject var model: AmiiboModel
    var body: some View {
        let t = model.text
        PanelFrame(model: model, title: t("ingame.amiibo.title", "Scan amiibo"), status: model.status, busy: model.phase == .scanning, tipTop: 127, dimmed: model.deleting != nil, hints: model.hints) {
            VStack(spacing: LauncherTheme.Space.medium) { card; tools }.padding(.horizontal, PanelMetrics.inset)
            list.disabled(model.locked).opacity(model.locked ? 0.45 : 1)
        } extra: { EmptyView() }
        .overlay { if let tag = model.deleting { confirm(tag) } }
    }

    private var card: some View {
        let t = model.text
        return HStack(spacing: LauncherTheme.Space.small) {
            VStack(alignment: .leading, spacing: 4) {
                if let tag = model.selected {
                    Text(model.origin == .last ? t("ingame.amiibo.last", "Last used") : model.origin == .random ? t("ingame.amiibo.picked", "Random pick") : t("ingame.amiibo.chosen", "Selected"))
                        .font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.secondary)
                    Text(tag.name).font(LauncherTheme.TypeStyle.section).foregroundStyle(LauncherTheme.Colors.text).truncationMode(.tail).help(tag.name)
                } else { Text(t("ingame.amiibo.none", "Choose an amiibo")).font(LauncherTheme.TypeStyle.section).foregroundStyle(LauncherTheme.Colors.secondary) }
            }
            .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            PanelTipped(content: LauncherTipContent(points: [t("ingame.amiibo.randomTip", "Pick one at random")]), plain: true) {
                Button(action: model.random) { Image(systemName: LauncherIcon.amiiboRandom) }
                    .controllerButtonStyle(LauncherIconButtonStyle(size: 36, cornerRadius: LauncherTheme.Radius.control)).disabled(model.locked || !model.hasBuiltIn)
                    .launcherFocusRing(model.focused("random"), radius: LauncherTheme.Radius.control)
                    .accessibilityLabel(t("ingame.amiibo.randomTip", "Pick one at random"))
            }
            Button(action: model.scan) { Label(t("ingame.amiibo.scan", "Scan"), systemImage: LauncherIcon.amiiboScan) }
                .controllerButtonStyle(LauncherPrimaryButtonStyle()).disabled(!model.choosable || model.selected == nil).fixedSize()
                .launcherFocusRing(model.focused("scan"), radius: LauncherTheme.Metrics.controlRadius, outset: LauncherTheme.Focus.creamOutset)
                .accessibilityIdentifier("ingame.amiibo.scan")
        }
        .padding(.leading, LauncherTheme.Space.large).padding(.trailing, LauncherTheme.Space.medium).frame(height: 67)
        .launcherPanel(radius: LauncherTheme.Metrics.cardRadius)
    }

    private var tools: some View {
        let t = model.text
        return HStack(spacing: LauncherTheme.Space.medium) {
            LauncherSearchField(t("ingame.amiibo.search", "Search names, or paste a model ID"), text: $model.search, clearTitle: t("ingame.amiibo.clear", "Clear"))
                .launcherFocusRing(model.focused("search") || model.focused("clear search"), radius: LauncherTheme.Metrics.controlRadius)
                .accessibilityIdentifier("ingame.amiibo.search")
            Button(action: model.importFiles) {
                ZStack {   // 两种字都占着宽度，换的时候搜索框不挪
                    Label(t("ingame.amiibo.importMore", "Import…"), systemImage: LauncherIcon.importFile).opacity(model.importing ? 0 : 1).accessibilityHidden(model.importing)
                    HStack(spacing: LauncherTheme.Space.small) {
                        if model.importing { LauncherSpinner() } else { Color.clear.frame(width: 16, height: 16) }
                        Text(t("ingame.amiibo.importing", "Importing")).launcherProcessing(model.importing, idle: LauncherTheme.Colors.text)
                    }
                    .opacity(model.importing ? 1 : 0).accessibilityHidden(!model.importing)
                }
            }
                .controllerButtonStyle(LauncherSecondaryButtonStyle()).fixedSize()
                .launcherFocusRing(model.focused("import"), radius: LauncherTheme.Metrics.controlRadius)
            PanelInfo(model: model, content: LauncherTipContent(name: t("ingame.amiibo.info", "Import amiibo backups"), points: [
                t("ingame.amiibo.info.files", "Choose .bin files or a folder, one or several at a time"),
                t("ingame.amiibo.info.source", "A backup is what was read from a physical amiibo"),
                t("ingame.amiibo.info.copy", "A copy is kept; the original file isn’t changed")]), id: "ingame.amiibo.info", below: true)
        }
        .disabled(model.locked).opacity(model.locked ? 0.45 : 1)
    }

    @ViewBuilder private var list: some View {
        let t = model.text
        if model.lines.isEmpty {
            let searching = !model.search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            PanelEmpty(
                symbol: searching ? LauncherIcon.search : LauncherIcon.emptyList,
                title: searching ? t("ingame.amiibo.noMatch", "No matching amiibo") : t("ingame.amiibo.empty", "No amiibo yet"),
                detail: searching ? t("ingame.amiibo.noMatch.detail", "Try another name, or import your own .bin backup") : t("ingame.amiibo.empty.detail", "Import a .bin backup, or paste a model ID in search")
            )
        } else {
            PanelList(lines: model.lines, scroller: model.scroller) { AmiiboRow(model: model, line: $0) }.padding(.top, LauncherTheme.Space.medium)
        }
    }

    private func confirm(_ tag: AmiiboTag) -> some View {
        let t = model.text, shape = RoundedRectangle(cornerRadius: PanelMetrics.radius, style: .continuous)
        return ZStack {
            UnevenRoundedRectangle(topLeadingRadius: PanelMetrics.radius, topTrailingRadius: PanelMetrics.radius, style: .continuous)
                .fill(.black.opacity(0.5)).contentShape(Rectangle())
            VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) {
                Text(t("ingame.amiibo.delete", "Delete the backup of %@?", tag.name)).font(LauncherTheme.TypeStyle.card).foregroundStyle(LauncherTheme.Colors.text).lineLimit(4)
                Text(t("ingame.amiibo.delete.detail", "This can’t be undone, and it won’t go to the Trash\nThe file you imported from isn’t affected"))
                    .font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherTheme.Colors.secondary)
                Spacer(minLength: LauncherTheme.Space.small)
                HStack(spacing: LauncherTheme.Space.small) {
                    Spacer()
                    Button { model.answer(delete: false) } label: { Label(t("common.cancel", "Cancel"), systemImage: LauncherIcon.close) }
                        .controllerButtonStyle(LauncherSecondaryButtonStyle()).launcherFocusRing(model.focused("cancel"), radius: LauncherTheme.Metrics.controlRadius)
                    Button { model.answer(delete: true) } label: { Label(t("common.delete", "Delete"), systemImage: LauncherIcon.delete) }
                        .controllerButtonStyle(LauncherSecondaryButtonStyle(accent: LauncherPalette.danger))
                        .launcherFocusRing(model.focused("delete"), radius: LauncherTheme.Metrics.controlRadius, tint: LauncherPalette.danger)
                }
            }
            .padding(LauncherTheme.Space.large + 4).frame(width: 370).frame(minHeight: 170).fixedSize(horizontal: false, vertical: true)
            .background { shape.fill(LauncherPalette.floating.opacity(0.55)) }
            .launcherFloatingSurface(radius: PanelMetrics.radius).overlay { shape.strokeBorder(LauncherTheme.Colors.border) }
            .shadow(color: .black.opacity(0.4), radius: 20, y: 8)
            .accessibilityAddTraits(.isModal)
        }
        .padding(.bottom, PanelMetrics.footer)   // 底栏自己压暗，A / B 还看得到
    }
}

private struct AmiiboRow: View {
    @ObservedObject var model: AmiiboModel
    let line: AmiiboLine
    @State private var hovered = false
    @State private var cutName = false
    @State private var cutEffects = false
    var body: some View {
        if line.kind == .header {
            PanelGroupTitle(title: line.title, count: line.count, note: line.note) {
                if line.clears {
                    PanelTipped(content: LauncherTipContent(points: [model.text("ingame.amiibo.clearUsed", "Clear history")]), plain: true) {
                        PanelGlyphButton(symbol: LauncherIcon.delete, label: model.text("ingame.amiibo.clearUsed", "Clear history"), focused: model.focused("clear used"), action: model.clearUsed)
                    }
                }
            }
            .frame(height: line.height - PanelMetrics.gap, alignment: .bottom).padding(.bottom, PanelMetrics.gap)
        } else { row }
    }
    private var row: some View {
        let nav = model.focused("row " + line.id), onDelete = model.focused("delete " + line.id), usable = model.choosable
        let over = hovered && usable && !model.navigating, lit = over || nav, tag = line.tag, t = model.text
        let detail = line.kind != .pasted ? tag.effects.joined(separator: " · ") : tag.name == tag.id ? tag.id : tag.name + " · " + tag.id
        return HStack(spacing: LauncherTheme.Space.small) {
            VStack(alignment: .leading, spacing: 3) {
                PanelLineText(text: line.kind == .pasted ? t("ingame.amiibo.useModel", "Use this model") : tag.name, font: LauncherTheme.TypeStyle.body, color: usable ? LauncherTheme.Colors.text : LauncherTheme.Colors.disabled, measure: lit, cut: $cutName)
                if !detail.isEmpty {
                    PanelLineText(text: detail, font: LauncherTheme.TypeStyle.caption,
                                  color: usable ? LauncherTheme.Colors.secondary : LauncherTheme.Colors.disabled, measure: lit, cut: $cutEffects)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if model.selected == tag {
                Image(systemName: LauncherIcon.done).font(.system(size: LauncherTheme.IconSize.button, weight: .medium)).foregroundStyle(LauncherTheme.Colors.text).frame(width: 28)
                    .accessibilityLabel(t("ingame.amiibo.chosen", "Selected"))
            } else if line.kind == .imported {
                PanelGlyphButton(symbol: LauncherIcon.delete, label: t("common.delete", "Delete"), focused: onDelete, tint: LauncherPalette.danger) { model.ask(line) }
            }
        }
        .padding(.horizontal, LauncherTheme.Metrics.rowInset).frame(height: line.height - PanelMetrics.gap)
        .launcherHighlight(hovered: over, focused: nav)
        .contentShape(Rectangle())
        .onTapGesture { model.choose(tag) }
        .launcherControlCursor(usable).onHover { hovered = $0 }
        .panelTip(lit && (cutName || cutEffects), LauncherTipContent(name: tag.name, points: tag.effects))
        .accessibilityElement(children: .contain).accessibilityIdentifier("ingame.amiibo." + line.id)
    }
}
