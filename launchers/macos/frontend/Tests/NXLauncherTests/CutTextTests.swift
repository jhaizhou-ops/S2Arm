// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import S2ArmAppleAdapter
import SwiftUI
import XCTest
import NXCore
import NXModel
@testable import NXLauncher
@testable import NX2AppleUI
import TestPixels

/// 看得全的字不再跳一样的提示；展开的下拉单子不截断
@MainActor final class CutTextTests: XCTestCase {
    private func open(_ view: some View, _ size: CGSize) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.frame(width: size.width, height: size.height).preferredColorScheme(.dark))
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }
    private func find<T: NSView>(_: T.Type, in view: NSView?) -> [T] { guard let view else { return [] }; return (view as? T).map { [$0] } ?? view.subviews.flatMap { find(T.self, in: $0) } }
    private func hints(_ window: NSWindow) -> [String] { find(LauncherTooltipAnchor.self, in: window.contentView).map(\.text).filter { !$0.isEmpty } }

    func testHintOnlyWhenTheTextIsCut() {
        let long = String(repeating: "长名字 long name ", count: 6)
        let window = open(VStack(alignment: .leading) {
            Text("短").lineLimit(1).launcherTooltipIfCut("短")
            Text(long).lineLimit(1).truncationMode(.middle).launcherTooltipIfCut("一行")
            Text("缩一点就放得下的一行").font(.system(size: 13)).lineLimit(1).minimumScaleFactor(0.5).launcherTooltipIfCut("缩小", scale: 0.5).frame(width: 90)
            Text(long).launcherTooltipIfCut("两行放得下", lines: 9)
            Text(long).launcherTooltipIfCut("两行", lines: 2)
        }, CGSize(width: 200, height: 400))
        defer { window.close() }
        XCTAssertEqual(hints(window), ["一行", "两行"])
    }

    func testDropdownFaceHintsOnlyWhenItsChoiceIsCut() {
        let device = "客厅里那台名字取得特别特别长的手机 Pro Max"
        let window = open(VStack {
            LauncherDropdown(options: [("a", "关闭")], selection: "a") { _ in }.launcherRowControls()
            LauncherDropdown(options: [("a", device)], selection: "a", fill: true) { _ in }.frame(width: 200)
        }, CGSize(width: 400, height: 200))
        defer { window.close() }
        XCTAssertEqual(hints(window), [device])
    }

    func testOpenListWrapsLongOptionsAndMakesRoomForThem() throws {
        let long = "这台设备的名字很长，长到最宽的单子一行也写不下，所以要折成两行，后面还有字 end"
        let short: [(value: String, label: String)] = [("a", "关闭"), ("b", "自动 60 帧")]
        XCTAssertEqual(LauncherDropdownLayout.wrapped(short, width: 180), 0)
        for (options, details) in [(short, [:]), (short + [("c", long)], [:]), (short + [("c", long)], ["a": "说明", "b": "说明", "c": long])] as [([(value: String, label: String)], [String: String])] {
            let width = LauncherDropdownLayout.width(labels: options.map(\.label) + details.values, button: 0)
            let height = LauncherDropdownLayout.contentHeight(rows: options.count, tall: !details.isEmpty, extra: LauncherDropdownLayout.wrapped(options, details: details, width: width))
            let list = LauncherDropdownList(options: options, selection: "a", label: "", details: details, choose: { _ in }, close: {})
            let natural = NSHostingView(rootView: list.frame(width: width)).fittingSize.height
            let window = open(list.frame(width: width, height: height).background(Color(white: 0.15)), CGSize(width: width, height: height))
            defer { window.close() }
            XCTAssertTrue(find(NSScrollView.self, in: window.contentView).isEmpty)
            XCTAssertLessThanOrEqual(natural, height + 1, "单子要够高，折行的那项不用滚动")
            XCTAssertGreaterThan(natural, height - 24, "也不留一大块空白")
            if let to = ProcessInfo.processInfo.environment["S2A_SETTINGS_SHOTS"] {
                try TestPixels.render(try XCTUnwrap(window.contentView))?.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: to).appendingPathComponent("dropdown-\(options.count)-\(details.count).png"))
            }
        }
    }

    /// 选项是我们自己写的字：六种语言在按钮上都写得全（容许缩小一点）
    func testFixedChoicesFitTheirButtonsInEveryLanguage() throws {
        func check(_ text: String, _ control: CGFloat, _ what: String) {
            guard let face = Typography.manropeFont(size: 13, weight: .semibold) else { return XCTFail("字体读不到") }
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: face]))
            let wants = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)), room = LauncherControl.choiceWidth - LauncherControl.width + control
            XCTAssertLessThanOrEqual(wants * LauncherControl.minimumLabelScale, room, "\(what): \(text)")
        }
        let items = try GameSettingsSpec.macItems()
        for lang in Lang.all {
            for item in items { for option in item.options { check(option.text(lang.sharedCode), LauncherControl.width, lang.code + " " + item.id) } }
            check(Localizer(lang).t("settings.language.system"), LauncherControl.width, lang.code); check(lang.name, LauncherControl.width, lang.code)
            for axis in ["LX", "LY", "RX", "RY"] { check(Localizer(lang).t("input.axis.short." + axis), LauncherTheme.Metrics.compactChoiceWidth, lang.code + " axis") }
            check(Localizer(lang).t("input.axis.default"), LauncherTheme.Metrics.compactChoiceWidth, lang.code + " axis")
        }
    }
}
