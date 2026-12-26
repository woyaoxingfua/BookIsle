import SwiftUI
import UIKit

/// 纯本地自定义阅读主题方案（背景色 + 文字色 + 可选背景图与透明度）
struct CustomReaderTheme: Identifiable, Codable, Hashable {
    let id: String
    var name: String
    var backgroundHex: String
    var textHex: String
    var backgroundImageName: String?
    var backgroundImageOpacity: Double

    init(
        id: String = UUID().uuidString,
        name: String,
        backgroundHex: String = "#F4EFE6",
        textHex: String = "#2B2620",
        backgroundImageName: String? = nil,
        backgroundImageOpacity: Double = 0.35
    ) {
        self.id = id
        self.name = name
        self.backgroundHex = CustomThemeColorCodec.normalizeHex(backgroundHex) ?? "#F4EFE6"
        self.textHex = CustomThemeColorCodec.normalizeHex(textHex) ?? "#2B2620"
        self.backgroundImageName = backgroundImageName
        self.backgroundImageOpacity = min(max(backgroundImageOpacity, 0.1), 1.0)
    }

    var backgroundUIColor: UIColor {
        CustomThemeColorCodec.uiColor(hex: backgroundHex) ?? UIColor(red: 0.957, green: 0.933, blue: 0.882, alpha: 1)
    }

    var textUIColor: UIColor {
        CustomThemeColorCodec.uiColor(hex: textHex) ?? UIColor(red: 0.161, green: 0.153, blue: 0.137, alpha: 1)
    }

    var secondaryTextUIColor: UIColor {
        textUIColor.withAlphaComponent(0.58)
    }

    var swiftUIBackground: Color { Color(uiColor: backgroundUIColor) }
    var swiftUIText: Color { Color(uiColor: textUIColor) }
    var swiftUISecondary: Color { Color(uiColor: secondaryTextUIColor) }

    var isDarkBackground: Bool {
        var r: CGFloat = 1, g: CGFloat = 1, b: CGFloat = 1, a: CGFloat = 1
        backgroundUIColor.getRed(&r, green: &g, blue: &b, alpha: &a)
        let luminance = 0.299 * r + 0.587 * g + 0.114 * b
        return luminance < 0.45
    }
}

enum CustomThemeColorCodec {
    static func normalizeHex(_ raw: String) -> String? {
        var hex = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6, hex.allSatisfy({ $0.isHexDigit }) else { return nil }
        return "#\(hex)"
    }

    static func uiColor(hex raw: String) -> UIColor? {
        guard let normalized = normalizeHex(raw) else { return nil }
        let value = UInt32(normalized.dropFirst(), radix: 16) ?? 0
        let r = CGFloat((value >> 16) & 0xFF) / 255.0
        let g = CGFloat((value >> 8) & 0xFF) / 255.0
        let b = CGFloat(value & 0xFF) / 255.0
        return UIColor(red: r, green: g, blue: b, alpha: 1)
    }

    static func hexString(from uiColor: UIColor) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
        guard uiColor.getRed(&r, green: &g, blue: &b, alpha: &a) else {
            return "#F4EFE6"
        }
        let ri = Int((min(max(r, 0), 1) * 255).rounded())
        let gi = Int((min(max(g, 0), 1) * 255).rounded())
        let bi = Int((min(max(b, 0), 1) * 255).rounded())
        return String(format: "#%02X%02X%02X", ri, gi, bi)
    }

    static func hexString(from color: Color) -> String {
        hexString(from: UIColor(color))
    }
}

enum CustomThemeStore {
    static func load(from url: URL) -> [CustomReaderTheme] {
        guard let data = try? Data(contentsOf: url),
              let themes = try? JSONDecoder().decode([CustomReaderTheme].self, from: data) else {
            return []
        }
        return themes
    }

    static func save(_ themes: [CustomReaderTheme], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(themes)
        try data.write(to: url, options: .atomic)
    }

    static func importBackgroundImage(from sourceURL: URL, into directory: URL) throws -> String {
        let scoped = sourceURL.startAccessingSecurityScopedResource()
        defer { if scoped { sourceURL.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: sourceURL, options: .mappedIfSafe)
        guard let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else {
            throw LibraryError.importFailed("无法读取所选背景图片。")
        }
        let maxSide: CGFloat = 1600
        let scale = min(1.0, maxSide / max(image.size.width, image.size.height))
        let targetSize = CGSize(
            width: max(1, (image.size.width * scale).rounded()),
            height: max(1, (image.size.height * scale).rounded())
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let resized = UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        guard let jpeg = resized.jpegData(compressionQuality: 0.82) else {
            throw LibraryError.importFailed("无法编码背景图片。")
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileName = "theme-bg-\(UUID().uuidString.lowercased()).jpg"
        try jpeg.write(to: directory.appendingPathComponent(fileName), options: .atomic)
        return fileName
    }

    static func removeUnusedImages(keeping activeNames: Set<String>, in directory: URL) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(atPath: directory.path) else { return }
        for item in items where item.hasPrefix("theme-bg-") && item.hasSuffix(".jpg") && !activeNames.contains(item) {
            try? fm.removeItem(at: directory.appendingPathComponent(item))
        }
    }
}
