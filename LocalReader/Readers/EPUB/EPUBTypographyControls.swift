import SwiftUI

struct EPUBTypographyControls: View {
    @EnvironmentObject private var env: AppEnvironment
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
                Text("优先保留原书的字体、标题、缩进和段落格式；可直接调节基础字号，或切换其他方案微调排版。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                originalFontSizeControl()
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("覆盖原书字体", isOn: Binding(
                        get: { effective.overridePublisherFont },
                        set: { value in selection = effective.editingPreservingPreset { $0.overridePublisherFont = value } }
                    ))
                    .accessibilityIdentifier("appearance-epub-override-font")
                    Text("保留原书版式，仅将正文字体替换为下方所选字体")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(selection == nil
                     ? "沿用原有设置。调节下方参数会为可重排 EPUB 单独保存排版，不改变 TXT。"
                     : "仅用于可重排 EPUB。调节后切换为自定义，可重新选择预设或恢复跟随 TXT。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let selection {
                    AppearancePreviewLabel(
                        preferences: inherited,
                        font: env.fontManager.resolvedFont(
                            customFontID: selection.customFontID, fallback: selection.fontFamily,
                            size: CGFloat(selection.fontSize)
                        ),
                        epub: selection
                    )
                    .padding(.horizontal, CGFloat(18 * selection.margins))
                    .padding(.vertical, 12)
                    .background(inherited.theme.swiftUIBackground, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.1)))
                    .accessibilityIdentifier("epub-style-preview")
                }

                fontSizeSlider(preservingPreset: false)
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

            VStack(alignment: .leading, spacing: 4) {
                Toggle("纯净排版", isOn: Binding(
                    get: { effective.pureLayout },
                    set: { value in selection = effective.editingPreservingPreset { $0.pureLayout = value } }
                ))
                .accessibilityIdentifier("appearance-epub-pure-layout")
                Text("忽略原书定位、背景与强制字色，保留文字与插图")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// 原书预设的基础字号行：保留原书默认字号时给出提示，偏离后允许一键恢复。
    private func originalFontSizeControl() -> some View {
        let size = Int(effective.fontSize.rounded())
        let valueLabel = size == 19 ? "原书默认" : "\(size) pt"
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text("字号").font(.subheadline).frame(minWidth: 46, alignment: .leading)
                Slider(
                    value: binding(\.fontSize, preservingPreset: true),
                    in: 14...32,
                    step: 1
                )
                .accessibilityLabel("字号")
                .accessibilityValue("\(size) pt")
                .accessibilityIdentifier("appearance-font-size")
                Text(valueLabel)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(minWidth: 58, alignment: .trailing)
                    .accessibilityHidden(true)
            }
            if size != 19 {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    Button {
                        selection = effective.editingPreservingPreset { $0.fontSize = 19 }
                    } label: {
                        Label("恢复默认", systemImage: "arrow.counterclockwise")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 40)
                            .background(Color.accentColor.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("appearance-epub-font-size-reset")
                    .accessibilityHint("恢复为原书默认的 19 pt 字号")
                }
            }
        }
    }

    private func fontSizeSlider(preservingPreset: Bool) -> some View {
        slider("字号", \.fontSize, 14...32, step: 1,
               value: "\(Int(effective.fontSize.rounded())) pt", id: "appearance-font-size",
               preservingPreset: preservingPreset)
    }

    private func binding<T>(
        _ keyPath: WritableKeyPath<EPUBTypography, T>,
        preservingPreset: Bool = false
    ) -> Binding<T> {
        Binding(
            get: { effective[keyPath: keyPath] },
            set: { value in
                if preservingPreset {
                    selection = effective.editingPreservingPreset { $0[keyPath: keyPath] = value }
                } else {
                    selection = effective.editing { $0[keyPath: keyPath] = value }
                }
            }
        )
    }

    private func slider(
        _ title: String, _ keyPath: WritableKeyPath<EPUBTypography, Double>,
        _ range: ClosedRange<Double>, step: Double, value: String, id: String,
        preservingPreset: Bool = false
    ) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.subheadline).frame(minWidth: 46, alignment: .leading)
            Slider(value: binding(keyPath, preservingPreset: preservingPreset), in: range, step: step)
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
