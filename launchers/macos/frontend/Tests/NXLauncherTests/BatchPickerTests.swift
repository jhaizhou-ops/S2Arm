import XCTest
@testable import NX2AppleUI
@testable import S2ArmAppleAdapter

/// 批量出包/安装的勾选规则（N30）。期望照规格手写：绿勾点一下 = 重新安装，建议重做的先勾好，取消了就沿用现有的包
final class BatchPickerTests: XCTestCase {
    private typealias Cells = [ExportPlatform: BatchCell]
    private func row(_ cells: Cells, wanted: Set<ExportPlatform> = []) -> BatchRow {
        var r = BatchRow(id: "a", name: "示例"); r.wanted = wanted; r.seed(cells); return r
    }
    private let latest = BatchCell(packed: true, current: true, device: true)
    private let outdated = BatchCell(packed: true, old: true, device: true)
    private let staleOnDevice = BatchCell(packed: true, stale: true, current: true, device: true)
    private let macReady = BatchCell(packed: true, current: true, mac: true)

    func testNeverPackedIsPackedThenInstalled() {
        let cells: Cells = [.ios: BatchCell(device: true), .mac: BatchCell(mac: true)]
        var r = row(cells)
        XCTAssertTrue(r.picked.isEmpty); XCTAssertTrue(r.work(cells).isEmpty)
        XCTAssertFalse(BatchRow.canRebuild(cells), "没有出好的包：没有重新出包这一格")
        r.set(.ios, true, cells); r.set(.mac, true, cells)
        XCTAssertEqual(r.work(cells), BatchWork(pack: [.ios, .mac], install: [.ios], kind: .pack))
        XCTAssertEqual(row(cells, wanted: [.ios]).picked, [.ios], "刚加入的先勾好上次的平台")
    }

    func testPackedOnlyInstalls() {
        let ready: Cells = [.ios: BatchCell(packed: true, device: true)]
        var r = row(ready); r.set(.ios, true, ready)
        XCTAssertEqual(r.work(ready), BatchWork(pack: [], install: [.ios], kind: .install))
        let nowhere: Cells = [.ios: BatchCell(packed: true)]
        XCTAssertTrue(r.work(nowhere).isEmpty, "没选设备、又不重出：没事可做，不算进款数")
        r.setRebuild(true, nowhere)
        XCTAssertEqual(r.work(nowhere), BatchWork(pack: [.ios], install: [], kind: .pack))
    }

    func testLatestTurnsIntoReinstall() {
        let cells: Cells = [.ios: latest]
        var r = row(cells)
        XCTAssertEqual(latest.look, .installed); XCTAssertTrue(r.picked.isEmpty)
        r.set(.ios, true, cells)
        XCTAssertFalse(r.rebuild); XCTAssertEqual(r.work(cells), BatchWork(pack: [], install: [.ios], kind: .install))
        r.set(.ios, false, cells); XCTAssertTrue(r.work(cells).isEmpty)
    }

    func testMacReadyMeansExportAgain() {
        let cells: Cells = [.mac: macReady, .ios: BatchCell(packed: true, device: true)]
        var r = row(cells)
        r.set(.mac, true, cells); XCTAssertTrue(r.rebuild, "Mac 没有安装：点绿勾就是重出")
        r.set(.ios, true, cells)
        XCTAssertEqual(r.work(cells), BatchWork(pack: [.mac], install: [.ios], kind: .install), "自动勾上的重出不牵连别的平台")
        r.set(.mac, false, cells); XCTAssertFalse(r.rebuild)
    }

    func testOutdatedOnDeviceIsAnUpdate() {
        let cells: Cells = [.ios: outdated]
        var r = row(cells)
        XCTAssertEqual(r.picked, [.ios]); XCTAssertFalse(r.rebuild)
        XCTAssertEqual(r.work(cells), BatchWork(pack: [], install: [.ios], kind: .update))
        r.set(.ios, false, cells)
        XCTAssertEqual(cells[.ios]?.look, .update, "取消了，更新图标还在"); XCTAssertTrue(r.work(cells).isEmpty)
    }

    func testStaleIsRebuiltByDefault() {
        let cells: Cells = [.ios: staleOnDevice, .android: BatchCell(packed: true, old: true, device: true)]
        var r = row(cells)
        XCTAssertTrue(r.rebuild); XCTAssertEqual(r.picked, [.ios, .android])
        XCTAssertEqual(r.work(cells), BatchWork(pack: [.ios], install: [.ios, .android], kind: .update), "只重做建议重做的")
        r.setRebuild(false, cells)
        XCTAssertEqual(r.picked, [.android], "设备上已经是这一包：没有新东西可传；更旧的照装")
        XCTAssertEqual(r.work(cells), BatchWork(pack: [], install: [.android], kind: .update))
        r.setRebuild(true, cells)
        XCTAssertEqual(r.picked, [.ios, .android])
        XCTAssertEqual(r.work(cells).pack, [.ios, .android], "玩家自己勾的：勾着的平台都重出")
    }

    func testAutomaticRebuildFollowsThePlatforms() {
        let cells: Cells = [.ios: staleOnDevice]
        var auto = row(cells); auto.set(.ios, false, cells)
        XCTAssertFalse(auto.rebuild); XCTAssertTrue(auto.work(cells).isEmpty)
        var mine = row(cells); mine.setRebuild(false, cells); mine.setRebuild(true, cells); mine.set(.ios, false, cells)
        XCTAssertTrue(mine.rebuild, "玩家自己勾的不动")
        XCTAssertEqual(mine.work(cells), BatchWork(pack: [.ios], install: [], kind: .pack), "只重做，不安装")
    }

    func testRebuildAloneWithoutSuggestion() {
        let cells: Cells = [.ios: latest, .android: BatchCell(packed: true), .mac: BatchCell(mac: true)]
        var r = row(cells); r.setRebuild(true, cells)
        XCTAssertEqual(r.work(cells).pack, [.ios, .android], "没有建议：重做已出好的平台")
    }

    func testBusyPlatformsStayOut() {
        let cells: Cells = [.ios: BatchCell(packed: true, old: true, device: true, busy: true), .android: BatchCell(device: true)]
        var r = row(cells)
        XCTAssertTrue(r.picked.isEmpty)
        r.set(.ios, true, cells); XCTAssertTrue(r.picked.isEmpty)
        r.set(.android, true, cells); XCTAssertEqual(r.work(cells).pack, [.android])
    }

    func testTouchedRowsKeepTheirTicks() {
        var r = row([.ios: BatchCell(device: true)])
        r.set(.ios, true, [.ios: BatchCell(device: true)])
        r.seed([.ios: latest]); XCTAssertEqual(r.picked, [.ios])
    }
}
