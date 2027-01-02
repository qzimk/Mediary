// MED-IARY CONTRACT
// 职责：文档模型：导航页、排序、视图、集合、首页模块
// 边界：仅维护当前 part 分片，不改成独立 library，不新增跨层或循环依赖。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 文档模型：导航页、排序、视图、集合、首页模块
///
/// part：与宿主同处一个 library，私有成员照旧可见，拆分不改调用点。
part of '../../library.dart';

const String _prefsKey = 'mediary.prefs.v2';
const String _favKey = 'mediary.favorites.v1';
const String _tagsKey = 'mediary.tags.v1';
const String _recentKey = 'mediary.recent.v1';
const String _detailKey = 'mediary.detailseen.v1';
const String _collectionsKey = 'mediary.collections.v1';
const String _classificationKey = 'mediary.classification.v1';
const String _activityKey = 'mediary.activity.v1';
const String _categoriesKey = 'mediary.categories.v1';

class NavPage {
  const NavPage(this.id, this.label, this.icon);
  final String id;
  final String label;
  final IconData icon;
}

const List<NavPage> kPages = [
  NavPage('recap', '智能首页', Icons.auto_awesome_outlined),
  NavPage('all', '全部文件', Icons.layers_outlined),
  NavPage('collections', '内容集合', Icons.grid_view_outlined),
  NavPage('dups', '重复文件', Icons.filter_none),
  NavPage('favorites', '收藏', Icons.star_border),
  NavPage('recent', '最近浏览', Icons.access_time),
  // 批量编辑是一条操作页，不是一种视图；放在视图之后，
  // 既在「媒体库」这一栏里找得到，也不会被当成第五种看文件的姿势。
  NavPage('batchEdit', '批量编辑', Icons.edit_outlined),
  // 设置不在这里：2026-12-31 业主定突出化，入口上移左上角与更新状态、
  // 收起按钮并列（收起态图标条保留齿轮），不再埋在媒体库列表末尾。
];

/// Secondary navigation: the three presentation centres. This is the main
/// line of the product — 看的、听的、查的，各按各的方式呈现。
const List<NavPage> kCenterPages = [
  NavPage('center:visual', '视觉', Icons.photo_library_outlined),
  NavPage('center:audio', '听觉', Icons.graphic_eq),
  NavPage('center:other', '其它', Icons.description_outlined),
];

/// Legacy type filters, still reachable from the filter bar.
const List<NavPage> kTypePages = [
  NavPage('photo', '照片', Icons.image),
  NavPage('video', '视频', Icons.movie),
  NavPage('audio', '音频', Icons.music_note),
  NavPage('document', '文档', Icons.description),
  NavPage('code', '网页与代码', Icons.code),
];

class SmartSet {
  SmartSet(this.id, this.label, this.desc, this.icon, this.test);
  final String id;
  final String label;
  final String desc;
  final IconData icon;
  final bool Function(MediaItem item, DateTime now) test;
}

final List<SmartSet> kSmartSets = [
  SmartSet('recent7', '最近 7 天', '按修改时间自动收录', Icons.bolt,
      (i, now) => now.difference(i.modified).inDays < 7),
  SmartSet('big', '超过 100 MB', '占用空间的大家伙', Icons.data_usage,
      (i, now) => i.size > 100 * 1024 * 1024),
  SmartSet('hires', '4K 级图像', '长边不低于 3000px', Icons.high_quality,
      (i, now) => i.kind == MediaKind.image && (i.width ?? 0) >= 3000),
  SmartSet(
      'motion',
      '动图与短片',
      'GIF 与 30 秒内视频',
      Icons.motion_photos_on,
      (i, now) =>
          i.ext == 'gif' ||
          (i.kind == MediaKind.video && (i.duration ?? 999) < 30)),
  SmartSet(
      'ready', '可直接打开', '不需要外部软件', Icons.visibility, (i, now) => i.previewable),
  SmartSet('rare', '冷门格式', '暂时只能识别、不能打开', Icons.report_gmailerrorred,
      (i, now) => !i.previewable),
];

class SortOption {
  const SortOption(this.id, this.label, this.compare);
  final String id;
  final String label;
  final int Function(MediaItem a, MediaItem b) compare;
}

final List<SortOption> kSorts = [
  SortOption('modified-desc', '修改时间 · 新→旧',
      (a, b) => b.modified.compareTo(a.modified)),
  SortOption(
      'modified-asc', '修改时间 · 旧→新', (a, b) => a.modified.compareTo(b.modified)),
  // compare 只是占位：关注度要用到 Library 的打分缓存，无法写成纯函数，
  // 实际排序在 _runViewJob 里按 sortId 特判。
  SortOption(
      'attention', '关注度 · 高→低', (a, b) => b.modified.compareTo(a.modified)),
  // 名称排序走自然序：img2 在 img10 前面，而不是按字符把 10 排到 2 前面。
  SortOption('name-asc', '名称 · A→Z', (a, b) => naturalCompare(a.name, b.name)),
  SortOption('name-desc', '名称 · Z→A', (a, b) => naturalCompare(b.name, a.name)),
  SortOption('size-desc', '大小 · 大→小', (a, b) => b.size.compareTo(a.size)),
  SortOption('size-asc', '大小 · 小→大', (a, b) => a.size.compareTo(b.size)),
  SortOption('type', '类型',
      (a, b) => (a.kind.label + a.ext).compareTo(b.kind.label + b.ext)),
];

/// PRD 2.0 §10: All Files exposes stable layouts; Home decides adaptively.
/// masonry = 行式（高度一致，Google 相册风）；waterfall = 列式（宽度一致，
/// 竖图友好，小红书 / Pinterest 风）。
enum LibraryView { masonry, waterfall, grid, timeline, list, table }

/// 视图的中文名：类型过滤、空态提示都要说人话。
extension LibraryViewLabel on LibraryView {
  String get label => switch (this) {
        LibraryView.masonry => '瀑布流',
        LibraryView.waterfall => '列宽瀑布流',
        LibraryView.grid => '整齐网格',
        LibraryView.timeline => '时间轴',
        LibraryView.list => '列表',
        LibraryView.table => '表格',
      };
}

/// 分组方式由用户决定。「全部文件」不预设任何结构 —— 三中心只是其中一个
/// 可选项，不是默认，也不是强制。
class GroupOption {
  const GroupOption(this.id, this.label, this.hint);
  final String id;
  final String label;
  final String hint;
}

const List<GroupOption> kGroupModes = [
  GroupOption('none', '不分组', '一整片，按当前排序铺开'),
  GroupOption('day', '按天', '按修改日期分天'),
  GroupOption('month', '按月', '按修改月份分段'),
  GroupOption('type', '按类型', '图片／视频／音频／代码等各自成段'),
  GroupOption('folder', '按文件夹', '按所在目录分段'),
  GroupOption('center', '按分类', '视觉／听觉／其它，再按类型细分'),
];

enum CropMode { original, smart, fill }

class GallerySection {
  GallerySection(this.type, this.label, this.items,
      {this.collapsed = false, this.total});

  final String type; // day | folder | none
  final String label;
  final List<MediaItem> items;

  /// 这一段被用户收起了。收起时 [items] 是空的（内容不进布局），
  /// 但标题栏照样要画出来——它是重新展开的唯一入口。
  final bool collapsed;

  /// 收起前这一段有多少条。[items] 被清空后，计数不能跟着变成 0。
  final int? total;

  int get count => collapsed ? (total ?? items.length) : items.length;
}

/// ------------------------------------------------------------
/// Collections (PRD 2.0 §9 / §15.4). Smart ones are computed from rules;
/// manual ones only change when the user acts.
/// ------------------------------------------------------------
class Collection {
  Collection({
    required this.id,
    required this.name,
    this.desc,
    required this.smart,
    required this.ruleLabel,
    this.accent = 0,
    this.pinned = false,
    this.hidden = false,
    this.tag = false,
  });

  final String id;
  final String name;
  final String? desc;
  final bool smart;
  final String ruleLabel;
  final int accent;
  final bool pinned;
  final bool hidden;

  /// 按标签生成的集合：标签增删即时反映进来，属于「标签 × 集合」整合机制。
  final bool tag;
}

/// 用户自建分类：保存的筛选规则（扩展名 / 目录包含），与默认三分类
/// （视觉/听觉/其它）同在左栏「分类」模块。命中按 AND：写了的
/// 条件都要满足；至少写一个条件才成立。
class UserCategory {
  UserCategory({required this.id, required this.name, this.exts = const [],
      this.dirContains = ''});
  final String id;
  String name;
  List<String> exts;
  String dirContains;
  bool get valid => exts.isNotEmpty || dirContains.isNotEmpty;
  bool matches(MediaItem i) {
    if (exts.isNotEmpty && !exts.contains(i.ext)) return false;
    if (dirContains.isNotEmpty &&
        !i.dir.toLowerCase().contains(dirContains.toLowerCase())) {
      return false;
    }
    return valid;
  }
  String get ruleLabel => [
        if (exts.isNotEmpty) exts.map((e) => '.$e').join(' '),
        if (dirContains.isNotEmpty) '目录含「$dirContains」',
      ].join(' · ');
  Map<String, dynamic> toJson() =>
      {'id': id, 'name': name, 'exts': exts, 'dir': dirContains};
  static UserCategory fromJson(Map<String, dynamic> m) => UserCategory(
        id: m['id'] as String,
        name: m['name'] as String,
        exts: ((m['exts'] as List?) ?? []).cast<String>(),
        dirContains: (m['dir'] as String?) ?? '',
      );
}

class CollectionView {
  CollectionView(this.collection, this.items);
  final Collection collection;
  final List<MediaItem> items;
  int get count => items.length;
  String? coverRel;

  MediaItem? get cover {
    if (items.isEmpty) return null;
    if (coverRel != null) {
      for (final i in items) {
        if (i.rel == coverRel) return i;
      }
    }
    final visual = items.where((i) => i.hasFrameThumb).toList();
    final pool = visual.isEmpty ? items : visual;
    return pool[collection.id.hashCode.abs() % pool.length];
  }
}

class ManualCollection {
  ManualCollection({
    required this.id,
    required this.name,
    this.desc,
    List<String>? rels,
    this.pinned = false,
    this.hidden = false,
  }) : rels = rels ?? [];

  final String id;
  String name;
  String? desc;
  final List<String> rels;
  bool pinned;
  bool hidden;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'desc': desc,
        'rels': rels,
        'pinned': pinned,
        'hidden': hidden,
      };

  static ManualCollection fromJson(Map<String, dynamic> m) => ManualCollection(
        id: m['id'] as String,
        name: m['name'] as String,
        desc: m['desc'] as String?,
        rels: (m['rels'] as List?)?.cast<String>() ?? [],
        pinned: m['pinned'] == true,
        hidden: m['hidden'] == true,
      );
}

/// One block of the Home feed (PRD 2.0 §4.2). Layout is chosen per module.
class HomeModule {
  const HomeModule({
    required this.id,
    required this.title,
    required this.caption,
    required this.layout,
    this.items = const [],
    this.collections = const [],
    this.reason,
    this.collapsed = false,
  });

  final String id;
  final String title;
  final String caption;
  final String layout; // strip | grid | list | collections | status | similar
  final List<MediaItem> items;
  final List<CollectionView> collections;
  final String? reason;
  final bool collapsed;
}

const List<String> kHomeModules = [
  'today',
  'recent',
  'madefor',
  'similar',
  'continue',
  'unsorted'
];

class _CancelledJob implements Exception {
  const _CancelledJob();
}

/// 一件「预估 >300ms」的重活，等着用户点「开始」。
///
/// 为什么要有这么一层：首次索引一个盘、全量重扫、整盘脏了要重算，这些
/// 都是分钟级的活。以前它们由后台静默发起，用户看到的是「点一下，界面
/// 莫名忙了几分钟」。现在一律先出一条横向许可条，写明**做什么 / 多少条目 /
/// 大约多久**，点了才开始。
class PendingHeavy {
  const PendingHeavy({
    required this.kind,
    required this.drive,
    required this.title,
    required this.detail,
    required this.runningNote,
  });

  /// `index` = 首次索引这个盘；`rebuild` = 整盘脏了 / 用户要求重扫。
  final String kind;

  /// 目标盘符（大写）。null 表示整机（多盘一次扫完）。
  final String? drive;
  final String title;
  final String detail;
  final String runningNote;
}
