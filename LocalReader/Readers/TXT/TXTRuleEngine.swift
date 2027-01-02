import CoreFoundation
import Foundation

struct TXTChapterDetectionResult {
    let chapters: [TXTChapter]
    let matchedHeadingCount: Int
    let patternError: String?
    let usedFixedLengthFallback: Bool
}

enum TXTChapterDetector {
    static func detect(
        in text: String,
        config: TXTChapterRuleConfig,
        maxMatchesPerPattern: Int = 50_000,
        maxSecondsPerPattern: TimeInterval = 2.5
    ) -> TXTChapterDetectionResult {
        let config = config.clamped()
        let ns = text as NSString
        let fullLength = ns.length
        guard fullLength > 0 else {
            return TXTChapterDetectionResult(
                chapters: [TXTChapter(index: 0, title: "全文", startUTF16: 0, lengthUTF16: 0)],
                matchedHeadingCount: 0,
                patternError: nil,
                usedFixedLengthFallback: false
            )
        }

        if config.mode == .fixedLength {
            let slices = fixedSlices(in: text, length: config.fixedLength)
            return TXTChapterDetectionResult(
                chapters: slices,
                matchedHeadingCount: 0,
                patternError: nil,
                usedFixedLengthFallback: true
            )
        }

        var patterns: [String]
        var maxTitleLength = 80
        var minTitleLength = 1
        var patternError: String?
        var isStandardPreset = false
        var dialect: TXTRegexDialect = .icu

        switch config.mode {
        case .builtIn:
            let preset = TXTChapterPreset.preset(id: config.presetID)
            patterns = preset.patterns
            maxTitleLength = preset.maxTitleLength
            minTitleLength = preset.id == TXTChapterPreset.standardID ? 2 : 1
            isStandardPreset = preset.id == TXTChapterPreset.standardID
        case .custom:
            let raw = config.customPattern.trimmingCharacters(in: .whitespacesAndNewlines)
            patterns = []
            if raw.isEmpty {
                patternError = "请输入自定义分章正则表达式"
            } else if let error = validatePattern(raw, dialect: config.customDialect) {
                patternError = error
            } else {
                patterns = [raw]
                dialect = config.customDialect
            }
            if patterns.isEmpty {
                let fallback = TXTChapterPreset.preset(id: TXTChapterPreset.standardID)
                patterns = fallback.patterns
                maxTitleLength = fallback.maxTitleLength
                minTitleLength = 2
                isStandardPreset = true
            }
        case .fixedLength:
            patterns = []
        }

        let headings = detectHeadings(
            in: text,
            patterns: patterns,
            minTitleLength: minTitleLength,
            maxTitleLength: maxTitleLength,
            maxMatchesPerPattern: maxMatchesPerPattern,
            maxSecondsPerPattern: maxSecondsPerPattern,
            dialect: dialect
        )

        if headings.isEmpty {
            if config.fixedLengthFallbackEnabled {
                let slices = fixedSlices(in: text, length: config.fixedLength)
                return TXTChapterDetectionResult(
                    chapters: slices,
                    matchedHeadingCount: 0,
                    patternError: patternError,
                    usedFixedLengthFallback: true
                )
            }
            return TXTChapterDetectionResult(
                chapters: [TXTChapter(index: 0, title: "全文", startUTF16: 0, lengthUTF16: fullLength)],
                matchedHeadingCount: 0,
                patternError: patternError,
                usedFixedLengthFallback: false
            )
        }

        var rawChapters: [(title: String, start: Int, length: Int)] = []
        if headings[0].location > 0 {
            let prefix = ns.substring(with: NSRange(location: 0, length: headings[0].location))
            let trimmed = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
            // A short block before the first heading is usually metadata.
            if trimmed.count > 72 {
                rawChapters.append(("前言", 0, headings[0].location))
            }
        }
        for (index, heading) in headings.enumerated() {
            let end = index + 1 < headings.count ? headings[index + 1].location : fullLength
            let length = end - heading.location
            guard length > 0 else { continue }
            rawChapters.append((heading.title, heading.location, length))
        }
        guard !rawChapters.isEmpty else {
            return TXTChapterDetectionResult(
                chapters: [TXTChapter(index: 0, title: "全文", startUTF16: 0, lengthUTF16: fullLength)],
                matchedHeadingCount: 0,
                patternError: patternError,
                usedFixedLengthFallback: false
            )
        }
        let chapters = rawChapters.enumerated().map { offset, item in
            TXTChapter(
                index: offset,
                title: item.title,
                startUTF16: item.start,
                lengthUTF16: item.length
            )
        }
        _ = isStandardPreset
        return TXTChapterDetectionResult(
            chapters: chapters,
            matchedHeadingCount: headings.count,
            patternError: patternError,
            usedFixedLengthFallback: false
        )
    }

    static func preview(in text: String, config: TXTChapterRuleConfig, limit: Int = 8) -> TXTChapterDetectionResult {
        _ = limit
        return detect(in: text, config: config)
    }

    static func validatePattern(_ pattern: String, dialect: TXTRegexDialect = .icu) -> String? {
        guard !pattern.isEmpty else { return "正则表达式不能为空" }
        guard pattern.utf16.count <= 512 else { return "正则表达式不能超过 512 个字符" }
        if pattern.range(of: #"\([^()]*[+*][^()]*\)[+*]"#, options: .regularExpression) != nil {
            return "请避免嵌套的重复匹配，以免预览耗时过长"
        }
        do {
            _ = try TXTRegexCompatibility.makeRegex(pattern: pattern, dialect: dialect, options: [.anchorsMatchLines])
            return nil
        } catch {
            return "正则表达式无效：\(error.localizedDescription)"
        }
    }

    private static func detectHeadings(
        in text: String,
        patterns: [String],
        minTitleLength: Int,
        maxTitleLength: Int,
        maxMatchesPerPattern: Int = 50_000,
        maxSecondsPerPattern: TimeInterval = 2.5,
        dialect: TXTRegexDialect
    ) -> [(location: Int, title: String)] {
        let ns = text as NSString
        let fullLength = ns.length
        let fullRange = NSRange(location: 0, length: fullLength)
        var candidates: [(location: Int, length: Int, title: String)] = []

        for pattern in patterns {
            guard let regex = try? TXTRegexCompatibility.makeRegex(
                pattern: pattern,
                dialect: dialect,
                options: [.anchorsMatchLines]
            ) else { continue }
            guard !Task.isCancelled else { return [] }
            let startTime = CFAbsoluteTimeGetCurrent()
            var step = 0
            var matchCount = 0
            var cancelled = false
            regex.enumerateMatches(in: text, options: [.reportProgress], range: fullRange) { match, _, stop in
                if Task.isCancelled {
                    cancelled = true
                    stop.pointee = true
                    return
                }
                step += 1
                if step == 1 || step % 64 == 0,
                   CFAbsoluteTimeGetCurrent() - startTime > maxSecondsPerPattern
                {
                    stop.pointee = true
                    return
                }
                guard let match else { return }
                matchCount += 1
                let reachedLimit = matchCount >= maxMatchesPerPattern
                defer { if reachedLimit { stop.pointee = true } }
                guard match.range.length <= maxTitleLength * 8 else { return }
                let raw = ns.substring(with: match.range)
                let title = raw
                    .replacingOccurrences(of: "\r", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard title.count >= minTitleLength, title.count <= maxTitleLength else { return }
                candidates.append((match.range.location, match.range.length, title))
            }
            if cancelled { return [] }
        }
        if Task.isCancelled { return [] }
        candidates.sort {
            if $0.location != $1.location { return $0.location < $1.location }
            return $0.length > $1.length
        }

        var headings: [(location: Int, title: String)] = []
        for candidate in candidates {
            if headings.last?.location == candidate.location { continue }
            headings.append((candidate.location, candidate.title))
        }
        return headings
    }

    static func fixedSlices(in text: String, length: Int) -> [TXTChapter] {
        let ns = text as NSString
        let total = ns.length
        guard total > 0 else {
            return [TXTChapter(index: 0, title: "全文", startUTF16: 0, lengthUTF16: 0)]
        }
        let target = max(1, length)
        if total <= target {
            return [TXTChapter(index: 0, title: "全文", startUTF16: 0, lengthUTF16: total)]
        }
        var chapters: [TXTChapter] = []
        var cursor = 0
        var index = 0
        while cursor < total {
            let remaining = total - cursor
            let end: Int
            if remaining <= target {
                end = total
            } else {
                let desired = cursor + target
                let searchStart = cursor + max(target / 2, 1)
                var split: Int?
                if desired > searchStart {
                    let searchRange = NSRange(location: searchStart, length: desired - searchStart)
                    let newline = ns.range(of: "\n", options: .backwards, range: searchRange)
                    if newline.location != NSNotFound {
                        split = NSMaxRange(newline)
                    }
                }
                if split == nil {
                    let composed = ns.rangeOfComposedCharacterSequence(at: max(cursor, desired - 1))
                    split = min(total, max(cursor + 1, NSMaxRange(composed)))
                }
                end = min(total, max(cursor + 1, split ?? desired))
            }
            let chapterLength = end - cursor
            guard chapterLength > 0 else { break }
            chapters.append(
                TXTChapter(
                    index: index,
                    title: "第 \(index + 1) 节",
                    startUTF16: cursor,
                    lengthUTF16: chapterLength
                )
            )
            cursor = end
            index += 1
        }
        return chapters
    }
}

// MARK: - Render-layer sanitizer

struct SanitizedTXT {
    let originalText: String
    let renderedText: String
    /// Maps every UTF-16 position in `renderedText` (plus a sentinel) back to
    /// an UTF-16 offset in `originalText`. Non-decreasing.
    let originalMap: [Int]
    let isIdentity: Bool

    var originalLength: Int { originalText.utf16.count }
    var renderedLength: Int { renderedText.utf16.count }

    func originalRange(forRendered range: NSRange) -> NSRange {
        guard !isIdentity else { return range }
        let renderedLen = max(0, renderedLength)
        let start = min(max(range.location, 0), renderedLen)
        let end = min(max(NSMaxRange(range), start), renderedLen)
        guard start < originalMap.count else { return NSRange(location: originalLength, length: 0) }
        let origStart = originalMap[start]
        let origEnd = originalMap[min(end, originalMap.count - 1)]
        return NSRange(location: origStart, length: max(0, origEnd - origStart))
    }

    func renderedRange(forOriginal range: NSRange) -> NSRange {
        guard !isIdentity else { return range }
        guard !originalMap.isEmpty else { return NSRange(location: 0, length: 0) }
        let originalLen = max(0, originalLength)
        let lowerOrig = min(max(range.location, 0), originalLen)
        let upperOrig = min(max(NSMaxRange(range), lowerOrig), originalLen)
        let lower = lowerBound(value: lowerOrig)
        let upper = lowerBound(value: upperOrig)
        return NSRange(location: lower, length: max(0, upper - lower))
    }

    private func lowerBound(value: Int) -> Int {
        var low = 0
        var high = originalMap.count
        while low < high {
            let mid = (low + high) / 2
            if originalMap[mid] < value {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }
}

enum TXTRenderSanitizer {
    private static let maximumRenderedUTF16 = 30_000_000

    static func sanitize(
        text: String,
        rules: [TXTRenderRule],
        conversion: ChineseConversionMode,
        maxMatchesPerRule: Int = 100_000,
        timeBudgetSeconds: TimeInterval = 2.5
    ) -> SanitizedTXT {
        let originalUTF16 = text.utf16.count
        let identityMap = Array(0...originalUTF16)
        let activeRules = rules.filter { rule in
            rule.isEnabled && !rule.pattern.isEmpty && validateRule(rule) == nil
        }
        guard !activeRules.isEmpty || conversion != .none else {
            return SanitizedTXT(
                originalText: text,
                renderedText: text,
                originalMap: identityMap,
                isIdentity: true
            )
        }

        var currentText = text
        var currentMap = identityMap
        for rule in activeRules {
            guard !Task.isCancelled else { break }
            guard currentText.utf16.count <= maximumRenderedUTF16 else { break }
            guard let program = try? TXTRegexCompatibility.compile(
                pattern: rule.pattern,
                replacement: rule.replacement,
                dialect: rule.dialect,
                options: [.anchorsMatchLines]
            ) else { continue }
            let regex = program.regex
            let ns = currentText as NSString
            let fullLength = ns.length
            let fullRange = NSRange(location: 0, length: fullLength)
            var matches: [NSTextCheckingResult] = []
            var aborted = false
            var step = 0
            let startTime = CFAbsoluteTimeGetCurrent()
            regex.enumerateMatches(in: currentText, options: [.reportProgress], range: fullRange) { match, _, stop in
                if Task.isCancelled {
                    aborted = true
                    stop.pointee = true
                    return
                }
                step += 1
                if step == 1 || step % 64 == 0,
                   CFAbsoluteTimeGetCurrent() - startTime > timeBudgetSeconds
                {
                    aborted = true
                    stop.pointee = true
                    return
                }
                guard let match else { return }
                if matches.count >= maxMatchesPerRule {
                    aborted = true
                    stop.pointee = true
                    return
                }
                matches.append(match)
            }
            if Task.isCancelled { break }
            guard !aborted else { continue }
            guard !matches.isEmpty else { continue }

            let result = NSMutableString()
            var newMap: [Int] = []
            newMap.reserveCapacity(max(currentMap.count, fullLength))
            var cursor = 0
            var tooLarge = false

            for match in matches {
                let matchRange = match.range
                guard matchRange.location != NSNotFound,
                      matchRange.location >= cursor,
                      NSMaxRange(matchRange) <= fullLength
                else { continue }
                if matchRange.location > cursor {
                    let unchangedRange = NSRange(location: cursor, length: matchRange.location - cursor)
                    result.append(ns.substring(with: unchangedRange))
                    newMap.append(contentsOf: currentMap[cursor..<matchRange.location])
                }
                let replacement = program.replacementString(for: match, in: currentText)
                let replacementLength = replacement.utf16.count
                if result.length + replacementLength > maximumRenderedUTF16 {
                    tooLarge = true
                    break
                }
                if replacementLength > 0 {
                    result.append(replacement)
                    let matchStart = currentMap[min(matchRange.location, currentMap.count - 1)]
                    let matchEndIndex = min(NSMaxRange(matchRange), currentMap.count - 1)
                    let matchEnd = max(matchStart, currentMap[matchEndIndex])
                    let span = matchEnd - matchStart
                    if span == 0 {
                        newMap.append(contentsOf: repeatElement(matchStart, count: replacementLength))
                    } else {
                        for idx in 0..<replacementLength {
                            let mapped = matchStart + (idx * span) / replacementLength
                            newMap.append(mapped)
                        }
                    }
                }
                cursor = NSMaxRange(matchRange)
            }
            if tooLarge {
                continue
            }
            if cursor < fullLength {
                let unchangedRange = NSRange(location: cursor, length: fullLength - cursor)
                result.append(ns.substring(with: unchangedRange))
                newMap.append(contentsOf: currentMap[cursor..<fullLength])
            }
            newMap.append(currentMap[fullLength])
            currentText = result as String
            currentMap = newMap
        }

        if !Task.isCancelled && conversion != .none {
            let converted = ChineseVariantConverter.convertPreservingMap(
                currentText,
                mode: conversion,
                currentMap: currentMap
            )
            currentText = converted.0
            currentMap = converted.1
        }

        let isIdentity = currentText == text || (currentText.utf16.elementsEqual(text.utf16) && currentMap == identityMap)
        return SanitizedTXT(
            originalText: text,
            renderedText: currentText,
            originalMap: isIdentity ? identityMap : currentMap,
            isIdentity: isIdentity
        )
    }

    static func validatePattern(_ pattern: String, dialect: TXTRegexDialect = .icu) -> String? {
        TXTChapterDetector.validatePattern(pattern, dialect: dialect)
    }

    static func validateRule(_ rule: TXTRenderRule) -> String? {
        if let error = validatePattern(rule.pattern, dialect: rule.dialect) { return error }
        do {
            _ = try TXTRegexCompatibility.compile(
                pattern: rule.pattern,
                replacement: rule.replacement,
                dialect: rule.dialect,
                options: [.anchorsMatchLines]
            )
            return nil
        } catch {
            return "规则无效：\(error.localizedDescription)"
        }
    }
}
