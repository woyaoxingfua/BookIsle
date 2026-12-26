import Foundation

enum TXTChapterMode: String, Codable, CaseIterable, Hashable {
    case builtIn
    case custom
    case fixedLength

    var displayName: String {
        switch self {
        case .builtIn: return "内置分章"
        case .custom: return "自定义正则"
        case .fixedLength: return "固定字数切片"
        }
    }
}

struct TXTChapterPreset: Identifiable, Hashable {
    let id: String
    let title: String
    let detail: String
    let patterns: [String]
    let maxTitleLength: Int

    static let standardID = "standard"

    static let all: [TXTChapterPreset] = [
        TXTChapterPreset(
            id: standardID,
            title: "标准中文章节",
            detail: "第X章 / 节 / 卷 / 回 / 部 / 集 / 篇，序章、楔子、番外、Chapter N",
            patterns: [
                #"^[ \t　]*(?:第[零〇一二三四五六七八九十百千万两\d]+[章节卷部回集篇][^\n]{0,30}|(?:序章|楔子|引子|前言|序言|后记|尾声|终章|番外[零〇一二三四五六七八九十百千万两\d]*)(?:[ \t:：·.、\-][^\n]{0,30})?|Chapter[ \t]+\d+[^\n]{0,30})[ \t　]*$"#,
            ],
            maxTitleLength: 40
        ),
        TXTChapterPreset(
            id: "webNovel",
            title: "中文网文",
            detail: "第X章 / 话 / 回，允许括号标题与无空格紧跟标题，含卷末、感言",
            patterns: [
                #"^[ \t　]*[（(【\[]?第[零〇一二三四五六七八九十百千万两\d]+[章节话話回卷集部篇][）)】\]]?[ \t　:：、.\-·]*[^\n]{0,40}$"#,
                #"^[ \t　]*(?:序章|楔子|引子|前言|序言|后记|尾声|终章|完本感言|上架感言|番外[^\n]{0,20})[^\n]{0,30}$"#,
                #"^[ \t　]*Chapter[ \t]*\d+[^\n]{0,30}$"#,
            ],
            maxTitleLength: 60
        ),
        TXTChapterPreset(
            id: "lightNovel",
            title: "轻小说",
            detail: "第X话 / 幕 / 回，Chapter N，序章 / 幕间 / 尾声，1. 小标题",
            patterns: [
                #"^[ \t　]*Chapter[ \t.]*\d+[^\n]{0,40}$"#,
                #"^[ \t　]*第[零〇一二三四五六七八九十百千万两\d]+[话話幕回][ \t　:：、.\-·]*[^\n]{0,40}$"#,
                #"^[ \t　]*(?:序章|プロローグ|楔子|引子|幕间|幕間|尾声|終章|终章|后记|あとがき|番外[^\n]{0,20})[ \t　:：、.\-·]*[^\n]{0,30}$"#,
                #"^[ \t　]*[0-9０-９]{1,3}[\.、．][ \t　]*\S[^\n]{0,30}$"#,
            ],
            maxTitleLength: 60
        ),
        TXTChapterPreset(
            id: "bracketed",
            title: "符号 / 括号标题",
            detail: "【标题】、〔标题〕、〖标题〗、[标题] 以及 第X章",
            patterns: [
                #"^[ \t　]*(?:【[^\n】]{1,30}】|〔[^\n〕]{1,30}〕|〖[^\n〗]{1,30}〗|\[[^\]\n]{1,30}\])[ \t　]*$"#,
                #"^[ \t　]*第[零〇一二三四五六七八九十百千万两\d]+[章节话回卷集部篇][^\n]{0,40}$"#,
            ],
            maxTitleLength: 60
        ),
        TXTChapterPreset(
            id: "combined",
            title: "综合识别",
            detail: "合并标准中文章节、中文网文与轻小说常见格式",
            patterns: [
                #"^[ \t　]*(?:第[零〇一二三四五六七八九十百千万两\d]+[章节卷部回集篇][^\n]{0,30}|(?:序章|楔子|引子|前言|序言|后记|尾声|终章|番外[零〇一二三四五六七八九十百千万两\d]*)(?:[ \t:：·.、\-][^\n]{0,30})?|Chapter[ \t]+\d+[^\n]{0,30})[ \t　]*$"#,
                #"^[ \t　]*[（(【\[]?第[零〇一二三四五六七八九十百千万两\d]+[章节话話回卷集部篇][）)】\]]?[ \t　:：、.\-·]*[^\n]{0,40}$"#,
                #"^[ \t　]*[0-9０-９]{1,3}[\.、．][ \t　]*\S[^\n]{0,30}$"#,
            ],
            maxTitleLength: 80
        ),
    ]

    static func preset(id: String) -> TXTChapterPreset {
        all.first(where: { $0.id == id }) ?? all[0]
    }
}

struct TXTChapterRuleConfig: Codable, Equatable, Hashable {
    var mode: TXTChapterMode = .builtIn
    var presetID: String = TXTChapterPreset.standardID
    var customPattern: String = ""
    var fixedLength: Int = 3000
    var fixedLengthFallbackEnabled: Bool = false

    static let `default` = TXTChapterRuleConfig()

    var isDefault: Bool {
        mode == .builtIn
            && presetID == TXTChapterPreset.standardID
            && !fixedLengthFallbackEnabled
    }

    func clamped() -> TXTChapterRuleConfig {
        var copy = self
        copy.fixedLength = min(max(fixedLength, 100), 50000)
        return copy
    }

    private enum CodingKeys: String, CodingKey {
        case mode
        case presetID
        case customPattern
        case fixedLength
        case fixedLengthFallbackEnabled
    }

    init() {}

    init(mode: TXTChapterMode, presetID: String = TXTChapterPreset.standardID, customPattern: String = "", fixedLength: Int = 3000, fixedLengthFallbackEnabled: Bool = false) {
        self.mode = mode
        self.presetID = presetID
        self.customPattern = customPattern
        self.fixedLength = fixedLength
        self.fixedLengthFallbackEnabled = fixedLengthFallbackEnabled
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = TXTChapterRuleConfig()
        mode = try container.decodeIfPresent(TXTChapterMode.self, forKey: .mode) ?? defaults.mode
        presetID = try container.decodeIfPresent(String.self, forKey: .presetID) ?? defaults.presetID
        customPattern = try container.decodeIfPresent(String.self, forKey: .customPattern) ?? defaults.customPattern
        fixedLength = try container.decodeIfPresent(Int.self, forKey: .fixedLength) ?? defaults.fixedLength
        fixedLengthFallbackEnabled = try container.decodeIfPresent(Bool.self, forKey: .fixedLengthFallbackEnabled) ?? defaults.fixedLengthFallbackEnabled
        self = clamped()
    }
}

struct TXTRenderRule: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var pattern: String
    var replacement: String
    var isEnabled: Bool

    init(
        id: String = UUID().uuidString,
        name: String = "",
        pattern: String,
        replacement: String = "",
        isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.pattern = pattern
        self.replacement = replacement
        self.isEnabled = isEnabled
    }

    var displayName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? pattern : name
    }
}

enum TXTRuleScope: Hashable {
    case global
    case book(String)
}

struct TXTRuleConfiguration: Codable, Equatable {
    var chapter: TXTChapterRuleConfig = .default
    var globalRenderRules: [TXTRenderRule] = []
    var bookRenderRules: [String: [TXTRenderRule]] = [:]

    init() {}

    private enum CodingKeys: String, CodingKey {
        case chapter
        case globalRenderRules
        case bookRenderRules
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        chapter = try container.decodeIfPresent(TXTChapterRuleConfig.self, forKey: .chapter) ?? .default
        globalRenderRules = try container.decodeIfPresent([TXTRenderRule].self, forKey: .globalRenderRules) ?? []
        bookRenderRules = try container.decodeIfPresent([String: [TXTRenderRule]].self, forKey: .bookRenderRules) ?? [:]
    }
}
