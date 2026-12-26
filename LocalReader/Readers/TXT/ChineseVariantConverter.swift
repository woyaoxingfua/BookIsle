import Foundation

/// Pure local Simplified ↔ Traditional conversion. The primary path uses
/// Foundation's bundled ICU transform (offline). The character table below is
/// the deterministic fallback and also powers the EPUB WebKit DOM conversion.
enum ChineseVariantConverter {
    static let phrasesSimplifiedToTraditional: [(String, String)] = [
        ("头发", "頭髮"), ("理发", "理髮"), ("发型", "髮型"), ("脱发", "脫髮"),
        ("长发", "長髮"), ("短发", "短髮"), ("白发", "白髮"), ("发丝", "髮絲"),
        ("千钧一发", "千鈞一髮"),
        ("发现", "發現"), ("发生", "發生"), ("发展", "發展"), ("发明", "發明"),
        ("发布", "發布"), ("发送", "發送"), ("出发", "出發"), ("发动", "發動"),
        ("开发", "開發"), ("发扬", "發揚"), ("启发", "啟發"), ("批发", "批發"),
        ("干净", "乾淨"), ("干部", "幹部"), ("干活", "幹活"), ("干嘛", "幹嘛"),
        ("干劲", "幹勁"), ("树干", "樹幹"), ("躯干", "軀幹"), ("主干", "主幹"),
        ("才干", "才幹"), ("骨干", "骨幹"), ("能干", "能幹"), ("实干", "實幹"),
        ("干杯", "乾杯"), ("干旱", "乾旱"), ("干燥", "乾燥"), ("干涸", "乾涸"),
        ("干粮", "乾糧"), ("干脆", "乾脆"), ("饼干", "餅乾"), ("葡萄干", "葡萄乾"),
        ("干涉", "干涉"), ("干扰", "干擾"), ("相干", "相干"), ("若干", "若干"),
        ("面条", "麵條"), ("面粉", "麵粉"), ("面包", "麵包"), ("面食", "麵食"),
        ("拉面", "拉麵"), ("泡面", "泡麵"), ("方便面", "方便麵"), ("面馆", "麵館"),
        ("里面", "裡面"), ("这里", "這裡"), ("那里", "那裡"), ("哪里", "哪裡"),
        ("心里", "心裡"), ("家里", "家裡"), ("里屋", "裡屋"), ("里程", "里程"),
        ("以后", "以後"), ("后来", "後來"), ("以后", "以後"), ("皇后", "皇后"),
        ("以后", "以後"), ("台历", "檯曆"), ("台风", "颱風"), ("台灯", "檯燈"),
        ("台湾", "台灣"), ("舞台", "舞臺"), ("上台", "上臺"), ("前台", "前臺"),
        ("钟表", "鐘錶"), ("手表", "手錶"), ("钟爱", "鍾愛"), ("钟情", "鍾情"),
        ("时钟", "時鐘"), ("分钟", "分鐘"), ("闹钟", "鬧鐘"), ("钟声", "鐘聲"),
        ("复杂", "複雜"), ("复习", "復習"), ("复印", "複印"), ("复制", "複製"),
        ("重复", "重複"), ("恢复", "恢復"), ("复兴", "復興"), ("复仇", "復仇"),
        ("历史", "歷史"), ("日历", "日曆"), ("历时", "歷時"), ("农历", "農曆"),
        ("只见", "只見"), ("一只", "一隻"), ("只是", "只是"), ("只有", "只有"),
        ("船只", "船隻"), ("两只", "兩隻"),
        ("车库", "車庫"), ("车辆", "車輛"), ("车站", "車站"), ("自行车", "自行車"),
        ("害怕", "害怕"), ("松树", "松樹"), ("放松", "放鬆"), ("轻松", "輕鬆"),
        ("松柏", "松柏"), ("宽松", "寬鬆"),
        ("斗争", "鬥爭"), ("战斗", "戰鬥"), ("奋斗", "奮鬥"), ("斗志", "鬥志"),
        ("一斗米", "一斗米"), ("北斗", "北斗"),
        ("谷物", "穀物"), ("稻谷", "稻穀"), ("山谷", "山谷"),
        ("周围", "周圍"), ("周末", "週末"), ("周期", "週期"), ("一周", "一週"),
        ("周围", "周圍"),
        ("胡子", "鬍子"), ("胡须", "鬍鬚"), ("胡思乱想", "胡思亂想"), ("胡同", "胡同"),
        ("必须", "必須"), ("须知", "須知"), ("胡须", "鬍鬚"),
        ("心脏", "心臟"), ("肝脏", "肝臟"), ("肮脏", "骯髒"), ("脏衣服", "髒衣服"),
        ("划船", "划船"), ("计划", "計劃"), ("规划", "規劃"), ("划分", "劃分"),
        ("签名", "簽名"), ("签名", "簽名"), ("书签", "書籤"), ("标签", "標籤"),
        ("获得", "獲得"), ("收获", "收穫"), ("获奖", "獲獎"),
        ("苏醒", "蘇醒"), ("江苏", "江蘇"), ("苏州", "蘇州"),
        ("冲洗", "沖洗"), ("冲动", "衝動"), ("冲突", "衝突"), ("冲击", "衝擊"),
        ("冲茶", "沖茶"), ("冲洗", "沖洗"),
        ("舍得", "捨得"), ("宿舍", "宿舍"), ("取舍", "取捨"), ("施舍", "施捨"),
        ("采取", "採取"), ("采购", "採購"), ("开采", "開採"), ("采用", "採用"),
        ("征服", "征服"), ("长征", "長征"), ("征求", "徵求"), ("特征", "特徵"),
        ("开辟", "開闢"), ("復辟", "復辟"), ("复辟", "復辟"), ("精辟", "精闢"),
        ("关系", "關係"), ("联系", "聯繫"), ("系统", "系統"), ("系鞋带", "繫鞋帶"),
        ("什么", "什麼"), ("怎么", "怎麼"), ("那么", "那麼"), ("多么", "多麼"),
        ("其余", "其餘"), ("业余", "業餘"), ("多余", "多餘"), ("余下", "餘下"),
        ("防御", "防禦"), ("御寒", "禦寒"), ("抵御", "抵禦"), ("御用", "御用"),
        ("范围", "範圍"), ("模范", "模範"), ("示范", "示範"), ("范仲淹", "范仲淹"),
        ("丰富", "豐富"), ("丰收", "豐收"), ("风采", "風采"), ("风范", "風範"),
        ("丑陋", "醜陋"), ("丑角", "丑角"), ("小丑", "小丑"), ("丑时", "丑時"),
        ("占卜", "占卜"), ("占据", "佔據"), ("占领", "佔領"), ("占有", "佔有"),
        ("合并", "合併"), ("并且", "並且"), ("并列", "並列"), ("并不是", "並不是"),
        ("茶几", "茶几"), ("几乎", "幾乎"), ("几个", "幾個"), ("几何", "幾何"),
        ("叶子", "葉子"), ("树叶", "樹葉"), ("落叶", "落葉"), ("茶叶", "茶葉"),
        ("安宁", "安寧"), ("宁愿", "寧願"), ("宁静", "寧靜"), ("宁夏", "寧夏"),
        ("扑克", "撲克"), ("扑灭", "撲滅"), ("扑向", "撲向"), ("香气扑鼻", "香氣撲鼻"),
        ("呼吁", "呼籲"), ("气喘吁吁", "氣喘吁吁"),
        ("才能", "才能"), ("刚才", "剛才"), ("人才", "人才"), ("天才", "天才"),
        ("遮盖", "遮蓋"), ("覆盖", "覆蓋"), ("瓶盖", "瓶蓋"), ("盖章", "蓋章"),
    ]

    static let simplifiedToTraditional = makeMap(from: ChineseConversionTables.simplifiedToTraditionalPairs)
    static let traditionalToSimplified = makeMap(from: ChineseConversionTables.traditionalToSimplifiedPairs)

    static func convert(_ text: String, mode: ChineseConversionMode) -> String {
        switch mode {
        case .none:
            return text
        case .simplifiedToTraditional:
            if let transformed = text.applyingTransform(StringTransform("Simplified-Traditional"), reverse: false) {
                return transformed
            }
            return convertUsingTable(text, mode: mode)
        case .traditionalToSimplified:
            if let transformed = text.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) {
                return transformed
            }
            return convertUsingTable(text, mode: mode)
        }
    }

    /// Deterministic table/phrase path. This is also the exact algorithm
    /// embedded in the EPUB WebKit user script.
    static func convertUsingTable(_ text: String, mode: ChineseConversionMode) -> String {
        guard mode != .none, !text.isEmpty else { return text }
        let map = mode == .simplifiedToTraditional ? simplifiedToTraditional : traditionalToSimplified
        let phrases: [(String, String)] = mode == .simplifiedToTraditional ? phrasesSimplifiedToTraditional : []
        let sortedPhrases = phrases.sorted { $0.0.count > $1.0.count }
        let characters = Array(text)
        var output = ""
        output.reserveCapacity(text.count)
        var index = 0
        while index < characters.count {
            var matched = false
            if !sortedPhrases.isEmpty {
                for (source, target) in sortedPhrases {
                    let sourceChars = Array(source)
                    guard index + sourceChars.count <= characters.count else { continue }
                    if Array(characters[index..<(index + sourceChars.count)]) == sourceChars {
                        output += target
                        index += sourceChars.count
                        matched = true
                        break
                    }
                }
            }
            if !matched {
                let character = characters[index]
                if let replacement = map[character] {
                    output.append(replacement)
                } else {
                    output.append(character)
                }
                index += 1
            }
        }
        return output
    }

    /// Converts `text` while carrying an existing offset map forward. When ICU
    /// preserves UTF-16 length (the normal case for Han characters), the map is
    /// reused directly; otherwise a character-wise fallback preserves offsets.
    static func convertPreservingMap(
        _ text: String,
        mode: ChineseConversionMode,
        currentMap: [Int]
    ) -> (String, [Int]) {
        guard mode != .none, !text.isEmpty else { return (text, currentMap) }
        let converted = convert(text, mode: mode)
        if converted.utf16.count == text.utf16.count {
            return (converted, currentMap)
        }
        let map = mode == .simplifiedToTraditional ? simplifiedToTraditional : traditionalToSimplified
        var output = ""
        var newMap: [Int] = []
        var sourceOffset = 0
        for character in text {
            let unitCount = character.utf16.count
            let mappedOriginal = currentMap[min(sourceOffset, max(currentMap.count - 1, 0))]
            let replacement = map[character] ?? character
            output.append(replacement)
            let outUnits = replacement.utf16.count
            if outUnits > 0 {
                newMap.append(contentsOf: repeatElement(mappedOriginal, count: outUnits))
            }
            sourceOffset += unitCount
        }
        newMap.append(currentMap.last ?? 0)
        if newMap.count != output.utf16.count + 1 {
            let fallbackOriginalLength = currentMap.last ?? text.utf16.count
            let identity = Array(0...max(output.utf16.count, 0)).map { min($0, fallbackOriginalLength) }
            return (output, identity)
        }
        return (output, newMap)
    }

    static func makeMap(from pairs: String) -> [Character: Character] {
        let characters = Array(pairs)
        var map: [Character: Character] = [:]
        map.reserveCapacity(characters.count / 2)
        var index = 0
        while index + 1 < characters.count {
            map[characters[index]] = characters[index + 1]
            index += 2
        }
        return map
    }

    /// Returns a JavaScript snippet exposing the same table/phrase conversion
    /// used by the Swift fallback, for the EPUB DOM renderer.
    static func javaScriptRuntime() -> String {
        let s2tPairs = ChineseConversionTables.simplifiedToTraditionalPairs
        let t2sPairs = ChineseConversionTables.traditionalToSimplifiedPairs
        let phrases = phrasesSimplifiedToTraditional.map { [$0.0, $0.1] }
        let s2tJSON = jsonString(s2tPairs)
        let t2sJSON = jsonString(t2sPairs)
        let phrasesData = (try? JSONSerialization.data(withJSONObject: phrases, options: []))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        return """
        var __lrS2T = \(s2tJSON);
        var __lrT2S = \(t2sJSON);
        var __lrPhrases = \(phrasesData);
        """
    }

    private static func jsonString(_ value: String) -> String {
        if let data = try? JSONSerialization.data(withJSONObject: [value], options: []),
           let json = String(data: data, encoding: .utf8),
           json.count >= 2
        {
            return String(json.dropFirst().dropLast())
        }
        return "\"\""
    }
}
