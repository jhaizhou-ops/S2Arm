// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import SwiftUI

/// 全站共用图标语义表（对齐 Figma「★ Icon 語意盤點與統一方案」Board 3）：
/// 一个概念固定一个符号，尽量不跨语义共用；以后调整图标只改这里一处。
package enum LauncherIcon {
    // 1. 导航与窗口控制
    package static let library = "square.grid.2x2"
    package static let close = "xmark"
    package static let back = "chevron.left"
    package static let forward = "chevron.right"
    package static let expand = "chevron.down"
    package static let picker = "chevron.up.chevron.down"
    package static let more = "ellipsis"
    package static let search = "magnifyingglass"
    package static let clearSearch = "xmark.circle.fill"

    // 2. 核心动作（一个动作一个语义）
    package static let play = "play.fill"
    package static let readyToPlay = "play.circle"
    package static let stop = "stop.fill"
    package static let pack = "shippingbox.fill"
    package static let importFile = "square.and.arrow.down"
    package static let exportFile = "square.and.arrow.up"
    package static let sendToDevice = "iphone.and.arrow.forward"
    package static let download = "arrow.down.to.line"
    package static let upgrade = "arrow.up.circle"
    package static let update = "arrow.triangle.2.circlepath"
    package static let retry = "arrow.clockwise"
    package static let restart = "restart"

    // 3. 文件、存档与空间
    package static let folder = "folder"
    package static let moveFile = "arrow.right.doc.on.clipboard"
    package static let backupSave = "archivebox"
    package static let restoreSave = "clock.arrow.circlepath"
    package static let saves = "externaldrive"
    package static let storage = "internaldrive"
    package static let cloud = "icloud"
    package static let copy = "doc.on.doc"
    package static let paste = "doc.on.clipboard"
    package static let readme = "doc.text"
    package static let document = "doc"
    package static let missingFile = "folder.badge.questionmark"
    package static let coverPlaceholder = "photo"
    package static let appBundle = "app"

    // 4. 编辑、设置与危险操作
    package static let settings = "gearshape"
    package static let environmentCheck = "checkmark.shield"
    package static let edit = "pencil"
    package static let switchAccount = "arrow.left.arrow.right"
    package static let switchTeam = "person.3"
    package static let restoreDefault = "arrow.uturn.backward"
    package static let add = "plus"
    package static let remove = "minus.circle"
    package static let delete = "trash"
    package static let clearCache = "eraser"
    package static let key = "key"
    package static let lock = "lock"

    // 5. 状态、反馈与外部链接
    package static let done = "checkmark"
    package static let warning = "exclamationmark.triangle"
    package static let queued = "clock"
    package static let tasks = "square.stack.3d.up"
    package static let emptyList = "tray"
    package static let info = "info.circle"
    package static let notifications = "bell"
    package static let reportIssue = "exclamationmark.bubble"
    package static let upload = "paperplane"
    package static let externalLink = "arrow.up.right.square"
    package static let cancelled = "minus"
    package static let working = "hourglass"
    package static let upgradeIncomplete = "exclamationmark.arrow.circlepath"
    package static let fatalError = "xmark.octagon"
    package static let reasonList = "list.bullet"
    package static let smsCode = "message"
    package static let unknownItem = "questionmark.square.dashed"

    // 6. 设备、账号、开发组件与手柄
    package static let mac = "laptopcomputer"
    package static let iphone = "iphone"
    package static let ipad = "ipad"
    package static let deviceOffline = "iphone.slash"
    package static let appleTV = "appletv"
    package static let appleLogin = "apple.logo"
    package static let signingAccount = "person.badge.key"
    package static let localPlayer = "person.crop.circle"
    package static let assignPlayers = "person.2"
    package static let controller = "gamecontroller"
    package static let controllerActive = "gamecontroller.fill"
    package static let keyboard = "keyboard"
    package static let xcode = "hammer"
    package static let metal = "cpu"
    package static let bluetooth = "bluetooth"
    package static let usbCable = "cable.connector"
    package static let dpadStatus = "circle.grid.cross"

    // 7. 游戏中面板与特色功能
    package static let sGrade = "sparkles"
    package static let amiiboScan = "dot.viewfinder"
    package static let amiiboRandom = "die.face.5"
    package static let cheats = "wand.and.stars"
    package static let favoriteOn = "heart.fill"
    package static let favoriteOff = "heart"
    package static let displayAdjust = "slider.horizontal.3"
    package static let setDefault = "pin"

    // 8. 表单控制与按键示意符号
    package static let radioOff = "circle"
    package static let radioOn = "largecircle.fill.circle"
    package static let clearBinding = "xmark.circle"
    package static let arrowUp = "arrow.up"
    package static let arrowDown = "arrow.down"
    package static let arrowLeft = "arrow.left"
    package static let arrowRight = "arrow.right"
    package static let stickArrow = "arrowtriangle.up.fill"
    package static let homeKey = "house.fill"
    package static let captureKey = "record.circle"
    package static let sparkle = "sparkle"
}

/// 系统 SF Symbols 没有蓝牙标志：按 SF Symbols 常规线宽（24pt 画布 1.45px）手绘蓝牙符文
package struct BluetoothGlyph: View {
    let size: CGFloat
    package init(size: CGFloat = 14) { self.size = size }
    package var body: some View {
        Canvas { context, sz in
            let s = min(sz.width, sz.height) / 24
            let ox = (sz.width - 24 * s) / 2, oy = (sz.height - 24 * s) / 2
            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * s, y: oy + y * s) }
            var path = Path()
            path.move(to: pt(7, 7.2))
            path.addLine(to: pt(17, 16.2))
            path.addLine(to: pt(12, 20.5))
            path.addLine(to: pt(12, 3.5))
            path.addLine(to: pt(17, 7.8))
            path.addLine(to: pt(7, 16.8))
            context.stroke(path, with: .foreground, style: StrokeStyle(lineWidth: max(1.1, 1.45 * s), lineCap: .round, lineJoin: .round))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
