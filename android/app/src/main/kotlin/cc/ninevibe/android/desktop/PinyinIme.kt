package cc.ninevibe.android.desktop

// Port of ios/App/Sources/Model/PinyinIMEEngine.swift (offline Pinyin and Japanese Romaji IME). Pure Kotlin.

/** Input modes of the landscape on-screen keyboard. */
enum class LandscapeInputMode(val wire: String) {
    Pinyin("pinyin"),
    English("english"),
    Japanese("japanese"),
    HostIme("hostIME");

    /** Short badge shown on the mode toggle button. */
    val shortBadge: String
        get() = when (this) {
            Pinyin -> "中文"
            English -> "EN"
            Japanese -> "日本"
            HostIme -> "Mac语"
        }

    /** Label shown on the Space bar. */
    val spaceLabel: String
        get() = when (this) {
            Pinyin -> "拼音 · 空格"
            English -> "Space"
            Japanese -> "かな · Space"
            HostIme -> "Mac IME · Space"
        }

    val placeholderEn: String
        get() = when (this) {
            Pinyin -> "Chinese Pinyin active — type pinyin below or paste…"
            English -> "English active — tap here to edit/paste, or type directly…"
            Japanese -> "Japanese Romaji active — type romaji (e.g. konnichiwa)…"
            HostIme -> "Computer IME active — keys go straight to Mac's active language…"
        }

    val placeholderZh: String
        get() = when (this) {
            Pinyin -> "中文拼音已开启：下方键入拼音选字，或直接粘贴…"
            English -> "英文模式：点此编辑或粘贴，未聚焦时直接发送到电脑…"
            Japanese -> "日语罗马音已开启：输入罗马音（如 konnichiwa）…"
            HostIme -> "电脑输入法模式：按键直达 Mac 当前语言（点下方可切 Mac 语言）"
        }

    /** True when tapping letters should go straight to the computer as raw key taps. */
    val sendsRawToHost: Boolean get() = this == HostIme
}

/** Data tables, copied entry for entry from the Swift engine. */
private object PinyinTables {
    val syllables: Map<String, String> = mapOf(
        "a" to "啊阿呵吖腌",
        "ai" to "爱哀埃矮艾碍挨唉哎癌",
        "an" to "安按案暗岸俺氨鞍胺",
        "ang" to "昂盎肮",
        "ao" to "奥傲熬澳袄凹敖拗",
        "ba" to "把吧八爸巴拔霸罢坝芭疤",
        "bai" to "白百摆败拜柏掰稗",
        "ban" to "办版半班般板搬伴扮斑颁瓣",
        "bang" to "帮棒榜绑傍邦磅膀",
        "bao" to "包报保宝爆暴抱薄饱胞剥堡",
        "bei" to "被北备背倍杯悲碑贝辈卑",
        "ben" to "本奔笨苯夯",
        "beng" to "崩蹦泵绷甭",
        "bi" to "比必笔币闭避壁鼻毕彼逼碧",
        "bian" to "变边便编遍辨辩扁贬鞭",
        "biao" to "表标飙镖裱膘",
        "bie" to "别憋瘪鳖",
        "bin" to "宾滨斌彬频鬓",
        "bing" to "并病兵冰饼柄丙秉",
        "bo" to "波播博拨伯玻泊勃脖搏菠",
        "bu" to "不部步布补捕怖簿哺卜",
        "ca" to "擦拆嚓",
        "cai" to "才采菜财猜彩裁材踩蔡",
        "can" to "参残惨餐灿惭蚕",
        "cang" to "藏仓苍沧舱",
        "cao" to "草操槽曹糙",
        "ce" to "测策册侧厕",
        "cen" to "参岑涔",
        "ceng" to "层曾蹭",
        "cha" to "查差插茶察叉刹茬岔",
        "chai" to "拆柴差钗",
        "chan" to "产禅缠颤铲阐搀蝉馋",
        "chang" to "长常场厂唱畅尝肠偿倡敞",
        "chao" to "超朝抄潮吵炒巢嘲钞",
        "che" to "车彻撤扯澈掣",
        "chen" to "陈称沉晨尘臣衬趁辰",
        "cheng" to "成程城称承诚乘盛撑橙澄",
        "chi" to "吃持迟池尺齿赤斥翅驰耻",
        "chong" to "重充冲虫崇宠涌",
        "chou" to "抽愁臭仇筹酬丑稠",
        "chu" to "出处初除触楚储厨础畜",
        "chua" to "歘",
        "chuai" to "揣踹",
        "chuan" to "传穿船川串喘",
        "chuang" to "创窗床闯疮",
        "chui" to "吹垂锤炊",
        "chun" to "春纯唇醇蠢",
        "chuo" to "戳绰辍",
        "ci" to "次此词辞磁刺慈瓷赐伺",
        "cong" to "从聪丛匆葱",
        "cou" to "凑",
        "cu" to "促粗醋簇卒",
        "cuan" to "窜篡攒",
        "cui" to "催脆翠粹摧崔",
        "cun" to "存村寸",
        "cuo" to "错措搓挫撮",
        "da" to "大打达答搭哒",
        "dai" to "代带待戴袋贷呆逮歹",
        "dan" to "但单淡担蛋弹丹胆诞旦",
        "dang" to "当党档挡荡",
        "dao" to "到道导倒刀岛盗稻悼捣",
        "de" to "的得地德底",
        "dei" to "得",
        "den" to "扽",
        "deng" to "等登灯邓瞪凳",
        "di" to "地第低底帝敌递弟滴抵迪",
        "dia" to "嗲",
        "dian" to "点电店典垫殿颠巅",
        "diao" to "调掉吊雕钓刁",
        "die" to "叠跌爹蝶碟谍",
        "ding" to "定顶订丁盯钉鼎",
        "diu" to "丢",
        "dong" to "动东懂冬洞冻董栋",
        "dou" to "都斗豆抖陡逗兜",
        "du" to "度读独毒督堵肚渡杜赌",
        "duan" to "段断短端锻",
        "dui" to "对队堆兑",
        "dun" to "顿盾蹲炖吨钝",
        "duo" to "多朵夺躲舵堕剁",
        "e" to "饿额恶俄鹅哦呃遏鄂",
        "ei" to "诶",
        "en" to "嗯恩摁",
        "eng" to "鞥",
        "er" to "而二儿尔耳饵",
        "fa" to "发法罚乏阀伐",
        "fan" to "反翻饭范繁凡烦返泛犯番贩",
        "fang" to "方放房防访仿芳纺妨",
        "fei" to "非费飞废肥肺菲沸匪",
        "fen" to "分份粉纷奋愤氛坟芬",
        "feng" to "风封丰峰锋疯逢缝奉凤",
        "fo" to "佛",
        "fou" to "否",
        "fu" to "服复副福付父负富附府夫扶符幅肤辅腐",
        "ga" to "尬咖嘎",
        "gai" to "改该概盖钙",
        "gan" to "感干敢赶甘肝杆尴",
        "gang" to "刚钢岗港纲缸杠",
        "gao" to "高告搞稿糕膏",
        "ge" to "个各格歌哥割隔革阁鸽",
        "gei" to "给",
        "gen" to "跟根",
        "geng" to "更耕梗耿",
        "gong" to "工公功共供攻宫恭贡弓",
        "gou" to "够构购狗勾沟",
        "gu" to "古固故股鼓骨顾估孤谷菇",
        "gua" to "挂瓜刮寡卦",
        "guai" to "怪乖拐",
        "guan" to "关管观官馆惯冠贯灌",
        "guang" to "光广逛",
        "gui" to "规贵归鬼柜轨桂跪",
        "gun" to "滚棍",
        "guo" to "国过果锅郭裹",
        "ha" to "哈蛤",
        "hai" to "还海害孩咳骇",
        "han" to "汉含寒喊汗韩旱罕焊",
        "hang" to "行航杭夯",
        "hao" to "好号毫豪耗浩",
        "he" to "和合何喝河核盒贺荷赫",
        "hei" to "黑嘿",
        "hen" to "很恨狠痕",
        "heng" to "横恒衡哼",
        "hong" to "红宏洪轰虹鸿哄",
        "hou" to "后候厚猴喉吼",
        "hu" to "护户互呼乎湖胡虎忽糊壶",
        "hua" to "化话画花华划滑",
        "huai" to "坏怀淮",
        "huan" to "换还环缓欢唤患幻",
        "huang" to "黄荒慌皇晃煌谎",
        "hui" to "会回挥灰汇惠毁慧绘辉恢",
        "hun" to "混婚魂昏浑",
        "huo" to "或活火获货伙豁惑",
        "ji" to "机及几记基计集级极技济际寄季激既纪继即积激击绩急鸡",
        "jia" to "家加价假架驾佳嘉夹嫁甲",
        "jian" to "见间建件简检减键坚渐尖肩兼监剪践鉴",
        "jiang" to "将讲江降奖姜疆酱",
        "jiao" to "交教较角叫觉脚焦胶娇缴",
        "jie" to "接解节界结姐借街介届阶戒洁杰",
        "jin" to "进今近金仅尽紧禁劲斤锦",
        "jing" to "经精京静境景警竟净镜竞敬径",
        "jiong" to "窘炯",
        "jiu" to "就九旧久救酒究纠",
        "ju" to "局具据居句举拒距聚剧巨俱",
        "juan" to "卷捐圈倦",
        "jue" to "觉决绝掘爵",
        "jun" to "军均君菌俊",
        "ka" to "卡咖喀",
        "kai" to "开凯楷",
        "kan" to "看刊砍堪勘",
        "kang" to "康抗扛慷",
        "kao" to "考靠烤",
        "ke" to "可科客克课刻颗壳渴",
        "kei" to "尅",
        "ken" to "肯恳啃",
        "keng" to "坑吭",
        "kong" to "空控恐孔",
        "kou" to "口扣抠",
        "ku" to "库苦酷哭裤",
        "kua" to "跨夸垮",
        "kuai" to "快块筷会",
        "kuan" to "宽款",
        "kuang" to "况框狂矿旷",
        "kui" to "亏愧溃窥",
        "kun" to "困昆捆",
        "kuo" to "扩括阔",
        "la" to "拉啦辣落蜡",
        "lai" to "来赖莱",
        "lan" to "蓝栏览兰懒烂拦篮",
        "lang" to "浪朗狼廊",
        "lao" to "老劳牢捞",
        "le" to "了乐勒",
        "lei" to "类累雷泪垒",
        "leng" to "冷愣",
        "li" to "里理力立历利离例丽礼李励粒厉",
        "lia" to "俩",
        "lian" to "连联练脸链恋廉莲",
        "liang" to "两量亮良凉粮辆梁",
        "liao" to "了料聊疗辽",
        "lie" to "列烈裂猎劣",
        "lin" to "林临邻淋磷",
        "ling" to "领令零灵另龄凌铃",
        "liu" to "流留六刘柳",
        "lo" to "咯",
        "long" to "龙隆笼拢",
        "lou" to "楼漏露",
        "lu" to "路录陆露炉鹿录鲁",
        "lv" to "绿率旅律滤履",
        "luan" to "乱卵",
        "lve" to "略掠",
        "lun" to "论轮伦",
        "luo" to "落罗逻洛络螺",
        "ma" to "吗妈码马麻骂嘛",
        "mai" to "买麦卖迈埋脉",
        "man" to "满慢漫蛮曼瞒",
        "mang" to "忙盲茫芒",
        "mao" to "毛猫帽贸冒貌矛",
        "me" to "么",
        "mei" to "没每美妹媒眉梅煤霉",
        "men" to "们门闷",
        "meng" to "梦猛蒙盟萌",
        "mi" to "密米迷秘蜜弥",
        "mian" to "面免棉眠绵",
        "miao" to "秒描苗妙庙瞄",
        "mie" to "灭蔑",
        "min" to "民敏皿闽",
        "ming" to "明名命鸣铭",
        "miu" to "谬",
        "mo" to "模默末磨魔摸膜莫墨",
        "mou" to "某谋",
        "mu" to "目木母幕墓牧慕",
        "na" to "那拿哪纳呐娜",
        "nai" to "乃耐奶奈",
        "nan" to "难男南",
        "nang" to "囊",
        "nao" to "脑闹恼",
        "ne" to "呢哪",
        "nei" to "内",
        "nen" to "嫩",
        "neng" to "能",
        "ni" to "你拟尼泥逆匿",
        "nian" to "年念粘碾",
        "niang" to "娘酿",
        "niao" to "鸟尿",
        "nie" to "捏",
        "nin" to "您",
        "ning" to "宁凝拧",
        "niu" to "牛扭纽",
        "nong" to "农浓弄",
        "nou" to "耨",
        "nu" to "努怒奴",
        "nv" to "女",
        "nuan" to "暖",
        "nve" to "虐",
        "nuo" to "诺挪",
        "o" to "哦喔噢",
        "ou" to "欧偶呕",
        "pa" to "怕爬拍帕趴",
        "pai" to "排拍派牌",
        "pan" to "盘判盼攀",
        "pang" to "旁胖庞",
        "pao" to "跑泡抛炮袍",
        "pei" to "配培陪佩赔",
        "pen" to "喷盆",
        "peng" to "朋碰彭棚膨",
        "pi" to "批皮疲匹辟啤脾屁",
        "pian" to "片偏篇骗",
        "piao" to "票飘漂",
        "pie" to "撇",
        "pin" to "品拼频贫",
        "ping" to "平评屏瓶凭苹",
        "po" to "破迫坡婆颇",
        "pou" to "剖",
        "pu" to "普铺扑谱葡朴",
        "qi" to "起其期七气企器奇齐汽启弃棋妻",
        "qia" to "恰卡掐",
        "qian" to "前千钱签浅欠迁牵潜",
        "qiang" to "强抢墙枪腔",
        "qiao" to "桥巧敲悄乔翘",
        "qie" to "切且窃茄",
        "qin" to "亲勤侵琴禽",
        "qing" to "请清轻情青庆倾",
        "qiong" to "穷琼",
        "qiu" to "求球秋丘",
        "qu" to "去取区曲趣驱趋",
        "quan" to "全权圈劝泉拳",
        "que" to "确却缺雀",
        "qun" to "群裙",
        "ran" to "然燃染",
        "rang" to "让",
        "rao" to "绕扰",
        "re" to "热惹",
        "ren" to "人认任忍刃仁",
        "reng" to "仍扔",
        "ri" to "日",
        "rong" to "容融荣溶绒",
        "rou" to "肉柔揉",
        "ru" to "如入乳辱",
        "rua" to "挼",
        "ruan" to "软",
        "rui" to "锐瑞",
        "run" to "润",
        "ruo" to "若弱",
        "sa" to "撒洒萨",
        "sai" to "赛塞",
        "san" to "三散伞",
        "sang" to "桑丧嗓",
        "sao" to "扫骚嫂",
        "se" to "色涩瑟",
        "sen" to "森",
        "seng" to "僧",
        "sha" to "杀沙傻啥纱",
        "shai" to "晒筛",
        "shan" to "删山善闪衫扇擅",
        "shang" to "上商伤尚赏",
        "shao" to "少烧稍哨",
        "she" to "设社涉射舍摄蛇",
        "shei" to "谁",
        "shen" to "深身什神审伸甚慎",
        "sheng" to "生声省升胜剩圣盛",
        "shi" to "是时事使实市十式世师识试示室视石史势",
        "shou" to "手收受首售守瘦兽",
        "shu" to "数书输术树属熟舒鼠",
        "shua" to "刷耍",
        "shuai" to "帅衰摔",
        "shuan" to "栓",
        "shuang" to "双爽霜",
        "shui" to "水谁税睡",
        "shun" to "顺瞬",
        "shuo" to "说硕烁",
        "si" to "四思私死丝司似寺",
        "song" to "送松宋颂",
        "sou" to "搜艘",
        "su" to "速素苏诉宿塑俗",
        "suan" to "算酸",
        "sui" to "虽随岁碎",
        "sun" to "损孙",
        "suo" to "所缩锁索",
        "ta" to "他她它踏塔塌",
        "tai" to "台太态抬泰",
        "tan" to "谈探弹叹炭坛摊",
        "tang" to "糖堂躺汤唐烫",
        "tao" to "套讨逃陶涛",
        "te" to "特",
        "tei" to "忒",
        "teng" to "疼腾藤",
        "ti" to "提体题替梯踢",
        "tian" to "天添田甜填",
        "tiao" to "条跳调挑",
        "tie" to "贴铁",
        "ting" to "听停厅庭挺",
        "tong" to "同通统痛童铜筒",
        "tou" to "头投透偷",
        "tu" to "图突土涂途徒吐兔",
        "tuan" to "团",
        "tui" to "推退腿",
        "tun" to "吞屯",
        "tuo" to "托拖脱妥拓",
        "wa" to "挖瓦娃哇袜",
        "wai" to "外歪",
        "wan" to "完万晚玩湾弯碗顽",
        "wang" to "网往望王忘旺",
        "wei" to "为位未微维委围威卫尾唯伟味",
        "wen" to "文问稳温闻吻",
        "weng" to "翁嗡",
        "wo" to "我握卧窝",
        "wu" to "无五物务误屋午武舞雾乌污",
        "xi" to "系西息喜习细洗希吸戏席稀",
        "xia" to "下夏吓狭峡瞎",
        "xian" to "现先线显限县献鲜闲嫌险",
        "xiang" to "想向项相像响香享箱详乡",
        "xiao" to "小消效笑校销晓肖",
        "xie" to "写些谢协鞋斜卸泄",
        "xin" to "新心信欣辛薪芯",
        "xing" to "行性星形兴幸醒姓",
        "xiong" to "兄胸雄熊",
        "xiu" to "修休秀袖绣",
        "xu" to "需许续序虚须蓄叙",
        "xuan" to "选宣旋悬",
        "xue" to "学雪血削",
        "xun" to "讯寻训迅询巡",
        "ya" to "压亚牙雅呀押鸭",
        "yan" to "研验言严演眼沿延颜盐烟岩",
        "yang" to "样阳养扬洋央氧",
        "yao" to "要药邀遥摇腰咬",
        "ye" to "也业夜页野爷叶液",
        "yi" to "一以已意移易义议医依艺亿益遗仪椅",
        "yin" to "因音引银印隐饮阴",
        "ying" to "应影营迎硬赢英鹰",
        "yo" to "哟",
        "yong" to "用永拥勇泳",
        "you" to "有又由优友游油右幼邮犹",
        "yu" to "与于语预育域遇雨余玉鱼愈娱欲",
        "yuan" to "元原远院员园源圆愿",
        "yue" to "月越约阅乐跃",
        "yun" to "运云允韵晕",
        "za" to "杂砸咋",
        "zai" to "在再载灾仔",
        "zan" to "赞咱暂攒",
        "zang" to "脏葬藏",
        "zao" to "早造遭噪糟",
        "ze" to "则责择泽",
        "zei" to "贼",
        "zen" to "怎",
        "zeng" to "增赠曾",
        "zha" to "扎炸渣眨",
        "zhai" to "摘窄债宅",
        "zhan" to "展站战占粘斩",
        "zhang" to "张长章掌账涨障",
        "zhao" to "找照招召着赵",
        "zhe" to "这着者折遮哲",
        "zhei" to "这",
        "zhen" to "真针震镇阵诊振",
        "zheng" to "正整政证争征症",
        "zhi" to "之只知制直值指质治支至职纸致止织",
        "zhong" to "中重种终钟忠肿",
        "zhou" to "周州洲舟轴昼",
        "zhu" to "主住注助著筑柱猪竹",
        "zhua" to "抓爪",
        "zhuai" to "拽",
        "zhuan" to "转专传赚砖",
        "zhuang" to "装状撞壮庄",
        "zhui" to "追坠",
        "zhun" to "准",
        "zhuo" to "桌捉着拙",
        "zi" to "自子字资紫仔",
        "zong" to "总宗纵踪综",
        "zou" to "走奏",
        "zu" to "组足族租阻祖",
        "zuan" to "钻",
        "zui" to "最嘴罪醉",
        "zun" to "尊遵",
        "zuo" to "做作左座坐昨",
    )

    val phrases: Map<String, List<String>> = mapOf(
        "nihao" to listOf("你好", "拟好"),
        "ninhao" to listOf("您好"),
        "xiexie" to listOf("谢谢"),
        "duibuqi" to listOf("对不起"),
        "meiguanxi" to listOf("没关系"),
        "keyi" to listOf("可以"),
        "bukeyi" to listOf("不可以"),
        "meiyou" to listOf("没有"),
        "haode" to listOf("好的"),
        "shoudao" to listOf("收到"),
        "mingbai" to listOf("明白"),
        "zhidaole" to listOf("知道了"),
        "feichanghao" to listOf("非常好"),
        "meiwenti" to listOf("没问题"),
        "xinkule" to listOf("辛苦了"),
        "shaodeng" to listOf("稍等"),
        "mashang" to listOf("马上"),
        "like" to listOf("立刻"),
        "xianzai" to listOf("现在"),
        "jintian" to listOf("今天"),
        "mingtian" to listOf("明天"),
        "zuotian" to listOf("昨天"),
        "shijian" to listOf("时间"),
        "shihou" to listOf("时候"),
        "shenme" to listOf("什么"),
        "zenme" to listOf("怎么"),
        "zenmeyang" to listOf("怎么样"),
        "weishenme" to listOf("为什么"),
        "yinwei" to listOf("因为"),
        "suoyi" to listOf("所以"),
        "ruguo" to listOf("如果"),
        "danshi" to listOf("但是"),
        "ranhou" to listOf("然后"),
        "huozhe" to listOf("或者"),
        "erqie" to listOf("而且"),
        "suiran" to listOf("虽然"),
        "women" to listOf("我们"),
        "nimen" to listOf("你们"),
        "tamen" to listOf("他们", "她们", "它们"),
        "dajia" to listOf("大家"),
        "ziji" to listOf("自己"),
        "zheli" to listOf("这里"),
        "nali" to listOf("那里"),
        "zhege" to listOf("这个"),
        "nage" to listOf("那个"),
        "duoshao" to listOf("多少"),
        "yixia" to listOf("一下"),
        "yiqi" to listOf("一起"),
        "yizhi" to listOf("一直"),
        "yiyang" to listOf("一样"),
        "yiding" to listOf("一定"),
        "yiban" to listOf("一般"),
        "yijing" to listOf("已经"),
        "zhengzai" to listOf("正在"),
        "xuyao" to listOf("需要"),
        "xiwang" to listOf("希望"),
        "yinggai" to listOf("应该"),
        "bixu" to listOf("必须"),
        "nenggou" to listOf("能够"),
        "keneng" to listOf("可能"),
        "juede" to listOf("觉得"),
        "renwei" to listOf("认为"),
        "zhidao" to listOf("知道"),
        "faxian" to listOf("发现"),
        "kandao" to listOf("看到"),
        "tingdao" to listOf("听到"),
        "pengyou" to listOf("朋友"),
        "gongzuo" to listOf("工作"),
        "xuexi" to listOf("学习"),
        "shenghuo" to listOf("生活"),
        "zhongguo" to listOf("中国"),
        "shijie" to listOf("世界"),
        "difang" to listOf("地方"),
        "dongxi" to listOf("东西"),
        "shiqing" to listOf("事情"),
        "beijing" to listOf("北京"),
        "shanghai" to listOf("上海"),
        "shenzhen" to listOf("深圳"),
        "guangzhou" to listOf("广州"),
        "hangzhou" to listOf("杭州"),
        "chengdu" to listOf("成都"),
        "kankan" to listOf("看看"),
        "shishi" to listOf("试试"),
        "bangwo" to listOf("帮我"),
        "qingbang" to listOf("请帮"),
        "qingwen" to listOf("请问"),
        "xiexieni" to listOf("谢谢你"),
        "zaijian" to listOf("再见"),
        "wanshang" to listOf("晚上"),
        "zaoshang" to listOf("早上"),
        "zhongwu" to listOf("中午"),
        "xiawu" to listOf("下午"),
        "queding" to listOf("确定"),
        "quxiao" to listOf("取消"),
        "queren" to listOf("确认"),
        "wancheng" to listOf("完成"),
        "kaishi" to listOf("开始"),
        "jieshu" to listOf("结束"),
        "jixu" to listOf("继续"),
        "zanting" to listOf("暂停"),
        "tingzhi" to listOf("停止"),
        "yunxing" to listOf("运行"),
        "qidong" to listOf("启动"),
        "guanbi" to listOf("关闭"),
        "dakai" to listOf("打开"),
        "fanhui" to listOf("返回"),
        "tuichu" to listOf("退出"),
        "shuaxin" to listOf("刷新"),
        "chongshi" to listOf("重试"),
        "yuancheng" to listOf("远程"),
        "zhuomian" to listOf("桌面"),
        "yuanchengzhuomian" to listOf("远程桌面"),
        "zhongduan" to listOf("终端"),
        "wenjian" to listOf("文件"),
        "wenjianjia" to listOf("文件夹"),
        "gongzuoqu" to listOf("工作区"),
        "diannao" to listOf("电脑"),
        "shouji" to listOf("手机"),
        "pingban" to listOf("平板"),
        "jianpan" to listOf("键盘"),
        "shurufa" to listOf("输入法"),
        "qiehuan" to listOf("切换"),
        "qiehuanshurufa" to listOf("切换输入法"),
        "zhongwen" to listOf("中文"),
        "yingwen" to listOf("英文"),
        "zhongying" to listOf("中英"),
        "pinyin" to listOf("拼音"),
        "riyu" to listOf("日语"),
        "hanyu" to listOf("韩语"),
        "huamian" to listOf("画面"),
        "qingxidu" to listOf("清晰度"),
        "chaoqing" to listOf("超清"),
        "gaoqing" to listOf("高清"),
        "biaoqing" to listOf("标清"),
        "liuchang" to listOf("流畅"),
        "zidong" to listOf("自动"),
        "shoudong" to listOf("手动"),
        "lianjie" to listOf("连接"),
        "duankai" to listOf("断开"),
        "chonglian" to listOf("重连"),
        "wangluo" to listOf("网络"),
        "yanchi" to listOf("延迟"),
        "tongbu" to listOf("同步"),
        "yuntongbu" to listOf("云同步"),
        "mima" to listOf("密码"),
        "miyao" to listOf("密钥"),
        "peidui" to listOf("配对"),
        "peiduima" to listOf("配对码"),
        "erweima" to listOf("二维码"),
        "saoma" to listOf("扫码"),
        "shebei" to listOf("设备"),
        "zhuji" to listOf("主机"),
        "huabu" to listOf("画布"),
        "chuangkou" to listOf("窗口"),
        "biaoqian" to listOf("标签"),
        "biaoqianlan" to listOf("标签栏"),
        "hengping" to listOf("横屏"),
        "shuping" to listOf("竖屏"),
        "quanping" to listOf("全屏"),
        "zuidahua" to listOf("最大化"),
        "huanyuan" to listOf("还原"),
        "suofang" to listOf("缩放"),
        "gundong" to listOf("滚动"),
        "huadong" to listOf("滑动"),
        "dianji" to listOf("点击"),
        "danji" to listOf("单击"),
        "shuangji" to listOf("双击"),
        "changban" to listOf("长按"),
        "changan" to listOf("长按"),
        "zuojian" to listOf("左键"),
        "youjian" to listOf("右键"),
        "shubiao" to listOf("鼠标"),
        "zhichu" to listOf("直触"),
        "chukong" to listOf("触控"),
        "chukongban" to listOf("触控板"),
        "fuzhi" to listOf("复制"),
        "zhantie" to listOf("粘贴"),
        "quanxuan" to listOf("全选"),
        "jianqie" to listOf("剪切"),
        "chexiao" to listOf("撤销"),
        "baocun" to listOf("保存"),
        "shanchu" to listOf("删除"),
        "qingkong" to listOf("清空"),
        "qingchu" to listOf("清除"),
        "xinjian" to listOf("新建"),
        "chongmingming" to listOf("重命名"),
        "sousuo" to listOf("搜索"),
        "chazhao" to listOf("查找"),
        "tihuan" to listOf("替换"),
        "bianji" to listOf("编辑"),
        "fenxiang" to listOf("分享"),
        "xiazai" to listOf("下载"),
        "shangchuan" to listOf("上传"),
        "anzhuang" to listOf("安装"),
        "gengxin" to listOf("更新"),
        "shengji" to listOf("升级"),
        "banben" to listOf("版本"),
        "fabu" to listOf("发布"),
        "shezhi" to listOf("设置"),
        "zhuti" to listOf("主题"),
        "ziti" to listOf("字体"),
        "yanse" to listOf("颜色"),
        "baise" to listOf("白色"),
        "heise" to listOf("黑色"),
        "liangse" to listOf("亮色"),
        "anse" to listOf("暗色"),
        "quanxian" to listOf("权限"),
        "yinsi" to listOf("隐私"),
        "anquan" to listOf("安全"),
        "xitong" to listOf("系统"),
        "houtai" to listOf("后台"),
        "suoping" to listOf("锁屏"),
        "xiumian" to listOf("休眠"),
        "daiji" to listOf("待机"),
        "xiping" to listOf("熄屏"),
        "huanxing" to listOf("唤醒"),
        "yongjiu" to listOf("永久"),
        "baochi" to listOf("保持"),
        "huihua" to listOf("会话"),
        "jilu" to listOf("记录"),
        "lishi" to listOf("历史"),
        "xianshi" to listOf("显示"),
        "yincang" to listOf("隐藏"),
        "tanchu" to listOf("弹出"),
        "shurukuang" to listOf("输入框"),
        "guangbiao" to listOf("光标"),
        "fangxiangjian" to listOf("方向键"),
        "kongge" to listOf("空格"),
        "huiche" to listOf("回车"),
        "xiangmu" to listOf("项目"),
        "daima" to listOf("代码"),
        "wenti" to listOf("问题"),
        "xiufu" to listOf("修复"),
        "youhua" to listOf("优化"),
        "kaifa" to listOf("开发"),
        "sheji" to listOf("设计"),
        "shixian" to listOf("实现"),
        "ceshi" to listOf("测试"),
        "yanzheng" to listOf("验证"),
        "bianyi" to listOf("编译"),
        "goujian" to listOf("构建"),
        "bushu" to listOf("部署"),
        "tijiao" to listOf("提交"),
        "fenzhi" to listOf("分支"),
        "hebing" to listOf("合并"),
        "rizhi" to listOf("日志"),
        "cuowu" to listOf("错误"),
        "baocuo" to listOf("报错"),
        "yichang" to listOf("异常"),
        "paicha" to listOf("排查"),
        "jiejue" to listOf("解决"),
        "chuli" to listOf("处理"),
        "fenxi" to listOf("分析"),
        "jiemian" to listOf("界面"),
        "fengge" to listOf("风格"),
        "anniu" to listOf("按钮"),
        "tanchuang" to listOf("弹窗"),
        "buju" to listOf("布局"),
        "yangshi" to listOf("样式"),
        "shitu" to listOf("视图"),
        "zujian" to listOf("组件"),
        "fuwu" to listOf("服务"),
        "fuwuqi" to listOf("服务器"),
        "kehuduan" to listOf("客户端"),
        "shujuku" to listOf("数据库"),
        "jiekou" to listOf("接口"),
        "hanshu" to listOf("函数"),
        "bianliang" to listOf("变量"),
        "leixing" to listOf("类型"),
        "canshu" to listOf("参数"),
        "fanhuizhi" to listOf("返回值"),
        "peizhi" to listOf("配置"),
        "huanjing" to listOf("环境"),
        "mulu" to listOf("目录"),
        "lujing" to listOf("路径"),
        "mingling" to listOf("命令"),
        "minglinghang" to listOf("命令行"),
        "jiaoben" to listOf("脚本"),
        "jincheng" to listOf("进程"),
        "xiancheng" to listOf("线程"),
        "neicun" to listOf("内存"),
        "xingneng" to listOf("性能"),
        "wending" to listOf("稳定"),
        "zhengchang" to listOf("正常"),
        "shibai" to listOf("失败"),
        "chenggong" to listOf("成功"),
        "jietu" to listOf("截图"),
        "xiaoguo" to listOf("效果"),
        "tiyan" to listOf("体验"),
        "guangan" to listOf("观感"),
        "shougan" to listOf("手感"),
        "sudu" to listOf("速度"),
        "dengdai" to listOf("等待"),
        "luoji" to listOf("逻辑"),
        "gongneng" to listOf("功能"),
        "xuqiu" to listOf("需求"),
        "fangan" to listOf("方案"),
        "jihua" to listOf("计划"),
        "jieduan" to listOf("阶段"),
        "renwu" to listOf("任务"),
        "jindu" to listOf("进度"),
        "zhichi" to listOf("支持"),
        "jianrong" to listOf("兼容"),
        "shengcheng" to listOf("生成"),
        "huoqu" to listOf("获取"),
        "fasong" to listOf("发送"),
        "jieshou" to listOf("接收"),
        "jiami" to listOf("加密"),
        "jiemi" to listOf("解密"),
        "wangzhan" to listOf("网站"),
        "wangye" to listOf("网页"),
        "liulan" to listOf("浏览"),
        "liulanqi" to listOf("浏览器"),
        "wendang" to listOf("文档"),
        "biji" to listOf("笔记"),
        "beiwang" to listOf("备忘"),
        "mokuai" to listOf("模块"),
        "shuju" to listOf("数据"),
        "neirong" to listOf("内容"),
        "biaoti" to listOf("标题"),
        "tishi" to listOf("提示"),
        "jinggao" to listOf("警告"),
        "zhuangtai" to listOf("状态"),
        "liebiao" to listOf("列表"),
        "kapian" to listOf("卡片"),
        "caidan" to listOf("菜单"),
        "gongjulan" to listOf("工具栏"),
        "daohang" to listOf("导航"),
        "shouye" to listOf("首页"),
    )

    val japanesePhrases: Map<String, List<String>> = mapOf(
        "konnichiwa" to listOf("こんにちは", "こんにちわ"),
        "konnichiha" to listOf("こんにちは"),
        "konbanwa" to listOf("こんばんは"),
        "ohayou" to listOf("おはよう", "おはようございます"),
        "arigatou" to listOf("ありがとう", "ありがとうございます"),
        "sumimasen" to listOf("すみません"),
        "onegai" to listOf("お願い", "おねがい"),
        "onegaishimasu" to listOf("お願いします", "おねがいします"),
        "sayounara" to listOf("さようなら"),
        "oyasumi" to listOf("おやすみ"),
        "hai" to listOf("はい"),
        "iie" to listOf("いいえ"),
        "nihongo" to listOf("日本語", "にほんご"),
        "tokyo" to listOf("東京", "とうきょう"),
    )

    val romajiTable: Map<String, String> = mapOf(
        "a" to "あ",
        "i" to "い",
        "u" to "う",
        "e" to "え",
        "o" to "お",
        "ka" to "か",
        "ki" to "き",
        "ku" to "く",
        "ke" to "け",
        "ko" to "こ",
        "sa" to "さ",
        "si" to "し",
        "shi" to "し",
        "su" to "す",
        "se" to "せ",
        "so" to "そ",
        "ta" to "た",
        "ti" to "ち",
        "chi" to "ち",
        "tu" to "つ",
        "tsu" to "つ",
        "te" to "て",
        "to" to "と",
        "na" to "な",
        "ni" to "に",
        "nu" to "ぬ",
        "ne" to "ね",
        "no" to "の",
        "ha" to "は",
        "hi" to "ひ",
        "hu" to "ふ",
        "fu" to "ふ",
        "he" to "へ",
        "ho" to "ほ",
        "ma" to "ま",
        "mi" to "み",
        "mu" to "む",
        "me" to "め",
        "mo" to "も",
        "ya" to "や",
        "yu" to "ゆ",
        "yo" to "よ",
        "ra" to "ら",
        "ri" to "り",
        "ru" to "る",
        "re" to "れ",
        "ro" to "ろ",
        "wa" to "わ",
        "wo" to "を",
        "ga" to "が",
        "gi" to "ぎ",
        "gu" to "ぐ",
        "ge" to "げ",
        "go" to "ご",
        "za" to "ざ",
        "zi" to "じ",
        "ji" to "じ",
        "zu" to "ず",
        "ze" to "ぜ",
        "zo" to "ぞ",
        "da" to "だ",
        "di" to "ぢ",
        "du" to "づ",
        "de" to "で",
        "do" to "ど",
        "ba" to "ば",
        "bi" to "び",
        "bu" to "ぶ",
        "be" to "べ",
        "bo" to "ぼ",
        "pa" to "ぱ",
        "pi" to "ぴ",
        "pu" to "ぷ",
        "pe" to "ぺ",
        "po" to "ぽ",
        "kya" to "きゃ",
        "kyu" to "きゅ",
        "kyo" to "きょ",
        "sha" to "しゃ",
        "shu" to "しゅ",
        "sho" to "しょ",
        "sya" to "しゃ",
        "syu" to "しゅ",
        "syo" to "しょ",
        "cha" to "ちゃ",
        "chu" to "ちゅ",
        "cho" to "ちょ",
        "tya" to "ちゃ",
        "tyu" to "ちゅ",
        "tyo" to "ちょ",
        "nya" to "にゃ",
        "nyu" to "にゅ",
        "nyo" to "にょ",
        "hya" to "ひゃ",
        "hyu" to "ひゅ",
        "hyo" to "ひょ",
        "mya" to "みゃ",
        "myu" to "みゅ",
        "myo" to "みょ",
        "rya" to "りゃ",
        "ryu" to "りゅ",
        "ryo" to "りょ",
        "gya" to "ぎゃ",
        "gyu" to "ぎゅ",
        "gyo" to "ぎょ",
        "ja" to "じゃ",
        "ju" to "じゅ",
        "jo" to "じょ",
        "jya" to "じゃ",
        "jyu" to "じゅ",
        "jyo" to "じょ",
        "bya" to "びゃ",
        "byu" to "びゅ",
        "byo" to "びょ",
        "pya" to "ぴゃ",
        "pyu" to "ぴゅ",
        "pyo" to "ぴょ",
    )
}

object PinyinIme {
    data class Candidate(val text: String, val consumedChars: Int)

    private val syllables get() = PinyinTables.syllables
    private val phrases get() = PinyinTables.phrases

    // Swift: syllables.keys.sorted() (ASCII keys, so code unit order is the same).
    private val sortedSyllableKeys: List<String> by lazy { syllables.keys.sorted() }

    // Swift: phrases sorted by key length, then key.
    private val sortedPhraseKeys: List<Pair<String, List<String>>> by lazy {
        phrases.entries.map { it.key to it.value }
            .sortedWith(compareBy<Pair<String, List<String>>> { it.first.length }.thenBy { it.first })
    }

    // Swift builds this by iterating the phrases Dictionary (undefined order); here the order is sortedPhraseKeys, so it is deterministic.
    private val abbreviations: Map<String, List<String>> by lazy {
        val map = HashMap<String, MutableList<String>>()
        for ((pinyin, words) in sortedPhraseKeys) {
            val segs = segment(pinyin)
            if (segs.size < 2 || segs.size > 6) continue
            val abbr = segs.mapNotNull { it.firstOrNull() }.joinToString("")
            if (abbr.length < 2) continue
            val bucket = map.getOrPut(abbr) { mutableListOf() }
            for (w in words.take(2)) {
                if (!bucket.contains(w) && bucket.size < 8) bucket.add(w)
            }
        }
        map
    }

    // MARK: Public API

    /** Composing buffer with apostrophes between syllables (nihao -> ni'hao). */
    fun formattedPreedit(raw: String): String {
        val lower = raw.lowercase().filter { it.code < 128 }
        if (lower.isEmpty()) return ""
        return segment(lower).joinToString("'")
    }

    /** Ranked Chinese candidates for a Latin pinyin string. */
    fun candidates(raw: String, limit: Int = 36): List<Candidate> {
        val input = raw.lowercase().filter { it in 'a'..'z' }
        if (input.isEmpty()) return emptyList()

        val results = ArrayList<Candidate>()
        val seen = HashSet<String>()
        fun add(text: String, consumed: Int) {
            if (text.isEmpty() || consumed <= 0 || !seen.add(text)) return
            results.add(Candidate(text, minOf(consumed, input.length)))
        }

        // 1. Exact full-buffer phrase matches.
        phrases[input]?.forEach { add(it, input.length) }

        // 2. Exact single-syllable character matches.
        syllables[input]?.forEach { add(it.toString(), input.length) }

        // 3. Initial-letter abbreviations ("nh" -> 你好).
        if (input.length in 2..6) {
            abbreviations[input]?.forEach { add(it, input.length) }
        }

        // 4. Multi-syllable segmentation, greedy synthesis and leading phrases.
        val segs = segment(input)
        if (segs.size >= 2) {
            val synth = synthesize(segs)
            if (synth.isNotEmpty()) add(synth, input.length)
            var prefixLen = input.length
            var endIdx = segs.size - 1
            while (endIdx >= 2) {
                prefixLen -= segs[endIdx].length
                val joined = segs.subList(0, endIdx).joinToString("")
                phrases[joined]?.let { ps -> for (p in ps.take(4)) add(p, prefixLen) }
                endIdx--
            }
        }

        // 5. Prefix-matching phrases while the user is mid-typing.
        if (results.size < limit) {
            outer@ for ((key, vals) in sortedPhraseKeys) {
                if (!(key.startsWith(input) && key.length > input.length)) continue
                for (p in vals.take(2)) {
                    add(p, input.length)
                    if (results.size >= limit) break
                }
                if (results.size >= limit) break@outer
            }
        }

        // 6. Leading single-syllable candidates.
        val first = segs.firstOrNull()
        if (first != null) {
            val chars = syllables[first]
            if (chars != null) {
                for (ch in chars) {
                    add(ch.toString(), first.length)
                    if (results.size >= limit) break
                }
            } else {
                // Partial syllable like "zh" or "n": top characters from matching syllables.
                outer@ for (key in sortedSyllableKeys) {
                    if (!key.startsWith(first)) continue
                    syllables[key]?.let { cs ->
                        for (ch in cs.take(3)) {
                            add(ch.toString(), first.length)
                            if (results.size >= limit) break
                        }
                    }
                    if (results.size >= limit) break@outer
                }
            }
        }

        return results.take(limit)
    }

    /** ASCII punctuation to full-width Chinese punctuation. */
    fun chinesePunctuation(ascii: String): String = when (ascii) {
        "," -> "，"
        "." -> "。"
        "?" -> "？"
        "!" -> "！"
        ":" -> "："
        ";" -> "；"
        "(" -> "（"
        ")" -> "）"
        else -> ascii
    }

    /** Greedy longest-prefix segmentation of a pinyin string into syllables. */
    fun segment(input: String): List<String> {
        val chars = input
        val out = ArrayList<String>()
        var i = 0
        while (i < chars.length) {
            var matchedLen = 0
            val maxLen = minOf(6, chars.length - i)
            var len = maxLen
            while (len >= 1) {
                val slice = chars.substring(i, i + len)
                if (syllables.containsKey(slice)) {
                    // Avoid the greedy trap "fangan" -> "fan"+"gan" vs "fang"+"an".
                    if (len > 1 && i + len < chars.length) {
                        val nextCh = chars[i + len]
                        val isVowel = nextCh == 'a' || nextCh == 'e' || nextCh == 'o'
                        val shorter = chars.substring(i, i + len - 1)
                        val carry = chars.substring(i + len - 1, minOf(i + len + 1, chars.length - 1) + 1)
                        if (isVowel && (chars[i + len - 1] == 'n' || chars[i + len - 1] == 'g') &&
                            syllables.containsKey(shorter) &&
                            syllables.containsKey(chars.substring(i + len - 1, i + len + 1)) &&
                            !phrases.containsKey(slice + chars.substring(i + len)) &&
                            carry.length >= 2
                        ) {
                            if (chars[i + len - 1] == 'n') {
                                matchedLen = len - 1
                                break
                            }
                        }
                    }
                    matchedLen = len
                    break
                }
                len--
            }
            if (matchedLen > 0) {
                out.add(chars.substring(i, i + matchedLen))
                i += matchedLen
            } else {
                // Keep a trailing incomplete initial (zh, sh, ch or one consonant).
                val rem = chars.substring(i)
                if (rem.startsWith("zh") || rem.startsWith("sh") || rem.startsWith("ch")) {
                    out.add(chars.substring(i, i + 2))
                    i += 2
                } else {
                    out.add(chars.substring(i, i + 1))
                    i += 1
                }
            }
        }
        return out
    }

    private fun synthesize(segs: List<String>): String {
        val out = StringBuilder()
        var i = 0
        while (i < segs.size) {
            var matched = false
            val maxSpan = minOf(4, segs.size - i)
            if (maxSpan >= 2) {
                var span = maxSpan
                while (span >= 2) {
                    val key = segs.subList(i, i + span).joinToString("")
                    val first = phrases[key]?.firstOrNull()
                    if (first != null) {
                        out.append(first)
                        i += span
                        matched = true
                        break
                    }
                    span--
                }
            }
            if (!matched) {
                val direct = syllables[segs[i]]?.firstOrNull()
                if (direct != null) {
                    out.append(direct)
                } else {
                    val matchKey = sortedSyllableKeys.firstOrNull { it.startsWith(segs[i]) }
                    val ch = matchKey?.let { syllables[it]?.firstOrNull() } ?: return ""
                    out.append(ch)
                }
                i += 1
            }
        }
        return out.toString()
    }

    // MARK: Japanese Romaji -> Hiragana / Katakana

    fun japaneseCandidates(raw: String): List<Candidate> {
        val input = raw.lowercase().filter { it in 'a'..'z' }
        if (input.isEmpty()) return emptyList()
        val list = ArrayList<Candidate>()
        val seen = HashSet<String>()
        fun add(text: String) {
            if (text.isEmpty() || !seen.add(text)) return
            list.add(Candidate(text, input.length))
        }
        PinyinTables.japanesePhrases[input]?.forEach { add(it) }
        val hira = romajiToHiragana(input)
        add(hira)
        add(hiraganaToKatakana(hira))
        return list
    }

    private fun romajiToHiragana(input: String): String {
        val chars = input
        val out = StringBuilder()
        var i = 0
        while (i < chars.length) {
            // Double consonant -> っ (except nn -> ん)
            if (i + 1 < chars.length && chars[i] == chars[i + 1] && chars[i] != 'n' && chars[i] !in "aeiou") {
                out.append("っ")
                i += 1
                continue
            }
            // nn: before a vowel or y consume one 'n' so the next n+vowel forms な行; otherwise consume both.
            if (i + 1 < chars.length && chars[i] == 'n' && chars[i + 1] == 'n') {
                out.append("ん")
                if (i + 2 < chars.length && chars[i + 2] in "aeiouy") i += 1 else i += 2
                continue
            }
            // 3-char match (sha, chi, tsu, kya, ...)
            if (i + 3 <= chars.length) {
                val kana = PinyinTables.romajiTable[chars.substring(i, i + 3)]
                if (kana != null) { out.append(kana); i += 3; continue }
            }
            // 2-char match (ka, ki, ...)
            if (i + 2 <= chars.length) {
                val kana = PinyinTables.romajiTable[chars.substring(i, i + 2)]
                if (kana != null) { out.append(kana); i += 2; continue }
            }
            // 1-char vowel
            val kana1 = PinyinTables.romajiTable[chars.substring(i, i + 1)]
            if (kana1 != null) {
                out.append(kana1)
                i += 1
                continue
            }
            // Standalone n before a consonant
            if (chars[i] == 'n' && i + 1 < chars.length && chars[i + 1] !in "aeiouy") {
                out.append("ん")
                i += 1
                continue
            }
            // Trailing incomplete consonant stays as romaji while composing
            out.append(chars[i])
            i += 1
        }
        return out.toString()
    }

    private fun hiraganaToKatakana(text: String): String {
        val sb = StringBuilder()
        text.forEach { c -> sb.append(if (c.code in 0x3041..0x3096) (c.code + 0x60).toChar() else c) }
        return sb.toString()
    }
}
