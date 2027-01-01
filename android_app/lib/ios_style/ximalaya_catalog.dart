import 'models.dart';

/// 喜马拉雅官方分类目录（与 /revision/category/allCategoryInfo 对齐）。
class XimalayaSubCategory {
  final String value;
  final String name;
  const XimalayaSubCategory(this.value, this.name);
}

class XimalayaCategory {
  final int id;
  final String name;
  final String icon;
  final List<XimalayaSubCategory> subs;
  const XimalayaCategory(this.id, this.name, this.icon, this.subs);
}

class XimalayaCategoryGroup {
  final String name;
  final List<XimalayaCategory> categories;
  const XimalayaCategoryGroup(this.name, this.categories);
}

class XimalayaRankBoard {
  final String title;
  final String subtitle;
  final List<AppAlbum> albums;
  const XimalayaRankBoard(this.title, this.subtitle, this.albums);
}

class XimalayaCatalog {
  static final List<XimalayaCategory> discoveryCategories = List.unmodifiable([
    for (final id in [3, 12, 6, 9, 15]) find(id)!,
  ]);
  /// 连续两轮成功返回空列表的入口暂不展示，保留全量定义以便恢复。
  /// GitHub Actions 53090506256 / 53091208663；网络错误不作为空分类依据。
  static const hiddenEmptyCategoryIds = <int>{
    48, 10, 23, 39, 18, 92, 1, 24, 16, 22, 7, 31, 44, 50, 17, 42, 21, 84,
  };

  static final List<XimalayaCategoryGroup> groups = List.unmodifiable([
    for (final group in allGroups)
      if (group.categories.any((category) => !hiddenEmptyCategoryIds.contains(category.id)))
        XimalayaCategoryGroup(group.name, List.unmodifiable([
          for (final category in group.categories)
            if (!hiddenEmptyCategoryIds.contains(category.id)) category,
        ])),
  ]);

  static const List<XimalayaCategoryGroup> allGroups = [
    XimalayaCategoryGroup('有声小说', [
      XimalayaCategory(3, '有声书', '📖', [XimalayaSubCategory('文学', '文学'), XimalayaSubCategory('生活', '生活'), XimalayaSubCategory('教材', '教材'), XimalayaSubCategory('经典', '经典'), XimalayaSubCategory('童书', '童书'), XimalayaSubCategory('励志', '成长'), XimalayaSubCategory('社科', '社科'), XimalayaSubCategory('商业', '商业')]),
    ]),
    XimalayaCategoryGroup('娱乐', [
      XimalayaCategory(2, '音乐', '🎵', [XimalayaSubCategory('流行', '流行'), XimalayaSubCategory('摇滚', '摇滚'), XimalayaSubCategory('民谣', '民谣'), XimalayaSubCategory('轻音乐', '轻音乐'), XimalayaSubCategory('古风', '古风'), XimalayaSubCategory('爵士', '爵士'), XimalayaSubCategory('蓝调', '蓝调'), XimalayaSubCategory('乡村', '乡村')]),
      XimalayaCategory(12, '相声评书', '🎭', [XimalayaSubCategory('相声', '相声'), XimalayaSubCategory('评书', '评书'), XimalayaSubCategory('小品', '小品'), XimalayaSubCategory('鼓曲', '鼓曲'), XimalayaSubCategory('郭德纲', '郭德纲'), XimalayaSubCategory('单田芳', '单田芳'), XimalayaSubCategory('德云社', '德云社'), XimalayaSubCategory('青曲社', '青曲社')]),
      XimalayaCategory(48, '段子', '😄', [XimalayaSubCategory('脱口秀', '脱口秀'), XimalayaSubCategory('下班解乏', '下班解乏'), XimalayaSubCategory('说奇葩事', '说奇葩事'), XimalayaSubCategory('无聊必听', '无聊必听'), XimalayaSubCategory('段子', '段子'), XimalayaSubCategory('笑话', '笑话'), XimalayaSubCategory('搞笑方言', '搞笑方言')]),
      XimalayaCategory(10, '情感生活', '💗', [XimalayaSubCategory('情感', '情感'), XimalayaSubCategory('故事', '故事'), XimalayaSubCategory('美文', '美文'), XimalayaSubCategory('女性', '女性'), XimalayaSubCategory('夜话', '夜话'), XimalayaSubCategory('心理', '心理'), XimalayaSubCategory('婚姻', '婚姻'), XimalayaSubCategory('星座', '星座')]),
      XimalayaCategory(4, '娱乐', '🎪', [XimalayaSubCategory('搞笑', '搞笑'), XimalayaSubCategory('吐槽', '吐槽'), XimalayaSubCategory('内涵', '内涵'), XimalayaSubCategory('恶搞', '恶搞'), XimalayaSubCategory('热辣', '热辣'), XimalayaSubCategory('灵异', '灵异'), XimalayaSubCategory('涨姿势', '涨姿势'), XimalayaSubCategory('真性情', '真性情')]),
      XimalayaCategory(23, '影视', '🎬', [XimalayaSubCategory('原声', '原声'), XimalayaSubCategory('评论', '评论'), XimalayaSubCategory('观影指南', '观影指南'), XimalayaSubCategory('配音', '配音'), XimalayaSubCategory('音乐', '音乐'), XimalayaSubCategory('明星', '明星'), XimalayaSubCategory('必听影单', '必听影单'), XimalayaSubCategory('细说好剧', '细说好剧')]),
    ]),
    XimalayaCategoryGroup('知识', [
      XimalayaCategory(6, '儿童', '🧸', [XimalayaSubCategory('儿童文学', '儿童文学'), XimalayaSubCategory('科普百科', '科普百科'), XimalayaSubCategory('少儿音乐', '少儿音乐'), XimalayaSubCategory('少儿影视', '少儿影视'), XimalayaSubCategory('学前英语', '少儿英语'), XimalayaSubCategory('学科教育', '学科教育'), XimalayaSubCategory('少儿国学', '少儿国学'), XimalayaSubCategory('儿童教育', '儿童教育')]),
      XimalayaCategory(9, '历史', '📜', [XimalayaSubCategory('正史', '正史'), XimalayaSubCategory('野史', '野史'), XimalayaSubCategory('军事', '军事'), XimalayaSubCategory('战争', '战争'), XimalayaSubCategory('名人', '名人'), XimalayaSubCategory('纪实', '纪实'), XimalayaSubCategory('传记', '传记'), XimalayaSubCategory('故事', '故事')]),
      XimalayaCategory(8, '商业财经', '💼', [XimalayaSubCategory('商界', '商界'), XimalayaSubCategory('理财', '理财'), XimalayaSubCategory('股票', '股票'), XimalayaSubCategory('投资', '投资'), XimalayaSubCategory('创业', '创业'), XimalayaSubCategory('消费', '消费'), XimalayaSubCategory('经管', '经管'), XimalayaSubCategory('基金', '基金')]),
      XimalayaCategory(39, '人文', '🏛️', [XimalayaSubCategory('国学', '国学'), XimalayaSubCategory('文学', '文学'), XimalayaSubCategory('名著', '名著'), XimalayaSubCategory('纪实', '纪实'), XimalayaSubCategory('诗歌', '诗歌'), XimalayaSubCategory('艺术', '艺术'), XimalayaSubCategory('哲学', '哲学'), XimalayaSubCategory('心灵', '心灵')]),
      XimalayaCategory(13, '个人成长', '🌱', [XimalayaSubCategory('创业', '创业'), XimalayaSubCategory('法律', '法律'), XimalayaSubCategory('管理', '管理'), XimalayaSubCategory('营销', '营销'), XimalayaSubCategory('求职', '求职'), XimalayaSubCategory('沟通表达', '沟通表达'), XimalayaSubCategory('职场', '职场'), XimalayaSubCategory('心理', '心理')]),
      XimalayaCategory(18, 'IT科技', '💻', [XimalayaSubCategory('互联网', '互联网'), XimalayaSubCategory('科技', '科技'), XimalayaSubCategory('探秘', '科学探秘'), XimalayaSubCategory('极客', '极客'), XimalayaSubCategory('区块链', '区块链'), XimalayaSubCategory('科幻', '科幻'), XimalayaSubCategory('评测', '评测'), XimalayaSubCategory('5G', '5G')]),
      XimalayaCategory(5, '外语', '🌍', [XimalayaSubCategory('英语', '英语'), XimalayaSubCategory('日语', '日语'), XimalayaSubCategory('韩语', '韩语'), XimalayaSubCategory('法语', '法语'), XimalayaSubCategory('泰语', '泰语'), XimalayaSubCategory('德语', '德语'), XimalayaSubCategory('俄语', '俄语'), XimalayaSubCategory('西班牙语', '西班牙语')]),
      XimalayaCategory(92, '少儿素养', '🎒', [XimalayaSubCategory('语文', '语文'), XimalayaSubCategory('数学', '数学'), XimalayaSubCategory('英语', '英语'), XimalayaSubCategory('自然科普', '自然科普'), XimalayaSubCategory('历史', '历史'), XimalayaSubCategory('地理', '地理'), XimalayaSubCategory('艺术', '艺术'), XimalayaSubCategory('科学', '科学')]),
    ]),
    XimalayaCategoryGroup('生活', [
      XimalayaCategory(1, '头条', '📰', [XimalayaSubCategory('社会', '社会'), XimalayaSubCategory('民生', '民生'), XimalayaSubCategory('国内', '国内'), XimalayaSubCategory('国际', '国际'), XimalayaSubCategory('财经', '财经'), XimalayaSubCategory('娱乐', '娱乐'), XimalayaSubCategory('文化', '文化'), XimalayaSubCategory('体育', '体育')]),
      XimalayaCategory(24, '二次元', '✨', [XimalayaSubCategory('古风', '古风'), XimalayaSubCategory('有声漫画', '有声漫画'), XimalayaSubCategory('广播剧', '广播剧'), XimalayaSubCategory('ACG音乐', 'ACG音乐'), XimalayaSubCategory('动漫', '动漫'), XimalayaSubCategory('同人文', '同人文'), XimalayaSubCategory('游戏', '游戏'), XimalayaSubCategory('声优', '声优')]),
      XimalayaCategory(16, '戏曲', '🎎', [XimalayaSubCategory('京剧', '京剧'), XimalayaSubCategory('黄梅戏', '黄梅戏'), XimalayaSubCategory('越剧', '越剧'), XimalayaSubCategory('昆曲', '昆曲'), XimalayaSubCategory('地方戏', '地方戏'), XimalayaSubCategory('豫剧', '豫剧'), XimalayaSubCategory('秦腔', '秦腔'), XimalayaSubCategory('评剧', '评剧')]),
      XimalayaCategory(22, '旅游', '✈️', [XimalayaSubCategory('故事', '故事'), XimalayaSubCategory('攻略', '攻略'), XimalayaSubCategory('情感', '情感'), XimalayaSubCategory('历史', '历史'), XimalayaSubCategory('文化', '文化'), XimalayaSubCategory('地理', '地理'), XimalayaSubCategory('户外', '户外'), XimalayaSubCategory('音乐', '音乐')]),
      XimalayaCategory(7, '健康养生', '🌿', [XimalayaSubCategory('中医', '中医'), XimalayaSubCategory('催眠', '催眠'), XimalayaSubCategory('两性健康', '两性健康'), XimalayaSubCategory('健康常识', '健康常识'), XimalayaSubCategory('营养', '营养'), XimalayaSubCategory('疾病预防', '疾病预防'), XimalayaSubCategory('心理', '心理'), XimalayaSubCategory('艾灸', '艾灸')]),
      XimalayaCategory(31, '时尚生活', '👗', [XimalayaSubCategory('美食', '美食'), XimalayaSubCategory('生活家', '生活家'), XimalayaSubCategory('家居', '家居'), XimalayaSubCategory('美容', '美容'), XimalayaSubCategory('减肥塑形', '减肥塑形'), XimalayaSubCategory('达人', '达人'), XimalayaSubCategory('运动', '运动'), XimalayaSubCategory('时尚', '时尚')]),
    ]),
    XimalayaCategoryGroup('特色', [
      XimalayaCategory(15, '广播剧', '🎧', [XimalayaSubCategory('架空', '架空'), XimalayaSubCategory('都市', '都市'), XimalayaSubCategory('校园', '校园'), XimalayaSubCategory('武侠', '武侠'), XimalayaSubCategory('仙侠', '仙侠'), XimalayaSubCategory('奇幻', '奇幻'), XimalayaSubCategory('玄幻', '玄幻'), XimalayaSubCategory('科幻', '科幻')]),
      XimalayaCategory(44, '粤语', '🗣️', [XimalayaSubCategory('爆笑粤语', '爆笑粤语'), XimalayaSubCategory('亲子故事', '亲子故事'), XimalayaSubCategory('新生活', '新生活'), XimalayaSubCategory('都市情感', '都市情感'), XimalayaSubCategory('粤文化', '粤文化'), XimalayaSubCategory('粤语评书', '粤语评书'), XimalayaSubCategory('粤语金曲', '粤语金曲')]),
      XimalayaCategory(50, '法律课堂', '⚖️', [XimalayaSubCategory('普法', '普法'), XimalayaSubCategory('融资投资', '融资投资'), XimalayaSubCategory('民法生活', '民法生活'), XimalayaSubCategory('法考', '法考'), XimalayaSubCategory('公司', '公司'), XimalayaSubCategory('诉讼', '诉讼'), XimalayaSubCategory('付费精品', '付费精品')]),
      XimalayaCategory(17, '教育培训', '🎓', [XimalayaSubCategory('考研', '考研'), XimalayaSubCategory('公考', '公考'), XimalayaSubCategory('公开课', '公开课'), XimalayaSubCategory('主播培训', '主播培训'), XimalayaSubCategory('新媒体', '新媒体'), XimalayaSubCategory('电商', '电商'), XimalayaSubCategory('留学', '留学'), XimalayaSubCategory('教师资格', '教师资格')]),
      XimalayaCategory(42, '品牌之声', '🏢', [XimalayaSubCategory('大企业', '大企业'), XimalayaSubCategory('汽车', '汽车'), XimalayaSubCategory('IT企业', 'IT企业'), XimalayaSubCategory('政务', '政务'), XimalayaSubCategory('教育培训', '教育培训'), XimalayaSubCategory('文化机构', '文化机构'), XimalayaSubCategory('媒体', '媒体'), XimalayaSubCategory('金融', '金融')]),
      XimalayaCategory(21, '汽车', '🚗', [XimalayaSubCategory('购车', '购车'), XimalayaSubCategory('用车', '用车'), XimalayaSubCategory('说车', '说车'), XimalayaSubCategory('评测', '评测'), XimalayaSubCategory('维修改装', '维修改装'), XimalayaSubCategory('车闻趣事', '车闻趣事'), XimalayaSubCategory('品牌历史', '品牌历史'), XimalayaSubCategory('摩托车', '摩托车')]),
      XimalayaCategory(84, '闽南语', '🏝️', [XimalayaSubCategory('时尚点', '时尚点'), XimalayaSubCategory('养生堂', '养生堂'), XimalayaSubCategory('厝边头尾', '厝边头尾'), XimalayaSubCategory('听戏台', '听戏台'), XimalayaSubCategory('财经之道', '财经之道'), XimalayaSubCategory('两岸史话', '两岸史话'), XimalayaSubCategory('咱厝的歌', '咱厝的歌'), XimalayaSubCategory('文化风情', '文化风情')]),
    ]),
  ];

  static XimalayaCategory? find(int id) {
    for (final g in allGroups) {
      for (final c in g.categories) {
        if (c.id == id) return c;
      }
    }
    return null;
  }
}
