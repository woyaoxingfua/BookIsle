#if DEBUG
import Foundation
import PDFKit
import ReadiumZIPFoundation
import UIKit

enum DemoFixtureBuilder {
    static func buildAll() async throws -> [URL] {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("LocalReaderSeed-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        let txtURL = root.appendingPathComponent("山海小记.txt")
        try makeTXT().write(to: txtURL, atomically: true, encoding: .utf8)

        let pdfURL = root.appendingPathComponent("星河样本.pdf")
        try makePDF(at: pdfURL, workingDirectory: root)

        let epubURL = root.appendingPathComponent("微光小书.epub")
        try await makeEPUB(at: epubURL, workingDirectory: root)

        return [txtURL, epubURL, pdfURL]
    }

    static func shelfCovers(in directory: URL, importer: BookImporter) async throws -> [LibraryCoverDraft] {
        let samples: [(String, String, LibraryCoverRecipe.Template, Int)] = [
            ("云山纪", "青石", .landscape, 0), ("远方来信", "秋白", .cloth, 5), ("飞鸟与花", "南枝", .botanical, 3),
            ("长夜星河", "林川", .aurora, 9), ("沿河记", "陈舟", .classic, 2), ("时间的形状", "杨森", .geometric, 4),
            ("林间手记", "溪亭", .paper, 8), ("晚风吹过南方的岛", "孟夏", .watercolor, 2), ("浮光", "于蓝", .landscape, 1)
        ]
        var drafts: [LibraryCoverDraft] = []
        for (title, author, style, palette) in samples.reversed() {
            let url = directory.appendingPathComponent(title + ".txt")
            try "\(title)\n作者：\(author)\n第一章 启程\n清晨的海风从码头吹过来。".write(to: url, atomically: true, encoding: .utf8)
            defer { try? FileManager.default.removeItem(at: url) }
            let book = try await importer.importFile(at: url)
            drafts.append(LibraryCoverDraft(book: book, recipe: .generated(hash: book.fileHash, template: style, palette: palette)))
        }
        return drafts
    }

    static func appendedTXT() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("山海小记-续更样本.txt")
        let text = makeTXT() + "\n\n第四章 新航线\n" + String(repeating: "白色的浪花在船尾散开，清晨的新航线通往南方。\n", count: 80)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private static func makeTXT() -> String {
        """
        山海小记
        作者：书屿

        第一章 出发
        清晨的海风从码头吹过来，带着一点咸味。我们把书装进背包，沿着石阶慢慢往前走。远处的灯塔还亮着，像一枚落在蓝色海面上的句号。
        街上很安静，只有面包店刚刚打开门。店主把第一炉面包摆在窗边，热气在玻璃上画出一层薄薄的雾。

        第二章 岛上
        午后到达小岛时，云刚好散开。山路两旁长着低矮的松树，脚下的石头被雨水洗得发亮。
        我们在半山腰停下来读书。纸页翻动的声音很轻，和远处潮水的声音混在一起。

        第三章 回程
        傍晚的船比预定的时间晚了一点。夕阳把云染成浅橙色，甲板上的人们都安静地看着海面。
        回到书房以后，我把今天捡到的贝壳放在书架旁边。每次看到它，都会想起岛上那阵带着松香的风。
        """
    }

    private static func makePDF(at destination: URL, workingDirectory: URL) throws {
        let pageRect = CGRect(x: 0, y: 0, width: 612, height: 792)
        let draftURL = workingDirectory.appendingPathComponent("pdf-draft.pdf")
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect)
        let pages: [(String, String)] = [
            (
                "星河样本",
                "第一章 观测笔记\n\n夜色落下来以后，屋顶上的风变得很轻。我们翻开书屿的第一页，把今天看到的星星记在纸上。\n\n北极星在树梢上方，银河从屋顶的左边一直延伸到右边。"
            ),
            (
                "星河样本 · 第二页",
                "第二章 清晨\n\n天快亮的时候，东边的云变成淡蓝色。BookIsle 把这本书安静地保存在本机，书中夹着的书签停在第七页，提醒我们下一次继续读下去。"
            ),
        ]
        try renderer.writePDF(to: draftURL) { context in
            for (index, page) in pages.enumerated() {
                context.beginPage()
                let titleAttributes: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 28, weight: .semibold),
                    .foregroundColor: UIColor.black,
                ]
                let bodyAttributes: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 18, weight: .regular),
                    .foregroundColor: UIColor.black,
                ]
                (page.0 as NSString).draw(
                    in: CGRect(x: 54, y: 58, width: 504, height: 48),
                    withAttributes: titleAttributes
                )
                let bodyRect = CGRect(x: 54, y: 136, width: 504, height: 540)
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineSpacing = 8
                var attrs = bodyAttributes
                attrs[.paragraphStyle] = paragraph
                (page.1 as NSString).draw(
                    with: bodyRect,
                    options: [.usesLineFragmentOrigin],
                    attributes: attrs,
                    context: nil
                )
                (String(format: "%d / %d", index + 1, pages.count) as NSString).draw(
                    at: CGPoint(x: 282, y: 736),
                    withAttributes: [
                        .font: UIFont.systemFont(ofSize: 11),
                        .foregroundColor: UIColor.darkGray,
                    ]
                )
            }
        }

        guard let document = PDFDocument(url: draftURL) else {
            throw LibraryError.invalidPDF
        }
        document.documentAttributes = [
            PDFDocumentAttribute.titleAttribute: "星河样本",
            PDFDocumentAttribute.authorAttribute: "书屿",
        ]
        let root = PDFOutline()
        document.outlineRoot = root
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            let item = PDFOutline()
            item.label = index == 0 ? "第一章 观测笔记" : "第二章 清晨"
            item.destination = PDFDestination(
                page: page,
                at: CGPoint(x: 0, y: page.bounds(for: .mediaBox).height)
            )
            root.insertChild(item, at: index)
        }
        guard document.write(to: destination) else {
            throw LibraryError.invalidPDF
        }
    }

    private static func makeEPUB(at destination: URL, workingDirectory: URL) async throws {
        let fm = FileManager.default
        let root = workingDirectory.appendingPathComponent("epub-src", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        func write(_ relativePath: String, _ content: String) throws {
            let url = root.appendingPathComponent(relativePath)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.data(using: .utf8)?.write(to: url)
        }

        try write("mimetype", "application/epub+zip")
        try write(
            "META-INF/container.xml",
            """
            <?xml version="1.0" encoding="UTF-8"?>
            <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
              <rootfiles>
                <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
              </rootfiles>
            </container>
            """
        )
        try write(
            "OEBPS/content.opf",
            """
            <?xml version="1.0" encoding="UTF-8"?>
            <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="book-id" xml:lang="zh-CN">
              <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
                <dc:identifier id="book-id">localreader-demo-book</dc:identifier>
                <dc:title>微光小书</dc:title>
                <dc:creator>书屿</dc:creator>
                <dc:language>zh-CN</dc:language>
                <meta property="dcterms:modified">2026-01-01T00:00:00Z</meta>
              </metadata>
              <manifest>
                <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
                <item id="chapter1" href="chapter1.xhtml" media-type="application/xhtml+xml"/>
                <item id="chapter2" href="chapter2.xhtml" media-type="application/xhtml+xml"/>
              </manifest>
              <spine>
                <itemref idref="chapter1"/>
                <itemref idref="chapter2"/>
              </spine>
            </package>
            """
        )
        try write(
            "OEBPS/nav.xhtml",
            """
            <?xml version="1.0" encoding="UTF-8"?>
            <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" lang="zh-CN">
              <head><title>目录</title></head>
              <body>
                <nav epub:type="toc" id="toc">
                  <h1>目录</h1>
                  <ol>
                    <li><a href="chapter1.xhtml">第一章 微光</a></li>
                    <li><a href="chapter2.xhtml">第二章 归途</a></li>
                  </ol>
                </nav>
              </body>
            </html>
            """
        )
        try write(
            "OEBPS/chapter1.xhtml",
            """
            <?xml version="1.0" encoding="UTF-8"?>
            <html xmlns="http://www.w3.org/1999/xhtml" lang="zh-CN">
              <head><title>第一章 微光</title></head>
              <body>
                <h1>第一章 微光</h1>
                <p>窗外的雨刚刚停下，石板路上留着一条明亮的水光。</p>
                <p>我们把灯调暗了一点，让文字安静地落在纸页上。</p>
              </body>
            </html>
            """
        )
        try write(
            "OEBPS/chapter2.xhtml",
            """
            <?xml version="1.0" encoding="UTF-8"?>
            <html xmlns="http://www.w3.org/1999/xhtml" lang="zh-CN">
              <head><title>第二章 归途</title></head>
              <body>
                <h1>第二章 归途</h1>
                <p>回程的车上，书页边缘被晚风轻轻吹起。</p>
                <p>下一次打开它时，我们还会从折角的那一页继续。</p>
                <p>BookIsle 把这本书安静地保存在本机。</p>
              </body>
            </html>
            """
        )

        try? fm.removeItem(at: destination)
        let archive = try await Archive(url: destination, accessMode: .create)
        try await archive.addEntry(
            with: "mimetype",
            fileURL: root.appendingPathComponent("mimetype"),
            compressionMethod: .none
        )
        let entries = [
            "META-INF/container.xml",
            "OEBPS/content.opf",
            "OEBPS/nav.xhtml",
            "OEBPS/chapter1.xhtml",
            "OEBPS/chapter2.xhtml",
        ]
        for entry in entries {
            try await archive.addEntry(
                with: entry,
                fileURL: root.appendingPathComponent(entry),
                compressionMethod: .deflate
            )
        }
    }
}
#endif
