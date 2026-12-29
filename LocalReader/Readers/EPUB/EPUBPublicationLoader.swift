import Foundation
import ReadiumShared
import ReadiumStreamer
import UIKit
import WebKit

@MainActor
enum LocalReaderWebPolicy {
    private static var cachedRuleList: WKContentRuleList?
    private static var fallbackAttempted = false
    private(set) static var isBlockingRuleActive = false

    static func remoteBlockingRuleList() async -> WKContentRuleList? {
        if let cachedRuleList {
            return cachedRuleList
        }
        let identifier = "LocalReaderBlockRemoteResources"
        let fallbackIdentifier = "LocalReaderBlockRemoteResourcesFallback"
        let rules = """
        [
          {"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^wss?://"},"action":{"type":"block"}}
        ]
        """
        var resolved: WKContentRuleList?
        do {
            resolved = try await WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: identifier,
                encodedContentRuleList: rules
            )
        } catch {
            NSLog("LocalReaderWebPolicy：编译离线防线规则失败：%@", String(describing: error))
            resolved = try? await WKContentRuleListStore.default().contentRuleList(
                forIdentifier: identifier
            )
        }
        if resolved == nil {
            fallbackAttempted = true
            let fallbackRules = """
            [
              {"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}}
            ]
            """
            do {
                resolved = try await WKContentRuleListStore.default().compileContentRuleList(
                    forIdentifier: fallbackIdentifier,
                    encodedContentRuleList: fallbackRules
                )
            } catch {
                NSLog("LocalReaderWebPolicy：兜底离线防线规则编译失败：%@", String(describing: error))
                isBlockingRuleActive = false
                return nil
            }
        }
        guard let resolved else {
            isBlockingRuleActive = false
            return nil
        }
        cachedRuleList = resolved
        isBlockingRuleActive = true
        return resolved
    }
}

/// 负责打开 EPUB 出版物、解析目录、定位书内资源并读取嵌入图片。
enum EPUBPublicationLoader {
    struct OpenResult {
        let publication: Publication
        let isFixedLayout: Bool
        let initialLocator: Locator?
        let contentRuleLists: [WKContentRuleList]
    }

    enum LoadError: LocalizedError {
        case invalidURL
        case retrieveFailed(String)
        case parseFailed(String)
        case restrictedDRM

        var errorDescription: String? {
            switch self {
            case .invalidURL:
                return "无效的 EPUB 文件地址。"
            case let .retrieveFailed(detail):
                return "无法打开 EPUB：\(detail)"
            case let .parseFailed(detail):
                return "EPUB 解析失败：\(detail)"
            case .restrictedDRM:
                return "该 EPUB 受 DRM 保护，暂不支持打开。"
            }
        }
    }

    @MainActor
    static func open(fileURL: URL, initialLocator: ReadingLocator?) async throws -> OpenResult {
        let httpClient = LocalOnlyHTTPClient()
        let retriever = AssetRetriever(httpClient: httpClient)
        let parser = DefaultPublicationParser(
            httpClient: httpClient,
            assetRetriever: retriever,
            pdfFactory: DefaultPDFDocumentFactory()
        )
        let opener = PublicationOpener(parser: parser)

        guard let absoluteURL = AnyURL(url: fileURL).absoluteURL else {
            throw LoadError.invalidURL
        }
        let retrieveResult = await retriever.retrieve(
            url: absoluteURL,
            hints: FormatHints(mediaType: .epub)
        )
        if Task.isCancelled { throw CancellationError() }
        let asset: Asset
        switch retrieveResult {
        case let .success(value):
            asset = value
        case let .failure(error):
            throw LoadError.retrieveFailed(String(describing: error))
        }

        let openResult = await opener.open(asset: asset, allowUserInteraction: false)
        if Task.isCancelled { throw CancellationError() }
        let publication: Publication
        switch openResult {
        case let .success(value):
            publication = value
        case let .failure(error):
            throw LoadError.parseFailed(String(describing: error))
        }
        if publication.isRestricted {
            throw LoadError.restrictedDRM
        }
        let isFixedLayout = publication.metadata.layout == .fixed
        var decodedInitial: Locator?
        if let initialLocator, case let .epub(data) = initialLocator {
            decodedInitial = try? Locator(jsonData: data)
        }

        let blockingRuleList = await LocalReaderWebPolicy.remoteBlockingRuleList()
        if Task.isCancelled { throw CancellationError() }
        return OpenResult(
            publication: publication,
            isFixedLayout: isFixedLayout,
            initialLocator: decodedInitial,
            contentRuleLists: blockingRuleList.map { [$0] } ?? []
        )
    }

    static func loadTOC(publication: Publication) async -> [TOCEntry] {
        var entries: [TOCEntry] = []
        var serial = 0
        var starts = [String: Double]()
        if case let .success(groups) = await publication.positionsByReadingOrder() {
            for group in groups {
                if let first = group.first, let value = first.locations.totalProgression,
                   (0...1).contains(value) {
                    starts[first.href.string] = value
                }
            }
        }
        var boundaries = [Double?]()

        func visit(_ links: [ReadiumShared.Link], depth: Int) async {
            for link in links {
                guard !Task.isCancelled else { return }
                if let locator = await publication.locate(link),
                   let data = try? locator.jsonData()
                {
                    serial += 1
                    boundaries.append(locator.locations.totalProgression ?? starts[locator.href.string])
                    let title = (link.title ?? locator.title ?? "未命名")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    entries.append(
                        TOCEntry(
                            id: "epub-\(serial)",
                            title: title.isEmpty ? "未命名" : title,
                            depth: depth,
                            locator: .epub(data: data)
                        )
                    )
                }
                if !link.children.isEmpty {
                    await visit(link.children, depth: depth + 1)
                }
            }
        }

        await visit(publication.manifest.tableOfContents, depth: 0)
        if !Task.isCancelled {
            let progress = chapterBoundaries(boundaries)
            for index in entries.indices { entries[index].epubProgression = progress[index] }
        }
        return entries
    }

    /// 保留各资源文件的精确起点；同一文件内的子章节缺少字节偏移，
    /// 仅插值预览位置，跳转仍保留锚点。
    nonisolated static func chapterBoundaries(_ starts: [Double?]) -> [Double] {
        guard !starts.isEmpty else { return [] }
        var result = [Double](repeating: 0, count: starts.count)
        var base = 0
        result[0] = starts[0].flatMap { (0...1).contains($0) ? $0 : nil } ?? 0
        for index in 1...starts.count {
            let next = index == starts.count ? 1.0 : starts[index]
            guard let next, next <= 1, next > result[base] || index == starts.count else { continue }
            for i in (base + 1)..<index {
                result[i] = result[base] + (next - result[base]) * Double(i - base) / Double(index - base)
            }
            if index < starts.count {
                result[index] = next
                base = index
            }
        }
        return result
    }

    /// 提取清单中带 `~slim.` 标记的插图变体路径。
    static func slimArtworkVariants(in publication: Publication?) -> [String] {
        publication?.resources.compactMap { link -> String? in
            guard link.href.contains("~slim."),
                  let url = URLComponents(string: link.href), url.scheme == nil, url.host == nil,
                  BatchImportService.isSafeArchivePath(url.path) else { return nil }
            return url.path
        } ?? []
    }

    /// 归一化相对归档路径：解析 `.` / `..` 分量并拒绝任何越界路径。
    nonisolated private static func normalizeArchivePath(_ raw: String) -> String? {
        var resolved: [Substring] = []
        for part in raw.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." {
                guard !resolved.isEmpty else { return nil }
                resolved.removeLast()
            } else {
                resolved.append(part)
            }
        }
        let joined = resolved.joined(separator: "/")
        return joined.isEmpty ? nil : joined
    }

    /// 优先按精确路径与当前文档相对路径解析书内图片，避免跨目录同名文件冲突。
    nonisolated static func resolveEmbeddedImageHref(
        src: String,
        documentHref: String?,
        resourceHrefs: [String]
    ) -> String? {
        guard !src.isEmpty, let components = URLComponents(string: src) else { return nil }
        guard let candidate = normalizeArchivePath(components.path) else { return nil }
        let safeResources: [(raw: String, path: String)] = resourceHrefs.compactMap { href in
            guard let parts = URLComponents(string: href),
                  parts.scheme == nil, parts.host == nil,
                  BatchImportService.isSafeArchivePath(parts.path) else { return nil }
            return (href, parts.path)
        }
        let exact = safeResources.filter { $0.path == candidate }
        if exact.count == 1 { return exact[0].raw }
        if let documentHref, !documentHref.isEmpty,
           let docPath = URLComponents(string: documentHref)?.path {
            let trimmedDocPath = docPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let docDir = (trimmedDocPath as NSString).deletingLastPathComponent
            if !docDir.isEmpty {
                let relativeCandidate = src.hasPrefix("/") ? candidate : (docDir + "/" + candidate)
                if let normalized = normalizeArchivePath(relativeCandidate) {
                    let relMatches = safeResources.filter { $0.path == normalized }
                    if relMatches.count == 1 { return relMatches[0].raw }
                }
            }
            // 若 src 来自 Readium 本地服务带前缀 URL，且 candidate 包含 docDir 同根路径，
            // 尝试剥离前缀至首个匹配的清单目录。
            let candidateComponents = candidate.split(separator: "/").map(String.init)
            if candidateComponents.count > 1 {
                let dirPrefix = docDir.split(separator: "/").first.map(String.init) ?? ""
                if !dirPrefix.isEmpty, let idx = candidateComponents.firstIndex(of: dirPrefix) {
                    let sliced = candidateComponents[idx...].joined(separator: "/")
                    let slicedMatches = safeResources.filter { $0.path == sliced }
                    if slicedMatches.count == 1 { return slicedMatches[0].raw }
                }
            }
        }
        let suffixMatches = safeResources.filter { candidate.hasSuffix("/" + $0.path) }
        if suffixMatches.count == 1 { return suffixMatches[0].raw }
        return nil
    }

    /// 仅将消息中的本地路径匹配到唯一清单资源并安全读取，绝不直接请求消息 URL。
    static func loadEmbeddedImage(
        from src: String,
        documentHref: String?,
        in publication: Publication?
    ) async -> UIImage? {
        if src.hasPrefix("data:image/") {
            guard src.utf8.count <= 22_000_000 else { return nil }
            return image(fromDataURL: src)
        }
        guard let publication else { return nil }
        guard let href = resolveEmbeddedImageHref(
            src: src,
            documentHref: documentHref,
            resourceHrefs: publication.resources.map(\.href)
        ), let link = publication.resources.first(where: { $0.href == href }),
           let resource = publication.get(link) else { return nil }
        let limit: UInt64 = 16 * 1024 * 1024
        guard case let .success(bytes) = await resource.read(range: 0..<(limit + 1)),
              bytes.count <= limit, let image = UIImage(data: bytes) else { return nil }
        return image
    }

    nonisolated static func image(fromDataURL dataURL: String) -> UIImage? {
        guard let comma = dataURL.firstIndex(of: ",") else { return nil }
        let base64 = String(dataURL[dataURL.index(after: comma)...])
        guard let data = Data(base64Encoded: base64, options: [.ignoreUnknownCharacters]) else {
            return nil
        }
        return UIImage(data: data)
    }
}
