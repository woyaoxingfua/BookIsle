import CoreGraphics
import Foundation
import PDFKit
import UIKit

enum PDFUnlockResult: Equatable {
    case unlocked
    case alreadyUnlocked
    case wrongPassword
}

enum PDFUnlockService {
    static func unlock(_ document: PDFDocument, password: String) -> PDFUnlockResult {
        guard document.isLocked else { return .alreadyUnlocked }
        guard !password.isEmpty else { return .wrongPassword }
        return document.unlock(withPassword: password) ? .unlocked : .wrongPassword
    }
}

enum PDFAppearancePolicy {
    static func shouldApplyNightInvert(preferences: ReaderPreferences) -> Bool {
        preferences.theme == .dark && preferences.pdfNightInvertFilter
    }

    static let nightInvertFilterName = "differenceBlendMode"
}

/// Pure boundary calculations for PDF whitespace trimming. Rectangles are
/// normalized to [0, 1] with origin at the top-left of the page.
enum PDFCropCalculator {
    static let defaultPaddingPoints: CGFloat = 6
    static let minimumContentFraction: CGFloat = 0.015
    static let fullPageThreshold: CGFloat = 0.985

    static let fullPage = PDFRect(x: 0, y: 0, width: 1, height: 1)

    static func normalizedCropRect(
        pageSize: CGSize,
        contentBounds: PDFRect?,
        paddingPoints: CGFloat = defaultPaddingPoints
    ) -> PDFRect {
        guard pageSize.width > 0, pageSize.height > 0, let bounds = contentBounds else {
            return fullPage
        }
        guard bounds.x.isFinite, bounds.y.isFinite, bounds.width.isFinite, bounds.height.isFinite else {
            return fullPage
        }
        let minX = min(max(bounds.x, 0), 1)
        let minY = min(max(bounds.y, 0), 1)
        let maxX = min(max(bounds.x + bounds.width, 0), 1)
        let maxY = min(max(bounds.y + bounds.height, 0), 1)
        guard maxX > minX, maxY > minY else { return fullPage }
        let contentWidth = maxX - minX
        let contentHeight = maxY - minY
        guard contentWidth >= minimumContentFraction, contentHeight >= minimumContentFraction else {
            return fullPage
        }
        if contentWidth >= fullPageThreshold, contentHeight >= fullPageThreshold {
            return fullPage
        }
        let padX = max(paddingPoints, 0) / pageSize.width
        let padY = max(paddingPoints, 0) / pageSize.height
        let x = max(0, minX - padX)
        let y = max(0, minY - padY)
        let right = min(1, maxX + padX)
        let bottom = min(1, maxY + padY)
        guard right > x, bottom > y else { return fullPage }
        return PDFRect(x: Double(x), y: Double(y), width: Double(right - x), height: Double(bottom - y))
    }

    /// Converts a top-left normalized rect into a PDFKit crop box in page
    /// coordinates (origin at bottom-left).
    static func cropBox(from normalized: PDFRect, in mediaBox: CGRect) -> CGRect {
        guard mediaBox.width > 0, mediaBox.height > 0 else { return mediaBox }
        let x = mediaBox.minX + CGFloat(normalized.x) * mediaBox.width
        let width = CGFloat(normalized.width) * mediaBox.width
        let height = CGFloat(normalized.height) * mediaBox.height
        let topOffset = CGFloat(normalized.y) * mediaBox.height
        let y = mediaBox.maxY - topOffset - height
        let box = CGRect(x: x, y: y, width: width, height: height).intersection(mediaBox)
        guard !box.isNull, box.width > 1, box.height > 1 else { return mediaBox }
        return box
    }
}

// A separate document serializes text extraction and cropping away from PDFView.
actor PDFDocumentWorker {
    private let document: PDFDocument
    init?(url: URL, password: String?) {
        guard let copy = PDFDocument(url: url) else { return nil }
        if copy.isLocked {
            guard let password, copy.unlock(withPassword: password) else { return nil }
        }
        document = copy
    }

    var pageCount: Int { document.pageCount }

    func text(on page: Int) -> String? {
        autoreleasepool { document.page(at: page)?.string }
    }

    func crop(_ index: Int) -> PDFRect? {
        autoreleasepool {
            guard !Task.isCancelled, let page = document.page(at: index) else { return nil }
            let media = page.bounds(for: .mediaBox)
            return PDFCropCalculator.normalizedCropRect(
                pageSize: media.size, contentBounds: PDFAutoCropService.contentBounds(of: page, mediaBox: media),
                paddingPoints: PDFCropCalculator.defaultPaddingPoints)
        }
    }
}

enum PDFAutoCropService {
    /// Analyzes each page independently so odd and even pages can have
    /// different crop rectangles (common for facing-page scans).
    static func plan(for document: PDFDocument, paddingPoints: CGFloat = PDFCropCalculator.defaultPaddingPoints) -> [Int: PDFRect] {
        var result: [Int: PDFRect] = [:]
        let count = document.pageCount
        guard count > 0 else { return result }
        for index in 0..<count {
            autoreleasepool {
                guard let page = document.page(at: index) else { return }
                let mediaBox = page.bounds(for: .mediaBox)
                let content = contentBounds(of: page, mediaBox: mediaBox)
                let crop = PDFCropCalculator.normalizedCropRect(
                    pageSize: mediaBox.size,
                    contentBounds: content,
                    paddingPoints: paddingPoints
                )
                result[index] = crop
            }
        }
        return result
    }

    /// Renders a page to a small bitmap and finds the bounding box of non-white
    /// pixels. Returns nil for blank pages or unreadable renders.
    static func contentBounds(of page: PDFPage, mediaBox: CGRect) -> PDFRect? {
        guard mediaBox.width > 0, mediaBox.height > 0 else { return nil }
        let renderWidth: CGFloat = 180
        let scale = renderWidth / mediaBox.width
        let pixelWidth = max(1, Int(renderWidth.rounded()))
        guard (mediaBox.height * scale).isFinite, mediaBox.height * scale <= 8192 else { return nil }
        let pixelHeight = max(1, Int((mediaBox.height * scale).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: pixelWidth, height: pixelHeight), format: format)
        let image = renderer.image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
            context.cgContext.saveGState()
            context.cgContext.scaleBy(x: CGFloat(pixelWidth) / mediaBox.width, y: CGFloat(pixelHeight) / mediaBox.height)
            context.cgContext.translateBy(x: -mediaBox.minX, y: -mediaBox.minY)
            page.draw(with: .mediaBox, to: context.cgContext)
            context.cgContext.restoreGState()
        }
        guard let cgImage = image.cgImage else { return nil }
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return nil }
        let bytesPerPixel = 4
        let bytesPerRow = width * bytesPerPixel
        var pixels = [UInt8](repeating: 255, count: bytesPerRow * height)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        let threshold: UInt8 = 242
        var minX = width
        var maxX = -1
        var minY = height
        var maxY = -1
        var rowCounts = [Int](repeating: 0, count: height)
        var colCounts = [Int](repeating: 0, count: width)
        for y in 0..<height {
            let rowStart = y * bytesPerRow
            for x in 0..<width {
                let offset = rowStart + x * bytesPerPixel
                let r = pixels[offset]
                let g = pixels[offset + 1]
                let b = pixels[offset + 2]
                if r < threshold || g < threshold || b < threshold {
                    rowCounts[y] += 1
                    colCounts[x] += 1
                }
            }
        }
        for y in 0..<height where rowCounts[y] >= 2 {
            minY = min(minY, y)
            maxY = max(maxY, y)
        }
        for x in 0..<width where colCounts[x] >= 2 {
            minX = min(minX, x)
            maxX = max(maxX, x)
        }
        guard maxX >= minX, maxY >= minY, maxX >= 0, maxY >= 0 else { return nil }
        let x = Double(minX) / Double(width)
        // The rendered bitmap's raw pixel rows are bottom-up, so flip the
        // detected vertical bounds into the top-left normalized space.
        let y = Double(height - 1 - maxY) / Double(height)
        let w = Double(maxX - minX + 1) / Double(width)
        let h = Double(maxY - minY + 1) / Double(height)
        return PDFRect(x: x, y: y, width: w, height: h)
    }
}


enum PDFReflowExtractor {
    static let emptyPlaceholder = "本页为扫描图片或无可选文字，可切换为「适应宽度」或「左右单页」阅读。"

    /// 将 PDF 单页文字智能拼接为适合小屏重排的段落文本：保留空行分段与短标题，合并行尾断句。
    static func extractCleanText(from raw: String?) -> String {
        guard let raw else { return emptyPlaceholder }
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return emptyPlaceholder }

        let lines = normalized.components(separatedBy: "\n")
        var paragraphs: [String] = []
        var buffer = ""
        let sentenceTerminators = CharacterSet(charactersIn: "。！？.!?：:；;”’」』）)")

        func flush() {
            let trimmed = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                paragraphs.append(trimmed)
            }
            buffer = ""
        }

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty {
                flush()
                continue
            }
            if buffer.isEmpty {
                buffer = line
                continue
            }
            let lastScalar = buffer.unicodeScalars.last
            let endsSentence = lastScalar.map { sentenceTerminators.contains($0) } ?? false
            let isIndented = rawLine.hasPrefix("　") || rawLine.hasPrefix("  ")
            let isHeading = buffer.range(
                of: #"^(第[零一二三四五六七八九十百千万0-9]{1,8}[章节回卷篇部]|\d+(\.\d+)*\s+\S|前言|序言|序|目录|结语|后记|附录|参考文献)"#,
                options: .regularExpression
            ) != nil
            if endsSentence || isIndented || (isHeading && buffer.count <= 28) {
                flush()
                buffer = line
            } else {
                let needsSpace = buffer.last?.isASCII == true && line.first?.isASCII == true
                if buffer.hasSuffix("-") && line.first?.isLetter == true {
                    buffer.removeLast()
                    buffer += line
                } else {
                    buffer += needsSpace ? " \(line)" : line
                }
            }
        }
        flush()
        return paragraphs.isEmpty ? emptyPlaceholder : paragraphs.joined(separator: "\n\n")
    }

    static func mapped(_ raw: String, mode: ChineseConversionMode) -> SanitizedTXT? {
        let text = extractCleanText(from: raw)
        guard !raw.isEmpty, text != emptyPlaceholder else { return nil }
        // Cleaning removes whitespace and line-end hyphens and inserts separators.
        // Match non-whitespace UTF-16 units in order, never search by quote alone.
        let source = Array(raw.utf16)
        var offsets: [Int] = []
        var cursor = 0
        for unit in text.utf16 {
            if let scalar = UnicodeScalar(unit), CharacterSet.whitespacesAndNewlines.contains(scalar) {
                offsets.append(cursor)
                continue
            }
            while cursor < source.count && source[cursor] != unit { cursor += 1 }
            guard cursor < source.count else { return nil }
            offsets.append(cursor)
            cursor += 1
        }
        offsets.append(cursor)
        let (converted, map) = ChineseVariantConverter.convertPreservingMap(text, mode: mode, currentMap: offsets)
        return SanitizedTXT(originalText: raw, renderedText: converted, originalMap: map, isIdentity: false)
    }

    static func extractCleanText(from page: PDFPage) -> String {
        extractCleanText(from: page.string)
    }
}

enum PDFViewportStepper {
    /// 类 KOReader 适应宽度半屏步进：默认保留 15% 重叠区，便于视线衔接；
    /// 已到顶部/底部边界时返回 nil，交由调用方翻到上一页或下一页。
    static func nextScrollOffsetY(
        currentY: CGFloat,
        contentHeight: CGFloat,
        viewportHeight: CGFloat,
        delta: Int,
        overlapFraction: CGFloat = 0.15
    ) -> CGFloat? {
        guard viewportHeight > 1, contentHeight > viewportHeight + 4, delta != 0 else {
            return nil
        }
        let maxOffset = max(0, contentHeight - viewportHeight)
        let step = viewportHeight * (1 - min(max(overlapFraction, 0), 0.4))
        if delta > 0 {
            guard currentY < maxOffset - 8 else { return nil }
            return min(maxOffset, currentY + step)
        } else {
            guard currentY > 8 else { return nil }
            return max(0, currentY - step)
        }
    }
}


enum PDFColumnStepper {
    /// 四象限双栏论文阅读顺序：0 左上 -> 1 左下 -> 2 右上 -> 3 右下。
    static func rect(in cropBox: CGRect, quadrant: Int, overlapFraction: CGFloat = 0.12) -> CGRect {
        let q = min(max(quadrant, 0), 3)
        let overlap = min(max(overlapFraction, 0), 0.25)
        let colWidth = cropBox.width * (0.5 + overlap * 0.5)
        let rowHeight = cropBox.height * (0.5 + overlap * 0.5)
        let isRight = q >= 2
        let isTop = (q % 2) == 0
        let x = isRight ? cropBox.maxX - colWidth : cropBox.minX
        // PDFKit page coordinates originate at bottom-left.
        let y = isTop ? cropBox.maxY - rowHeight : cropBox.minY
        return CGRect(x: x, y: y, width: max(1, colWidth), height: max(1, rowHeight))
    }

    static func step(currentQuadrant: Int, delta: Int) -> (quadrant: Int, pageDelta: Int) {
        guard delta != 0 else { return (min(max(currentQuadrant, 0), 3), 0) }
        if delta > 0 {
            return currentQuadrant >= 3 ? (0, 1) : (currentQuadrant + 1, 0)
        } else {
            return currentQuadrant <= 0 ? (3, -1) : (currentQuadrant - 1, 0)
        }
    }
}
