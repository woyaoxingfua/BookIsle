import Foundation
import ReadiumNavigator
import ReadiumShared
import UIKit
import WebKit

@MainActor
protocol EPUBWebBridgeDelegate: AnyObject {
    var bridgeIsFixedLayout: Bool { get }
    var bridgePreferences: ReaderPreferences { get }
    var bridgeTypography: EPUBTypography? { get }
    var bridgeArtworkFill: Bool { get }
    var bridgeCustomFontFamilyName: String? { get }
    var bridgePublication: Publication? { get }

    func bridgeDidUpdateArtworkState(_ active: Bool, for webView: WKWebView)
    func bridgeDidReceiveFootnote(label: String, text: String, runs: [[String: Any]]?)
    func bridgeDidReceiveImagePayload(_ body: [String: Any])
}

private final class EPUBScriptMessageProxy: NSObject, WKScriptMessageHandler {
    weak var owner: EPUBWebBridgeCoordinator?

    init(owner: EPUBWebBridgeCoordinator) {
        self.owner = owner
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard let owner else { return }
        MainActor.assumeIsolated {
            owner.handleScriptMessage(message)
        }
    }
}

/// 负责向 Readium 的每个 WebView 注入脚本、维护已加载 WebView 集合并转发网页桥接消息。
@MainActor
final class EPUBWebBridgeCoordinator {
    weak var delegate: EPUBWebBridgeDelegate?
    private var messageProxy: EPUBScriptMessageProxy?
    private var loadedWebViews = NSHashTable<WKWebView>.weakObjects()

    func setupUserScripts(on userContentController: WKUserContentController) {
        guard let delegate else { return }
        if messageProxy == nil {
            messageProxy = EPUBScriptMessageProxy(owner: self)
        }
        if let messageProxy {
            userContentController.removeScriptMessageHandler(forName: EPUBReaderScript.messageHandlerName)
            userContentController.add(messageProxy, name: EPUBReaderScript.messageHandlerName)
        }
        if !delegate.bridgeIsFixedLayout {
            userContentController.addUserScript(WKUserScript(
                source: EPUBReaderScript.publisherLayout,
                injectionTime: .atDocumentEnd, forMainFrameOnly: true
            ))
            let variants = EPUBPublicationLoader.slimArtworkVariants(in: delegate.bridgePublication)
            userContentController.addUserScript(WKUserScript(
                source: EPUBReaderScript.artwork(variants: variants, fill: delegate.bridgeArtworkFill),
                injectionTime: .atDocumentEnd, forMainFrameOnly: true
            ))
            userContentController.addUserScript(WKUserScript(
                source: EPUBReaderScript.styleEngine,
                injectionTime: .atDocumentEnd, forMainFrameOnly: true
            ))
            userContentController.addUserScript(WKUserScript(
                source: EPUBProseStyle.runtimeApplyScript(
                    typography: delegate.bridgeTypography,
                    fixed: false,
                    customFont: delegate.bridgeCustomFontFamilyName
                ),
                injectionTime: .atDocumentEnd, forMainFrameOnly: true
            ))
        }
        let script = WKUserScript(
            source: EPUBReaderScript.makeUserScript(initialConversion: delegate.bridgePreferences.chineseConversion),
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        )
        userContentController.addUserScript(script)
    }

    func resetLoadedWebViews() {
        loadedWebViews.removeAllObjects()
    }

    func applyCanvasThemeToAll(_ theme: ReaderTheme) {
        for webView in loadedWebViews.allObjects {
            Self.applyCanvasTheme(theme, to: webView)
        }
    }

    func applyArtworkFitToAll(_ fill: Bool) {
        for webView in loadedWebViews.allObjects {
            applyArtworkFit(fill, to: webView)
        }
    }

    func applyVariantToAll(_ mode: ChineseConversionMode) {
        for webView in loadedWebViews.allObjects {
            applyVariant(mode, to: webView)
        }
    }

    func applyRuntimeStyleToAll(typography: EPUBTypography?, customFont: String?) async {
        let script = EPUBProseStyle.runtimeApplyScript(
            typography: typography,
            fixed: false,
            customFont: customFont
        )
        for webView in loadedWebViews.allObjects {
            _ = try? await webView.evaluateJavaScript(script)
        }
    }

    // WebKit 在翻页与回弹时自带底层背景，不反转或重染色出版社图片。
    static func applyCanvasTheme(_ theme: ReaderTheme, to webView: WKWebView) {
        let color = theme.backgroundColor
        webView.backgroundColor = color
        webView.underPageBackgroundColor = color
        webView.scrollView.backgroundColor = color
    }

    nonisolated static func plainText(fromHTML html: String) -> String {
        var text = html
        text = text.replacingOccurrences(
            of: "<br\\s*/?>|</p>|</div>|</li>|</h[1-6]>",
            with: "\n",
            options: [.regularExpression, .caseInsensitive]
        )
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let entities: [(String, String)] = [
            ("&nbsp;", " "),
            ("&amp;", "&"),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&quot;", "\""),
            ("&#39;", "'"),
            ("&apos;", "'"),
        ]
        for (entity, replacement) in entities {
            text = text.replacingOccurrences(of: entity, with: replacement)
        }
        return text
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    fileprivate func handleScriptMessage(_ message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame else { return }
        guard message.name == EPUBReaderScript.messageHandlerName,
              let body = message.body as? [String: Any],
              let type = body["type"] as? String
        else { return }
        switch type {
        case "ready":
            if let webView = message.webView {
                loadedWebViews.add(webView)
                if let delegate {
                    applyArtworkFit(delegate.bridgeArtworkFill, to: webView)
                    Self.applyCanvasTheme(delegate.bridgePreferences.theme, to: webView)
                    applyVariant(delegate.bridgePreferences.chineseConversion, to: webView)
                    if !delegate.bridgeIsFixedLayout {
                        let styleScript = EPUBProseStyle.runtimeApplyScript(
                            typography: delegate.bridgeTypography,
                            fixed: false,
                            customFont: delegate.bridgeCustomFontFamilyName
                        )
                        webView.evaluateJavaScript(styleScript, completionHandler: nil)
                    }
                }
            }
        case "artworkState":
            guard let webView = message.webView, let active = body["active"] as? Bool else { return }
            delegate?.bridgeDidUpdateArtworkState(active, for: webView)
        case "footnote":
            let label = body["label"] as? String ?? ""
            let text = body["text"] as? String ?? ""
            delegate?.bridgeDidReceiveFootnote(label: label, text: text, runs: body["runs"] as? [[String: Any]])
        case "image":
            delegate?.bridgeDidReceiveImagePayload(body)
        default:
            break
        }
    }

    private static func jsVariantCode(_ mode: ChineseConversionMode) -> String {
        switch mode {
        case .none: return "none"
        case .simplifiedToTraditional: return "s2t"
        case .traditionalToSimplified: return "t2s"
        }
    }

    private func applyArtworkFit(_ fill: Bool, to webView: WKWebView) {
        let script = "window.__lrSetArtworkFill?.(\(fill ? "true" : "false"))"
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    private func applyVariant(_ mode: ChineseConversionMode, to webView: WKWebView) {
        let code = Self.jsVariantCode(mode)
        let script = "window.__lrApplyVariant && window.__lrApplyVariant('\(code)');"
        webView.evaluateJavaScript(script, completionHandler: nil)
    }
}
