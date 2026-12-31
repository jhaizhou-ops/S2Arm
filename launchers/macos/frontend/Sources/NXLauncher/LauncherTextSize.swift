// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import Foundation
import Observation

/// 设置 → 通用 → 显示的「文字大小」：全站字号、控件高度和跟着文字的图标一起变。只改启动器界面，不影响游戏画面
package enum LauncherTextSize: String, CaseIterable, Sendable {
    case small, standard, large, xLarge

    /// 字号：28 以上的大标题不变；小一号最小到 11，原本就不到 11 的不动
    package func text(_ base: CGFloat, max limit: CGFloat = .infinity) -> CGFloat {
        guard base < 28 else { return base }
        switch self {
        case .small: return base > 11 ? base - 1 : base
        case .standard: return base
        case .large: return min(base + 2, limit)
        case .xLarge: return min(base + 4, limit)
        }
    }
    /// 按钮、下拉、输入框、菜单一行加高多少；小一号不变矮，照样好按
    package var control: CGFloat { switch self { case .small, .standard: return 0; case .large: return 4; case .xLarge: return 8 } }
    /// 跟着文字的图标加大多少
    package var icon: CGFloat { control / 2 }

    /// 定死高度、里面有字的一格要多高：`base` 是标准一档的高度，`lines` 是里面上下叠几行字
    package func box(_ base: CGFloat, lines: CGFloat = 1) -> CGFloat { base + control * (lines + 1) / 2 }

    /// 定死宽度的一栏字要多宽：照正文放大的比例
    package func column(_ base: CGFloat) -> CGFloat { (base * max(1, text(13) / 13)).rounded() }

    package static let key = "launcher.textSize"
    package static func stored(in defaults: UserDefaults = .standard) -> LauncherTextSize { defaults.string(forKey: key).flatMap(Self.init) ?? .standard }

    /// 现在用的一档。画面在 body 里读到它（经过 TypeStyle、Metrics、IconSize），换档时 SwiftUI 就会重画，不用重建窗口
    package static var current: LauncherTextSize {
        get { if #available(macOS 14.0, *) { return Live.shared.size } else { return stored() } }
        set {
            guard newValue != current else { return }
            UserDefaults.standard.set(newValue.rawValue, forKey: key)
            if #available(macOS 14.0, *) { Live.shared.size = newValue }
        }
    }

    /// 画面和后台线程（量字宽）都会读：值放在锁里
    @available(macOS 14.0, *)
    private final class Live: Observable, @unchecked Sendable {
        static let shared = Live()
        private let registrar = ObservationRegistrar()
        private let lock = NSLock()
        private var value = LauncherTextSize.stored()
        var size: LauncherTextSize {
            get { registrar.access(self, keyPath: \.size); lock.lock(); defer { lock.unlock() }; return value }
            set { registrar.withMutation(of: self, keyPath: \.size) { lock.lock(); value = newValue; lock.unlock() } }
        }
    }
}
