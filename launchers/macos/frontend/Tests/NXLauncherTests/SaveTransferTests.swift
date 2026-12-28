// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import XCTest
import S2ArmAppleAdapter
@testable import NX2AppleUI

@MainActor final class SaveTransferTests: XCTestCase {
    private var folder: URL!
    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("save-transfer-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    /// 自动取的文件名：斜线换掉、同名加编号，从不指到已有的文件；很长的名字也写得进去
    func testBackupFileNameNeverHitsAnExistingFile() throws {
        let at = Date()
        let first = SaveBackupPlace.file(game: "示例/冒险: 二", in: folder, at: at)
        XCTAssertFalse(first.lastPathComponent.contains(":")); XCTAssertEqual(first.deletingLastPathComponent().path, folder.path)
        try Data("1".utf8).write(to: first)
        let second = SaveBackupPlace.file(game: "示例/冒险: 二", in: folder, at: at)
        XCTAssertNotEqual(second, first); XCTAssertTrue(second.lastPathComponent.hasSuffix(" 2.s2asave"))
        let long = SaveBackupPlace.file(game: String(repeating: "长", count: 300), in: folder, at: at)
        XCTAssertNoThrow(try Data("1".utf8).write(to: long)); XCTAssertEqual(long.pathExtension, "s2asave")
    }

    /// 游戏库里面不收；名字只是开头一样的隔壁文件夹可以
    func testFolderInsideLibraryIsRecognized() throws {
        let library = folder.appendingPathComponent("Games"), beside = folder.appendingPathComponent("Games backup")
        for url in [library.appendingPathComponent("a"), beside] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        XCTAssertTrue(SaveBackupPlace.inside(library, [library.path]))
        XCTAssertTrue(SaveBackupPlace.inside(library.appendingPathComponent("a"), ["", library.path]))
        XCTAssertFalse(SaveBackupPlace.inside(beside, [library.path])); XCTAssertFalse(SaveBackupPlace.inside(beside, [""]))
    }

    /// 恢复到设备：等解锁时还没动存档，能停；一开始写就不能停。Mac 恢复从头到尾不能停
    func testRestoreCannotStopOnceWriting() async throws {
        func event(_ fields: [String: Any]) -> EngineEvent { EngineEvent(ev: "progress", t: 0, code: nil, severity: .info, fields: fields) }
        let state = SaveSheetState()
        var stopped = false
        let (gate, open) = AsyncStream<Void>.makeStream()
        var sink: EventSink?
        state.run(.phoneRestore, failed: { _ in "" }, stopped: { stopped = true }) { events in
            sink = events
            for await _ in gate { return }
            try Task.checkCancellation()
        }
        while sink == nil { await Task.yield() }
        func settle() async throws { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(state.writing)   // 还不知道做到哪：先当作不能停
        sink?.emit(event(["waiting": ["reason": "unlock", "seconds": 120]])); try await settle()
        XCTAssertEqual(state.wait?.reason, .unlock); XCTAssertFalse(state.writing)
        sink?.emit(event(["waiting": [String: Any]()])); sink?.emit(event(["done": 1, "total": 3])); try await settle()
        XCTAssertTrue(state.writing); state.stop(); XCTAssertFalse(state.stopping)
        sink?.emit(event(["waiting": ["reason": "reconnect", "seconds": 120]])); try await settle()
        XCTAssertTrue(state.writing); state.stop(); XCTAssertFalse(state.stopping)   // 写到一半断线：也不给停
        open.yield(); try await settle()
        XCTAssertFalse(state.busy); XCTAssertFalse(stopped)
    }

    /// 停止备份：作业取消，不算失败
    func testStopBackupIsNotAFailure() async throws {
        let state = SaveSheetState()
        var stopped = false
        state.run(.backup, failed: { _ in "x" }, stopped: { stopped = true }) { _ in try await Task.sleep(for: .seconds(30)) }
        state.stop(); XCTAssertTrue(state.stopping)
        for _ in 0..<100 where state.busy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(stopped); XCTAssertNil(state.failure); XCTAssertFalse(state.stopping)
    }

    /// 每台一行：装着的、连着的、留着备份的；没连线的认得出；名字读不到用备份时记下的
    func testDevicesListed() async throws {
        let model = try SettingsFixture().model
        func phone(_ id: String, _ name: String, _ online: String?, _ games: [PhoneOverview.Game] = []) -> PhoneOverview.Phone {
            .init(device: id, name: name, installed: true, shellCurrent: true, bundleId: "a", signedAt: nil, free: true, expiresAtEstimate: nil, online: .some(online), lastSeen: nil, signMode: .appleId, games: games)
        }
        model.phoneOverview = PhoneOverview(phones: [phone("A", "甲", "usb", [.init(gameId: "FIXTURE", state: .latest, reasons: [], dataOnComputer: true)]), phone("B", "乙", "wifi"), phone("C", "丙", nil)])
        let saves = PhoneSaves(["games": [["backups": [["id": "2", "device": "D", "deviceName": "丁", "at": 2, "bytes": 1], ["id": "1", "device": "D", "deviceName": "旧名", "at": 1, "bytes": 1]]]], "keep": 7, "devices": [["device": "D", "name": ""]]])
        XCTAssertEqual(saves.keep, 7)
        let rows = model.saveDevices("fixture", saves)
        XCTAssertEqual(rows.map(\.name), ["甲", "乙", "丁"])   // 丙没连、没装、没备份：不列
        XCTAssertEqual(rows.map(\.hasGame), [true, false, true]); XCTAssertEqual(rows.map(\.online), [true, true, nil]); XCTAssertEqual(rows[2].last?.id, "2")
    }
}
