import Foundation
import ImageIO
import UIKit

/// The JPEG remains authoritative, even when a later app no longer knows a template.
struct LibraryCoverRecipe: Codable, Hashable {
    static let paletteCount = 12

    enum Source: String, Codable { case generated, embedded, custom }

    enum Template: String, Codable, CaseIterable {
        case landscape, watercolor, classic, botanical, cloth, paper, geometric, aurora

        var label: String {
            switch self {
            case .landscape: return "山水"
            case .watercolor: return "水彩"
            case .classic: return "线装"
            case .botanical: return "植物"
            case .cloth: return "精装"
            case .paper: return "留白"
            case .geometric: return "几何"
            case .aurora: return "极光"
            }
        }
    }

    let version: Int
    let source: Source
    let template: Template?
    let seed: UInt32
    let palette: Int
    let centered: Bool

    static let embedded = Self(version: 1, source: .embedded, template: nil, seed: 0, palette: 0, centered: false)
    static let custom = Self(version: 1, source: .custom, template: nil, seed: 0, palette: 0, centered: false)

    static func generated(hash: String, variant: UInt32 = 0, template: Template? = nil, palette: Int? = nil) -> Self {
        let initial = UInt32(hash.prefix(8), radix: 16) ?? 0
        let value = initial &+ (variant &* 0x9E37_79B9)
        let templates = Template.allCases
        let resolvedPalette = palette.map { (($0 % paletteCount) + paletteCount) % paletteCount }
            ?? Int(value >> 8) % paletteCount
        return Self(
            version: 1,
            source: .generated,
            template: template ?? templates[Int(value) % templates.count],
            seed: value,
            palette: resolvedPalette,
            centered: (value & 0x10000) != 0
        )
    }

    func withPalette(_ nextPalette: Int) -> Self {
        let normalized = ((nextPalette % Self.paletteCount) + Self.paletteCount) % Self.paletteCount
        return Self(
            version: version,
            source: .generated,
            template: template,
            seed: seed,
            palette: normalized,
            centered: centered
        )
    }

    func encoded() throws -> Data { try JSONEncoder().encode(self) }

    static func decode(_ data: Data?) -> Self? {
        guard let data, data.count < 4096,
              let recipe = try? JSONDecoder().decode(Self.self, from: data),
              recipe.version == 1, (0..<paletteCount).contains(recipe.palette) else { return nil }
        return recipe
    }
}

enum LibraryCoverError: LocalizedError {
    case expired, busy, invalidImage, saveFailed, snapshotFailed

    var errorDescription: String? {
        switch self {
        case .expired: return "书库或封面已更改，请重新选择。"
        case .busy: return "正在处理书库，请稍候。"
        case .invalidImage: return "无法读取图片，请尝试其他图片。"
        case .saveFailed: return "未能保存封面，请检查可用空间。"
        case .snapshotFailed: return "当前会话中已更换封面，尚未保存到磁盘。请释放空间后重新锁定书库。"
        }
    }
}

struct LibraryCoverDraft: Hashable {
    let book: Book
    let recipe: LibraryCoverRecipe
    var customJPEG: Data? = nil
}

struct LibraryCoverChange {
    let book: Book
    let recipe: LibraryCoverRecipe
    let newName: String
}

/// Deterministic PRNG so the same book seed always draws the exact same artwork.
private struct CoverRNG {
    private var state: UInt64

    init(seed: UInt32) {
        self.state = UInt64(seed) ^ 0x9E37_79B9_7F4A_7C15
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func unit() -> CGFloat {
        CGFloat(next() & 0xFFFF_FFFF) / CGFloat(0xFFFF_FFFF)
    }

    mutating func range(_ lower: CGFloat, _ upper: CGFloat) -> CGFloat {
        lower + (upper - lower) * unit()
    }
}

/// Keep only one full-size bitmap in flight per lane. Thumbnail reads cannot queue
/// behind a bulk export. Lazy cells own their image and cancellation token.
actor LibraryCoverRenderer {
    static let shared = LibraryCoverRenderer()
    private static let thumbnails = LibraryCoverRenderer()

    static func thumbnail(at url: URL, maxPixelSize: Int) async -> UIImage? {
        await thumbnails.decode(url: url, maxPixelSize: maxPixelSize)
    }

    private func decode(url: URL, maxPixelSize: Int) -> UIImage? {
        guard !Task.isCancelled, url.isFileURL,
              let source = CGImageSourceCreateWithURL(
                url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary
              ) else { return nil }
        return downsample(source, maxPixelSize: maxPixelSize)
    }

    func privateThumbnail(_ name: String, store: PrivateVaultStore) -> UIImage? {
        guard !Task.isCancelled, LibraryPaths.isSafeFileName(name),
              let data = try? store.decryptFile(named: name, in: store.coversDir),
              !Task.isCancelled,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return downsample(source, maxPixelSize: 840)
    }

    private func downsample(_ source: CGImageSource, maxPixelSize: Int) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(1800, max(1, maxPixelSize))
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              !Task.isCancelled else { return nil }
        return UIImage(cgImage: image)
    }

    func customJPEG(from url: URL) throws -> Data {
        try Task.checkCancellation()
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let input = decode(url: url, maxPixelSize: 1800),
              input.size.width > 0, input.size.height > 0 else { throw LibraryCoverError.invalidImage }
        let image = Self.canvas().image { context in
            let bounds = CGRect(x: 0, y: 0, width: 600, height: 900)
            UIColor.white.setFill()
            context.fill(bounds)
            let ratio = max(bounds.width / input.size.width, bounds.height / input.size.height)
            let width = input.size.width * ratio, height = input.size.height * ratio
            input.draw(in: CGRect(x: (600 - width) / 2, y: (900 - height) / 2, width: width, height: height))
        }
        guard let jpeg = image.jpegData(compressionQuality: 0.90) else { throw LibraryCoverError.invalidImage }
        return jpeg
    }

    func preview(_ draft: LibraryCoverDraft, compact: Bool, night: Bool = false) -> UIImage? {
        guard !Task.isCancelled else { return nil }
        if let jpeg = draft.customJPEG { return UIImage(data: jpeg) }
        return Self.draw(title: draft.book.title, author: draft.book.author, recipe: draft.recipe,
                         scale: compact ? 0.5 : 1, night: night)
    }

    func sampleCover(_ title: String, recipe: LibraryCoverRecipe, night: Bool) -> UIImage? {
        guard !Task.isCancelled else { return nil }
        return Self.draw(title: title, author: "青石", recipe: recipe, scale: 0.6, night: night)
    }

    func generatedJPEG(title: String, author: String, recipe: LibraryCoverRecipe) throws -> Data {
        try Task.checkCancellation()
        guard let image = Self.draw(title: title, author: author, recipe: recipe),
              let data = image.jpegData(compressionQuality: 0.88) else { throw LibraryCoverError.invalidImage }
        return data
    }

    func stage(_ draft: LibraryCoverDraft, paths: LibraryPaths, vault: PrivateVaultStore?) throws -> LibraryCoverChange {
        try Task.checkCancellation()
        let jpeg: Data
        if draft.recipe.source == .custom || (draft.recipe.source == .embedded && draft.customJPEG != nil) {
            guard let bytes = draft.customJPEG, UIImage(data: bytes) != nil else { throw LibraryCoverError.invalidImage }
            jpeg = bytes
        } else {
            jpeg = try generatedJPEG(title: draft.book.title, author: draft.book.author, recipe: draft.recipe)
        }
        try Task.checkCancellation()
        let name: String
        if let vault {
            name = try vault.writeEncryptedCover(data: jpeg)
        } else {
            name = "\(UUID().uuidString.lowercased()).jpg"
            try jpeg.write(to: paths.coversDir.appendingPathComponent(name), options: .atomic)
        }
        return LibraryCoverChange(book: draft.book, recipe: draft.recipe, newName: name)
    }

    static func remove(_ names: Set<String>, from directory: URL) {
        for name in names where LibraryPaths.isSafeFileName(name) {
            let url = directory.appendingPathComponent(name)
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    private static func canvas(scale: CGFloat = 1) -> UIGraphicsImageRenderer {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: CGSize(width: 600, height: 900), format: format)
    }

    private static func color(_ hex: Int, alpha: CGFloat = 1) -> UIColor {
        UIColor(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }

    private static func curatedPalettes() -> [(ink: UIColor, paper: UIColor, accent: UIColor, secondary: UIColor)] {
        let raw: [(Int, Int, Int, Int)] = [
            (0x183A40, 0xF1F3EA, 0xD96B43, 0x4E8082), // 0 青黛
            (0x1F2E4D, 0xEEF1F7, 0xE6A73E, 0x567199), // 1 藏蓝
            (0x5B2836, 0xFAF0E8, 0xD66C57, 0x9B5C6B), // 2 绛梅
            (0x1B3B2B, 0xF3F3E6, 0xC89D46, 0x597D67), // 3 墨竹
            (0x3D2D4E, 0xF3EFF8, 0xE07E6F, 0x7A6394), // 4 暮紫
            (0x472E23, 0xF8F0E3, 0xD48A3B, 0x8F634D), // 5 焦糖
            (0x1D4C5C, 0xEBF3F4, 0xC64F43, 0x6AA3AE), // 6 江南天青
            (0x4A251B, 0xF6EAD6, 0xD19733, 0xA8523A), // 7 敦煌赤金
            (0x2F4039, 0xECEFE9, 0xB86A50, 0x7D9589), // 8 莫兰迪灰绿
            (0x131B2E, 0xE9EDF5, 0x53A9C8, 0x8A76D6), // 9 暗夜星海
            (0x4D303A, 0xFAF1F2, 0xDC7A8B, 0xB68F9B), // 10 樱花粉雾
            (0x2E2E2B, 0xF1EEE7, 0xB54836, 0x8A877D)  // 11 枯山水岩
        ]
        return raw.map { (color($0.0), color($0.1), color($0.2), color($0.3)) }
    }

    private static func drawLinearGradient(
        _ cg: CGContext,
        colors: [UIColor],
        locations: [CGFloat]? = nil,
        start: CGPoint,
        end: CGPoint
    ) {
        let space = CGColorSpaceCreateDeviceRGB()
        let cgColors = colors.map(\.cgColor) as CFArray
        guard let gradient = CGGradient(colorsSpace: space, colors: cgColors, locations: locations) else { return }
        cg.drawLinearGradient(gradient, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    private static func drawRadialGlow(
        _ cg: CGContext,
        center: CGPoint,
        radius: CGFloat,
        color: UIColor,
        alpha: CGFloat
    ) {
        let space = CGColorSpaceCreateDeviceRGB()
        let colors = [color.withAlphaComponent(alpha).cgColor, color.withAlphaComponent(0).cgColor] as CFArray
        guard let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1]) else { return }
        cg.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
    }

    private static func drawPaperGrain(_ cg: CGContext, rng: inout CoverRNG, dark: Bool, count: Int = 650) {
        let grainColor = (dark ? UIColor.white : UIColor.black).withAlphaComponent(dark ? 0.032 : 0.024).cgColor
        cg.setFillColor(grainColor)
        for _ in 0..<count {
            let x = rng.range(0, 600)
            let y = rng.range(0, 900)
            let w = rng.range(0.8, 2.2)
            let h = rng.range(0.8, 2.0)
            cg.fill(CGRect(x: x, y: y, width: w, height: h))
        }
        cg.setStrokeColor((dark ? UIColor.white : UIColor.black).withAlphaComponent(dark ? 0.022 : 0.018).cgColor)
        cg.setLineWidth(0.7)
        for _ in 0..<45 {
            let x = rng.range(0, 580)
            let y = rng.range(0, 880)
            let len = rng.range(8, 28)
            cg.move(to: CGPoint(x: x, y: y))
            cg.addLine(to: CGPoint(x: x + len, y: y + rng.range(-3, 3)))
        }
        cg.strokePath()
    }

    private static func drawSpineCrease(_ cg: CGContext) {
        // Subtle physical book spine shadow & highlight along the left edge.
        drawLinearGradient(
            cg,
            colors: [
                UIColor.black.withAlphaComponent(0.16),
                UIColor.black.withAlphaComponent(0.03),
                UIColor.white.withAlphaComponent(0.14),
                UIColor.black.withAlphaComponent(0.04),
                UIColor.clear
            ],
            locations: [0.0, 0.25, 0.55, 0.72, 1.0],
            start: CGPoint(x: 0, y: 0),
            end: CGPoint(x: 28, y: 0)
        )
    }

    private static func drawSeal(_ cg: CGContext, rect: CGRect, fill: UIColor, border: UIColor) {
        cg.saveGState()
        cg.setFillColor(fill.cgColor)
        let path = UIBezierPath(roundedRect: rect, cornerRadius: 5)
        cg.addPath(path.cgPath)
        cg.fillPath()
        cg.setStrokeColor(border.withAlphaComponent(0.85).cgColor)
        cg.setLineWidth(2.4)
        let inner = rect.insetBy(dx: 5, dy: 5)
        cg.stroke(inner)
        // Minimal carved-seal strokes inside.
        cg.setLineWidth(2.2)
        cg.move(to: CGPoint(x: inner.midX, y: inner.minY + 6))
        cg.addLine(to: CGPoint(x: inner.midX, y: inner.maxY - 6))
        cg.move(to: CGPoint(x: inner.minX + 6, y: inner.midY))
        cg.addLine(to: CGPoint(x: inner.maxX - 6, y: inner.midY))
        cg.strokePath()
        cg.restoreGState()
    }

    private static func titleFont(size: CGFloat, serif: Bool) -> UIFont {
        if serif {
            for name in ["STSongti-SC-Bold", "Songti SC", "PingFangSC-Semibold"] {
                if let font = UIFont(name: name, size: size) {
                    return font
                }
            }
            if let desc = UIFont.systemFont(ofSize: size, weight: .bold).fontDescriptor.withDesign(.serif) {
                return UIFont(descriptor: desc, size: size)
            }
        }
        return UIFont.systemFont(ofSize: size, weight: .bold)
    }

    private static func authorFont(size: CGFloat, serif: Bool) -> UIFont {
        if serif {
            for name in ["STSongti-SC-Regular", "Songti SC", "PingFangSC-Regular"] {
                if let font = UIFont(name: name, size: size) {
                    return font
                }
            }
            if let desc = UIFont.systemFont(ofSize: size, weight: .regular).fontDescriptor.withDesign(.serif) {
                return UIFont(descriptor: desc, size: size)
            }
        }
        return UIFont.systemFont(ofSize: size, weight: .medium)
    }

    private static func draw(title: String, author: String, recipe: LibraryCoverRecipe, scale: CGFloat = 1, night: Bool = false) -> UIImage? {
        let palettes = curatedPalettes()
        guard recipe.version == 1, recipe.source == .generated, let template = recipe.template,
              palettes.indices.contains(recipe.palette) else { return nil }
        var p = palettes[recipe.palette]
        let displayTitle = DuplicateBookDetector.displayTitle(title)
        // Keep the stored JPEG and user photos untouched. Draw on tinted stock at night.
        if night {
            let base = p.ink.blended(over: color(0x10141A), ratio: 0.59)
            let type = p.paper.blended(over: color(0xA6A59E), ratio: 0.45)
            let lightStock = ![.cloth, .geometric, .aurora].contains(template)
            p.paper = lightStock ? base : type
            p.ink = lightStock ? type : base
            p.secondary = p.secondary.blended(over: base, ratio: 0.28)
            p.accent = p.accent.blended(over: base, ratio: 0.24)
        }
        var rng = CoverRNG(seed: recipe.seed)
        let dark = template == .cloth || template == .geometric || template == .aurora
        let text = dark ? p.paper : p.ink
        let serif = template != .geometric && template != .aurora

        return canvas(scale: scale).image { output in
            let cg = output.cgContext
            let fullRect = CGRect(x: 0, y: 0, width: 600, height: 900)
            let offset = rng.range(0, 120)

            var titleBox = CGRect(x: 68, y: 108, width: 464, height: 240)
            var authorBox = CGRect(x: 68, y: 381, width: 464, height: 48)
            var centered = recipe.centered
            var authorColor = text.withAlphaComponent(0.78)
            var titleColor = text

            switch template {
            case .landscape:
                drawLinearGradient(
                    cg,
                    colors: [p.paper, p.secondary.withAlphaComponent(0.22).blended(over: p.paper), p.paper],
                    locations: [0, 0.52, 1],
                    start: CGPoint(x: 0, y: 0),
                    end: CGPoint(x: 0, y: 900)
                )
                drawPaperGrain(cg, rng: &rng, dark: false, count: 700)
                let sunCenter = CGPoint(x: 340 + offset * 1.1, y: 485 + rng.range(-25, 25))
                drawRadialGlow(cg, center: sunCenter, radius: 155, color: p.accent, alpha: 0.28)
                cg.setFillColor(p.accent.withAlphaComponent(0.86).cgColor)
                cg.fillEllipse(in: CGRect(x: sunCenter.x - 46, y: sunCenter.y - 46, width: 92, height: 92))
                for layer in 0..<5 {
                    let tLayer = CGFloat(layer)
                    let baseline = 545 + tLayer * 70
                    cg.beginPath()
                    cg.move(to: CGPoint(x: 0, y: 900))
                    let phase = offset * 3 + tLayer * 147
                    for x in stride(from: 0, through: 600, by: 4) {
                        let tx = CGFloat(x) + phase
                        let h = (44 - tLayer * 3) * sin(tx / 108)
                            + 20 * sin(tx / 37 + tLayer)
                            + 6 * sin(tx / 13)
                        cg.addLine(to: CGPoint(x: CGFloat(x), y: baseline + h))
                    }
                    cg.addLine(to: CGPoint(x: 600, y: 900))
                    cg.closePath()
                    let ridgeColor = layer < 2 ? p.secondary : (night ? color(0x0E161C) : p.ink)
                    cg.setFillColor(ridgeColor.withAlphaComponent(0.20 + tLayer * 0.19).cgColor)
                    cg.fillPath()
                    // Mist band between layers
                    if layer == 1 || layer == 3 {
                        drawLinearGradient(
                            cg,
                            colors: [p.paper.withAlphaComponent(0), p.paper.withAlphaComponent(0.32), p.paper.withAlphaComponent(0)],
                            start: CGPoint(x: 0, y: baseline + 5),
                            end: CGPoint(x: 0, y: baseline + 68)
                        )
                    }
                }
                drawSeal(cg, rect: CGRect(x: 68, y: 500, width: 42, height: 42), fill: color(0xB93A32), border: p.paper)

            case .watercolor:
                cg.setFillColor(p.paper.cgColor)
                cg.fill(fullRect)
                for i in 0..<7 {
                    let cx = rng.range(40, 560)
                    let cy = i < 4 ? rng.range(520, 860) : rng.range(60, 420)
                    let r = rng.range(160, 320)
                    let washColor = i % 3 == 0 ? p.accent : (i % 3 == 1 ? p.secondary : p.ink)
                    drawRadialGlow(cg, center: CGPoint(x: cx, y: cy), radius: r, color: washColor, alpha: i < 4 ? 0.24 : 0.11)
                }
                drawPaperGrain(cg, rng: &rng, dark: false, count: 900)
                cg.setStrokeColor(p.ink.withAlphaComponent(0.22).cgColor)
                cg.setLineWidth(1.2)
                cg.stroke(CGRect(x: 44, y: 44, width: 512, height: 812))
                cg.setFillColor(p.accent.withAlphaComponent(0.78).cgColor)
                cg.fill(CGRect(x: 256, y: 448, width: 88, height: 2.5))
                centered = true
                titleBox = CGRect(x: 78, y: 175, width: 444, height: 250)
                authorBox = CGRect(x: 78, y: 472, width: 444, height: 46)

            case .classic:
                cg.setFillColor(p.paper.cgColor)
                cg.fill(fullRect)
                drawPaperGrain(cg, rng: &rng, dark: false, count: 800)
                // Right-side traditional 4-hole thread binding.
                cg.setStrokeColor(p.ink.withAlphaComponent(0.28).cgColor)
                cg.setLineWidth(1.8)
                cg.move(to: CGPoint(x: 544, y: 0))
                cg.addLine(to: CGPoint(x: 544, y: 900))
                cg.strokePath()
                let threadY: [CGFloat] = [140, 340, 560, 760]
                cg.setStrokeColor(p.ink.withAlphaComponent(0.55).cgColor)
                cg.setLineWidth(2.6)
                for y in threadY {
                    cg.move(to: CGPoint(x: 544, y: y))
                    cg.addLine(to: CGPoint(x: 600, y: y))
                    cg.setFillColor(p.ink.withAlphaComponent(0.45).cgColor)
                    cg.fillEllipse(in: CGRect(x: 540, y: y - 4, width: 8, height: 8))
                }
                cg.strokePath()
                // Double border around title slip (题签框).
                let slip = CGRect(x: 78, y: 92, width: 396, height: 440)
                cg.setFillColor((night ? p.secondary.withAlphaComponent(0.18) : UIColor.white.withAlphaComponent(0.55)).cgColor)
                cg.fill(slip)
                cg.setStrokeColor(p.ink.cgColor)
                cg.setLineWidth(3.0)
                cg.stroke(slip)
                cg.setLineWidth(1.2)
                cg.stroke(slip.insetBy(dx: 10, dy: 10))
                drawSeal(cg, rect: CGRect(x: 112, y: 690, width: 52, height: 52), fill: color(0xB4362E), border: p.paper)
                cg.setFillColor(p.secondary.withAlphaComponent(0.25).cgColor)
                cg.fill(CGRect(x: 78, y: 762, width: 396, height: 3))
                centered = true
                titleBox = slip.insetBy(dx: 34, dy: 52)
                authorBox = CGRect(x: 112, y: 580, width: 328, height: 48)

            case .botanical:
                cg.setFillColor(p.paper.cgColor)
                cg.fill(fullRect)
                drawRadialGlow(cg, center: CGPoint(x: 300, y: 640), radius: 280, color: p.secondary, alpha: 0.14)
                drawPaperGrain(cg, rng: &rng, dark: false, count: 650)
                // Elegant double frame with corner squares.
                let frame = CGRect(x: 42, y: 42, width: 516, height: 816)
                cg.setStrokeColor(p.ink.withAlphaComponent(0.42).cgColor)
                cg.setLineWidth(2.0)
                cg.stroke(frame)
                cg.setLineWidth(0.9)
                cg.stroke(frame.insetBy(dx: 9, dy: 9))
                // Procedural botanical branch & paired leaves.
                cg.saveGState()
                let stemColor = p.ink.withAlphaComponent(0.72).cgColor
                cg.setStrokeColor(stemColor)
                cg.setLineWidth(3.0)
                cg.setLineCap(.round)
                let start = CGPoint(x: 240 + rng.range(-30, 30), y: 840)
                let tip = CGPoint(x: 320 + rng.range(-40, 40), y: 515)
                let ctrl1 = CGPoint(x: 190 + rng.range(-30, 40), y: 710)
                let ctrl2 = CGPoint(x: 390 + rng.range(-40, 30), y: 620)
                cg.move(to: start)
                cg.addCurve(to: tip, control1: ctrl1, control2: ctrl2)
                cg.strokePath()
                for step in 1...7 {
                    let t = CGFloat(step) / 8.0
                    let u = 1 - t
                    let bx = u*u*u*start.x + 3*u*u*t*ctrl1.x + 3*u*t*t*ctrl2.x + t*t*t*tip.x
                    let by = u*u*u*start.y + 3*u*u*t*ctrl1.y + 3*u*t*t*ctrl2.y + t*t*t*tip.y
                    for side in [-1.0, 1.0] {
                        cg.saveGState()
                        cg.translateBy(x: bx, y: by)
                        let angle = CGFloat(side) * rng.range(0.55, 1.05) - 0.15
                        cg.rotate(by: angle)
                        let leafLen = rng.range(48, 86) * (1 - t * 0.42)
                        let leafW = leafLen * 0.36
                        let leaf = UIBezierPath()
                        leaf.move(to: .zero)
                        leaf.addQuadCurve(to: CGPoint(x: 0, y: -leafLen), controlPoint: CGPoint(x: -leafW, y: -leafLen * 0.48))
                        leaf.addQuadCurve(to: .zero, controlPoint: CGPoint(x: leafW, y: -leafLen * 0.48))
                        let leafColor = step % 2 == 0 ? p.secondary : p.ink
                        cg.setFillColor(leafColor.withAlphaComponent(0.32 + t * 0.25).cgColor)
                        cg.addPath(leaf.cgPath)
                        cg.fillPath()
                        cg.restoreGState()
                    }
                }
                // Blossom bud at tip.
                drawRadialGlow(cg, center: tip, radius: 42, color: p.accent, alpha: 0.42)
                cg.setFillColor(p.accent.withAlphaComponent(0.85).cgColor)
                cg.fillEllipse(in: CGRect(x: tip.x - 14, y: tip.y - 14, width: 28, height: 28))
                cg.restoreGState()
                centered = true
                titleBox = CGRect(x: 78, y: 112, width: 444, height: 280)
                authorBox = CGRect(x: 78, y: 406, width: 444, height: 44)

            case .cloth:
                drawLinearGradient(
                    cg,
                    colors: [p.ink, p.ink.blended(over: .black, ratio: 0.22)],
                    start: CGPoint(x: 0, y: 0),
                    end: CGPoint(x: 600, y: 900)
                )
                // Fine linen cross-hatch texture.
                cg.setFillColor(p.paper.withAlphaComponent(0.055).cgColor)
                for x in stride(from: 0, to: 600, by: 4) { cg.fill(CGRect(x: CGFloat(x), y: 0, width: 1, height: 900)) }
                for y in stride(from: 0, to: 900, by: 5) { cg.fill(CGRect(x: 0, y: CGFloat(y), width: 600, height: 1)) }
                // Foil-gold double frame & corner ornaments.
                cg.setStrokeColor(p.accent.withAlphaComponent(0.92).cgColor)
                cg.setLineWidth(3.0)
                cg.stroke(CGRect(x: 36, y: 36, width: 528, height: 828))
                cg.setLineWidth(1.2)
                cg.stroke(CGRect(x: 48, y: 48, width: 504, height: 804))
                for corner in [CGPoint(x: 48, y: 48), CGPoint(x: 552, y: 48), CGPoint(x: 48, y: 852), CGPoint(x: 552, y: 852)] {
                    cg.setFillColor(p.accent.cgColor)
                    cg.fillEllipse(in: CGRect(x: corner.x - 5, y: corner.y - 5, width: 10, height: 10))
                }
                // Centered collector's medallion.
                cg.saveGState()
                cg.translateBy(x: 300, y: 690)
                cg.setStrokeColor(p.accent.withAlphaComponent(0.75).cgColor)
                cg.setLineWidth(1.6)
                for _ in 0..<12 {
                    cg.rotate(by: .pi / 6)
                    cg.strokeEllipse(in: CGRect(x: -18, y: -82, width: 36, height: 82))
                }
                cg.setFillColor(p.accent.cgColor)
                cg.fillEllipse(in: CGRect(x: -12, y: -12, width: 24, height: 24))
                cg.restoreGState()
                // Decorative divider under title.
                cg.setFillColor(p.accent.withAlphaComponent(0.8).cgColor)
                cg.fill(CGRect(x: 210, y: 432, width: 180, height: 2.5))
                centered = true
                titleBox = CGRect(x: 78, y: 120, width: 444, height: 295)
                authorBox = CGRect(x: 78, y: 454, width: 444, height: 48)

            case .paper:
                cg.setFillColor(p.paper.cgColor)
                cg.fill(fullRect)
                drawPaperGrain(cg, rng: &rng, dark: false, count: 750)
                // Top minimal accent bar.
                cg.setFillColor(p.ink.cgColor)
                cg.fill(CGRect(x: 0, y: 0, width: 600, height: 18))
                // Japanese-style obi waist band (腰封).
                let obi = CGRect(x: 0, y: 615, width: 600, height: 215)
                cg.setFillColor(p.accent.withAlphaComponent(0.92).cgColor)
                cg.fill(obi)
                cg.setFillColor(p.paper.withAlphaComponent(0.28).cgColor)
                cg.fill(CGRect(x: 0, y: obi.minY + 14, width: 600, height: 1.5))
                cg.fill(CGRect(x: 0, y: obi.maxY - 14, width: 600, height: 1.5))
                drawSeal(cg, rect: CGRect(x: 472, y: 696, width: 58, height: 58), fill: p.ink, border: p.paper)
                // Minimal subtle circle motif above obi.
                drawRadialGlow(cg, center: CGPoint(x: 465, y: 500), radius: 110, color: p.secondary, alpha: 0.20)
                centered = false
                titleBox = CGRect(x: 68, y: 120, width: 464, height: 320)
                authorBox = CGRect(x: 68, y: 696, width: 380, height: 56)
                authorColor = night ? color(0xEADCCE) : p.paper.withAlphaComponent(0.95)

            case .geometric:
                cg.setFillColor(p.ink.cgColor)
                cg.fill(fullRect)
                // Bold Bauhaus composition.
                cg.setFillColor(p.secondary.withAlphaComponent(0.75).cgColor)
                cg.fill(CGRect(x: 0, y: 490, width: 320, height: 410))
                cg.setFillColor(p.accent.cgColor)
                cg.fillEllipse(in: CGRect(x: 110 + offset * 0.8, y: 515, width: 360, height: 360))
                cg.setFillColor(p.paper.withAlphaComponent(night ? 0.42 : 0.92).cgColor)
                cg.beginPath()
                cg.move(to: CGPoint(x: 600, y: 465))
                cg.addLine(to: CGPoint(x: 600, y: 900))
                cg.addLine(to: CGPoint(x: 120, y: 900))
                cg.closePath()
                cg.fillPath()
                // Concentric rings.
                cg.setStrokeColor(p.ink.cgColor)
                cg.setLineWidth(10)
                cg.strokeEllipse(in: CGRect(x: 345, y: 695, width: 170, height: 170))
                cg.setLineWidth(4)
                cg.strokeEllipse(in: CGRect(x: 375, y: 725, width: 110, height: 110))
                // Subtle Swiss dot matrix.
                cg.setFillColor(p.paper.withAlphaComponent(0.16).cgColor)
                for row in 0..<4 {
                    for col in 0..<6 {
                        cg.fillEllipse(in: CGRect(x: 68 + CGFloat(col) * 26, y: 545 + CGFloat(row) * 26, width: 4, height: 4))
                    }
                }
                centered = false
                titleBox = CGRect(x: 68, y: 96, width: 464, height: 320)
                authorBox = CGRect(x: 68, y: 422, width: 464, height: 44)

            case .aurora:
                drawLinearGradient(
                    cg,
                    colors: [p.ink, p.secondary.blended(over: p.ink, ratio: 0.45), p.ink.blended(over: .black, ratio: 0.3)],
                    locations: [0, 0.55, 1],
                    start: CGPoint(x: 0, y: 0),
                    end: CGPoint(x: 600, y: 900)
                )
                drawRadialGlow(cg, center: CGPoint(x: 110 + offset, y: 620), radius: 340, color: p.accent, alpha: 0.55)
                drawRadialGlow(cg, center: CGPoint(x: 490 - offset * 0.6, y: 740), radius: 310, color: p.secondary, alpha: 0.58)
                drawRadialGlow(cg, center: CGPoint(x: 420, y: 200), radius: 240, color: p.accent, alpha: 0.24)
                // Soft translucent frosted glass panel frame.
                let glass = CGRect(x: 44, y: 52, width: 512, height: 796)
                cg.setStrokeColor(UIColor.white.withAlphaComponent(0.26).cgColor)
                cg.setLineWidth(1.5)
                cg.addPath(UIBezierPath(roundedRect: glass, cornerRadius: 20).cgPath)
                cg.strokePath()
                // Starlight dust.
                for _ in 0..<55 {
                    let sx = rng.range(52, 548)
                    let sy = rng.range(60, 840)
                    let sr = rng.range(1.0, 2.8)
                    cg.setFillColor(UIColor.white.withAlphaComponent(rng.range(0.18, 0.58)).cgColor)
                    cg.fillEllipse(in: CGRect(x: sx, y: sy, width: sr, height: sr))
                }
                centered = false
                titleColor = night ? p.paper : .white
                authorColor = titleColor.withAlphaComponent(0.84)
                titleBox = CGRect(x: 78, y: 120, width: 444, height: 320)
                authorBox = CGRect(x: 78, y: 454, width: 444, height: 48)
            }

            drawSpineCrease(cg)
            drawTitle(displayTitle, in: titleBox, centered: centered, color: titleColor, serif: serif)
            if !author.isEmpty, author != "未知作者" {
                let style = NSMutableParagraphStyle()
                style.alignment = centered ? .center : .left
                style.lineBreakMode = .byTruncatingTail
                (String(author.prefix(150)) as NSString).draw(
                    in: authorBox,
                    withAttributes: [
                        .font: authorFont(size: 32, serif: serif),
                        .foregroundColor: authorColor,
                        .paragraphStyle: style
                    ]
                )
            }
        }
    }

    private static func drawTitle(_ title: String, in box: CGRect, centered: Bool, color: UIColor, serif: Bool) {
        let style = NSMutableParagraphStyle()
        style.alignment = centered ? .center : .left
        style.lineBreakMode = .byCharWrapping
        style.lineSpacing = serif ? 8 : 5
        var name = String(title.prefix(180)).replacingOccurrences(of: "\n", with: " ")
        if (8...12).contains(name.count), name.unicodeScalars.allSatisfy({ (0x3400...0x9FFF).contains($0.value) }) {
            let cut = name.index(name.startIndex, offsetBy: (name.count + 1) / 2)
            name.insert("\n", at: cut)
        }
        let text = name as NSString
        let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        // Prefer one generous line for short titles, then balance the final two lines.
        let count = text.length
        let compact = count <= 12 && !String(text).contains(" ")
        let maximum = compact && count <= 7 ? min(100, Int(box.width) / max(count, 1)) : 88
        let sizes = stride(from: maximum, to: 40, by: -3).map { $0 } + [40]
        for size in sizes {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: titleFont(size: CGFloat(size), serif: serif),
                .foregroundColor: color,
                .paragraphStyle: style
            ]
            let actual = text.boundingRect(
                with: CGSize(width: box.width, height: .greatestFiniteMagnitude),
                options: options, attributes: attributes, context: nil
            )
            if size == 40 || (actual.height <= box.height && actual.width <= box.width + 1) {
                var area = box
                area.origin.y += max(0, (box.height - actual.height) * 0.54)
                area.size.height = box.maxY - area.origin.y
                text.draw(with: area, options: options.union(.truncatesLastVisibleLine),
                          attributes: attributes, context: nil)
                break
            }
        }
    }
}

private extension UIColor {
    func blended(over base: UIColor, ratio: CGFloat = 0.5) -> UIColor {
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        guard getRed(&r1, green: &g1, blue: &b1, alpha: &a1),
              base.getRed(&r2, green: &g2, blue: &b2, alpha: &a2) else { return self }
        let t = min(max(ratio, 0), 1)
        return UIColor(red: r1 * (1 - t) + r2 * t,
                       green: g1 * (1 - t) + g2 * t,
                       blue: b1 * (1 - t) + b2 * t,
                       alpha: 1)
    }
}
