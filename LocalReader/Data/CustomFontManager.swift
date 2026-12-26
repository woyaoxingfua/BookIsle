import CoreText
import Foundation
import UniformTypeIdentifiers
import UIKit

struct CustomFontFace: Codable, Hashable, Identifiable {
    let id: String
    let fileName: String
    let familyName: String
    let styleName: String
    let postScriptName: String
    let format: String

    var displayName: String {
        let family = familyName.trimmingCharacters(in: .whitespacesAndNewlines)
        let style = styleName.trimmingCharacters(in: .whitespacesAndNewlines)
        if family.isEmpty {
            return postScriptName
        }
        if style.isEmpty || style.caseInsensitiveCompare("Regular") == .orderedSame {
            return family
        }
        return "\(family) \(style)"
    }
}

enum CustomFontError: LocalizedError {
    case unsupportedFormat(String)
    case emptyFile
    case tooLarge
    case invalidFont
    case copyFailed

    var errorDescription: String? {
        switch self {
        case let .unsupportedFormat(ext):
            return "不支持 .\(ext) 字体，仅支持 TTF、OTF、TTC。"
        case .emptyFile:
            return "字体文件为空。"
        case .tooLarge:
            return "字体文件过大（上限 80 MB）。"
        case .invalidFont:
            return "字体文件损坏或无法解析，已保留原有字体。"
        case .copyFailed:
            return "无法保存字体文件到本地字体目录。"
        }
    }
}

/// Manages locally imported fonts. Font files are persisted inside
/// `Library/Fonts`, registered with CoreText and never fetched from the network.
final class CustomFontManager {
    static let allowedExtensions: Set<String> = ["ttf", "otf", "ttc"]
    static let maxFileSize: Int64 = 80 * 1024 * 1024

    let paths: LibraryPaths
    private(set) var faces: [CustomFontFace] = []

    init(paths: LibraryPaths) {
        self.paths = paths
    }

    static var allowedContentTypes: [UTType] {
        var types: [UTType] = []
        for ext in ["ttf", "otf", "ttc"] {
            if let type = UTType(filenameExtension: ext), !types.contains(type) {
                types.append(type)
            }
        }
        let font = UTType.font
        if !types.contains(font) {
            types.append(font)
        }
        return types
    }

    static func isAllowedStoredFileName(_ name: String) -> Bool {
        guard LibraryPaths.isSafeFileName(name) else { return false }
        let ext = (name as NSString).pathExtension.lowercased()
        return allowedExtensions.contains(ext) && !name.hasPrefix(".")
    }

    @discardableResult
    func reload() -> [CustomFontFace] {
        let fm = FileManager.default
        try? paths.prepare()
        let urls = (try? fm.contentsOfDirectory(
            at: paths.fontsDir,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        var discovered: [CustomFontFace] = []
        var seen = Set<String>()
        for url in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard Self.isAllowedStoredFileName(url.lastPathComponent) else { continue }
            guard let registered = registerAndDescribe(url: url) else { continue }
            for face in registered where seen.insert(face.id).inserted {
                discovered.append(face)
            }
        }
        faces = discovered
        return discovered
    }

    /// Validates and copies a user-picked font into the local fonts directory.
    /// Returns the faces discovered in that file.
    @discardableResult
    func importFont(from sourceURL: URL) throws -> [CustomFontFace] {
        let accessing = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessing { sourceURL.stopAccessingSecurityScopedResource() } }

        let ext = sourceURL.pathExtension.lowercased()
        guard Self.allowedExtensions.contains(ext) else {
            throw CustomFontError.unsupportedFormat(ext.isEmpty ? "未知" : ext)
        }
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: sourceURL.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw CustomFontError.invalidFont
        }
        let attributes = try fm.attributesOfItem(atPath: sourceURL.path)
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0 else { throw CustomFontError.emptyFile }
        guard size <= Self.maxFileSize else { throw CustomFontError.tooLarge }

        try? paths.prepare()
        let stagingURL = paths.stagingDir.appendingPathComponent("font-\(UUID().uuidString).\(ext)")
        try? fm.removeItem(at: stagingURL)
        do {
            try fm.copyItem(at: sourceURL, to: stagingURL)
        } catch {
            throw CustomFontError.copyFailed
        }
        defer { try? fm.removeItem(at: stagingURL) }

        let stagingSize = ((try? fm.attributesOfItem(atPath: stagingURL.path))?[.size] as? NSNumber)?.int64Value ?? 0
        guard stagingSize > 0 else { throw CustomFontError.emptyFile }
        guard stagingSize <= Self.maxFileSize else { throw CustomFontError.tooLarge }
        guard Self.hasFontSignature(stagingURL) else { throw CustomFontError.invalidFont }
        guard let descriptors = Self.descriptors(at: stagingURL), !descriptors.isEmpty else {
            throw CustomFontError.invalidFont
        }

        let hash = try BookImporter.sha256Hex(of: stagingURL)
        let storedName = "font-\(hash.prefix(16)).\(ext)"
        let destinationURL = paths.fontsDir.appendingPathComponent(storedName)
        if !fm.fileExists(atPath: destinationURL.path) {
            do {
                try fm.createDirectory(at: paths.fontsDir, withIntermediateDirectories: true)
                try fm.moveItem(at: stagingURL, to: destinationURL)
            } catch {
                throw CustomFontError.copyFailed
            }
        }
        guard registerAndDescribe(url: destinationURL) != nil else {
            throw CustomFontError.invalidFont
        }
        reload()
        return faces.filter { $0.fileName == storedName }
    }

    func removeFont(fileName: String) {
        guard Self.isAllowedStoredFileName(fileName) else { return }
        let url = paths.fontsDir.appendingPathComponent(fileName)
        if FileManager.default.fileExists(atPath: url.path) {
            var error: Unmanaged<CFError>?
            CTFontManagerUnregisterFontsForURL(url as CFURL, .process, &error)
            try? FileManager.default.removeItem(at: url)
        }
        reload()
    }

    func fileURL(for face: CustomFontFace) -> URL? {
        guard Self.isAllowedStoredFileName(face.fileName) else { return nil }
        let url = paths.fontsDir.appendingPathComponent(face.fileName)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return nil
        }
        return url
    }

    func face(withID id: String) -> CustomFontFace? {
        faces.first { $0.id == id }
    }

    /// Returns the registered UIFont for a face, or nil so callers can safely
    /// fall back to the selected built-in family.
    func uiFont(forID id: String, size: CGFloat) -> UIFont? {
        guard let face = face(withID: id), let url = fileURL(for: face) else { return nil }
        if UIFont(name: face.postScriptName, size: size) == nil {
            _ = registerAndDescribe(url: url)
        }
        return UIFont(name: face.postScriptName, size: size)
    }

    func resolvedFont(customFontID: String?, fallback: ReaderFontFamily, size: CGFloat) -> UIFont {
        if let customFontID, let font = uiFont(forID: customFontID, size: size) {
            return font
        }
        return fallback.uiFont(size: size)
    }

    // MARK: - CoreText

    private static func hasFontSignature(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 4), data.count == 4 else { return false }
        let bytes = [UInt8](data)
        let tag = String(bytes: bytes, encoding: .ascii) ?? ""
        if tag == "OTTO" || tag == "ttcf" || tag == "true" || tag == "typ1" {
            return true
        }
        return bytes == [0x00, 0x01, 0x00, 0x00]
    }

    /// Lightweight validation shared by import and backup restore. It never
    /// registers the font and never persists anything.
    static func isValidFontFile(at url: URL) -> Bool {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return false
        }
        guard let attributes = try? fm.attributesOfItem(atPath: url.path),
              let size = (attributes[.size] as? NSNumber)?.int64Value,
              size > 0, size <= maxFileSize,
              hasFontSignature(url),
              let descriptors = descriptors(at: url),
              !descriptors.isEmpty
        else {
            return false
        }
        return true
    }

    private static func descriptors(at url: URL) -> [CTFontDescriptor]? {
        let raw = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL)
        return raw as? [CTFontDescriptor]
    }

    @discardableResult
    private func registerAndDescribe(url: URL) -> [CustomFontFace]? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        var error: Unmanaged<CFError>?
        let registered = CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error)
        if !registered {
            let code = (error?.takeRetainedValue() as? NSError)?.code
            if code != CTFontManagerError.alreadyRegistered.rawValue {
                // Registration can fail for missing/corrupt files. Try the
                // descriptor query below as a safe fallback and never crash.
            }
        }
        guard let descriptors = Self.descriptors(at: url), !descriptors.isEmpty else {
            return nil
        }
        let fileName = url.lastPathComponent
        let format = url.pathExtension.lowercased()
        var result: [CustomFontFace] = []
        for descriptor in descriptors {
            let postScript = (CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !postScript.isEmpty else { continue }
            let family = (CTFontDescriptorCopyAttribute(descriptor, kCTFontFamilyNameAttribute) as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let style = (CTFontDescriptorCopyAttribute(descriptor, kCTFontStyleNameAttribute) as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let id = "\(fileName)#\(postScript)"
            result.append(
                CustomFontFace(
                    id: id,
                    fileName: fileName,
                    familyName: family.isEmpty ? postScript : family,
                    styleName: style,
                    postScriptName: postScript,
                    format: format
                )
            )
        }
        return result.isEmpty ? nil : result
    }
}
