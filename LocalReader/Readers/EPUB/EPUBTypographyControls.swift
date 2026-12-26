import SwiftUI

struct EPUBTypographyControls: View {
    let inherited: ReaderPreferences
    @Binding var selection: EPUBTypography?

    private var effective: EPUBTypography {
        selection ?? EPUBTypography(inheriting: inherited)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("EPUB 正文排版")
                    .font(.headline)
                Spacer()
                Menu {
                    ForEach(EPUBTypography.Preset.allCases, id: \.self) { choice in
                        Button {
                            selection = effective.selecting(choice)
                        } label: {
                            if selection?.preset == choice {
                                Label(choice.title, systemImage: "checkmark")
                            } else {
                                Text(choice.title)
                            }
                        }
                        .accessibilityIdentifier("epub-preset-\(choice.rawValue)")
                    }
                    Divider()
                    Button("恢复跟随 TXT") {
                        selection = nil
                    }
                    .accessibilityIdentifier("epub-preset-reset")
                } label: {
                    HStack {
                        Text(selection?.preset.title ?? "跟随 TXT")
                        Image(systemName: "chevron.up.chevron.down").font(.caption)
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 40)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                }
                .accessibilityIdentifier("appearance-epub-layout")
            }

            if selection?.preset == .original {
                Text("优先保留原书的字体、标题、缩进和段落格式。选择其他方案后可微调正文。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(selection == nil
                     ? "沿用原有设置。调节下方参数会为可重排 EPUB 单独保存排版，不改变 TXT。"
                     : "仅用于可重排 EPUB。调节后切换为自定义，可重新选择预设或恢复跟随 TXT。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                slider("字号", \.fontSize, 14...32, step: 1,
                       value: "\(Int(effective.fontSize.rounded())) pt", id: "appearance-font-size")
                slider("行高", \.lineHeight, 1...2.4, step: 0.05,
                       value: String(format: "%.2f×", effective.lineHeight), id: "appearance-line-spacing")
                slider("段距", \.paragraphSpacing, 0...1.8, step: 0.05,
                       value: String(format: "%.2f em", effective.paragraphSpacing), id: "appearance-paragraph-spacing")
                slider("页边距", \.margins, 0.5...2, step: 0.05,
                       value: String(format: "%.2f×", effective.margins), id: "appearance-padding")
                Toggle("首行缩进两字", isOn: binding(\.firstLineIndent))
                    .accessibilityIdentifier("appearance-first-line-indent")
                Toggle("两端对齐", isOn: binding(\.justified))
                    .accessibilityIdentifier("appearance-justify-text")
            }
        }
    }

    private func binding<T>(_ keyPath: WritableKeyPath<EPUBTypography, T>) -> Binding<T> {
        Binding(
            get: { effective[keyPath: keyPath] },
            set: { value in selection = effective.editing { $0[keyPath: keyPath] = value } }
        )
    }

    private func slider(
        _ title: String, _ keyPath: WritableKeyPath<EPUBTypography, Double>,
        _ range: ClosedRange<Double>, step: Double, value: String, id: String
    ) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.subheadline).frame(minWidth: 46, alignment: .leading)
            Slider(value: binding(keyPath), in: range, step: step)
                .accessibilityLabel(title)
                .accessibilityValue(value)
                .accessibilityIdentifier(id)
            Text(value)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 58, alignment: .trailing)
                .accessibilityHidden(true)
        }
    }
}
