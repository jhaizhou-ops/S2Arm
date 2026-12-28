// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 致谢名单的滚动区：像片尾字幕一样自己慢慢往上走，到底空一段接回开头，不断循环。
//   名单排成很多轮的高度，只摆画面附近的几排；自己走的时候一直待在中间那一轮，滚轮往上往下都有足够的余地
import SwiftUI
import NXCore
import NXModel
import NXLauncher

/// 一排：分段标题，或最多一排的头像。`y` 从这一轮的开头算起
struct CreditsRow: Equatable {
    enum Content: Equatable { case title(key: String, count: Int), people([CreditsPerson]) }
    var y: CGFloat = 0
    let content: Content
    func holds(_ id: String) -> Bool { if case .people(let people) = content { return people.contains { $0.id == id } } else { return false } }
}

/// 名单上的一个头像：名字、头像用哪个账号的、点了去哪；`id` 是导航用的编号
struct CreditsPerson: Equatable, Identifiable {
    let id: String, name: String, login: String, link: String
}

/// 量好每一排的位置，管自动滚动：什么时候走、走多快、走到底怎么接回来
@MainActor final class CreditsWheel: ObservableObject {
    static let columns = 13, cycles = 40, home = 20
    /// 走一轮的秒数；刚打开、停手之后各等多久
    static let lap = 120.0, startDelay = 2.0, resumeDelay = 3.0
    private static let title: CGFloat = 33, line: CGFloat = 48, avatar: CGFloat = 36, sectionGap: CGFloat = 29, top: CGFloat = 20, tail: CGFloat = 40
    /// 画面上下各多摆这么高：方向键要先看得到下一排在哪
    private static let margin: CGFloat = 240

    let rows: [CreditsRow]
    let period: CGFloat
    /// 现在摆出来的几排，跨轮连着编号
    @Published private(set) var span: Range<Int>
    /// 方向键只在这一轮里走，走到最后一排就停。nil = 摆出来的都能走到（没停在头像上时，接缝经过不用整批重建）
    @Published private(set) var cycle: Int?
    /// 上缘淡出几成：停在开头时标题是完整的。每一格都会变，单独放，不带着整面名单重算
    let edge = CreditsEdge()

    var moves = true
    var hovered: String?, asking = false
    /// 导航停在谁身上
    var focused: String? {
        didSet {
            guard focused != oldValue else { return }
            if let focused, let index = span.first(where: { rows[$0 % rows.count].holds(focused) && (cycle == nil || $0 / rows.count == cycle) }) { cycle = index / rows.count }
            else if focused == nil { cycle = short ? Self.home : nil; update() }
        }
    }
    private var held: Bool { hovered != nil || asking || focused != nil }
    /// 一轮比画面长不了多少：同一个人会同时出现两次
    private var short: Bool { period <= 2000 }

    private weak var scroll: NSScrollView?
    private var observers: [NSObjectProtocol] = []
    private var placed = false
    private var position: CGFloat = 0
    private var resume = 0.0, previous = 0.0

    init(_ sections: [(key: String, people: [CreditsPerson])]) {
        var rows: [CreditsRow] = [], y = Self.top
        for section in sections where !section.people.isEmpty {
            if !rows.isEmpty { y += Self.sectionGap - (Self.line - Self.avatar) }
            rows.append(CreditsRow(y: y, content: .title(key: section.key, count: section.people.count))); y += Self.title
            for start in stride(from: 0, to: section.people.count, by: Self.columns) {
                rows.append(CreditsRow(y: y, content: .people(Array(section.people[start ..< min(start + Self.columns, section.people.count)])))); y += Self.line
            }
        }
        self.rows = rows
        period = y - (Self.line - Self.avatar) + Self.tail
        span = Self.home * rows.count ..< Self.home * rows.count + min(rows.count, 16)
        if short { cycle = Self.home }
    }

    var height: CGFloat { period * CGFloat(Self.cycles) }
    func y(_ index: Int) -> CGFloat { rows.isEmpty ? 0 : CGFloat(index / rows.count) * period + (index % rows.count == 0 ? 0 : rows[index % rows.count].y) }
    /// 这一排占到下一排开头；每轮第一排连上面的空白一起算
    func slot(_ index: Int) -> CGFloat { y(index + 1) - y(index) }
    func inset(_ index: Int) -> CGFloat { index % rows.count == 0 ? Self.top : 0 }
    /// 一轮比画面长得多时用轮内的编号：挪回中间那一轮，画面上的头像还是原来那几个，不重建
    func identity(_ index: Int) -> Int { short ? index : index % rows.count }

    func attach(_ view: NSScrollView) {
        guard scroll !== view else { return }
        detach(); scroll = view; placed = false
        view.identifier = .launcherEndlessScroll
        view.contentView.postsBoundsChangedNotifications = true
        view.documentView?.postsFrameChangedNotifications = true
        for (name, object) in [(NSView.boundsDidChangeNotification, view.contentView), (NSView.frameDidChangeNotification, view.documentView)] {
            guard let object else { continue }
            observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) { [weak self] _ in MainActor.assumeIsolated {
                // 排版途中改位置会撞上 SwiftUI 自己的更新，等这一轮排完
                if name == NSView.frameDidChangeNotification { DispatchQueue.main.async { self?.update() } } else { self?.update() }
            } })
        }
        for name in [NSScrollView.willStartLiveScrollNotification, NSScrollView.didLiveScrollNotification, NSScrollView.didEndLiveScrollNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: view, queue: nil) { [weak self] _ in MainActor.assumeIsolated { self?.yield() } })
        }
        DispatchQueue.main.async { [weak self] in self?.update() }
    }
    /// 滚轮、触控板一动就让开：滚得再慢也不会被自动滚动盖掉
    private func yield() {
        position = scroll?.contentView.bounds.minY ?? position
        resume = max(resume, ProcessInfo.processInfo.systemUptime + Self.resumeDelay)
    }
    func detach() { for observer in observers { NotificationCenter.default.removeObserver(observer) }; observers = []; scroll = nil }

    private func move(to y: CGFloat) {
        guard let scroll else { return }
        position = y
        scroll.contentView.scroll(to: CGPoint(x: 0, y: y)); scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func update() {
        guard let clip = scroll?.contentView, let document = scroll?.documentView, !rows.isEmpty, document.frame.height >= height - 1, clip.bounds.height > 0 else { return }
        if !placed { placed = true; resume = ProcessInfo.processInfo.systemUptime + Self.startDelay; move(to: CGFloat(Self.home) * period) }
        let y = clip.bounds.minY, bottom = clip.bounds.maxY + Self.margin
        var first = max(0, Int((y - Self.margin) / period)) * rows.count
        while first + 1 < Self.cycles * rows.count, self.y(first + 1) <= y - Self.margin { first += 1 }
        var end = first + 1
        while end < Self.cycles * rows.count, self.y(end) < bottom { end += 1 }
        if span != first ..< end { span = first ..< end }
        if short, focused == nil {
            let middle = min(Self.cycles - 1, max(0, Int(clip.bounds.midY / period)))
            if cycle != middle { cycle = middle }
        }
        let into = y - (y / period).rounded(.down) * period, shown = min(1, min(into, period - into) / 40)
        if edge.fade != shown { edge.fade = shown }
    }

    /// 每一帧叫一次。位置不是自己上次放的，就是有人在动（右摇杆、方向键）：停手后再等一会儿才接着走
    func tick(_ now: Double) {
        defer { previous = now }
        guard placed, let clip = scroll?.contentView else { return }
        let y = clip.bounds.minY
        if held || abs(y - position) > 0.5 { position = y; resume = max(resume, now + Self.resumeDelay) }
        guard moves, now >= resume else { return }
        var next = position + period / Self.lap * min(0.1, max(0, now - previous))
        next += (CGFloat(Self.home) - (next / period).rounded(.down)) * period
        move(to: next)
    }
}

@MainActor final class CreditsEdge: ObservableObject { @Published fileprivate(set) var fade: CGFloat = 0 }

extension NSUserInterfaceItemIdentifier {
    /// 不画滚动条、首尾相接的滚动区：手柄右摇杆照样能滚，方向键走到头就停、不带着画面滚
    static let launcherEndlessScroll = NSUserInterfaceItemIdentifier("launcher.scroll.endless")
}

/// 找到外面的滚动区交给 `CreditsWheel`，再按屏幕刷新率报时
struct CreditsWheelDriver: NSViewRepresentable {
    let wheel: CreditsWheel
    final class Probe: NSView {
        weak var wheel: CreditsWheel?
        private var stop: (() -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop?(); stop = nil
            guard window != nil else { wheel?.detach(); return }
            if let scroll = enclosingScrollView { wheel?.attach(scroll) }
            if #available(macOS 14.0, *) {   // 更旧的系统不自动走，照样能手动滚
                let link = displayLink(target: self, selector: #selector(step)); link.add(to: .main, forMode: .common); stop = { link.invalidate() }
            }
        }
        @objc private func step() { wheel?.tick(ProcessInfo.processInfo.systemUptime) }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Probe { let view = Probe(); view.wheel = wheel; return view }
    func updateNSView(_ view: Probe, context: Context) {}
}

struct CreditsWall: View {
    @Environment(\.padControls) private var padControls
    @ObservedObject var wheel: CreditsWheel
    let open: (CreditsPerson) -> Void

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                Color.clear.frame(height: wheel.y(wheel.span.lowerBound))
                ForEach(wheel.span.map { (id: wheel.identity($0), index: $0) }, id: \.id) { item in
                    CreditsRowView(row: wheel.rows[item.index % wheel.rows.count], current: wheel.cycle.map { $0 == item.index / wheel.rows.count } ?? true, wheel: wheel, open: open).equatable()
                        .padding(.top, wheel.inset(item.index)).frame(maxWidth: .infinity, alignment: .topLeading).frame(height: wheel.slot(item.index), alignment: .top)
                }
            }
            .padding(.horizontal, LauncherTheme.Space.page)
            .frame(height: wheel.height, alignment: .top)
            .background(CreditsWheelDriver(wheel: wheel))
        }
        .mask {
            VStack(spacing: 0) {
                CreditsEdgeFade(edge: wheel.edge).frame(height: 40)
                Rectangle()
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 40)
            }
        }
        .background {
            if let navigation = padControls as? LauncherPadNavigation {
                Color.clear.onReceive(navigation.$focusedID.combineLatest(navigation.$visible)) { id, visible in
                    wheel.focused = visible && id?.hasPrefix(CreditsSheet.personPrefix) == true ? id : nil
                }
            }
        }
    }
}

private struct CreditsEdgeFade: View {
    @ObservedObject var edge: CreditsEdge
    var body: some View { LinearGradient(colors: [.black.opacity(1 - edge.fade), .black], startPoint: .top, endPoint: .bottom) }
}

/// 一排。内容没变就不重算：滚动时每换一排，只建新露出来的那一排
private struct CreditsRowView: View, Equatable {
    @EnvironmentObject var loc: Localizer
    let row: CreditsRow, current: Bool
    let wheel: CreditsWheel
    let open: (CreditsPerson) -> Void
    nonisolated static func == (a: Self, b: Self) -> Bool { a.row == b.row && a.current == b.current }

    var body: some View {
        switch row.content {
        case .title(let key, let count):
            HStack(spacing: LauncherTheme.Space.small) {
                Text(loc.t(key)).font(LauncherTheme.TypeStyle.captionStrong).foregroundStyle(LauncherTheme.Colors.secondary)
                LauncherBadge("\(count)", foreground: LauncherTheme.Colors.secondary, border: .clear, font: LauncherTheme.TypeStyle.captionStrong, horizontalPadding: 8, height: 18)
            }
            .frame(height: 18).accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader).accessibilityHidden(!current)
        case .people(let people):
            HStack(spacing: 0) {
                ForEach(0 ..< CreditsWheel.columns, id: \.self) { column in
                    Group { if people.indices.contains(column) { avatar(people[column], current: current) } else { Color.clear.frame(height: 1) } }.frame(maxWidth: .infinity)
                }
            }
        }
    }

    @ViewBuilder private func avatar(_ person: CreditsPerson, current: Bool) -> some View {
        let button = Button { open(person) } label: { ContributorAvatar(login: person.login, name: person.name) }
        Group {
            if current {
                button.controllerButtonStyle(.launcherSteady).controllerRingRadius(20, outset: 2).controllerID(person.id)
                    .modifier(LauncherFocusTooltip(text: person.name, id: person.id)).accessibilityLabel(person.name)
            } else {
                button.buttonStyle(.launcherSteady).focusable(false).launcherHandCursor().launcherTooltip(person.name, placement: .above).accessibilityHidden(true)
            }
        }
        .onHover { if $0 { wheel.hovered = person.id } else if wheel.hovered == person.id { wheel.hovered = nil } }
        .onDisappear { if wheel.hovered == person.id { wheel.hovered = nil } }
    }
}

/// 圆头像：随包带的图；没有（账号没了）就是首字母
struct ContributorAvatar: View {
    let login: String, name: String
    private static let images = NSCache<NSString, NSImage>()
    static func image(_ login: String) -> NSImage? {
        let file = login.lowercased()
        if let known = images.object(forKey: file as NSString) { return known }
        var url = Bundle.main.url(forResource: file, withExtension: "jpg", subdirectory: "avatars")
        #if DEBUG
        url = url ?? URL(fileURLWithPath: #filePath).appendingPathComponent("../../../../Branding/avatars/\(file).jpg").standardizedFileURL
        #endif
        guard let image = url.flatMap({ NSImage(contentsOf: $0) }) else { return nil }
        images.setObject(image, forKey: file as NSString)
        return image
    }

    var body: some View {
        ZStack {
            Circle().fill(LauncherTheme.Colors.control)
            if let image = Self.image(login) { Image(nsImage: image).resizable().interpolation(.high).scaledToFill().accessibilityHidden(true) }
            else { Text(verbatim: name.prefix(1).uppercased()).font(LauncherTheme.TypeStyle.detailStrong).foregroundStyle(LauncherTheme.Colors.secondary).accessibilityHidden(true) }
        }
        .frame(width: 36, height: 36).clipShape(Circle())
    }
}
