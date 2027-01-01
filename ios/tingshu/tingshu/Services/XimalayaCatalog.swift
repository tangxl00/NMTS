import Foundation

/// 喜马拉雅官方分类目录（与 /revision/category/allCategoryInfo 对齐）。
struct XimalayaSubCategory: Sendable, Hashable {
    let value: String
    let name: String
}

struct XimalayaCategory: Sendable, Hashable, Identifiable {
    let id: Int
    let name: String
    let icon: String
    let subs: [XimalayaSubCategory]
}

struct XimalayaCategoryGroup: Sendable, Identifiable {
    let id: String
    let name: String
    let categories: [XimalayaCategory]
}

struct XimalayaRankBoard: Sendable, Identifiable {
    let title: String
    let subtitle: String
    let albums: [Album]
    var id: String { title }
}

enum XimalayaCatalog {
    /// 发现页固定按用户选择的顺序显示，完整目录用于兼容与后续恢复。
    static var discoveryCategories: [XimalayaCategory] {
        [3, 12, 6, 9, 15].compactMap { find($0) }
    }
    // Confirmed empty in two successful metadata runs; retain definitions for restoration.
    // GitHub Actions 53090506256 / 53091208663. Request errors never hide categories.
    static let hiddenEmptyCategoryIds: Set<Int> = [
        48, 10, 23, 39, 18, 92, 1, 24, 16, 22, 7, 31, 44, 50, 17, 42, 21, 84,
    ]
    static let groups: [XimalayaCategoryGroup] = allGroups.compactMap { group in
        let categories = group.categories.filter { !hiddenEmptyCategoryIds.contains($0.id) }
        return categories.isEmpty ? nil : XimalayaCategoryGroup(id: group.id, name: group.name, categories: categories)
    }
    static let allGroups: [XimalayaCategoryGroup] = [
        XimalayaCategoryGroup(id: "有声小说", name: "有声小说", categories: [
            XimalayaCategory(id: 3, name: "有声书", icon: "📖", subs: [XimalayaSubCategory(value: "文学", name: "文学"), XimalayaSubCategory(value: "生活", name: "生活"), XimalayaSubCategory(value: "教材", name: "教材"), XimalayaSubCategory(value: "经典", name: "经典"), XimalayaSubCategory(value: "童书", name: "童书"), XimalayaSubCategory(value: "励志", name: "成长"), XimalayaSubCategory(value: "社科", name: "社科"), XimalayaSubCategory(value: "商业", name: "商业")]),
        ]),
        XimalayaCategoryGroup(id: "娱乐", name: "娱乐", categories: [
            XimalayaCategory(id: 2, name: "音乐", icon: "🎵", subs: [XimalayaSubCategory(value: "流行", name: "流行"), XimalayaSubCategory(value: "摇滚", name: "摇滚"), XimalayaSubCategory(value: "民谣", name: "民谣"), XimalayaSubCategory(value: "轻音乐", name: "轻音乐"), XimalayaSubCategory(value: "古风", name: "古风"), XimalayaSubCategory(value: "爵士", name: "爵士"), XimalayaSubCategory(value: "蓝调", name: "蓝调"), XimalayaSubCategory(value: "乡村", name: "乡村")]),
            XimalayaCategory(id: 12, name: "相声评书", icon: "🎭", subs: [XimalayaSubCategory(value: "相声", name: "相声"), XimalayaSubCategory(value: "评书", name: "评书"), XimalayaSubCategory(value: "小品", name: "小品"), XimalayaSubCategory(value: "鼓曲", name: "鼓曲"), XimalayaSubCategory(value: "郭德纲", name: "郭德纲"), XimalayaSubCategory(value: "单田芳", name: "单田芳"), XimalayaSubCategory(value: "德云社", name: "德云社"), XimalayaSubCategory(value: "青曲社", name: "青曲社")]),
            XimalayaCategory(id: 48, name: "段子", icon: "😄", subs: [XimalayaSubCategory(value: "脱口秀", name: "脱口秀"), XimalayaSubCategory(value: "下班解乏", name: "下班解乏"), XimalayaSubCategory(value: "说奇葩事", name: "说奇葩事"), XimalayaSubCategory(value: "无聊必听", name: "无聊必听"), XimalayaSubCategory(value: "段子", name: "段子"), XimalayaSubCategory(value: "笑话", name: "笑话"), XimalayaSubCategory(value: "搞笑方言", name: "搞笑方言")]),
            XimalayaCategory(id: 10, name: "情感生活", icon: "💗", subs: [XimalayaSubCategory(value: "情感", name: "情感"), XimalayaSubCategory(value: "故事", name: "故事"), XimalayaSubCategory(value: "美文", name: "美文"), XimalayaSubCategory(value: "女性", name: "女性"), XimalayaSubCategory(value: "夜话", name: "夜话"), XimalayaSubCategory(value: "心理", name: "心理"), XimalayaSubCategory(value: "婚姻", name: "婚姻"), XimalayaSubCategory(value: "星座", name: "星座")]),
            XimalayaCategory(id: 4, name: "娱乐", icon: "🎪", subs: [XimalayaSubCategory(value: "搞笑", name: "搞笑"), XimalayaSubCategory(value: "吐槽", name: "吐槽"), XimalayaSubCategory(value: "内涵", name: "内涵"), XimalayaSubCategory(value: "恶搞", name: "恶搞"), XimalayaSubCategory(value: "热辣", name: "热辣"), XimalayaSubCategory(value: "灵异", name: "灵异"), XimalayaSubCategory(value: "涨姿势", name: "涨姿势"), XimalayaSubCategory(value: "真性情", name: "真性情")]),
            XimalayaCategory(id: 23, name: "影视", icon: "🎬", subs: [XimalayaSubCategory(value: "原声", name: "原声"), XimalayaSubCategory(value: "评论", name: "评论"), XimalayaSubCategory(value: "观影指南", name: "观影指南"), XimalayaSubCategory(value: "配音", name: "配音"), XimalayaSubCategory(value: "音乐", name: "音乐"), XimalayaSubCategory(value: "明星", name: "明星"), XimalayaSubCategory(value: "必听影单", name: "必听影单"), XimalayaSubCategory(value: "细说好剧", name: "细说好剧")]),
        ]),
        XimalayaCategoryGroup(id: "知识", name: "知识", categories: [
            XimalayaCategory(id: 6, name: "儿童", icon: "🧸", subs: [XimalayaSubCategory(value: "儿童文学", name: "儿童文学"), XimalayaSubCategory(value: "科普百科", name: "科普百科"), XimalayaSubCategory(value: "少儿音乐", name: "少儿音乐"), XimalayaSubCategory(value: "少儿影视", name: "少儿影视"), XimalayaSubCategory(value: "学前英语", name: "少儿英语"), XimalayaSubCategory(value: "学科教育", name: "学科教育"), XimalayaSubCategory(value: "少儿国学", name: "少儿国学"), XimalayaSubCategory(value: "儿童教育", name: "儿童教育")]),
            XimalayaCategory(id: 9, name: "历史", icon: "📜", subs: [XimalayaSubCategory(value: "正史", name: "正史"), XimalayaSubCategory(value: "野史", name: "野史"), XimalayaSubCategory(value: "军事", name: "军事"), XimalayaSubCategory(value: "战争", name: "战争"), XimalayaSubCategory(value: "名人", name: "名人"), XimalayaSubCategory(value: "纪实", name: "纪实"), XimalayaSubCategory(value: "传记", name: "传记"), XimalayaSubCategory(value: "故事", name: "故事")]),
            XimalayaCategory(id: 8, name: "商业财经", icon: "💼", subs: [XimalayaSubCategory(value: "商界", name: "商界"), XimalayaSubCategory(value: "理财", name: "理财"), XimalayaSubCategory(value: "股票", name: "股票"), XimalayaSubCategory(value: "投资", name: "投资"), XimalayaSubCategory(value: "创业", name: "创业"), XimalayaSubCategory(value: "消费", name: "消费"), XimalayaSubCategory(value: "经管", name: "经管"), XimalayaSubCategory(value: "基金", name: "基金")]),
            XimalayaCategory(id: 39, name: "人文", icon: "🏛️", subs: [XimalayaSubCategory(value: "国学", name: "国学"), XimalayaSubCategory(value: "文学", name: "文学"), XimalayaSubCategory(value: "名著", name: "名著"), XimalayaSubCategory(value: "纪实", name: "纪实"), XimalayaSubCategory(value: "诗歌", name: "诗歌"), XimalayaSubCategory(value: "艺术", name: "艺术"), XimalayaSubCategory(value: "哲学", name: "哲学"), XimalayaSubCategory(value: "心灵", name: "心灵")]),
            XimalayaCategory(id: 13, name: "个人成长", icon: "🌱", subs: [XimalayaSubCategory(value: "创业", name: "创业"), XimalayaSubCategory(value: "法律", name: "法律"), XimalayaSubCategory(value: "管理", name: "管理"), XimalayaSubCategory(value: "营销", name: "营销"), XimalayaSubCategory(value: "求职", name: "求职"), XimalayaSubCategory(value: "沟通表达", name: "沟通表达"), XimalayaSubCategory(value: "职场", name: "职场"), XimalayaSubCategory(value: "心理", name: "心理")]),
            XimalayaCategory(id: 18, name: "IT科技", icon: "💻", subs: [XimalayaSubCategory(value: "互联网", name: "互联网"), XimalayaSubCategory(value: "科技", name: "科技"), XimalayaSubCategory(value: "探秘", name: "科学探秘"), XimalayaSubCategory(value: "极客", name: "极客"), XimalayaSubCategory(value: "区块链", name: "区块链"), XimalayaSubCategory(value: "科幻", name: "科幻"), XimalayaSubCategory(value: "评测", name: "评测"), XimalayaSubCategory(value: "5G", name: "5G")]),
            XimalayaCategory(id: 5, name: "外语", icon: "🌍", subs: [XimalayaSubCategory(value: "英语", name: "英语"), XimalayaSubCategory(value: "日语", name: "日语"), XimalayaSubCategory(value: "韩语", name: "韩语"), XimalayaSubCategory(value: "法语", name: "法语"), XimalayaSubCategory(value: "泰语", name: "泰语"), XimalayaSubCategory(value: "德语", name: "德语"), XimalayaSubCategory(value: "俄语", name: "俄语"), XimalayaSubCategory(value: "西班牙语", name: "西班牙语")]),
            XimalayaCategory(id: 92, name: "少儿素养", icon: "🎒", subs: [XimalayaSubCategory(value: "语文", name: "语文"), XimalayaSubCategory(value: "数学", name: "数学"), XimalayaSubCategory(value: "英语", name: "英语"), XimalayaSubCategory(value: "自然科普", name: "自然科普"), XimalayaSubCategory(value: "历史", name: "历史"), XimalayaSubCategory(value: "地理", name: "地理"), XimalayaSubCategory(value: "艺术", name: "艺术"), XimalayaSubCategory(value: "科学", name: "科学")]),
        ]),
        XimalayaCategoryGroup(id: "生活", name: "生活", categories: [
            XimalayaCategory(id: 1, name: "头条", icon: "📰", subs: [XimalayaSubCategory(value: "社会", name: "社会"), XimalayaSubCategory(value: "民生", name: "民生"), XimalayaSubCategory(value: "国内", name: "国内"), XimalayaSubCategory(value: "国际", name: "国际"), XimalayaSubCategory(value: "财经", name: "财经"), XimalayaSubCategory(value: "娱乐", name: "娱乐"), XimalayaSubCategory(value: "文化", name: "文化"), XimalayaSubCategory(value: "体育", name: "体育")]),
            XimalayaCategory(id: 24, name: "二次元", icon: "✨", subs: [XimalayaSubCategory(value: "古风", name: "古风"), XimalayaSubCategory(value: "有声漫画", name: "有声漫画"), XimalayaSubCategory(value: "广播剧", name: "广播剧"), XimalayaSubCategory(value: "ACG音乐", name: "ACG音乐"), XimalayaSubCategory(value: "动漫", name: "动漫"), XimalayaSubCategory(value: "同人文", name: "同人文"), XimalayaSubCategory(value: "游戏", name: "游戏"), XimalayaSubCategory(value: "声优", name: "声优")]),
            XimalayaCategory(id: 16, name: "戏曲", icon: "🎎", subs: [XimalayaSubCategory(value: "京剧", name: "京剧"), XimalayaSubCategory(value: "黄梅戏", name: "黄梅戏"), XimalayaSubCategory(value: "越剧", name: "越剧"), XimalayaSubCategory(value: "昆曲", name: "昆曲"), XimalayaSubCategory(value: "地方戏", name: "地方戏"), XimalayaSubCategory(value: "豫剧", name: "豫剧"), XimalayaSubCategory(value: "秦腔", name: "秦腔"), XimalayaSubCategory(value: "评剧", name: "评剧")]),
            XimalayaCategory(id: 22, name: "旅游", icon: "✈️", subs: [XimalayaSubCategory(value: "故事", name: "故事"), XimalayaSubCategory(value: "攻略", name: "攻略"), XimalayaSubCategory(value: "情感", name: "情感"), XimalayaSubCategory(value: "历史", name: "历史"), XimalayaSubCategory(value: "文化", name: "文化"), XimalayaSubCategory(value: "地理", name: "地理"), XimalayaSubCategory(value: "户外", name: "户外"), XimalayaSubCategory(value: "音乐", name: "音乐")]),
            XimalayaCategory(id: 7, name: "健康养生", icon: "🌿", subs: [XimalayaSubCategory(value: "中医", name: "中医"), XimalayaSubCategory(value: "催眠", name: "催眠"), XimalayaSubCategory(value: "两性健康", name: "两性健康"), XimalayaSubCategory(value: "健康常识", name: "健康常识"), XimalayaSubCategory(value: "营养", name: "营养"), XimalayaSubCategory(value: "疾病预防", name: "疾病预防"), XimalayaSubCategory(value: "心理", name: "心理"), XimalayaSubCategory(value: "艾灸", name: "艾灸")]),
            XimalayaCategory(id: 31, name: "时尚生活", icon: "👗", subs: [XimalayaSubCategory(value: "美食", name: "美食"), XimalayaSubCategory(value: "生活家", name: "生活家"), XimalayaSubCategory(value: "家居", name: "家居"), XimalayaSubCategory(value: "美容", name: "美容"), XimalayaSubCategory(value: "减肥塑形", name: "减肥塑形"), XimalayaSubCategory(value: "达人", name: "达人"), XimalayaSubCategory(value: "运动", name: "运动"), XimalayaSubCategory(value: "时尚", name: "时尚")]),
        ]),
        XimalayaCategoryGroup(id: "特色", name: "特色", categories: [
            XimalayaCategory(id: 15, name: "广播剧", icon: "🎧", subs: [XimalayaSubCategory(value: "架空", name: "架空"), XimalayaSubCategory(value: "都市", name: "都市"), XimalayaSubCategory(value: "校园", name: "校园"), XimalayaSubCategory(value: "武侠", name: "武侠"), XimalayaSubCategory(value: "仙侠", name: "仙侠"), XimalayaSubCategory(value: "奇幻", name: "奇幻"), XimalayaSubCategory(value: "玄幻", name: "玄幻"), XimalayaSubCategory(value: "科幻", name: "科幻")]),
            XimalayaCategory(id: 44, name: "粤语", icon: "🗣️", subs: [XimalayaSubCategory(value: "爆笑粤语", name: "爆笑粤语"), XimalayaSubCategory(value: "亲子故事", name: "亲子故事"), XimalayaSubCategory(value: "新生活", name: "新生活"), XimalayaSubCategory(value: "都市情感", name: "都市情感"), XimalayaSubCategory(value: "粤文化", name: "粤文化"), XimalayaSubCategory(value: "粤语评书", name: "粤语评书"), XimalayaSubCategory(value: "粤语金曲", name: "粤语金曲")]),
            XimalayaCategory(id: 50, name: "法律课堂", icon: "⚖️", subs: [XimalayaSubCategory(value: "普法", name: "普法"), XimalayaSubCategory(value: "融资投资", name: "融资投资"), XimalayaSubCategory(value: "民法生活", name: "民法生活"), XimalayaSubCategory(value: "法考", name: "法考"), XimalayaSubCategory(value: "公司", name: "公司"), XimalayaSubCategory(value: "诉讼", name: "诉讼"), XimalayaSubCategory(value: "付费精品", name: "付费精品")]),
            XimalayaCategory(id: 17, name: "教育培训", icon: "🎓", subs: [XimalayaSubCategory(value: "考研", name: "考研"), XimalayaSubCategory(value: "公考", name: "公考"), XimalayaSubCategory(value: "公开课", name: "公开课"), XimalayaSubCategory(value: "主播培训", name: "主播培训"), XimalayaSubCategory(value: "新媒体", name: "新媒体"), XimalayaSubCategory(value: "电商", name: "电商"), XimalayaSubCategory(value: "留学", name: "留学"), XimalayaSubCategory(value: "教师资格", name: "教师资格")]),
            XimalayaCategory(id: 42, name: "品牌之声", icon: "🏢", subs: [XimalayaSubCategory(value: "大企业", name: "大企业"), XimalayaSubCategory(value: "汽车", name: "汽车"), XimalayaSubCategory(value: "IT企业", name: "IT企业"), XimalayaSubCategory(value: "政务", name: "政务"), XimalayaSubCategory(value: "教育培训", name: "教育培训"), XimalayaSubCategory(value: "文化机构", name: "文化机构"), XimalayaSubCategory(value: "媒体", name: "媒体"), XimalayaSubCategory(value: "金融", name: "金融")]),
            XimalayaCategory(id: 21, name: "汽车", icon: "🚗", subs: [XimalayaSubCategory(value: "购车", name: "购车"), XimalayaSubCategory(value: "用车", name: "用车"), XimalayaSubCategory(value: "说车", name: "说车"), XimalayaSubCategory(value: "评测", name: "评测"), XimalayaSubCategory(value: "维修改装", name: "维修改装"), XimalayaSubCategory(value: "车闻趣事", name: "车闻趣事"), XimalayaSubCategory(value: "品牌历史", name: "品牌历史"), XimalayaSubCategory(value: "摩托车", name: "摩托车")]),
            XimalayaCategory(id: 84, name: "闽南语", icon: "🏝️", subs: [XimalayaSubCategory(value: "时尚点", name: "时尚点"), XimalayaSubCategory(value: "养生堂", name: "养生堂"), XimalayaSubCategory(value: "厝边头尾", name: "厝边头尾"), XimalayaSubCategory(value: "听戏台", name: "听戏台"), XimalayaSubCategory(value: "财经之道", name: "财经之道"), XimalayaSubCategory(value: "两岸史话", name: "两岸史话"), XimalayaSubCategory(value: "咱厝的歌", name: "咱厝的歌"), XimalayaSubCategory(value: "文化风情", name: "文化风情")]),
        ]),
    ]

    static func find(_ id: Int) -> XimalayaCategory? {
        for group in allGroups {
            if let cat = group.categories.first(where: { $0.id == id }) { return cat }
        }
        return nil
    }
}
