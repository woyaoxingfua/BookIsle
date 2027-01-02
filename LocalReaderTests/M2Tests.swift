import CoreGraphics
import CoreText
import JavaScriptCore
import PDFKit
import ReadiumZIPFoundation
import UIKit
import XCTest
@testable import LocalReader

final class M2Tests: XCTestCase {
    private var temporaryDirectories: [URL] = []

    override func tearDown() {
        for url in temporaryDirectories {
            try? FileManager.default.removeItem(at: url)
        }
        temporaryDirectories.removeAll()
        super.tearDown()
    }

    private func makeLibrary() throws -> (LibraryPaths, AppDatabase) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalReaderM2-\(UUID().uuidString)", isDirectory: true)
        temporaryDirectories.append(root)
        let paths = LibraryPaths(root: root)
        try paths.prepare()
        try paths.setActiveDatabaseName("library.sqlite")
        let database = try AppDatabase(url: paths.databaseURL(named: "library.sqlite"))
        return (paths, database)
    }

    private func makeTemporaryFile(name: String, data: Data) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalReaderM2Inputs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        temporaryDirectories.append(directory)
        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func makeSystemFontInput() throws -> URL {
        let candidates: [URL] = [
            "/System/Library/Fonts/Supplemental/Arial Rounded Bold.ttf",
            "/System/Library/Fonts/Supplemental/Andale Mono.ttf",
            "/System/Library/Fonts/Supplemental/Arial.ttf",
            "/System/Library/Fonts/Geneva.ttf",
            "/System/Library/Fonts/Supplemental/Courier New.ttf",
            "/System/Library/Fonts/Supplemental/Courier New Bold.ttf",
            "/System/Library/Fonts/Supplemental/Times New Roman.ttf",
        ].map { URL(fileURLWithPath: $0) }
        for url in candidates {
            let ext = url.pathExtension.lowercased()
            guard ["ttf", "otf", "ttc"].contains(ext) else { continue }
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            guard let data = try? Data(contentsOf: url), !data.isEmpty, data.count <= 5_000_000 else { continue }
            return try makeTemporaryFile(name: "系统样本字体.\(ext)", data: data)
        }
        throw NSError(
            domain: "M2Tests",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "无法在模拟器中找到可用于单测的系统字体"]
        )
    }

    private func rewriteArchive(
        _ sourceURL: URL,
        mutate: (URL) throws -> Void
    ) async throws -> URL {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("LocalReaderM2Archive-\(UUID().uuidString)", isDirectory: true)
        temporaryDirectories.append(root)
        let entriesDir = root.appendingPathComponent("entries", isDirectory: true)
        try fm.createDirectory(at: entriesDir, withIntermediateDirectories: true)
        let source = try await Archive(url: sourceURL, accessMode: .read)
        for entry in try await source.entries() {
            let normalized = entry.path.replacingOccurrences(of: "\\", with: "/")
            guard !normalized.isEmpty else { continue }
            let destination = entriesDir.appendingPathComponent(normalized)
            if entry.type == .directory {
                try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            } else {
                try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                let checksum = try await source.extract(entry, to: destination)
                XCTAssertEqual(checksum, entry.checksum)
            }
        }
        try mutate(entriesDir)
        let outputURL = root.appendingPathComponent("mutated.lrbackup")
        let outputArchive = try await Archive(url: outputURL, accessMode: .create)
        let enumerator = fm.enumerator(at: entriesDir, includingPropertiesForKeys: [.isDirectoryKey], options: [])
        var relatives: [String] = []
        while let item = enumerator?.nextObject() as? URL {
            relatives.append(String(item.standardizedFileURL.path.dropFirst(entriesDir.standardizedFileURL.path.count + 1)))
        }
        relatives.sort()
        for relative in relatives {
            let itemURL = entriesDir.appendingPathComponent(relative)
            let isDirectory = (try? itemURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let archivePath = isDirectory ? (relative.hasSuffix("/") ? relative : relative + "/") : relative
            try await outputArchive.addEntry(with: archivePath, fileURL: itemURL, compressionMethod: .deflate)
        }
        return outputURL
    }

    private func archivePaths(_ url: URL) async throws -> [String] {
        let archive = try await Archive(url: url, accessMode: .read)
        return try await archive.entries().map(\.path)
    }

    // MARK: - Custom fonts

    func testCustomFontImportRegistrationAndFallback() throws {
        let (paths, _) = try makeLibrary()
        let manager = CustomFontManager(paths: paths)
        let input = try makeSystemFontInput()
        let imported = try manager.importFont(from: input)
        XCTAssertFalse(imported.isEmpty, "有效系统字体应可导入并解析出字体面")
        let face = try XCTUnwrap(imported.first)
        XCTAssertTrue(CustomFontManager.isAllowedStoredFileName(face.fileName))
        let storedURL = try XCTUnwrap(manager.fileURL(for: face))
        XCTAssertTrue(storedURL.path.hasPrefix(paths.fontsDir.path + "/"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: storedURL.path))

        let font = try XCTUnwrap(manager.uiFont(forID: face.id, size: 20), "注册后的自定义字体应可解析为 UIFont")
        XCTAssertGreaterThan(font.pointSize, 0)
        XCTAssertEqual(font.fontName, face.postScriptName)

        // A fresh manager instance reloads and registers persisted fonts.
        let reloaded = CustomFontManager(paths: paths)
        let persisted = reloaded.reload()
        XCTAssertTrue(persisted.contains(where: { $0.id == face.id }))
        XCTAssertNotNil(reloaded.uiFont(forID: face.id, size: 18))

        // Missing/corrupt selections safely fall back to the built-in family.
        let fallback = reloaded.resolvedFont(customFontID: "missing-font-id", fallback: .rounded, size: 19)
        XCTAssertEqual(fallback.fontName, ReaderFontFamily.rounded.uiFont(size: 19).fontName)
        XCTAssertNil(reloaded.uiFont(forID: "missing-font-id", size: 19))

        // Corrupt font files are rejected and do not disturb existing fonts.
        let brokenInput = try makeTemporaryFile(name: "损坏字体.ttf", data: Data(repeating: 0x7F, count: 256))
        XCTAssertThrowsError(try manager.importFont(from: brokenInput))
        XCTAssertTrue(manager.faces.contains(where: { $0.id == face.id }))
        XCTAssertEqual(manager.faces.count, persisted.count)

        let unsupported = try makeTemporaryFile(name: "字体.woff2", data: Data([0x77, 0x4F, 0x46, 0x32]))
        XCTAssertThrowsError(try manager.importFont(from: unsupported))

        // Removing the persisted file makes the face unavailable and fallback safe.
        try FileManager.default.removeItem(at: storedURL)
        let afterDeletion = CustomFontManager(paths: paths)
        XCTAssertTrue(afterDeletion.reload().isEmpty)
        XCTAssertNil(afterDeletion.uiFont(forID: face.id, size: 19))
        let fallbackAfterMissing = afterDeletion.resolvedFont(customFontID: face.id, fallback: .serif, size: 19)
        XCTAssertEqual(fallbackAfterMissing.fontName, ReaderFontFamily.serif.uiFont(size: 19).fontName)
    }

    @MainActor
    func testBackupIncludesCustomFontsAndRulesAndRejectsTampering() async throws {
        let (sourcePaths, _) = try makeLibrary()
        let env = AppEnvironment(paths: sourcePaths)
        let fontInput = try makeSystemFontInput()
        let imported = env.importCustomFonts(from: [fontInput])
        XCTAssertFalse(imported.isEmpty)
        XCTAssertEqual(env.customFonts.count, imported.count)
        let storedFontName = try XCTUnwrap(env.customFonts.first?.fileName)

        var chapterConfig = TXTChapterRuleConfig()
        chapterConfig.mode = .custom
        chapterConfig.customPattern = #"^=== .+ ===$"#
        chapterConfig.fixedLength = 1200
        chapterConfig.fixedLengthFallbackEnabled = true
        env.updateChapterRuleConfig(chapterConfig)
        let globalRule = TXTRenderRule(name: "全局去广告", pattern: #"(?m)^广告：.*\n?"#, replacement: "")
        let bookRule = TXTRenderRule(name: "本书净化", pattern: "水印", replacement: "")
        env.upsertRenderRule(globalRule, scope: .global)
        env.upsertRenderRule(bookRule, scope: .book("book-1"))
        XCTAssertEqual(env.effectiveRenderRules(for: "book-1").count, 2)
        XCTAssertEqual(env.effectiveRenderRules(for: "book-2").count, 1)

        let backupURL = try await BackupService.export(database: env.database, paths: sourcePaths)
        defer { try? FileManager.default.removeItem(at: backupURL) }
        let entries = try await archivePaths(backupURL)
        XCTAssertTrue(entries.contains(where: { $0.hasPrefix("Fonts/") && $0.hasSuffix(storedFontName) }))
        XCTAssertTrue(entries.contains("Rules/txt-rules.json"))
        let manifest = try await BackupService.inspectManifest(from: backupURL)
        XCTAssertEqual(manifest.fontsDirectoryName, "Fonts")
        XCTAssertEqual(manifest.rulesDirectoryName, "Rules")

        let (destPaths, _) = try makeLibrary()
        let newName = try await BackupService.restore(from: backupURL, paths: destPaths)
        XCTAssertEqual(destPaths.activeDatabaseName(), newName)
        let restoredEnv = AppEnvironment(paths: destPaths)
        XCTAssertEqual(restoredEnv.customFonts.map(\.id), env.customFonts.map(\.id))
        XCTAssertTrue(FileManager.default.fileExists(atPath: destPaths.fontsDir.appendingPathComponent(storedFontName).path))
        XCTAssertEqual(restoredEnv.txtRules.chapter, chapterConfig.clamped())
        XCTAssertEqual(restoredEnv.txtRules.globalRenderRules.map(\.pattern), [globalRule.pattern])
        XCTAssertEqual(restoredEnv.txtRules.bookRenderRules["book-1"]?.map(\.pattern), [bookRule.pattern])
        let found = try await restoredEnv.scanBooks("不存在的关键词")
        XCTAssertTrue(found.isEmpty)

        // Destination library with its own font and rules; a tampered backup
        // (CRC valid, font content corrupt) must fail and preserve everything.
        let (protectedPaths, _) = try makeLibrary()
        let protectedEnv = AppEnvironment(paths: protectedPaths)
        let protectedFonts = protectedEnv.importCustomFonts(from: [try makeSystemFontInput()])
        let protectedFontName = try XCTUnwrap(protectedFonts.first?.fileName)
        protectedEnv.upsertRenderRule(globalRule, scope: .global)
        protectedEnv.updateChapterRuleConfig(chapterConfig)
        let protectedRulesData = try Data(contentsOf: protectedPaths.rulesURL)
        let protectedBookCount = try protectedEnv.database.bookCount()

        let tamperedURL = try await rewriteArchive(backupURL) { entriesDir in
            let fontURL = entriesDir.appendingPathComponent("Fonts/\(storedFontName)")
            try Data(repeating: 0x00, count: 128).write(to: fontURL)
        }
        defer { try? FileManager.default.removeItem(at: tamperedURL) }
        do {
            _ = try await BackupService.restore(from: tamperedURL, paths: protectedPaths)
            XCTFail("损坏字体备份不应恢复成功")
        } catch let error as LibraryError {
            guard case .invalidBackup = error else {
                return XCTFail("错误类型不符：\(error)")
            }
        }
        XCTAssertEqual(try protectedEnv.database.bookCount(), protectedBookCount)
        XCTAssertTrue(FileManager.default.fileExists(atPath: protectedPaths.fontsDir.appendingPathComponent(protectedFontName).path))
        XCTAssertEqual(try Data(contentsOf: protectedPaths.rulesURL), protectedRulesData)
        XCTAssertEqual(protectedEnv.txtRules.chapter, chapterConfig.clamped())
    }

    // MARK: - TXT chapters & render rules

    func testTXTChapterPresetsCustomRegexAndFixedSlicing() {
        let standard = "书名\n作者：甲\n\n第一章 开始\n正文一\n第二章 继续\n正文二\n"
        let defaultResult = TXTChapterDetector.detect(in: standard, config: .default)
        XCTAssertEqual(defaultResult.matchedHeadingCount, 2)
        XCTAssertEqual(defaultResult.chapters.map(\.title), ["第一章 开始", "第二章 继续"])
        XCTAssertNil(defaultResult.patternError)

        let webNovel = """
        第1章 初遇
        正文
        【第2章 星海】
        正文
        完本感言
        谢谢大家
        """
        var webConfig = TXTChapterRuleConfig()
        webConfig.mode = .builtIn
        webConfig.presetID = "webNovel"
        let webResult = TXTChapterDetector.detect(in: webNovel, config: webConfig)
        XCTAssertEqual(webResult.matchedHeadingCount, 3)
        XCTAssertTrue(webResult.chapters.map(\.title).contains("【第2章 星海】"))
        XCTAssertTrue(webResult.chapters.map(\.title).contains("完本感言"))

        let lightNovel = """
        Chapter 1 序幕
        正文
        第2话 相遇
        正文
        幕间
        正文
        1. 小标题
        正文
        """
        var lightConfig = TXTChapterRuleConfig()
        lightConfig.presetID = "lightNovel"
        let lightResult = TXTChapterDetector.detect(in: lightNovel, config: lightConfig)
        XCTAssertEqual(lightResult.matchedHeadingCount, 4)

        let customText = "=== 第一幕 ===\n内容一\n=== 第二幕 ===\n内容二\n=== 第三幕 ===\n内容三\n"
        let customConfig = TXTChapterRuleConfig(mode: .custom, customPattern: #"^=== .+ ===$"#)
        let customResult = TXTChapterDetector.detect(in: customText, config: customConfig)
        XCTAssertNil(customResult.patternError)
        XCTAssertEqual(customResult.matchedHeadingCount, 3)
        XCTAssertEqual(customResult.chapters.map(\.title), ["=== 第一幕 ===", "=== 第二幕 ===", "=== 第三幕 ==="])
        XCTAssertEqual(customResult.chapters.map(\.startUTF16).first, 0)

        let invalidConfig = TXTChapterRuleConfig(mode: .custom, customPattern: "[")
        let invalidResult = TXTChapterDetector.detect(in: customText, config: invalidConfig)
        XCTAssertNotNil(invalidResult.patternError)
        XCTAssertFalse(invalidResult.chapters.isEmpty)
        XCTAssertEqual(invalidResult.chapters.first?.title, "全文")

        let noMatchConfig = TXTChapterRuleConfig(mode: .custom, customPattern: #"^NO_MATCH$"#)
        let noMatch = TXTChapterDetector.detect(in: customText, config: noMatchConfig)
        XCTAssertEqual(noMatch.matchedHeadingCount, 0)
        XCTAssertEqual(noMatch.chapters.map(\.title), ["全文"])

        var fallbackConfig = noMatchConfig
        fallbackConfig.fixedLength = 100
        fallbackConfig.fixedLengthFallbackEnabled = true
        let longText = (0..<40).map { "第\($0)行，这是一段用于验证固定字数切片兜底与原文偏移连续性的文字。\n" }.joined()
        let fallback = TXTChapterDetector.detect(in: longText, config: fallbackConfig)
        XCTAssertTrue(fallback.usedFixedLengthFallback)
        XCTAssertGreaterThan(fallback.chapters.count, 1)

        let nsLong = longText as NSString
        let fixedConfig = TXTChapterRuleConfig(mode: .fixedLength, fixedLength: 100)
        let fixed = TXTChapterDetector.detect(in: longText, config: fixedConfig)
        XCTAssertGreaterThan(fixed.chapters.count, 3)
        XCTAssertEqual(fixed.chapters.first?.startUTF16, 0)
        XCTAssertEqual(fixed.chapters.last?.endUTF16, nsLong.length)
        var cursor = 0
        for chapter in fixed.chapters {
            XCTAssertEqual(chapter.startUTF16, cursor)
            XCTAssertGreaterThan(chapter.lengthUTF16, 0)
            XCTAssertLessThanOrEqual(chapter.lengthUTF16, 100)
            cursor = chapter.endUTF16
        }
        XCTAssertEqual(cursor, nsLong.length)
    }

    func testTXTChapterConfigRoundTripAndLegacyPreferences() throws {
        var config = TXTChapterRuleConfig()
        config.mode = .custom
        config.customPattern = #"^第.+章$"#
        config.fixedLength = 99_999
        config.fixedLengthFallbackEnabled = true
        let decoded = try JSONDecoder().decode(TXTChapterRuleConfig.self, from: JSONEncoder().encode(config))
        XCTAssertEqual(decoded.fixedLength, 50_000)
        XCTAssertEqual(decoded.mode, .custom)
        XCTAssertEqual(decoded.customPattern, config.customPattern)

        let legacy = Data(#"{"theme":"dark","fontSize":19,"lineSpacing":8,"horizontalPadding":22}"#.utf8)
        let prefs = try JSONDecoder().decode(ReaderPreferences.self, from: legacy)
        XCTAssertNil(prefs.customFontID)
        XCTAssertEqual(prefs.pageTurnTapPreset, .classic)
        XCTAssertEqual(prefs.pageTurnMode, .coverSmooth)
        XCTAssertEqual(prefs.chineseConversion, .none)
        XCTAssertFalse(prefs.pdfAutoCropWhitespace)
        XCTAssertFalse(prefs.pdfNightInvertFilter)
    }

    func testPlainTextQuickReplaceEscapesICUTemplate() {
        let rule = TXTRenderRule(
            pattern: NSRegularExpression.escapedPattern(for: "X"),
            replacement: NSRegularExpression.escapedTemplate(for: "$0\\1"),
            isEnabled: true,
            dialect: .icu
        )
        let result = TXTRenderSanitizer.sanitize(text: "前X后", rules: [rule], conversion: .none)
        XCTAssertEqual(result.renderedText, "前$0\\1后")
    }

    func testPythonRegexDialectSupportsNamedGroupsBackreferencesAndTemplates() {
        let named = TXTRenderRule(
            name: "Python 命名分组",
            pattern: #"(?P<word>星河)\s+(?P=word)"#,
            replacement: #"\g<word>"#,
            dialect: .python
        )
        let namedResult = TXTRenderSanitizer.sanitize(
            text: "前 星河 星河 后", rules: [named], conversion: .none
        )
        XCTAssertEqual(namedResult.renderedText, "前 星河 后")

        let numeric = TXTRenderRule(
            pattern: #"(星河)(\d)"#, replacement: #"\2-\1"#, dialect: .python
        )
        XCTAssertEqual(
            TXTRenderSanitizer.sanitize(text: "星河7", rules: [numeric], conversion: .none).renderedText,
            "7-星河"
        )

        let unambiguous = TXTRenderRule(
            pattern: "(a)", replacement: #"\g<1>0\n"#, dialect: .python
        )
        XCTAssertEqual(
            TXTRenderSanitizer.sanitize(text: "a", rules: [unambiguous], conversion: .none).renderedText,
            "a0\n"
        )
        let pythonDollar = TXTRenderRule(pattern: "(a)", replacement: "$1", dialect: .python)
        XCTAssertEqual(
            TXTRenderSanitizer.sanitize(text: "a", rules: [pythonDollar], conversion: .none).renderedText,
            "$1",
            "Python 替换中的 $ 不是分组引用"
        )

        let missing = TXTRenderRule(pattern: "(a)", replacement: #"\g<missing>"#, dialect: .python)
        XCTAssertNotNil(TXTRenderSanitizer.validateRule(missing))
    }

    func testPythonRegexAbsoluteEndAndLegacyDialectDecoding() throws {
        let absoluteZ = TXTRenderRule(pattern: #"广告\Z"#, dialect: .python)
        XCTAssertEqual(
            TXTRenderSanitizer.sanitize(text: "广告\n", rules: [absoluteZ], conversion: .none).renderedText,
            "广告\n",
            "Python 的 \\Z 不能在末尾换行之前匹配"
        )
        let absoluteLowercaseZ = TXTRenderRule(pattern: #"广告\z"#, dialect: .python)
        XCTAssertEqual(
            TXTRenderSanitizer.sanitize(text: "广告", rules: [absoluteLowercaseZ], conversion: .none).renderedText,
            ""
        )

        let legacyRuleData = Data(#"{"id":"legacy","name":"","pattern":"(a)","replacement":"$1","isEnabled":true}"#.utf8)
        let legacyRule = try JSONDecoder().decode(TXTRenderRule.self, from: legacyRuleData)
        XCTAssertEqual(legacyRule.dialect, .icu)
        let legacyConfig = try JSONDecoder().decode(TXTChapterRuleConfig.self, from: Data(#"{"mode":"custom","customPattern":"^第.+章$"}"#.utf8))
        XCTAssertEqual(legacyConfig.customDialect, .icu)

        let encodedRule = try JSONEncoder().encode(namedRuleForRoundTrip())
        XCTAssertEqual(try JSONDecoder().decode(TXTRenderRule.self, from: encodedRule).dialect, .python)
        let pythonConfig = TXTChapterRuleConfig(mode: .custom, customPattern: #"^(?P<title>第\d+章.*)$"#, customDialect: .python)
        let decodedConfig = try JSONDecoder().decode(TXTChapterRuleConfig.self, from: JSONEncoder().encode(pythonConfig))
        XCTAssertEqual(decodedConfig.customDialect, .python)
        let chapters = TXTChapterDetector.detect(in: "第1章 开始\n正文\n第2章 继续\n正文", config: pythonConfig)
        XCTAssertNil(chapters.patternError)
        XCTAssertEqual(chapters.chapters.map(\.title), ["第1章 开始", "第2章 继续"])
    }

    private func namedRuleForRoundTrip() -> TXTRenderRule {
        TXTRenderRule(pattern: #"(?P<word>星河)"#, replacement: #"\g<word>"#, dialect: .python)
    }

    func testTXTRenderRulesSanitizeWithoutMutatingOriginalAndPreserveLocators() {
        let original = """
        第一章 开始
        这里是正文第一段，欢迎阅读。求收藏求推荐！
        广告：请访问某网站获取更多内容。
        这里是正文第二段，星河样本出现了。
        第二章 继续
        这里是第二章的正文，包含星河样本和广告词。
        广告：请访问某网站获取更多内容。
        """
        let rules = [
            TXTRenderRule(name: "删广告行", pattern: #"广告：[^\n]*\n?"#, replacement: "", isEnabled: true),
            TXTRenderRule(name: "删求票", pattern: "求收藏求推荐！", replacement: "", isEnabled: true),
            TXTRenderRule(name: "停用规则", pattern: "正文", replacement: "不应替换", isEnabled: false),
            TXTRenderRule(name: "无效正则", pattern: "[", replacement: "", isEnabled: true),
            TXTRenderRule(name: "标注星河", pattern: "(星河样本)", replacement: "【$1】", isEnabled: true),
        ]
        let sanitized = TXTRenderSanitizer.sanitize(text: original, rules: rules, conversion: .none)
        XCTAssertFalse(sanitized.isIdentity)
        XCTAssertEqual(sanitized.originalText, original)
        XCTAssertEqual(sanitized.originalText, original, "规则不得修改原始文本")
        XCTAssertFalse(sanitized.renderedText.contains("广告："))
        XCTAssertFalse(sanitized.renderedText.contains("求收藏求推荐！"))
        XCTAssertFalse(sanitized.renderedText.contains("不应替换"))
        XCTAssertEqual(sanitized.renderedText.components(separatedBy: "【星河样本】").count - 1, 2)
        XCTAssertEqual(sanitized.originalMap.count, sanitized.renderedText.utf16.count + 1)
        for index in 1..<sanitized.originalMap.count {
            XCTAssertGreaterThanOrEqual(sanitized.originalMap[index], sanitized.originalMap[index - 1])
        }

        let nsOriginal = original as NSString
        let nsRendered = sanitized.renderedText as NSString
        let originalRange = nsOriginal.range(of: "星河样本")
        let renderedRange = nsRendered.range(of: "【星河样本】")
        XCTAssertNotEqual(originalRange.location, NSNotFound)
        XCTAssertNotEqual(renderedRange.location, NSNotFound)
        XCTAssertEqual(sanitized.renderedRange(forOriginal: originalRange), renderedRange)
        XCTAssertEqual(sanitized.originalRange(forRendered: renderedRange), originalRange)

        // Deletions before the match shift rendered offsets but original offsets remain accurate.
        let firstRendered = nsRendered.range(of: "这里是正文第二段")
        let firstOriginal = nsOriginal.range(of: "这里是正文第二段")
        XCTAssertNotEqual(firstRendered.location, NSNotFound)
        XCTAssertLessThan(firstRendered.location, firstOriginal.location)
        XCTAssertEqual(sanitized.originalRange(forRendered: firstRendered), firstOriginal)

        // Disabled/invalid rules alone produce a safe identity result.
        let noEffective = TXTRenderSanitizer.sanitize(
            text: original,
            rules: [rules[2], rules[3]],
            conversion: .none
        )
        XCTAssertTrue(noEffective.isIdentity)
        XCTAssertEqual(noEffective.renderedText, original)
    }

    @MainActor
    func testTXTControllerRenderRulesKeepOriginalOffsetsAndFileUntouched() async throws {
        let original = """
        第一章 开始
        这里是正文第一段，欢迎阅读。求收藏求推荐！
        广告：请访问某网站获取更多内容。
        这里是正文第二段，星河样本出现了。
        第二章 继续
        这里是第二章的正文，包含星河样本和广告词。
        广告：请访问某网站获取更多内容。
        """
        let (paths, database) = try makeLibrary()
        let inputURL = try makeTemporaryFile(name: "净化测试.txt", data: Data(original.utf8))
        let importer = BookImporter(paths: paths, database: database)
        let book = try await importer.importFile(at: inputURL)
        let chapters = try database.chapters(bookId: book.id)
        XCTAssertEqual(chapters.count, 2)
        let storedURL = paths.fileURL(named: book.fileName)
        let storedDataBefore = try Data(contentsOf: storedURL)

        let rules = [
            TXTRenderRule(name: "删广告行", pattern: #"广告：[^\n]*\n?"#, replacement: "", isEnabled: true),
            TXTRenderRule(name: "删求票", pattern: "求收藏求推荐！", replacement: "", isEnabled: true),
            TXTRenderRule(name: "标注星河", pattern: "(星河样本)", replacement: "【$1】", isEnabled: true),
        ]
        let center = ReaderCommandCenter()
        let controller = TXTReaderViewController(
            fileURL: storedURL,
            chapters: chapters,
            initialLocator: .txt(TXTLocator(chapterIndex: 0, utf16Offset: 0, progression: 0)),
            preferences: ReaderPreferences(theme: .paper, fontSize: 18, lineSpacing: 6, horizontalPadding: 20),
            center: center,
            onProgress: { _, _, _, _ in },
            onSelection: { _ in },
            onToggleChrome: {},
            chapterConfig: .default,
            renderRules: rules
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.layoutIfNeeded()

        XCTAssertFalse(controller.debugRenderedText.contains("广告："))
        XCTAssertFalse(controller.debugRenderedText.contains("求收藏求推荐！"))
        XCTAssertTrue(controller.debugRenderedText.contains("【星河样本】"))
        XCTAssertEqual(try Data(contentsOf: storedURL), storedDataBefore, "渲染层规则绝不能修改本地原始 TXT 文件")

        let firstRange = try XCTUnwrap(controller.debugCurrentPageRange)
        let nsOriginal = original as NSString
        XCTAssertGreaterThanOrEqual(firstRange.location, 0)
        XCTAssertLessThanOrEqual(NSMaxRange(firstRange), nsOriginal.length)
        let firstLocator = try XCTUnwrap(center.currentLocator)
        guard case let .txt(firstTXT) = firstLocator else {
            return XCTFail("TXT 阅读器应报告 TXT 定位")
        }
        XCTAssertEqual(firstTXT.chapterIndex, 0)
        XCTAssertEqual(firstTXT.utf16Offset, firstRange.location - chapters[0].startUTF16)
        let bookmark = Bookmark(bookId: book.id, locator: firstLocator, title: "净化书签")
        center.bookmarks = [bookmark]
        XCTAssertEqual(center.matchingBookmark(at: firstLocator, in: center.bookmarks)?.id, bookmark.id)

        // Jumping to the start of chapter two uses original UTF-16 offsets even
        // though earlier paragraphs became shorter after sanitization.
        let secondStart = chapters[1].startUTF16
        let progression = Double(secondStart) / Double(nsOriginal.length)
        controller.debugJump(
            to: .txt(TXTLocator(chapterIndex: 1, utf16Offset: 0, progression: progression))
        )
        let jumpedRange = try XCTUnwrap(controller.debugCurrentPageRange)
        XCTAssertTrue(
            jumpedRange.location <= secondStart && secondStart < NSMaxRange(jumpedRange),
            "跳转应定位到包含原第二章起始偏移的页面：\(jumpedRange) vs \(secondStart)"
        )
        let jumpedLocator = try XCTUnwrap(center.currentLocator)
        guard case let .txt(jumpedTXT) = jumpedLocator else {
            return XCTFail("应保持 TXT 定位")
        }
        XCTAssertEqual(jumpedTXT.chapterIndex, 1)
        XCTAssertEqual(jumpedTXT.utf16Offset, max(0, jumpedRange.location - secondStart))

        // Custom chapter regex applies live and updates TOC without touching the file.
        let customConfig = TXTChapterRuleConfig(mode: .custom, customPattern: #"^第[二]章.*$"#)
        controller.updateRules(chapterConfig: customConfig, renderRules: rules)
        XCTAssertEqual(center.toc.map(\.title), ["第二章 继续"])
        XCTAssertEqual(try Data(contentsOf: storedURL), storedDataBefore)

        // Removing render rules restores original display text but keeps locators valid.
        controller.updateRules(chapterConfig: .default, renderRules: [])
        XCTAssertTrue(controller.debugRenderedText.contains("广告："))
        XCTAssertFalse(controller.debugRenderedText.contains("【星河样本】"))
        XCTAssertEqual(try Data(contentsOf: storedURL), storedDataBefore)
        XCTAssertEqual(center.toc.map(\.title), ["第一章 开始", "第二章 继续"])
        let finalRange = try XCTUnwrap(controller.debugCurrentPageRange)
        let finalLocator = try XCTUnwrap(center.currentLocator)
        guard case let .txt(finalTXT) = finalLocator else {
            return XCTFail("应保持 TXT 定位")
        }
        XCTAssertEqual(finalTXT.utf16Offset, finalRange.location - chapters[finalTXT.chapterIndex].startUTF16)
        window.isHidden = true
    }

    func testBoundedIndexForLegacyEncodings() throws {
        let text = String(repeating: "a", count: 6000) + String(repeating: "春江流水明月清風\r\n", count: 7200)
        let expected = TXTParser.normalize(text)
        for encoding in [String.Encoding.utf16LittleEndian, .utf16BigEndian,
                         TXTParser.chineseEncoding(.big5), TXTParser.chineseEncoding(.GB_18030_2000)] {
            let data = try XCTUnwrap(text.data(using: encoding))
            let url = try makeTemporaryFile(name: "编码.txt", data: data)
            let index = try XCTUnwrap(TXTBlockIndex.build(data: data, normalized: expected))
            let source = try TXTSource(url: url, index: index)
            XCTAssertNotNil(source.index)
            XCTAssertTrue(source.fullText.utf16.elementsEqual(expected.utf16))
        }
    }

    func testMappedTXTMatchesLegacyOffsets() throws {
        let raw = "\u{FEFF}" + String(repeating: "👩‍🚀春江潮水\r\n台湾\r", count: 8000)
        let data = Data(raw.utf8)
        let url = try makeTemporaryFile(name: "分块.txt", data: data)
        let expected = try TXTParser.normalizedText(contentsOf: url)
        let index = try XCTUnwrap(TXTBlockIndex.build(data: data, normalized: expected))
        let mapped = try TXTSource(url: url, index: index)
        XCTAssertNotNil(mapped.index)
        XCTAssertEqual(mapped.fullText, expected)
        for cut in index.cuts.dropFirst().dropLast() {
            let range = NSRange(location: cut.utf16 - 12, length: 30)
            XCTAssertEqual(mapped.substring(with: range), (expected as NSString).substring(with: range))
        }
    }

    @MainActor
    func testVerticalWindowAnchorsAcrossChapters() async throws {
        let body = String(repeating: "甲乙丙丁春江花月夜😀流水人家。\n", count: 240)
        let text = (1...12).map { "第\($0)章 远山\n" + body }.joined()
        let data = Data(text.utf8)
        let url = try makeTemporaryFile(name: "滚动.txt", data: data)
        let index = try XCTUnwrap(TXTBlockIndex.build(data: data, normalized: text))
        let chapters = try TXTParser.parse(data: data, fileName: "滚动.txt").chapters
        XCTAssertGreaterThan(chapters.count, 2)
        var prefs = ReaderPreferences()
        prefs.pageTurnMode = .verticalScroll
        let center = ReaderCommandCenter()
        let controller = TXTReaderViewController(fileURL: url, chapters: chapters, initialLocator: nil,
            preferences: prefs, center: center, onProgress: { _, _, _, _ in }, onSelection: { _ in },
            onToggleChrome: {}, blockIndex: index)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        func settle() async throws {
            let limit = Date().addingTimeInterval(5)
            while (controller.debugPending || controller.debugWindow.length == 0) && Date() < limit {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            XCTAssertFalse(controller.debugPending)
            XCTAssertGreaterThan(controller.debugWindow.length, 0)
        }
        try await settle()
        for direction in [1, -1] {
            var swaps = 0
            for _ in 0..<40 {
                let old = controller.debugWindow
                controller.debugScrollVerticalBy(CGFloat(direction) * 1850)
                let anchor = try XCTUnwrap(controller.debugVisibleOriginalOffset)
                let y = controller.debugLineY
                try await settle()
                if controller.debugWindow != old {
                    swaps += 1
                    XCTAssertEqual(controller.debugVisibleOriginalOffset, anchor)
                    XCTAssertEqual(controller.debugLineY, y, accuracy: 0.75)
                }
                if direction > 0 && swaps == 3 { break }
                if direction < 0 && controller.debugVisibleOriginalOffset == 0 { break }
            }
            // The first forward shift expands two blocks to three. Returning to
            // the start does not need to evict that third block.
            XCTAssertGreaterThanOrEqual(swaps, 2)
            if direction > 0 { XCTAssertGreaterThan(controller.debugWindow.location, 4096) }
        }
        XCTAssertEqual(controller.debugWindow.location, 0)
        XCTAssertEqual(controller.debugVisibleOriginalOffset, 0)
    }

    @MainActor
    func testExitMotionKeepsTXTLayoutAndProgressStable() async throws {
        let data = Data(String(repeating: "溪山行旅，春江潮水连海平，海上明月共潮生。😀\n", count: 240).utf8)
        let url = try makeTemporaryFile(name: "回弹.txt", data: data)
        let chapters = try TXTParser.parse(data: data, fileName: "回弹.txt").chapters
        for vertical in [false, true] {
            var prefs = ReaderPreferences()
            prefs.pageTurnMode = vertical ? .verticalScroll : .instant
            let center = ReaderCommandCenter()
            var writes = 0
            let controller = TXTReaderViewController(
                fileURL: url, chapters: chapters, initialLocator: nil, preferences: prefs,
                center: center, onProgress: { _, _, _, _ in writes += 1 },
                onSelection: { _ in }, onToggleChrome: {}
            )
            let motion = ReaderExitMotion()
            motion.txtReader = controller
            let frame = CGRect(x: 0, y: 0, width: 390, height: 844)
            let host = UIViewController()
            let window = UIWindow(frame: frame)
            window.rootViewController = host
            window.makeKeyAndVisible()
            defer { window.isHidden = true }
            host.addChild(controller)
            let view = try XCTUnwrap(controller.view)
            host.view.addSubview(view)
            controller.didMove(toParent: host)
            func layout(_ rect: CGRect) {
                view.frame = rect
                view.setNeedsLayout()
                view.layoutIfNeeded()
            }
            layout(frame)
            if vertical { controller.debugScrollVerticalBy(950) }
            else { controller.debugTurnPage(by: 1) }
            let anchor = try XCTUnwrap(controller.debugVisibleOriginalOffset)
            XCTAssertGreaterThan(anchor, 0)
            let location = try XCTUnwrap(center.currentLocator)
            let page = controller.debugCurrentPageRange
            let before = writes
            for _ in 0..<3 {
                motion.begin()
                for inset in stride(from: 5, through: 80, by: 5) {
                    layout(frame.insetBy(dx: CGFloat(inset), dy: CGFloat(inset)))
                }
                layout(frame)
                XCTAssertGreaterThan(controller.debugDeferredExitLayouts, 0)
                XCTAssertEqual(controller.debugExitLayoutPasses, 0)
                XCTAssertEqual(controller.debugExitProgressReports, 0)
                motion.interrupt()
                view.layoutIfNeeded()
                XCTAssertEqual(controller.debugVisibleOriginalOffset, anchor)
                XCTAssertEqual(controller.debugCurrentPageRange, page)
                XCTAssertEqual(center.currentLocator, location)
                XCTAssertEqual(writes, before)
            }
            // A real resize during an interrupted drag is applied on resume.
            motion.begin()
            layout(frame.insetBy(dx: 40, dy: 60))
            XCTAssertEqual(writes, before)
            motion.interrupt()
            view.layoutIfNeeded()
            XCTAssertGreaterThan(writes, before)
        }
    }

    func testExitGestureArbitration() {
        func accepts(_ x: CGFloat, _ y: CGFloat, _ dx: CGFloat, _ dy: CGFloat, scroll: Bool = false) -> Bool {
            ReaderSwipeDismissPolicy.accepts(start: CGPoint(x: x, y: y), size: CGSize(width: 390, height: 844),
                                             velocity: CGPoint(x: dx, y: dy), scrolling: scroll)
        }
        XCTAssertFalse(accepts(24, 800, 0, -400))
        XCTAssertFalse(accepts(100, 757, 0, -400, scroll: true))
        XCTAssertTrue(accepts(100, 758, 0, -400, scroll: true))
        XCTAssertFalse(accepts(100, 422, 100, -150))
        XCTAssertFalse(ReaderSwipeDismissPolicy.shouldDismiss(translation: CGSize(width: 60, height: -80)))
        XCTAssertFalse(ReaderSwipeDismissPolicy.shouldDismiss(translation: CGSize(width: 0, height: -79)))
        XCTAssertTrue(ReaderSwipeDismissPolicy.shouldDismiss(translation: CGSize(width: 0, height: -80)))
        XCTAssertTrue(accepts(150, 500, 20, -300))
        XCTAssertFalse(accepts(12, 600, 0, -300))
        XCTAssertFalse(accepts(150, 300, 0, -300))
        XCTAssertFalse(accepts(150, 600, -400, -100))
        XCTAssertFalse(accepts(150, 600, 0, 300))
        XCTAssertFalse(accepts(150, 600, 0, -300, scroll: true))
        XCTAssertTrue(accepts(150, 790, 0, -300, scroll: true))
    }

    @MainActor
    func testExitScrollFreezeRestoresOnlyOriginallyEnabledScrollViews() {
        let root = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let container = UIView(frame: root.bounds)
        let enabledScroll = UIScrollView(frame: root.bounds)
        enabledScroll.isScrollEnabled = true
        enabledScroll.contentSize = CGSize(width: 390, height: 2000)
        enabledScroll.contentOffset = CGPoint(x: 0, y: 120)
        let disabledScroll = UIScrollView(frame: root.bounds)
        disabledScroll.isScrollEnabled = false
        container.addSubview(enabledScroll)
        container.addSubview(disabledScroll)
        root.addSubview(container)

        let freeze = ReaderExitScrollFreeze()
        freeze.freeze(in: root)
        XCTAssertEqual(freeze.frozenCount, 1)
        XCTAssertFalse(enabledScroll.isScrollEnabled)
        XCTAssertFalse(disabledScroll.isScrollEnabled)
        XCTAssertEqual(enabledScroll.contentOffset.y, 120)

        // Calling freeze again while already frozen must not drop the original state.
        freeze.freeze(in: root)
        XCTAssertEqual(freeze.frozenCount, 1)

        freeze.restore()
        XCTAssertEqual(freeze.frozenCount, 0)
        XCTAssertTrue(enabledScroll.isScrollEnabled)
        XCTAssertFalse(disabledScroll.isScrollEnabled)
    }

    @MainActor
    func testTXTCoverPageContainerStaysOpaqueAcrossThemes() throws {
        let content = "第一章 测试\n" + String(repeating: "覆盖翻页不能透明穿透旧页文字。\n", count: 80)
        let url = try makeTemporaryFile(name: "cover-opaque.txt", data: Data(content.utf8))
        var prefs = ReaderPreferences()
        prefs.theme = .paper
        prefs.pageTurnMode = .coverSmooth
        let controller = TXTReaderViewController(
            fileURL: url,
            chapters: [TXTChapter(index: 0, title: "第一章 测试", startUTF16: 0, lengthUTF16: (content as NSString).length)],
            initialLocator: nil,
            preferences: prefs,
            center: ReaderCommandCenter(),
            onProgress: { _, _, _, _ in },
            onSelection: { _ in },
            onToggleChrome: {}
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        controller.view.layoutIfNeeded()

        let container = controller.debugPageContainerView
        XCTAssertTrue(container.isOpaque)
        XCTAssertEqual(container.backgroundColor, ReaderTheme.paper.backgroundColor)
        XCTAssertNotEqual(container.backgroundColor, UIColor.clear)

        prefs.theme = .dark
        controller.update(preferences: prefs)
        controller.view.layoutIfNeeded()
        XCTAssertTrue(container.isOpaque)
        XCTAssertEqual(container.backgroundColor, ReaderTheme.dark.backgroundColor)
        XCTAssertNotEqual(container.backgroundColor, UIColor.clear)
    }

    func testPageTurnModeBackwardCompatibilityAndAllCases() throws {
        XCTAssertEqual(PageTurnMode.allCases, [.pageCurl, .coverSmooth, .slide, .verticalScroll, .instant])
        for legacy in ["coverSmooth", "instant", "verticalScroll"] {
            let data = Data("{\"pageTurnMode\":\"\(legacy)\"}".utf8)
            let decoded = try JSONDecoder().decode(ReaderPreferences.self, from: data)
            XCTAssertEqual(decoded.pageTurnMode.rawValue, legacy)
        }
        for mode in PageTurnMode.allCases {
            var prefs = ReaderPreferences()
            prefs.pageTurnMode = mode
            let encoded = try JSONEncoder().encode(prefs)
            let decoded = try JSONDecoder().decode(ReaderPreferences.self, from: encoded)
            XCTAssertEqual(decoded.pageTurnMode, mode)
        }
    }

    @MainActor
    func testTXTAllPagedModesTurnForwardAndBackWithOpaquePaper() throws {
        let content = "第一章 翻页\n" + String(repeating: "多种翻页样式都应清晰不透明、页码准确。\n", count: 140)
        let url = try makeTemporaryFile(name: "all-modes.txt", data: Data(content.utf8))
        let chapters = [TXTChapter(index: 0, title: "第一章 翻页", startUTF16: 0, lengthUTF16: (content as NSString).length)]
        for mode in [PageTurnMode.pageCurl, .coverSmooth, .slide, .instant] {
            var prefs = ReaderPreferences()
            prefs.theme = .paper
            prefs.pageTurnMode = mode
            let controller = TXTReaderViewController(
                fileURL: url,
                chapters: chapters,
                initialLocator: nil,
                preferences: prefs,
                center: ReaderCommandCenter(),
                onProgress: { _, _, _, _ in },
                onSelection: { _ in },
                onToggleChrome: {}
            )
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
            window.rootViewController = controller
            window.makeKeyAndVisible()
            defer { window.isHidden = true }
            controller.view.layoutIfNeeded()

            XCTAssertTrue(controller.debugPageContainerView.isOpaque)
            XCTAssertEqual(controller.debugPageContainerView.backgroundColor, ReaderTheme.paper.backgroundColor)
            let startOffset = try XCTUnwrap(controller.debugVisibleOriginalOffset)
            controller.debugTurnPage(by: 1)
            let nextOffset = try XCTUnwrap(controller.debugVisibleOriginalOffset)
            XCTAssertGreaterThan(nextOffset, startOffset, "Mode \(mode.rawValue) failed to advance")
            controller.debugTurnPage(by: -1)
            let backOffset = try XCTUnwrap(controller.debugVisibleOriginalOffset)
            XCTAssertEqual(backOffset, startOffset, "Mode \(mode.rawValue) failed to return")
        }
    }

    @MainActor
    func testSevenMiBOpenAndWindowNavigation() async throws {
        let row = "广告😀春江潮水连海平，海上明月共潮生。这里是测试正文。\n"
        let text = "第一章 大书\n" + String(repeating: row, count: 7 * 1024 * 1024 / row.utf8.count + 1)
        let url = try makeTemporaryFile(name: "大书.txt", data: Data(text.utf8))
        let (paths, database) = try makeLibrary()
        let start = CACurrentMediaTime()
        let book = try await BookImporter(paths: paths, database: database).importFile(at: url)
        let imported = CACurrentMediaTime()
        let index = try XCTUnwrap(database.txtIndex(bookId: book.id))
        XCTAssertGreaterThan(index.cuts.count, 100)
        let chapters = try database.chapters(bookId: book.id)
        XCTAssertEqual(chapters.count, 1)
        let center = ReaderCommandCenter()
        var prefs = ReaderPreferences()
        prefs.pageTurnMode = .instant
        prefs.chineseConversion = .simplifiedToTraditional
        let controller = TXTReaderViewController(
            fileURL: paths.fileURL(named: book.fileName), chapters: chapters, initialLocator: nil,
            preferences: prefs, center: center, onProgress: { _, _, _, _ in },
            onSelection: { _ in }, onToggleChrome: {}, renderRules: [TXTRenderRule(pattern: "广告")], blockIndex: index
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        func waitForPage(_ offset: Int) async throws {
            let deadline = CACurrentMediaTime() + 5
            while CACurrentMediaTime() < deadline {
                if let page = controller.debugCurrentPageRange, NSLocationInRange(offset, page) { return }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            XCTFail("未显示目标页 \(offset)")
        }
        try await waitForPage(0)
        let elapsed = CACurrentMediaTime() - imported
        print("TXT7MiB import=\(imported - start)s firstPage=\(elapsed)s")
        XCTAssertLessThan(elapsed, 3.0)
        XCTAssertLessThan(controller.debugRenderedText.utf16.count, 5000)
        XCTAssertTrue(controller.debugRenderedText.contains("測試"))
        XCTAssertFalse(controller.debugRenderedText.contains("广告"))
        let count = controller.debugPageCount
        for _ in 1..<count { controller.debugTurnPage(by: 1) }
        let last = try XCTUnwrap(controller.debugCurrentPageRange)
        XCTAssertLessThan(center.progression, 1)
        let startRange = NSRange(location: NSMaxRange(last) - 6, length: 6)
        controller.debugBeginCrossPageSelection(fromOriginalRange: startRange)
        controller.debugTurnPage(by: 1)
        try await waitForPage(NSMaxRange(last) + 4)
        let endRange = NSRange(location: NSMaxRange(last) + 4, length: 5)
        let selection = try XCTUnwrap(controller.debugCompleteCrossPageSelection(toOriginalRange: endRange))
        let expected = NSRange(location: startRange.location, length: NSMaxRange(endRange) - startRange.location)
        XCTAssertEqual(selection.quote, (text as NSString).substring(with: expected))
        XCTAssertEqual(selection.txtRangeStart, expected.location)
        XCTAssertEqual(selection.txtRangeEnd, NSMaxRange(expected))
        controller.debugTurnPage(by: -1)
        try await waitForPage(last.location)
        let deep = text.utf16.count - 1000
        controller.debugJump(to: .txt(TXTLocator(chapterIndex: 0, utf16Offset: deep, progression: 0)))
        try await waitForPage(deep)
        let anchor = try XCTUnwrap(controller.debugCurrentPageRange).location
        prefs.fontSize += 5
        controller.update(preferences: prefs)
        try await waitForPage(anchor)
        XCTAssertGreaterThan(center.progression, 0.98)
    }

    @MainActor
    func testTXTControllerVerticalScrollAndInstantModes() async throws {
        var text = "第一章 滚动\n"
        for index in 0..<160 {
            text += "第\(index)段，这是用于验证上下连续滚动和瞬切模式的较长正文，春江潮水连海平，海上明月共潮生。\n"
        }
        text += "第二章 结尾\n继续阅读。\n"
        let (paths, database) = try makeLibrary()
        let inputURL = try makeTemporaryFile(name: "滚动测试.txt", data: Data(text.utf8))
        let importer = BookImporter(paths: paths, database: database)
        let book = try await importer.importFile(at: inputURL)
        let chapters = try database.chapters(bookId: book.id)
        let center = ReaderCommandCenter()
        let prefs = ReaderPreferences(
            theme: .paper,
            fontSize: 18,
            lineSpacing: 6,
            horizontalPadding: 20,
            pageTurnMode: .verticalScroll
        )
        let controller = TXTReaderViewController(
            fileURL: paths.fileURL(named: book.fileName),
            chapters: chapters,
            initialLocator: .txt(TXTLocator(chapterIndex: 0, utf16Offset: 0, progression: 0)),
            preferences: prefs,
            center: center,
            onProgress: { _, _, _, _ in },
            onSelection: { _ in },
            onToggleChrome: {}
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.layoutIfNeeded()
        XCTAssertTrue(controller.debugIsVerticalScrollMode)
        XCTAssertEqual(controller.debugPageCount, 0)
        XCTAssertTrue(controller.debugVerticalText.contains("第0段"))
        XCTAssertTrue(controller.debugVerticalText.contains("第二章 结尾"))
        let topLocator = try XCTUnwrap(center.currentLocator)
        guard case let .txt(topTXT) = topLocator else {
            return XCTFail("滚动模式应报告 TXT 定位")
        }
        XCTAssertLessThan(topTXT.utf16Offset, 100)

        controller.debugScrollVerticalBy(1200)
        let scrolledLocator = try XCTUnwrap(center.currentLocator)
        guard case let .txt(scrolledTXT) = scrolledLocator else {
            return XCTFail("滚动模式应报告 TXT 定位")
        }
        XCTAssertGreaterThan(scrolledTXT.utf16Offset, topTXT.utf16Offset)
        let verticalAnchor = try XCTUnwrap(controller.debugVisibleOriginalOffset)

        // Switch to instant paged mode: pages rebuild and anchor stays inside the current page.
        var instant = controller.preferencesForTesting
        instant.pageTurnMode = .instant
        controller.update(preferences: instant)
        controller.view.layoutIfNeeded()
        XCTAssertFalse(controller.debugIsVerticalScrollMode)
        XCTAssertGreaterThan(controller.debugPageCount, 3)
        let pageBefore = try XCTUnwrap(controller.debugCurrentPageRange)
        XCTAssertTrue(
            NSLocationInRange(verticalAnchor, pageBefore),
            "从连续滚动切回翻页模式后应保持原阅读位置：\(verticalAnchor) not in \(pageBefore)"
        )
        let indexBefore = controller.debugCurrentPageIndex
        controller.debugTurnPage(by: 1)
        XCTAssertEqual(controller.debugCurrentPageIndex, min(indexBefore + 1, controller.debugPageCount - 1))
        window.isHidden = true
    }

    // MARK: - Simplified / Traditional conversion

    func testChineseVariantConversionAccuracy() {
        let simplified = "头发发现干净干部面条里面以后台湾台风龙凤钟表复杂复习历史日历只见一只干杯"
        let traditional = "頭髮發現乾淨幹部麵條裡面以後台灣颱風龍鳳鐘錶複雜復習歷史日曆只見一隻乾杯"
        XCTAssertEqual(
            ChineseVariantConverter.convert("汉字阅读书页", mode: .simplifiedToTraditional),
            "漢字閱讀書頁"
        )
        XCTAssertEqual(
            ChineseVariantConverter.convert(simplified, mode: .simplifiedToTraditional),
            traditional
        )
        XCTAssertEqual(
            ChineseVariantConverter.convert(traditional, mode: .traditionalToSimplified),
            simplified
        )
        XCTAssertEqual(
            ChineseVariantConverter.convertUsingTable(simplified, mode: .simplifiedToTraditional),
            traditional
        )
        XCTAssertEqual(
            ChineseVariantConverter.convertUsingTable(traditional, mode: .traditionalToSimplified),
            simplified
        )
        XCTAssertEqual(
            ChineseVariantConverter.convert("简体中文", mode: .none),
            "简体中文"
        )
        XCTAssertEqual(ChineseVariantConverter.simplifiedToTraditional.count, 2615)
        XCTAssertEqual(ChineseVariantConverter.traditionalToSimplified.count, 3074)
        XCTAssertEqual(ChineseVariantConverter.simplifiedToTraditional["汉"], "漢")
        XCTAssertEqual(ChineseVariantConverter.simplifiedToTraditional["书"], "書")
        XCTAssertEqual(ChineseVariantConverter.traditionalToSimplified["漢"], "汉")
        XCTAssertEqual(ChineseVariantConverter.traditionalToSimplified["書"], "书")

        // Render-layer conversion preserves original UTF-16 offsets for punctuation and Latin text.
        let text = "第1章 ABC，汉字阅读。\n第二段：头发。"
        let converted = TXTRenderSanitizer.sanitize(
            text: text,
            rules: [],
            conversion: .simplifiedToTraditional
        )
        XCTAssertEqual(converted.renderedText, "第1章 ABC，漢字閱讀。\n第二段：頭髮。")
        XCTAssertEqual(converted.originalMap.count, converted.renderedText.utf16.count + 1)
        XCTAssertEqual(converted.originalMap, Array(0...text.utf16.count))
    }

    // MARK: - EPUB script & preferences

    func testEPUBTypographyMappingForCustomFontScrollAndConversion() {
        var prefs = ReaderPreferences()
        prefs.customFontID = "font-abcd.ttf#DemoFont-Regular"
        prefs.chineseConversion = .traditionalToSimplified
        let face = CustomFontFace(
            id: "font-abcd.ttf#DemoFont-Regular",
            fileName: "font-abcd.ttf",
            familyName: "DemoFont",
            styleName: "Regular",
            postScriptName: "DemoFont-Regular",
            format: "ttf"
        )
        let familyName = EPUBReaderViewController.epubFontFamilyName(for: face)
        let mapped = EPUBReaderViewController.makePreferences(
            from: prefs,
            isFixedLayout: false,
            customFontFamilyName: familyName
        )
        XCTAssertEqual(mapped.fontFamily?.rawValue, familyName)
        XCTAssertEqual(mapped.scroll, false)

        prefs.pageTurnMode = .verticalScroll
        let scrolled = EPUBReaderViewController.makePreferences(
            from: prefs,
            isFixedLayout: false,
            customFontFamilyName: familyName
        )
        XCTAssertEqual(scrolled.scroll, true)
        let fixed = EPUBReaderViewController.makePreferences(
            from: prefs,
            isFixedLayout: true,
            customFontFamilyName: familyName
        )
        XCTAssertEqual(fixed.publisherStyles, true)
        XCTAssertEqual(fixed.scroll, false)

        // Missing custom font falls back to the built-in family mapping.
        let fallback = EPUBReaderViewController.makePreferences(
            from: ReaderPreferences(fontFamily: .serif),
            isFixedLayout: false,
            customFontFamilyName: nil
        )
        XCTAssertEqual(fallback.fontFamily, .serif)
    }

    func testEPUBReaderScriptCompilesInJavaScriptCore() {
        let script = EPUBReaderScript.makeUserScript(initialConversion: .simplifiedToTraditional)
        XCTAssertTrue(script.contains("noteref"))
        XCTAssertTrue(script.contains("footnote"))
        XCTAssertTrue(script.contains("dataURL"))
        XCTAssertTrue(script.contains("__lrApplyVariant"))

        let context = JSContext()
        XCTAssertNotNil(context)
        context?.evaluateScript(
            """
            var __messages = [];
            var NodeFilter = { SHOW_TEXT: 4, FILTER_REJECT: 2, FILTER_ACCEPT: 1 };
            var window = {
              webkit: { messageHandlers: { localReaderBridge: { postMessage: function(m) { __messages.push(m); } } } },
              addEventListener: function() {},
              dispatchEvent: function() {}
            };
            var document = {
              readyState: 'complete',
              title: 'test',
              baseURI: 'readium://test/chapter.xhtml',
              body: {},
              documentElement: {},
              addEventListener: function() {},
              createTreeWalker: function() {
                return { nextNode: function() { return false; } };
              },
              getElementById: function() { return null; }
            };
            var setTimeout = function() {};
            var location = { href: 'readium://test/chapter.xhtml' };
            var fetch = function() { return Promise.resolve({ text: function() { return Promise.resolve(''); } }); };
            var DOMParser = function() {};
            """
        )
        context?.evaluateScript(script)
        XCTAssertNil(context?.exception, "注入脚本应能无语法错误地编译执行：\(String(describing: context?.exception))")
        XCTAssertEqual(context?.evaluateScript("typeof window.__lrApplyVariant").toString(), "function")
        XCTAssertEqual(context?.evaluateScript("window.__lrVariantMode").toString(), "s2t")
        context?.evaluateScript("window.__lrApplyVariant('none')")
        XCTAssertNil(context?.exception)
        XCTAssertEqual(context?.evaluateScript("window.__lrVariantMode").toString(), "none")
        context?.evaluateScript("window.__lrApplyVariant('traditionalToSimplified')")
        XCTAssertNil(context?.exception)
        XCTAssertEqual(context?.evaluateScript("window.__lrVariantMode").toString(), "t2s")
        let messageCount = context?.evaluateScript("__messages.length")?.toInt32() ?? 0
        XCTAssertGreaterThanOrEqual(messageCount, 1)
    }

    // MARK: - PDF password & whitespace crop

    private func makeEncryptedPDF(userPassword: String) throws -> Data {
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData) else {
            throw NSError(domain: "M2Tests", code: 2)
        }
        var mediaBox = CGRect(x: 0, y: 0, width: 400, height: 600)
        let info: [CFString: Any] = [
            kCGPDFContextUserPassword: userPassword,
            kCGPDFContextOwnerPassword: "owner-\(userPassword)",
            kCGPDFContextTitle: "Encrypted Fixture",
        ]
        guard let context = CGContext(consumer: consumer, mediaBox: &mediaBox, info as CFDictionary) else {
            throw NSError(domain: "M2Tests", code: 3)
        }
        context.beginPDFPage(nil)
        context.setFillColor(UIColor.white.cgColor)
        context.fill(mediaBox)
        context.setFillColor(UIColor.black.cgColor)
        context.fill(CGRect(x: 90, y: 220, width: 180, height: 100))
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    func testPDFPasswordUnlockAndLockedImport() async throws {
        let password = "LocalReader-2026"
        let data = try makeEncryptedPDF(userPassword: password)
        let url = try makeTemporaryFile(name: "加密样本.pdf", data: data)
        let document = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertTrue(document.isLocked)
        XCTAssertEqual(PDFUnlockService.unlock(document, password: ""), .wrongPassword)
        XCTAssertEqual(PDFUnlockService.unlock(document, password: "错误密码"), .wrongPassword)
        XCTAssertTrue(document.isLocked, "错误密码后文档应保持锁定")
        XCTAssertEqual(PDFUnlockService.unlock(document, password: password), .unlocked)
        XCTAssertFalse(document.isLocked)
        XCTAssertEqual(document.pageCount, 1)
        XCTAssertEqual(PDFUnlockService.unlock(document, password: password), .alreadyUnlocked)

        // Encrypted PDFs can enter the library; unlocking never changes library state.
        let (paths, database) = try makeLibrary()
        let importer = BookImporter(paths: paths, database: database)
        let book = try await importer.importFile(at: url)
        XCTAssertEqual(book.format, .pdf)
        XCTAssertEqual(try database.bookCount(), 1)
        let output = try await BookTransferService.export([.init(book: book, mode: .withData, progress: true)],
                                                          paths: paths, database: database)
        defer { output.cleanup() }
        XCTAssertEqual(output.skippedPDFs, [book.title])
        let storedURL = paths.fileURL(named: book.fileName)
        let storedHash = try BookImporter.sha256Hex(of: storedURL)
        let opened = try XCTUnwrap(PDFDocument(url: storedURL))
        XCTAssertTrue(opened.isLocked)
        XCTAssertEqual(PDFUnlockService.unlock(opened, password: "wrong"), .wrongPassword)
        XCTAssertEqual(try database.bookCount(), 1)
        XCTAssertEqual(try database.fetchBooks().first?.id, book.id)
        XCTAssertEqual(try BookImporter.sha256Hex(of: storedURL), storedHash)
        XCTAssertEqual(PDFUnlockService.unlock(opened, password: password), .unlocked)
        let worker = try XCTUnwrap(PDFDocumentWorker(url: storedURL, password: password))
        var searchDocument = SearchDocument(book: book, url: storedURL)
        searchDocument.reader = OpenSearchBook(file: storedURL, epub: nil, pdf: worker)
        let outcome = try await SearchEngine.scan(searchDocument, matcher: SearchMatcher("sample"), limit: 5) { _ in
            XCTFail("纯图加密 PDF 不应产生文字结果")
        }
        XCTAssertFalse(outcome.hasText)
        XCTAssertEqual(try BookImporter.sha256Hex(of: storedURL), storedHash, "解锁只发生在内存中，不修改书库文件")
    }

    func testReflowMappingKeepsSourceAcrossHyphenAndConversion() throws {
        let raw = "  读书  \ninter-\nnational\n\n书架"
        let mapped = try XCTUnwrap(PDFReflowExtractor.mapped(raw, mode: .simplifiedToTraditional))
        let range = (mapped.renderedText as NSString).range(of: "international")
        XCTAssertNotEqual(range.location, NSNotFound)
        let original = mapped.originalRange(forRendered: range)
        XCTAssertEqual((raw as NSString).substring(with: original), "inter-\nnational")
        XCTAssertEqual(mapped.renderedRange(forOriginal: original), range)
        XCTAssertNil(PDFReflowExtractor.mapped("  ", mode: .none))
    }

    func testGateBackoffAndChapterPatternLimits() {
        var attempts = VaultAttemptState()
        let now = Date()
        for _ in 0..<4 { attempts.recordFailure(now: now) }
        XCTAssertEqual(attempts.remaining(now: now), 0)
        attempts.recordFailure(now: now)
        XCTAssertEqual(attempts.remaining(now: now), 30)
        XCTAssertEqual(attempts.remaining(now: now.addingTimeInterval(30)), 0)
        attempts.recordFailure(now: now.addingTimeInterval(30))
        XCTAssertEqual(attempts.remaining(now: now.addingTimeInterval(30)), 60)
        XCTAssertNotNil(TXTChapterDetector.validatePattern(String(repeating: "a", count: 513)))
        XCTAssertNotNil(TXTChapterDetector.validatePattern("(a+)+$"))
    }

    func testPDFWhitespaceCropBoundaryCalculationsAndOddEvenPages() throws {
        // Pure boundary calculations.
        XCTAssertEqual(PDFCropCalculator.normalizedCropRect(pageSize: CGSize(width: 600, height: 800), contentBounds: nil), PDFCropCalculator.fullPage)
        let inset = PDFRect(x: 0.2, y: 0.1, width: 0.5, height: 0.7)
        let crop = PDFCropCalculator.normalizedCropRect(pageSize: CGSize(width: 600, height: 800), contentBounds: inset, paddingPoints: 6)
        XCTAssertEqual(crop.x, 0.19, accuracy: 1e-6)
        XCTAssertEqual(crop.y, 0.0925, accuracy: 1e-6)
        XCTAssertEqual(crop.width, 0.52, accuracy: 1e-6)
        XCTAssertEqual(crop.height, 0.715, accuracy: 1e-6)

        let edge = PDFCropCalculator.normalizedCropRect(
            pageSize: CGSize(width: 600, height: 800),
            contentBounds: PDFRect(x: 0.005, y: 0.005, width: 0.4, height: 0.4),
            paddingPoints: 6
        )
        XCTAssertEqual(edge.x, 0, accuracy: 1e-9)
        XCTAssertEqual(edge.y, 0, accuracy: 1e-9)
        XCTAssertEqual(edge.width, 0.415, accuracy: 1e-6)
        XCTAssertEqual(edge.height, 0.4125, accuracy: 1e-6)

        // Tiny noise and nearly-full content keep the full page.
        let tiny = PDFCropCalculator.normalizedCropRect(
            pageSize: CGSize(width: 600, height: 800),
            contentBounds: PDFRect(x: 0.5, y: 0.5, width: 0.01, height: 0.01)
        )
        XCTAssertEqual(tiny, PDFCropCalculator.fullPage)
        let nearlyFull = PDFCropCalculator.normalizedCropRect(
            pageSize: CGSize(width: 600, height: 800),
            contentBounds: PDFRect(x: 0.002, y: 0.002, width: 0.992, height: 0.992)
        )
        XCTAssertEqual(nearlyFull, PDFCropCalculator.fullPage)
        let outOfRange = PDFCropCalculator.normalizedCropRect(
            pageSize: CGSize(width: 600, height: 800),
            contentBounds: PDFRect(x: -2, y: -2, width: 0.5, height: 0.5)
        )
        XCTAssertEqual(outOfRange.x, 0, accuracy: 1e-9)
        XCTAssertEqual(outOfRange.y, 0, accuracy: 1e-9)

        // Top-left normalized rect -> PDFKit bottom-left crop box.
        let mediaBox = CGRect(x: 0, y: 0, width: 600, height: 800)
        let box = PDFCropCalculator.cropBox(
            from: PDFRect(x: 0.1, y: 0.2, width: 0.5, height: 0.6),
            in: mediaBox
        )
        XCTAssertEqual(box.minX, 60, accuracy: 0.001)
        XCTAssertEqual(box.minY, 160, accuracy: 0.001)
        XCTAssertEqual(box.width, 300, accuracy: 0.001)
        XCTAssertEqual(box.height, 480, accuracy: 0.001)

        // Real PDF with different odd/even content regions and a blank last page.
        let pageSize = CGSize(width: 400, height: 600)
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: pageSize))
        let pdfData = renderer.pdfData { context in
            let rects: [CGRect?] = [
                CGRect(x: 40, y: 40, width: 120, height: 80),
                CGRect(x: 180, y: 300, width: 150, height: 200),
                nil,
            ]
            for rect in rects {
                context.beginPage()
                context.cgContext.setFillColor(UIColor.white.cgColor)
                context.cgContext.fill(CGRect(origin: .zero, size: pageSize))
                if let rect {
                    context.cgContext.setFillColor(UIColor.black.cgColor)
                    context.cgContext.fill(rect)
                }
            }
        }
        let doc = try XCTUnwrap(PDFDocument(data: pdfData))
        XCTAssertEqual(doc.pageCount, 3)
        let plan = PDFAutoCropService.plan(for: doc, paddingPoints: 0)
        let oddCrop = try XCTUnwrap(plan[0])
        let evenCrop = try XCTUnwrap(plan[1])
        XCTAssertEqual(oddCrop.x, 0.1, accuracy: 0.04)
        XCTAssertEqual(oddCrop.y, 40.0 / 600.0, accuracy: 0.04)
        XCTAssertEqual(oddCrop.width, 0.3, accuracy: 0.05)
        XCTAssertEqual(oddCrop.height, 80.0 / 600.0, accuracy: 0.04)
        XCTAssertEqual(evenCrop.x, 180.0 / 400.0, accuracy: 0.04)
        XCTAssertEqual(evenCrop.y, 300.0 / 600.0, accuracy: 0.04)
        XCTAssertEqual(evenCrop.width, 150.0 / 400.0, accuracy: 0.05)
        XCTAssertEqual(evenCrop.height, 200.0 / 600.0, accuracy: 0.04)
        XCTAssertGreaterThan(evenCrop.x, oddCrop.x + 0.3)
        XCTAssertGreaterThan(evenCrop.height, oddCrop.height + 0.15)
        XCTAssertEqual(plan[2], PDFCropCalculator.fullPage, "空白页应保持整页不裁切")

        let oddBox = PDFCropCalculator.cropBox(from: oddCrop, in: try XCTUnwrap(doc.page(at: 0)).bounds(for: .mediaBox))
        let evenBox = PDFCropCalculator.cropBox(from: evenCrop, in: try XCTUnwrap(doc.page(at: 1)).bounds(for: .mediaBox))
        XCTAssertLessThan(oddBox.width, 200)
        XCTAssertGreaterThan(evenBox.minX, 150)
        XCTAssertNotEqual(oddBox, evenBox)
        XCTAssertTrue(mediaBox.contains(oddBox) || oddBox.width > 0)
        XCTAssertTrue(PDFCropCalculator.cropBox(from: oddCrop, in: mediaBox).width < mediaBox.width)
    }

    // MARK: - Gestures & appearance policies

    func testTapZonesBrightnessPolicyAndPDFAppearancePolicy() {
        XCTAssertEqual(ReaderTapZoneResolver.action(xFraction: 0.1, preset: .classic), .previousPage)
        XCTAssertEqual(ReaderTapZoneResolver.action(xFraction: 0.5, preset: .classic), .toggleChrome)
        XCTAssertEqual(ReaderTapZoneResolver.action(xFraction: 0.9, preset: .classic), .nextPage)
        XCTAssertEqual(ReaderTapZoneResolver.action(xFraction: 0.25, preset: .rightHand), .toggleChrome)
        XCTAssertEqual(ReaderTapZoneResolver.action(xFraction: 0.6, preset: .rightHand), .nextPage)
        XCTAssertEqual(ReaderTapZoneResolver.action(xFraction: 0.1, preset: .rightHand), .previousPage)
        XCTAssertEqual(ReaderTapZoneResolver.action(xFraction: 0.5, preset: .leftHand), .previousPage)
        XCTAssertEqual(ReaderTapZoneResolver.action(xFraction: 0.75, preset: .leftHand), .toggleChrome)
        XCTAssertEqual(ReaderTapZoneResolver.action(xFraction: 0.9, preset: .leftHand), .nextPage)
        XCTAssertEqual(ReaderTapZoneResolver.action(xFraction: 1.2, preset: .classic), .nextPage)
        XCTAssertEqual(ReaderTapZoneResolver.action(xFraction: -0.2, preset: .classic), .previousPage)

        XCTAssertTrue(ReaderBrightnessPolicy.shouldAdjust(translation: CGSize(width: 4, height: -70)))
        XCTAssertTrue(ReaderBrightnessPolicy.shouldAdjust(translation: CGSize(width: -6, height: 40)))
        XCTAssertFalse(ReaderBrightnessPolicy.shouldAdjust(translation: CGSize(width: 80, height: 20)))
        XCTAssertFalse(ReaderBrightnessPolicy.shouldAdjust(translation: CGSize(width: 2, height: -4)))
        let brighter = ReaderBrightnessPolicy.adjustedBrightness(start: 0.5, translationHeight: -88, screenHeight: 800)
        XCTAssertEqual(brighter, 0.7, accuracy: 1e-6)
        XCTAssertEqual(
            ReaderBrightnessPolicy.adjustedBrightness(start: 0.95, translationHeight: -500, screenHeight: 800),
            1,
            accuracy: 1e-6
        )
        XCTAssertEqual(
            ReaderBrightnessPolicy.adjustedBrightness(start: 0.05, translationHeight: 500, screenHeight: 800),
            0,
            accuracy: 1e-6
        )

        var prefs = ReaderPreferences(theme: .dark)
        prefs.pdfNightInvertFilter = true
        XCTAssertTrue(PDFAppearancePolicy.shouldApplyNightInvert(preferences: prefs))
        prefs.theme = .paper
        XCTAssertFalse(PDFAppearancePolicy.shouldApplyNightInvert(preferences: prefs))
        prefs.theme = .dark
        prefs.pdfNightInvertFilter = false
        XCTAssertFalse(PDFAppearancePolicy.shouldApplyNightInvert(preferences: prefs))
    }
}
