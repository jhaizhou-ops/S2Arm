// S2Arm（不是上游文件）：出包页共用的游戏信息（11-08 维护者）：图标、名称、版本、本体 / 更新 / DLC、原包大小、程序号。
// 所有项都来自游戏库 catalog；没有封面（比如解包好的文件夹）用 S2Arm 自己的图标。
import AppKit
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

/// 游戏封面；没有封面放 S2Arm 图标。
/// 没封面时的透明底白字字标（只放深色底，启动器固定深色）。
enum BrandArt {
    static let wordmark = image("wordmark-transparent")
    static let sGold = image("s-gold")
    /// 只有前面那个图标（字标左边那块方的）
    static let mark: NSImage = {
        guard let whole = wordmark.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return wordmark }
        let side = whole.height
        return whole.cropping(to: CGRect(x: 0, y: 0, width: side, height: side)).map { NSImage(cgImage: $0, size: CGSize(width: side, height: side)) } ?? wordmark
    }()

    /// 应用包里的图。单测和截图不在应用包里跑，调试构建改读源码目录，截图里的图标才和正式版一样
    private static func image(_ name: String) -> NSImage {
        var url = Bundle.main.url(forResource: name, withExtension: "png")
        #if DEBUG
        url = url ?? URL(fileURLWithPath: #filePath).appendingPathComponent("../../../../Branding/\(name).png").standardizedFileURL
        #endif
        return url.flatMap(NSImage.init(contentsOf:)) ?? NSImage()
    }
}

struct GameArtwork: View {
    @ObservedObject var covers: CoverCache
    let cover: String?
    var fetching = false   // 后台正在抓封面：没有图的格子上一道柔光斜斜扫过，和首页背景的 `DriftingGlow.loading` 同一个意思
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        let image = covers.image(cover)
        ZStack {
            LauncherPalette.emptyArt   // 一直垫在下面：封面淡入途中不透出页面背景
            if let image {
                CoverFill(image: image).transition(.opacity.combined(with: .scale(scale: 1.06)))
            } else {
                GeometryReader { g in
                    Image(nsImage: BrandArt.wordmark).resizable().interpolation(.high).scaledToFit()
                        .frame(width: g.size.width * 0.68, height: g.size.height * 0.68)
                        .frame(width: g.size.width, height: g.size.height)
                }
                .transition(.opacity)
                if fetching { ArtworkFetchSweep().transition(.opacity) }
            }
        }
        .clipped()
        .animation(reduceMotion ? nil : .easeOut(duration: 0.5), value: image == nil)   // 封面后到（刚导入、后台抓的横图）时淡入，不突然闪出来
        .accessibilityHidden(true)
    }
}

/// 与背景 `AmbientLight` 完全同一道斜光：同一套非对称高斯曲线（前缘略利、后尾拖长）、同一色温、同一 20° 倾角与窗口坐标
private struct ArtworkFetchSweep: View {
    /// 纹理横向对应背景坐标 `u ∈ [-1.2, +1.2]`（总宽 `2.4 * H`），与背景 `exp(-s*s / (s > 0 ? 0.18 : 0.07))` 逐点一致
    fileprivate static let spanInHeight: CGFloat = 2.4
    @MainActor private static let light: CGImage? = {
        let tint = LauncherPalette.artworkSweep
        let peak = 0.095
        let stops: [Gradient.Stop] = (0...24).map { i in
            let loc = Double(i) / 24.0
            let u = (loc - 0.5) * Double(spanInHeight)   // u < 0 在左（拖尾），u > 0 在右（前缘）
            let s = -u                                   // 同 shader 的 sweep = beam - coord（s > 0 为拖尾）
            let a = exp(-(s * s) / (s > 0 ? 0.18 : 0.07)) * peak
            return .init(color: tint.opacity(a), location: loc)
        }
        let band = LinearGradient(stops: stops, startPoint: .leading, endPoint: .trailing)
        // 旋转 20° 后水平投影会拉长 1/cos(20°)，先按 cos(20°) 收窄，使水平宽度与背景完全 1:1
        return ImageRenderer(content: band.frame(width: 481, height: 1024).rotationEffect(.degrees(20)).frame(width: 512, height: 512).clipped()).cgImage
    }()
    @ObservedObject private var activity = LauncherActivity.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var windowState
    @State private var globalOrigin = CGPoint.zero

    var body: some View {
        if let image = Self.light, !reduceMotion, !LauncherMotion.still {
            SyncedSweepLayer(
                image: image,
                period: AmbientLight.sweepPeriod,
                paused: activity.gameRunning || windowState == .inactive,
                layoutTick: globalOrigin
            )
            .onGeometryChange(for: CGPoint.self) { $0.frame(in: .global).origin } action: { globalOrigin = $0 }
            .allowsHitTesting(false)
        }
    }
}

/// 按缩图在窗口中的真实位置换算背景光束的偏移，让卡片与背景合为同一道穿过整窗的光
private struct SyncedSweepLayer: NSViewRepresentable {
    let image: CGImage
    let period: Double
    let paused: Bool
    let layoutTick: CGPoint
    func makeNSView(context: Context) -> Host { Host(image: image, period: period) }
    func updateNSView(_ view: Host, context: Context) {
        view.paused = paused
        view.syncPosition()
    }

    final class Host: NSView {
        private let period: Double
        private let picture = CALayer()
        private var lastKey = CGRect.zero
        var paused = false { didSet { if paused != oldValue { hold() } } }

        init(image: CGImage, period: Double) {
            self.period = period
            super.init(frame: .zero)
            wantsLayer = true
            layer?.masksToBounds = true
            picture.contents = image
            picture.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull()]
            layer?.addSublayer(picture)
        }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); lastKey = .zero; syncPosition() }
        override func layout() { super.layout(); syncPosition() }

        func syncPosition() {
            guard let window, bounds.width > 0, bounds.height > 0 else { return }
            let winSize = window.contentView?.bounds.size ?? window.frame.size
            guard winSize.width > 0, winSize.height > 0 else { return }
            let centerInWin = convert(CGPoint(x: bounds.midX, y: bounds.midY), to: nil)
            let key = CGRect(x: centerInWin.x.rounded(), y: centerInWin.y.rounded(), width: winSize.width.rounded(), height: winSize.height.rounded())
            guard key != lastKey || picture.animation(forKey: "sweep") == nil else { return }
            lastKey = key

            let W = winSize.width, H = winSize.height
            let uvX = centerInWin.x / W
            let uvY = 1.0 - centerInWin.y / H   // AppKit y 往上，shader uv.y 往下
            let pX = (uvX - 0.5) * (W / H)
            let pY = uvY - 0.5
            let cardCoord = pX + pY * 0.364     // 与 AmbientLight 的 20° 斜率完全一致

            let bandSize = max(max(bounds.width, bounds.height) * 2.0, H * ArtworkFetchSweep.spanInHeight)
            picture.bounds.size = CGSize(width: bandSize, height: bandSize)
            picture.position = CGPoint(x: bounds.midX, y: bounds.midY)

            let fromX = bounds.midX + (-1.8 - cardCoord) * H
            let toX = bounds.midX + (1.8 - cardCoord) * H
            let move = CABasicAnimation(keyPath: "position.x")
            move.fromValue = fromX
            move.toValue = toX
            move.duration = period
            move.repeatCount = .infinity
            move.isRemovedOnCompletion = false
            move.timeOffset = CACurrentMediaTime().truncatingRemainder(dividingBy: period)
            picture.add(move, forKey: "sweep")
            if paused { hold() }
        }

        private func hold() {
            let now = picture.convertTime(CACurrentMediaTime(), from: nil)
            if paused { picture.speed = 0; picture.timeOffset = now }
            else {
                let at = picture.timeOffset
                picture.speed = 1; picture.timeOffset = 0; picture.beginTime = 0
                picture.beginTime = picture.convertTime(CACurrentMediaTime(), from: nil) - at
            }
        }
    }
}

struct GameInfoPanel: View {
    @ObservedObject var covers: CoverCache
    @EnvironmentObject var loc: Localizer
    let game: GameSummary

    private func t(_ id: String) -> String { BackendText.launcherText("export.info." + id, language: loc.lang.sharedCode) }

    private var dlc: String {
        guard game.dlcCount > 0 else { return t("none") }
        // 版本 0 又没显示版本 = DLC 没带版本信息（常见于卡带），只写个数，不写「v0」
        guard let latest = game.packages.filter({ $0.type == "dlc" }).max(by: { $0.version < $1.version }), latest.version > 0 || !latest.display.isEmpty,
              let version = game.version("dlc") else { return t("dlcCount").replacingOccurrences(of: "{0}", with: "\(game.dlcCount)") }
        return t("dlcValue").replacingOccurrences(of: "{0}", with: "\(game.dlcCount)").replacingOccurrences(of: "{1}", with: version)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            GameArtwork(covers: covers, cover: game.cover)
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: LauncherTheme.Radius.card))
                .overlay(RoundedRectangle(cornerRadius: LauncherTheme.Radius.card).strokeBorder(LauncherTheme.Colors.border))
                .launcherArtShadow()
            Text(game.name).font(LauncherTheme.TypeStyle.title).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                row(t("version"), game.display.isEmpty ? (game.version("base") ?? "-") : game.display)
                row(t("base"), game.version("base") ?? "-")
                row(t("update"), game.version("update") ?? t("none"))
                row(t("dlc"), dlc)
                row(t("size"), game.totalBytes > 0 ? ByteCountFormatter.string(fromByteCount: game.totalBytes, countStyle: .file) : "-")
                row(t("program"), game.id, mono: true)
            }
        }
    }

    /// 六行一直都在：不知道的写淡色「-」，玩家看得出是没读到，不是没有这一项
    private func row(_ label: String, _ value: String, mono: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value).font(mono ? LauncherTheme.TypeStyle.pathSmall : LauncherTheme.TypeStyle.detailStrong).monospacedDigit().lineLimit(1).truncationMode(.middle)
                .foregroundStyle(value == "-" ? LauncherTheme.Colors.tertiary : LauncherTheme.Colors.text)
        }
        .padding(.vertical, 6)
        .overlay(alignment: .top) { Rectangle().fill(LauncherTheme.Colors.divider).frame(height: 1) }   // 线在上面：最后一行下面不悬着一条
    }
}

/// 成功的标记：绿色线条勾，出现时轻轻弹一下；不垫底色、不发光
struct SuccessSeal: View {
    @State private var shown = LauncherMotion.still
    var body: some View {
        StatusSeal(symbol: "checkmark", color: LauncherPalette.ready)
            .scaleEffect(shown ? 1 : 0.6).opacity(shown ? 1 : 0)
            .onAppear { withAnimation(.spring(response: 0.45, dampingFraction: 0.7)) { shown = true } }
    }
}
