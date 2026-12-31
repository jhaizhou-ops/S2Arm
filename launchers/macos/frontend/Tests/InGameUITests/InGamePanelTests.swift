// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import SwiftUI
import TestPixels
import XCTest
@testable import InGameUI
@testable import NXLauncher

/// 游戏中面板：导航、说明、共用样式。画面用启动器共用元件，这里测面板自己的规则
@MainActor final class InGamePanelTests: XCTestCase {
    private static let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources").standardizedFileURL
    private var sent: [[String: Any]] = []
    private var folder: URL!
    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func cheats() -> CheatsModel {
        let model = CheatsModel(text: PanelText { $1 }) { self.sent.append($0) }
        model.apply(["groups": [["title": "a.txt", "rows": [["key": "one", "name": "One", "on": false], ["key": "two", "name": "Two", "on": true]]]]])
        return model
    }
    private func amiibo(_ phase: String = "waiting") throws -> AmiiboModel {
        let raw = try Data(contentsOf: Self.sources.appendingPathComponent("InGameUI/amiibo.json"))
        let fallback = Data(#"{"langs":["en"],"names":[["Alpha"],["Beta"]],"effects":[["Item"]],"tags":[],"models":[["0100000000010002",0],["0100000000020002",1]],"games":{}}"#.utf8)
        let data = AmiiboCatalog(game: "", language: "en", data: raw).models.isEmpty ? fallback : raw
        let model = AmiiboModel(text: PanelText { $1 }, send: { self.sent.append($0) }, config: ["game": "", "folder": folder.path], data: data)
        model.apply(["phase": phase])
        return model
    }
    private func go(_ model: PanelModel, to id: String) { model.navigating = true; model.focus = id }

    // ⓘ：导航停上去不开；确认开、再确认收；移开、动鼠标都收
    func testInfoOpensOnlyOnConfirm() throws {
        for model in [cheats(), try amiibo()] as [PanelModel] {
            go(model, to: "info"); XCTAssertFalse(model.tipOpen)
            model.input(.accept); XCTAssertTrue(model.tipOpen)
            model.input(.accept); XCTAssertFalse(model.tipOpen)
            model.input(.accept); model.input(.up); XCTAssertNotEqual(model.focus, "info"); XCTAssertFalse(model.tipOpen)
            go(model, to: "info"); XCTAssertFalse(model.tipOpen, "走回来也不自动开")
            model.input(.accept); model.navigating = false; XCTAssertFalse(model.tipOpen)
        }
        XCTAssertTrue(sent.isEmpty, "说明只在面板里，不惊动游戏")
    }
    // 底部的按键提示从打开到关闭都一样，不会走到别处就少一个；换手柄只换图标
    func testHintsNeverChange() throws {
        try backup(1).write(to: folder.appendingPathComponent("mine.bin"))
        let cheats = cheats(), amiibo = try amiibo()
        func check() {
            XCTAssertEqual(cheats.hints.map { $0.0 + $0.1 }, ["aToggle", "bClose"])
            XCTAssertEqual(amiibo.hints.map { $0.0 + $0.1 }, ["aChoose", "xScan", "bClose"])
        }
        check()
        for id in ["one", "info", "close"] { go(cheats, to: id); check() }
        for id in ["search", "import", "info", "close"] { go(amiibo, to: id); check() }
        let line = try XCTUnwrap(amiibo.lines.first { $0.kind == .imported })
        go(amiibo, to: "delete " + line.id); check(); amiibo.input(.accept); check(); amiibo.input(.back)
        for phase in ["waiting", "scanning", "failed", "ready"] { amiibo.apply(["phase": phase]); check() }
        cheats.common(["glyphs": ["a": "xmark.circle", "b": "circle.circle"]]); check()
    }
    // 清单自己滚动也会报「鼠标在上面」：鼠标没挪就不收导航框
    func testRestingPointerKeepsNavigation() {
        let model = cheats()
        model.input(.down); model.input(.down); model.pointed()
        XCTAssertTrue(model.focused("two"))
    }
    func testCheatToggle() {
        let model = cheats()
        go(model, to: "two"); model.input(.accept)
        XCTAssertEqual(sent.first?["key"] as? String, "two"); XCTAssertEqual(sent.first?["on"] as? Bool, false)
    }
    // 打开时什么都不选，接着手柄也一样；按了方向键才出现导航框
    func testNothingSelectedUntilMoved() throws {
        for model in [cheats(), try amiibo()] as [PanelModel] {
            model.common(["glyphs": ["a": "a.circle"]])
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            XCTAssertNil(model.focus); XCTAssertFalse(model.navigating)
            model.input(.down); XCTAssertNotNil(model.focus); XCTAssertTrue(model.navigating)
        }
        let model = cheats()
        model.input(.accept); XCTAssertTrue(sent.isEmpty, "没有框时按确认只是把框叫出来")
    }
    // 打开后按第一下方向键：没选过停在清单第一个，选好了停在扫描；都不落在随机上
    func testFirstStop() throws {
        let model = try amiibo(), line = try XCTUnwrap(model.lines.first { $0.kind != .header })
        model.input(.down); XCTAssertEqual(model.focus, "row " + line.id); XCTAssertNil(model.selected)
        let chosen = try amiibo(); chosen.choose(line.tag)
        chosen.input(.down); XCTAssertEqual(chosen.focus, "scan")
        let idle = try amiibo("idle"); idle.input(.down); XCTAssertEqual(idle.focus, "search")
    }
    func testEmptyCatalogStillAllowsPastedModel() throws {
        let empty = Data(#"{"langs":["en"],"names":[],"effects":[],"tags":[],"models":[],"games":{}}"#.utf8)
        let model = AmiiboModel(text: PanelText { $1 }, send: { self.sent.append($0) }, config: ["folder": folder.path], data: empty)
        model.apply(["phase": "waiting"])
        XCTAssertFalse(model.hasBuiltIn)
        XCTAssertTrue(model.lines.isEmpty)
        XCTAssertFalse(model.stops.joined().contains("random"))
        model.input(.down)
        XCTAssertEqual(model.focus, "search")
        model.random()
        XCTAssertNil(model.selected)
        model.search = "0x0100000000010002"
        let line = try XCTUnwrap(model.lines.first { $0.kind == .pasted })
        model.choose(line.tag)
        XCTAssertTrue(model.stops.joined().contains("scan"))
        XCTAssertFalse(model.stops.joined().contains("random"))
        model.scan()
        XCTAssertEqual(sent.first?["id"] as? String, "0100000000010002")
    }

    // 点一列、按确认都只是选；扫描键才送出去。扫描中只剩关闭
    func testChoosingNeverScans() throws {
        let model = try amiibo(), line = try XCTUnwrap(model.lines.first { $0.kind == .builtIn })
        go(model, to: "row " + line.id); model.input(.accept)
        XCTAssertEqual(model.selected, line.tag); XCTAssertTrue(sent.isEmpty)
        model.input(.scan)
        XCTAssertEqual(sent.first?["type"] as? String, "scan"); XCTAssertEqual(sent.first?["id"] as? String, line.tag.id)
        model.apply(["phase": "scanning"])
        XCTAssertEqual(model.stops, [["close"]])
    }
    func testDeleteStartsOnCancelAndSelectedStays() throws {
        try backup(1).write(to: folder.appendingPathComponent("mine.bin"))
        let model = try amiibo(), line = try XCTUnwrap(model.lines.first { $0.kind == .imported })
        go(model, to: "delete " + line.id); model.input(.accept)
        XCTAssertNil(model.focus, "确认框打开时没有框"); model.input(.accept)
        XCTAssertEqual(model.focus, "cancel", "按确认只让框出现，停在取消"); model.input(.accept)
        XCTAssertTrue(model.focused("row " + line.id), "关掉后框回到原处")
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("mine.bin").path))
        model.choose(line.tag); XCTAssertFalse(model.deletable(line), "选中的不能删")
    }
    private func backup(_ n: UInt8, count: Int = 540) -> Data { var data = Data(count: count); data[0x54] = n; return data }

    // 导入：中间按钮是导入中，结束后按结果说一声；成功的自己收，没成功的留着
    func testImportReportsEveryOutcome() async throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: source.appendingPathComponent("empty"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: source) }
        func file(_ name: String, _ data: Data) throws -> URL { let url = source.appendingPathComponent(name); try data.write(to: url); return url }
        let good = try file("a.bin", backup(1)), other = try file("b.bin", backup(2)), bad = try file("bad.bin", Data(count: 9))
        let model = try amiibo()
        func run(_ files: [URL]) async throws -> PanelToast? {
            model.add(files); XCTAssertTrue(model.importing); XCTAssertNil(model.toast)
            for _ in 0..<200 where model.importing { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertFalse(model.importing); return model.toast
        }
        var toast = try await run([good]); XCTAssertEqual(toast, PanelToast(title: "Backups imported: 1", tone: .good))
        XCTAssertEqual(model.lines.filter { $0.kind == .imported }.count, 1)
        try await Task.sleep(for: .milliseconds(3500)); XCTAssertNil(model.toast, "成功的自己收")
        toast = try await run([good]); XCTAssertEqual(toast?.title, "Already imported"); XCTAssertEqual(toast?.tone, .plain)
        toast = try await run([other, bad]); XCTAssertEqual(toast, PanelToast(title: "Backups imported: 1, failed: 1", detail: "bad.bin isn’t a complete amiibo backup", tone: .warning))
        toast = try await run([bad]); XCTAssertEqual(toast?.title, "Couldn’t import bad.bin"); XCTAssertEqual(toast?.tone, .bad)
        toast = try await run([source.appendingPathComponent("empty")]); XCTAssertEqual(toast?.tone, .bad)
        try await Task.sleep(for: .milliseconds(3500)); XCTAssertNotNil(model.toast, "没成功的留着")
    }
    // 金手指分页：已开启只列开着的；在那一页关掉先留在原位，换分页才拿掉
    func testCheatTabs() {
        func state(_ one: Bool, _ two: Bool) -> [String: Any] {
            ["groups": [["title": "a.txt", "count": 1, "rows": [["key": "one", "name": "One", "on": one]]], ["title": "b.txt", "count": 1, "rows": [["key": "two", "name": "Two", "on": two]]]]]
        }
        let model = cheats(); model.apply(state(false, true))
        XCTAssertEqual(model.count(.all), 2); XCTAssertEqual(model.count(.on), 1)
        model.input(.down); XCTAssertEqual(model.focus, "one", "第一下停在清单，不停在分页")
        model.input(.up); XCTAssertEqual(model.focus, "tab all"); model.input(.right); model.input(.accept)
        XCTAssertEqual(model.tab, .on); XCTAssertEqual(model.lines.map(\.id), ["group 2", "two"])
        model.apply(state(false, false)); XCTAssertEqual(model.lines.map(\.id), ["group 2", "two"], "关掉先留着"); XCTAssertEqual(model.count(.on), 0)
        model.choose(.all); XCTAssertEqual(model.lines.count, 4)
        model.choose(.on); XCTAssertTrue(model.lines.isEmpty)
        model.navigating = false; model.focus = nil; model.input(.down); XCTAssertEqual(model.focus, "tab on", "没有开启的，停在分页")
    }

    // 导入文件夹：连子文件夹；大小不对的略过；一样的内容不放两份；同名不同内容加编号
    func testFolderImport() throws {
        let source = folder.appendingPathComponent("source"), store = AmiiboImports(folder: folder.appendingPathComponent("store"))
        try FileManager.default.createDirectory(at: source.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try backup(1).write(to: source.appendingPathComponent("a.bin")); try backup(2).write(to: source.appendingPathComponent("sub/a.BIN"))
        try backup(1).write(to: source.appendingPathComponent("sub/same.bin")); try backup(3, count: 9999).write(to: source.appendingPathComponent("rom.bin"))
        let found = AmiiboImports.backups(in: source)
        XCTAssertEqual(found.count, 3)
        for _ in 0..<2 { for file in found { XCTAssertNotNil(try store.add(file)) } }
        XCTAssertEqual(store.list().map(\.file).sorted(), ["a 2.bin", "a.bin"])
        XCTAssertNil(try store.add(source.appendingPathComponent("rom.bin")))
    }

    // 滑过只有底色，导航只有框（中间不变色）
    func testHighlightLooks() throws {
        func center(hovered: Bool, focused: Bool) throws -> CGFloat {
            let view = NSHostingView(rootView: Color.clear.frame(width: 80, height: 40).launcherHighlight(hovered: hovered, focused: focused))
            view.frame = NSRect(x: 0, y: 0, width: 80, height: 40); view.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(TestPixels.render(view, scale: 1))
            let px = try XCTUnwrap(TestPixels(rep))
            return try XCTUnwrap(px[40, 20]).alphaComponent
        }
        XCTAssertGreaterThan(try center(hovered: true, focused: false), 0.05)
        XCTAssertEqual(try center(hovered: false, focused: true), 0, accuracy: 0.01)
        XCTAssertEqual(try center(hovered: true, focused: true), 0, accuracy: 0.01)
        XCTAssertEqual(try center(hovered: false, focused: false), 0, accuracy: 0.01)
    }

    // 面板不写特例：按钮一律走共用的 controllerButtonStyle（游标、置灰的禁止符号都在里面），底色和框走 launcherHighlight / launcherFocusRing，ⓘ 只有一份
    func testPanelsUseSharedControls() throws {
        func files(_ folder: String) throws -> [(String, String)] {
            try FileManager.default.contentsOfDirectory(at: Self.sources.appendingPathComponent(folder), includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "swift" }.map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8)) }
        }
        func count(_ word: String, _ text: String) -> Int { text.components(separatedBy: word).count - 1 }
        for (name, text) in try files("InGameUI") {
            for word in [".buttonStyle(", "Colors.hover", "LauncherFocusRing(", "info.circle", "NSCursor", ".pointerStyle("] {
                XCTAssertFalse(text.contains(word), "\(name) 自己写了 \(word)，改用共用元件")
            }
            XCTAssertEqual(count(" Button(", text) + count(" Button {", text), count(".controllerButtonStyle(", text), "\(name) 有按钮没走 controllerButtonStyle")
        }
        for (name, text) in try files("NX2Apple") { XCTAssertFalse(text.contains("Image(systemName: \"info.circle\")"), "\(name) 自己画了 ⓘ，改用 LauncherInfoGlyph") }
    }
}
