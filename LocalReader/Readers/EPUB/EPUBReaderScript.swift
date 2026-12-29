import Foundation

/// WebKit user script injected into every Readium EPUB spread. It handles:
/// 1. local Simplified/Traditional DOM conversion (non-destructive, restorable)
/// 2. footnote/endnote link interception with inline preview payloads
/// 3. body illustration taps for the native full-screen zoom viewer
enum EPUBReaderScript {
    static let messageHandlerName = "localReaderBridge"

    /// Interpret publisher extensions without modifying the source archive or replacing text nodes.
    static let publisherLayout = [
        load("DuokanCompat"),
        load("TypographyEnhance"),
        load("MediaFixer"),
        load("PageCoordinator")
    ].joined(separator: "\n")

    /// Hot-swappable typography stylesheet owner shared by all spreads.
    static let styleEngine = load("StyleEngine")

    /// Single-image XHTML and empty pages painted by a publisher's CSS background.
    static func artwork(variants: [String], fill: Bool = true) -> String {
        let paths = (try? JSONEncoder().encode(variants)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        return artworkTemplate
            .replacingOccurrences(of: "__LR_FILL__", with: fill ? "true" : "false")
            .replacingOccurrences(of: "__LR_VARIANTS__", with: paths)
    }

    static func makeUserScript(initialConversion: ChineseConversionMode) -> String {
        let runtime = ChineseVariantConverter.javaScriptRuntime()
        return bridgeTemplate
            .replacingOccurrences(of: "__LR_MODE__", with: escapeForJS(initialConversion.rawValue))
            .replacingOccurrences(of: "/*__LR_RUNTIME__*/", with: runtime)
    }

    private static let artworkTemplate = load("PageAnalyzer") + "\n" + load("Artwork")
    private static let bridgeTemplate = load("ReaderBridge")

    /// Load only bundled scripts. Insert variable-length payloads last so text
    /// inside a book path or the conversion dictionary is never reinterpreted.
    private static func load(_ name: String) -> String {
        guard let url = Bundle.main.url(forResource: name, withExtension: "js", subdirectory: "EPUBWebScripts"),
              var text = try? String(contentsOf: url, encoding: .utf8) else {
            assertionFailure("Missing bundled EPUB script \(name)")
            NSLog("Missing bundled EPUB script %@", name)
            return ""
        }
        text = text.replacingOccurrences(of: "\r\n", with: "\n")
        if text.last == "\n" { text.removeLast() }
        return text
    }

    private static func escapeForJS(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\n", with: "\\n")
    }
}
