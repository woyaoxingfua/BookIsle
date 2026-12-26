import SwiftUI

struct OnboardingView: View {
    let onFinish: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page = 0

    private struct Step {
        let icon: String
        let text: String
        init(_ icon: String, _ text: String) { self.icon = icon; self.text = text }
    }

    private struct Slide {
        let section: String
        let title: String
        let steps: [Step]
    }

    private static let slides = [
        Slide(section: "导入", title: "把第一本书放上书架", steps: [
            Step("plus", "轻点书架右上角的加号，从「文件」选择 TXT、EPUB 或 PDF。"),
            Step("ellipsis.circle", "一次导入多本？打开右上角的更多菜单，选择文件夹或 ZIP 压缩包。")
        ]),
        Slide(section: "阅读", title: "调到舒服的字号", steps: [
            Step("hand.tap", "轻点正文中间，呼出工具栏。打开「外观」，调整字号、底色或翻页方式。"),
            Step("list.bullet", "轻点「目录」跳到想读的章节。下次打开书，会回到上次读到的位置。")
        ]),
        Slide(section: "续更", title: "连载更新，接着上次读", steps: [
            Step("doc.badge.plus", "在原书的「书籍信息」里选「用新版 TXT 更新」，选择包含旧章节的完整文件。"),
            Step("books.vertical", "两版都在书架上？到「设置」里的「扫描与合并」核对正文，再决定保留哪版。")
        ]),
        Slide(section: "备份", title: "给书和笔记留个副本", steps: [
            Step("square.and.arrow.up", "书库保存在本机。换机或卸载前，到「设置」导出整库备份，存到其他设备或云盘。"),
            Step("arrow.counterclockwise", "恢复备份会替换当前书库。先保存新设备上已有的书，再选择备份文件。")
        ])
    ]

    private var night: Bool { scheme == .dark }
    private var accent: Color {
        night ? Color(red: 0.58, green: 0.83, blue: 0.74) : Color(red: 0.12, green: 0.33, blue: 0.30)
    }
    private var last: Bool { page == Self.slides.count - 1 }
    private var motion: Animation? { reduceMotion ? nil : .easeInOut(duration: 0.24) }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("书屿", systemImage: "book.closed.fill")
                    .font(.headline).foregroundStyle(accent)
                Spacer()
                if !last {
                    Button("跳过", action: onFinish)
                        .foregroundStyle(.secondary).frame(minHeight: 44)
                        .accessibilityIdentifier("onboarding-skip")
                }
            }
            .frame(minHeight: 44)
            .padding(.horizontal, 26)
            .padding(.top, 8)

            TabView(selection: $page) {
                ForEach(Self.slides.indices, id: \.self) { index in
                    slide(index).tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))

            HStack(spacing: 7) {
                ForEach(Self.slides.indices, id: \.self) { i in
                    Capsule().fill(accent.opacity(page == i ? 1 : 0.19))
                        .frame(width: page == i ? 23 : 7, height: 6)
                }
            }
            .accessibilityHidden(true)
            .padding(.vertical, 16)

            Button {
                if last { onFinish() } else { withAnimation(motion) { page += 1 } }
            } label: {
                HStack {
                    Text(last ? "进入书架" : "下一页")
                    Image(systemName: last ? "books.vertical" : "arrow.right")
                        .accessibilityHidden(true)
                }
                .font(.headline)
                .frame(maxWidth: .infinity).padding(.vertical, 16)
                .foregroundStyle(night ? Color.black : .white)
                .background(accent, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .accessibilityIdentifier(last ? "onboarding-finish" : "onboarding-next")
            .padding(.horizontal, 26).padding(.bottom, 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            LinearGradient(colors: night
                ? [Color(red: 0.09, green: 0.14, blue: 0.14), Color(red: 0.06, green: 0.07, blue: 0.08)]
                : [Color(red: 0.93, green: 0.96, blue: 0.93), Color(red: 0.99, green: 0.98, blue: 0.96)],
                startPoint: .top, endPoint: .bottom).ignoresSafeArea()
        }
    }

    private func slide(_ index: Int) -> some View {
        let item = Self.slides[index]
        return GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    illustration(index)
                        .frame(width: 312, height: 214)
                        .scaleEffect(min(1, max(0.6, (proxy.size.width - 24) / 312)))
                        .frame(maxWidth: .infinity)
                        .accessibilityHidden(true)
                        .padding(.bottom, 30)
                    Text("0\(index + 1)   /   \(item.section)")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(accent)
                    Text(item.title)
                        .font(.title.bold()).fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.top, 8).padding(.bottom, 14)
                    ForEach(item.steps.indices, id: \.self) { n in
                        let step = item.steps[n]
                        HStack(alignment: .top, spacing: 15) {
                            Image(systemName: step.icon)
                                .font(.body.weight(.medium)).foregroundStyle(accent)
                                .frame(width: 28, height: 26).accessibilityHidden(true)
                            Text(step.text).font(.body).lineSpacing(5)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, 12)
                    }
                }
                .frame(maxWidth: 400)
                .padding(.horizontal, 28).padding(.vertical, 12)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    @ViewBuilder private func illustration(_ index: Int) -> some View {
        switch index {
        case 0:
            ZStack {
                cover("飞鸟与花", .botanical, 3).rotationEffect(.degrees(-13)).offset(x: -76, y: 12)
                cover("长夜星河", .aurora, 9).rotationEffect(.degrees(13)).offset(x: 76, y: 12)
                cover("云山纪", .landscape, 0).offset(y: -6)
            }
        case 1:
            VStack(alignment: .leading, spacing: 13) {
                Text("第一章　出发").font(.system(size: 21, weight: .semibold, design: .serif))
                Text("清晨的海风从码头吹过来，带着一点咸味。我们沿着石阶慢慢往前走。")
                    .font(.system(size: 15)).lineSpacing(4)
                Divider()
                HStack {
                    Image(systemName: "list.bullet")
                    Spacer()
                    Image(systemName: "textformat.size")
                        .padding(.horizontal, 18).padding(.vertical, 6)
                        .background(accent.opacity(0.14), in: Capsule())
                    Spacer()
                    Image(systemName: "bookmark")
                }.font(.system(size: 18)).foregroundStyle(accent)
            }
            .padding(20).frame(width: 260)
            .background(.background, in: RoundedRectangle(cornerRadius: 16))
            .shadow(color: .black.opacity(0.09), radius: 14, y: 9)
        case 2:
            HStack(spacing: 14) {
                cover("云山纪", .landscape, 0)
                VStack(alignment: .leading, spacing: 16) {
                    Text("第十七章　归途").foregroundStyle(.secondary)
                    ProgressView(value: 0.94).tint(accent)
                    Label("第十八章　新舟", systemImage: "bookmark.fill")
                        .fontWeight(.semibold).foregroundStyle(accent)
                }.font(.system(size: 14)).frame(width: 145).padding(.vertical, 24)
                    .padding(.horizontal, 12).background(.background, in: RoundedRectangle(cornerRadius: 12))
                    .shadow(color: .black.opacity(0.08), radius: 9, y: 6)
            }
        default:
            ZStack {
                cover("长夜星河", .aurora, 9).rotationEffect(.degrees(-11)).offset(x: -44, y: -9)
                cover("远方来信", .cloth, 5).rotationEffect(.degrees(9)).offset(x: 45, y: -9)
                Label("书库备份.lrbackup", systemImage: "archivebox.fill")
                    .font(.system(size: 17, weight: .semibold)).foregroundStyle(accent)
                    .padding(.horizontal, 22).padding(.vertical, 17)
                    .background(.background, in: RoundedRectangle(cornerRadius: 13))
                    .shadow(color: .black.opacity(0.13), radius: 10, y: 6)
                    .offset(y: 64)
            }
        }
    }

    private func cover(_ title: String, _ template: LibraryCoverRecipe.Template, _ palette: Int) -> some View {
        GuideCover(title: title, template: template, palette: palette, night: night)
            .frame(width: 116, height: 174)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .shadow(color: .black.opacity(0.18), radius: 10, y: 7)
    }
}

private struct GuideCover: View {
    let title: String
    let template: LibraryCoverRecipe.Template
    let palette: Int
    let night: Bool
    @State private var image: UIImage?

    var body: some View {
        Color.secondary.opacity(0.08)
            .overlay {
                if let image { Image(uiImage: image).resizable() }
            }
            .task(id: night) {
                let recipe = LibraryCoverRecipe.generated(hash: "fa16b00c", template: template, palette: palette)
                let sample = await LibraryCoverRenderer.shared.sampleCover(title, recipe: recipe, night: night)
                if !Task.isCancelled { image = sample }
            }
    }
}
