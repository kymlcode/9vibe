import Foundation

/// Input modes available directly inside the Landscape Remote Desktop right-side keyboard —
/// completely eliminating any need to pop up the full-width bottom iOS system keyboard.
enum LandscapeInputMode: String, CaseIterable, Identifiable, Sendable {
    /// Built-in offline Simplified Chinese Pinyin IME with live candidate bar.
    case pinyin
    /// Standard English QWERTY.
    case english
    /// Built-in offline Japanese Romaji -> Hiragana / Katakana IME.
    case japanese
    /// Sends raw physical key events (`raw: true`) straight to the remote Mac's active system IME
    /// (supports any language installed on the Mac: Chinese, Japanese, Korean, European, etc.).
    case hostIME

    var id: String { rawValue }

    /// Short badge shown on the mode toggle button.
    var shortBadge: String {
        switch self {
        case .pinyin: "中文"
        case .english: "EN"
        case .japanese: "日本"
        case .hostIME: "Mac语"
        }
    }

    /// Descriptive label shown on the Space bar so the active input language is always unmistakable.
    var spaceLabel: String {
        switch self {
        case .pinyin: "拼音 · 空格"
        case .english: "Space"
        case .japanese: "かな · Space"
        case .hostIME: "Mac IME · Space"
        }
    }

    /// Placeholder hint shown inside the top input box.
    var inputPlaceholder: String {
        switch self {
        case .pinyin: String(appLocalized: "Chinese Pinyin active — type pinyin below or paste…")
        case .english: String(appLocalized: "English active — tap here to edit/paste, or type directly…")
        case .japanese: String(appLocalized: "Japanese Romaji active — type romaji (e.g. konnichiwa)…")
        case .hostIME: String(appLocalized: "Computer IME active — keys go straight to Mac's active language…")
        }
    }

    /// True when tapping letters should go straight to the remote computer as raw key taps.
    var sendsRawToHost: Bool { self == .hostIME }
}

/// Offline Simplified Chinese Pinyin + Japanese Romaji IME engine for the compact landscape keyboard.
/// Zero external dependencies, sub-millisecond lookup, full 400+ Mandarin syllable coverage + rich phrase lexicon.
enum PinyinIMEEngine {
    struct Candidate: Equatable, Hashable, Sendable, Identifiable {
        let text: String
        /// Number of raw Latin characters in the composing buffer consumed when this candidate is chosen.
        let consumedChars: Int
        var id: String { "\(text)#\(consumedChars)" }
    }

    // MARK: - Public API

    /// Formats the composing buffer with apostrophes between segmented syllables (e.g. `nihao` -> `ni'hao`).
    static func formattedPreedit(_ raw: String) -> String {
        let lower = raw.lowercased().filter(\.isASCII)
        guard !lower.isEmpty else { return "" }
        let parts = segment(lower)
        return parts.joined(separator: "'")
    }

    /// Produces ranked Chinese candidates for a lowercase Latin pinyin string.
    static func candidates(for raw: String, limit: Int = 36) -> [Candidate] {
        let input = raw.lowercased().filter { $0 >= "a" && $0 <= "z" }
        guard !input.isEmpty else { return [] }

        var results: [Candidate] = []
        var seen = Set<String>()
        func add(_ text: String, consumed: Int) {
            guard !text.isEmpty, consumed > 0, seen.insert(text).inserted else { return }
            results.append(Candidate(text: text, consumedChars: min(consumed, input.count)))
        }

        // 1. Exact full-buffer phrase matches.
        if let exactPhrases = phrases[input] {
            for p in exactPhrases { add(p, consumed: input.count) }
        }

        // 2. Exact single-syllable character matches (if entire buffer is one valid syllable).
        if let exactChars = syllables[input] {
            for ch in exactChars { add(String(ch), consumed: input.count) }
        }

        // 3. Initial-letter abbreviation phrase matches (e.g. "nh" -> "你好", "zw" -> "中文", "yczm" -> "远程桌面").
        if input.count >= 2 && input.count <= 6, let abbr = abbreviations[input] {
            for p in abbr { add(p, consumed: input.count) }
        }

        // 4. Multi-syllable segmentation & greedy phrase synthesis + prefix phrase matches.
        let segs = segment(input)
        if segs.count >= 2 {
            // Synthesize full sentence candidate from greedy longest phrase/syllable chunks.
            let synth = synthesize(segs)
            if !synth.isEmpty {
                add(synth, consumed: input.count)
            }
            // Offer shorter leading multi-syllable phrases (e.g., "yuancheng" out of "yuanchengzhuomian").
            var prefixLen = input.count
            for endIdx in stride(from: segs.count - 1, through: 2, by: -1) {
                prefixLen -= segs[endIdx].count
                let joined = segs[0..<endIdx].joined()
                if let ps = phrases[joined] {
                    for p in ps.prefix(4) { add(p, consumed: prefixLen) }
                }
            }
        }

        // 5. Prefix-matching phrases when the user is mid-typing a phrase (e.g. "nih" -> "你好", "zhongw" -> "中文").
        if results.count < limit {
            for (key, vals) in sortedPhraseKeys where key.hasPrefix(input) && key.count > input.count {
                for p in vals.prefix(2) {
                    add(p, consumed: input.count)
                    if results.count >= limit { break }
                }
                if results.count >= limit { break }
            }
        }

        // 6. Leading single syllable candidates (for multi-syllable buffers so user can pick 1 char at a time).
        if let first = segs.first {
            if let chars = syllables[first] {
                for ch in chars {
                    add(String(ch), consumed: first.count)
                    if results.count >= limit { break }
                }
            } else {
                // Partial syllable like "zh" or "sh" or "n": show top characters from matching syllables.
                for key in sortedSyllableKeys where key.hasPrefix(first) {
                    if let chars = syllables[key] {
                        for ch in chars.prefix(3) {
                            add(String(ch), consumed: first.count)
                            if results.count >= limit { break }
                        }
                    }
                    if results.count >= limit { break }
                }
            }
        }

        return Array(results.prefix(limit))
    }

    /// Maps common ASCII punctuation to full-width Chinese punctuation in Pinyin mode.
    static func chinesePunctuation(for ascii: String) -> String {
        switch ascii {
        case ",": "，"
        case ".": "。"
        case "?": "？"
        case "!": "！"
        case ":": "："
        case ";": "；"
        case "(": "（"
        case ")": "）"
        default: ascii
        }
    }

    /// Segments a continuous lowercase pinyin string into Mandarin syllables via greedy longest-prefix match.
    static func segment(_ input: String) -> [String] {
        let chars = Array(input)
        var out: [String] = []
        var i = 0
        while i < chars.count {
            var matchedLen = 0
            let maxLen = min(6, chars.count - i)
            for len in stride(from: maxLen, through: 1, by: -1) {
                let slice = String(chars[i..<(i + len)])
                if syllables[slice] != nil {
                    // Avoid greedy trap like "fangan" -> "fan"+"gan" vs "fang"+"an":
                    // if the remaining tail starts with a vowel and shrinking by 1 still leaves a valid syllable + valid next syllable,
                    // prefer splitting before the consonant so "xian" doesn't starve "an" unless needed.
                    if len > 1, i + len < chars.count {
                        let nextCh = chars[i + len]
                        let isVowel = nextCh == "a" || nextCh == "e" || nextCh == "o"
                        let shorter = String(chars[i..<(i + len - 1)])
                        let carry = String(chars[(i + len - 1)...min(i + len + 1, chars.count - 1)])
                        if isVowel, (chars[i + len - 1] == "n" || chars[i + len - 1] == "g"),
                           syllables[shorter] != nil,
                           syllables[String(chars[(i + len - 1)...(i + len)])] != nil,
                           phrases[slice + String(chars[(i + len)...])] == nil,
                           carry.count >= 2 {
                            // Check if splitting gives a cleaner consonant onset for the next syllable.
                            if chars[i + len - 1] == "n" {
                                matchedLen = len - 1
                                break
                            }
                        }
                    }
                    matchedLen = len
                    break
                }
            }
            if matchedLen > 0 {
                out.append(String(chars[i..<(i + matchedLen)]))
                i += matchedLen
            } else {
                // Keep trailing incomplete initial (e.g., "zh", "sh", "ch", or single consonant).
                let rem = String(chars[i...])
                if rem.hasPrefix("zh") || rem.hasPrefix("sh") || rem.hasPrefix("ch") {
                    out.append(String(chars[i..<(i + 2)]))
                    i += 2
                } else {
                    out.append(String(chars[i]))
                    i += 1
                }
            }
        }
        return out
    }

    private static func synthesize(_ segs: [String]) -> String {
        var out = ""
        var i = 0
        while i < segs.count {
            var matched = false
            let maxSpan = min(4, segs.count - i)
            if maxSpan >= 2 {
                for span in stride(from: maxSpan, through: 2, by: -1) {
                    let key = segs[i..<(i + span)].joined()
                    if let first = phrases[key]?.first {
                        out += first
                        i += span
                        matched = true
                        break
                    }
                }
            }
            if !matched {
                if let ch = syllables[segs[i]]?.first {
                    out.append(ch)
                } else if let matchKey = sortedSyllableKeys.first(where: { $0.hasPrefix(segs[i]) }),
                          let ch = syllables[matchKey]?.first {
                    out.append(ch)
                } else {
                    return ""
                }
                i += 1
            }
        }
        return out
    }

    // MARK: - Japanese Romaji -> Hiragana / Katakana

    static func japaneseCandidates(for raw: String) -> [Candidate] {
        let input = raw.lowercased().filter { $0 >= "a" && $0 <= "z" }
        guard !input.isEmpty else { return [] }
        var list: [Candidate] = []
        var seen = Set<String>()
        func add(_ text: String) {
            guard !text.isEmpty, seen.insert(text).inserted else { return }
            list.append(Candidate(text: text, consumedChars: input.count))
        }
        if let specials = japanesePhrases[input] {
            for s in specials { add(s) }
        }
        let hira = romajiToHiragana(input)
        add(hira)
        add(hiraganaToKatakana(hira))
        return list
    }

    private static let japanesePhrases: [String: [String]] = [
        "konnichiwa": ["こんにちは", "こんにちわ"],
        "konnichiha": ["こんにちは"],
        "konbanwa": ["こんばんは"],
        "ohayou": ["おはよう", "おはようございます"],
        "arigatou": ["ありがとう", "ありがとうございます"],
        "sumimasen": ["すみません"],
        "onegai": ["お願い", "おねがい"],
        "onegaishimasu": ["お願いします", "おねがいします"],
        "sayounara": ["さようなら"],
        "oyasumi": ["おやすみ"],
        "hai": ["はい"],
        "iie": ["いいえ"],
        "nihongo": ["日本語", "にほんご"],
        "tokyo": ["東京", "とうきょう"],
    ]

    private static func romajiToHiragana(_ input: String) -> String {
        let chars = Array(input)
        var out = ""
        var i = 0
        while i < chars.count {
            // Double consonant -> っ (except nn -> ん)
            if i + 1 < chars.count, chars[i] == chars[i + 1], chars[i] != "n",
               !"aeiou".contains(chars[i]) {
                out += "っ"
                i += 1
                continue
            }
            // nn: before a vowel/y (e.g. kon-ni-chi-ha), consume 1 'n' -> ん so the next 'n'+vowel forms な/に/ぬ/ね/の!
            // At end of string or before another consonant, consume both 'nn' -> ん.
            if i + 1 < chars.count, chars[i] == "n", chars[i + 1] == "n" {
                out += "ん"
                if i + 2 < chars.count && "aeiouy".contains(chars[i + 2]) {
                    i += 1
                } else {
                    i += 2
                }
                continue
            }
            // 3-char match (sha, chi, tsu, kya, ...)
            if i + 3 <= chars.count {
                let s3 = String(chars[i..<(i + 3)])
                if let kana = romajiTable[s3] { out += kana; i += 3; continue }
            }
            // 2-char match (ka, ki, ...)
            if i + 2 <= chars.count {
                let s2 = String(chars[i..<(i + 2)])
                if let kana = romajiTable[s2] { out += kana; i += 2; continue }
            }
            // 1-char vowel or standalone n before consonant
            let s1 = String(chars[i])
            if let kana = romajiTable[s1] {
                out += kana
                i += 1
                continue
            }
            if chars[i] == "n", i + 1 < chars.count, !"aeiouy".contains(chars[i + 1]) {
                out += "ん"
                i += 1
                continue
            }
            // Trailing incomplete consonant kept as romaji while composing
            out.append(chars[i])
            i += 1
        }
        return out
    }

    private static func hiraganaToKatakana(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for s in text.unicodeScalars {
            if s.value >= 0x3041 && s.value <= 0x3096, let k = UnicodeScalar(s.value + 0x60) {
                scalars.append(k)
            } else {
                scalars.append(s)
            }
        }
        return String(scalars)
    }

    // MARK: - Complete Mandarin Pinyin Syllable Table (410+ syllables)

    private static let sortedSyllableKeys: [String] = syllables.keys.sorted()
    private static let sortedPhraseKeys: [(String, [String])] = phrases.sorted { $0.key.count == $1.key.count ? $0.key < $1.key : $0.key.count < $1.key.count }

    private static let abbreviations: [String: [String]] = {
        var map: [String: [String]] = [:]
        for (pinyin, words) in phrases {
            let segs = segment(pinyin)
            guard segs.count >= 2 && segs.count <= 6 else { continue }
            let abbr = String(segs.compactMap(\.first))
            guard abbr.count >= 2 else { continue }
            var bucket = map[abbr] ?? []
            for w in words.prefix(2) where !bucket.contains(w) && bucket.count < 8 {
                bucket.append(w)
            }
            map[abbr] = bucket
        }
        return map
    }()

    static let syllables: [String: String] = [
        "a": "啊阿呵吖腌", "ai": "爱哀埃矮艾碍挨唉哎癌", "an": "安按案暗岸俺氨鞍胺", "ang": "昂盎肮", "ao": "奥傲熬澳袄凹敖拗",
        "ba": "把吧八爸巴拔霸罢坝芭疤", "bai": "白百摆败拜柏掰稗", "ban": "办版半班般板搬伴扮斑颁瓣",
        "bang": "帮棒榜绑傍邦磅膀", "bao": "包报保宝爆暴抱薄饱胞剥堡", "bei": "被北备背倍杯悲碑贝辈卑",
        "ben": "本奔笨苯夯", "beng": "崩蹦泵绷甭", "bi": "比必笔币闭避壁鼻毕彼逼碧", "bian": "变边便编遍辨辩扁贬鞭",
        "biao": "表标飙镖裱膘", "bie": "别憋瘪鳖", "bin": "宾滨斌彬频鬓", "bing": "并病兵冰饼柄丙秉",
        "bo": "波播博拨伯玻泊勃脖搏菠", "bu": "不部步布补捕怖簿哺卜",
        "ca": "擦拆嚓", "cai": "才采菜财猜彩裁材踩蔡", "can": "参残惨餐灿惭蚕", "cang": "藏仓苍沧舱",
        "cao": "草操槽曹糙", "ce": "测策册侧厕", "cen": "参岑涔", "ceng": "层曾蹭",
        "cha": "查差插茶察叉刹茬岔", "chai": "拆柴差钗", "chan": "产禅缠颤铲阐搀蝉馋",
        "chang": "长常场厂唱畅尝肠偿倡敞", "chao": "超朝抄潮吵炒巢嘲钞", "che": "车彻撤扯澈掣",
        "chen": "陈称沉晨尘臣衬趁辰", "cheng": "成程城称承诚乘盛撑橙澄", "chi": "吃持迟池尺齿赤斥翅驰耻",
        "chong": "重充冲虫崇宠涌", "chou": "抽愁臭仇筹酬丑稠", "chu": "出处初除触楚储厨础畜",
        "chua": "歘", "chuai": "揣踹", "chuan": "传穿船川串喘", "chuang": "创窗床闯疮", "chui": "吹垂锤炊",
        "chun": "春纯唇醇蠢", "chuo": "戳绰辍", "ci": "次此词辞磁刺慈瓷赐伺", "cong": "从聪丛匆葱",
        "cou": "凑", "cu": "促粗醋簇卒", "cuan": "窜篡攒", "cui": "催脆翠粹摧崔", "cun": "存村寸", "cuo": "错措搓挫撮",
        "da": "大打达答搭哒", "dai": "代带待戴袋贷呆逮歹", "dan": "但单淡担蛋弹丹胆诞旦",
        "dang": "当党档挡荡", "dao": "到道导倒刀岛盗稻悼捣", "de": "的得地德底", "dei": "得", "den": "扽",
        "deng": "等登灯邓瞪凳", "di": "地第低底帝敌递弟滴抵迪", "dia": "嗲", "dian": "点电店典垫殿颠巅",
        "diao": "调掉吊雕钓刁", "die": "叠跌爹蝶碟谍", "ding": "定顶订丁盯钉鼎", "diu": "丢",
        "dong": "动东懂冬洞冻董栋", "dou": "都斗豆抖陡逗兜", "du": "度读独毒督堵肚渡杜赌",
        "duan": "段断短端锻", "dui": "对队堆兑", "dun": "顿盾蹲炖吨钝", "duo": "多朵夺躲舵堕剁",
        "e": "饿额恶俄鹅哦呃遏鄂", "ei": "诶", "en": "嗯恩摁", "eng": "鞥", "er": "而二儿尔耳饵",
        "fa": "发法罚乏阀伐", "fan": "反翻饭范繁凡烦返泛犯番贩", "fang": "方放房防访仿芳纺妨",
        "fei": "非费飞废肥肺菲沸匪", "fen": "分份粉纷奋愤氛坟芬", "feng": "风封丰峰锋疯逢缝奉凤",
        "fo": "佛", "fou": "否", "fu": "服复副福付父负富附府夫扶符幅肤辅腐",
        "ga": "尬咖嘎", "gai": "改该概盖钙", "gan": "感干敢赶甘肝杆尴", "gang": "刚钢岗港纲缸杠",
        "gao": "高告搞稿糕膏", "ge": "个各格歌哥割隔革阁鸽", "gei": "给", "gen": "跟根", "geng": "更耕梗耿",
        "gong": "工公功共供攻宫恭贡弓", "gou": "够构购狗勾沟", "gu": "古固故股鼓骨顾估孤谷菇",
        "gua": "挂瓜刮寡卦", "guai": "怪乖拐", "guan": "关管观官馆惯冠贯灌", "guang": "光广逛",
        "gui": "规贵归鬼柜轨桂跪", "gun": "滚棍", "guo": "国过果锅郭裹",
        "ha": "哈蛤", "hai": "还海害孩咳骇", "han": "汉含寒喊汗韩旱罕焊", "hang": "行航杭夯",
        "hao": "好号毫豪耗浩", "he": "和合何喝河核盒贺荷赫", "hei": "黑嘿", "hen": "很恨狠痕",
        "heng": "横恒衡哼", "hong": "红宏洪轰虹鸿哄", "hou": "后候厚猴喉吼", "hu": "护户互呼乎湖胡虎忽糊壶",
        "hua": "化话画花华划滑", "huai": "坏怀淮", "huan": "换还环缓欢唤患幻", "huang": "黄荒慌皇晃煌谎",
        "hui": "会回挥灰汇惠毁慧绘辉恢", "hun": "混婚魂昏浑", "huo": "或活火获货伙豁惑",
        "ji": "机及几记基计集级极技济际寄季激既纪继即积激击绩急鸡", "jia": "家加价假架驾佳嘉夹嫁甲",
        "jian": "见间建件简检减键坚渐尖肩兼监剪践鉴", "jiang": "将讲江降奖姜疆酱",
        "jiao": "交教较角叫觉脚焦胶娇缴", "jie": "接解节界结姐借街介届阶戒洁杰",
        "jin": "进今近金仅尽紧禁劲斤锦", "jing": "经精京静境景警竟净镜竞敬径",
        "jiong": "窘炯", "jiu": "就九旧久救酒究纠", "ju": "局具据居句举拒距聚剧巨俱",
        "juan": "卷捐圈倦", "jue": "觉决绝掘爵", "jun": "军均君菌俊",
        "ka": "卡咖喀", "kai": "开凯楷", "kan": "看刊砍堪勘", "kang": "康抗扛慷",
        "kao": "考靠烤", "ke": "可科客克课刻颗壳渴", "kei": "尅", "ken": "肯恳啃", "keng": "坑吭",
        "kong": "空控恐孔", "kou": "口扣抠", "ku": "库苦酷哭裤", "kua": "跨夸垮", "kuai": "快块筷会",
        "kuan": "宽款", "kuang": "况框狂矿旷", "kui": "亏愧溃窥", "kun": "困昆捆", "kuo": "扩括阔",
        "la": "拉啦辣落蜡", "lai": "来赖莱", "lan": "蓝栏览兰懒烂拦篮", "lang": "浪朗狼廊",
        "lao": "老劳牢捞", "le": "了乐勒", "lei": "类累雷泪垒", "leng": "冷愣",
        "li": "里理力立历利离例丽礼李励粒厉", "lia": "俩", "lian": "连联练脸链恋廉莲",
        "liang": "两量亮良凉粮辆梁", "liao": "了料聊疗辽", "lie": "列烈裂猎劣",
        "lin": "林临邻淋磷", "ling": "领令零灵另龄凌铃", "liu": "流留六刘柳",
        "lo": "咯", "long": "龙隆笼拢", "lou": "楼漏露", "lu": "路录陆露炉鹿录鲁",
        "lv": "绿率旅律滤履", "luan": "乱卵", "lve": "略掠", "lun": "论轮伦", "luo": "落罗逻洛络螺",
        "ma": "吗妈码马麻骂嘛", "mai": "买麦卖迈埋脉", "man": "满慢漫蛮曼瞒", "mang": "忙盲茫芒",
        "mao": "毛猫帽贸冒貌矛", "me": "么", "mei": "没每美妹媒眉梅煤霉", "men": "们门闷",
        "meng": "梦猛蒙盟萌", "mi": "密米迷秘蜜弥", "mian": "面免棉眠绵", "miao": "秒描苗妙庙瞄",
        "mie": "灭蔑", "min": "民敏皿闽", "ming": "明名命鸣铭", "miu": "谬",
        "mo": "模默末磨魔摸膜莫墨", "mou": "某谋", "mu": "目木母幕墓牧慕",
        "na": "那拿哪纳呐娜", "nai": "乃耐奶奈", "nan": "难男南", "nang": "囊",
        "nao": "脑闹恼", "ne": "呢哪", "nei": "内", "nen": "嫩", "neng": "能",
        "ni": "你拟尼泥逆匿", "nian": "年念粘碾", "niang": "娘酿", "niao": "鸟尿",
        "nie": "捏", "nin": "您", "ning": "宁凝拧", "niu": "牛扭纽",
        "nong": "农浓弄", "nou": "耨", "nu": "努怒奴", "nv": "女", "nuan": "暖", "nve": "虐", "nuo": "诺挪",
        "o": "哦喔噢", "ou": "欧偶呕",
        "pa": "怕爬拍帕趴", "pai": "排拍派牌", "pan": "盘判盼攀", "pang": "旁胖庞",
        "pao": "跑泡抛炮袍", "pei": "配培陪佩赔", "pen": "喷盆", "peng": "朋碰彭棚膨",
        "pi": "批皮疲匹辟啤脾屁", "pian": "片偏篇骗", "piao": "票飘漂", "pie": "撇",
        "pin": "品拼频贫", "ping": "平评屏瓶凭苹", "po": "破迫坡婆颇", "pou": "剖", "pu": "普铺扑谱葡朴",
        "qi": "起其期七气企器奇齐汽启弃棋妻", "qia": "恰卡掐", "qian": "前千钱签浅欠迁牵潜",
        "qiang": "强抢墙枪腔", "qiao": "桥巧敲悄乔翘", "qie": "切且窃茄",
        "qin": "亲勤侵琴禽", "qing": "请清轻情青庆倾", "qiong": "穷琼", "qiu": "求球秋丘",
        "qu": "去取区曲趣驱趋", "quan": "全权圈劝泉拳", "que": "确却缺雀", "qun": "群裙",
        "ran": "然燃染", "rang": "让", "rao": "绕扰", "re": "热惹", "ren": "人认任忍刃仁",
        "reng": "仍扔", "ri": "日", "rong": "容融荣溶绒", "rou": "肉柔揉",
        "ru": "如入乳辱", "rua": "挼", "ruan": "软", "rui": "锐瑞", "run": "润", "ruo": "若弱",
        "sa": "撒洒萨", "sai": "赛塞", "san": "三散伞", "sang": "桑丧嗓", "sao": "扫骚嫂",
        "se": "色涩瑟", "sen": "森", "seng": "僧", "sha": "杀沙傻啥纱", "shai": "晒筛",
        "shan": "删山善闪衫扇擅", "shang": "上商伤尚赏", "shao": "少烧稍哨",
        "she": "设社涉射舍摄蛇", "shei": "谁", "shen": "深身什神审伸甚慎",
        "sheng": "生声省升胜剩圣盛", "shi": "是时事使实市十式世师识试示室视石史势",
        "shou": "手收受首售守瘦兽", "shu": "数书输术树属熟舒鼠", "shua": "刷耍",
        "shuai": "帅衰摔", "shuan": "栓", "shuang": "双爽霜", "shui": "水谁税睡",
        "shun": "顺瞬", "shuo": "说硕烁", "si": "四思私死丝司似寺",
        "song": "送松宋颂", "sou": "搜艘", "su": "速素苏诉宿塑俗",
        "suan": "算酸", "sui": "虽随岁碎", "sun": "损孙", "suo": "所缩锁索",
        "ta": "他她它踏塔塌", "tai": "台太态抬泰", "tan": "谈探弹叹炭坛摊", "tang": "糖堂躺汤唐烫",
        "tao": "套讨逃陶涛", "te": "特", "tei": "忒", "teng": "疼腾藤",
        "ti": "提体题替梯踢", "tian": "天添田甜填", "tiao": "条跳调挑", "tie": "贴铁",
        "ting": "听停厅庭挺", "tong": "同通统痛童铜筒", "tou": "头投透偷",
        "tu": "图突土涂途徒吐兔", "tuan": "团", "tui": "推退腿", "tun": "吞屯", "tuo": "托拖脱妥拓",
        "wa": "挖瓦娃哇袜", "wai": "外歪", "wan": "完万晚玩湾弯碗顽", "wang": "网往望王忘旺",
        "wei": "为位未微维委围威卫尾唯伟味", "wen": "文问稳温闻吻", "weng": "翁嗡",
        "wo": "我握卧窝", "wu": "无五物务误屋午武舞雾乌污",
        "xi": "系西息喜习细洗希吸戏席稀", "xia": "下夏吓狭峡瞎",
        "xian": "现先线显限县献鲜闲嫌险", "xiang": "想向项相像响香享箱详乡",
        "xiao": "小消效笑校销晓肖", "xie": "写些谢协鞋斜卸泄",
        "xin": "新心信欣辛薪芯", "xing": "行性星形兴幸醒姓",
        "xiong": "兄胸雄熊", "xiu": "修休秀袖绣",
        "xu": "需许续序虚须蓄叙", "xuan": "选宣旋悬", "xue": "学雪血削", "xun": "讯寻训迅询巡",
        "ya": "压亚牙雅呀押鸭", "yan": "研验言严演眼沿延颜盐烟岩",
        "yang": "样阳养扬洋央氧", "yao": "要药邀遥摇腰咬",
        "ye": "也业夜页野爷叶液", "yi": "一以已意移易义议医依艺亿益遗仪椅",
        "yin": "因音引银印隐饮阴", "ying": "应影营迎硬赢英鹰", "yo": "哟",
        "yong": "用永拥勇泳", "you": "有又由优友游油右幼邮犹",
        "yu": "与于语预育域遇雨余玉鱼愈娱欲", "yuan": "元原远院员园源圆愿",
        "yue": "月越约阅乐跃", "yun": "运云允韵晕",
        "za": "杂砸咋", "zai": "在再载灾仔", "zan": "赞咱暂攒", "zang": "脏葬藏",
        "zao": "早造遭噪糟", "ze": "则责择泽", "zei": "贼", "zen": "怎", "zeng": "增赠曾",
        "zha": "扎炸渣眨", "zhai": "摘窄债宅", "zhan": "展站战占粘斩",
        "zhang": "张长章掌账涨障", "zhao": "找照招召着赵", "zhe": "这着者折遮哲",
        "zhei": "这", "zhen": "真针震镇阵诊振", "zheng": "正整政证争征症",
        "zhi": "之只知制直值指质治支至职纸致止织", "zhong": "中重种终钟忠肿",
        "zhou": "周州洲舟轴昼", "zhu": "主住注助著筑柱猪竹", "zhua": "抓爪", "zhuai": "拽",
        "zhuan": "转专传赚砖", "zhuang": "装状撞壮庄", "zhui": "追坠",
        "zhun": "准", "zhuo": "桌捉着拙",
        "zi": "自子字资紫仔", "zong": "总宗纵踪综", "zou": "走奏",
        "zu": "组足族租阻祖", "zuan": "钻", "zui": "最嘴罪醉", "zun": "尊遵", "zuo": "做作左座坐昨"
    ]

    // MARK: - Rich Multi-Syllable Chinese Phrase Lexicon (Daily + Coding + Remote Work)

    static let phrases: [String: [String]] = [
        // Greetings & daily conversation
        "nihao": ["你好", "拟好"], "ninhao": ["您好"], "xiexie": ["谢谢"], "duibuqi": ["对不起"],
        "meiguanxi": ["没关系"], "keyi": ["可以"], "bukeyi": ["不可以"], "meiyou": ["没有"],
        "haode": ["好的"], "shoudao": ["收到"], "mingbai": ["明白"], "zhidaole": ["知道了"],
        "feichanghao": ["非常好"], "meiwenti": ["没问题"], "xinkule": ["辛苦了"], "shaodeng": ["稍等"],
        "mashang": ["马上"], "like": ["立刻"], "xianzai": ["现在"], "jintian": ["今天"],
        "mingtian": ["明天"], "zuotian": ["昨天"], "shijian": ["时间"], "shihou": ["时候"],
        "shenme": ["什么"], "zenme": ["怎么"], "zenmeyang": ["怎么样"], "weishenme": ["为什么"],
        "yinwei": ["因为"], "suoyi": ["所以"], "ruguo": ["如果"], "danshi": ["但是"],
        "ranhou": ["然后"], "huozhe": ["或者"], "erqie": ["而且"], "suiran": ["虽然"],
        "women": ["我们"], "nimen": ["你们"], "tamen": ["他们", "她们", "它们"], "dajia": ["大家"],
        "ziji": ["自己"], "zheli": ["这里"], "nali": ["那里"], "zhege": ["这个"], "nage": ["那个"],
        "duoshao": ["多少"], "yixia": ["一下"], "yiqi": ["一起"], "yizhi": ["一直"],
        "yiyang": ["一样"], "yiding": ["一定"], "yiban": ["一般"], "yijing": ["已经"],
        "zhengzai": ["正在"], "xuyao": ["需要"], "xiwang": ["希望"], "yinggai": ["应该"],
        "bixu": ["必须"], "nenggou": ["能够"], "keneng": ["可能"], "juede": ["觉得"],
        "renwei": ["认为"], "zhidao": ["知道"], "faxian": ["发现"], "kandao": ["看到"],
        "tingdao": ["听到"], "pengyou": ["朋友"], "gongzuo": ["工作"], "xuexi": ["学习"],
        "shenghuo": ["生活"], "zhongguo": ["中国"], "shijie": ["世界"], "difang": ["地方"],
        "dongxi": ["东西"], "shiqing": ["事情"], "beijing": ["北京"], "shanghai": ["上海"],
        "shenzhen": ["深圳"], "guangzhou": ["广州"], "hangzhou": ["杭州"], "chengdu": ["成都"],
        "kankan": ["看看"], "shishi": ["试试"], "bangwo": ["帮我"], "qingbang": ["请帮"],
        "qingwen": ["请问"], "xiexieni": ["谢谢你"], "zaijian": ["再见"], "wanshang": ["晚上"],
        "zaoshang": ["早上"], "zhongwu": ["中午"], "xiawu": ["下午"], "queding": ["确定"],
        "quxiao": ["取消"], "queren": ["确认"], "wancheng": ["完成"], "kaishi": ["开始"],
        "jieshu": ["结束"], "jixu": ["继续"], "zanting": ["暂停"], "tingzhi": ["停止"],
        "yunxing": ["运行"], "qidong": ["启动"], "guanbi": ["关闭"], "dakai": ["打开"],
        "fanhui": ["返回"], "tuichu": ["退出"], "shuaxin": ["刷新"], "chongshi": ["重试"],

        // Remote desktop, terminal, workspaces & app controls
        "yuancheng": ["远程"], "zhuomian": ["桌面"], "yuanchengzhuomian": ["远程桌面"],
        "zhongduan": ["终端"], "wenjian": ["文件"], "wenjianjia": ["文件夹"],
        "gongzuoqu": ["工作区"], "diannao": ["电脑"], "shouji": ["手机"], "pingban": ["平板"],
        "jianpan": ["键盘"], "shurufa": ["输入法"], "qiehuan": ["切换"],
        "qiehuanshurufa": ["切换输入法"], "zhongwen": ["中文"], "yingwen": ["英文"],
        "zhongying": ["中英"], "pinyin": ["拼音"], "riyu": ["日语"], "hanyu": ["韩语"],
        "huamian": ["画面"], "qingxidu": ["清晰度"], "chaoqing": ["超清"], "gaoqing": ["高清"],
        "biaoqing": ["标清"], "liuchang": ["流畅"], "zidong": ["自动"], "shoudong": ["手动"],
        "lianjie": ["连接"], "duankai": ["断开"], "chonglian": ["重连"], "wangluo": ["网络"],
        "yanchi": ["延迟"], "tongbu": ["同步"], "yuntongbu": ["云同步"],
        "mima": ["密码"], "miyao": ["密钥"], "peidui": ["配对"], "peiduima": ["配对码"],
        "erweima": ["二维码"], "saoma": ["扫码"], "shebei": ["设备"], "zhuji": ["主机"],
        "huabu": ["画布"], "chuangkou": ["窗口"], "biaoqian": ["标签"], "biaoqianlan": ["标签栏"],
        "hengping": ["横屏"], "shuping": ["竖屏"], "quanping": ["全屏"], "zuidahua": ["最大化"],
        "huanyuan": ["还原"], "suofang": ["缩放"], "gundong": ["滚动"], "huadong": ["滑动"],
        "dianji": ["点击"], "danji": ["单击"], "shuangji": ["双击"], "changban": ["长按"],
        "changan": ["长按"], "zuojian": ["左键"], "youjian": ["右键"], "shubiao": ["鼠标"],
        "zhichu": ["直触"], "chukong": ["触控"], "chukongban": ["触控板"],
        "fuzhi": ["复制"], "zhantie": ["粘贴"], "quanxuan": ["全选"], "jianqie": ["剪切"],
        "chexiao": ["撤销"], "baocun": ["保存"], "shanchu": ["删除"], "qingkong": ["清空"],
        "qingchu": ["清除"], "xinjian": ["新建"], "chongmingming": ["重命名"],
        "sousuo": ["搜索"], "chazhao": ["查找"], "tihuan": ["替换"], "bianji": ["编辑"],
        "fenxiang": ["分享"], "xiazai": ["下载"], "shangchuan": ["上传"], "anzhuang": ["安装"],
        "gengxin": ["更新"], "shengji": ["升级"], "banben": ["版本"], "fabu": ["发布"],
        "shezhi": ["设置"], "zhuti": ["主题"], "ziti": ["字体"], "yanse": ["颜色"],
        "baise": ["白色"], "heise": ["黑色"], "liangse": ["亮色"], "anse": ["暗色"],
        "quanxian": ["权限"], "yinsi": ["隐私"], "anquan": ["安全"], "xitong": ["系统"],
        "houtai": ["后台"], "suoping": ["锁屏"], "xiumian": ["休眠"], "daiji": ["待机"],
        "xiping": ["熄屏"], "huanxing": ["唤醒"], "yongjiu": ["永久"], "baochi": ["保持"],
        "huihua": ["会话"], "jilu": ["记录"], "lishi": ["历史"], "xianshi": ["显示"],
        "yincang": ["隐藏"], "tanchu": ["弹出"], "shurukuang": ["输入框"], "guangbiao": ["光标"],
        "fangxiangjian": ["方向键"], "kongge": ["空格"], "huiche": ["回车"],

        // Coding & engineering vocabulary
        "xiangmu": ["项目"], "daima": ["代码"], "wenti": ["问题"], "xiufu": ["修复"],
        "youhua": ["优化"], "kaifa": ["开发"], "sheji": ["设计"], "shixian": ["实现"],
        "ceshi": ["测试"], "yanzheng": ["验证"], "bianyi": ["编译"], "goujian": ["构建"],
        "bushu": ["部署"], "tijiao": ["提交"], "fenzhi": ["分支"], "hebing": ["合并"],
        "rizhi": ["日志"], "cuowu": ["错误"], "baocuo": ["报错"], "yichang": ["异常"],
        "paicha": ["排查"], "jiejue": ["解决"], "chuli": ["处理"], "fenxi": ["分析"],
        "jiemian": ["界面"], "fengge": ["风格"], "anniu": ["按钮"], "tanchuang": ["弹窗"],
        "buju": ["布局"], "yangshi": ["样式"], "shitu": ["视图"], "zujian": ["组件"],
        "fuwu": ["服务"], "fuwuqi": ["服务器"], "kehuduan": ["客户端"], "shujuku": ["数据库"],
        "jiekou": ["接口"], "hanshu": ["函数"], "bianliang": ["变量"], "leixing": ["类型"],
        "canshu": ["参数"], "fanhuizhi": ["返回值"], "peizhi": ["配置"], "huanjing": ["环境"],
        "mulu": ["目录"], "lujing": ["路径"], "mingling": ["命令"], "minglinghang": ["命令行"],
        "jiaoben": ["脚本"], "jincheng": ["进程"], "xiancheng": ["线程"], "neicun": ["内存"],
        "xingneng": ["性能"], "wending": ["稳定"], "zhengchang": ["正常"], "shibai": ["失败"],
        "chenggong": ["成功"], "jietu": ["截图"], "xiaoguo": ["效果"], "tiyan": ["体验"],
        "guangan": ["观感"], "shougan": ["手感"], "sudu": ["速度"], "dengdai": ["等待"],
        "luoji": ["逻辑"], "gongneng": ["功能"], "xuqiu": ["需求"], "fangan": ["方案"],
        "jihua": ["计划"], "jieduan": ["阶段"], "renwu": ["任务"], "jindu": ["进度"],
        "zhichi": ["支持"], "jianrong": ["兼容"], "shengcheng": ["生成"], "huoqu": ["获取"],
        "fasong": ["发送"], "jieshou": ["接收"], "jiami": ["加密"], "jiemi": ["解密"],
        "wangzhan": ["网站"], "wangye": ["网页"], "liulan": ["浏览"], "liulanqi": ["浏览器"],
        "wendang": ["文档"], "biji": ["笔记"], "beiwang": ["备忘"], "mokuai": ["模块"],
        "shuju": ["数据"], "neirong": ["内容"], "biaoti": ["标题"], "tishi": ["提示"],
        "jinggao": ["警告"], "zhuangtai": ["状态"], "liebiao": ["列表"], "kapian": ["卡片"],
        "caidan": ["菜单"], "gongjulan": ["工具栏"], "daohang": ["导航"], "shouye": ["首页"]
    ]

    private static let romajiTable: [String: String] = [
        "a": "あ", "i": "い", "u": "う", "e": "え", "o": "お",
        "ka": "か", "ki": "き", "ku": "く", "ke": "け", "ko": "こ",
        "sa": "さ", "si": "し", "shi": "し", "su": "す", "se": "せ", "so": "そ",
        "ta": "た", "ti": "ち", "chi": "ち", "tu": "つ", "tsu": "つ", "te": "て", "to": "と",
        "na": "な", "ni": "に", "nu": "ぬ", "ne": "ね", "no": "の",
        "ha": "は", "hi": "ひ", "hu": "ふ", "fu": "ふ", "he": "へ", "ho": "ほ",
        "ma": "ま", "mi": "み", "mu": "む", "me": "め", "mo": "も",
        "ya": "や", "yu": "ゆ", "yo": "よ",
        "ra": "ら", "ri": "り", "ru": "る", "re": "れ", "ro": "ろ",
        "wa": "わ", "wo": "を",
        "ga": "が", "gi": "ぎ", "gu": "ぐ", "ge": "げ", "go": "ご",
        "za": "ざ", "zi": "じ", "ji": "じ", "zu": "ず", "ze": "ぜ", "zo": "ぞ",
        "da": "だ", "di": "ぢ", "du": "づ", "de": "で", "do": "ど",
        "ba": "ば", "bi": "び", "bu": "ぶ", "be": "べ", "bo": "ぼ",
        "pa": "ぱ", "pi": "ぴ", "pu": "ぷ", "pe": "ぺ", "po": "ぽ",
        "kya": "きゃ", "kyu": "きゅ", "kyo": "きょ",
        "sha": "しゃ", "shu": "しゅ", "sho": "しょ", "sya": "しゃ", "syu": "しゅ", "syo": "しょ",
        "cha": "ちゃ", "chu": "ちゅ", "cho": "ちょ", "tya": "ちゃ", "tyu": "ちゅ", "tyo": "ちょ",
        "nya": "にゃ", "nyu": "にゅ", "nyo": "にょ",
        "hya": "ひゃ", "hyu": "ひゅ", "hyo": "ひょ",
        "mya": "みゃ", "myu": "みゅ", "myo": "みょ",
        "rya": "りゃ", "ryu": "りゅ", "ryo": "りょ",
        "gya": "ぎゃ", "gyu": "ぎゅ", "gyo": "ぎょ",
        "ja": "じゃ", "ju": "じゅ", "jo": "じょ", "jya": "じゃ", "jyu": "じゅ", "jyo": "じょ",
        "bya": "びゃ", "byu": "びゅ", "byo": "びょ",
        "pya": "ぴゃ", "pyu": "ぴゅ", "pyo": "ぴょ"
    ]
}
