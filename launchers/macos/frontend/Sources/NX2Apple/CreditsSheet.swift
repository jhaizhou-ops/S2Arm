// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 致谢卡：顶栏「致谢名单」打开。界面作者四位，下面是全部贡献者的头像（开过 PR 的在前，只提过 Issue 的在后，段内按首次贡献时间）。
//   名单是随包带的 contributors.json（tools/thanks_list.py 发版前更新），不查 GitHub；头像等卡片打开、滚到才从 GitHub 取，取不到就显示首字母
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

struct Contributor: Decodable, Identifiable {
    let login: String
    /// 显示名：账号名不宜明文显示的已打码
    let name: String
    let pr: Bool
    var id: String { login }

    private struct File: Decodable { let people: [Contributor] }
    static let all: [Contributor] = {
        var url = Bundle.main.url(forResource: "contributors", withExtension: "json")
        #if DEBUG
        url = url ?? URL(fileURLWithPath: #filePath).appendingPathComponent("../../../../Branding/contributors.json").standardizedFileURL
        #endif
        return url.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(File.self, from: $0) }?.people ?? []
    }()
}

struct CreditsSheet: View {
    @EnvironmentObject var loc: Localizer
    @Environment(\.dismiss) private var dismiss
    @Environment(\.padControls) private var padControls
    var people = Contributor.all
    /// 离屏截图测试关掉：不连网，全部显示首字母
    var loadsAvatars = true

    /// 界面作者：名字、头像用哪个账号的、点了去哪
    static let authors: [(name: String, login: String, link: String)] = [
        ("NX2Apple", "LNPANDY", "https://github.com/LNPANDY/NX2Apple"), ("SkyRiN", "realskyrin", "https://x.com/skyrin1008"),
        ("shenxianmq", "shenxianmq", "https://github.com/shenxianmq"), ("nevenhsu", "nevenhsu", "https://github.com/nevenhsu")]
    private static let columns = 13

    var body: some View {
        VStack(spacing: 0) {
            header
            LauncherSheetRule()
            wall
            LauncherSheetFooter {
                Spacer(minLength: 0)
                Button(loc.t("action.close"), icon: "xmark") { dismiss() }.controllerButtonStyle(LauncherSecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction).controllerID("credits.close").controllerShortcut(.rightTrigger, .back)
            }
        }
        .onExitCommand { dismiss() }
        .launcherSheet(.form)
        .accessibilityIdentifier("credits.sheet")
    }

    private var header: some View {
        VStack(spacing: 0) {
            Image(nsImage: BrandArt.wordmark).resizable().interpolation(.high).scaledToFit().frame(height: 44).accessibilityLabel("S2Arm")
            Text(verbatim: LauncherView.displayVersion).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.secondary).monospacedDigit().textSelection(.enabled)
                .padding(.top, LauncherTheme.Space.small)
            Text(loc.t("credits.thanks")).font(LauncherTheme.TypeStyle.body).multilineTextAlignment(.center).launcherWrap().padding(.top, LauncherTheme.Space.large)
            Text(loc.t("credits.interface")).font(LauncherTheme.TypeStyle.captionStrong).foregroundStyle(LauncherTheme.Colors.secondary).padding(.top, LauncherTheme.Space.section)
                .accessibilityAddTraits(.isHeader)
            HStack(alignment: .top, spacing: 0) {
                ForEach(Self.authors, id: \.login) { author in
                    Button { open(author.link) } label: {
                        VStack(spacing: LauncherTheme.Space.small) {
                            ContributorAvatar(login: author.login, name: author.name, loads: loadsAvatars)
                            Text(verbatim: author.name).font(LauncherTheme.TypeStyle.detailStrong).lineLimit(1)
                        }
                        .padding(LauncherTheme.Space.small).contentShape(Rectangle())
                    }
                    .controllerButtonStyle(.launcherSteady).controllerRingRadius(LauncherTheme.Metrics.controlRadius).controllerID("credits.author." + author.login)
                    .frame(width: 124)
                }
            }
            .padding(.top, LauncherTheme.Space.small)
        }
        .padding(.horizontal, LauncherTheme.Space.page).padding(.top, LauncherTheme.Space.page).padding(.bottom, LauncherTheme.Space.large)
        .frame(maxWidth: .infinity)
    }

    private var wall: some View {
        let code = people.filter(\.pr), reports = people.filter { !$0.pr }
        return ScrollViewReader { proxy in
            LauncherSheetScroll {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: Self.columns), spacing: LauncherTheme.Space.medium) {
                    section("credits.code", code)
                    section("credits.reports", reports)
                }
            }
            // 只有滚到附近的才在画面里：停到一个人身上时把他下面、上面那一排也带进来，方向键才走得下去
            .background {
                if let navigation = padControls as? LauncherPadNavigation {
                    Color.clear.onReceive(navigation.$focusedID) { id in
                        guard let id, id.hasPrefix(Self.prefix) else { return }
                        let login = String(id.dropFirst(Self.prefix.count))
                        for group in [code, reports] {
                            guard let at = group.firstIndex(where: { $0.login == login }) else { continue }
                            proxy.scrollTo(group[max(0, at - Self.columns)].login)
                            proxy.scrollTo(group[min(group.count - 1, at + Self.columns)].login)
                        }
                    }
                }
            }
        }
    }

    private static let prefix = "credits.person."

    private func section(_ key: String, _ group: [Contributor]) -> some View {
        Section {
            ForEach(group) { person in
                Button { open("https://github.com/" + person.login) } label: { ContributorAvatar(login: person.login, name: person.name, loads: loadsAvatars) }
                    .controllerButtonStyle(.launcherSteady).controllerRingRadius(20, outset: 2)
                    .controllerID(Self.prefix + person.login).modifier(LauncherFocusTooltip(text: person.name, id: Self.prefix + person.login))
                    .accessibilityLabel(person.name).id(person.login)
            }
        } header: {
            HStack(spacing: LauncherTheme.Space.small) {
                Text(loc.t(key)).font(LauncherTheme.TypeStyle.captionStrong).foregroundStyle(LauncherTheme.Colors.secondary)
                LauncherBadge("\(group.count)", foreground: LauncherTheme.Colors.secondary, border: .clear, font: LauncherTheme.TypeStyle.captionStrong, horizontalPadding: 8, height: 18)
                Spacer(minLength: 0)
            }
            .padding(.top, key == "credits.reports" ? LauncherTheme.Space.medium : 0)
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
        }
    }

    private func open(_ link: String) { if let url = URL(string: link) { NSWorkspace.shared.open(url) } }
}

/// 36 的圆头像；没取到（没网、账号没了）就是首字母，不报错
private struct ContributorAvatar: View {
    let login: String, name: String
    let loads: Bool

    var body: some View {
        ZStack {
            Circle().fill(LauncherTheme.Colors.control)
            Text(verbatim: name.prefix(1).uppercased()).font(LauncherTheme.TypeStyle.detailStrong).foregroundStyle(LauncherTheme.Colors.secondary).accessibilityHidden(true)
            if loads {
                AsyncImage(url: URL(string: "https://github.com/\(login).png?size=72")) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() }
                }
                .accessibilityHidden(true)
            }
        }
        .frame(width: 36, height: 36).clipShape(Circle())
    }
}

/// 顶栏的文字按钮：平时纯文字，滑过才有底色
struct TopBarTextButtonStyle: ButtonStyle {
    @State private var hovering = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(LauncherTheme.TypeStyle.captionStrong).foregroundStyle(hovering ? LauncherTheme.Colors.text : LauncherTheme.Colors.secondary)
            .lineLimit(1).fixedSize().padding(.horizontal, LauncherTheme.Space.small).frame(height: 24)
            .background(RoundedRectangle(cornerRadius: LauncherTheme.Radius.small, style: .continuous).fill(configuration.isPressed ? LauncherTheme.Colors.active : hovering ? LauncherTheme.Colors.hover : .clear))
            .contentShape(Rectangle()).onHover { hovering = $0 }
    }
}
