// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import SwiftUI

/// 监听当前控件的手柄焦点（`PadPresentation.focusedToken`），与悬停合并为统一的高亮态；
/// 共用按钮样式内部使用，调用方不需另写 `LauncherFocusWatch`
private struct PadFocusLit<Content: View>: View {
    let hovered: Bool
    @ViewBuilder let content: (Bool) -> Content
    @Environment(\.padControls) private var registry
    @Environment(\.padToken) private var token

    var body: some View {
        if let presentation = registry?.presentation {
            Observed(hovered: hovered, token: token, presentation: presentation, content: content)
        } else {
            content(hovered)
        }
    }

    private struct Observed: View {
        let hovered: Bool
        let token: UUID?
        @ObservedObject var presentation: PadPresentation
        @ViewBuilder let content: (Bool) -> Content
        var body: some View { content(hovered || (token != nil && presentation.focusedToken == token)) }
    }
}

/// 整列可点 / 展开列按钮样式：按下不闪暗，焦點框自动采用 `LauncherTheme.Focus.rowRadius`
package struct LauncherRowButtonStyle: ButtonStyle, PadRingShaped {
    @Environment(\.isEnabled) private var enabled
    package let disabledOpacity: Double
    package var padRingRadius: CGFloat { LauncherTheme.Focus.rowRadius }
    package init(disabledOpacity: Double = 0.5) { self.disabledOpacity = disabledOpacity }
    package func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(enabled ? 1 : disabledOpacity).environment(\.launcherPressed, configuration.isPressed)
    }
}
extension ButtonStyle where Self == LauncherRowButtonStyle {
    package static var launcherRow: LauncherRowButtonStyle { LauncherRowButtonStyle() }
    package static func launcherRow(disabledOpacity: Double) -> LauncherRowButtonStyle { LauncherRowButtonStyle(disabledOpacity: disabledOpacity) }
}

/// 并排选项卡（Tile）按钮样式：按下不闪暗，焦点框自动采用 `LauncherTheme.Radius.card`
package struct LauncherTileButtonStyle: ButtonStyle, PadRingShaped {
    @Environment(\.isEnabled) private var enabled
    package let disabledOpacity: Double
    package var padRingRadius: CGFloat { LauncherTheme.Radius.card }
    package init(disabledOpacity: Double = 0.5) { self.disabledOpacity = disabledOpacity }
    package func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(enabled ? 1 : disabledOpacity).environment(\.launcherPressed, configuration.isPressed)
    }
}
extension ButtonStyle where Self == LauncherTileButtonStyle {
    package static var launcherTile: LauncherTileButtonStyle { LauncherTileButtonStyle() }
    package static func launcherTile(disabledOpacity: Double) -> LauncherTileButtonStyle { LauncherTileButtonStyle(disabledOpacity: disabledOpacity) }
}

/// 没有框的图标按钮，指到时垫的那层底色：颜色和淡入淡出只在这里定，四种图标按钮样式和单选圆点都用它。
/// 带颜色的按钮（删除）给 `tint`，底色是同一色的淡色，按下深一档；`fill`：压在浅色图上时换一种看得见的底色
private struct LauncherIconFill<S: Shape>: ViewModifier {
    let shape: S, on: Bool, pressed: Bool, tint: Color?, fill: Color, outset: CGFloat
    func body(content: Content) -> some View {
        content.background {
            shape.fill(tint?.opacity(pressed ? 0.3 : 0.18) ?? fill).padding(-outset)
                .opacity(on ? 1 : 0).animation(.easeOut(duration: 0.14), value: on)
        }
    }
}
package extension View {
    func launcherIconFill<S: Shape>(_ shape: S, on: Bool, pressed: Bool = false, tint: Color? = nil, fill: Color = LauncherTheme.Colors.hover, outset: CGFloat = 0) -> some View {
        modifier(LauncherIconFill(shape: shape, on: on, pressed: pressed, tint: tint, fill: fill, outset: outset))
    }
}

/// 选单里的一行（下拉列表、「…」选单共用）：指到只垫底色，没有边；手柄或键盘停在上面只有流光框，没有底色；按下深一档。
/// 删除这类给 `tint`，底色和框都用它自己的颜色。`pointed` / `keyed`：下拉列表自己管指到哪一行、方向键走到哪一行时给
package struct LauncherMenuRowStyle: ButtonStyle, PadRingShaped {
    package let tint: Color?
    package let pointed: Bool?
    package let keyed: Bool
    package var padRingRadius: CGFloat { LauncherTheme.Radius.small }
    package var padRingTint: Color? { tint }
    package init(tint: Color? = nil, pointed: Bool? = nil, keyed: Bool = false) { self.tint = tint; self.pointed = pointed; self.keyed = keyed }
    package func makeBody(configuration: Configuration) -> some View { BodyView(configuration: configuration, style: self) }

    /// 手柄正停在某一行时，鼠标还压着的那一行不亮：同一时间只有一行亮
    package static func filled(pointed: Bool, padActive: Bool, enabled: Bool) -> Bool { pointed && !padActive && enabled }

    private struct BodyView: View {
        let configuration: Configuration
        let style: LauncherMenuRowStyle
        @Environment(\.padControls) private var registry
        var body: some View {
            if let presentation = registry?.presentation { Observed(configuration: configuration, style: style, presentation: presentation) }
            else { Row(configuration: configuration, style: style, padActive: false) }
        }
    }
    private struct Observed: View {
        let configuration: Configuration
        let style: LauncherMenuRowStyle
        @ObservedObject var presentation: PadPresentation
        var body: some View { Row(configuration: configuration, style: style, padActive: presentation.focusedToken != nil) }
    }
    private struct Row: View {
        let configuration: Configuration
        let style: LauncherMenuRowStyle
        let padActive: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false
        var body: some View {
            let shape = RoundedRectangle(cornerRadius: LauncherTheme.Radius.small, style: .continuous)
            let pressed = configuration.isPressed
            configuration.label.opacity(enabled ? 1 : 0.35)
                .launcherIconFill(shape, on: pressed || LauncherMenuRowStyle.filled(pointed: style.pointed ?? hovering, padActive: padActive, enabled: enabled),
                                  pressed: pressed, tint: style.tint, fill: pressed ? LauncherTheme.Colors.active : LauncherTheme.Colors.hover)
                .overlay { if style.keyed { LauncherFocusRing(radius: LauncherTheme.Radius.small, tint: style.tint) } }
                .contentShape(shape)
                .onHover { hovering = $0 }
        }
    }
}
extension ButtonStyle where Self == LauncherMenuRowStyle {
    package static func launcherMenuRow(tint: Color? = nil, pointed: Bool? = nil, keyed: Bool = false) -> LauncherMenuRowStyle {
        LauncherMenuRowStyle(tint: tint, pointed: pointed, keyed: keyed)
    }
}

/// 小图标按钮样式（ⓘ、？、清除、贴上）：滑过垫一层底色，底色和焦点框同一个形状；缺省正圆，方的给 `radius`。
/// `outset` 可向内收紧以免贴着旁字；`fill`：压在浅色图上时换一种看得见的底色
package struct LauncherGlyphButtonStyle: ButtonStyle, PadRingShaped {
    package let outset: CGFloat
    package let tint: Color?
    package let radius: CGFloat
    package let fill: Color
    package var padRingRadius: CGFloat { radius }
    package var padRingOutset: CGFloat { outset }
    package var padRingTint: Color? { tint }
    package init(outset: CGFloat = 0, tint: Color? = nil, radius: CGFloat = .infinity, fill: Color = LauncherTheme.Colors.hover) {
        self.outset = outset; self.tint = tint; self.radius = radius; self.fill = fill
    }
    package func makeBody(configuration: Configuration) -> some View {
        BodyView(configuration: configuration, outset: outset, shape: radius == .infinity ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: radius, style: .continuous)), fill: fill)
    }

    private struct BodyView: View {
        let configuration: Configuration
        let outset: CGFloat
        let shape: AnyShape
        let fill: Color
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false
        var body: some View {
            PadFocusLit(hovered: hovering) { over in
                let lit = over && enabled
                configuration.label.opacity(enabled ? 1 : 0.5).environment(\.launcherPressed, configuration.isPressed)
                    .launcherIconFill(shape, on: lit, fill: fill, outset: outset)
                    .launcherSteadyHover($hovering)
            }
        }
    }
}
extension ButtonStyle where Self == LauncherGlyphButtonStyle {
    package static var launcherGlyph: LauncherGlyphButtonStyle { LauncherGlyphButtonStyle() }
    /// 24×24 信息／说明图标（ⓘ、？）：点按范围比图标大，框向内收 2 pt 不贴旁字
    package static var launcherInfoGlyph: LauncherGlyphButtonStyle { LauncherGlyphButtonStyle(outset: -2) }
    package static func launcherGlyph(outset: CGFloat = 0, tint: Color? = nil, radius: CGFloat = .infinity, fill: Color = LauncherTheme.Colors.hover) -> LauncherGlyphButtonStyle {
        LauncherGlyphButtonStyle(outset: outset, tint: tint, radius: radius, fill: fill)
    }
}

package extension View {
    /// 导航停在这里：共用的焦点框，画在控件外面 `outset`。焦点由外面算好时用（游戏中面板自己管上下左右）
    func launcherFocusRing(_ on: Bool, radius: CGFloat, outset: CGFloat = 0, tint: Color? = nil) -> some View {
        overlay { if on { LauncherFocusRing(radius: radius + outset, tint: tint).padding(-outset) } }
    }
    /// 列和小图标：滑过只加底色，导航只加框
    func launcherHighlight(hovered: Bool, focused: Bool, radius: CGFloat = LauncherTheme.Focus.rowRadius, tint: Color? = nil) -> some View {
        background {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(hovered && !focused ? tint.map(LauncherTheme.Colors.tintHover) ?? LauncherTheme.Colors.hover : .clear)
        }
        .launcherFocusRing(focused, radius: radius, tint: tint)
    }
}

/// ⓘ 按钮本身（图标、点按范围、游标）：启动器各页和游戏中面板共用，说明怎么弹由外面接
package struct LauncherInfoGlyph: View {
    package let lit: Bool
    package let action: () -> Void
    package init(lit: Bool, action: @escaping () -> Void) { self.lit = lit; self.action = action }
    package var body: some View {
        Button(action: action) {
            Image(systemName: "info.circle").font(.system(size: LauncherTheme.IconSize.small, weight: .semibold))
                .foregroundStyle(lit ? LauncherTheme.Colors.text : LauncherTheme.Colors.secondary)
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .controllerButtonStyle(.launcherInfoGlyph)   // 点按范围比图标大，框收紧一点，不贴着旁边的字
    }
}

/// 顶栏与详细记录标题的胶囊文字按钮：平时纯文字，滑过或手柄焦点停在上面自动出现胶囊底；
/// 内置 `PadRingShaped`（正圆胶囊）与焦点监听，调用方不需再写 `controllerRingRadius` 和 `LauncherFocusWatch`
package struct LauncherPillTextButtonStyle: ButtonStyle, PadRingShaped {
    package static let height: CGFloat = 26
    package var padRingRadius: CGFloat { Self.height / 2 }
    package init() {}
    package func makeBody(configuration: Configuration) -> some View { BodyView(configuration: configuration) }

    private struct BodyView: View {
        let configuration: Configuration
        @State private var hovering = false
        var body: some View {
            PadFocusLit(hovered: hovering) { lit in
                configuration.label
                    .font(LauncherTheme.TypeStyle.captionStrong)
                    .foregroundStyle(lit ? LauncherTheme.Colors.text : LauncherTheme.Colors.secondary)
                    .lineLimit(1).fixedSize()
                    .padding(.horizontal, LauncherTheme.Space.small)
                    .frame(height: LauncherPillTextButtonStyle.height)
                    .background(Capsule(style: .circular).fill(configuration.isPressed ? LauncherTheme.Colors.active : lit ? LauncherTheme.Colors.hover : .clear))
                    .contentShape(Rectangle())
                    .onHover { hovering = $0 }
            }
        }
    }
}
extension ButtonStyle where Self == LauncherPillTextButtonStyle {
    package static var launcherPillText: LauncherPillTextButtonStyle { LauncherPillTextButtonStyle() }
}

/// 行尾 24×24 图标按钮样式（文件夹、设置、删除）：内置圆角、外扩与颜色流光，自动响应手柄焦点
package struct LauncherRowIconStyle: ButtonStyle, PadRingShaped {
    package let tint: Color?
    /// 外部额外点亮（如键盘焦点或父行联动）
    package let externalLit: Bool
    package var padRingRadius: CGFloat { LauncherTheme.Radius.small }
    package var padRingOutset: CGFloat { 2 }
    package var padRingTint: Color? { tint }
    package init(tint: Color? = nil, lit: Bool = false) {
        self.tint = tint; self.externalLit = lit
    }
    package func makeBody(configuration: Configuration) -> some View {
        BodyView(configuration: configuration, tint: tint, externalLit: externalLit)
    }

    private struct BodyView: View {
        let configuration: Configuration
        let tint: Color?
        let externalLit: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false
        var body: some View {
            PadFocusLit(hovered: hovering || externalLit) { focusedOrHovered in
                let lit = focusedOrHovered && enabled
                configuration.label.frame(width: 24, height: 24)
                    .foregroundStyle(tint.map { $0.opacity(lit ? 1 : 0.8) } ?? (lit ? LauncherTheme.Colors.text : LauncherTheme.Colors.secondary))
                    .launcherIconFill(RoundedRectangle(cornerRadius: LauncherTheme.Radius.small, style: .continuous), on: lit, pressed: configuration.isPressed, tint: tint)
                    .contentShape(Rectangle())
                    .launcherSteadyHover($hovering)
            }
        }
    }
}

/// 内容重排时行会短暂挪开，鼠标没动也会先报「离开」、十几毫秒后再报「进入」，底色就闪一下。离开要持续一小会儿才算数
private struct LauncherSteadyHover: ViewModifier {
    @Binding var over: Bool
    @State private var leaving: Task<Void, Never>?
    func body(content: Content) -> some View {
        content.onHover { inside in
            leaving?.cancel(); leaving = nil
            if inside { over = true; return }
            leaving = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(80))
                if !Task.isCancelled { over = false }
            }
        }
    }
}
package extension View {
    /// 会淡入淡出的底色用它代替 `onHover`
    func launcherSteadyHover(_ over: Binding<Bool>) -> some View { modifier(LauncherSteadyHover(over: over)) }
}

/// 清单里一行的底：指到或停在这一行时垫一层，左右比文字宽 `Space.small`；`tail` 往右伸到行尾按钮后面
package struct LauncherRowBox: ViewModifier {
    package let height: CGFloat
    package var hoverable = false
    package var lit = false
    package var tail: CGFloat = 0
    @State private var over = false
    package init(height: CGFloat, hoverable: Bool = false, lit: Bool = false, tail: CGFloat = 0) {
        self.height = height; self.hoverable = hoverable; self.lit = lit; self.tail = tail
    }
    package func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: LauncherTheme.Focus.rowRadius, style: .continuous)
        content.frame(maxWidth: .infinity, alignment: .leading).frame(height: height).padding(.horizontal, LauncherTheme.Space.small)
            .background { shape.fill(LauncherTheme.Colors.hover).opacity(lit || over && hoverable ? 1 : 0).animation(.easeOut(duration: 0.14), value: lit || over).padding(.trailing, -tail) }
            .contentShape(shape)
            .launcherSteadyHover($over)
            .padding(.horizontal, -LauncherTheme.Space.small)
    }
}

package extension View {
    /// 与 `LauncherRowBox` 成对使用的焦点框边界：左右各伸出 `Space.small`，右侧再按 `tail` 涵盖行尾按钮
    func launcherRowRingBox(height: CGFloat, tail: CGFloat = 0) -> some View {
        environment(\.padRingBox, PadRingBox(height: height, leading: LauncherTheme.Space.small, trailing: LauncherTheme.Space.small + tail))
    }
}

/// 整列可点、右侧叠放操作按钮的行（如存档里的设备行）：
/// 自动量右侧 `actions` 宽度，让滑过底色和手柄焦点框始终包住整列（含右侧按钮）
package struct LauncherActionRow<Content: View, Actions: View>: View {
    let height: CGFloat
    let id: String
    let gap: CGFloat
    let accessibilityLabel: String
    let accessibilityValue: String
    /// nil = 整列不可点，只展示内容和右侧按钮
    let action: (() -> Void)?
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions
    @State private var tail: CGFloat = 0

    package init(height: CGFloat, id: String, gap: CGFloat = LauncherTheme.Space.small,
                 accessibilityLabel: String, accessibilityValue: String = "",
                 action: (() -> Void)?,
                 @ViewBuilder content: () -> Content,
                 @ViewBuilder actions: () -> Actions) {
        self.height = height
        self.id = id
        self.gap = gap
        self.accessibilityLabel = accessibilityLabel
        self.accessibilityValue = accessibilityValue
        self.action = action
        self.content = content()
        self.actions = actions()
    }

    package var body: some View {
        content
            .frame(height: height)
            .background {
                if let action {
                    Button(action: action) { Color.clear.modifier(LauncherRowBox(height: height, hoverable: true, tail: tail)) }
                        .controllerButtonStyle(.launcherRow)
                        .launcherRowRingBox(height: height, tail: tail)
                        .controllerID(id)
                        .accessibilityLabel(accessibilityLabel)
                        .accessibilityValue(accessibilityValue)
                }
            }
            .safeAreaInset(edge: .trailing, spacing: gap) {
                actions.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { tail = $0 > 0 ? $0 + gap : 0 }
            }
    }
}
