// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import SwiftUI
import TestPixels
import XCTest
@testable import NX2AppleUI
@testable import NXLauncher

@MainActor final class PadGlyphTests: XCTestCase {
    /// 系统私有符号、没见过的名字画出来是空的：换成通用手柄图示
    func testUnknownSymbolFallsBackToAController() {
        for symbol in ["rays.3.capsule", "line.3.horizontal.capsule", "no.such.key", ""] { XCTAssertEqual(PadKeyArt.drawable(symbol), "gamecontroller.fill", symbol) }
        XCTAssertEqual(PadKeyArt.drawable("line.3.horizontal"), "line.3.horizontal")
        XCTAssertNotNil(NSImage(systemSymbolName: "gamecontroller.fill", accessibilityDescription: nil))
    }
    /// 每种手柄标出来的键都要认得（认不得会退回带外圈的系统符号），提示框用的图也要是模板图、大小不变
    func testEveryControllerKeyHasItsOwnArt() throws {
        for family in ControllerFaceFamily.allCases {
            for symbol in Array(ControllerFaceMapping.identity.symbols(for: family).values) + ControllerFaceMapping.identity.symbols(for: family, sideways: 0).values + ["plus.circle", "minus.circle", "l.rectangle.roundedtop", "r.rectangle.roundedtop"] {
                XCTAssertNotNil(PadKeyArt(symbol: symbol), symbol)
                let image = try XCTUnwrap(PadKeyArt.image(symbol)), system = try XCTUnwrap(NSImage(systemSymbolName: PadKeyArt.system(symbol), accessibilityDescription: nil))
                XCTAssertTrue(image.isTemplate); XCTAssertEqual(image.size, system.size)
            }
        }
        let rows = VStack(alignment: .leading, spacing: 14) {
            ForEach(0..<5) { row in
                let symbols = ControllerFaceMapping.identity.symbols(for: row < 4 ? ControllerFaceFamily.allCases[row] : .nintendo, sideways: row == 4 ? 0 : nil)
                HStack(spacing: 12) {
                    ForEach([(PadShortcut.primary, "确定"), (.back, "取消"), (.secondary, "删除"), (.tertiary, "空格"), (.leftTrigger, "清空"), (.rightTrigger, "完成")], id: \.0) { key, title in
                        Button {} label: { HStack(spacing: 6) { PadGlyph(symbols[key]!).font(.system(size: LauncherTheme.IconSize.row, weight: .medium)); Text(title) } }
                            .buttonStyle(LauncherSecondaryButtonStyle())
                    }
                    Button {} label: { HStack(spacing: 6) { PadGlyph(symbols[.primary]!).font(.system(size: LauncherTheme.IconSize.row, weight: .medium)); Text("确定") } }
                        .buttonStyle(LauncherPrimaryButtonStyle())
                }
            }
        }.padding(24).background(Color(red: 0.09, green: 0.1, blue: 0.14)).environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: rows)
        host.frame.size = host.fittingSize; host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(TestPixels.render(host))
        if let output = ProcessInfo.processInfo.environment["S2A_SETTINGS_SHOTS"] {
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: output).appendingPathComponent("pad-glyphs.png"))
        }
    }
}
