// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import XCTest
@testable import S2ArmApple

final class LauncherWindowFrameTests: XCTestCase {
    private let laptop = CGRect(x: 0, y: 0, width: 1512, height: 949)
    private let external = CGRect(x: 1512, y: 0, width: 2560, height: 1415)

    func testSavedFrameRoundTripsAndBadValuesAreIgnored() throws {
        let suite = "LauncherWindowFrameTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertNil(LauncherWindowFrame.saved(in: defaults))
        let frame = CGRect(x: 78, y: 60, width: 1363, height: 836)
        LauncherWindowFrame.save(frame, to: defaults)
        XCTAssertEqual(LauncherWindowFrame.saved(in: defaults), frame)
        defaults.set("not a frame", forKey: LauncherWindowFrame.key)
        XCTAssertNil(LauncherWindowFrame.saved(in: defaults))
    }

    func testFrameThatStillFitsIsUnchanged() {
        let frame = CGRect(x: 78, y: 60, width: 1363, height: 836)
        XCTAssertEqual(LauncherWindowFrame.fitted(frame, visibleFrames: [laptop, external]), frame)
        let second = CGRect(x: 1700, y: 200, width: 1800, height: 1000)
        XCTAssertEqual(LauncherWindowFrame.fitted(second, visibleFrames: [laptop, external]), second)
    }

    func testPartlyOffscreenOrOversizedFrameIsMovedInsideTheScreen() {
        XCTAssertEqual(LauncherWindowFrame.fitted(CGRect(x: 1200, y: -300, width: 1000, height: 600), visibleFrames: [laptop]),
                       CGRect(x: 512, y: 0, width: 1000, height: 600))
        XCTAssertEqual(LauncherWindowFrame.fitted(CGRect(x: 100, y: 100, width: 2400, height: 1300), visibleFrames: [laptop]), laptop)
    }

    func testMissingScreenFallsBackToTheDefault() {
        XCTAssertNil(LauncherWindowFrame.fitted(CGRect(x: 1700, y: 200, width: 1800, height: 1000), visibleFrames: [laptop]))
        XCTAssertNil(LauncherWindowFrame.fitted(CGRect(x: 0, y: 0, width: 900, height: 600), visibleFrames: []))
    }

    func testFrameSmallerThanDefaultFallsBackToDefault() {
        let defaultSize = CGSize(width: 1222.4, height: 687.4)
        XCTAssertNil(LauncherWindowFrame.fitted(CGRect(x: 80, y: 80, width: 1000, height: 700), visibleFrames: [laptop], minSize: defaultSize))
        XCTAssertNil(LauncherWindowFrame.fitted(CGRect(x: 80, y: 80, width: 1300, height: 600), visibleFrames: [laptop], minSize: defaultSize))
        XCTAssertNil(LauncherWindowFrame.fitted(CGRect(x: 80, y: 80, width: 900, height: 500), visibleFrames: [laptop], minSize: defaultSize))
        let rounded = CGRect(x: 80, y: 80, width: 1222, height: 687)
        XCTAssertEqual(LauncherWindowFrame.fitted(rounded, visibleFrames: [laptop], minSize: defaultSize), rounded)
        let larger = CGRect(x: 80, y: 80, width: 1363, height: 836)
        XCTAssertEqual(LauncherWindowFrame.fitted(larger, visibleFrames: [laptop], minSize: defaultSize), larger)
    }

    func testPlacementUsesTopLeftOrigin() {
        XCTAssertEqual(LauncherWindowFrame.topLeft(CGRect(x: 78, y: 282, width: 1000, height: 600), primaryHeight: 982), CGPoint(x: 78, y: 100))
    }

    @MainActor func testKeeperSavesOnlyWhileTheWindowIsShown() {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 506), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let keeper = LauncherWindowFrameKeeper.KeeperView()
        var saved: [CGRect] = []
        keeper.save = { saved.append($0) }
        window.contentView?.addSubview(keeper)
        window.setFrame(CGRect(x: 40, y: 40, width: 950, height: 550), display: false)
        XCTAssertTrue(saved.isEmpty)
        window.orderBack(nil)
        defer { window.close() }
        window.setFrame(CGRect(x: 60, y: 60, width: 1000, height: 600), display: false)
        XCTAssertEqual(saved.last, window.frame)
        keeper.removeFromSuperview()
        let count = saved.count
        window.setFrame(CGRect(x: 80, y: 80, width: 960, height: 560), display: false)
        XCTAssertEqual(saved.count, count)
    }
}
