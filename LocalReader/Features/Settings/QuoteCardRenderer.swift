import SwiftUI
import UIKit

enum QuoteCardStyle: String, CaseIterable, Identifiable {
    case paper
    case sepia
    case dark

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .paper: return "宣纸"
        case .sepia: return "暖黄"
        case .dark: return "玄黑"
        }
    }

    var backgroundColor: UIColor {
        switch self {
        case .paper: return UIColor(red: 0.965, green: 0.945, blue: 0.902, alpha: 1)
        case .sepia: return UIColor(red: 0.941, green: 0.878, blue: 0.753, alpha: 1)
        case .dark: return UIColor(red: 0.086, green: 0.086, blue: 0.098, alpha: 1)
        }
    }

    var textColor: UIColor {
        switch self {
        case .paper: return UIColor(red: 0.145, green: 0.137, blue: 0.125, alpha: 1)
        case .sepia: return UIColor(red: 0.255, green: 0.192, blue: 0.130, alpha: 1)
        case .dark: return UIColor(red: 0.905, green: 0.905, blue: 0.915, alpha: 1)
        }
    }

    var secondaryColor: UIColor {
        textColor.withAlphaComponent(0.58)
    }

    var accentColor: UIColor {
        switch self {
        case .paper: return UIColor(red: 0.62, green: 0.27, blue: 0.21, alpha: 1)
        case .sepia: return UIColor(red: 0.56, green: 0.34, blue: 0.16, alpha: 1)
        case .dark: return UIColor(red: 0.84, green: 0.68, blue: 0.42, alpha: 1)
        }
    }
}

struct QuoteCardPayload: Identifiable {
    let id = UUID()
    let quote: String
    let note: String?
    let bookTitle: String
    let author: String
}

enum QuoteCardRenderer {
    static let cardWidth: CGFloat = 1080

    static func renderCard(
        quote: String,
        note: String?,
        bookTitle: String,
        author: String,
        style: QuoteCardStyle = .paper
    ) -> UIImage? {
        // Bound both layout cost and the final opaque RGBA bitmap (~34 MiB).
        guard [quote, note ?? "", bookTitle, author].allSatisfy({ $0.utf16.count <= 32_768 }) else { return nil }
        let horizontalInset: CGFloat = 96
        let contentWidth = cardWidth - horizontalInset * 2
        let quoteText = quote.trimmingCharacters(in: .whitespacesAndNewlines)
        let noteText = (note ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let titleText = bookTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "未命名书籍" : bookTitle
        let authorText = author.trimmingCharacters(in: .whitespacesAndNewlines)

        let quotePara = NSMutableParagraphStyle()
        quotePara.lineSpacing = 22
        quotePara.paragraphSpacing = 18
        let quoteAttrs: [NSAttributedString.Key: Any] = [
            .font: serifFont(size: 46),
            .foregroundColor: style.textColor,
            .paragraphStyle: quotePara,
        ]
        let notePara = NSMutableParagraphStyle()
        notePara.lineSpacing = 14
        let noteAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 30, weight: .regular),
            .foregroundColor: style.secondaryColor,
            .paragraphStyle: notePara,
        ]
        let metaAttrs: [NSAttributedString.Key: Any] = [
            .font: serifFont(size: 32, bold: true),
            .foregroundColor: style.textColor.withAlphaComponent(0.88),
        ]
        let subMetaAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 26, weight: .regular),
            .foregroundColor: style.secondaryColor,
        ]

        let quoteAttr = NSAttributedString(string: quoteText, attributes: quoteAttrs)
        let quoteRect = quoteAttr.boundingRect(
            with: CGSize(width: contentWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        )
        let noteAttr = noteText.isEmpty ? nil : NSAttributedString(string: "批注：\(noteText)", attributes: noteAttrs)
        let noteRect = noteAttr?.boundingRect(
            with: CGSize(width: contentWidth - 24, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        ) ?? .zero

        let topPadding: CGFloat = 112
        let quoteMarkHeight: CGFloat = 86
        let noteSectionHeight = noteAttr == nil ? 0 : (ceil(noteRect.height) + 46)
        let metaLine = authorText.isEmpty ? "《\(titleText)》" : "《\(titleText)》 · \(authorText)"
        let meta = NSAttributedString(string: metaLine, attributes: metaAttrs)
        let metaHeight = max(48, ceil(meta.boundingRect(
            with: CGSize(width: contentWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil
        ).height) + 4)
        let dividerAndFooter: CGFloat = 162 + metaHeight
        let totalHeight = max(
            1080,
            ceil(topPadding + quoteMarkHeight + quoteRect.height + noteSectionHeight + dividerAndFooter)
        )
        guard totalHeight <= 8192 else { return nil }
        let size = CGSize(width: cardWidth, height: totalHeight)

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            style.backgroundColor.setFill()
            cg.fill(CGRect(origin: .zero, size: size))

            // 极简纸张内框装饰
            let frameRect = CGRect(x: 42, y: 42, width: cardWidth - 84, height: totalHeight - 84)
            cg.setStrokeColor(style.textColor.withAlphaComponent(0.10).cgColor)
            cg.setLineWidth(2)
            cg.stroke(frameRect)

            // 引号
            let markAttrs: [NSAttributedString.Key: Any] = [
                .font: serifFont(size: 112, bold: true),
                .foregroundColor: style.accentColor.withAlphaComponent(0.72),
            ]
            NSAttributedString(string: "“", attributes: markAttrs)
                .draw(at: CGPoint(x: horizontalInset - 8, y: topPadding - 32))

            var cursorY = topPadding + quoteMarkHeight
            quoteAttr.draw(
                with: CGRect(x: horizontalInset, y: cursorY, width: contentWidth, height: ceil(quoteRect.height) + 8),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                context: nil
            )
            cursorY += ceil(quoteRect.height) + 34

            if let noteAttr {
                cg.setFillColor(style.accentColor.withAlphaComponent(0.55).cgColor)
                cg.fill(CGRect(x: horizontalInset, y: cursorY + 4, width: 6, height: max(36, ceil(noteRect.height) - 8)))
                noteAttr.draw(
                    with: CGRect(x: horizontalInset + 24, y: cursorY, width: contentWidth - 24, height: ceil(noteRect.height) + 8),
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    context: nil
                )
            }

            let footerY = totalHeight - 122 - metaHeight
            cg.setStrokeColor(style.textColor.withAlphaComponent(0.16).cgColor)
            cg.setLineWidth(2)
            cg.move(to: CGPoint(x: horizontalInset, y: footerY))
            cg.addLine(to: CGPoint(x: horizontalInset + 96, y: footerY))
            cg.strokePath()

            meta.draw(with: CGRect(x: horizontalInset, y: footerY + 26, width: contentWidth, height: metaHeight),
                      options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)

            NSAttributedString(string: "书屿 · 离线摘录", attributes: subMetaAttrs)
                .draw(at: CGPoint(x: horizontalInset, y: footerY + metaHeight + 32))
        }
    }

    private static func serifFont(size: CGFloat, bold: Bool = false) -> UIFont {
        let candidates = bold
            ? ["Songti SC Bold", "STSongti-SC-Bold", "PingFangSC-Semibold"]
            : ["Songti SC", "STSongti-SC-Regular", "PingFangSC-Regular"]
        for name in candidates {
            if let font = UIFont(name: name, size: size) {
                return font
            }
        }
        return UIFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
    }
}

struct QuoteCardPreviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    let payload: QuoteCardPayload

    @State private var selectedStyle: QuoteCardStyle = .paper
    @State private var shareItem: ShareableQuoteImage?

    var body: some View {
        let image = QuoteCardRenderer.renderCard(
            quote: payload.quote,
            note: payload.note,
            bookTitle: payload.bookTitle,
            author: payload.author,
            style: selectedStyle
        )
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    if let image {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .shadow(color: .black.opacity(0.14), radius: 12, y: 4)
                            .padding(.horizontal, 18)

                        Picker("卡片风格", selection: $selectedStyle) {
                            ForEach(QuoteCardStyle.allCases) { style in
                                Text(style.displayName).tag(style)
                            }
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal, 24)
                        .accessibilityIdentifier("quote-card-style-picker")

                        Button {
                            shareItem = ShareableQuoteImage(image: image)
                        } label: {
                            Label("保存或分享金句卡片", systemImage: "square.and.arrow.up")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                        }
                        .buttonStyle(.borderedProminent)
                        .padding(.horizontal, 24)
                        .accessibilityIdentifier("quote-card-share-button")
                    } else {
                        ContentUnavailableView("内容超出单张卡片的容量", systemImage: "text.justify",
                                               description: Text("请缩短摘录、批注或书籍信息后重试。原笔记已保留。"))
                    }
                }
                .padding(.vertical, 16)
            }
            .navigationTitle("金句卡片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(item: $shareItem) { item in
                QuoteCardShareSheet(image: item.image)
            }
        }
    }
}

private struct ShareableQuoteImage: Identifiable {
    let id = UUID()
    let image: UIImage
}

struct QuoteCardShareSheet: UIViewControllerRepresentable {
    let image: UIImage

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [image], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
