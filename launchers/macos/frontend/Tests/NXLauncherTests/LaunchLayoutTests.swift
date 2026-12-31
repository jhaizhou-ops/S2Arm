// S2Arm（不是上游文件）：启动设置页的分组在 Mac 上自己排，不能漏掉定义表里的项
import XCTest
import S2ArmAppleAdapter
@testable import NX2AppleUI

final class LaunchLayoutTests: XCTestCase {
    /// 定义表里的每一项都刚好出现一次；以后新加、还没排的项落到「进阶」
    func testEveryMacSettingHasOnePlace() throws {
        let all = try GameSettingsSpec.macItems().map(\.id) + ["addedLater"]
        let shown = LaunchLayout.sgrade + LaunchLayout.groups.flatMap { LaunchLayout.rows($0.id, all: all) }
        XCTAssertEqual(shown.count, Set(shown).count, "同一项出现了两次")
        XCTAssertEqual(Set(all).subtracting(shown), ["vsSpeakers", "vsHeadphones"], "只有两项虚拟环绕合成一行")
        XCTAssertTrue(LaunchLayout.rows("advanced", all: all).contains("addedLater"))
    }

    /// 每一组刚好在一个分页里，不会漏掉或重复
    func testEveryGroupHasOneTab() {
        XCTAssertEqual(LaunchTab.allCases.flatMap(\.groups).sorted(), LaunchLayout.groups.map(\.id).sorted())
    }

    /// 存在 App 级（scope=app）的行都要标「所有游戏共用」；padFace 的说明里已经写明
    func testSharedRowsAreMarked() throws {
        let table = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../../shared/game_settings.v1.json").standardized
        let rows = try XCTUnwrap((JSONSerialization.jsonObject(with: Data(contentsOf: table)) as? [String: Any])?["items"] as? [[String: Any]])
        let mac = Set(try GameSettingsSpec.macItems().map(\.id))
        let app = Set(rows.filter { $0["scope"] as? String == "app" }.compactMap { $0["id"] as? String }).intersection(mac)
        XCTAssertEqual(app.subtracting(["padFace"]), LaunchLayout.shared)
    }

    func testSurroundFollowsTheOutputDevice() {
        XCTAssertEqual(LaunchLayout.surround(device: "headphones"), "vsHeadphones")
        XCTAssertEqual(LaunchLayout.surround(device: "builtin"), "vsSpeakers")
        XCTAssertNil(LaunchLayout.surround(device: "auto"))
        XCTAssertNil(LaunchLayout.surround(device: nil))
    }
}
