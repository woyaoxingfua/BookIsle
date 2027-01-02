import Foundation

struct TXTRegexProgram {
    fileprivate enum ReplacementPart {
        case literal(String)
        case group(Int)
    }

    let regex: NSRegularExpression
    fileprivate let dialect: TXTRegexDialect
    fileprivate let template: String
    fileprivate let pythonReplacement: [ReplacementPart]

    func replacementString(for match: NSTextCheckingResult, in text: String) -> String {
        switch dialect {
        case .icu:
            return regex.replacementString(for: match, in: text, offset: 0, template: template)
        case .python:
            let source = text as NSString
            var result = ""
            for part in pythonReplacement {
                switch part {
                case .literal(let value):
                    result.append(value)
                case .group(let index):
                    let range = match.range(at: index)
                    guard range.location != NSNotFound, NSMaxRange(range) <= source.length else { continue }
                    result.append(source.substring(with: range))
                }
            }
            return result
        }
    }

    func replacingMatches(_ matches: [NSTextCheckingResult], in text: String) -> String {
        guard !matches.isEmpty else { return text }
        let sourceLength = (text as NSString).length
        let result = NSMutableString(string: text)
        for match in matches.reversed() {
            let range = match.range
            guard range.location != NSNotFound, range.location >= 0, NSMaxRange(range) <= sourceLength else { continue }
            result.replaceCharacters(in: range, with: replacementString(for: match, in: text))
        }
        return result as String
    }
}

enum TXTRegexCompatibilityError: LocalizedError {
    case unsupported(String)

    var errorDescription: String? {
        switch self {
        case .unsupported(let message): return message
        }
    }
}

/// A deliberately bounded Python re compatibility layer. It never executes Python code.
enum TXTRegexCompatibility {
    private struct Translation {
        let pattern: String
        let namedGroups: [String: Int]
    }

    static func makeRegex(
        pattern: String,
        dialect: TXTRegexDialect,
        options: NSRegularExpression.Options = []
    ) throws -> NSRegularExpression {
        try compile(pattern: pattern, replacement: "", dialect: dialect, options: options).regex
    }

    static func compile(
        pattern: String,
        replacement: String,
        dialect: TXTRegexDialect,
        options: NSRegularExpression.Options = []
    ) throws -> TXTRegexProgram {
        let translated = try translate(pattern: pattern, dialect: dialect)
        let regex = try NSRegularExpression(pattern: translated.pattern, options: options)
        let parts: [TXTRegexProgram.ReplacementPart]
        if dialect == .python {
            parts = try parsePythonReplacement(
                replacement, namedGroups: translated.namedGroups, groupCount: regex.numberOfCaptureGroups
            )
        } else {
            parts = []
        }
        return TXTRegexProgram(regex: regex, dialect: dialect, template: replacement, pythonReplacement: parts)
    }

    private static func translate(pattern: String, dialect: TXTRegexDialect) throws -> Translation {
        guard dialect == .python else { return Translation(pattern: pattern, namedGroups: [:]) }
        let characters = Array(pattern)
        var output = ""
        var namedGroups: [String: Int] = [:]
        var captureCount = 0
        var inCharacterClass = false
        var index = 0

        while index < characters.count {
            let character = characters[index]
            if character == "\\" {
                guard index + 1 < characters.count else {
                    output.append(character)
                    index += 1
                    continue
                }
                let escaped = characters[index + 1]
                if !inCharacterClass && escaped == "Z" {
                    // Python's \Z is the absolute end; ICU uses \z for that meaning.
                    output.append(#"\z"#)
                } else {
                    output.append(character)
                    output.append(escaped)
                }
                index += 2
                continue
            }
            if character == "[" && !inCharacterClass {
                inCharacterClass = true
                output.append(character)
                index += 1
                continue
            }
            if character == "]" && inCharacterClass {
                inCharacterClass = false
                output.append(character)
                index += 1
                continue
            }
            guard character == "(", !inCharacterClass else {
                output.append(character)
                index += 1
                continue
            }

            guard index + 1 < characters.count, characters[index + 1] == "?" else {
                captureCount += 1
                output.append(character)
                index += 1
                continue
            }
            guard index + 2 < characters.count else {
                output.append(character)
                index += 1
                continue
            }

            if characters[index + 2] == "P", index + 3 < characters.count {
                if characters[index + 3] == "<" {
                    let end = try find(">", in: characters, startingAt: index + 4, construct: "Python 命名分组")
                    let name = String(characters[(index + 4)..<end])
                    try validateGroupName(name)
                    guard namedGroups[name] == nil else {
                        throw TXTRegexCompatibilityError.unsupported("Python 分组名 \(name) 重复。")
                    }
                    captureCount += 1
                    namedGroups[name] = captureCount
                    output.append("(?<")
                    output.append(name)
                    output.append(">")
                    index = end + 1
                    continue
                }
                if characters[index + 3] == "=" {
                    let end = try find(")", in: characters, startingAt: index + 4, construct: "Python 命名反向引用")
                    let name = String(characters[(index + 4)..<end])
                    guard namedGroups[name] != nil else {
                        throw TXTRegexCompatibilityError.unsupported("Python 反向引用找不到分组 \(name)。")
                    }
                    output.append(#"\k<"#)
                    output.append(name)
                    output.append(">")
                    index = end + 1
                    continue
                }
            }

            if characters[index + 2] == "#" {
                // Python comments do not create groups and their parentheses are not syntax.
                index = try find(")", in: characters, startingAt: index + 3, construct: "Python 注释分组") + 1
                continue
            }
            if characters[index + 2] == "(" {
                throw TXTRegexCompatibilityError.unsupported("Python 条件分组暂不支持，请改写规则。")
            }
            if ["a", "L", "u"].contains(characters[index + 2]) {
                throw TXTRegexCompatibilityError.unsupported("Python 的 a / L / u 标志暂不支持；Unicode 匹配已默认启用。")
            }

            // Also account for an ICU named group if a user mixes it into Python mode.
            if characters[index + 2] == "<", index + 3 < characters.count,
               !["=", "!"].contains(characters[index + 3]) {
                let end = try find(">", in: characters, startingAt: index + 3, construct: "命名分组")
                let name = String(characters[(index + 3)..<end])
                try validateGroupName(name)
                guard namedGroups[name] == nil else {
                    throw TXTRegexCompatibilityError.unsupported("分组名 \(name) 重复。")
                }
                captureCount += 1
                namedGroups[name] = captureCount
            }
            output.append(character)
            index += 1
        }
        return Translation(pattern: output, namedGroups: namedGroups)
    }

    private static func parsePythonReplacement(
        _ template: String,
        namedGroups: [String: Int],
        groupCount: Int
    ) throws -> [TXTRegexProgram.ReplacementPart] {
        let characters = Array(template)
        var parts: [TXTRegexProgram.ReplacementPart] = []
        var literal = ""
        var index = 0

        func flushLiteral() {
            guard !literal.isEmpty else { return }
            parts.append(.literal(literal))
            literal = ""
        }
        func appendGroup(_ group: Int) throws {
            guard group >= 0, group <= groupCount else {
                throw TXTRegexCompatibilityError.unsupported("替换引用了不存在的分组 \(group)。")
            }
            flushLiteral()
            parts.append(.group(group))
        }

        while index < characters.count {
            guard characters[index] == "\\" else {
                literal.append(characters[index])
                index += 1
                continue
            }
            guard index + 1 < characters.count else {
                throw TXTRegexCompatibilityError.unsupported("Python 替换文本不能以单独的 \\ 结尾。")
            }
            let escaped = characters[index + 1]
            switch escaped {
            case "\\": literal.append("\\"); index += 2
            case "n": literal.append("\n"); index += 2
            case "r": literal.append("\r"); index += 2
            case "t": literal.append("\t"); index += 2
            case "f": literal.append("\u{0C}"); index += 2
            case "v": literal.append("\u{0B}"); index += 2
            case "a": literal.append("\u{07}"); index += 2
            case "b": literal.append("\u{08}"); index += 2
            case "g":
                guard index + 2 < characters.count, characters[index + 2] == "<" else {
                    throw TXTRegexCompatibilityError.unsupported("Python 替换中的 \\g 必须写成 \\g<分组>。")
                }
                let end = try find(">", in: characters, startingAt: index + 3, construct: "Python 替换引用")
                let name = String(characters[(index + 3)..<end])
                if let group = Int(name) {
                    try appendGroup(group)
                } else {
                    guard let group = namedGroups[name] else {
                        throw TXTRegexCompatibilityError.unsupported("替换引用了不存在的命名分组 \(name)。")
                    }
                    try appendGroup(group)
                }
                index = end + 1
            case "0":
                throw TXTRegexCompatibilityError.unsupported("Python 八进制替换暂不支持；引用整段匹配请使用 \\g<0>。")
            case "1"..."9":
                guard index + 2 >= characters.count || !characters[index + 2].isNumber else {
                    throw TXTRegexCompatibilityError.unsupported("多位数字或八进制替换请改用明确的 \\g<分组号>。")
                }
                try appendGroup(Int(String(escaped)) ?? -1)
                index += 2
            default:
                if escaped.isASCII && escaped.isLetter {
                    throw TXTRegexCompatibilityError.unsupported("Python 替换转义 \\(\(escaped)) 暂不支持。")
                }
                // Python preserves unknown non-letter escapes rather than treating them as ICU templates.
                literal.append("\\")
                literal.append(escaped)
                index += 2
            }
        }
        flushLiteral()
        return parts
    }

    private static func find(
        _ delimiter: Character,
        in characters: [Character],
        startingAt start: Int,
        construct: String
    ) throws -> Int {
        guard start <= characters.count,
              let end = characters[start...].firstIndex(of: delimiter) else {
            throw TXTRegexCompatibilityError.unsupported("\(construct) 缺少结束符 \(delimiter)。")
        }
        return end
    }

    private static func validateGroupName(_ name: String) throws {
        guard let first = name.first, first.isASCII, first.isLetter || first == "_",
              name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) || $0 == "_" }) else {
            throw TXTRegexCompatibilityError.unsupported("分组名 \(name) 无效；请使用 ASCII 字母或下划线开头，后接字母、数字或下划线。")
        }
    }
}
