import '../models/chart_models.dart';

class ChartCatalog {
  static const List<ChartDefinition> all = [
    // ==================== 排行榜（核心必看与实时热榜） ====================
    ChartDefinition(
      key: 'douban_top250',
      title: '豆瓣 Top 250',
      group: ChartGroup.core,
      sourceLabel: '豆瓣官方',
      rexxarIds: ['movie_top250'],
    ),
    ChartDefinition(
      key: 'hot_movie',
      title: '最近热门电影',
      group: ChartGroup.core,
      sourceLabel: '豆瓣实时热榜',
      rexxarIds: ['movie_real_time_hotest', 'movie_hot_gaia'],
    ),
    ChartDefinition(
      key: 'hot_tv',
      title: '最近热门剧集',
      group: ChartGroup.core,
      sourceLabel: '豆瓣实时热榜',
      rexxarIds: ['tv_real_time_hotest', 'tv_hot'],
    ),
    ChartDefinition(
      key: 'weekly_movie',
      title: '一周口碑电影',
      group: ChartGroup.core,
      sourceLabel: '豆瓣周榜',
      rexxarIds: ['movie_weekly_best'],
    ),
    ChartDefinition(
      key: 'chinese_tv_weekly',
      title: '华语口碑剧集',
      group: ChartGroup.core,
      sourceLabel: '豆瓣官方',
      rexxarIds: ['tv_chinese_best_weekly', 'ECT45KVZI'],
    ),
    ChartDefinition(
      key: 'movie_showing',
      title: '正在热映',
      group: ChartGroup.core,
      sourceLabel: '豆瓣院线',
      rexxarIds: ['movie_showing'],
    ),

    // ==================== 海外榜 ====================
    ChartDefinition(
      key: 'global_tv_weekly',
      title: '海外口碑剧集',
      group: ChartGroup.overseas,
      sourceLabel: '豆瓣全球榜',
      rexxarIds: ['tv_global_best_weekly', 'ECFA5DI7Q'],
    ),
    ChartDefinition(
      key: 'classic_us_tv',
      title: '高分经典美剧',
      group: ChartGroup.overseas,
      sourceLabel: '豆瓣高分榜',
      rexxarIds: ['ECVACWVGI'],
    ),
    ChartDefinition(
      key: 'classic_uk_tv',
      title: '高分经典英剧',
      group: ChartGroup.overseas,
      sourceLabel: '豆瓣高分榜',
      rexxarIds: ['ECVACXBWI'],
    ),
    ChartDefinition(
      key: 'classic_jp_tv',
      title: '高分经典日剧',
      group: ChartGroup.overseas,
      sourceLabel: '豆瓣高分榜',
      rexxarIds: ['ECBQCUATA'],
    ),
    ChartDefinition(
      key: 'classic_kr_tv',
      title: '高分经典韩剧',
      group: ChartGroup.overseas,
      sourceLabel: '豆瓣高分榜',
      rexxarIds: ['EC6EC5GBQ'],
    ),
    ChartDefinition(
      key: 'hot_jp_kr_tv',
      title: '近期热门日韩剧',
      group: ChartGroup.overseas,
      sourceLabel: '豆瓣热榜',
      rexxarIds: ['ECNA46YBA', 'ECBE5CBEI'],
    ),

    // ==================== 风格与场景必看片单（官方真实榜单） ====================
    ChartDefinition(
      key: 'couple_must',
      title: '情侣必看',
      group: ChartGroup.styles,
      sourceLabel: '豆瓣高分爱情/初恋/婚姻榜',
      rexxarIds: ['movie_love', 'ECAIPK3MQ', 'ECKEPQBWI'],
    ),
    ChartDefinition(
      key: 'family_kids',
      title: '亲子必看',
      group: ChartGroup.styles,
      sourceLabel: '豆瓣家庭/儿童/皮克斯/吉卜力榜',
      rexxarIds: ['ECREPDSVY', 'ECXMPOQAI', 'film_genre_42', 'film_genre_41'],
    ),
    ChartDefinition(
      key: 'personal_growth',
      title: '个人成长',
      group: ChartGroup.styles,
      sourceLabel: '豆瓣高分励志/运动/传记榜',
      rexxarIds: ['ECF4PIJTI', 'ECCEPGM4Y', 'film_genre_43'],
    ),
    ChartDefinition(
      key: 'top_documentary',
      title: '高分纪录片',
      group: ChartGroup.styles,
      sourceLabel: '豆瓣纪录片总榜',
      rexxarIds: ['film_genre_35', 'tv_documentary'],
    ),
    ChartDefinition(
      key: 'philosophy',
      title: '哲思',
      group: ChartGroup.styles,
      sourceLabel: '豆瓣高分哲思电影',
      recommendTag: '哲学',
      recommendScoreRange: '8,10',
    ),
    ChartDefinition(
      key: 'indie_niche',
      title: '小众另类',
      group: ChartGroup.styles,
      sourceLabel: '豆瓣冷门佳作与黑色幽默榜',
      rexxarIds: [
        'ECRAPICRI',
        'ECLYOFOKA',
        'EC2IOENJA',
        'ECK4OEBJY',
        'ECY4ODRSY',
        'ECN4POL4I',
      ],
    ),
    ChartDefinition(
      key: 'horror',
      title: '恐怖',
      group: ChartGroup.styles,
      sourceLabel: '豆瓣高分恐怖/灵异/冷门恐怖榜',
      rexxarIds: ['film_genre_34', 'ECOQPPT4A', 'EC6EPQIKA', 'ECTMOHSQY'],
    ),
    ChartDefinition(
      key: 'comedy',
      title: '喜剧',
      group: ChartGroup.styles,
      sourceLabel: '豆瓣高分与热播喜剧榜',
      rexxarIds: ['movie_comedy', 'ECAYN54KI'],
    ),
    ChartDefinition(
      key: 'suspense_twist',
      title: '悬疑反转',
      group: ChartGroup.styles,
      sourceLabel: '豆瓣悬疑与反转高分榜',
      rexxarIds: ['film_genre_32', 'ECRUPOGSI'],
    ),
    ChartDefinition(
      key: 'mind_bending',
      title: '烧脑神作',
      group: ChartGroup.styles,
      sourceLabel: '豆瓣高分烧脑榜',
      rexxarIds: ['ECWAPP7MQ'],
    ),
    ChartDefinition(
      key: 'scifi',
      title: '科幻穿越',
      group: ChartGroup.styles,
      sourceLabel: '豆瓣科幻与穿越高分榜',
      rexxarIds: ['movie_scifi', 'ECCIPMURQ'],
    ),
    ChartDefinition(
      key: 'crime_noir',
      title: '犯罪黑帮',
      group: ChartGroup.styles,
      sourceLabel: '豆瓣犯罪与黑帮高分榜',
      rexxarIds: ['film_genre_46', 'ECZ4PG5QI'],
    ),
    ChartDefinition(
      key: 'thriller_revenge',
      title: '惊悚复仇',
      group: ChartGroup.styles,
      sourceLabel: '豆瓣惊悚与复仇高分榜',
      rexxarIds: ['film_genre_33', 'ECQAPKOQI'],
    ),
    ChartDefinition(
      key: 'action_wuxia',
      title: '动作武侠',
      group: ChartGroup.styles,
      sourceLabel: '豆瓣动作与武侠高分榜',
      rexxarIds: ['movie_action', 'film_genre_50'],
    ),
    ChartDefinition(
      key: 'animation',
      title: '动画神作',
      group: ChartGroup.styles,
      sourceLabel: '豆瓣动画/吉卜力/皮克斯榜',
      rexxarIds: ['film_genre_31', 'ECXMPOQAI', 'ECREPDSVY', 'tv_animation'],
    ),
    ChartDefinition(
      key: 'war_history',
      title: '战争历史',
      group: ChartGroup.styles,
      sourceLabel: '豆瓣战争/二战/历史高分榜',
      rexxarIds: ['film_genre_45', 'ECCYPOAMI', 'ECFIPFGXY'],
    ),
    ChartDefinition(
      key: 'fantasy_adventure',
      title: '奇幻冒险',
      group: ChartGroup.styles,
      sourceLabel: '豆瓣奇幻与冒险高分榜',
      rexxarIds: ['film_genre_48', 'film_genre_49'],
    ),
    ChartDefinition(
      key: 'music_musical',
      title: '音乐歌舞',
      group: ChartGroup.styles,
      sourceLabel: '豆瓣音乐/歌舞/摇滚高分榜',
      rexxarIds: ['film_genre_39', 'film_genre_40', 'ECFYPG2SY'],
    ),
    ChartDefinition(
      key: 'disaster',
      title: '灾难史诗',
      group: ChartGroup.styles,
      sourceLabel: '豆瓣高分灾难榜',
      rexxarIds: ['natural_disasters'],
    ),
    ChartDefinition(
      key: 'western',
      title: '西部经典',
      group: ChartGroup.styles,
      sourceLabel: '豆瓣高分西部榜',
      rexxarIds: ['film_genre_47'],
    ),
    ChartDefinition(
      key: 'hidden_gem_tv',
      title: '冷门高分剧',
      group: ChartGroup.styles,
      sourceLabel: '豆瓣冷门佳作剧集榜',
      rexxarIds: ['ECGI5HUQI', 'ECRI46YZQ', 'ECEA5DW5Q', 'ECZY5IDOY'],
    ),
  ];

  static List<ChartDefinition> byGroup(ChartGroup group) =>
      all.where((c) => c.group == group).toList();

  static ChartDefinition? byKey(String key) {
    for (final c in all) {
      if (c.key == key) return c;
    }
    return null;
  }
}
