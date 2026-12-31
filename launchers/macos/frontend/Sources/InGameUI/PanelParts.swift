// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import SwiftUI
import NXLauncher

enum PanelMetrics {
    static let inset: CGFloat = 20, header: CGFloat = 53, footer: CGFloat = 52
    static let radius = LauncherTheme.Metrics.cardRadius
    /// 单行 / 两行的条目，加上和下一行之间的 2
    static let row: CGFloat = 40, tallRow: CGFloat = 54, gap: CGFloat = 2, group: CGFloat = 12
}

/// 面板的壳：标题和状态、中间的内容、底栏的按键提示和关闭，浮在上面的小消息和悬停提示
struct PanelFrame<Content: View, Extra: View>: View {
    @ObservedObject var model: PanelModel
    let title: String
    let status: PanelStatus
    let busy: Bool
    /// 提示放在行的上方时不能高过这里（内容区顶部算起）
    var tipTop: CGFloat = 0
    /// 上面有确认弹窗：底栏跟着压暗，只留按键提示
    var dimmed = false
    /// 标题下面接着分页：两者靠近一点
    var tabbed = false
    let hints: [(String, String)]
    @ViewBuilder let content: Content
    /// 内容和底栏之间的一段（金手指的说明），自己带分隔线
    @ViewBuilder let extra: Extra

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: LauncherTheme.Space.small) {
                Text(title).font(LauncherTheme.TypeStyle.panelTitle).launcherProcessing(busy, idle: LauncherTheme.Colors.text).lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                if busy { LauncherSpinner(size: 14) }
                Spacer(minLength: LauncherTheme.Space.small)
                if !status.text.isEmpty {
                    HStack(spacing: 6) {
                        if status.dot { Circle().fill(status.tone.color).frame(width: 8, height: 8) }
                        Text(status.text).font(LauncherTheme.TypeStyle.detail).foregroundStyle(status.tone.color).lineLimit(1)
                    }
                    .layoutPriority(1).accessibilityElement(children: .combine).accessibilityIdentifier("ingame.status")
                }
            }
            .padding(.horizontal, PanelMetrics.inset).frame(height: PanelMetrics.header).padding(.bottom, tabbed ? -10 : 0)
            VStack(spacing: 0) { content }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .bottom) { toast }
            extra
            Rectangle().fill(LauncherTheme.Colors.divider).frame(height: 1)
            HStack(spacing: LauncherTheme.Space.medium) {
                ForEach(hints, id: \.0) { key, label in
                    if let symbol = model.glyphs[key] {
                        HStack(spacing: LauncherTheme.Space.xSmall) {
                            PadGlyph(symbol).font(.system(size: LauncherTheme.IconSize.row)).foregroundStyle(LauncherTheme.Colors.text).opacity(0.8)
                            Text(label).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.secondary).lineLimit(1)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                Spacer(minLength: 0)
                Button(action: model.close) { Label(model.text("ingame.close", "Close"), systemImage: LauncherIcon.close) }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle()).fixedSize()
                    .launcherFocusRing(model.focused("close"), radius: LauncherTheme.Radius.control)
                    .accessibilityIdentifier("ingame.close").opacity(dimmed ? 0.5 : 1).disabled(dimmed)
            }
            .padding(.horizontal, PanelMetrics.inset).frame(height: PanelMetrics.footer)
            .background(.black.opacity(dimmed ? 0.5 : 0))
        }
        .coordinateSpace(name: "panel")
        .overlayPreferenceValue(PanelTipKey.self) { tip in
            GeometryReader { area in
                if let tip { PanelTipView(tip: tip, anchor: area[tip.anchor], top: PanelMetrics.header + tipTop, area: area.size) }
            }
            .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .launcherFloatingSurface(radius: PanelMetrics.radius)
        .background { RoundedRectangle(cornerRadius: PanelMetrics.radius, style: .continuous).fill(LauncherPalette.floating.opacity(0.3)) }
        .clipShape(RoundedRectangle(cornerRadius: PanelMetrics.radius, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: PanelMetrics.radius, style: .continuous).strokeBorder(LauncherTheme.Colors.border).allowsHitTesting(false) }
        .onContinuousHover { if case .active = $0 { model.pointed() } }
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder private var toast: some View {
        if let toast = model.toast {
            HStack(spacing: 0) {
                Capsule(style: .circular).fill(toast.tone.color).frame(width: 3).padding(.vertical, 1)
                VStack(alignment: .leading, spacing: 4) {
                    Text(toast.title).font(LauncherTheme.TypeStyle.detailStrong).foregroundStyle(LauncherTheme.Colors.text)
                    if !toast.detail.isEmpty { Text(toast.detail).font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherTheme.Colors.secondary) }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, LauncherTheme.Space.large).padding(.vertical, LauncherTheme.Space.small)
                Spacer(minLength: LauncherTheme.Space.small)
                PanelGlyphButton(symbol: LauncherIcon.close, label: model.text("ingame.dismiss", "Dismiss"), focused: false) { model.toast = nil }.padding(.trailing, 4)
            }
            .fixedSize(horizontal: false, vertical: true)
            .background { RoundedRectangle(cornerRadius: LauncherTheme.Radius.control, style: .continuous).fill(LauncherPalette.floating.opacity(0.55)) }
            .launcherFloatingSurface(radius: LauncherTheme.Radius.control)
            .clipShape(RoundedRectangle(cornerRadius: LauncherTheme.Radius.control, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: LauncherTheme.Radius.control, style: .continuous).strokeBorder(LauncherTheme.Colors.border).allowsHitTesting(false) }
            .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
            .padding(.horizontal, PanelMetrics.inset).padding(.bottom, LauncherTheme.Space.medium)
            .transition(.opacity).accessibilityIdentifier("ingame.toast")
        }
    }
}

extension View {
    /// 滑过或导航停在上面时，在面板里浮出一块说明（放不下的全名、ⓘ）
    func panelTip(_ shown: Bool, _ content: LauncherTipContent, leading: CGFloat = 0, below: Bool = false) -> some View {
        anchorPreference(key: PanelTipKey.self, value: .bounds) { shown ? PanelTip(anchor: $0, content: content, leading: leading, below: below) : nil }
    }
}

struct PanelTip { let anchor: Anchor<CGRect>, content: LauncherTipContent, leading: CGFloat, below: Bool }
struct PanelTipKey: PreferenceKey {
    static var defaultValue: PanelTip? { nil }
    static func reduce(value: inout PanelTip?, nextValue: () -> PanelTip?) { value = value ?? nextValue() }
}
/// 放在那一行的上方；会盖到上面的搜索框时改到下方
private struct PanelTipView: View {
    let tip: PanelTip, anchor: CGRect, top: CGFloat, area: CGSize
    var body: some View {
        let width = min(320, area.width - PanelMetrics.inset * 2) - 28
        ViewThatFits(in: .horizontal) {
            LauncherTipView(content: tip.content).fixedSize()
            LauncherTipView(content: tip.content).frame(width: width, alignment: .leading)
        }
        .frame(maxWidth: width, alignment: .leading).fixedSize()
        .padding(.horizontal, LauncherTheme.Space.medium).padding(.vertical, 12)
        .background { RoundedRectangle(cornerRadius: LauncherTheme.Radius.control, style: .continuous).fill(LauncherPalette.floating.opacity(0.55)) }
        .launcherFloatingSurface(radius: LauncherTheme.Radius.control)
        .overlay { RoundedRectangle(cornerRadius: LauncherTheme.Radius.control, style: .continuous).strokeBorder(LauncherTheme.Colors.border) }
        .shadow(color: .black.opacity(0.35), radius: 12, y: 5)
        .alignmentGuide(.leading) { size in -max(8, min(anchor.minX + tip.leading, area.width - size.width - 8)) }
        .alignmentGuide(.top) { size in
            let above = anchor.minY - 8 - size.height
            return -(above >= top && !tip.below ? above : min(anchor.maxY + 8, area.height - size.height - 8))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityHidden(true)
    }
}

/// 只有图标的小按钮（清除、删除）
struct PanelGlyphButton: View {
    let symbol: String, label: String, focused: Bool
    var tint: Color? = nil
    let action: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: LauncherTheme.IconSize.button, weight: .medium)).foregroundStyle(tint ?? LauncherTheme.Colors.text)
                .frame(width: 28, height: 28)
                .launcherHighlight(hovered: hovered, focused: focused, tint: tint)
                .contentShape(Rectangle())
        }
        .controllerButtonStyle(.launcherSteady)
        .onHover { hovered = $0 }
        .accessibilityLabel(label)
    }
}

/// ⓘ：滑过自动显示；导航停上去不自动开，按确认打开，再按一次或移开收起
struct PanelInfo: View {
    @ObservedObject var model: PanelModel
    let content: LauncherTipContent, id: String
    var leading: CGFloat = 0
    /// 提示放在下方（上方是标题栏）
    var below = false
    @State private var hovered = false
    var body: some View {
        let nav = model.focused("info"), over = hovered && !model.navigating
        LauncherInfoGlyph(lit: over || nav) {}
            .launcherHighlight(hovered: over, focused: nav, radius: 12)
            .onHover { hovered = $0 }
            .panelTip(over || (nav && model.tipOpen), content, leading: leading, below: below)
            .accessibilityElement().accessibilityLabel(content.text).accessibilityIdentifier(id)
    }
}

/// 一行放不下就在尾端省略，并告诉外面（才需要出全名提示）
struct PanelLineText: View {
    let text: String, font: Font, color: Color
    /// 只在滑过 / 导航停在这一行时量，平常不多花一份排版
    let measure: Bool
    @Binding var cut: Bool
    var body: some View {
        Text(text).font(font).foregroundStyle(color).lineLimit(1).truncationMode(.tail)
            .background {
                if measure {
                    GeometryReader { seen in
                        Text(text).font(font).lineLimit(1).fixedSize().hidden()
                            .background { GeometryReader { full in
                                let short = full.size.width > seen.size.width + 0.5
                                Color.clear.onAppear { cut = short }.onChange(of: short) { cut = $0 }
                            } }
                    }
                    .accessibilityHidden(true)
                }
            }
    }
}

struct PanelGroupTitle<Side: View>: View {
    let title: String
    var count: Int? = nil
    var note = ""
    var noteColor = LauncherTheme.Colors.tertiary
    @ViewBuilder let side: Side
    var body: some View {
        HStack(spacing: LauncherTheme.Space.small) {
            Text(title).font(LauncherTheme.TypeStyle.captionStrong).foregroundStyle(LauncherTheme.Colors.secondary).lineLimit(1).truncationMode(.middle)
                .accessibilityAddTraits(.isHeader)
            if let count { Text(String(count)).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.tertiary) }
            if !note.isEmpty { Text(note).font(LauncherTheme.TypeStyle.caption).foregroundStyle(noteColor).lineLimit(1).layoutPriority(1) }
            Spacer(minLength: 0)
            side
        }
        .padding(.horizontal, LauncherTheme.Metrics.rowInset)
    }
}

/// 列表空着时中间的两行字
struct PanelEmpty: View {
    let symbol: String, title: String, detail: String
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: LauncherTheme.IconSize.status)).foregroundStyle(LauncherTheme.Colors.tertiary).frame(height: 28)
            Text(title).font(LauncherTheme.TypeStyle.section).foregroundStyle(LauncherTheme.Colors.text)
            Text(detail).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.secondary)
        }
        .multilineTextAlignment(.center).padding(.horizontal, PanelMetrics.inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityElement(children: .combine)
    }
}

/// 固定行高的列表：右边细滚动条，还有内容的那一边淡出
struct PanelList<L: PanelLine, Row: View>: View {
    let lines: [L]
    let scroller: PanelScroller
    @ViewBuilder let row: (L) -> Row
    var body: some View {
        LauncherScroll(bar: true) {
            LazyVStack(spacing: 0) { ForEach(lines) { line in row(line).frame(height: line.height, alignment: .top) } }
                .padding(.horizontal, PanelMetrics.inset).padding(.bottom, LauncherTheme.Space.medium)
                .background { PanelScrollProbe(scroller: scroller) }
        }
    }
}

/// 滑过时出说明的控件。导航停上去不自动出：底部的按键提示已经写了确认键做什么
struct PanelTipped<Content: View>: View {
    let content: LauncherTipContent
    var plain = false
    @ViewBuilder let control: Content
    @State private var hovered = false
    var body: some View {
        control.onHover { hovered = $0 }.panelTip(hovered, plain ? LauncherTipContent(name: content.points?.first ?? "", points: []) : content)
    }
}
