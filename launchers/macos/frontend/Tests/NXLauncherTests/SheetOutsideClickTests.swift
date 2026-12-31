// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import XCTest
import NXLauncher

@MainActor final class SheetOutsideClickTests: XCTestCase {
    /// 不真的弹：只给出谁叠在谁上面、哪个是按键窗口
    private final class Window: NSWindow {
        var below: NSWindow?, above: NSWindow?, key = true
        override var sheetParent: NSWindow? { below }
        override var attachedSheet: NSWindow? { above }
        override var isKeyWindow: Bool { key }
    }
    private func window() -> Window {
        _ = NSApplication.shared
        let w = Window(contentRect: CGRect(x: 100, y: 100, width: 600, height: 400), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        return w
    }

    func testOnlyARealClickBelowTheTopSheetCloses() throws {
        let main = window(), sheet = window(), top = window(), other = window()
        sheet.below = main; main.above = sheet
        var closed = 0
        let click = SheetOutsideClick(); click.close = { closed += 1 }
        click.watch(sheet); defer { click.watch(nil) }
        let at = CGPoint(x: 20, y: 20)
        func tap(_ w: NSWindow, _ from: CGPoint, to: CGPoint? = nil) -> Bool {
            let before = closed
            click.handle(.leftMouseDown, in: w, at: from); click.handle(.leftMouseUp, in: w, at: to ?? from)
            return closed > before
        }
        XCTAssertTrue(tap(main, at), "点底下的窗口要关")
        XCTAssertFalse(tap(sheet, at), "点弹窗里面不关")
        XCTAssertFalse(tap(other, at), "点别的窗口不关")
        XCTAssertFalse(tap(main, at, to: CGPoint(x: 80, y: 20)), "拖动不算点")
        let button = try XCTUnwrap(main.standardWindowButton(.miniaturizeButton))
        XCTAssertFalse(tap(main, button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)), "缩小窗口的按钮照常用")
        click.handle(.leftMouseDown, in: main, at: at); main.setFrameOrigin(CGPoint(x: 140, y: 100)); click.handle(.leftMouseUp, in: main, at: at)
        XCTAssertEqual(closed, 1, "拖着窗口走不算点")
        click.handle(.leftMouseDown, in: main, at: at); main.setFrameOrigin(CGPoint(x: 141, y: 99)); click.handle(.leftMouseUp, in: main, at: at)
        XCTAssertEqual(closed, 2, "点的时候手晃了一点，窗口跟着动，照样算点")
        sheet.key = false
        XCTAssertFalse(tap(main, at), "把 App 点回前面的那一下不关")
        sheet.key = true; sheet.above = top; top.below = sheet
        XCTAssertFalse(tap(main, at), "上面还有一层时，下面这层不关")
        click.watch(top)
        XCTAssertTrue(tap(main, at)); XCTAssertTrue(tap(sheet, at), "最上层：点底下哪一层都关")
    }
}
