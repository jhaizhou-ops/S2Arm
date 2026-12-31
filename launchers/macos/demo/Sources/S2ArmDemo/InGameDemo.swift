// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import SwiftUI
@testable import InGameUI
@testable import NXLauncher

/// 在 Demo 窗口里直接展示游戏中的金手指 / amiibo 面板（与宿主共用同一套 InGameUI）
@MainActor final class InGameDemo {
    static let shared = InGameDemo()
    private var overlay: NSView?
    private(set) var cheatsModel: CheatsModel?
    private(set) var amiiboModel: AmiiboModel?
    private(set) var lastScan: String?

    func dismiss() {
        overlay?.removeFromSuperview()
        overlay = nil
        cheatsModel = nil
        amiiboModel = nil
    }

    private func strings(for lang: String) -> [String: String] {
        let zhHant = lang == "zh-Hant"
        let en = lang == "en"
        if en {
            return [
                "cheats.title": "Cheats", "ingame.cheats.all": "All", "ingame.cheats.on": "On",
                "ingame.cheats.toggle": "Toggle", "ingame.close": "Close", "common.cancel": "Cancel",
                "common.delete": "Delete", "ingame.amiibo.title": "amiibo", "ingame.amiibo.scan": "Scan",
                "ingame.amiibo.ready": "Ready to scan", "ingame.amiibo.start": "Start scanning in the game first",
                "ingame.amiibo.scanning": "Scanning", "ingame.amiibo.done": "Scanned",
                "ingame.amiibo.used": "Recently used", "ingame.amiibo.builtIn": "Built-in for this game",
                "ingame.amiibo.imported": "Imported", "ingame.amiibo.importMore": "Import…",
                "ingame.amiibo.clearUsed": "Clear history", "ingame.amiibo.search": "Search name or model ID",
            ]
        }
        return [
            "cheats.title": "金手指",
            "ingame.cheats.all": "全部",
            "ingame.cheats.on": zhHant ? "已開啟" : "已开启",
            "ingame.cheats.toggle": zhHant ? "切換" : "切换",
            "ingame.close": zhHant ? "關閉" : "关闭",
            "common.cancel": "取消",
            "common.delete": zhHant ? "刪除" : "删除",
            "ingame.amiibo.title": "amiibo",
            "ingame.amiibo.scan": zhHant ? "掃描" : "扫描",
            "ingame.amiibo.ready": zhHant ? "可以掃描" : "可以扫描",
            "ingame.amiibo.start": zhHant ? "請先在遊戲裡開啟掃描" : "请先在游戏里开启扫描",
            "ingame.amiibo.scanning": zhHant ? "正在掃描" : "正在扫描",
            "ingame.amiibo.done": zhHant ? "已掃描" : "已扫描",
            "ingame.amiibo.used": zhHant ? "最近用過" : "最近用过",
            "ingame.amiibo.builtIn": zhHant ? "這款遊戲可用" : "这款游戏可用",
            "ingame.amiibo.imported": zhHant ? "已匯入" : "已导入",
            "ingame.amiibo.importMore": zhHant ? "匯入…" : "导入…",
            "ingame.amiibo.clearUsed": zhHant ? "清除紀錄" : "清除记录",
            "ingame.amiibo.search": zhHant ? "搜尋名稱或型號" : "搜索名称或型号",
        ]
    }

    private func mount(_ panel: NSView, banner: NSView? = nil, in window: NSWindow) {
        dismiss()
        guard let root = window.contentView else { return }
        let host = NSView(frame: root.bounds)
        host.autoresizingMask = [.width, .height]
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor

        panel.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(panel)
        NSLayoutConstraint.activate([
            panel.centerXAnchor.constraint(equalTo: host.centerXAnchor),
            panel.centerYAnchor.constraint(equalTo: host.centerYAnchor),
            panel.widthAnchor.constraint(equalToConstant: 490),
            panel.heightAnchor.constraint(equalToConstant: 620),
        ])
        if let banner {
            banner.translatesAutoresizingMaskIntoConstraints = false
            host.addSubview(banner)
            NSLayoutConstraint.activate([
                banner.centerXAnchor.constraint(equalTo: host.centerXAnchor),
                banner.topAnchor.constraint(equalTo: host.topAnchor, constant: 24),
            ])
        }
        root.addSubview(host)
        overlay = host
    }

    func openCheats(in stage: Stage) {
        guard let window = stage.window else { return }
        let dict = strings(for: stage.language)
        let zhHant = stage.language == "zh-Hant"
        var rows: [[String: Any]] = [
            ["key": "hp", "name": zhHant ? "無限生命" : "无限生命", "hint": zhHant ? "即時生效" : "即时生效", "on": true, "state": zhHant ? "已生效" : "已生效", "tone": "good"],
            ["key": "gold", "name": zhHant ? "金幣 999999" : "金币 999999", "hint": zhHant ? "即時生效" : "即时生效", "on": false, "state": "", "tone": "plain"],
            ["key": "fps", "name": zhHant ? "60 幀率解鎖" : "60 帧率解锁", "hint": zhHant ? "重開遊戲後生效" : "重开游戏后生效", "on": false, "state": "", "tone": "plain"],
        ]
        var modelRef: CheatsModel?
        func push() {
            let active = rows.filter { $0["on"] as? Bool == true }.count
            modelRef?.apply([
                "groups": [["title": "示例冒险 · 1.2.0", "count": rows.count, "rows": rows]],
                "status": active > 0 ? (zhHant ? "已開啟 \(active) 項" : "已开启 \(active) 项") : "",
                "tone": active > 0 ? "good" : "plain",
            ])
        }
        let model = CheatsModel(text: PanelText { dict[$0] ?? $1 }) { [weak self] event in
            guard let type = event["type"] as? String else { return }
            if type == "close" { self?.dismiss(); return }
            if type == "toggle", let key = event["key"] as? String, let on = event["on"] as? Bool,
               let idx = rows.firstIndex(where: { $0["key"] as? String == key }) {
                rows[idx]["on"] = on
                let restart = key == "fps"
                rows[idx]["state"] = on ? (restart ? (zhHant ? "重開生效" : "重开生效") : "已生效") : ""
                rows[idx]["tone"] = on ? (restart ? "warning" : "good") : "plain"
                push()
            }
        }
        modelRef = model
        cheatsModel = model
        push()
        let view = NSHostingView(rootView: CheatsPanel(model: model).environment(\.colorScheme, .dark))
        mount(view, in: window)
    }

    func openAmiibo(in stage: Stage, waiting: Bool = true) {
        guard let window = stage.window else { return }
        lastScan = nil
        let dict = strings(for: stage.language)
        let zhHant = stage.language == "zh-Hant"
        // 示例目录数据（与正式预载目录解耦，分支拆分后 Demo 仍可完整演示）
        let sampleCatalog = """
        {"langs":["en","zh-Hans","zh-Hant"],"names":[["Explorer Hero","示例勇者","示例勇者"],["Star Princess","示例公主","示例公主"],["Forest Guardian","森林守护者","森林守護者"],["Sky Companion","天空伙伴","天空夥伴"]],"effects":[["Daily supply box","每日补给箱","每日補給箱"],["Special outfit","限定服装","限定服裝"],["Rare weapon","稀有武器","稀有武器"]],"tags":[["Classic","经典","經典"],["Deluxe","典藏","典藏"]],"models":[["0100000000010002",0,0],["0100000000020002",1,1],["0100000000030002",2],["0100000000040002",3]],"games":{"FIXTURE":[[[0,1],[0,1]],[[2],[2,3]]]}}
        """.data(using: .utf8)
        let folder = DemoPaths.run.appendingPathComponent("amiibo")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var modelRef: AmiiboModel?
        let model = AmiiboModel(
            text: PanelText { dict[$0] ?? $1 },
            send: { [weak self] event in
                guard let type = event["type"] as? String else { return }
                if type == "close" { self?.dismiss(); return }
                if type == "scan" {
                    let id = event["id"] as? String ?? ""
                    self?.lastScan = id
                    modelRef?.apply(["phase": "scanning"])
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(350))
                        modelRef?.apply(["phase": "done"])
                    }
                }
            },
            config: ["game": "fixture", "language": stage.language == "zh" ? "zh-Hans" : stage.language, "folder": folder.path, "used": ["0100000000010002"]],
            data: sampleCatalog
        )
        modelRef = model
        amiiboModel = model
        model.apply(["phase": waiting ? "waiting" : "idle"])

        let bannerConfig: [String: Any] = [
            "icon": LauncherIcon.amiiboScan,
            "tone": waiting ? "good" : "warning",
            "title": waiting ? (zhHant ? "遊戲正在等待 amiibo" : "游戏正在等待 amiibo") : (zhHant ? "尚未進入 amiibo 掃描畫面" : "尚未进入 amiibo 扫描画面"),
            "keys": ["⌥", "A"],
        ]
        let banner = NSHostingView(rootView: InGameBanner(config: bannerConfig))
        let view = NSHostingView(rootView: AmiiboPanel(model: model).environment(\.colorScheme, .dark))
        mount(view, banner: banner, in: window)
    }
}
