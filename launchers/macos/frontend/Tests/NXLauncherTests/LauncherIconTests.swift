// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import XCTest
@testable import NXLauncher

/// 保护全站共用图标表（LauncherIcon）：
/// 1. 每个 SF Symbol 在本机 macOS 都真的存在，避免拼错名字变成空白；
/// 2. 核心语义不跨意思共用同一个图标；
/// 3. 已经收敛淘汰的重复写法不再回流到视图里。
final class LauncherIconTests: XCTestCase {
    private static let customGlyphs: Set<String> = [LauncherIcon.appleTV, LauncherIcon.bluetooth]

    private static let allNamed: [(String, String)] = [
        ("library", LauncherIcon.library), ("close", LauncherIcon.close), ("back", LauncherIcon.back),
        ("forward", LauncherIcon.forward), ("expand", LauncherIcon.expand), ("picker", LauncherIcon.picker),
        ("more", LauncherIcon.more), ("search", LauncherIcon.search), ("clearSearch", LauncherIcon.clearSearch),
        ("play", LauncherIcon.play), ("readyToPlay", LauncherIcon.readyToPlay), ("stop", LauncherIcon.stop), ("pack", LauncherIcon.pack),
        ("importFile", LauncherIcon.importFile), ("exportFile", LauncherIcon.exportFile),
        ("sendToDevice", LauncherIcon.sendToDevice), ("download", LauncherIcon.download),
        ("upgrade", LauncherIcon.upgrade), ("update", LauncherIcon.update), ("retry", LauncherIcon.retry),
        ("restart", LauncherIcon.restart), ("folder", LauncherIcon.folder), ("moveFile", LauncherIcon.moveFile),
        ("backupSave", LauncherIcon.backupSave), ("restoreSave", LauncherIcon.restoreSave),
        ("saves", LauncherIcon.saves), ("storage", LauncherIcon.storage), ("cloud", LauncherIcon.cloud),
        ("copy", LauncherIcon.copy), ("paste", LauncherIcon.paste), ("readme", LauncherIcon.readme),
        ("document", LauncherIcon.document), ("missingFile", LauncherIcon.missingFile),
        ("coverPlaceholder", LauncherIcon.coverPlaceholder), ("appBundle", LauncherIcon.appBundle),
        ("settings", LauncherIcon.settings), ("environmentCheck", LauncherIcon.environmentCheck),
        ("edit", LauncherIcon.edit), ("switchAccount", LauncherIcon.switchAccount),
        ("switchTeam", LauncherIcon.switchTeam), ("restoreDefault", LauncherIcon.restoreDefault),
        ("add", LauncherIcon.add), ("remove", LauncherIcon.remove), ("delete", LauncherIcon.delete),
        ("clearCache", LauncherIcon.clearCache), ("key", LauncherIcon.key), ("lock", LauncherIcon.lock),
        ("done", LauncherIcon.done), ("warning", LauncherIcon.warning), ("queued", LauncherIcon.queued),
        ("tasks", LauncherIcon.tasks), ("emptyList", LauncherIcon.emptyList), ("info", LauncherIcon.info),
        ("notifications", LauncherIcon.notifications), ("reportIssue", LauncherIcon.reportIssue),
        ("upload", LauncherIcon.upload), ("externalLink", LauncherIcon.externalLink),
        ("cancelled", LauncherIcon.cancelled), ("working", LauncherIcon.working),
        ("upgradeIncomplete", LauncherIcon.upgradeIncomplete), ("fatalError", LauncherIcon.fatalError),
        ("reasonList", LauncherIcon.reasonList), ("smsCode", LauncherIcon.smsCode),
        ("unknownItem", LauncherIcon.unknownItem), ("mac", LauncherIcon.mac), ("iphone", LauncherIcon.iphone),
        ("ipad", LauncherIcon.ipad), ("deviceOffline", LauncherIcon.deviceOffline),
        ("appleTV", LauncherIcon.appleTV), ("appleLogin", LauncherIcon.appleLogin),
        ("signingAccount", LauncherIcon.signingAccount), ("localPlayer", LauncherIcon.localPlayer),
        ("assignPlayers", LauncherIcon.assignPlayers), ("controller", LauncherIcon.controller),
        ("controllerActive", LauncherIcon.controllerActive), ("keyboard", LauncherIcon.keyboard),
        ("xcode", LauncherIcon.xcode), ("metal", LauncherIcon.metal), ("bluetooth", LauncherIcon.bluetooth),
        ("usbCable", LauncherIcon.usbCable), ("dpadStatus", LauncherIcon.dpadStatus),
        ("sGrade", LauncherIcon.sGrade), ("amiiboScan", LauncherIcon.amiiboScan),
        ("amiiboRandom", LauncherIcon.amiiboRandom), ("cheats", LauncherIcon.cheats),
        ("favoriteOn", LauncherIcon.favoriteOn), ("favoriteOff", LauncherIcon.favoriteOff),
        ("displayAdjust", LauncherIcon.displayAdjust), ("setDefault", LauncherIcon.setDefault),
        ("radioOff", LauncherIcon.radioOff), ("radioOn", LauncherIcon.radioOn),
        ("clearBinding", LauncherIcon.clearBinding), ("arrowUp", LauncherIcon.arrowUp),
        ("arrowDown", LauncherIcon.arrowDown), ("arrowLeft", LauncherIcon.arrowLeft),
        ("arrowRight", LauncherIcon.arrowRight), ("stickArrow", LauncherIcon.stickArrow),
        ("homeKey", LauncherIcon.homeKey), ("captureKey", LauncherIcon.captureKey),
        ("sparkle", LauncherIcon.sparkle),
    ]

    func testEverySymbolInTableExistsAndIsUnique() {
        var seen: [String: String] = [:]
        for (name, symbol) in Self.allNamed {
            if let prev = seen[symbol] {
                XCTFail("LauncherIcon.\(name) 与 LauncherIcon.\(prev) 共用了同一个符号「\(symbol)」")
            }
            seen[symbol] = name
            if !Self.customGlyphs.contains(symbol) {
                XCTAssertNotNil(NSImage(systemSymbolName: symbol, accessibilityDescription: nil),
                                "LauncherIcon.\(name) 的 SF Symbol 不存在：\(symbol)")
            }
        }
    }

    func testRetiredDuplicateSymbolsDoNotReappearInViews() throws {
        // 已在全站图标盘点里收敛淘汰的写法，避免再次散落到视图里
        let retired = [
            "\"shippingbox\"", "\"arrow.down.circle\"", "\"checkmark.circle\"",
            "\"arrow.right.circle\"", "\"tray.full\"",
        ]
        var sources = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { sources.deleteLastPathComponent() }
        sources.appendPathComponent("Sources")

        var violations: [String] = []
        for folder in ["NX2Apple", "InGameUI"] {
            let dir = sources.appendingPathComponent(folder)
            guard let items = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) else { continue }
            for case let file as URL in items where file.pathExtension == "swift" {
                let text = try String(contentsOf: file, encoding: .utf8)
                for (index, line) in text.components(separatedBy: .newlines).enumerated() {
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    if trimmed.hasPrefix("//") { continue }
                    for bad in retired where trimmed.contains(bad) {
                        violations.append("\(folder)/\(file.lastPathComponent):\(index + 1) 使用了已淘汰图标 \(bad)")
                    }
                }
            }
        }
        XCTAssertTrue(violations.isEmpty, "请改用 LauncherIcon 共用表：\n" + violations.joined(separator: "\n"))
    }
}
