// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import XCTest
@testable import NXLauncher

/// 文字大小四档各自放大多少（设计稿定案的数），以及选了什么会记住
@MainActor final class LauncherTextSizeTests: XCTestCase {
    override func tearDown() { LauncherTextSize.current = .standard; super.tearDown() }

    func testFontSizesPerStep() {
        let table: [(LauncherTextSize, [CGFloat])] = [
            (.small, [10, 11, 11, 12, 14, 19, 28, 40]), (.standard, [10, 11, 12, 13, 15, 20, 28, 40]),
            (.large, [12, 13, 14, 15, 17, 22, 28, 40]), (.xLarge, [14, 15, 16, 17, 19, 24, 28, 40]),
        ]
        for (size, expected) in table { XCTAssertEqual([10, 11, 12, 13, 15, 20, 28, 40].map { size.text($0) }, expected, size.rawValue) }
        XCTAssertEqual(LauncherTextSize.allCases.map { $0.text(11, max: 13) }, [11, 11, 13, 13])
        XCTAssertEqual(LauncherTextSize.allCases.map(\.control), [0, 0, 4, 8])
        XCTAssertEqual(LauncherTextSize.allCases.map(\.icon), [0, 0, 2, 4])
    }

    func testControlsFollowTheStep() {
        let base = (LauncherTheme.Metrics.controlHeight, LauncherTheme.Metrics.groupLabelWidth, LauncherTheme.Metrics.rowPadding, LauncherTheme.IconSize.button, LauncherTheme.IconSize.toolbar)
        for size in LauncherTextSize.allCases {
            LauncherTextSize.current = size
            XCTAssertEqual(LauncherTheme.Metrics.controlHeight, base.0 + size.control)
            XCTAssertEqual(LauncherTheme.Metrics.groupLabelWidth, size == .xLarge ? 160 : base.1)
            XCTAssertEqual(LauncherTheme.Metrics.rowPadding, size == .xLarge ? 8 : base.2)
            XCTAssertEqual(LauncherTheme.IconSize.button, base.3 + size.icon)
            XCTAssertEqual(LauncherTheme.IconSize.toolbar, base.4, "顶栏和首页工具栏只有图标的按钮不变")
        }
    }

    func testRemembersTheChoiceAndIgnoresUnknownValues() throws {
        LauncherTextSize.current = .xLarge
        XCTAssertEqual(LauncherTextSize.stored(), .xLarge)
        let name = "LauncherTextSizeTests." + UUID().uuidString, defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertEqual(LauncherTextSize.stored(in: defaults), .standard)
        defaults.set("huge", forKey: LauncherTextSize.key)
        XCTAssertEqual(LauncherTextSize.stored(in: defaults), .standard)
    }
}
