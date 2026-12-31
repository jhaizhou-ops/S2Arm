// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import SwiftUI
import XCTest
@testable import NXLauncher

/// 保护下拉选单滚动规则：
/// 1. 短清单（含 A/B/X/Y 按键帽图示选单）绝不出现滚动条，完整显示每一项；
/// 2. 只有清单真正超过最大高度或窗口空间时才滚动；
/// 3. 滚动条拥有独立右侧沟槽，绝不压到勾号或文字内容。
final class LauncherDropdownScrollTests: XCTestCase {
    func testShortAndArtworkMenusDoNotScroll() {
        let button = CGRect(x: 100, y: 120, width: 120, height: 36)
        let container = CGSize(width: 820, height: 640)

        // 4 项按键帽图示选单（如 A/B/X/Y）
        let artworkFull = LauncherDropdownLayout.contentHeight(rows: 4, artwork: true)
        let artworkSpot = LauncherDropdownLayout.place(button: button, container: container, rows: 4, width: 180, artwork: true)
        XCTAssertFalse(LauncherDropdownLayout.needsScroll(displayedHeight: artworkSpot.size.height, fullContentHeight: artworkFull))
        XCTAssertEqual(artworkSpot.size.height, artworkFull)
        XCTAssertEqual(artworkSpot.size.width, 180)

        // 8 项普通选单也不滚动
        let normalFull = LauncherDropdownLayout.contentHeight(rows: 8)
        let normalSpot = LauncherDropdownLayout.place(button: button, container: container, rows: 8, width: 200)
        XCTAssertFalse(LauncherDropdownLayout.needsScroll(displayedHeight: normalSpot.size.height, fullContentHeight: normalFull))
        XCTAssertEqual(normalSpot.size.height, normalFull)
    }

    func testLongMenuScrollsAndReservesGutterSoScrollbarNeverOverlapsContent() {
        let button = CGRect(x: 100, y: 120, width: 180, height: 36)
        let container = CGSize(width: 820, height: 640)

        let full = LauncherDropdownLayout.contentHeight(rows: 20)
        let spot = LauncherDropdownLayout.place(button: button, container: container, rows: 20, width: 200)
        XCTAssertTrue(LauncherDropdownLayout.needsScroll(displayedHeight: spot.size.height, fullContentHeight: full))
        XCTAssertEqual(spot.size.height, LauncherDropdownLayout.maxHeight)
        XCTAssertEqual(spot.size.width, 200 + LauncherDropdownLayout.scrollbarGutter)
        // 右侧沟槽必须严格大于滚动条宽度 + 右边距，确保滚轮 UI 不压到内容
        XCTAssertGreaterThan(LauncherDropdownLayout.scrollbarGutter,
                             LauncherDropdownLayout.scrollbarWidth + LauncherDropdownLayout.scrollbarTrailing)
    }

    func testLongCompactMenuRetainsFullHeightForScrollDecision() {
        let values = (0..<20).map(String.init) + ["__other"]
        let full = LauncherDropdownLayout.compactHeight(values, headings: 2)
        let spot = LauncherDropdownLayout.place(button: CGRect(x: 100, y: 120, width: 180, height: 36),
                                                container: CGSize(width: 820, height: 640), rows: values.count, width: 200, fixed: full)
        XCTAssertGreaterThan(full, LauncherDropdownLayout.compactMaxHeight)
        XCTAssertEqual(spot.size.height, LauncherDropdownLayout.compactMaxHeight)
        XCTAssertTrue(LauncherDropdownLayout.needsScroll(displayedHeight: spot.size.height, fullContentHeight: full))
        XCTAssertEqual(spot.size.width, 200 + LauncherDropdownLayout.scrollbarGutter)
    }

    @MainActor func testNonScrollableDropdownCreatesNoScrollView() {
        let options = [("0", "A"), ("1", "B"), ("2", "X"), ("3", "Y")]
        let host = NSHostingView(rootView: LauncherDropdownList(
            options: options, selection: "0", label: "Face", scrollable: false, choose: { _ in }, close: {}
        ).frame(width: 180, height: LauncherDropdownLayout.contentHeight(rows: 4, artwork: true)))
        host.layoutSubtreeIfNeeded()
        func scrollViews(in v: NSView) -> [NSScrollView] {
            ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(scrollViews)
        }
        XCTAssertTrue(scrollViews(in: host).isEmpty, "放得下的下拉选单不应包 ScrollView")
    }
}
