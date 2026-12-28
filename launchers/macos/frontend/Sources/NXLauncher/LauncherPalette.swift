import SwiftUI

package enum LauncherPalette {
    package static let background = Color(red: 0.055, green: 0.055, blue: 0.06)
    /// 没有封面时的底：和窗口的默认柔光同色系，左上亮、右下暗。首页的 S2Arm 卡和各处的封面格子共用
    package static let emptyArt = LinearGradient(colors: [Color(red: 0.17, green: 0.24, blue: 0.40), Color(red: 0.07, green: 0.10, blue: 0.18)], startPoint: .topLeading, endPoint: .bottomTrailing)
    /// 首页上不是游戏的卡片（S2Arm）：半透明，后面的游戏画面透得出来，不会像一块色板压在封面上
    package static let glassArt = LinearGradient(colors: [Color.white.opacity(0.14), Color.white.opacity(0.05)], startPoint: .top, endPoint: .bottom)
    /// 不透明的小气泡底色（悬停提示、按键闪亮的标签）：放不下柔光，取默认柔光同色系的深蓝；大一点的浮层用 launcherFloatingSurface()
    package static let raised = Color(red: 0.14, green: 0.16, blue: 0.22)
    /// 奶油色开关上的圆点：比窗口底色亮一点的深蓝，不是纯黑
    package static let floating = Color(red: 0.095, green: 0.105, blue: 0.13)
    package static let cream = Color(red: 1, green: 0.94, blue: 0.84)
    package static let ready = Color(red: 0.25, green: 0.84, blue: 0.47)
    /// 提醒：能继续，但要用户看一眼或动手；正在做的用 LauncherTheme.Colors.progress，出错用 danger，做好了用 ready，不用系统的橙黄绿红
    package static let warning = Color(red: 1, green: 0.78, blue: 0.24)
    package static let unbuilt = Color(red: 0.57, green: 0.58, blue: 0.61)
    package static let danger = Color(red: 1, green: 0.42, blue: 0.40)
    /// S 级优化专用的金色：标题和边框都从这三个颜色取，别处不用
    package static let goldLight = Color(red: 1, green: 0.92, blue: 0.70)
    package static let gold = Color(red: 0.93, green: 0.77, blue: 0.42)
    package static let goldDeep = Color(red: 0.86, green: 0.66, blue: 0.35)
    package static var goldSheen: LinearGradient { LinearGradient(colors: [goldLight, gold, goldDeep], startPoint: .leading, endPoint: .trailing) }
    package static let favorite = Color(red: 1, green: 0.43, blue: 0.51)
}

/// 卡片行打头的图标（出包页「存放位置」、设备行、安装方式、证书……）：固定宽度的一列，图标在列里居中。
/// SF Symbols 各图标的固有宽度不同（externaldrive / iphone / signature），原先各行手写 HStack，同样的间距下文字起点各差几个点（v0.3.0 出包页维护者指出）
/// Apple TV 的标志：苹果加 tv 两个字，不带外框（系统的 appletv 符号外面有一圈框）。width = 整个标志多宽，字形用系统字体里的苹果
package struct AppleTVGlyph: View {
    let width: CGFloat
    package init(width: CGFloat) { self.width = width }
    package var body: some View {
        Text(verbatim: "\u{F8FF}tv").font(.system(size: width / 1.45, weight: .semibold)).tracking(-width / 72)
            .lineLimit(1).fixedSize().frame(width: width).accessibilityHidden(true)
    }
}

/// 系统图标里没有 Android：半圆脑袋、两根天线、两只眼睛
private struct AndroidGlyph: View {
    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height, r = w / 2, top = h * 0.2
            var head = Path()
            head.move(to: CGPoint(x: 0, y: h))
            head.addCurve(to: CGPoint(x: r, y: top), control1: CGPoint(x: w * 0.02, y: h * 0.5), control2: CGPoint(x: w * 0.22, y: top))
            head.addCurve(to: CGPoint(x: w, y: h), control1: CGPoint(x: w * 0.78, y: top), control2: CGPoint(x: w * 0.98, y: h * 0.5))
            head.closeSubpath()
            for x in [0.28, 0.72] { head.addEllipse(in: CGRect(x: w * x - w * 0.045, y: h * 0.64, width: w * 0.09, height: w * 0.09)) }
            context.fill(head, with: .foreground, style: FillStyle(eoFill: true))
            var antennas = Path()
            antennas.move(to: CGPoint(x: w * 0.17, y: h * 0.04)); antennas.addLine(to: CGPoint(x: w * 0.29, y: h * 0.4))
            antennas.move(to: CGPoint(x: w * 0.83, y: h * 0.04)); antennas.addLine(to: CGPoint(x: w * 0.71, y: h * 0.4))
            context.stroke(antennas, with: .foreground, style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
        }
    }
}

/// 系统图标里没有 HarmonyOS：图形取自 Simple Icons 的 harmonyos（CC0，见 THIRD_PARTY_LICENSES.md），商标属华为。画在 24×24 里，直线和曲线都已换成绝对坐标
package struct HarmonyGlyph: Shape {
    package init() {}
    private static let data = "M 1.86 0 L 3.59 0 L 3.59 3.55 L 7.45 3.55 L 7.45 0 L 9.19 0 L 9.19 8.88 L 7.46 8.88 L 7.46 5.14 L 3.59 5.14 L 3.59 8.88 L 1.86 8.88 Z M 10.11 8.88 Z M 13.85 0 L 15.56 0 L 18.37 4.7 L 18.47 4.7 L 21.28 0 L 23 0 L 23 8.88 L 21.28 8.88 L 21.28 4.5 L 21.38 3.01 L 21.28 3.01 L 18.94 7 L 17.9 7 L 15.56 3.01 L 15.46 3.01 L 15.56 4.5 L 15.56 8.88 L 13.85 8.88 Z M 18.56 21.65 C 18.17 21.65 17.78 21.6 17.4 21.49 C 17.04 21.38 16.7 21.22 16.39 21 C 16.09 20.79 15.82 20.52 15.59 20.22 C 15.36 19.89 15.17 19.52 15.05 19.13 L 16.72 18.51 C 16.83 18.93 17.05 19.32 17.36 19.62 C 17.69 19.92 18.13 20.08 18.57 20.06 C 18.75 20.06 18.92 20.04 19.09 20 C 19.26 19.95 19.41 19.89 19.55 19.8 C 19.69 19.71 19.8 19.6 19.88 19.46 C 19.96 19.32 20 19.16 20 19 C 20 18.85 19.97 18.7 19.91 18.56 C 19.83 18.41 19.73 18.28 19.59 18.18 C 19.42 18.05 19.23 17.93 19.03 17.85 C 18.75 17.72 18.47 17.61 18.18 17.51 L 17.6 17.31 C 17.33 17.22 17.07 17.11 16.82 16.98 C 16.57 16.84 16.34 16.67 16.12 16.47 C 15.91 16.27 15.74 16.03 15.6 15.77 C 15.46 15.49 15.4 15.17 15.4 14.86 C 15.4 14.52 15.47 14.19 15.61 13.89 C 15.76 13.58 15.97 13.31 16.23 13.09 C 16.51 12.86 16.83 12.68 17.18 12.56 C 17.58 12.42 18.01 12.36 18.43 12.36 C 18.84 12.35 19.26 12.41 19.65 12.55 C 19.97 12.65 20.26 12.8 20.53 13.01 C 20.76 13.17 20.96 13.38 21.12 13.61 C 21.25 13.81 21.36 14.02 21.45 14.25 L 19.89 14.87 C 19.79 14.6 19.62 14.37 19.4 14.2 C 19.13 13.98 18.8 13.88 18.46 13.9 C 18.12 13.88 17.78 13.98 17.5 14.16 C 17.26 14.29 17.12 14.54 17.12 14.82 C 17.12 15.09 17.26 15.34 17.49 15.5 C 17.85 15.73 18.24 15.91 18.65 16.03 L 19.24 16.22 C 19.6 16.33 19.94 16.48 20.27 16.65 C 20.56 16.8 20.83 16.99 21.07 17.22 C 21.29 17.44 21.46 17.7 21.58 17.99 C 21.71 18.3 21.77 18.64 21.76 18.97 C 21.77 19.39 21.67 19.81 21.46 20.17 C 21.27 20.5 21.02 20.77 20.71 20.99 C 20.4 21.21 20.05 21.37 19.68 21.47 C 19.31 21.58 18.93 21.63 18.55 21.63 Z M 5.53 21.65 C 4.31 21.66 3.15 21.18 2.3 20.31 C 1.89 19.88 1.57 19.38 1.34 18.83 C 1.11 18.25 1 17.63 1 17.01 C 1 16.39 1.11 15.77 1.34 15.2 C 1.56 14.65 1.89 14.15 2.3 13.72 C 2.7 13.3 3.19 12.96 3.72 12.73 C 4.29 12.49 4.91 12.36 5.52 12.37 C 6.14 12.36 6.75 12.48 7.31 12.73 C 7.86 12.96 8.35 13.3 8.75 13.72 C 9.17 14.14 9.49 14.65 9.7 15.2 C 9.94 15.77 10.05 16.39 10.05 17.01 C 10.05 17.63 9.93 18.25 9.7 18.83 C 9.48 19.38 9.16 19.88 8.75 20.31 C 7.9 21.17 6.74 21.66 5.52 21.65 Z M 5.53 20.06 C 5.91 20.06 6.3 19.99 6.65 19.84 C 7 19.69 7.31 19.48 7.57 19.22 C 7.84 18.94 8.05 18.62 8.19 18.26 C 8.35 17.86 8.42 17.44 8.42 17.01 C 8.43 16.58 8.35 16.16 8.19 15.77 C 8.06 15.4 7.85 15.07 7.57 14.8 C 7.31 14.53 7 14.32 6.65 14.18 C 6.3 14.03 5.91 13.95 5.53 13.96 C 4.76 13.95 4.01 14.25 3.47 14.8 C 3.2 15.08 2.99 15.41 2.85 15.77 C 2.7 16.17 2.63 16.59 2.64 17.01 C 2.63 17.44 2.71 17.86 2.85 18.26 C 3 18.62 3.21 18.94 3.47 19.22 C 4.01 19.76 4.76 20.07 5.53 20.06 Z M 10.5 21.45 Z M 2.23 22.49 L 8.73 22.49 L 8.73 24 L 2.23 24 Z"
    private static let outline: Path = {
        var path = Path(), numbers: [CGFloat] = [], command = ""
        func draw() {
            let p = stride(from: 0, to: numbers.count - 1, by: 2).map { CGPoint(x: numbers[$0], y: numbers[$0 + 1]) }
            switch command {
            case "M": path.move(to: p[0])
            case "L": path.addLine(to: p[0])
            case "C": path.addCurve(to: p[2], control1: p[0], control2: p[1])
            case "Z": path.closeSubpath()
            default: break
            }
            numbers = []
        }
        for token in data.split(separator: " ") {
            if let n = Double(token) { numbers.append(n) } else { draw(); command = String(token) }
        }
        draw()
        return path
    }()
    package func path(in rect: CGRect) -> Path {
        Self.outline.applying(CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: rect.width / 24, y: rect.height / 24))
    }
}

package struct LauncherRowIcon: View {
    package static let width: CGFloat = 22
    let symbol: String
    let color: Color
    package init(_ symbol: String, color: Color = LauncherTheme.Colors.secondary) { self.symbol = symbol; self.color = color }
    package var body: some View {
        Group {
            if symbol == "appletv" { AppleTVGlyph(width: Self.width) } else if symbol == "android" { AndroidGlyph().frame(width: 18, height: 11) } else { Image(systemName: symbol).font(.system(size: 16, weight: .light)) }
        }
            .foregroundStyle(color)
            .frame(width: Self.width, alignment: .center)
    }
}
