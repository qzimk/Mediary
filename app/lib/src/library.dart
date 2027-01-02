// MED-IARY CONTRACT
// 职责：维护 library.dart 已声明的公开接口及其现有单一职责。
// 边界：只修改本文件职责内逻辑；跨文件行为变化须同步调用方、实现与测试。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:flutter/services.dart' show rootBundle;

import 'attention.dart';
import 'centers.dart';
import 'design/tokens.dart' show DisplayScale;
import 'classify.dart';
import 'core/sort/natural.dart';
import 'core/cloud/cloud_provider.dart';
import 'core/cloud/webdav_credentials.dart';
import 'core/cloud/webdav_provider.dart';
import 'core/collections_job.dart';
import 'core/errors/mediary_error.dart';
import 'core/library/storage_source.dart';
import 'core/filter_rules.dart';
import 'core/view_job.dart';

export 'core/filter_rules.dart' show AdvCond, kAdvFields, kQuickFilters, advOpLabel;
import 'core/view_worker.dart';
import 'imps/local_service.dart';
import 'imps/pipeline.dart';
import 'models.dart';
import 'mute_rules.dart';
import 'perf.dart';
import 'perf/frames.dart'
    show traceSpan, traceAwait, tracePhaseAsync, traceCalc;
import 'perf/tasks.dart' show TaskScheduler, FocusHandle;
import 'plat/dom.dart';
import 'plat/trace.dart';
import 'thumbs.dart';

part 'core/library/models.dart';
part 'core/library/demo_files.dart';

/// 一次页面回退的落点：页 + 视图 + 查询 + 那一页的选中项。
class NavPoint {
  const NavPoint({
    required this.page,
    required this.view,
    required this.query,
    this.selection = const [],
  });
  final String page;
  final LibraryView view;
  final String query;

  /// 离开这一页时选中的条目 id。回退时按它在索引里重新解析，
  /// 让「退回去」的那一页连同选中一起回到原样。
  final List<String> selection;
}

/// 系统/缓存路径过滤（索引合并时踢掉聊天缓存、构建产物等）。
/// 按路径段查集合，不要逐段 contains：旧实现每条路径做 17 次
/// toLowerCase+contains，20 万条同步 2.1 秒（2026-12-27 云端实测），
/// 正是「全卷索引后几秒严重卡顿」。段集合版同量 137ms，再分片让出。
const Set<String> kSystemPathSegments = {
  '.git',
  'node_modules',
  '.workbuddy',
  '__pycache__',
  '.dart_tool',
  '.idea',
  '.vscode',
  'build',
  'thumb',
  'thumbnail',
  'thumbs',
  'thumbnails',
  'cache',
  'cached',
  'cursor',
  'resources',
};

bool isSystemPath(String path) {
  final p = path.toLowerCase().replaceAll('\\', '/');
  if (p.contains('/stress-')) return true;
  for (final seg in p.split('/')) {
    if (kSystemPathSegments.contains(seg)) return true;
  }
  return false;
}

class Library extends ChangeNotifier {
  Library(this.thumbs);

  /// Presentation-layer cache owned by the app shell. Library only needs it
  /// for cache statistics and explicit invalidation; rendering stays in UI.
  final ThumbEngine thumbs;

  /// Internal IMPS state. Not part of the user-facing vocabulary.
  final ImpsEngine imps = ImpsEngine();

  /// 选中态的轻量通道。
  ///
  /// 选中一个文件只是「两张卡片换个边框 + 信息面板换内容」，但此前它走
  /// `notifyListeners()`，等于每点一下都让侧栏、工具栏、整片网格重建一次
  /// （实测一帧 build 100ms 以上）。选中态改成独立通知：卡片各自判断自己
  /// 是否真的变了再重画，信息面板跟着刷新，主壳只在「面板要不要出现」
  /// 这件事上才重建。
  final ValueNotifier<int> selectionRev = ValueNotifier<int>(0);

  void _bumpSelection() => selectionRev.value++;

  /// 选中项自身的数据变了（比如刚写完元数据：体积、拍摄时间都换了），
  /// 让所有订阅选中态的界面重画一次。条目身份与缩略图不受影响。
  void refreshSelection() => _bumpSelection();

  /// 条目数据被就地改动，分组可能因此变化（写完拍摄时间，时间轴上的位置
  /// 就换了地方）。这一下必须让当前视图重算，否则会出现「文件改了、时间轴
  /// 不动」——那是用户没法自己排查的一类不一致。
  ///
  /// 只在写元数据这类低频动作后调用；不要拿它当通用刷新。
  void notifyItemsChanged() => notifyListeners();

  List<MediaItem> items = [];

  Map<String, MediaItem>? _byPathCache;
  int _byPathCacheLen = -1;

  /// 按绝对路径查条目 O(1)。重复文件页每缩略图线性扫全库是反复卡主线程
  /// 的根源之一（切页回来 State 重建又扫一遍）。
  MediaItem? itemByPath(String path) {
    if (_byPathCache == null || _byPathCacheLen != items.length) {
      _byPathCache = {
        for (final i in items)
          if (i.absPath != null) i.absPath!: i
      };
      _byPathCacheLen = items.length;
    }
    return _byPathCache![path];
  }

  List<LibrarySource> sources = [];
  Set<String> favorites = {};
  Map<String, List<String>> tags = {};
  Map<String, int> recent = {};

  String page = 'all';
  String query = '';

  /// 当前查询在服务端命中的绝对路径。
  ///
  /// 结构化条件（`w>2560`、`竖`、`暖`、`year:2019`、`dup`）在文件名里没有对应
  /// 字符串，本地 `_matchQuery` 靠 contains 永远匹配不上，只能靠服务端把
  /// 「哪几条命中」带回来。清空查询时这张表也一起清，避免旧结果残留。
  final Set<String> _hitPaths = {};

  /// 重复 / 相似图片报告。null = 还没取过。
  DupReport? dups;
  bool dupsLoading = false;
  String? dupsError;

  bool filterFav = false;

  /// 格式精细筛选：当前板块内按扩展名多选（空 = 不限）。
  /// 筛选里不再给文件类型——左边类型已定大类，再筛一遍是功能冗余
  /// （2026-12-31 业主定）；精细化只到格式这一层。
  final Set<String> filterExts = <String>{};

  /// 快捷筛选多选（kQuickFilters 的 id），与其它条件为与。
  final Set<String> filterQuick = <String>{};

  /// 高级条件行与组合方式（all = 全部满足，any = 任一满足）。
  final List<AdvCond> advConds = <AdvCond>[];
  String advMode = 'all';
  String? filterSize;
  String? filterTime;
  String? filterTag;

  /// 中心内部的单类型入口。null = 看整个中心（按类型分段）；
  /// 指定后只看该类型，例如只看视频、只看展示文档。
  MediaGroup? filterGroup;

  LibraryView view = LibraryView.masonry;

  /// 视图密度：0 紧凑 / 1 标准 / 2 宽松。
  ///
  /// 只作用于「每列多宽」这一个量，不动间距、不动字号——密度调的是「一屏能
  /// 放几张」，不是把整个界面缩一圈。所有视图都读它，所以换视图不会跳变。
  int density = 1;

  /// 界面比例（整界面倍率，设置「展示」里选）：只在 main 的 builder
  /// 一处统一缩放，见 [DisplayScale]。默认 1.0 跟随系统显示缩放。
  double uiScale = 1.0;

  /// 集合页的排法：true = 行式列表，false = 封面墙。记住选择。
  bool collectionRows = false;

  /// 集合页当前的页签：`smart` / `tag` / `manual`。
  ///
  /// 放在 Library 而不是集合页的 State 里：点进集合详情再退回来
  /// 时页面是重建的，State 里的页签会被重置成「智能集合」——用户看到的
  /// 就是「返回把刚才那一档弄丢了」。
  String collectionsTab = 'smart';
  String sortId = 'modified-desc';

  /// 用户选择的分组方式，见 [kGroupModes]。默认按天，不是按中心。
  String groupId = 'day';

  /// 默认分类页（center:）自己的分组选择。'default' = 分类内部按类型
  /// 分段（原结构）；选了具体方式就按那个分，不动普通页的 [groupId]。
  String centerGroupId = 'default';

  /// 当前页可选的分组方式。已在默认分类里时不再给「按分类」——
  /// 页内只有这一个分类，再按分类分是嵌套矛盾；「按类型」与默认的
  /// 分类内按类型分段同结果，一并去掉，只留默认项表达它。
  /// 是否在默认分类（视觉/听觉/其它）页内。分类已限定文件
  /// 类型范围，筛选里再给「文件类型」是嵌套冗余（2026-12-31 业主定）。
  bool get inCenterPage => page.startsWith('center:');

  /// 当前分类（视觉/听觉/其它），不在分类页为 null。
  /// 「类型」菜单与它同步（2027-01-01 业主定）：分类已选定文件
  /// 范围，无关类型禁用不可选，免得勾了没用还混淆视听。
  MediaCenter? get currentCenter => inCenterPage
      ? MediaCenter.values.byName(page.substring(7))
      : null;

  /// 这个类型在当前页是否可选：不在分类页全可选，在分类页
  /// 只留与该分类相关的（视频双归属、文档/网页跨视觉与其它）。
  bool isKindRelevantHere(MediaKind k) {
    final center = currentCenter;
    return center == null || kindRelevantToCenter(k, center);
  }

  List<GroupOption> get groupModesForPage => page.startsWith('center:')
      ? [
          for (final g in kGroupModes)
            if (g.id != 'center' && g.id != 'type') g
        ]
      : kGroupModes;

  /// 当前页实际生效的分组 id（分类页看 [centerGroupId]）。
  /// 旧存档在分类页选过「按分类/按类型」的降级回默认，不崩不嵌套。
  String get effectiveGroupId {
    if (!page.startsWith('center:')) return groupId;
    return (centerGroupId == 'center' || centerGroupId == 'type')
        ? 'default'
        : centerGroupId;
  }

  /// 首页的展示档：`modules` 智能模块墙 / `grid` 网格 / `list` 列表。
  ///
  /// 放在 Library 而不是 home.dart 的 State 里，一是切页面回来还停在同一档，
  /// 二是回归脚本能用 `home=grid` 驱动它出图——首页不靠注入鼠标验收。
  String homeView = 'modules';

  /// 首页浏览档的类型胶囊：`all` / `image` / `video` / `audio` / `doc`。
  /// 与侧栏的全局类型过滤分开——在首页翻一翻不该改掉整个库的口径。
  String homeFilter = 'all';

  /// 旧开关保留：按天 ⇄ 不分组。
  bool get groupByDay => groupId == 'day';
  set groupByDay(bool v) => groupId = v ? 'day' : 'none';

  // ---- PRD 2.0 preferences (persisted) ----
  CropMode cropMode = CropMode.original;
  bool autoClassify = true;
  bool autoCollections = true;
  bool learnPreference = true;
  Map<String, bool> moduleHidden = {};
  List<String> moduleOrder = List<String>.from(kHomeModules);

  /// 文件类型显隐（收纳但默认不展示层）：默认隐藏 Markdown / 纯文本 / 日志 / 网页，
  /// 用户可在 设置 → 文件类型 逐个打开。只影响展示，不影响收纳与索引。
  Set<String> hiddenTypes = Set<String>.from(kDefaultHiddenDisplayExts);

  /// 网页默认隐藏一次性迁移标记（2026-12-28），随偏好持久化。
  bool _hiddenWebDefaultV1 = false;

  /// 被用户从「文件板块」隐藏的文件夹（规范化绝对路径）。
  ///
  /// 隐藏的是这个文件夹**连同整棵子树**：索引与文件本身都不动，只是不在
  /// 文件板块（画廊、计数、集合、搜索）里铺开。侧栏里它仍然在，标「已隐藏」，
  /// 右键可以随时恢复。这是「导入颗粒度是卷、操作颗粒度是文件夹」的落点。
  Set<String> hiddenFolders = <String>{};

  /// 每个视图自己的类型显隐（种类级，如「时间轴里不显示文档」）。
  /// 与全局 `hiddenTypes` 取并集：全局管「这类文件根本不铺开」，
  /// 视图级管「这个视图不想看这类文件」。
  Map<String, Set<String>> viewHiddenKinds = {};
  final Map<String, Set<String>> _viewHiddenExtCache = {};

  /// 本视图「全部显示」覆盖（视图名集合）：无视全局隐藏类型与
  /// 本视图种类隐藏，只作用于这一个视图。绝不改全局 hiddenTypes
  /// ——旧版 showAll 直接清全局，之后「跟随全局」无从恢复、点了
  /// 没反应（2026-12-31 业主报失效）。跟随全局 = 撤掉这份覆盖。
  Set<String> viewShowAllKinds = {};

  /* ---------------- 关注度（展示层，不写索引） ----------------
     默认只降权不隐藏：低关注度的文件排到每组末尾，仍然可见。用户在某个
     视图里把阈值抬起来之后，低于阈值的文件在这个视图里等于「被隐藏」——
     和 Windows 的隐藏属性一样，勾上「显示隐藏」就能重新看到。
     手动「关注 / 不关注」永远压过自动打分。 */
  Map<String, String> attentionOverrides = {}; // rel -> keep | mute
  Map<String, int> viewAttentionCut = {}; // 视图名 -> 0..100，0 = 不隐藏
  bool attentionSink = true; // 低关注度沉底
  bool attentionShowHidden = false; // 相当于「显示隐藏文件」
  Set<String> attentionAsked = {}; // 已经问过「要不要隐藏」的视图
  String? attnOfferView; // 正在询问的视图
  final Map<String, Attention> _attnCache = {};
  Map<String, int> _dirFanout = const {};
  int _attnVersion = 0;
  int _attnLowInView = 0;
  int _attnHiddenInView = 0;

  Set<String> _viewHiddenExts(String viewId) {
    final kinds = viewHiddenKinds[viewId];
    if (kinds == null || kinds.isEmpty) return const {};
    final key = '$viewId|${(kinds.toList()..sort()).join(',')}';
    final cached = _viewHiddenExtCache[key];
    if (cached != null) return cached;
    final exts = <String>{};
    for (final g in kCollectedKindGroups) {
      if (kinds.contains(g.kind.name)) exts.addAll(g.exts);
    }
    // 旧存档隐藏过独立 PDF 类：PDF 已收入文档，只隐藏 pdf 扩展名，
    // 不误伤全部文档（2027-01-01）。
    if (kinds.contains('pdf')) exts.add('pdf');
    _viewHiddenExtCache[key] = exts;
    return exts;
  }

  /// 当前视图是否展示这个扩展名（全局隐藏 ∪ 本视图隐藏）。
  ///
  /// 两件事很关键，因为它在全量扫描里被调用 20 万次：
  /// ① `MediaItem.ext` 本来就小写（`extOf` 里已经 lowerCase 过），不再逐条
  ///    `toLowerCase()` 造新字符串；
  /// ② 本视图的隐藏集合按「视图 + 设置版本」缓存，不再每条都拼一次
  ///    `view|kinds` 缓存键（那里面还有一次 sort + join）。
  /// 老写法一次全集扫描仅这一项就是四十万次字符串分配，是 `VJOB scan`
  /// 两秒级耗时的主要来源。
  bool isExtShownHere(String ext) {
    if (viewShowAllKinds.contains(view.name)) return true;
    if (hiddenTypes.contains(ext)) return false;
    return !_viewHiddenExtsHere.contains(ext);
  }

  /// 本视图是否处于「全部显示」覆盖。
  bool get viewShowAllHere => viewShowAllKinds.contains(view.name);

  /// 本视图类型显隐是否完全跟随全局：无全部显示覆盖、无种类
  /// 隐藏、无格式精细筛选。页脚按钮据此亮起，状态可见。
  bool get viewFollowsGlobal =>
      !viewShowAllHere && viewHiddenKindCount == 0 && filterExts.isEmpty;

  /// 本视图隐藏扩展名集合的「当前视图」快照。
  Set<String>? _veHere;
  String _veHereView = '';
  int _veHereTick = -1;

  Set<String> get _viewHiddenExtsHere {
    if (_veHere != null &&
        _veHereTick == _hiddenExtTick &&
        _veHereView == view.name) {
      return _veHere!;
    }
    final hit = _viewHiddenExts(view.name);
    _veHere = hit;
    _veHereView = view.name;
    _veHereTick = _hiddenExtTick;
    return hit;
  }

  /// 视图级类型显隐的版本号：任何一处改动都 +1，让上面那份快照失效。
  int _hiddenExtTick = 0;

  bool isKindShownHere(MediaKind k) {
    for (final g in kCollectedKindGroups) {
      if (g.kind != k) continue;
      return g.exts.any(isExtShownHere);
    }
    return true;
  }

  /// 这个类型在全局设置里是否可见（若否，视图级开关没有意义，
  /// 需要先回设置里打开）。
  bool isKindGloballyShown(MediaKind k) {
    for (final g in kCollectedKindGroups) {
      if (g.kind != k) continue;
      return g.exts.any((e) => !hiddenTypes.contains(e));
    }
    return true;
  }

  /// 本视图隐藏的类型数。分类页只数与本分类相关的：无关类型
  /// 在这里本来就不出现，它的隐藏状态不该冒充「本页隐藏了 N 类」
  /// （2027-01-01 业主定分类-类型同步，混淆视听的同理）。
  int get viewHiddenKindCount {
    final kinds = viewHiddenKinds[view.name];
    if (kinds == null || kinds.isEmpty) return 0;
    if (!inCenterPage) return kinds.length;
    return kinds
        .where((name) => MediaKind.values
            .any((k) => k.name == name && isKindRelevantHere(k)))
        .length;
  }

  String get _viewKindKey {
    if (viewShowAllHere) return '*';
    final s = viewHiddenKinds[view.name];
    if (s == null || s.isEmpty) return '-';
    return (s.toList()..sort()).join(',');
  }

  /// 开关当前视图里的某个文件类型。触发的是一次视图重算（不是数据变化）。
  void toggleKindInView(MediaKind k) {
    // 分类页无关类型禁用（2027-01-01 业主定）：菜单行已禁用，
    // 这里再守一道，免得别的入口绕过去勾出无用状态。
    if (!isKindRelevantHere(k)) return;
    // 手动开关种类即退出全部显示覆盖，否则开关被覆盖吞掉没反应。
    viewShowAllKinds.remove(view.name);
    final set = viewHiddenKinds.putIfAbsent(view.name, () => <String>{});
    if (!set.remove(k.name)) set.add(k.name);
    if (set.isEmpty) viewHiddenKinds.remove(view.name);
    _viewHiddenExtCache.clear();
    _hiddenExtTick++;
    _persistPrefs();
    notifyListeners();
  }

  /// 「本视图全部显示」落到实处（2026-12-31 业主纠正两次）：
  /// 只给本视图加全部显示覆盖 + 清格式精细筛选，**不碰全局**
  /// hiddenTypes。旧版清全局会把全局设置毁掉，之后「跟随全局」
  /// 再也回不去，等于两个按钮互相打架。什么都没偏离时也给反馈。
  void showAllKindsInView() {
    final hadView = viewHiddenKinds.remove(view.name) != null;
    final hadExts = filterExts.isNotEmpty;
    filterExts.clear();
    final already = viewShowAllHere && !hadView && !hadExts;
    viewShowAllKinds.add(view.name);
    if (already) {
      toast('本视图已经全部显示');
      return;
    }
    _viewHiddenExtCache.clear();
    _hiddenExtTick++;
    _persistPrefs();
    notifyListeners();
    toast('本视图全部显示（不影响全局设置）');
  }

  /// 「跟随全局」：撤掉本视图全部偏离（全部显示覆盖、种类
  /// 隐藏、格式精细筛选），类型显隐回到全局设置。旧版只清种类
  /// 隐藏且无覆盖时静默早退——格式筛选还在、全部显示毁了全局，
  /// 用户点了纹丝不动。现无论状态都给反馈，状态经
  /// [viewFollowsGlobal] 在页脚按钮上可见。
  void clearViewKindOverride() {
    final hadShowAll = viewShowAllKinds.remove(view.name);
    final hadView = viewHiddenKinds.remove(view.name) != null;
    final hadExts = filterExts.isNotEmpty;
    filterExts.clear();
    if (!hadShowAll && !hadView && !hadExts) {
      toast('本视图已在跟随全局');
      return;
    }
    _viewHiddenExtCache.clear();
    _hiddenExtTick++;
    _persistPrefs();
    notifyListeners();
    toast('已跟随全局类型设置');
  }

  /* ---------------- 关注度 ---------------- */

  AttentionScorer get _scorer => AttentionScorer(
        viewCounts: viewCounts,
        detailSeen: detailSeen,
        recent: recent,
        favorites: favorites,
      );

  /// 每个目录里有多少文件。素材包（一个目录几百张小图）靠这个识别。
  Map<String, int> get _fanout {
    if (_dirFanout.isNotEmpty) return _dirFanout;
    final map = <String, int>{};
    for (final i in items) {
      map[i.dir] = (map[i.dir] ?? 0) + 1;
    }
    _dirFanout = map;
    return map;
  }

  /// 一条文件的关注度。缓存按 rel 存，数据变化或手动判定时整体失效。
  Attention attentionOf(MediaItem i) {
    final manual = attentionOverrides[i.rel];
    if (manual == 'keep') return const Attention(100, ['你手动标记为关注']);
    if (manual == 'mute') return const Attention(0, ['你手动标记为不关注']);
    final cached = _attnCache[i.rel];
    if (cached != null) return cached;
    final a = _scorer.score(i, _fanout[i.dir] ?? 0);
    _attnCache[i.rel] = a;
    return a;
  }

  int get attentionCutHere => viewAttentionCut[view.name] ?? 0;

  /// 关注度那一套（隐藏 / 沉底）只对「筛选性」页面成立：智能首页、三个
  /// 中心这类地方，「把我大概不想看的沉下去」是真整理。而「这台电脑 /
  /// 某个盘 / 某个文件夹 / 全部文件」是全景入口——用户点进去就是要看那里
  /// 到底有什么，再按关注度藏掉大半，界面上就等于「E 盘只有 1641 个文件」。
  bool get attentionScopedPage =>
      page != devicePage &&
      page != 'all' &&
      !page.startsWith('drive:') &&
      !page.startsWith('source:');

  /// 这条文件在当前视图里是否被关注度隐藏。
  bool isAttentionHidden(MediaItem i) {
    if (!attentionScopedPage) return false;
    final cut = attentionCutHere;
    if (cut <= 0) return false;
    final manual = attentionOverrides[i.rel];
    if (manual == 'keep') return false;
    if (manual == 'mute') return true;
    return attentionOf(i).score < cut;
  }

  /// 当前视图里低于低关注线、但还没被藏起来的条数（用来问用户）。
  int get lowAttentionInView => _attnLowInView;

  /// 当前视图里被藏起来的条数（显示隐藏关闭时）。
  int get attentionHiddenCount => _attnHiddenInView;

  void _bumpAttn() {
    _attnVersion++;
    _attnCache.clear();
    // 「低关注 · 待整理」是关注度算出来的集合，手动判定后要跟着重算。
    _collectionsVersion = -1;
    // 关注度决定沉底顺序，缓存里那几份结果跟着作废。
    _viewCache.clear();
    _persistPrefs();
  }

  void setAttentionCut(int value) {
    final v = value.clamp(0, 100);
    if (v == 0) {
      viewAttentionCut.remove(view.name);
    } else {
      viewAttentionCut[view.name] = v;
    }
    attentionAsked.add(view.name);
    _bumpAttn();
    notifyListeners();
  }

  /// 把当前视图的阈值套到所有视图（用户说「以后都这样」）。
  void applyAttentionCutToAllViews() {
    final v = attentionCutHere;
    for (final view in LibraryView.values) {
      if (v == 0) {
        viewAttentionCut.remove(view.name);
      } else {
        viewAttentionCut[view.name] = v;
      }
      attentionAsked.add(view.name);
    }
    _bumpAttn();
    notifyListeners();
    toast(v == 0 ? '所有视图都只降权，不隐藏' : '所有视图都会隐藏关注度低于 $v 的文件');
  }

  /// 手动判定：'keep' 关注 / 'mute' 不关注 / null 交回自动打分。
  void setAttentionOverride(MediaItem i, String? mode) {
    if (mode == null) {
      attentionOverrides.remove(i.rel);
    } else {
      attentionOverrides[i.rel] = mode;
    }
    _bumpAttn();
    notifyListeners();
    toast(mode == 'mute'
        ? '已标记不关注 · 所有视图里都会按隐藏处理'
        : mode == 'keep'
            ? '已标记关注 · 任何视图都不会藏它'
            : '已交回自动判断');
  }

  void toggleAttentionShown() {
    attentionShowHidden = !attentionShowHidden;
    _persistPrefs();
    notifyListeners();
    toast(attentionShowHidden ? '正在显示被关注度隐藏的文件' : '已重新隐藏低关注度文件');
  }

  void toggleAttentionSink() {
    attentionSink = !attentionSink;
    _bumpAttn();
    notifyListeners();
  }

  /// 用户对「要不要在本视图隐藏低关注度文件」的回答。
  void answerAttentionOffer(bool hide) {
    final v = attnOfferView ?? view.name;
    if (hide) {
      viewAttentionCut[v] = kAttentionLow;
    } else {
      viewAttentionCut.remove(v);
    }
    attentionAsked.add(v);
    attnOfferView = null;
    _offerPage = null;
    _bumpAttn();
    notifyListeners();
    final label = LibraryView.values
        .firstWhere((e) => e.name == v, orElse: () => view)
        .label;
    toast(hide ? '「$label」已隐藏低关注度文件，可随时在关注度菜单里调回来' : '「$label」只降权不隐藏');
  }

  /// 这次先不决定：本次会话不再追问，下次打开再问一次。
  void dismissAttentionOffer() {
    if (attnOfferView != null) _offerDismissed.add(attnOfferView!);
    attnOfferView = null;
    _offerPage = null;
    notifyListeners();
  }

  final Set<String> _offerDismissed = {};

  /* ---------------- 不关注目录（展示层，同样不写索引） ----------------
     规则命中的文件照样进索引、照样参与计数和搜索，只是默认沉到末尾。
     这是「一次性判定」：规则不变，结果就稳定，不随时间或访问频次漂移。
     与关注度的分工：关注度管「这条文件值不值得看」，这里管「这个目录整体
     不是我的东西」——后者不该靠打分去猜。 */
  List<MuteRule> muteRules = defaultMuteRules();
  bool muteSink = true; // 命中的文件沉到列表末尾；关掉就是原地平铺
  final Map<String, String?> _muteByDir = {};
  int _muteVersion = 0;
  int _mutedInView = 0;

  /// 这条文件属于哪个被静默的规则（null = 正常文件）。
  ///
  /// 两级：先按目录判（结果按目录缓存，18.9 万文件落在几万个目录里，判定
  /// 一次就够），目录没命中再看文件名规则。文件名规则只能逐条判，所以没有
  /// 任何一条启用时直接跳过——不给普通用户加这笔开销。
  String? muteRuleOf(MediaItem i) {
    _ensureRuleBuckets();
    final d = i.dir;
    String? hit;
    if (d.isEmpty) {
      hit = matchMuteRule(_dirRules, i.rel);
    } else if (_muteByDir.containsKey(d)) {
      hit = _muteByDir[d];
    } else {
      hit = matchMuteRule(_dirRules, d);
      _muteByDir[d] = hit;
    }
    if (hit != null) return hit;
    if (_nameRules.isEmpty) return null;
    return matchMuteRule(_nameRules, i.name);
  }

  List<MuteRule> _dirRules = const [];
  List<MuteRule> _nameRules = const [];
  int _bucketVersion = -1;

  void _ensureRuleBuckets() {
    if (_bucketVersion == _muteVersion) return;
    _dirRules = muteRules.where((r) => !r.byName && r.enabled).toList();
    _nameRules = muteRules.where((r) => r.byName && r.enabled).toList();
    _bucketVersion = _muteVersion;
  }

  bool isMuted(MediaItem i) => muteRuleOf(i) != null;

  /// 当前视图匹配到的文件里，有多少条落在不关注目录。
  int get mutedInView => _mutedInView;

  int _mutedTotalCache = -1;
  int _mutedTotalValue = 0;
  bool _muteStatsPending = false;

  /// 全库被静默的条数。索引总数不减，这里只是把其中多少项标出来。
  ///
  /// **取数时不再扫全库。** 这一遍是 17.5 万次目录规则匹配，实测 0.7–1.0 秒。
  /// 它原来挂在首页 build 里，冷启动展开侧栏那一帧就是这么被顶到 2 秒的
  /// （门禁 F4 的 B6：STALL 1045ms，紧随其后的帧 wait=2359ms）。
  /// 改成取数只读上一次算好的数，统计交给 [_scheduleMuteStats] 分片跑：
  /// 这个数目只是脚注，晚一两帧出现没人等它，但少掉的那一秒是实打实的。
  int get mutedTotal {
    if (_mutedTotalCache == _muteVersion) return _mutedTotalValue;
    _scheduleMuteStats();
    return _mutedTotalValue;
  }

  Map<String, int> _mutedByRuleCache = const {};
  int _mutedByRuleVersion = -1;

  /// 每条规则各命中多少项（设置页按规则列出来，可逐条关掉）。
  Map<String, int> get mutedByRule {
    if (_mutedByRuleVersion == _muteVersion) return _mutedByRuleCache;
    _scheduleMuteStats();
    return _mutedByRuleCache;
  }

  /// 全库静默统计：分片跑、每片让出，绝不落在帧里。版本变了就作废重排。
  void _scheduleMuteStats() {
    if (_muteStatsPending) return;
    final atVersion = _muteVersion;
    final rules = List<MuteRule>.of(muteRules);
    _muteStatsPending = true;
    // 先把每条规则的骨架交出去：设置页按规则逐行列出，不能因为没算完就少一行。
    _mutedByRuleCache = {for (final r in rules) r.id: 0};
    tracePhaseAsync('mute', () => _computeMuteStats(atVersion, rules));
  }

  Future<void> _computeMuteStats(int atVersion, List<MuteRule> rules) async {
    // 这一让很关键：别让第一片正好落在触发取数的那一帧里。
    await _viewBreath();
    if (atVersion != _muteVersion) {
      _restartMuteStats();
      return;
    }
    // 统计期间索引可能还在并入，走一份快照，避免分片之间被改到。
    final snapshot = List<MediaItem>.of(items);
    final map = <String, int>{for (final r in rules) r.id: 0};
    var total = 0;
    // 按时间片让出（`Timer(1ms)` 实际睡 15.6ms，20 万条按条数切就是近百次
    // 让出、一秒多的白等）。
    final slice = Stopwatch()..start();
    var tick = 0;
    for (var index = 0; index < snapshot.length; index++) {
      final id = muteRuleOf(snapshot[index]);
      if (id != null) {
        map[id] = (map[id] ?? 0) + 1;
        total++;
      }
      if ((++tick & 1023) == 0 && slice.elapsedMilliseconds >= 6) {
        await _viewBreath();
        slice.reset();
        if (atVersion != _muteVersion) {
          // 规则或索引变了：这次结果作废，立刻按新版本重排。
          _restartMuteStats();
          return;
        }
      }
    }
    _mutedByRuleCache = map;
    _mutedByRuleVersion = atVersion;
    // 设置页会同帧读分组和总数，一次统计落下两份缓存。
    _mutedTotalValue = total;
    _mutedTotalCache = atVersion;
    _muteStatsPending = false;
    if (hasListeners) notifyListeners();
  }

  /// 作废当前统计并按最新版本重排一次：闸门交还，下一轮自己去跑。
  void _restartMuteStats() {
    _muteStatsPending = false;
    _scheduleMuteStats();
  }

  void _bumpMute() {
    _muteVersion++;
    _muteByDir.clear();
    _mutedTotalCache = -1;
    _mutedByRuleVersion = -1;
    // 命中项变了 → 沉底顺序变了 → 缓存里那几份结果作废。
    _viewCache.clear();
    _persistPrefs();
  }

  void toggleMuteRule(String id) {
    for (final r in muteRules) {
      if (r.id != id) continue;
      r.enabled = !r.enabled;
      _bumpMute();
      notifyListeners();
      toast(r.enabled ? '「${r.label}」已设为不关注' : '「${r.label}」已恢复为普通目录');
      return;
    }
  }

  void removeMuteRule(String id) {
    final before = muteRules.length;
    muteRules = muteRules.where((r) => r.id != id).toList();
    if (muteRules.length == before) return;
    _bumpMute();
    notifyListeners();
    toast('规则已删除，那个目录的文件已回到默认位置');
  }

  void resetMuteRules() {
    muteRules = defaultMuteRules();
    _bumpMute();
    notifyListeners();
    toast('已恢复默认的不关注目录');
  }

  /// 新增一条自定义规则。片段可含 glob（`*` `?`），大小写不敏感。
  ///
  /// 只加规则、不删文件——这是这套机制的前提：文件全都还在索引里。
  bool addMuteRule(String pattern, {bool byName = false}) {
    final p = pattern.trim().toLowerCase().replaceAll('\\', '/');
    if (p.isEmpty) return false;
    for (final r in muteRules) {
      if (r.byName == byName && r.needles.length == 1 && r.needles.first == p) {
        toast('这条规则已经有了');
        return false;
      }
    }
    final id =
        'user-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
    muteRules = [
      ...muteRules,
      MuteRule(
        id: id,
        label: pattern.trim(),
        needles: [p],
        scope: byName ? MuteScope.name : MuteScope.dir,
      ),
    ];
    _bumpMute();
    notifyListeners();
    final n = mutedByRule[id] ?? 0;
    toast('已加入不关注：${pattern.trim()} · 命中 $n 项');
    return true;
  }

  /// 沉底开关：关掉后这批文件回到正常排序里，用于核对「它们确实还在」。
  void toggleMuteSink() {
    muteSink = !muteSink;
    _bumpMute();
    notifyListeners();
    toast(muteSink ? '不关注目录已沉到列表末尾' : '不关注目录已回到正常排序');
  }

  /// 真正讲「视图」的页面：询问卡片只在这些页面上出现。
  bool get isLibraryPage => !const {
        'recap',
        'favorites',
        'recent',
        'settings',
        'collections'
      }.contains(page);

  /// 询问卡只在「提问时的那个页面」显示；切走就收起来，回来还能再答。
  String? _offerPage;
  bool get attentionOfferVisible =>
      attnOfferView != null && isLibraryPage && _offerPage == page;

  void _maybeOfferAttention(int lowCount) {
    _attnLowInView = lowCount;
    // 上一页没答的问题，换页后就作废，别让它挡住新页面的询问。
    if (attnOfferView != null && _offerPage != page) {
      attnOfferView = null;
      _offerPage = null;
    }
    if (attnOfferView != null) return;
    if (lowCount <= 0) return;
    // 只在真正讲「视图」的页面上询问：智能首页、收藏、最近这些页面的分组
    // 不是用户理解的那个视图，问了只会让人困惑。
    if (!isLibraryPage) return;
    if (attentionCutHere > 0) return;
    if (attentionAsked.contains(view.name)) return;
    if (_offerDismissed.contains(view.name)) return;
    attnOfferView = view.name;
    _offerPage = page;
  }

  // ---- collections / classification state ----
  List<ManualCollection> manualCollections = [];
  List<UserCategory> userCategories = [];
  Map<String, bool> smartPinned = {};
  Map<String, bool> smartHidden = {};
  final Set<String> _dismissed = {};
  final Set<String> _confirmed = {};
  final Map<String, List<Classification>> _classCache = {};

  // ---- activity (behavior aggregation, PRD §11 / §15.1) ----
  Map<String, int> viewCounts = {}; // rel -> opens
  Map<String, int> categoryViews = {}; // kind.category -> opens
  Map<String, int> collectionViews = {}; // collection id -> opens

  /// 「最近查看」：在信息面板/详情里看过它（选中即打开面板）。与 `recent`
  /// （真正打开过大图预览）是两件事，用户要分开看。
  Map<String, int> detailSeen = {}; // rel -> ts
  String recentMode = 'viewed'; // viewed = 最近查看, previewed = 最近预览

  final Set<String> selected = {};

  /// 选中项的对象快照：id → 条目，跟 [selected] 同步维护。
  ///
  /// 为什么不能「要用的时候扫一遍 items」：库里有十几万条，信息面板每换一次
  /// 选中都要算两件事——「最后选中的那一条」和「已选 N 个 · 合计多少」。
  /// 以前这两件各扫一遍全库，实测让「选中」这一帧固定多出 **150–215ms**
  /// （S7 连续开预览、S8 回写后刷新都红在这一帧上，而所有组件 build 合计 0：
  /// 因为它花在 build 里但没被任何 buildSpan 包住）。现在按选中集合算，
  /// 成本只跟选中个数有关。
  final Map<String, MediaItem> _selectedItems = {};

  /// 选中项合计体积（O(选中数)）。
  int get selectedBytes {
    var sum = 0;
    for (final it in _selectedItems.values) {
      sum += it.size;
    }
    return sum;
  }

  String? anchorId;

  /// 信息面板自己的一条后退栈。
  ///
  /// 面板里的「同目录 / 相似」是把视线从这个文件挪到邻居文件上，不是要把
  /// 界面推进预览器；所以跳过去只换面板内容，但换完必须能退回来。
  final List<MediaItem> inspectorBack = [];
  bool _keepInspectorHistory = false;

  bool scanning = false;
  String scanNote = '';

  // ---- local index service (desktop File Access Layer) ----
  bool localOnline = false;
  bool localScanning = false;
  bool localPaused = false;
  String localNote = '';
  int localTotal = 0;
  int localLoaded = 0;
  bool driveLoadBusy = false;
  String driveLoadNote = '';

  /// 资源紧张警告（不阻止索引）：总量超 50 万，或扫描中条目快速增长。
  bool resourceTight = false;
  int _lastTotalSample = 0;
  DateTime? _lastTotalAt;

  void _sampleLocalTotal(int total, {required bool scanning}) {
    final now = DateTime.now();
    var rapid = false;
    final lastAt = _lastTotalAt;
    if (scanning && lastAt != null && total > _lastTotalSample) {
      final secs = now.difference(lastAt).inMilliseconds / 1000;
      if (secs > 0 && (total - _lastTotalSample) / secs * 60 > 20000) {
        rapid = true;
      }
    }
    _lastTotalSample = total;
    _lastTotalAt = now;
    resourceTight = total > 500000 || rapid;
  }

  String localPlatform = '';
  bool _localLoadInFlight = false;
  bool _localRefreshQueued = false;

  /// 上一次 [refreshLocal] 是否失败。补全重试据此决定「要不要退回原 limit」。
  int _localGeneration = 0;
  int _searchGeneration = 0;
  int _localLimit = _initialLocalLimit();

  /// 索引载入量的来源。
  ///
  /// **默认全量（0 = 不限）**。以前默认 8000，再靠 `_scheduleLocalTopUp` 在
  /// 首屏之后静默补齐全量——那套「先给一部分、后台悄悄补齐」的语义正是
  /// 「切到 D 盘是空的、计数停在 8000」的来源。现在一个 scope 要么完整就绪，
  /// 要么就是加载态，中间不给半成品。`?limit=N` 只留给压测。
  static int _initialLocalLimit() {
    // Windows 桌面：命令行 --limit=N 优先，其次是环境变量 MEDIARY_LIMIT，
    // 最后才是 Uri.queryParameters（web / demo mode）。默认 3000 够首屏 Masonry
    // 视图铺开（~40 行 × 7 列），不会让 fetchIndex 在 gate 里卡 28 秒。
    try {
      for (final arg in Platform.executableArguments) {
        if (arg.startsWith('--limit=')) {
          final v = arg.substring('--limit='.length);
          if (v == 'all') return 0;
          final n = int.tryParse(v);
          if (n != null && n > 0) return n;
        }
      }
    } catch (_) {}
    final env = Platform.environment['MEDIARY_LIMIT'];
    if (env != null) {
      if (env == 'all') return 0;
      final n = int.tryParse(env);
      if (n != null && n > 0) return n;
    }
    final raw = Uri.base.queryParameters['limit'];
    if (raw == 'all') return 0;
    final n = int.tryParse(raw ?? '');
    return (n != null && n > 0) ? n : 0; // 默认全量：5000 切片会把排在后面的带音轨视频等整类吞掉
  }

  /* ---------------- 存储源 = scope ----------------
     索引的单位是「存储源」：一块盘、一个 U 盘、一个映射网络盘，将来还有
     iCloud / 云盘 / 存储桶 / NAS / S3 / FTP。启动只做两件事：读落盘的索引、
     校验存储源是否还在。条目载入后一趟按盘分区（[_byDrive]），侧栏每个
     存储源的数字直接拿这一份的数。构视图不吃分区：它把整库送给后台、按
     页面规则（`drive:C` / `path:C:/…`）过滤——分区与它版本相同却大小不同，
     交给同一个镜子会下标错位。 */

  /// 用户登记过的存储源。侧栏「存储源」这一栏的唯一来源。
  List<StorageSource> storageSources = [];

  /// 用户明确移除过的盘符墓碑：在线盘自动收编时跳过，不自动复活；
  /// 用户再手动添加/载入时清除。没有它，移除的盘下一轮轮询就回来，
  /// 或者以旧「扫描范围」残余行在设置页露头。
  Set<String> removedSourceLetters = {};

  /// 每个盘此刻是否在线。启动校验一次，之后低频轮询刷新（插盘 / 拔盘）。
  Map<String, bool> driveOnline = {};

  /// 服务报的每盘上次索引时间（null = 从没索引过）。
  Map<String, String?> driveScannedAt = {};

  /// 服务端缓冲区溢出标脏的盘：需要一次整盘增量（重活，走许可条）。
  Set<String> driveStale = {};

  /// 索引里出现过的盘符（可以添加的候选）。
  Set<String> driveIndexedLetters = {};

  /// 服务报的卷类型（`fixed` / `removable` / `remote` …），盘符 → 类型。
  Map<String, String> driveKinds = {};

  /// 服务报的卷标，盘符 → 卷标。
  Map<String, String> driveLabels = {};

  /// 全库条目按盘分好的一份。侧栏的每盘数字用它，数据版本不变直接复用。
  Map<String, List<MediaItem>> _byDrive = const {};
  int _byDriveVersion = -1;

  /// 当前页面的盘级 scope：`drive:C` / `path:C:/...` 落在 C 盘，其余页面
  /// （整机入口、中心、集合…）= null，表示所有盘。
  String? get scopeDrive {
    if (page.startsWith('drive:')) {
      final d = page.substring(6).toUpperCase();
      return d.isEmpty ? null : d;
    }
    if (page.startsWith('path:')) {
      final p = page.substring(5);
      if (p.length >= 2 && p[1] == ':') return p.substring(0, 1).toUpperCase();
    }
    return null;
  }

  /// 某个盘符对应的存储源（没有登记过就是 null）。
  StorageSource? storageSourceForLetter(String letter) {
    final d = letter.toUpperCase();
    for (final s in storageSources) {
      if (s.isLocal && s.letter == d) return s;
    }
    return null;
  }

  /// 某个盘此刻在不在线（没探过按在线，别把没探过的盘先判死）。
  bool isDriveOnline(String letter) =>
      driveOnline[letter.toUpperCase()] ?? true;

  /// 按盘分区的结果：数据版本不变就直接复用。
  Map<String, List<MediaItem>> get drivePartitions {
    if (_byDriveVersion == _version) return _byDrive;
    final map = <String, List<MediaItem>>{};
    for (final i in items) {
      final d = driveOf(i);
      if (d == null) continue;
      (map[d] ??= <MediaItem>[]).add(i);
    }
    _byDrive = map;
    _byDriveVersion = _version;
    return map;
  }

  /// 一个存储源此刻能不能读。本地载体看盘是否在线；远程载体看是否已接通。
  bool isSourceOnline(StorageSource s) {
    if (!s.isLocal) return s.connected;
    if (s.letter.isEmpty) return false;
    return isDriveOnline(s.letter);
  }

  /// 当前 scope 是否离线。离线要如实呈现，不是「空库」，更不是加载态。
  bool get scopeOffline {
    final d = scopeDrive;
    return d != null && !isDriveOnline(d);
  }

  /// 添加存储源的入口由 Shell 注入（对话框需要 BuildContext）。
  /// 首页空态、设置页、文件夹视图都通过 [requestAddStorageSource] 调它。
  VoidCallback? onAddStorageSource;
  void requestAddStorageSource() => onAddStorageSource?.call();

  /// 索引还在载入（应用刚起 / 刚重连）。这是除「切 scope」之外唯一还会出
  /// 加载态的时刻——数据还没完整就绪，说什么都只能先说「在整理」。
  bool get indexLoading => items.isEmpty && (_localLoadInFlight || localOnline);

  final List<String> _toasts = [];
  void toast(String message) {
    _toasts.add(message);
    notifyListeners();
  }

  List<String> takeToasts() {
    if (_toasts.isEmpty) return const [];
    final out = List<String>.from(_toasts);
    _toasts.clear();
    return out;
  }

  /// Public repaint hook for background tasks that update state directly
  /// (local index progress) instead of going through a setter.
  /// 每秒被通知多少次。静止界面里它应该接近 0；如果它跟着帧数一起涨，
  /// 说明有东西在按帧触发布局（那是「空载 165 fps」的典型成因）。
  static int notifyTicks = 0;

  void notify() {
    notifyTicks++;
    notifyListeners();
  }

  /* ---------------- derived-data cache ----------------
     Filtering / counting / collections used to re-scan up to 60k items on every
     rebuild — and, worse, on every selection click, because the old version
     counter was bumped by plain notifyListeners. Following the mainstream
     phone-gallery practice (只有数据变了才重算，UI 状态不碰数据缓存), the
     counter now moves only on real data changes via [_touchData]. Selecting /
     hovering / toasts rebuild widgets but reuse every cached list. */
  int _version = 0;

  /// 数据版本号。只随真实数据变化（[_touchData]）走，选卡片、悬停都不动。
  ///
  /// 页面里的「从全库挑几条」这类派生结果可以直接拿它当缓存键：同一版数据
  /// 反复重建时就该命中，不必每次再从 18 万条里扫一遍。
  int get dataVersion => _version;

  int _countsVersion = -1;

  /// scope 的世代号：切盘 +1。计数缓存按「数据版本 + scope 世代」失效，
  /// 于是切盘后第一屏的数字是这一份的，切回来还能命中。
  int _scopeEpoch = 0;
  int _countsEpoch = -1;
  Map<String, int> _countsCache = const {};
  List<GallerySection>? _sectionsCache;
  String _sectionsKey = '';
  int _collectionsVersion = -1;
  List<CollectionView>? _collectionsVisible;
  List<CollectionView>? _collectionsAll;
  int _groupCountsVersion = -1;
  final Map<String, Map<MediaGroup, int>> _groupCountsCache = {};
  int _similarVersion = -1;
  List<SimilarCluster> _similarCache = const [];

  /* ---------------- cooperative view pipeline ----------------
     Flutter Web 的绘制与 Dart 逻辑共用 UI isolate。任何在 build 里同步完成的
     全库过滤 / 排序 / 集合构建，都会直接表现为点击后卡死。这里把页面计算
     改成可取消的协作式任务：每 128–256 项让出一次事件循环，先画骨架屏，
     再提交结果；滚动时只增量展开下一批，不一次性构造整个大分类。 */
  static const int _firstBatch = 120;

  /// 后续每批条数。
  ///
  /// 整段提交意味着这一批要在一帧里全部参与布局（瀑布流得先量出总高才知道
  /// `maxScrollExtent`）。60 条一次落地实测单帧 build 280–310ms，离门禁 400ms
  /// 只剩一层纸；48 条约 240ms，而一批 48 张 ≈3,800px 仍大于一次甩轮的 2,880px，
  /// 跟手不吃亏。
  static const int _nextBatch = 48;

  /// 一批 120 条**整段提交**：先亮状态条，确认这批就绪，再一次性放行。
  ///
  /// 旧做法是每帧 10 条地往外长，总高跟着卡片一点点爬、滚动条一起爬。问题
  /// 是加载过程中滚动范围一直在变：滚轮压在底部时 `pointerScroll` 会按当时
  /// 的 `maxScrollExtent` 反复夹掉位移，滚动条也在跳。现在改成一次交易——
  /// 提示条先出现（「正在加载 · 已显示 240 / 8000」），这批备齐之后整段提交，
  /// 提交那一帧滚动范围与滚动条高度一起长到位；加载期间新区域不放开滚动。
  static const Duration _commitHold = Duration(milliseconds: 150);

  /// 滚轮正压在底部时的提交等待（比 [_commitHold] 短一截）：这时候用户手上
  /// 正推着滚轮，等太久会被读成「滚不动」。
  static const Duration _commitHoldHot = Duration(milliseconds: 80);
  DateTime _wheelDemandAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool get _wheelHot =>
      DateTime.now().difference(_wheelDemandAt).inMilliseconds < 400;
  int _viewGeneration = 0;
  String _viewKey = '';

  /// 上一次任务的「身份」：页面 + 查询 + 视图。同一身份下的重算是刷新，
  /// 不能先把旧结果清空——清空会把整棵滚动视图换成骨架屏，ScrollPosition
  /// 随之销毁，用户就被弹回顶端。身份变了才是真正的换页。
  String _viewIdentity = '';
  List<MediaItem> _viewAll = const [];
  List<MediaItem> _viewVisible = const [];
  int _viewLimit = _firstBatch;
  int _viewScanned = 0;
  int _viewMatched = 0;
  bool _viewLoading = false;
  DateTime _lastReveal = DateTime.fromMillisecondsSinceEpoch(0);

  /// 最近一次窗口尺寸变化。只记时间，不 notify —— 它只用来给增量加载设一道
  /// 「手还在动就先别长」的闸。
  DateTime _resizeAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// Shell 在 build 里发现窗口尺寸变了就调这里。
  void noteResize() => _resizeAt = DateTime.now();

  /// 手还在改尺寸（拖面板 / 拖窗口）的 120ms 窗口。
  ///
  /// 虚拟网格据此把「几何重算」推迟到停手之后：拖面板时宽度一帧一变，
  /// 每变一次都起一份后台排布，用户看到的是重排追不上手、卡在原地。
  /// 拖动期间维持旧布局（只是视口宽窄变了），停手一次性排准。
  bool get resizing =>
      DateTime.now().difference(_resizeAt).inMilliseconds < 120;

  /// 构视图当前走到哪一步。界面据此决定「该显示骨架、还是显示上次的结果」，
  /// 也供取证通道读一行 `stage=…`。
  String _viewStage = 'idle';
  String get viewStage => _viewStage;

  /* ---------------- 视图结果缓存 ----------------
     18.9 万条扫一遍 + 归并排序，在这台机器上约 0.7–1.5 秒。用户切页的
     真实习惯是「点错了立刻退回来」「在几个盘之间来回看」——同一个 key 一天
     要被重算几十次，这是纯浪费。

     缓存的是**匹配后的列表引用**（不是文件数据的拷贝），一项 8 字节指针，
     17 万条约 1.4MB。但「几 MB」只是表面账：被缓存钉住的旧列表连带它引用
     的整片 MediaItem 都进不了老年代回收，长时间跑下来堆越来越碎。全量门禁
     里曾经表现成 E3 那一帧 build 5.1 秒（单独跑只要 200ms）。

     所以只留 2 个。真实习惯是「在相邻两个盘之间来回看」，2 个已经覆盖；
     第 3 个 key 的收益远小于它带来的堆压力。

     失效只认数据版本（`_version` / `_attnVersion` / `_muteVersion` 已经在
     key 里，命中前必然对得上）；页面、筛选、排序只是 key 的不同取值，
     不清空——清了就等于把「切回来」这个最该被救的场景一起清了。 */
  /// 视图结果缓存上限。
  ///
  /// 4 → 2 是担心「钉住四份旧列表」把堆压上去；实测 2 又太紧：时间轴 ↔ 列表
  /// 来回切一次就把另一份挤掉了。3 是能容下「主视图 + 一个对照视图 + 一个
  /// 刚离开的视图」的最小值。
  static const int _viewCacheLimit = 3;
  final Map<String, _ViewResult> _viewCache = <String, _ViewResult>{};

  /// 最近一次落定的 [_viewAll] 的 rel → 下标。预览打开时要在十几万项里
  /// 找到「用户点的那一个」，线性扫一遍要几十毫秒，点下去就卡一下。
  Map<String, int> _relIndex = const {};
  int get viewCacheHits => _viewCacheHits;
  int _viewCacheHits = 0;

  /// 正在分帧展开一批（见 [_revealStep]）。展开期间不再接受新的展开请求：
  /// `hasMoreItems` 在这段时间里仍为真，没有这道闸门，滚到底会一路叠批。
  bool _revealing = false;
  int _revealTarget = 0;

  /// 每次请求加载的序号：回调只认最新一次，作废的那次不许改状态。
  int _revealSeq = 0;

  /// 提示条通知是否已经排到帧后（一次加载只排一个）。
  bool _pendingPoked = false;

  /// 正在等一批提交（=提示条应该显示「正在加载」而不是「已载入」）。
  bool get viewPending => _revealing;

  /* ---------------- 滚动位置记忆 ----------------
     每个「页面 × 视图」记一个偏移量，写进 localStorage。切视图、切页面、
     重新加载都不再从头开始；滚动条也不再依赖浏览器默认滚动条。 */
  static const String _scrollKey = 'mediary.scroll.v1';
  final Map<String, double> scrollOffsets = {};
  DateTime _scrollSavedAt = DateTime.fromMillisecondsSinceEpoch(0);
  String _scrollDirtyKey = '';
  double _scrollDirtyValue = 0;

  /// 页面 + 视图，构成一个独立的滚动槽位。
  String get scrollKey => '$page|${view.name}';

  double scrollOffsetOf(String key) => scrollOffsets[key] ?? 0;

  /// 记录滚动位置。高频调用，只在内容真的变化时写盘（≥400ms 一次）。
  ///
  /// 手还在动的时候不写：一次落盘是「整表 JSON 编码 + 同步写 prefs.json」，
  /// 金额不大，但正好落在拖动帧上就是一次可感知的顿挫。改为交互结束
  /// 400ms 后补写一次，位置一样不会丢（[flushScroll] 还会兜底）。
  void rememberScroll(String key, double value) {
    if (!value.isFinite) return;
    scrollOffsets[key] = value;
    _scrollDirtyKey = key;
    _scrollDirtyValue = value;
    final now = DateTime.now();
    if (now.difference(_scrollSavedAt).inMilliseconds < 400) return;
    if (TaskScheduler.instance.interacting) {
      _persistScrollSoon();
      return;
    }
    _scrollSavedAt = now;
    _persistScroll();
  }

  Timer? _scrollPersistTimer;

  void _persistScrollSoon() {
    _scrollPersistTimer?.cancel();
    _scrollPersistTimer = Timer(const Duration(milliseconds: 400), () {
      _scrollPersistTimer = null;
      if (_scrollDirtyKey.isEmpty) return;
      _scrollSavedAt = DateTime.now();
      _persistScroll();
    });
  }

  void flushScroll() {
    if (_scrollDirtyKey.isEmpty) return;
    _scrollPersistTimer?.cancel();
    _scrollPersistTimer = null;
    _persistScroll();
  }

  void _persistScroll() {
    _scrollDirtyKey = '';
    lsSet(_scrollKey, jsonEncode(scrollOffsets));
  }

  /// 回到顶部（换筛选、点「全部」这类明确动作才用）。
  int _scrollResetTick = 0;
  int get scrollResetTick => _scrollResetTick;
  void resetScroll(String key) {
    scrollOffsets.remove(key);
    _persistScroll();
    _scrollResetTick++;
    notifyListeners();
  }

  bool get viewLoading => _viewLoading;
  int get viewScanned => _viewScanned;
  int get viewMatched => _viewMatched;
  int get viewSourceTotal => items.length;
  int get filteredTotal => _viewAll.length;
  int get filteredLoaded => _viewVisible.length;

  /// 每成功把下一批放进可见列表就自增一次。
  ///
  /// 展开本身是同步的（数据早就在内存里），用户看不到任何动作；界面据此
  /// 闪一条「正在载入」提示，让「滚轮到底 → 有新内容」这件事有反馈。
  final ValueNotifier<int> viewBatchSignal = ValueNotifier<int>(0);
  bool get hasMoreItems =>
      !_viewLoading && _viewVisible.length < _viewAll.length;

  /// 当前页面是不是「文件流」——即会一批批展开列表的那些视图。
  ///
  /// 智能首页是模块墙、内容集合是封面墙、设置与重复图片各有自己的节奏，
  /// 它们都不吃 [_viewVisible] 的批量上限，底栏也就不该报「显示 120 / 已匹配」。
  bool get isFileStream =>
      !const {'recap', 'collections', 'settings', 'dups'}.contains(page);

  /// 进度只在「还在整理」时有意义。整理完了就是 100%——
  /// 索引是分批灌进来的，较早跑完的构视图 `_viewScanned` 会停在当时
  /// 的条数上，硬除以后来的总量会报出「已完成但 4%」这种自相矛盾的读数。
  double get viewProgress {
    if (_viewStage == 'done' || _viewStage == 'idle') return 1;
    return items.isEmpty ? 1 : (_viewScanned / items.length).clamp(0, 1);
  }

  /* 时间轴要的是「每天有多少」，不是「已展开的那一段」。按日分桶只对
     已排序的全集做一次，靠 _viewAll 的身份变化失效，滚动展开不会重算。 */
  List<MediaItem>? _daySource;
  Map<DateTime, List<MediaItem>> _dayBuckets = const {};

  Map<DateTime, List<MediaItem>> get daysByDate {
    if (identical(_daySource, _viewAll)) return _dayBuckets;
    final map = <DateTime, List<MediaItem>>{};
    // 每天只构造一次 DateTime：Windows 上 `DateTime(y, m, d)` 走本地时区
    // 换算，单次约 80µs（实测 17.2 万次 = 13.7 秒）。先算整数日期键命中去重，
    // 18.9 万条只剩 1200 多个日期真的构造，整段从 5.7 秒回到几十毫秒。
    final byKey = <int, DateTime>{};
    for (final item in _viewAll) {
      final t = item.when;
      final key = t.year * 10000 + t.month * 100 + t.day;
      final day = byKey[key] ??= DateTime(t.year, t.month, t.day);
      (map[day] ??= <MediaItem>[]).add(item);
    }
    _dayBuckets = map;
    _daySource = _viewAll;
    return map;
  }

  bool _countsRunning = false;

  /// 压力测试用：什么时候排的队、什么时候真正开始跑。
  DateTime? _countsScheduledAt;
  DateTime? _countsStartedAt;
  int _collectionsGeneration = 0;
  bool _collectionsRunning = false;
  int _similarGeneration = 0;
  bool _similarRunning = false;
  int _homeVersion = -1;
  List<HomeModule> _homeCache = const [];
  bool _homeRunning = false;
  bool get collectionsLoading =>
      _collectionsRunning ||
      (_collectionsVersion != _version && items.isNotEmpty);
  bool get homeLoading =>
      _homeRunning || (_homeVersion != _version && items.isNotEmpty);

  /// 数据本体变化（文件 / 标签 / 收藏 / 集合 / 派生元数据 / 类型显隐）。
  void _touchData() {
    _version++;
    // 数据变了：目录分布与关注度缓存都要重算。
    _dirFanout = const {};
    _attnCache.clear();
    // 视图结果缓存按 key 里带的版本号本来也不会命中，但旧版本留在 LRU 里
    // 只会白占四个槽位——数据一变就整批丢掉。
    _viewCache.clear();
  }

  /// 派生元数据变化（如网页可展示判定翻转）会改变分组、中心归属与集合封面，
  /// 等价于数据变化。缩略图普通的 aspect 更新不走这里。
  void notifyDerived() {
    _touchData();
    notifyListeners();
  }

  /* ---------------- lifecycle ---------------- */
  void init() {
    final raw = lsGet(_prefsKey);
    if (raw != null) {
      try {
        final map = jsonDecode(raw) as Map<String, dynamic>;
        view = LibraryView.values.firstWhere(
          (v) => v.name == map['view'],
          orElse: () => LibraryView.masonry,
        );
        // 存档恢复只发生在 init（根组件的 initState 里、首帧之前），日志里留
        // 一条，才能把「启动时恢复的视图」和「用户点出来的视图」分开看。
        if (traceEnabled) traceLog('DBG view restore ${view.name}');
        sortId = (map['sort'] as String?) ?? 'modified-desc';
        groupByDay = (map['group'] as bool?) ?? true;
        final savedGroup = map['groupMode'] as String?;
        if (savedGroup != null && kGroupModes.any((g) => g.id == savedGroup)) {
          groupId = savedGroup;
        }
        final savedCenterGroup = map['centerGroupMode'] as String?;
        if (savedCenterGroup == 'default' ||
            (savedCenterGroup != 'center' &&
                savedCenterGroup != 'type' &&
                kGroupModes.any((g) => g.id == savedCenterGroup))) {
          centerGroupId = savedCenterGroup!;
        }
        cropMode = CropMode.values.firstWhere(
          (m) => m.name == map['crop'],
          orElse: () => CropMode.original,
        );
        autoClassify = (map['autoClassify'] as bool?) ?? true;
        autoCollections = (map['autoCollections'] as bool?) ?? true;
        learnPreference = (map['learnPreference'] as bool?) ?? true;
        final hidden = map['moduleHidden'] as Map<String, dynamic>?;
        if (hidden != null)
          moduleHidden = hidden.map((k, v) => MapEntry(k, v == true));
        final order = map['moduleOrder'] as List?;
        if (order != null && order.isNotEmpty)
          moduleOrder = order.cast<String>();
        final hiddenTypesRaw = map['hiddenTypes'] as List?;
        if (hiddenTypesRaw != null) {
          // 存过就以用户的选择为准（含空列表 = 全部展示）。
          hiddenTypes =
              hiddenTypesRaw.cast<String>().map((e) => e.toLowerCase()).toSet();
        }
        // 2026-12-28 业主定：网页类型加入默认隐藏。老存档的 hiddenTypes
        // 会盖过新默认值，一次性补上网页扩展名；补过打标记，之后用户
        // 在设置里打开网页不再被强行藏回。
        if (map['hiddenWebDefaultV1'] != true) {
          hiddenTypes = {...hiddenTypes, ...kWebExts};
          _hiddenWebDefaultV1 = true;
        } else {
          _hiddenWebDefaultV1 = true;
        }
        final hiddenFoldersRaw = map['hiddenFolders'] as List?;
        if (hiddenFoldersRaw != null) {
          hiddenFolders =
              hiddenFoldersRaw.cast<String>().map(normalizeDir).toSet();
        }
        final viewKindsRaw = map['viewKinds'] as Map<String, dynamic>?;
        if (viewKindsRaw != null) {
          viewHiddenKinds = viewKindsRaw.map((k, v) {
            final set = ((v as List?) ?? const []).cast<String>().toSet();
            // v4.7：Markdown 并入「文本」。旧设置里藏的是 markdown，迁移成
            // text，否则升级后已隐藏的 .md 会重新冒出来。
            if (set.remove('markdown')) set.add('text');
            return MapEntry(k, set);
          });
          _hiddenExtTick++;
        }
        final viewShowAllRaw = map['viewShowAll'] as List?;
        if (viewShowAllRaw != null) {
          viewShowAllKinds = viewShowAllRaw.cast<String>().toSet();
          _hiddenExtTick++;
        }
        final rm = map['recentMode'] as String?;
        if (rm == 'viewed' || rm == 'previewed') recentMode = rm!;
        // 视图密度：0 紧凑 / 1 标准 / 2 宽松。旧存档没有这个键就到标准档，
        // 不写迁移代码——它只影响列宽，不影响任何数据。
        final d = map['density'];
        if (d is int && d >= 0 && d <= 2) density = d;
        final us = map['uiScale'];
        if (us is num) uiScale = DisplayScale.clampUi(us.toDouble());
        collectionRows = (map['collectionRows'] as bool?) ?? false;
        final attnRaw = map['attnOverrides'] as Map<String, dynamic>?;
        if (attnRaw != null) {
          attentionOverrides = attnRaw.map((k, v) => MapEntry(k, '$v'));
        }
        final cutRaw = map['attnCut'] as Map<String, dynamic>?;
        if (cutRaw != null) {
          viewAttentionCut =
              cutRaw.map((k, v) => MapEntry(k, (v as num).toInt()));
        }
        attentionSink = (map['attnSink'] as bool?) ?? true;
        attentionShowHidden = (map['attnShow'] as bool?) ?? false;
        final asked = map['attnAsked'] as List?;
        if (asked != null) attentionAsked = asked.cast<String>().toSet();
        // 不关注目录：存过就以存档为准（空数组 = 用户把规则全删了）。
        final muteRaw = map['muteRules'] as List?;
        if (muteRaw != null) {
          final parsed = <MuteRule>[];
          for (final e in muteRaw) {
            if (e is Map) {
              final r = MuteRule.fromJson(e.cast<String, dynamic>());
              if (r != null) parsed.add(r);
            }
          }
          muteRules = parsed;
        }
        muteSink = (map['muteSink'] as bool?) ?? true;
        final sourcesRaw = map['storageSources'] as List?;
        if (sourcesRaw != null) {
          final parsed = <StorageSource>[];
          for (final e in sourcesRaw) {
            if (e is Map) {
              final s = StorageSource.fromJson(e);
              if (s != null) parsed.add(s);
            }
          }
          storageSources = parsed;
          _sourcesSeeded = true;
          final removedRaw = map['removedSourceLetters'] as List?;
          if (removedRaw != null) {
            removedSourceLetters = {
              for (final e in removedRaw)
                if ('$e'.trim().length == 1) '$e'.trim().toUpperCase(),
            };
          }
        } else {
          // 旧存档只有盘符清单（`scopes`）：迁移成「本机磁盘」存储源，
          // 具体是固定盘 / U 盘 / 网络位置，等索引服务报回卷类型后再校正。
          final scopesRaw = map['scopes'] as List?;
          if (scopesRaw != null) {
            storageSources = [
              for (final e in scopesRaw)
                if ('$e'.trim().isNotEmpty)
                  StorageSource.local(
                    letter: '$e',
                    kind: StorageSourceKind.localDisk,
                  ),
            ]..sort((a, b) => a.letter.compareTo(b.letter));
            // 存过清单（哪怕是空的）就以用户的选择为准，不再自动收编索引里的盘。
            _sourcesSeeded = true;
          }
        }
      } catch (_) {}
    }
    final scrollRaw = lsGet(_scrollKey);
    if (scrollRaw != null) {
      try {
        final map = jsonDecode(scrollRaw) as Map<String, dynamic>;
        scrollOffsets
          ..clear()
          ..addAll(map.map((k, v) => MapEntry(k, (v as num).toDouble())));
      } catch (_) {}
    }
    final favRaw = lsGet(_favKey);
    if (favRaw != null) {
      try {
        favorites = (jsonDecode(favRaw) as List).cast<String>().toSet();
      } catch (_) {}
    }
    final tagsRaw = lsGet(_tagsKey);
    if (tagsRaw != null) {
      try {
        final map = jsonDecode(tagsRaw) as Map<String, dynamic>;
        tags = map.map((k, v) => MapEntry(k, (v as List).cast<String>()));
      } catch (_) {}
    }
    final recentRaw = lsGet(_recentKey);
    if (recentRaw != null) {
      try {
        final map = jsonDecode(recentRaw) as Map<String, dynamic>;
        recent = map.map((k, v) => MapEntry(k, (v as num).toInt()));
      } catch (_) {}
    }
    final detailRaw = lsGet(_detailKey);
    if (detailRaw != null) {
      try {
        final map = jsonDecode(detailRaw) as Map<String, dynamic>;
        detailSeen = map.map((k, v) => MapEntry(k, (v as num).toInt()));
      } catch (_) {}
    }
    final colRaw = lsGet(_collectionsKey);
    if (colRaw != null) {
      try {
        final map = jsonDecode(colRaw) as Map<String, dynamic>;
        manualCollections = ((map['manual'] as List?) ?? [])
            .map((e) => ManualCollection.fromJson(e as Map<String, dynamic>))
            .toList();
        smartPinned = ((map['pinned'] as Map?) ?? {})
            .map((k, v) => MapEntry(k as String, v == true));
        smartHidden = ((map['hidden'] as Map?) ?? {})
            .map((k, v) => MapEntry(k as String, v == true));
      } catch (_) {}
    }
    final catRaw = lsGet(_categoriesKey);
    if (catRaw != null) {
      try {
        userCategories = ((jsonDecode(catRaw) as List?) ?? [])
            .map((e) => UserCategory.fromJson(e as Map<String, dynamic>))
            .where((c) => c.valid)
            .toList();
      } catch (_) {}
    }
    final clsRaw = lsGet(_classificationKey);
    if (clsRaw != null) {
      try {
        final map = jsonDecode(clsRaw) as Map<String, dynamic>;
        _dismissed.addAll(((map['dismissed'] as List?) ?? []).cast<String>());
        _confirmed.addAll(((map['confirmed'] as List?) ?? []).cast<String>());
      } catch (_) {}
    }
    final actRaw = lsGet(_activityKey);
    if (actRaw != null) {
      try {
        final map = jsonDecode(actRaw) as Map<String, dynamic>;
        viewCounts = ((map['files'] as Map?) ?? {})
            .map((k, v) => MapEntry(k as String, (v as num).toInt()));
        categoryViews = ((map['categories'] as Map?) ?? {})
            .map((k, v) => MapEntry(k as String, (v as num).toInt()));
        collectionViews = ((map['collections'] as Map?) ?? {})
            .map((k, v) => MapEntry(k as String, (v as num).toInt()));
      } catch (_) {}
    }
    _syncViewCounts();
    // 云端占位先摆缓存再后台刷新（断网冻结，见 restoreCloudSources）。
    restoreCloudSources();
  }

  void _persistPrefs() {
    lsSet(
      _prefsKey,
      jsonEncode({
        'view': view.name,
        'sort': sortId,
        'group': groupByDay,
        'groupMode': groupId,
        'centerGroupMode': centerGroupId,
        'crop': cropMode.name,
        'autoClassify': autoClassify,
        'autoCollections': autoCollections,
        'learnPreference': learnPreference,
        'moduleHidden': moduleHidden,
        'moduleOrder': moduleOrder,
        'hiddenTypes': hiddenTypes.toList()..sort(),
        'hiddenWebDefaultV1': _hiddenWebDefaultV1,
        'hiddenFolders': hiddenFolders.toList()..sort(),
        'viewKinds':
            viewHiddenKinds.map((k, v) => MapEntry(k, v.toList()..sort())),
        'viewShowAll': viewShowAllKinds.toList()..sort(),
        'recentMode': recentMode,
        'density': density,
        'uiScale': uiScale,
        'collectionRows': collectionRows,
        'attnOverrides': attentionOverrides,
        'attnCut': viewAttentionCut,
        'attnSink': attentionSink,
        'attnShow': attentionShowHidden,
        'attnAsked': attentionAsked.toList()..sort(),
        'muteRules': muteRules.map((r) => r.toJson()).toList(),
        'muteSink': muteSink,
        'storageSources': storageSources.map((s) => s.toJson()).toList(),
        'removedSourceLetters': removedSourceLetters.toList()..sort(),
      }),
    );
  }

  void _persistCollections() => lsSet(
        _collectionsKey,
        jsonEncode({
          'manual': manualCollections.map((c) => c.toJson()).toList(),
          'pinned': smartPinned,
          'hidden': smartHidden,
        }),
      );

  void _persistCategories() => lsSet(_categoriesKey,
      jsonEncode(userCategories.map((c) => c.toJson()).toList()));

  UserCategory? categoryById(String id) {
    for (final c in userCategories) {
      if (c.id == id) return c;
    }
    return null;
  }

  bool addUserCategory(String name, List<String> exts, String dirContains) {
    final c = UserCategory(
        id: 'u${DateTime.now().millisecondsSinceEpoch}',
        name: name.trim(),
        exts: exts,
        dirContains: dirContains.trim());
    if (c.name.isEmpty || !c.valid) return false;
    userCategories.add(c);
    _persistCategories();
    _touchData();
    notifyListeners();
    return true;
  }

  void removeUserCategory(String id) {
    userCategories.removeWhere((c) => c.id == id);
    _persistCategories();
    if (page == 'cat:$id') setPage('all');
    _touchData();
    notifyListeners();
  }

  /// 自定义分类命中的 rels，走集合页同一条构视图通道。
  Set<String> categoryRels(String id) {
    final c = categoryById(id);
    if (c == null) return const {};
    return {
      for (final i in items)
        if (c.matches(i)) i.rel
    };
  }

  void _persistClassification() => lsSet(
        _classificationKey,
        jsonEncode({
          'dismissed': _dismissed.toList(),
          'confirmed': _confirmed.toList()
        }),
      );

  void _persistActivity() => lsSet(
        _activityKey,
        jsonEncode({
          'files': viewCounts,
          'categories': categoryViews,
          'collections': collectionViews
        }),
      );

  void _persistFavorites() => lsSet(_favKey, jsonEncode(favorites.toList()));
  void _persistTags() => lsSet(_tagsKey, jsonEncode(tags));
  void _persistRecent() => lsSet(_recentKey, jsonEncode(recent));
  void _persistDetailSeen() => lsSet(_detailKey, jsonEncode(detailSeen));

  /* ---------------- local index service ---------------- */

  static const String localSourceId = 'local:this-machine';

  /// Silently attach to the desktop index service. Called once on startup:
  /// if a service is running, its index is merged; if not, nothing changes and
  /// the user can still use the browser picker.
  Future<void> connectLocal({bool announce = false}) async {
    final ok = await LocalService.probe(force: true);
    localOnline = ok;
    if (!ok) {
      localNote = '未检测到本机索引服务';
      notifyListeners();
      return;
    }
    localPlatform = LocalService.platform ?? '';
    notifyListeners();
    // 启动只做两件事：读落盘索引 + 校验盘符。校验在前，界面就能先知道
    // 哪些盘已经拔掉了——离线盘要显示成离线，而不是等它加载失败才空着。
    traceLog('DBG connectLocal before refreshDriveStates');
    await refreshDriveStates();
    traceLog('DBG connectLocal before refreshLocal');
    await refreshLocal(announce: announce);
  }

  /// Pull the index and merge it incrementally into the media library.
  Future<void> refreshLocal(
      {bool announce = false, bool forceReload = false}) async {
    if (!localOnline) {
      final ok = await LocalService.probe(force: true);
      if (!ok) {
        localNote = '未检测到本机索引服务';
        notifyListeners();
        return;
      }
      localOnline = true;
    }
    if (_localLoadInFlight) {
      // 扫描结束的刷新撞上在飞的读取时不能丢：排队，飞完立刻补跑，
      // 否则新索引文件永远不进应用（2026-12-27 反复问题）。
      _localRefreshQueued = true;
      return;
    }
    _localLoadInFlight = true;
    final generation = ++_localGeneration;
    traceLog(
        'DBG refreshLocal start gen=$generation limit=$_localLimit localOnline=$localOnline');
    scanning = true;
    scanNote = '正在读取本机索引…';
    localNote = '正在读取索引…';
    notifyListeners();

    try {
      final tFetch = perfOn ? DateTime.now() : null;
      traceLog('DBG fetchIndex start limit=$_localLimit');
      final page = await traceSpan(
          'fetchIndex', () => LocalService.fetchIndex(limit: _localLimit),
          thresholdMs: 50);
      if (page == null) {
        localNote = '索引服务无响应';
        traceLog('DBG fetchIndex null limit=$_localLimit');
        return;
      }
      final fetchMs =
          tFetch == null ? 0 : DateTime.now().difference(tFetch).inMilliseconds;
      localTotal = page.total;
      localScanning = page.scanning;
      _sampleLocalTotal(page.total, scanning: page.scanning);
      traceLog(
          'DBG fetchIndex done total=${page.total} files=${page.files.length} ms=$fetchMs');
      if (generation != _localGeneration) {
        traceLog(
            'DBG refreshLocal stale gen=$generation cur=$_localGeneration');
        return;
      }

      // 过滤系统路径：索引按 modified 排序后，聊天软件缩略图 (.jpg/.png)、
      // 缓存、stress 报告截图、.git/node_modules 等会刷到最前面。这些文件
      // 扩展名也是"媒体"，被 isCollectedExt 漏掉。不踢掉的话 limit=1000 里
      // 0 个视频/PDF/音频，压测 S7/S12 就会红。
      final before = page.files.length;
      final filtered = <LocalFile>[];
      final lettersSeen = <String>{};
      var fedFilter = 0;
      for (final f in page.files) {
        if (!_pathUnderHidden(f.path) && !isSystemPath(f.path)) {
          filtered.add(f);
          // 顺手记盘符：_afterIndexLoaded 不再为找盘符全库扫一遍。
          if (f.path.length > 1 && f.path.codeUnitAt(1) == 0x3A) {
            lettersSeen.add(f.path[0].toUpperCase());
          }
        }
        if ((++fedFilter & 8191) == 8191) await _viewBreath();
      }
      _lastIndexLetters = lettersSeen;
      final dropped = before - filtered.length;
      if (dropped > 0) {
        traceLog(
            'DBG filterFiles before=$before dropped=$dropped after=${filtered.length}');
      }
      final cleanPage = LocalIndexPage(
        total: page.total,
        scanning: page.scanning,
        generatedAt: page.generatedAt,
        files: filtered,
      );

      final tMerge = perfOn ? DateTime.now() : null;
      final source = _ensureLocalSource();
      final merged = await traceAwait(
          'mergeLocal', _mergeLocal(source, cleanPage),
          thresholdMs: 30);
      final mergeMs =
          tMerge == null ? 0 : DateTime.now().difference(tMerge).inMilliseconds;
      localLoaded = source.count;
      if (perfOn) {
        traceLog(
            'DBG idx items=${items.length} pageFiles=${cleanPage.files.length}');
      }
      // 扫描中不拿旧 total 冒充本轮进度：它与横幅 found 是两种口径，
      // 交替显示正是数字摆动来源。进度只认 scan 状态机。
      localNote = page.scanning ? '后台扫描中…' : '已索引 ${page.total} 个文件';
      source.count = localLoaded;
      if (perfOn) {
        perfMark('index', data: {
          'rows': cleanPage.files.length,
          'total': page.total,
          'fetch': fetchMs,
          'merge': mergeMs,
          'limit': _localLimit,
          'items': items.length,
        });
      }
      final tCache = perfOn ? DateTime.now() : null;
      traceSpan('invalidateCaches', _invalidateCaches, thresholdMs: 30);
      _countsScheduledAt = tCache;
      // 预热一次：全量数据下，第一次切页才去算是最卡的时刻。
      traceSpan('counts', counts, thresholdMs: 30);
      if (perfOn) {
        perfMark('index', data: {
          'phase': 'queuedCounts',
          'sinceInvalidate': tCache == null
              ? 0
              : DateTime.now().difference(tCache).inMilliseconds,
        });
      }
      if (announce) {
        toast(merged == 0 ? '本机索引没有变化' : '本机索引：新载入 $merged 个文件');
      }
    } catch (e) {
      localNote = '读取索引失败：$e';
      traceLog('DBG refreshLocal catch $e');
    } finally {
      if (generation == _localGeneration) {
        _localLoadInFlight = false;
        scanning = false;
        scanNote = '';
      }
      notifyListeners();
      _afterIndexLoaded();
      if (_localRefreshQueued) {
        _localRefreshQueued = false;
        unawaited(refreshLocal(announce: announce));
      }
    }
  }

  /* ---------------- 存储源清单与在线校验 ---------------- */

  /// 存储源清单是否已经从存档里读出来过（`false` = 首次运行，需要按索引迁移）。
  bool _sourcesSeeded = false;

  /// 把存储源清单与「索引 / 服务报回来的盘」对齐。
  ///
  /// 首次运行（存档里没有 storageSources / scopes）时，只把**固定盘**自动收进
  /// 存储源——U 盘、移动硬盘、映射网络盘只作为候选，等用户明确添加。这样既
  /// 保留「启动就有内容」，又不会把临时插上的卷默默全量扫一遍。
  Set<String> _lastIndexLetters = const {};

  void _afterIndexLoaded() {
    // 盘符来自载入时顺手记的集合 / counts 缓存，绝不在反馈帧全库扫。
    final letters = <String>{..._driveCounts.keys, ..._lastIndexLetters};
    driveIndexedLetters = letters;
    if (_sourcesSeeded) return;
    _sourcesSeeded = true;
    final fixed = <String>{};
    if (driveKinds.isNotEmpty) {
      for (final e in driveKinds.entries) {
        if (StorageSourceKind.fromVolumeType(e.value).isFixedDisk) {
          fixed.add(e.key);
        }
      }
    }
    // 服务没报类型时，退回「索引里出现过的盘」——否则老服务下会一个源都没有。
    if (driveKinds.isEmpty) fixed.addAll(letters);
    if (fixed.isEmpty) return;
    storageSources = [
      for (final l in fixed.toList()..sort())
        StorageSource.local(letter: l, kind: StorageSourceKind.localDisk),
    ];
    _persistPrefs();
  }

  /// 添加一个存储源（用户在「添加存储源」里点了一块盘 / 一个载体）。
  void addStorageSource(StorageSource source) {
    if (source.isLocal && source.letter.isNotEmpty) {
      removedSourceLetters.remove(source.letter);
    }
    if (storageSources.any((s) => s.id == source.id)) {
      setPage(source.pageId);
      return;
    }
    storageSources = [...storageSources, source]..sort(_compareSources);
    _persistPrefs();
    notifyListeners();
    if (!source.isLocal) {
      // 远程载体本轮只登记入口，不发起连接、也不索引。
      toast('已登记存储源「${source.name}」（当前版本未接入）');
      return;
    }
    toast('已添加存储源「${source.name}」');
    setPage('drive:${source.letter}');
    final d = source.letter;
    if (localOnline &&
        isDriveOnline(d) &&
        driveScannedAt[d] == null &&
        pendingHeavy == null &&
        !heavyRunning) {
      offerDriveIndex(d);
    }
  }

  /// 把一个存储源从列表里移掉。只影响「看什么」，不删磁盘上的任何东西。
  void removeStorageSource(String id) {
    final index = storageSources.indexWhere((s) => s.id == id);
    if (index < 0) return;
    final gone = storageSources[index];
    storageSources = [...storageSources]..removeAt(index);
    if (gone.isLocal && gone.letter.isNotEmpty) {
      removedSourceLetters.add(gone.letter);
    }
    if (gone.kind == StorageSourceKind.webdav) {
      // 移除即撤凭据与同意、清占位条目与缓存，不留孤儿密码。
      _webDavCreds.remove(gone.id);
      lsSet(_webDavCacheKey(gone.id), '');
      items = [for (final i in items) if (i.sourceId != gone.id) i];
      _touchData();
    }
    _persistPrefs();
    final onGonePage = page == gone.pageId ||
        (gone.isLocal &&
            gone.letter.isNotEmpty &&
            page.startsWith('path:${gone.letter}:/'));
    if (onGonePage) setPage('all');
    notifyListeners();
    toast('已移除存储源「${gone.name}」（不会删除磁盘上的任何文件）');
  }

  /// 重扫一个存储源。本地载体走许可条 + 服务端按盘扫描；
  /// WebDAV 重新枚举；其余远程载体未接通不可扫。
  Future<void> rescanStorageSource(StorageSource source) async {
    if (source.kind == StorageSourceKind.webdav) {
      await enumerateWebDav(source);
      return;
    }
    if (!source.isLocal || source.letter.isEmpty) {
      toast('「${source.kind.label}」当前版本未接入，无法扫描');
      return;
    }
    offerDriveIndex(source.letter);
    await startHeavy();
  }

  /* ---------------- WebDAV（0.4 首个 provider） ---------------- */

  final WebDavCredentialStore _webDavCreds = WebDavCredentialStore();

  /// 正在枚举的 WebDAV 源 id（防重入：连点重扫不叠两轮枚举）。
  final Set<String> _webDavEnumerating = {};

  WebDavProvider? webDavProviderFor(StorageSource source) {
    if (source.kind != StorageSourceKind.webdav) return null;
    // 同意门是硬闸：没勾过同意，凭据在也不许发起连接。
    if (!_webDavCreds.hasConsent(source.id)) return null;
    final config = _webDavCreds.load(source.id);
    return config == null ? null : WebDavProvider(config);
  }

  /// 登记一个已测通的 WebDAV 源并开始枚举占位条目。
  /// 调用方（添加弹窗）须先过同意门 + 测试连接成功才走到这里。
  void addWebDavSource(StorageSource source, WebDavConfig config) {
    _webDavCreds.save(source.id, config);
    _webDavCreds.setConsent(source.id, true);
    if (!storageSources.any((s) => s.id == source.id)) {
      storageSources = [...storageSources, source]..sort(_compareSources);
      _persistPrefs();
    }
    notifyListeners();
    toast('已连接 WebDAV「${source.name}」，正在枚举…');
    setPage(source.pageId);
    unawaited(enumerateWebDav(source));
  }

  static String _webDavCacheKey(String sourceId) =>
      'mediary.webdav.entries.$sourceId';

  MediaItem _cloudItem(StorageSource source, Map<String, Object?> e) {
    final rel = '${e['id']}';
    final name = '${e['name']}';
    final slash = rel.lastIndexOf('/');
    return MediaItem(
      sourceId: source.id,
      rel: rel,
      name: name,
      dir: slash < 0 ? '' : rel.substring(0, slash),
      kind: kindForName(name),
      size: (e['size'] as num?)?.toInt() ?? 0,
      modified: DateTime.fromMillisecondsSinceEpoch(
          (e['mtimeMs'] as num?)?.toInt() ?? 0),
      // absPath 空 + 云端标记：占位只记账，打开才取回。
      cloudPlaceholder: true,
      cloudEntryId: rel,
    );
  }

  void _replaceCloudItems(
      StorageSource source, List<Map<String, Object?>> entries) {
    items = [
      for (final i in items)
        if (i.sourceId != source.id) i,
      for (final e in entries) _cloudItem(source, e),
    ];
    _byPathCache = null;
    _touchData();
    notifyListeners();
  }

  /// 启动恢复：先把上次枚举的占位元数据摆回来（断网也能看库），
  /// 再后台刷新；刷新失败冻结旧条目，绝不判全删。
  void restoreCloudSources() {
    for (final source in storageSources) {
      if (source.kind != StorageSourceKind.webdav || !source.connected) {
        continue;
      }
      final raw = lsGet(_webDavCacheKey(source.id));
      if (raw != null && raw.isNotEmpty) {
        try {
          final list = (jsonDecode(raw) as List)
              .whereType<Map>()
              .map((e) => e.cast<String, Object?>())
              .toList();
          _replaceCloudItems(source, list);
        } catch (_) {
          // 缓存坏了就当没有，刷新会重建；不拦启动。
        }
      }
      unawaited(enumerateWebDav(source, quiet: true));
    }
  }

  /// 递归枚举一个 WebDAV 源：逐目录分页、目录间让出事件循环，
  /// 不占主线程；只拿元数据不拉内容。成功才替换条目并落缓存；
  /// 失败（断网/凭据/限流）冻结旧条目并按码提示，不判全删。
  Future<void> enumerateWebDav(StorageSource source,
      {bool quiet = false}) async {
    if (_webDavEnumerating.contains(source.id)) return;
    final provider = webDavProviderFor(source);
    if (provider == null) {
      if (!quiet) toast('WebDAV「${source.name}」未同意联网或凭据缺失');
      return;
    }
    _webDavEnumerating.add(source.id);
    try {
      final found = <Map<String, Object?>>[];
      final queue = <String>[''];
      while (queue.isNotEmpty) {
        final dir = queue.removeAt(0);
        String? cursor;
        do {
          final page = await provider.listPage(dir, cursor: cursor);
          for (final e in page.entries) {
            if (e.isDir) {
              queue.add(e.id);
            } else {
              found.add({
                'id': e.id,
                'name': e.name,
                'size': e.size,
                'mtimeMs': e.mtimeMs,
              });
            }
          }
          cursor = page.nextCursor;
          // 分页间让帧：大目录枚举不冻结交互。
          await Future<void>.delayed(Duration.zero);
        } while (cursor != null);
      }
      lsSet(_webDavCacheKey(source.id), jsonEncode(found));
      _replaceCloudItems(source, found);
      if (!quiet) toast('WebDAV「${source.name}」枚举完成：${found.length} 个文件');
    } on MediaryError catch (e) {
      // 冻结：旧占位条目原样保留，只报原因与恢复动作。
      toast('WebDAV「${source.name}」${e.message}（已保留上次条目）');
    } finally {
      _webDavEnumerating.remove(source.id);
    }
  }

  /// 打开占位条目时取回内容填入内存字节。失败抛 [MediaryError]
  /// 由调用方按码提示；取消同样抛（details.cancelled）。
  Future<void> fetchCloudItem(
    MediaItem item, {
    CloudFetchProgress? onProgress,
    CloudCancelToken? cancelToken,
  }) async {
    final source = storageSources.firstWhere(
      (s) => s.id == item.sourceId,
      orElse: () => throw const MediaryError(
        code: MediaryErrorCode.cloudUnavailable,
        message: '这个云端存储源已被移除',
      ),
    );
    final provider = webDavProviderFor(source);
    if (provider == null) {
      throw const MediaryError(
        code: MediaryErrorCode.cloudUnavailable,
        message: 'WebDAV 未同意联网或凭据缺失',
      );
    }
    item.demoBytes = await provider.fetch(
      item.cloudEntryId ?? item.rel,
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
    item.revision++;
    notifyListeners();
  }

  static int _compareSources(StorageSource a, StorageSource b) {
    // 本地载体按盘符排在前，远程载体按名字排在后面。
    if (a.isLocal != b.isLocal) return a.isLocal ? -1 : 1;
    if (a.isLocal) return a.letter.compareTo(b.letter);
    final k = a.kind.index.compareTo(b.kind.index);
    return k != 0 ? k : a.name.compareTo(b.name);
  }

  /// 刷新每盘状态：在线 / 已索引多少 / 上次索引时间 / 是否整盘脏 / 卷类型。
  ///
  /// 低频（默认 12 秒一次）轮询就够了——拔盘、断连不是需要毫秒级响应的事，
  /// 而高频轮询会把一个本来安静的界面变成一直在做 IO 的界面。
  Future<void> refreshDriveStates({bool announce = false}) async {
    final info = await LocalService.fetchDrives();
    if (info == null) {
      if (localOnline) {
        localOnline = false;
        notifyListeners();
      }
      return;
    }
    localOnline = true;
    final online = <String, bool>{};
    final scannedAt = <String, String?>{};
    final stale = <String>{};
    final kinds = <String, String>{};
    final labels = <String, String>{};
    for (final d in info.drives) {
      online[d.letter] = d.online;
      scannedAt[d.letter] = d.scannedAt;
      if (d.stale) stale.add(d.letter);
      if (d.volumeType.isNotEmpty) kinds[d.letter] = d.volumeType;
      if (d.label.isNotEmpty) labels[d.letter] = d.label;
    }
    // 清单里有、服务端没报的盘（比如服务端的 roots 里没有它）：按「不在线」
    // 处理，而不是让它凭空消失。
    for (final s in storageSources) {
      if (s.isLocal && s.letter.isNotEmpty) {
        online.putIfAbsent(s.letter, () => false);
      }
    }
    driveOnline = online;
    driveScannedAt = scannedAt;
    driveStale = stale;
    driveKinds = kinds;
    driveLabels = labels;
    localPaused = info.paused;
    // 单一注册表对齐（2026-12-31 统一）：在线盘一律收编为正式存储源
    // （含 Google Drive 等虚拟盘，只标注类型、行为同等），已登记的校正
    // 类型；收编只登记不触发扫描，用户移除过的盘符墓碑跳过。旧逻辑只
    // 首次登记固定盘，后出现的盘在设置页以「扫描范围」残余行露出。
    final reconciled = reconcileStorageSources(
      existing: storageSources,
      drives: [
        for (final d in info.drives)
          DrivePresence(
            letter: d.letter,
            volumeType: d.volumeType,
            label: d.label,
            online: d.online,
          ),
      ],
      removedLetters: removedSourceLetters,
    );
    final changed = reconciled.length != storageSources.length ||
        [
          for (var i = 0; i < reconciled.length; i++)
            reconciled[i].id != storageSources[i].id ||
                reconciled[i].kind != storageSources[i].kind,
        ].any((e) => e);
    if (changed) {
      storageSources = reconciled;
      _persistPrefs();
    }
    if (scopeOffline) pendingHeavy = null; // 盘都没了，别再问「要不要索引」
    notifyListeners();
  }

  /// 选下一个要做的重活。null = 没有待办。
  PendingHeavy? pendingHeavy;

  /// 正在跑的重活（有它时横杠挡在内容前面，带进度和取消）。
  bool heavyRunning = false;
  double heavyProgress = 0;
  String heavyNote = '';
  final _scanGuard = ScanProgressGuard();
  String stableScanNote(LocalScanState s) => _scanGuard.apply(s).summary;

  /// 用户点了许可条上的「开始」。
  Future<void> startHeavy() async {
    final job = pendingHeavy;
    if (job == null || heavyRunning) return;
    pendingHeavy = null;
    heavyRunning = true;
    heavyProgress = 0;
    heavyNote = job.runningNote;
    notifyListeners();
    final ok = await LocalService.startScan(drive: job.drive);
    if (!ok) {
      heavyRunning = false;
      heavyNote = '';
      toast('索引服务没接住这次请求');
      notifyListeners();
      return;
    }
    localScanning = true;
    // 跟状态机走：终态且无排队才结束，不设 30 分钟假上限——大盘
    // 扫超时后界面先收工、服务还在跑，用户以为没完/又点一遍。
    var shownProgress = 0.0;
    while (true) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      final raw = await LocalService.fetchScan();
      if (raw == null) break;
      final state = _scanGuard.apply(raw);
      localScanning = !state.isTerminal || state.queuedDrives.isNotEmpty;
      _sampleLocalTotal(state.files, scanning: state.scanning);
      localNote = state.summary;
      final total = localTotal > 0 ? localTotal : 1;
      final p = (state.files / total).clamp(0.0, 0.99);
      if (p > shownProgress) shownProgress = p;
      heavyProgress = state.isTerminal ? 1.0 : shownProgress;
      heavyNote = state.summary;
      notifyListeners();
      if (state.isTerminal && state.queuedDrives.isEmpty) break;
    }
    heavyRunning = false;
    heavyProgress = 0;
    heavyNote = '';
    localScanning = false;
    _localLimit = 0; // 扫描完全量载入，不只前 5000 条切片
    await refreshLocal(announce: true);
    notifyListeners();
    unawaited(refreshDriveStates());
  }

  /// 取消正在跑的重活。服务端把已经扫完的目录留着，下一次接着来。
  Future<void> cancelHeavy() async {
    if (!heavyRunning) return;
    heavyNote = '正在收尾…';
    notifyListeners();
    await LocalService.cancelScan();
  }

  /// 「以后再说」：本次会话不再提这件事（换盘 / 重启会再提）。
  void dismissHeavy() {
    pendingHeavy = null;
    notifyListeners();
  }

  /// 盘符级别的重活许可：第一次索引一个盘，或整盘脏了要重算。
  void offerDriveIndex(String letter) {
    final d = letter.toUpperCase();
    final known = driveScannedAt[d];
    final count = drivePartitions[d]?.length ?? 0;
    final minutes = ((count <= 0 ? 120000 : count) * 0.0007).ceil();
    if (known == null) {
      pendingHeavy = PendingHeavy(
        kind: 'index',
        drive: d,
        title: '首次索引 $d 盘',
        detail: count > 0
            ? '$d 盘 · 约 $count 个条目 · 预计 ${_fmtMin(minutes)}'
            : '$d 盘 · 条目数待统计 · 按历史实测约 1–4 分钟',
        runningNote: '正在索引 $d 盘…',
      );
    } else {
      pendingHeavy = PendingHeavy(
        kind: 'rebuild',
        drive: d,
        title: '重新整理 $d 盘',
        detail: '$d 盘 · 约 $count 个条目 · 预计 ${_fmtMin(minutes)}',
        runningNote: '正在重新整理 $d 盘…',
      );
    }
    notifyListeners();
  }

  static String _fmtMin(int seconds) {
    if (seconds < 60) return '$seconds 秒';
    final m = (seconds / 60).ceil();
    return '$m 分钟';
  }

  LibrarySource _ensureLocalSource() {
    for (final s in sources) {
      if (s.id == localSourceId) return s;
    }
    final source = LibrarySource(
      id: localSourceId,
      name: '本机',
      addedAt: DateTime.now(),
      isMachine: true,
      ephemeral: true,
    );
    sources.insert(0, source);
    return source;
  }

  /// Same incremental contract as [_ingest]: only new / changed / removed rows
  /// touch the library, unchanged rows keep their thumbnails and metadata.
  Future<int> _mergeLocal(LibrarySource source, LocalIndexPage page) async {
    final existing = <String, MediaItem>{};
    var efed = 0;
    var reclassified = 0;
    for (final i in items) {
      if (i.sourceId == source.id) {
        existing[i.rel] = i;
        // 重分类不看指纹（2027-01-01 业主报 WMV/FLV 还在其它）：
        // 文件没变、分类表变了，旧条目 kind 冻结在旧结论上，
        // unchanged 路径直接 continue 就永远移不出「其它」。
        // 每条只一次扩展名查表，与本趟建表同阶，不另扫一遍。
        if (i.reclassify()) {
          thumbs.invalidate(i);
          reclassified++;
        }
      }
      if ((++efed & 4095) == 4095) await _viewBreath();
    }
    if (reclassified > 0) {
      traceLog('DBG reclassify n=$reclassified');
    }
    // 全量建指纹是 19 万次对象分配，实测 380–660ms 的纯同步块，正好压在
    // 「启动后第一次进页」那几帧上。分片让出，把一块变成几十小口。
    final incoming = <String, FileFingerprint>{};
    var fed = 0;
    for (final f in page.files) {
      incoming[f.path] =
          fingerprintOf(rel: f.path, size: f.size, modified: f.modified);
      if ((++fed & 4095) == 4095) await _viewBreath();
    }
    final previous = <String, FileFingerprint>{};
    var pfed = 0;
    for (final entry in existing.entries) {
      previous[entry.key] = fingerprintOf(
          rel: entry.key,
          size: entry.value.size,
          modified: entry.value.modified);
      if ((++pfed & 4095) == 4095) await _viewBreath();
    }
    await _viewBreath();
    // plan 是 18 万条双向查表，同步跑是一整块；分片版每片让出。
    final plan = await imps.planChunked(source.id, incoming,
        previousOverride: previous, breath: _viewBreath);
    await _viewBreath();

    if (plan.removed.isNotEmpty) {
      // 单趟删除：旧版逐条 removeWhere 是 O(removed×items)，重扫后删几千条即冻结。
      final goneIds = <String>{};
      for (final rel in plan.removed) {
        final old = existing[rel];
        if (old == null) continue;
        selected.remove(old.id);
        _selectedItems.remove(old.id);
        thumbs.invalidate(old);
        goneIds.add(old.id);
      }
      items.removeWhere((i) => goneIds.contains(i.id));
      await _viewBreath();
    }

    var added = 0;
    var made = 0;
    for (final file in page.files) {
      if (!isCollectedExt(extOf(file.name))) continue;
      final old = existing[file.path];
      if (plan.unchanged.contains(file.path)) {
        // Fingerprint matches: nothing to do. Path is stable, so the existing
        // MediaItem, its revision and its cached thumbnail all stay valid.
        continue;
      }
      if (old != null && plan.changed.contains(file.path)) {
        thumbs.invalidate(old);
        old.rebindRemote(size: file.size, modified: file.modified);
        continue;
      }
      if (old != null) continue;
      items.add(MediaItem(
        sourceId: source.id,
        rel: file.path,
        name: file.name,
        dir: file.dir,
        kind: kindForName(file.name),
        size: file.size,
        modified: file.modified,
        createdAt: file.modified,
        absPath: file.path,
        // 索引 v3 起带 EXIF：拍摄时间优先，相机型号进信息面板。
        // 索引 v4 起带像素元数据：真实尺寸、dHash、平均色、明度。
        shotAt: file.shotMs == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(file.shotMs!),
        camera: file.camera,
        pixelWidth: file.width,
        pixelHeight: file.height,
        dhash: file.dhash,
        avgRgb: file.rgb,
        luma: file.luma,
        audio: file.audio,
      ));
      added++;
      // 建模型也是几百毫秒的活：17 万条一次下来照样是一整块冻结。
      if ((++made & 2047) == 2047) await _viewBreath();
    }

    source.count = existing.length - plan.removed.length + added;
    imps.commit(source.id, incoming, duration: Duration.zero);
    return added;
  }

  /// Kick a background rescan in the service, then poll until it finishes so
  /// the library picks up new files without the user doing anything.
  /// Load a much larger slice of the machine index. Deliberately bounded:
  /// the library keeps one model per file, so loading 200k rows would make
  /// every collection pass slow. Search still covers the whole disk.
  Future<void> loadLocalAll() async {
    _localLimit = 0;
    await refreshLocal(announce: true);
    if (localLoaded < localTotal) {
      toast('已载入 $localLoaded 个；索引里共 $localTotal 个，其余可用搜索找到');
    }
  }

  /// 载入用户选中的本机驱动器：登记存储源，未扫过的排队扫描，
  /// 已扫过的直接把索引载入。异步分片合并，不阻塞主线程；
  /// 进行中看 [driveLoadNote]，成功/失败都 toast，不静默。
  Future<void> loadDrives(List<String> letters) async {
    if (driveLoadBusy) return;
    final picked = letters.map((e) => e.toUpperCase()).toSet().toList()..sort();
    if (picked.isEmpty) { toast('先选要载入的驱动器'); return; }
    driveLoadBusy = true;
    driveLoadNote = '正在载入 ${picked.join('、')} 盘…';
    notifyListeners();
    String? result;
    try {
      await refreshDriveStates();
      if (!localOnline) throw StateError('索引服务未连接');
      final offline = picked.where((d) => !isDriveOnline(d)).toList();
      if (offline.isNotEmpty) throw StateError('${offline.join('、')} 盘不在线');
      for (final d in picked) {
        removedSourceLetters.remove(d);
        if (storageSourceForLetter(d) == null) {
          storageSources = [...storageSources,
            StorageSource.local(letter: d,
              kind: StorageSourceKind.kindForVolume(
                  driveKinds[d], driveLabels[d]),
              label: driveLabels[d])]..sort(_compareSources);
        }
      }
      _persistPrefs();
      notifyListeners();
      for (final d in picked) {
        if (driveScannedAt[d] == null) {
          driveLoadNote = '正在索引 $d 盘…';
          notifyListeners();
          offerDriveIndex(d);
          await startHeavy();
          await refreshDriveStates();
          if (driveScannedAt[d] == null) throw StateError('$d 盘索引未完成');
        }
      }
      driveLoadNote = '正在载入索引…';
      notifyListeners();
      _localLimit = 0;
      await refreshLocal();
      if (!localOnline || localNote.contains('失败') || localNote.contains('无响应')) {
        throw StateError(localNote.isEmpty ? '载入失败' : localNote);
      }
      final counts = picked.map((d) => '$d 盘 ${driveCounts[d] ?? 0} 个').join(' · ');
      result = '载入成功：$counts';
    } catch (e) {
      result = '载入失败：${e is StateError ? e.message : e}';
    } finally {
      driveLoadBusy = false;
      driveLoadNote = '';
      // 成功/失败只通知一次：toast 自带 notify，再叠 finally 的就是
      // 同一帧两次全壳重建，反馈帧白堵一遍。
      if (result != null) { toast(result); } else { notifyListeners(); }
    }
  }

  /// 重新扫描。**只在用户显式要求时跑到这里**（设置里的「重新扫描」按钮 /
  /// 许可条上的「开始」）。执行时始终带进度和取消。
  /// 设置页顶部「重新扫描」实际扫的那一块盘（当前范围盘优先，
  /// 否则第一个本地存储源）；按钮文案必须把盘符写出来，不许含糊。
  String get rescanTargetLetter {
    final scoped = scopeDrive ?? '';
    if (scoped.isNotEmpty) return scoped;
    for (final s in storageSources) {
      if (s.isLocal && s.letter.isNotEmpty) return s.letter;
    }
    return '';
  }

  Future<void> rescanLocal() async {
    if (!localOnline) {
      await connectLocal(announce: true);
      return;
    }
    var target = scopeDrive ?? '';
    if (target.isEmpty) {
      for (final s in storageSources) {
        if (s.isLocal && s.letter.isNotEmpty) {
          target = s.letter;
          break;
        }
      }
    }
    if (target.isEmpty) {
      // fail-closed（2026-12-29 P1）：没有明确目标盘就不扫，
      // 绝不退化成全部盘。
      toast('没有可重新扫描的本地盘');
      return;
    }
    offerDriveIndex(target);
    await startHeavy();
  }

  Future<void> detachLocal() async {
    LibrarySource? source;
    for (final s in sources) {
      if (s.id == localSourceId) source = s;
    }
    if (source == null) return;
    for (final item in items.where((i) => i.sourceId == localSourceId)) {
      thumbs.invalidate(item);
    }
    sources.removeWhere((s) => s.id == localSourceId);
    items.removeWhere((i) => i.sourceId == localSourceId);
    imps.forgetSource(localSourceId);
    localLoaded = 0;
    _invalidateCaches();
    notifyListeners();
    toast('已断开本机索引');
  }

  Future<void> loadDemo() async {
    if (sources.any((s) => s.isDemo)) {
      setPage('all');
      return;
    }
    scanning = true;
    scanNote = '正在准备示例库…';
    notifyListeners();
    final source = LibrarySource(
      id: 'demo_${DateTime.now().microsecondsSinceEpoch}',
      name: '示例库',
      addedAt: DateTime.now(),
      isDemo: true,
      ephemeral: true,
    );
    final demo = <MediaItem>[];
    final now = DateTime.now();
    for (final entry in kDemoFiles) {
      try {
        final data = await rootBundle.load(entry.path);
        final bytes = data.buffer.asUint8List();
        final stamp = now.subtract(Duration(hours: entry.hoursAgo));
        demo.add(MediaItem(
          sourceId: source.id,
          rel: entry.rel,
          name: entry.name,
          dir: entry.dir,
          kind: kindForName(entry.name),
          size: bytes.length,
          modified: stamp,
          createdAt: stamp.subtract(const Duration(days: 2)),
          demoBytes: bytes,
        ));
      } catch (_) {}
    }
    source.count = demo.length;
    sources.add(source);
    items.addAll(demo);
    scanning = false;
    scanNote = '';
    setPage('recap');
    _touchData();
    toast('示例库已就绪');
    notifyListeners();
  }

  void removeSource(String id) {
    for (final item in items.where((i) => i.sourceId == id)) {
      thumbs.invalidate(item);
    }
    sources.removeWhere((s) => s.id == id);
    items.removeWhere((i) => i.sourceId == id);
    imps.forgetSource(id);
    _invalidateCaches();
    notifyListeners();
    toast('已移出媒体库（原始文件未被修改）');
  }

  void clearLibrary() {
    for (final item in items) {
      thumbs.invalidate(item);
    }
    items.clear();
    sources.clear();
    selected.clear();
    _selectedItems.clear();
    imps.clear();
    localLoaded = 0;
    localNote = '';
    _invalidateCaches();
    notifyListeners();
  }

  void _invalidateCaches() {
    _classCache.clear();
    _touchData();
  }

  /* ---------------- queries ---------------- */
  String get pageTitle {
    if (page == devicePage) return '本机';
    // 设置已不在 kPages（入口在左上角），标题单独给，别落到「全部文件」。
    if (page == 'settings') return '设置';
    // 文件夹页：标题就是路径本身（`C: / Users / <用户名>`）。顶栏没有第二处
    // 能表达「我在哪」，面包屑只能由这一行兼任。
    if (page.startsWith('path:')) {
      final p = page.substring(5);
      final parts = p.split('/').where((s) => s.isNotEmpty).toList();
      if (parts.isEmpty) return p;
      final head = parts.first.endsWith(':') ? parts.first : '/${parts.first}';
      return [head, ...parts.skip(1)].join(' / ');
    }
    if (page.startsWith('source:')) {
      final id = page.substring(7);
      final s = sources.firstWhere((e) => e.id == id,
          orElse: () =>
              LibrarySource(id: id, name: '文件来源', addedAt: DateTime.now()));
      return s.name;
    }
    if (page.startsWith('drive:')) {
      final d = page.substring(6).toUpperCase();
      final source = storageSourceForLetter(d);
      return source?.name ?? '$d 盘';
    }
    if (page.startsWith('col:')) {
      final view = collectionById(page.substring(4));
      return view?.collection.name ?? '集合';
    }
    if (page.startsWith('cat:')) {
      return categoryById(page.substring(4))?.name ?? '分类';
    }
    if (page.startsWith('smart:')) {
      for (final s in kSmartSets) {
        if (s.id == page.substring(6)) return s.label;
      }
    }
    for (final p in kPages) {
      if (p.id == page) return p.label;
    }
    for (final p in kCenterPages) {
      if (p.id == page) return p.label;
    }
    for (final p in kTypePages) {
      if (p.id == page) return p.label;
    }
    return '全部文件';
  }

  int get activeFilterCount {
    var n = 0;
    if (query.isNotEmpty) n++;
    if (filterExts.isNotEmpty) n++;
    n += filterQuick.length;
    if (advConds.any((c) => c.valid)) n++;
    if (filterFav) n++;
    if (filterSize != null) n++;
    if (filterTime != null) n++;
    if (filterTag != null) n++;
    if (filterGroup != null) n++;
    return n;
  }

  /* ---------------- 文件类型显隐（展示层过滤） ----------------
     「收纳」与「展示」是两层：md / txt / log 这类进索引、找得到，但默认不铺开。
     过滤挂在 _matchFilters 上，普通页 / 集合页 / 搜索三条路都经过它。 */

  /// 该扩展名是否展示。
  /// `MediaItem.ext` 已经是小写（`extOf` 里转过），不再逐条 `toLowerCase`：
  /// 计数 / 扫描一轮就是 20 万次多余的字符串分配。
  bool isTypeShown(String ext) => !hiddenTypes.contains(ext);

  /// 展示口径下的全部文件（索引不动，只是不展示被隐藏的类型）。
  Iterable<MediaItem> get visibleItems =>
      items.where((i) => isTypeShown(i.ext));

  /// 文件所在盘符（大写字母，如 `C`）。索引里的路径本身就是绝对路径，
  /// 盘符直接取首段，不额外碰文件系统。
  /// 26 个盘符字母（预建，避免每次 `toUpperCase()` 现造字符串）。
  static final List<String> _driveLetters =
      List<String>.generate(26, (i) => String.fromCharCode(0x41 + i));

  static String? driveOf(MediaItem i) {
    final d = i.dir;
    if (d.length < 2 || d.codeUnitAt(1) != 0x3A /* : */) return null;
    var c = d.codeUnitAt(0);
    if (c >= 0x61 && c <= 0x7A) c -= 0x20; // a-z → A-Z
    if (c < 0x41 || c > 0x5A) return null;
    // 老实现每条都要两次 `toUpperCase()` + 两次 `compareTo`：构视图 / 计数
    // 一轮就是 20 万条、60 万次字符串分配，是扫描 600ms 里不该花的那部分。
    return _driveLetters[c - 0x41];
  }

  /* ---------------- 侧栏目录树：逐层懒加载，build 只读缓存 ----------------
     侧栏每个存储源下面是可逐层展开的真实目录树：展开盘 → 顶层目录 → 再往下。
     每层的子目录都在后台枚举、按目录缓存；没缓存时 build 只拿到 null（界面
     显示「载入中」）并排一次后台枚举，枚举完回填 + 通知重建。

     两条硬约束（上一版就是栽在这里）：
     - **绝不在 build 里同步读盘**。旧版 `realTopFoldersOfDrive()` 用
       `listSync()` 直接挂在 `Sidebar.build` 上，盘一多、盘一慢，整面界面跟着停。
     - **无权限 / 不可用的目录只影响它自己**。枚举失败一律当「没有子目录」，
       不抛到 build、不影响兄弟节点（无盘光驱的 `existsSync` 本身就会抛）。 */

  /// 路径规范化：统一 `/`、去掉尾部 `/`、盘根补成 `C:/`、转小写。
  ///
  /// Windows 路径大小写不敏感，缓存键与页面比较都走这个口径，免得
  /// `C:\Users` 与 `c:/users` 被当成两个目录。
  static String normalizeDir(String path) {
    var s = path.replaceAll('\\', '/');
    while (s.length > 1 && s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    if (s.length == 2 && s[1] == ':') s = '$s/';
    return s.toLowerCase();
  }

  /// 路径显示口径：统一 `/`、去掉尾部 `/`（盘根保留成 `C:/`），**不改大小写**。
  /// 页面 id、侧栏标签都用它；比较/缓存走 [normalizeDir]。
  static String displayDir(String path) {
    var s = path.replaceAll('\\', '/');
    while (s.length > 1 && s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    if (s.length == 2 && s[1] == ':') s = '$s/';
    return s;
  }

  /// 目录显示名（路径最后一段；盘根显示成 `C 盘`）。
  static String dirLabel(String path) {
    final s = displayDir(path);
    if (s.length == 3 && s.endsWith(':/')) return '${s[0].toUpperCase()} 盘';
    final parts = s.split('/');
    return parts.isEmpty || parts.last.isEmpty ? s : parts.last;
  }

  /// 目录子节点缓存：规范化路径 → 子目录列表（已排序、已过滤）。
  final Map<String, List<Directory>> _dirChildren = <String, List<Directory>>{};

  /// 正在后台枚举的目录（规范化路径），防同一目录重复排队。
  final Set<String> _dirWarming = <String>{};

  /// 索引里某个目录**连同它下面所有层级**的文件数：规范化路径 → 条数。
  /// 和 [folderChildren] 一样按 `_runCounts` 的版本刷新。
  Map<String, int> _dirFileCounts = const {};

  /// 某个目录下递归共有几个文件（含子目录，随 counts 一起算好）。
  ///
  /// 口径与 `path:` 页一致：点开哪个目录，视图里看到的就是这个数
  /// （再减去被「关注度」隐去的部分）。
  int fileCountInDir(String path) => _dirFileCounts[normalizeDir(path)] ?? 0;

  /// 这个文件夹是否被隐藏（含「上级被隐藏」：整棵子树都不在文件板块铺开）。
  bool isFolderHidden(String path) {
    final key = normalizeDir(path);
    for (final h in hiddenFolders) {
      final prefix = h.endsWith('/') ? h : '$h/';
      if (key == h || key.startsWith(prefix)) return true;
    }
    return false;
  }

  /// 只判断这一层自己有没有被点过「隐藏」。侧栏用它区分「我藏的」和
  /// 「上级藏的」：后者恢复自己没有用，文案不能骗人。
  bool isFolderSelfHidden(String path) =>
      hiddenFolders.contains(normalizeDir(path));

  /// 当前页是不是一个被隐藏的文件夹。空态要如实说明，而不是说「没有内容」。
  bool get scopeFolderHidden =>
      page.startsWith('path:') && isFolderHidden(page.substring(5));

  bool _pathUnderHidden(String path) {
    final key = normalizeDir(path);
    for (final h in hiddenFolders) {
      final prefix = h.endsWith('/') ? h : '$h/';
      if (key == h || key.startsWith(prefix)) return true;
    }
    return false;
  }

  /// 右键文件夹：决定这个文件夹出不出现在「文件板块」里。
  ///
  /// 隐藏只是把条目从内存视图里移走（连带子树），索引和磁盘都不动；
  /// 恢复时从索引重新取回，不会触发重新扫描。
  void toggleFolderHidden(String path) {
    final key = normalizeDir(path);
    // 盘根就是存储源：要它消失应该「移除存储源」，不是在这里藏。
    if (key.length <= 3) return;
    final wasHidden = hiddenFolders.remove(key);
    if (!wasHidden) hiddenFolders.add(key);
    _persistPrefs();
    if (!wasHidden) {
      final removedIds = <String>{};
      items.removeWhere((i) {
        if (!_pathUnderHidden(i.rel)) return false;
        removedIds.add(i.id);
        return true;
      });
      selected.removeAll(removedIds);
      for (final id in removedIds) {
        _selectedItems.remove(id);
      }
      _invalidateCaches();
      notifyListeners();
      toast('已从文件板块隐藏「${dirLabel(path)}」');
      return;
    }
    _invalidateCaches();
    notifyListeners();
    if (_pathUnderHidden(key)) {
      // 上级还藏着：这一层恢复也不会出现。保留它自己的隐藏标记，
      // 免得以后恢复上级时把用户明确藏过的这一层顺手放出来。
      hiddenFolders.add(key);
      _persistPrefs();
      toast('「${dirLabel(path)}」的上级文件夹仍被隐藏');
      return;
    }
    toast('已恢复显示「${dirLabel(path)}」');
    unawaited(refreshLocal());
  }

  /// 某个目录的子目录：只读缓存。
  ///
  /// 返回 null 表示这一层还没枚举过（已经在后台排队），调用方显示「载入中」。
  /// [path] 用规范化路径：盘根 `C:/`，子目录 `%USERPROFILE%`。
  List<Directory>? folderChildren(String path) {
    final key = normalizeDir(path);
    final hit = _dirChildren[key];
    if (hit != null) return hit;
    if (_dirWarming.add(key)) _warmFolderChildren(key, path);
    return null;
  }

  /// 这一层的子目录是否正在后台枚举（界面用来区分「载入中」和「空的」）。
  bool folderChildrenLoading(String path) =>
      _dirWarming.contains(normalizeDir(path));

  /// 后台枚举一层的子目录：异步流 + 6 秒上限 + 逐项容错。
  void _warmFolderChildren(String key, String displayPath) {
    unawaited(() async {
      var out = const <Directory>[];
      try {
        // 盘根先确认盘还在：无盘光驱/已拔掉的盘直接当空，不去碰 IO。
        final isDriveRoot = key.length == 3 && key.endsWith(':/');
        if (!isDriveRoot || isDriveOnline(key[0].toUpperCase())) {
          final found = <Directory>[];
          final stream = Directory(displayPath)
              .list(followLinks: false)
              .timeout(const Duration(seconds: 6));
          await for (final e in stream) {
            if (e is! Directory) continue;
            final n = dirLabel(e.path);
            if (n.isEmpty || n.startsWith('.') || n.startsWith(r'$')) continue;
            if (_skipTopFolderNames.contains(n)) continue;
            found.add(e);
          }
          found.sort(
              (a, b) => a.path.toLowerCase().compareTo(b.path.toLowerCase()));
          out = found;
        }
      } catch (_) {
        // 权限不足 / 设备未就绪 / 超时：这一层就是空的，别人不受影响。
        out = const <Directory>[];
      } finally {
        _dirChildren[key] = out;
        _dirWarming.remove(key);
        notifyListeners();
      }
    }());
  }

  /// 只跳过系统自己的元数据目录：它们不是用户的文件夹，列出来只会制造噪音。
  /// 其余目录（包括 Windows、Program Files 这类）都要如实出现在左侧树上——
  /// 导入颗粒度是卷，但用户操作和判断的层级是文件夹。
  static const Set<String> _skipTopFolderNames = {
    r'$Recycle.Bin',
    'System Volume Information',
    'PerfLogs',
    'Recovery',
  };

  void toggleTypeVisibility(String ext) {
    ext = ext.toLowerCase();
    if (!hiddenTypes.remove(ext)) hiddenTypes.add(ext);
    _touchData();
    _persistPrefs();
    notifyListeners();
  }

  void showAllTypes() {
    if (hiddenTypes.isEmpty) return;
    hiddenTypes = <String>{};
    _touchData();
    _persistPrefs();
    notifyListeners();
    toast('所有文件类型都会展示');
  }

  void resetTypeVisibility() {
    hiddenTypes = Set<String>.from(kDefaultHiddenDisplayExts);
    _touchData();
    _persistPrefs();
    notifyListeners();
    toast('已恢复默认隐藏（Markdown、文本、日志、字幕、网页）');
  }

  /// 「本机」：本机这个存储源的汇总入口，与后加的存储源平行。
  ///
  /// 页面口径跟着存储源走：`device` = 本机，`drive:C` = 某一块本地
  /// 载体（盘 / U 盘 / 映射网络盘），`path:C:/…` = 它里面的某个目录。
  static const String devicePage = 'device';

  /// 按盘、按来源的**同一口径**可见计数（随 `counts()` 一起刷新）。
  Map<String, int> get driveCounts => _driveCounts;
  Map<String, int> get sourceCounts => _sourceCounts;
  Map<String, int> _driveCounts = const {};
  Map<String, int> _sourceCounts = const {};
  Map<String, int> get driveBytes => _driveBytes;
  Map<String, int> _driveBytes = const {};
  int _totalBytesCache = 0;

  /// 构视图的数据口径判别：只有时间轴与其它布局不同（不排序、按天聚合，
  /// 见 [_needsOrderedList]）；网格/瀑布/列表/表格只是排版不同，筛选结果
  /// 完全同一份。key 里放布局名会让纯排版切换也整份重构视图并清空可见
  /// 列表（2026-12-31 回滚对照后爬坡第一步）；每视图的类型显隐与关注度
  /// 阈值已分别由 [_viewKindKey]、[attentionCutHere] 进 key，不靠布局名。
  String get _viewDataKey =>
      view == LibraryView.timeline ? 'aggregate' : 'paged';

  List<MediaItem> filtered() => traceCalc('filtered', () {
        // groupId 必须进 key：按中心分组时 filtered() 会做 _centreFirst 重排。
        // 集合是否已就绪也进 key：后台集合完成后自动重算 col: 页面。
        final collectionsReady = _collectionsVersion == _version;
        final key =
            '$page|$query|$sortId|$groupId|${(filterExts.toList()..sort()).join(',')}|${(filterQuick.toList()..sort()).join(',')}|$advMode:${advConds.map((c) => c.encode().join('/')).join(';')}|$filterFav|$filterSize|$filterTime|$filterTag|${filterGroup?.id}|$_version|$collectionsReady'
            '|$_viewDataKey|$_viewKindKey|$recentMode'
            '|${attentionCutHere}|${attentionShowHidden ? 1 : 0}|${attentionSink ? 1 : 0}|$_attnVersion'
            '|$_muteVersion|${muteSink ? 1 : 0}'
            // scope 只参与「取哪一份条目」，绝不进排序键：切盘不会改变同一份
            // 列表内部的先后，用户对「关注度/时间」的心理模型不被视图切换打乱。
            '|${scopeDrive ?? '*'}';
        if (_viewKey != key) _startViewJob(key);
        return _viewVisible;
      });

  /// 当前已完整排序的结果，仅供全选等明确需要全集的操作使用。
  List<MediaItem> filteredForSelection() =>
      _viewAll.isNotEmpty ? _viewAll : _viewVisible;

  /// 预览会话里「第几个 / 共几个」用。
  ///
  /// 以前是 `list.indexWhere`，17 万项里找一个要十几到几十毫秒 —— 点下去那
  /// 一下就是卡一下。所以这里建一张 rel → 下标。
  ///
  /// 但**只在真的要用的时候建**：把这个循环放进构视图落定那一刻，等于让
  /// 「切到全部文件」多背几百毫秒的同步块（门禁 F4 直接红了）。用户点开预览
  /// 时建一次，那一下在焦点车道上，本来就允许他等。
  int indexOfInView(MediaItem item) => traceCalc('indexOfInView', () {
        var hit = _relIndex[item.rel];
        if (hit == null) {
          final list = filteredForSelection();
          if (list.isEmpty) return -1;
          // 第一张：绝大多数「打开第一张 / 点第一个卡片」直接命中，不建表。
          if (identical(list.first, item)) return 0;
          // 超大列表不建表：一张 15 万条的 rel→下标表要 70–95ms（实测），
          // 这一下正好落在「打开预览」那一帧里，S7 的 buildMax 就是它。
          // 逐项比对在同样规模下只要几毫秒，够用且不占内存。
          if (list.length > 20000) {
            return list.indexWhere((i) => i.rel == item.rel);
          }
          _relIndex = {
            for (var i = 0; i < list.length; i++) list[i].rel: i,
          };
          hit = _relIndex[item.rel];
          if (hit != null) return hit;
          // rel 不在表里（极少数 rel 撞空的条目）：退回逐项比对。
          return list.indexWhere((i) => i.id == item.id);
        }
        return hit;
      });

  /// 预览打开时列表还没整理完（构视图在跑）。
  ///
  /// 这时候会话列表只能给「用户此刻看到的那一列」，翻到头就停 —— 不能假装
  /// 后面还有全集，用户滑到尽头什么都不出现比「到底了就到底了」更让人困惑。
  bool get previewPartial => _viewLoading;

  void _startViewJob(String key) => traceCalc('viewSettle', () {
        final generation = ++_viewGeneration;
        // 同一身份的重算视为「刷新」：保留旧结果直到新结果就绪。
        // 否则 filtered() 一换 key 就把 items 清空，GalleryView 立刻用骨架屏替换
        // 整棵滚动视图，滚动位置被销毁——这就是「滚着滚着弹回顶端」的根因。
        final identity =
            '$page|$query|$_viewDataKey|$recentMode|${scopeDrive ?? '*'}';
        final keep = identity == _viewIdentity && _viewVisible.isNotEmpty;
        _viewIdentity = identity;
        _viewKey = key;
        // 缓存命中：直接把上次的结果装回去，不排队、不扫、不排序。
        // 这里可能正处在 build 里（filtered() 是 build 调进来的），所以通知要
        // 挪到帧后，否则就是 setState during build 那条断言。
        final hit = _viewCache.remove(key);
        if (hit != null) {
          _viewCache[key] = hit; // remove + put = 移到 LRU 尾
          _viewCacheHits++;
          _applyResult(hit);
          _viewLoading = false;
          _revealing = false;
          _revealTarget = 0;
          _viewStage = 'done';
          _notifySoon();
          return;
        }
        if (!keep) {
          _viewAll = const [];
          _viewVisible = const [];
          _viewLimit = _firstBatch;
          // 旧页面的分帧展开必须立刻作废：它的 `_viewAll` 已经不是这一个了。
          _revealing = false;
          _revealTarget = 0;
          _relIndex = const {};
        } else if (_viewLimit < _viewVisible.length) {
          _viewLimit = _viewVisible.length;
        }
        _viewScanned = 0;
        _viewMatched = 0;
        _viewLoading = true;
        _viewStage = 'scan';
        // 不在 build 中做重活；任务从下一次事件循环开始，点击先完成绘制。
        Future<void>.delayed(Duration.zero, () => _runViewJob(generation, key));
      });

  /// 把一份缓存结果装回当前视图状态。不 notify —— 时机由调用方定。
  void _applyResult(_ViewResult r) {
    _viewAll = r.all;
    _viewLimit = r.limit;
    _viewVisible = r.limit >= r.all.length
        ? r.all
        : r.all.take(r.limit).toList(growable: false);
    _mutedInView = r.mutedInView;
    _attnHiddenInView = r.attnHidden;
    _viewScanned = r.scanned;
    _viewMatched = r.matched;
    final days = r.days;
    if (days != null) {
      _dayBuckets = days;
      _daySource = r.all;
    }
    // 下标表跟着换了一份列表就失效，交给 indexOfInView 懒建。
    _relIndex = const {};
  }

  /// 在本帧画完之后 notify。build 期间不通知，非 build 时立即通知。
  ///
  /// `filtered()` 是从 build 里调的，缓存命中就发生在那里。直接 notify 会命中
  /// 「setState() called during build」；全部推迟一帧又让底栏数字慢半拍。
  void _notifySoon() {
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.idle) {
      notifyListeners();
      return;
    }
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (hasListeners) notifyListeners();
    });
  }

  /// 只让出事件循环，不为每个后台分片额外请求一帧。
  /// 后者会在整库排序／沉底时制造数百个无内容变化的呈现任务。
  Future<void> _viewBreath() => TaskScheduler.instance.yieldForFocus();

  Future<void> _yieldView(int generation) async {
    await _viewBreath();
    if (generation != _viewGeneration) throw _CancelledJob();
  }

  /* ---------------- 构视图：一份实现，两种跑法 ----------------
     scan / sort / sink 的真实实现搬到了 `core/view_job.dart`：它只依赖
     `MediaItem` 与纯规则，所以既能在后台 isolate 上跑（UI 线程完全不参与），
     也能在 isolate 不可用时退回 UI isolate 分片跑。两条路是同一份代码，
     语义不会分叉 —— 这是「搬到后台」不改变产品行为的唯一可靠办法。

     以前这段活写在这里，每 1024 条 `await` 一次 `Future.delayed(Duration.zero)`。
     实测那一次让出只让出 0.12ms，等于没让：20 万条照样连着跑完，`VJOB scan`
     100–400ms 之间，期间一帧都画不出来。切得再细也没用，只有换线程。 */

  ViewWorkerHost? _viewWorker;
  bool? _viewWorkerDisabled;
  int _progressNotifyAt = -100000;

  /// 可用 `MEDIARY_NO_VIEW_WORKER=1` 强制走 UI 路径。
  /// 用途只有一个：核对两条路算出来的结果是否一致。
  bool get _viewWorkerOff {
    final hit = _viewWorkerDisabled;
    if (hit != null) return hit;
    var off = false;
    try {
      off = Platform.environment['MEDIARY_NO_VIEW_WORKER'] == '1';
    } catch (_) {
      off = false;
    }
    return _viewWorkerDisabled = off;
  }

  /// 后台报进度：底栏那条「已整理多少」照样动，但不再由 UI 线程自己扫。
  void _onViewWorkerProgress(int scanned, int matched) {
    if (!_viewLoading) return;
    _viewScanned = scanned;
    _viewMatched = matched;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _progressNotifyAt < 150) return;
    _progressNotifyAt = now;
    if (hasListeners) notifyListeners();
  }

  Future<void> _runViewJob(int generation, String key) async {
    try {
      Set<String>? collectionIds;
      if (page.startsWith('cat:')) {
        collectionIds = categoryRels(page.substring(4));
      } else if (page.startsWith('col:')) {
        final id = page.substring(4);
        // 手动集合的成员就写在他自己身上（rels），直接取，不等后台那份
        // 「按数据版本算出来的集合视图」——那份要跑智能/标签集合的全表分桶，
        // 好几秒才回来，刚建完就打开会等到超时、拿到空集合，整页白白空着。
        final manual =
            manualCollections.where((e) => e.id == id).toList(growable: false);
        if (manual.isNotEmpty) {
          collectionIds = manual.first.rels.toSet();
        } else {
          final view = await _awaitCollection(id);
          if (generation != _viewGeneration) return;
          collectionIds = view?.items.map((e) => e.rel).toSet() ?? <String>{};
        }
      }
      // 送过去的那一份**必须和镜子的口径一致**：镜子里是整个库，这里也整库。
      // 以前这里传的是 scope 分区（`drive:C` 十万条），镜子按版本短路不重搬，
      // 后台仍按上一次那份更大的列表算下标，回来落到新快照上越界 → 构视图抛
      // 异常 → C 盘 / C:/Users 这类页整页空着（B1、E3 截到空态的就是这个）。
      // 盘与目录的过滤交给 spec（`_pgDrive` / `_pgPath`），它本来就是按页面算的。
      final snapshot = List<MediaItem>.from(items);
      final spec = _buildViewSpec(collectionIds);
      final stage = Stopwatch()..start();
      _progressNotifyAt = -100000;

      // ① 后台 isolate：扫描、排序、沉底都在另一个线程上跑完，这里只等结果。
      if (await _runViewJobRemote(spec, snapshot, key, generation, stage)) {
        return;
      }
      if (generation != _viewGeneration) return;

      // ② 回退：同一份引擎在 UI isolate 上分片跑。只有 worker 起不来时才走
      //    这里 —— 它是保底，不是常态。
      final runner = ViewJobRunner(snapshot, spec);
      while (runner.step(8192)) {
        _viewScanned = runner.scannedSoFar;
        _viewMatched = runner.matchedSoFar;
        final at = DateTime.now().millisecondsSinceEpoch;
        if (at - _progressNotifyAt >= 150) {
          _progressNotifyAt = at;
          notifyListeners();
        }
        await _yieldView(generation);
      }
      _applyViewOutcome(runner.finish(), snapshot, key, generation, stage,
          where: 'ui');
    } on _CancelledJob {
      // 新页面 / 新筛选已接管，旧任务安静退出。
    } catch (_) {
      if (generation != _viewGeneration) return;
      _viewLoading = false;
      _viewStage = 'idle';
      _viewAll = const [];
      _viewVisible = const [];
      _relIndex = const {};
      notifyListeners();
      toast('整理当前页面时出现问题，请重试');
    }
  }

  /// 把当前页面的全部输入打包成一份可跨 isolate 的 spec。
  ///
  /// 只放纯数据（String / int / bool / List / Map / Set）：闭包和 RegExp
  /// 都过不去，所以不关注规则按裸描述带过去、到后台再编译。
  ViewJobSpec _buildViewSpec(Set<String>? collectionIds) {
    final hidden = viewShowAllHere
        ? const <String>{}
        : <String>{...hiddenTypes, ..._viewHiddenExtsHere};
    return ViewJobSpec(
      page: page,
      query: query,
      filterExts: Set<String>.of(filterExts),
      filterQuick: Set<String>.of(filterQuick),
      advConds: [for (final c in advConds) c.encode()],
      advMode: advMode,
      filterFav: filterFav,
      filterSize: filterSize,
      filterTime: filterTime,
      filterTag: filterTag,
      filterGroup: filterGroup?.name,
      isCollectionPage: collectionIds != null,
      collectionRels: collectionIds ?? const <String>{},
      hiddenExts: hidden,
      tags: tags,
      favorites: favorites,
      recent: recent,
      detailSeen: detailSeen,
      viewCounts: viewCounts,
      attentionOverrides: attentionOverrides,
      muteRules: [
        for (final r in muteRules)
          <Object?>[
            r.id,
            r.label,
            r.enabled,
            r.byName,
            r.needles,
          ],
      ],
      sortId: sortId,
      recentMode: recentMode,
      cut: attentionCutHere,
      attentionSink: attentionSink,
      showHidden: attentionShowHidden,
      muteSink: muteSink,
      scopedPage: attentionScopedPage,
      ordered: _needsOrderedList,
      centreFirst: groupId == 'center' &&
          _needsOrderedList &&
          (page == 'all' || query.isNotEmpty),
      nowMs: DateTime.now().millisecondsSinceEpoch,
      orderKey: '$sortId|$recentMode|$_version|$_attnVersion|'
          '${viewCounts.length}|${favorites.length}|${detailSeen.length}',
      version: _version,
    );
  }

  Future<bool> _runViewJobRemote(ViewJobSpec spec, List<MediaItem> snapshot,
      String key, int generation, Stopwatch stage) async {
    if (_viewWorkerOff) return false;
    var host = _viewWorker;
    if (host == null) {
      host = _viewWorker = ViewWorkerHost()..onProgress = _onViewWorkerProgress;
    }
    if (host.dead) return false;
    // 数据版本变了才重搬镜子；同一版数据下这一步是零成本。
    final t0 = stage.elapsedMilliseconds;
    final pushed = await host.pushMirror(snapshot, _version);
    final t1 = stage.elapsedMilliseconds;
    if (!pushed) return false;
    if (generation != _viewGeneration) return true;
    final out = await host.run(spec);
    final t2 = stage.elapsedMilliseconds;
    if (out == null) return generation != _viewGeneration;
    if (generation != _viewGeneration) return true; // 已被新页面接管
    if (out.version != _version || out.order.length > snapshot.length) {
      // 版本错位：下标可能指到别的文件，这份结果只能作废。
      traceLog('VJOB stale worker result v=${out.version} != $_version');
      return false;
    }
    _applyViewOutcome(out, snapshot, key, generation, stage, where: 'worker');
    traceLog('VJOB mirror n=${snapshot.length} push=${t1 - t0}ms '
        'job=${t2 - t1}ms');
    return true;
  }

  /// 结果落地：下标换对象、写缓存、通知。两条跑法共用这一段。
  void _applyViewOutcome(ViewJobOutcome out, List<MediaItem> rows, String key,
      int generation, Stopwatch stage,
      {required String where}) {
    if (generation != _viewGeneration) return;
    _viewScanned = out.scanned <= 0 ? rows.length : out.scanned;
    _viewMatched = out.matched;
    final matched = List<MediaItem>.generate(
        out.order.length, (i) => rows[out.order[i]],
        growable: true);
    final dayKeys = out.dayKeys;
    final dayGroups = out.dayGroups;
    if (dayKeys != null &&
        dayGroups != null &&
        dayKeys.length == dayGroups.length) {
      final buckets = <DateTime, List<MediaItem>>{};
      for (var d = 0; d < dayKeys.length; d++) {
        final k = dayKeys[d];
        final list = <MediaItem>[];
        for (final idx in dayGroups[d]) {
          if (idx >= 0 && idx < rows.length) list.add(rows[idx]);
        }
        buckets[DateTime(k ~/ 10000, (k ~/ 100) % 100, k % 100)] = list;
      }
      _dayBuckets = buckets;
      _daySource = matched;
    }
    _viewAll = matched;
    _viewVisible = matched.take(_viewLimit).toList(growable: false);
    // 时间轴的首帧要按天聚合整份结果（十几万条 = 上百毫秒）。这笔钱别留在
    // 「进页首帧的 build」里：结果刚在这里落定，聚合也在这里做完（不在帧内）。
    // 任务没带 dayKeys 的路径（本地回退、部分缓存）也能靠这一步把首帧抹平。
    // getter 内部有 identity 缓存，重复调用就是查表。
    if (view == LibraryView.timeline) {
      _dayBuckets = daysByDate;
    }
    _mutedInView = out.muted;
    _attnHiddenInView = out.hidden;
    _viewLoading = false;
    _viewStage = 'done';
    // rel → 下标不在落定时建（17 万条塞一遍是几百毫秒的同步块），
    // 真有人点预览时才懒建，见 indexOfInView。
    _relIndex = const {};
    traceLog('VJOB job $where ${stage.elapsedMilliseconds}ms '
        'n=${rows.length} hit=${out.matched} low=${out.low} '
        'muted=${out.muted} hidden=${out.hidden}');
    // 落定才写缓存：中途被取消的半成品不能进 LRU，否则下次命中就是一份缺项的结果。
    if (generation == _viewGeneration) {
      _viewCache.remove(key);
      _viewCache[key] = _ViewResult(
        all: matched,
        limit: _viewLimit,
        mutedInView: out.muted,
        attnHidden: out.hidden,
        scanned: _viewScanned,
        matched: out.matched,
        days: identical(_daySource, matched) ? _dayBuckets : null,
      );
      while (_viewCache.length > _viewCacheLimit) {
        _viewCache.remove(_viewCache.keys.first);
      }
    }
    // 全景页不弹「要不要藏掉低关注」：那里本来就不做关注度筛选。
    // 顺序无关的视图连 lowCount 都没数（见引擎里的 ordered），别拿 0 去弹。
    if (attentionScopedPage && _needsOrderedList) _maybeOfferAttention(out.low);
    notifyListeners();
  }

  /// 沉底段（关注度 / 不关注目录）的分片粒度。
  ///
  /// 这两段原先是一整条同步 for 循环：18.9 万条 × `isMuted()`（首次要按目录
  /// 建缓存），实测一口气吃掉 4.1 秒，帧一条都出不来，用户点完视图就定住。
  /// 每 2048 条让出一次：单段同步块回到 1–3ms，20 次让出的总代价（约 2ms）
  /// 远小于一次 15ms 的同步块带来的掉帧。16383 那一档实测单段仍能到 10ms 级，
  /// 正好压在 16.7ms 预算线上。
  static const int kSinkChunk = 2047;

  /// 这一页要不要「排好序的一份完整列表」。
  ///
  /// 时间轴只按日期/小时取数，行的先后由日期决定，和排序键无关——把 18.9 万
  /// 条归并一遍白烧一秒多，还多出几十次让出。视图规格（ViewSpec）在 UI 层，
  /// 这里只留这一条数据层判断，避免 library 反向依赖 ui。
  bool get _needsOrderedList => view != LibraryView.timeline;

  /// 接近底部时展开下一批。索引早已在本机，这不是联网分页；它限制的是
  /// 布局计划、组件数量与缩略图解码并发，避免大分类一次性挤满内存。
  void loadMoreItems() {
    // 时间轴按「一个月 / 一天」取数，范围由年月选择器决定，与滚动无关。
    // 它内部用的是 daysByDate（全量聚合），不看分页后的 items——放行只会
    // 白跑一批 item 的构建，还会让「这个月有多少个」在加载前后对不上。
    if (view == LibraryView.timeline) return;
    if (!hasMoreItems || _revealing) return;
    final now = DateTime.now();
    // 窗口正在被拖着改大小：这一会儿不接新内容。
    //
    // 拖窗口时每一帧宽度都不同，列数跟着重算、卡片跟着重排；这时候再放进
    // 一批新条目，用户看到的是「边拖边跳」。停手 120ms 之后才认这次变化，
    // 拖拽期间画面稳定在旧布局上——宁可晚一帧长出来，也不要边拖边抖。
    if (now.difference(_resizeAt).inMilliseconds < 120) return;
    if (now.difference(_lastReveal).inMilliseconds < 250) return;
    _lastReveal = now;
    final target = _viewLimit + _nextBatch;
    final capped = target < _viewAll.length ? target : _viewAll.length;
    if (capped <= _viewLimit) return;
    _revealTarget = capped;
    _revealing = true;
    final seq = ++_revealSeq;
    // 先把「提交」这个动作排定，再去点亮提示条。顺序不能反：`loadMoreItems`
    // 有时是从滚动通知里进来的（可能落在布局阶段），这时候 `notifyListeners()`
    // 会命中 `setState() called during build` 断言。断言一抛，后面的
    // `_scheduleCommit()` 就再也执行不到，`_revealing` 永久为 true——列表从此
    // 停在原地不动，滚轮再推也不加载。这才是「甩一下 0px」的真身。
    _scheduleCommit(seq);
    _pokePending();
  }

  /// 提示条点亮，但要等这一帧画完再通知。
  ///
  /// 滚动通知常常发生在布局/滚动几何阶段，那里同步 `notifyListeners()` 会直接
  /// 断言失败。挪到帧后，晚一帧（16ms）对肉眼没有区别，但活下来了。
  void _pokePending() {
    if (_pendingPoked) return;
    _pendingPoked = true;
    void poke() {
      _pendingPoked = false;
      if (!hasListeners) return;
      notifyListeners();
      viewBatchSignal.value++;
    }

    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.idle) {
      poke();
      return;
    }
    if (!SchedulerBinding.instance.hasScheduledFrame) {
      SchedulerBinding.instance.scheduleFrame();
    }
    SchedulerBinding.instance.addPostFrameCallback((_) => poke());
  }

  /// 状态条露过脸之后，整段提交这一批。
  ///
  /// 提交是一次性的：`_viewLimit` 直接跳到目标，可见列表整块换掉，`notify`
  /// 一帧到位。于是 `maxScrollExtent` 与滚动条长度在同一帧长出来，而不是
  /// 一边滚一边爬。带 [_commitHold] 是为了让「正在加载」真的能被看见——
  /// 从内存里取 60 条是微秒级的事，不留一点窗口，提示条就是一闪的假动作。
  void _scheduleCommit(int seq) {
    final gen = _viewGeneration;
    final hold = _wheelHot ? _commitHoldHot : _commitHold;
    Future<void>.delayed(hold, () {
      // 更新的那次已经接管（或者页面换过）：这一次作废，但状态位必须还给
      // 别人——「作废」不等于「永远在加载」。
      if (seq != _revealSeq) return;
      if (gen != _viewGeneration) {
        _revealing = false;
        return;
      }
      final target = _revealTarget;
      _revealing = false;
      if (target <= _viewLimit) {
        notifyListeners();
        return;
      }
      _viewLimit = target;
      _viewVisible = _viewAll.take(_viewLimit).toList(growable: false);
      notifyListeners();
      viewBatchSignal.value++; // 数字落定：提示条换成「已载入」并淡出
    });
  }

  /// 滚轮已经顶到底：请求下一批（不再就地加条目）。
  ///
  /// 以前这里会同步多放十几条，好让这一格滚轮当帧就有地方可走；改成整段
  /// 提交之后，加载期间本来就不该放开新区域的滚动——被 `maxScrollExtent`
  /// 夹掉的位移由调用方记账（见 `ScrollMemory._drainWheel`），等提交那一帧
  /// 范围长出来再补回去。这里只负责把「有人在推」这件事记下来，让提交窗口
  /// 缩到 [_commitHoldHot]。
  void wheelBurst() {
    _wheelDemandAt = DateTime.now();
    loadMoreItems();
  }

  List<GallerySection> sections(List<MediaItem> list) {
    // 分组结果按「数据版本 + 列表身份」缓存。列表身份稳定很关键：
    // VirtualGrid 以 sections 的 identity 判断是否重建行计划，sections
    // 稳定，网格布局就稳定——缩略图陆续到达不再引发整面重排（相册主流做法）。
    final key =
        '$_version|$page|$effectiveGroupId|${filterGroup?.id}|${list.length}|${identityHashCode(list)}';
    if (_sectionsCache != null && _sectionsKey == key) return _sectionsCache!;
    final out = _computeSections(list);
    _sectionsCache = out;
    _sectionsKey = key;
    return out;
  }

  List<GallerySection> _computeSections(List<MediaItem> list) {
    // 默认分类页：没选分组时内部按类型分段（图片/视频/文档各自成段）；
    // 用户在顶部选了具体方式就按那个分（2026-12-30 业主定：分类板块
    // 也要有分组按钮，不能只有写死结构）。
    if (page.startsWith('center:') && effectiveGroupId == 'default') {
      final center = _centerOfPage(page);
      if (center != null) return _groupSections(list, groupsOfCenter(center));
    }
    // 其余页面（全部文件、搜索、集合…）：分组方式完全由用户决定。
    switch (effectiveGroupId) {
      case 'none':
        return [GallerySection('none', '', list)];
      case 'type':
        return _groupSections(list, MediaGroup.values);
      case 'folder':
        final map = <String, List<MediaItem>>{};
        for (final item in list) {
          final key = item.dir.isEmpty ? '根目录' : item.dir;
          final bucket = map[key];
          if (bucket == null) {
            map[key] = [item];
          } else {
            bucket.add(item);
          }
        }
        final keys = map.keys.toList()..sort((a, b) => a.compareTo(b));
        return [for (final k in keys) GallerySection('folder', k, map[k]!)];
      case 'month':
        final contiguous = _contiguousDateSections(list, month: true);
        if (contiguous != null) return contiguous;
        // 不在 18 万条热路径上为每项拼 `yyyy-MM` 字符串。整数键保留同样的
        // 倒序与组内原顺序，临时分配和哈希成本都小得多。
        final map = <int, List<MediaItem>>{};
        for (final item in list) {
          final d = item.when;
          final key = d.year * 100 + d.month;
          final bucket = map[key];
          if (bucket == null) {
            map[key] = [item];
          } else {
            bucket.add(item);
          }
        }
        final keys = map.keys.toList()..sort((a, b) => b.compareTo(a));
        return [
          for (final k in keys)
            GallerySection(
              'month',
              '${k ~/ 100} 年 ${k % 100} 月',
              map[k]!,
            ),
        ];
      case 'center':
        final out = <GallerySection>[];
        for (final c in MediaCenter.values) {
          final inCentre = list.where((i) => inCenter(i, c)).toList();
          if (inCentre.isEmpty) continue;
          for (final s in _groupSections(inCentre, groupsOfCenter(c))) {
            out.add(GallerySection(s.type, '${c.label} · ${s.label}', s.items));
          }
        }
        return out;
      default: // day
        final contiguous = _contiguousDateSections(list, month: false);
        if (contiguous != null) return contiguous;
        // 与 month 同理：yyyyMMdd 整数可直接按日期倒序，不需要 dayKey
        // 字符串、split 或逐条哈希字符串。
        final map = <int, List<MediaItem>>{};
        for (final item in list) {
          final d = item.when;
          final key = d.year * 10000 + d.month * 100 + d.day;
          final bucket = map[key];
          if (bucket == null) {
            map[key] = [item];
          } else {
            bucket.add(item);
          }
        }
        final keys = map.keys.toList()..sort((a, b) => b.compareTo(a));
        return keys.map((k) {
          final group = map[k]!;
          return GallerySection('day', dayLabel(group.first.when), group);
        }).toList();
    }
  }

  /// 日期有序时的零哈希分组。只有能证明 when == modified 且确实有序才使用；
  /// 任一 EXIF 拍摄时间覆盖或顺序不符都退回通用分组，结果语义不变。
  List<GallerySection>? _contiguousDateSections(List<MediaItem> list,
      {required bool month}) {
    if (list.length < 2 ||
        (sortId != 'modified-desc' && sortId != 'modified-asc')) {
      return null;
    }
    final ascending = sortId == 'modified-asc';
    final out = <GallerySection>[];
    var start = 0;
    var previousKey = -1;

    int keyOf(MediaItem item) {
      final d = item.modified;
      return month
          ? d.year * 100 + d.month
          : d.year * 10000 + d.month * 100 + d.day;
    }

    void flush(int end) {
      final group = list.sublist(start, end + 1);
      out.add(GallerySection(
        month ? 'month' : 'day',
        month
            ? '${list[start].modified.year} 年 ${list[start].modified.month} 月'
            : dayLabel(list[start].modified),
        group,
      ));
    }

    for (var i = 0; i < list.length; i++) {
      final item = list[i];
      if (item.shotAt != null) return null;
      final key = keyOf(item);
      if (previousKey < 0) {
        previousKey = key;
        continue;
      }
      if (key == previousKey) continue;
      if (ascending ? key < previousKey : key > previousKey) return null;
      flush(i - 1);
      start = i;
      previousKey = key;
    }
    flush(list.length - 1);
    // 通用实现始终按日期新→旧排段；升序只影响段内条目顺序。
    return ascending ? out.reversed.toList() : out;
  }

  /// Split one centre's items into per-type sections, in the centre's declared
  /// group order. Within a section the active sort is preserved.
  List<GallerySection> _groupSections(
      List<MediaItem> list, List<MediaGroup> groups) {
    final buckets = <MediaGroup, List<MediaItem>>{};
    for (final item in list) {
      final key =
          groups.isEmpty ? groupOf(item) : groupOfIn(item, groups.first.center);
      final bucket = buckets[key];
      if (bucket == null) {
        buckets[key] = [item];
      } else {
        bucket.add(item);
      }
    }
    return [
      for (final g in groups)
        if (buckets[g]?.isNotEmpty ?? false)
          GallerySection('group', g.label, buckets[g]!),
      for (final e in buckets.entries)
        if (!groups.contains(e.key))
          GallerySection('group', e.key.label, e.value),
    ];
  }

  MediaCenter? _centerOfPage(String id) {
    switch (id) {
      case 'center:visual':
        return MediaCenter.visual;
      case 'center:audio':
        return MediaCenter.audio;
      case 'center:other':
        return MediaCenter.other;
    }
    return null;
  }

  Map<String, int> counts() {
    if (_countsVersion != _version || _countsEpoch != _scopeEpoch) {
      _scheduleCounts();
    }
    return _countsCache;
  }

  /// 排队到「数据安静下来」再扫。
  ///
  /// 索引流式落库、批量派生元数据回写这些路径会在几百毫秒里连改十几次
  /// `_version`。旧实现是 `Duration.zero` 起跑，于是每次改动都被一次新扫描
  /// 接上：第一片刚跑完就被判作废、立刻重来，UI isolate 在整段里一直有
  /// 6ms 的切片在跑，帧就一直是 17–30ms。等一小会儿再起跑，一串改动只换
  /// 来一次真正跑完的扫描。
  static const int _countsSettleMs = 250;
  void _scheduleCounts() {
    if (_countsRunning) return;
    _countsRunning = true;
    _countsScheduledAt = perfOn || traceEnabled ? DateTime.now() : null;
    Future<void>.delayed(const Duration(milliseconds: _countsSettleMs),
        () => tracePhaseAsync('counts', _runCounts));
  }

  /// 全库计数：18 万条要遍历一遍，所以这里按「时间片」让出而不是按条数。
  ///
  /// 旧版每 256 条 `Future.delayed(1ms)`：18 万条就是 720 次让出，而
  /// 浏览器把定时器下限压到 ~4ms，仅等待就吃掉近 3 秒。改成每 8ms 干完
  /// 一批活再 `Duration.zero` 让出，让出次数与真实耗时挂钩，不再和条数绑定。
  Future<void> _runCounts() async {
    _countsStartedAt = perfOn ? DateTime.now() : null;
    final watch = traceEnabled ? (Stopwatch()..start()) : null;
    final version = _version;
    // 这一趟统计属于哪个 scope。盘级计数与来源计数**始终按全库**算（侧栏
    // 那一层列的是整机与各盘），只有「当前 scope 里的数字」受 scope 约束。
    final epoch = _scopeEpoch;
    final scope = scopeDrive;
    // 用枚举当 key 累加，最后再翻译成字符串键。
    // 旧版每条都拼 `'center:${center.name}'` 再查哈希表，18 万条就是 18 万次
    // 字符串插值 + 一次长串哈希，热路径上纯属自找。
    final byKind = <MediaKind, int>{};
    final byCenter = <MediaCenter, int>{};
    final groups = <MediaCenter, Map<MediaGroup, int>>{};
    // 侧栏「磁盘 / 文件夹」两层的计数，和 `all` 走同一个可见性门，父子
    // 数字才对得上（见 sidebar 里那句「这台电脑 ≥ 各盘之和」的注释）。
    final byDrive = <String, int>{};
    final byDriveBytes = <String, int>{};
    var totalBytes = 0;
    final bySource = <String, int>{};
    // 文件夹页的计数：按规范化目录聚合**直接**计数，循环结束后再沿祖先链
    // 累加成子树计数，点开目录就不用再扫全库。
    final byDirFileCounts = <String, int>{};
    var all = 0, fav = 0, recentCount = 0, detailCount = 0;
    final byCategory = <String, int>{};
    // 2027-01-02：格式审计与计数同趟分片算（见 _extAudit），
    // 不再在 sidebar build 里同步扫全库。
    final extByCenter = <String, Map<String, int>>{};
    final extByKind = <String, Map<String, int>>{};
    void extTally(Map<String, Map<String, int>> into, String bucket,
        String ext) {
      final m = into.putIfAbsent(bucket, () => <String, int>{});
      m[ext] = (m[ext] ?? 0) + 1;
    }
    var yields = 0;
    final slice = Stopwatch()..start();
    final snapshot = List<MediaItem>.from(items);
    // 规范化目录按目录缓存：`normalizeDir` 里有 toLowerCase + replaceAll，
    // 逐条算就是 20 万次字符串分配，而目录只有几万个。
    final dirKeyMemo = <String, String>{};
    for (var index = 0; index < snapshot.length; index++) {
      final i = snapshot[index];
      if (isTypeShown(i.ext)) {
        extTally(extByKind, i.kind.name, i.ext);
        extTally(extByCenter, centerOf(i).name, i.ext);
        if (hasAudibleAudio(i)) {
          extTally(extByCenter, MediaCenter.audio.name, i.ext);
        }
        final dl = driveOf(i);
        // 盘级 / 来源级计数始终按全库：侧栏那一层列的是整机与各盘，
        // 父节点（这台电脑）不该比子节点少。
        if (dl != null) {
          byDrive[dl] = (byDrive[dl] ?? 0) + 1;
          byDriveBytes[dl] = (byDriveBytes[dl] ?? 0) + i.size;
        }
        totalBytes += i.size;
        bySource[i.sourceId] = (bySource[i.sourceId] ?? 0) + 1;
        final dirKey = dirKeyMemo[i.dir] ??= normalizeDir(i.dir);
        byDirFileCounts[dirKey] = (byDirFileCounts[dirKey] ?? 0) + 1;
        // 以下才是「当前 scope 里看得见多少」：盘外的条目不进这些桶。
        if (scope == null || dl == scope) {
          all++;
          byKind[i.kind] = (byKind[i.kind] ?? 0) + 1;
          final center = centerOf(i);
          byCenter[center] = (byCenter[center] ?? 0) + 1;
          if (hasAudibleAudio(i)) {
            byCenter[MediaCenter.audio] =
                (byCenter[MediaCenter.audio] ?? 0) + 1;
          }
          final bucket = groups.putIfAbsent(center, () => <MediaGroup, int>{});
          final group = groupOfIn(i, center);
          bucket[group] = (bucket[group] ?? 0) + 1;
          // 双归属视频在听觉中心也要有分组计数，否则视频胶囊恒 0。
          if (hasAudibleAudio(i)) {
            final ab = groups.putIfAbsent(
                MediaCenter.audio, () => <MediaGroup, int>{});
            ab[MediaGroup.videoAudio] = (ab[MediaGroup.videoAudio] ?? 0) + 1;
          }
          for (final cat in userCategories) {
            if (cat.matches(i)) {
              byCategory[cat.id] = (byCategory[cat.id] ?? 0) + 1;
            }
          }
          if (favorites.contains(i.rel)) fav++;
          if (recent.containsKey(i.rel)) recentCount++;
          if (detailSeen.containsKey(i.rel)) detailCount++;
        }
      }
      // 切片预算 6ms：以前是 16ms，等于每一片都吃掉一整帧，计数在跑的时候
      // 界面必然掉帧。切小一点只是多让出几次，总工作量不变。
      if ((index & 31) == 31 && slice.elapsedMilliseconds >= 6) {
        yields++;
        slice.reset();
        await Future<void>.delayed(Duration.zero);
        if (version != _version || epoch != _scopeEpoch) {
          _countsRunning = false;
          _scheduleCounts();
          if (watch != null) {
            traceLog('COUNTS abort items=${snapshot.length}'
                ' ms=${watch.elapsedMilliseconds} yields=$yields');
          }
          return;
        }
      }
    }
    final c = <String, int>{
      for (final e in byKind.entries) e.key.category: e.value,
      for (final e in byCenter.entries) 'center:${e.key.name}': e.value,
    };
    for (final e in byCategory.entries) {
      c['cat:${e.key}'] = e.value;
    }
    c['all'] = all;
    c['favorites'] = fav;
    c['recent'] = recentCount;
    c['recentViewed'] = detailCount;
    final sets = _collectionsVisible?.length ?? 0;
    c['smart'] = sets;
    c['collections'] = sets;
    _countsCache = c;
    _countsVersion = version;
    _countsEpoch = epoch;
    _driveCounts = byDrive;
    _driveBytes = byDriveBytes;
    _totalBytesCache = totalBytes;
    _sourceCounts = bySource;
    // 索引换了一版：顶层目录缓存要重新枚举（新插的盘、拔掉的盘都在这时对上）。
    _dirChildren.clear();
    // 递归口径：把每个目录的直接计数沿祖先链累加上去。`fileCountInDir` 拿到
    // 的才是「这个目录连同所有子目录里的文件数」，和 path: 页的过滤口径一致。
    // 不做这一步，树里显示 3、点进去看到 30。目录只有几万、每条沿 5~8 层祖先
    // 走一遍，比切页时再扫全库便宜得多（也省掉了每次都逐条前缀比对）。
    final dirTreeCounts = <String, int>{};
    // 尾巴也分片：几万目录沿祖先链累加是一整块同步活，counts 落地那帧
    // 正撞载入成功反馈，不能在这里再堵一次。
    var dirTick = 0;
    final dirSlice = Stopwatch()..start();
    for (final e in byDirFileCounts.entries) {
      var k = e.key;
      while (true) {
        dirTreeCounts[k] = (dirTreeCounts[k] ?? 0) + e.value;
        final cut = k.lastIndexOf('/');
        if (cut <= 0) break;
        var parent = k.substring(0, cut);
        if (parent.length == 2 && parent[1] == ':') parent = '$parent/';
        if (parent == k) break;
        k = parent;
      }
      if ((++dirTick & 511) == 511 && dirSlice.elapsedMilliseconds >= 6) {
        await Future<void>.delayed(Duration.zero);
        dirSlice.reset();
        if (version != _version || epoch != _scopeEpoch) {
          _countsRunning = false; _scheduleCounts(); return;
        }
      }
    }
    _dirFileCounts = dirTreeCounts;
    _groupCountsCache
      ..clear()
      ..addAll({for (final e in groups.entries) e.key.name: e.value});
    _groupCountsVersion = version;
    // 格式审计随计数落地：排序只碰几十个 ext 键，同步可接受。
    Map<String, int> extSorted(Map<String, int> m) {
      final entries = m.entries.toList()
        ..sort((a, b) {
          final byCount = b.value.compareTo(a.value);
          return byCount != 0 ? byCount : a.key.compareTo(b.key);
        });
      return {for (final e in entries) e.key: e.value};
    }

    _extAuditCache = {
      for (final e in extByCenter.entries)
        'center:${e.key}': extSorted(e.value),
      for (final e in extByKind.entries) 'kind:${e.key}': extSorted(e.value),
    };
    _extAuditKey = '$version|${hiddenTypes.length}';
    _countsRunning = false;
    if (watch != null) {
      traceLog('COUNTS done items=${snapshot.length}'
          ' ms=${watch.elapsedMilliseconds} yields=$yields'
          ' queued=${_countsScheduledAt == null ? 0 : DateTime.now().difference(_countsScheduledAt!).inMilliseconds}');
    }
    if (perfOn) {
      perfMark('counts', data: {
        'items': snapshot.length,
        'ms': _countsStartedAt == null
            ? 0
            : DateTime.now().difference(_countsStartedAt!).inMilliseconds,
        'yields': yields,
        'queued': _countsScheduledAt == null
            ? 0
            : _countsStartedAt == null
                ? 0
                : _countsStartedAt!
                    .difference(_countsScheduledAt!)
                    .inMilliseconds,
      });
    }
    notifyListeners();
  }

  /// 「最近」的角标跟随当前口径：查看详情 / 预览是两条独立时间线。
  int get recentBadgeCount =>
      counts()[recentMode == 'previewed' ? 'recent' : 'recentViewed'] ?? 0;
  int get recentViewedCount => counts()['recentViewed'] ?? 0;
  int get recentPreviewedCount => counts()['recent'] ?? 0;

  /// Count by presentation centre, used by the sidebar and the status bar.
  int centerCount(MediaCenter center) => counts()['center:${center.name}'] ?? 0;

  int smartCount(SmartSet set) {
    final now = DateTime.now();
    return visibleItems.where((i) => set.test(i, now)).length;
  }

  List<MediaItem> smartItems(SmartSet set) {
    final now = DateTime.now();
    return visibleItems.where((i) => set.test(i, now)).toList()
      ..sort((a, b) => b.when.compareTo(a.when));
  }

  List<MediaItem> onThisDay() {
    final now = DateTime.now();
    final list = visibleItems
        .where((i) =>
            i.when.year != now.year &&
            i.when.month == now.month &&
            i.when.day == now.day)
        .toList()
      ..sort((a, b) => b.when.compareTo(a.when));
    return list;
  }

  List<MediaItem> recentAdds(int limit) {
    final now = DateTime.now();
    final list = visibleItems
        .where((i) => now.difference(i.when).inDays < 21)
        .toList()
      ..sort((a, b) => b.when.compareTo(a.when));
    return list.take(limit).toList();
  }

  List<MediaItem> topPhotos(int limit) {
    final list = visibleItems.where((i) => i.kind == MediaKind.image).toList()
      ..sort((a, b) => b.size.compareTo(a.size));
    return list.take(limit).toList();
  }

  List<String> autoTags(MediaItem i) {
    final out = <String>[];
    if (i.ext == 'gif') out.add('动图');
    if (i.kind == MediaKind.video && (i.duration ?? 999) < 30) out.add('短片');
    if (i.size > 100 * 1024 * 1024) out.add('大文件');
    if (i.kind == MediaKind.image && (i.width ?? 0) >= 3000) out.add('高分辨率');
    if (_screenshotRe.hasMatch(i.name.toLowerCase())) out.add('截图');
    if (i.kind == MediaKind.design) out.add('设计素材');
    if (i.kind == MediaKind.html) out.add('可运行');
    return out;
  }

  static final RegExp _screenshotRe = RegExp(r'screenshot|screen shot|截屏|屏幕快照');

  /* ---------------- selection ---------------- */
  MediaItem? get selectedItem {
    if (selected.isEmpty) return null;
    return _selectedItems[selected.last];
  }

  /// 批量页带入的选中项快照。
  ///
  /// [setPage] 换页会清空当前选中，所以进批量页之前先把这批 id 存下来；
  /// 批量页按这份快照解析条目，而不是换页后已经空掉的 [selected]。
  List<String> batchSelectionIds = const [];

  /// 从选择条带选中项进入批量编辑页。
  void openBatchEdit() {
    batchSelectionIds = selected.toList(growable: false);
    setPage('batchEdit');
  }

  /// 批量页当前要处理的条目：按快照在索引里解析。
  ///
  /// 解析不到的（已被移出索引、或不在本机索引里）不在这张表上凭空造条目，
  /// 由页面在清单里按「不在本机索引里，改不了」标出并阻止勾选。
  List<MediaItem> get batchItems => [
        for (final i in items)
          if (batchSelectionIds.contains(i.id)) i,
      ];

  String? _pageFlipId;
  DateTime _pageFlipAt = DateTime.fromMillisecondsSinceEpoch(0);

  void setPage(String id) {
    final now = DateTime.now();
    // 连点侧栏同一个入口：第二下是手抖，不是「又要重扫一遍」。
    // 真换了目标就立刻放行——用户连点两个不同页面是明确意图。
    if (id != page) {
      if (id == _pageFlipId && now.difference(_pageFlipAt).inMilliseconds < 400)
        return;
      _pageFlipId = id;
      _pageFlipAt = now;
    }
    // scope 变了（切到另一个盘 / 离开盘）：计数与视图都按新的一份算。
    // 注意这里**只动世代号，不动数据版本**——数据本体没变，切回来要能命中缓存。
    final beforeScope = scopeDrive;
    final beforePage = page;
    if (id != page) {
      filterGroup = null;
      // 只有「在同一栏里继续往下一层」才留一步可退（盘 → 它的目录、
      // 目录 → 它的子目录）。从侧栏切中心 / 切盘 / 切文件夹 / 切来源都是
      // 第一性导航：既没有「上一级」可言，也不该点亮返回键，所以把栈清空。
      // 2027-01-02 修正：门禁 L4 与人工清单 B8 口径是跨页一步步退
      // （全部→C盘→集合→退→退），清栈使回退键永不亮、L4 必红。
      // 每次真换页都留一步，栈上限 40 已有防膨胀；_drillsInto 保留
      // 作层级判定参考，不再决定是否留栈。
      _pushNav();
      _holdNavFocus();
    }
    page = id;
    // 进分类页清无关格式勾选（2027-01-01 业主定分类-类型同步）：
    // 上个分类/板块勾的格式若不在这个分类里，留着只会把本页筛空
    // 还看不出为什么。相关勾选保留（视频双归属、网页两边都算），
    // 离开分类去普通页不清——格式是跨板块的精细化。
    final center = currentCenter;
    if (center != null && filterExts.isNotEmpty) {
      filterExts.removeWhere((ext) => !extRelevantToCenter(ext, center));
    }
    // 换页证据：回归只靠日志判「页面到底停在哪儿」。`CMD page=…` 紧跟着一行
    // `DBG page <from> -> <to>` 就说明命令生效了；若是外部鼠标点了侧栏，那一行
    // 的前一行不是命令，据此能把「命令没生效」和「有人动了窗口」分开——两者
    // 在日志里都表现为后续 `DBG back cmd page=…` 落在一个不相干的页上。
    if (traceEnabled && beforePage != id)
      traceLog('DBG page $beforePage -> $id');
    if (scopeDrive != beforeScope) _scopeEpoch++;
    // 进到一个「从没索引过」的盘：不静默跑分钟级的活，先出许可条。
    //
    // 这里**必须同步**：以前写成 `Future.delayed(400ms)` 再做，等于每次切页
    // 都挂一个定时器——在 flutter_test 里这就是「A Timer is still pending」，
    // 在生产里则是「切得快的人根本看不到许可条」。
    final d = scopeDrive;
    if (d != null &&
        localOnline &&
        isDriveOnline(d) &&
        driveScannedAt[d] == null &&
        pendingHeavy == null &&
        !heavyRunning) {
      offerDriveIndex(d);
    }
    // 从图片页带着列宽瀑布流走进听觉页：那个视图对音频没有意义（等宽横条
    // 会被摆成一排方块），就地换成行式。反过来不管——图片页需要它。
    if (audioContext && view == LibraryView.waterfall)
      view = LibraryView.masonry;
    selected.clear();
    _selectedItems.clear();
    anchorId = null;
    _bumpSelection();
    notifyListeners();
  }

  /* ---------------- 页面回退 ----------------
     只记「页 / 视图 / 查询」三件状态：滚动偏移本来就有独立槽位存档
     （[scrollKey] = page|view），回退时窗口自己会回到原位，不用重复记。
     推栈只发生在真正换页的地方（setPage），所以点侧栏、点盘符、进集合
     都会留下一步；在同页里换视图不会把栈撑满。 */
  final List<NavPoint> _nav = [];

  /* ---------------- 导航短焦点 ----------------
     切页 / 切视图 / 改筛选时，用户是在「跳」不是在「看」：新页面第一屏要
     解几十张卡片，如果构视图同时满速扫 18.9 万条，第一屏就出不来。
     短焦点把后台压住 400ms，让首屏先落地；到点自动放开，用户不动后台接着干。

     预览开着的时候不抢：那边的图才是用户此刻盯着的东西。 */
  FocusHandle? _navFocus;
  Timer? _navFocusTimer;

  void _holdNavFocus() {
    if (TaskScheduler.instance.hasFocus) return;
    _navFocus?.end();
    final h = TaskScheduler.instance.beginFocus('nav');
    _navFocus = h;
    _navFocusTimer?.cancel();
    _navFocusTimer = Timer(const Duration(milliseconds: 400), () {
      if (!identical(_navFocus, h)) return;
      h.end();
      _navFocus = null;
    });
  }

  /// 有地方可退：要么还有上一页，要么当前有查询（回退先把搜索退掉）。
  /// 有地方可退：只有「同一栏里往下钻」留下的层级。
  ///
  /// 侧栏切中心 / 切盘 / 切文件夹 / 切来源是第一性导航，`setPage` 会把栈清掉，
  /// 所以这里不再看查询：搜索词不是一级目录，不该让返回键亮起来
  /// （退搜索仍走 Esc / 搜索框自己的清除）。
  bool get canGoBack => _nav.isNotEmpty || inspectorBack.isNotEmpty;
  int get navDepth => _nav.length;

  /// 从 [from] 到 [to] 是不是「同一栏里继续往下一层」。
  ///
  /// 三种算往下钻，其余（切中心、切来源、平级换目录）都是第一性导航：
  /// - 盘页 → 这个盘里的目录（`drive:C` → `path:C:/Users`）
  /// - 目录页 → 它自己的子目录（`path:C:/Users` → `path:%USERPROFILE%`）
  /// - 任何页 → 集合详情（`col:…`）：集合是从当前这一页点开的一层，
  ///   它自己有明确的来路，「退回去」就是回到点开它的那一页。
  // ignore: unused_element
  bool _drillsInto(String from, String to) {
    // 集合详情没有「上一级目录」这个概念，它只能退回点开它的那一页；
    // 不留这一步，顶栏的回退键就永远不亮，用户进去之后没有出口。
    if (to.startsWith('col:')) return true;
    if (!to.startsWith('path:')) return false;
    final target = normalizeDir(to.substring(5));
    if (from.startsWith('path:')) {
      final here = normalizeDir(from.substring(5));
      final prefix = here.endsWith('/') ? here : '$here/';
      return target != here && target.startsWith(prefix);
    }
    if (from.startsWith('drive:')) {
      final letter = from.substring(6).toLowerCase();
      return target.startsWith('$letter:/');
    }
    return false;
  }

  void _pushNav() {
    _nav.add(NavPoint(
      page: page,
      view: view,
      query: query,
      selection: selected.toList(growable: false),
    ));
    // 栈不是日志，40 步足够，再深也没人会按那么多次。
    if (_nav.length > 40) _nav.removeAt(0);
  }

  /// 按 id 在当前索引里还原一份选中，供 [goBack] 用。
  ///
  /// 只认还解析得到的 id：文件被移走 / 被筛掉的不硬造条目，选中数量
  /// 因此可能少于离开时，但不会指向一个不存在的东西。
  void _restoreSelection(List<String> ids) {
    if (ids.isEmpty) return;
    final want = ids.toSet();
    for (final i in items) {
      if (!want.remove(i.id)) continue;
      selected.add(i.id);
      _selectedItems[i.id] = i;
      if (want.isEmpty) break;
    }
  }

  /// 回退一步。返回 false 表示已经在起点。
  bool goBack() {
    // 信息栏同目录/相似跳转是最近的一步，先退它，逐级回到最开始的文件；
    // 退完才轮到搜索与页面栈（顶栏箭头与 Alt+← 共用这一条）。
    if (inspectorBackPop()) return true;
    if (query.isNotEmpty) {
      // 搜索不是「另一页」，但用户按回退时最先想退掉的就是它。
      setQuery('');
      if (traceEnabled) traceLog('DBG back -> query cleared');
      return true;
    }
    if (_nav.isEmpty) return false;
    final p = _nav.removeLast();
    page = p.page;
    view = p.view;
    query = p.query;
    filterGroup = null;
    selected.clear();
    _selectedItems.clear();
    anchorId = null;
    // 选中跟着一起回来：退回去的是「刚离开的那一页」，不是一页空壳。
    _restoreSelection(p.selection);
    _bumpSelection();
    notifyListeners();
    if (query.trim().isNotEmpty && localOnline) _searchLocal(query.trim());
    if (traceEnabled) {
      traceLog('DBG back -> page=$page view=${view.name} depth=${_nav.length}');
    }
    return true;
  }

  /// 只看中心内的某一类型；再次点同一类型回到整个中心。
  void toggleGroupFilter(MediaGroup g) {
    filterGroup = filterGroup == g ? null : g;
    notifyListeners();
  }

  /// 本中心内各类型的数量，用于类型入口上的计数。
  /// 与侧栏计数共用同一个后台分批任务，绝不在 build 中全表扫描。
  Map<MediaGroup, int> groupCounts(MediaCenter center) {
    if (_groupCountsVersion != _version) _scheduleCounts();
    return _groupCountsCache[center.name] ?? const {};
  }

  void setQuery(String value) {
    if (value != query) _hitPaths.clear();
    query = value;
    // 每敲一个字都换一次 key，构视图跟着重扫。短焦点让新结果的第一批
    // 先出来，而不是让「上一轮扫描」和「这一轮扫描」在同一个 UI 线程上打架。
    if (value.isNotEmpty) _holdNavFocus();
    notifyListeners();
    // 一个汉字也可能是结构化条件（「竖」「暖」），所以不再要求 ≥2 字符。
    if (localOnline && value.trim().isNotEmpty) {
      _searchLocal(value.trim());
    }
  }

  /// 拉取重复图片分组。服务端多索引哈希聚类（期望 O(n+候选对)），结果按索引生成时间缓存。
  Future<void> loadDups({bool force = false}) async {
    if (dupsLoading) return;
    if (!force && dups != null) return;
    if (!localOnline) {
      // 无服务绝不无限转圈：落错误空态，页面给可操作提示。
      dupsError = '本机索引服务未连接';
      notifyListeners();
      return;
    }
    dupsLoading = true;
    dupsError = null;
    notifyListeners();
    try {
      final report =
          await LocalService.fetchDups().timeout(const Duration(seconds: 20));
      if (report != null) {
        dups = report;
      } else {
        dupsError = '索引服务无响应';
      }
    } on TimeoutException {
      dupsError = '比对超时，索引服务可能正忙';
    } catch (_) {
      dupsError = '比对失败';
    } finally {
      dupsLoading = false;
      notifyListeners();
    }
  }

  /// Search the full machine index, not just the slice already loaded.
  /// Results are merged as normal library rows, so preview / favorite / tags
  /// keep working without a separate result screen.
  Future<void> _searchLocal(String needle) async {
    final generation = ++_searchGeneration;
    final page = await LocalService.fetchIndex(query: needle, limit: 400);
    if (generation != _searchGeneration || page == null) return;
    final source = _ensureLocalSource();
    // 每个文件对着全量 items 线性找会退化成 O(n·m)；先建集合一次做完。
    final known = {for (final i in items) i.absPath};
    var added = 0;
    for (final file in page.files) {
      if (!isCollectedExt(extOf(file.name))) continue;
      if (_pathUnderHidden(file.path)) continue;
      if (!known.add(file.path)) continue;
      items.add(MediaItem(
        sourceId: source.id,
        rel: file.path,
        name: file.name,
        dir: file.dir,
        kind: kindForName(file.name),
        size: file.size,
        modified: file.modified,
        createdAt: file.modified,
        absPath: file.path,
        shotAt: file.shotMs == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(file.shotMs!),
        camera: file.camera,
        pixelWidth: file.width,
        pixelHeight: file.height,
        dhash: file.dhash,
        avgRgb: file.rgb,
        luma: file.luma,
        audio: file.audio,
      ));
      added++;
    }
    localLoaded = items.where((i) => i.sourceId == source.id).length;
    // 服务端命中表：本次查询里所有命中的路径，而不只是新加进来的那些。
    // 命中表变了就一定要通知——即使没有新增条目，视图也需要按新命中重算一次。
    _hitPaths
      ..clear()
      ..addAll(page.files.map((f) => f.path));
    _invalidateCaches();
    notifyListeners();
  }

  /// 当前是不是「只有音频」的语境：听觉中心或旧的音频类型页。
  ///
  /// 这个判断只为一件事服务：**听觉没有「竖向瀑布流」**。列宽瀑布流的逻辑是
  /// 宽度固定、高度随竖图拉长，那是给照片用的；音频卡是等高的横条，套进去
  /// 只会得到一排高矮相同的方块，白占一屏。所以音频语境里直接不给这个选项。
  bool get audioContext =>
      page == 'center:audio' || page == 'audio';

  /// 当前语境下能选的视图。音频少了列宽瀑布流，其余都在。
  List<LibraryView> get availableViews => audioContext
      ? const [
          LibraryView.masonry,
          LibraryView.grid,
          LibraryView.timeline,
          LibraryView.list,
          LibraryView.table,
        ]
      : LibraryView.values;

  void setView(LibraryView v) {
    // 音频页被旧设置带进列宽瀑布流时，落回行式：那里才有「宽度 = 时长」。
    if (audioContext && v == LibraryView.waterfall) v = LibraryView.masonry;
    if (v != view) _holdNavFocus();
    // 视图只有三处会被改：这里（点按钮 / 命令通道）、init 里的存档恢复、
    // goBack 的栈回退。把「从什么改成什么」记下来，日志里能区分「谁动的」，
    // 下次再遇到「点了好像没生效」就不用靠猜。
    if (traceEnabled && v != view) {
      traceLog('DBG view ${view.name} -> ${v.name}');
    }
    view = v;
    _persistPrefs();
    notifyListeners();
  }

  void setDensity(int d) {
    final v = d.clamp(0, 2);
    if (v == density) return;
    density = v;
    _persistPrefs();
    notifyListeners();
  }

  /// 密度对目标列宽/行高的倍率，标尺见 [DisplayScale.density]
  /// （0.88 / 1.0 / 1.14，步距对称收敛，不再一跳差两列）。
  double get densityScale => DisplayScale.density[density.clamp(0, 2)];

  void setUiScale(double v) {
    final next = DisplayScale.clampUi(v);
    if (next == uiScale) return;
    uiScale = next;
    _persistPrefs();
    notifyListeners();
  }

  /// 当前视图到底吃不吃密度。
  ///
  /// 只有「一屏铺多少张」是密度能改的东西：瀑布流与网格改列宽，列表改行高。
  /// 时间轴是月格，尺寸由日历格子决定，塞一个密度档只会让按钮点了没反应，
  /// 所以工具栏直接不给这个钮。
  bool get viewSupportsDensity => switch (view) {
        LibraryView.waterfall ||
        LibraryView.masonry ||
        LibraryView.grid ||
        LibraryView.list =>
          true,
        // 表格行高由「一格里放得下几个字」决定，不由「一屏铺几张」决定；
        // 给它挂一个密度档只会让单元格高度忽高忽低。
        LibraryView.timeline || LibraryView.table => false,
      };

  void setCollectionRows(bool rows) {
    if (rows == collectionRows) return;
    collectionRows = rows;
    _persistPrefs();
    notifyListeners();
  }

  /// 集合页页签：`smart` / `tag` / `manual`。
  void setCollectionsTab(String tab) {
    if (tab == collectionsTab) return;
    collectionsTab = tab;
    notifyListeners();
  }

  void setSort(String id) {
    if (sortId == id) return;
    sortId = id;
    _persistPrefs();
    // 排序换了，旧的深位置在新顺序里没有意义：明确回到顶部。
    resetScroll(scrollKey);
  }

  void toggleGroup() {
    groupByDay = !groupByDay;
    _persistPrefs();
    notifyListeners();
  }

  /// 用户选择分组方式。默认分类页写 [centerGroupId]（可回 'default'），
  /// 不污染普通页的 [groupId]，反之亦然。
  void setGroupMode(String id) {
    if (page.startsWith('center:')) {
      // 分类内不接受「按分类/按类型」（嵌套矛盾，见 groupModesForPage）。
      if (id != 'default' && !groupModesForPage.any((g) => g.id == id)) {
        return;
      }
      centerGroupId = id;
    } else {
      if (!kGroupModes.any((g) => g.id == id)) return;
      groupId = id;
    }
    _persistPrefs();
    notifyListeners();
  }

  /// 首页档位：modules / grid / list。
  void setHomeView(String id) {
    if (!const ['modules', 'grid', 'list'].contains(id)) return;
    if (homeView == id) return;
    homeView = id;
    _persistPrefs();
    notifyListeners();
  }

  /// 首页类型胶囊。只认那五个值，别的静默忽略。
  void setHomeFilter(String id) {
    if (!const ['all', 'image', 'video', 'audio', 'doc'].contains(id)) return;
    if (homeFilter == id) return;
    homeFilter = id;
    notifyListeners();
  }

  void toggleFilter(String key, [String? value]) {
    switch (key) {
      case 'fav':
        filterFav = !filterFav;
      case 'category':
        // 旧入口兼容：文件类型筛选已全上下文去掉（左边类型已定大类），
        // 强选静默忽略，不崩不丢其它条件。
        return;
      case 'size':
        filterSize = filterSize == value ? null : value;
      case 'time':
        filterTime = filterTime == value ? null : value;
      case 'tag':
        filterTag = filterTag == value ? null : value;
    }
    notifyListeners();
  }

  void clearFilters() {
    query = '';
    filterExts.clear();
    filterQuick.clear();
    advConds.clear();
    advMode = 'all';
    filterFav = false;
    filterSize = null;
    filterTime = null;
    filterTag = null;
    filterGroup = null;
    notifyListeners();
  }

  /// 格式精细筛选开关（多选）。普通切页不自动清：格式是跨板块的
  /// 精细化，与分类/集合上下文叠加生效，chips 上可见可撤；但进
  /// 分类页时清与该分类无关的勾选（见 setPage），且在分类页内
  /// 不许新勾无关格式——勾了筛空本页、混淆视听（2027-01-01
  /// 业主定分类-类型同步）。侧栏格式菜单先切到对应分类再勾，
  /// 到这里时已是相关格式，不受影响。撤勾永远放行。
  void toggleFilterExt(String ext) {
    if (!filterExts.remove(ext)) {
      final center = currentCenter;
      if (center != null && !extRelevantToCenter(ext, center)) return;
      filterExts.add(ext);
    }
    notifyListeners();
  }

  void toggleQuickFilter(String id) {
    if (!kQuickFilters.containsKey(id)) return;
    if (!filterQuick.remove(id)) filterQuick.add(id);
    notifyListeners();
  }

  void addAdvCond() {
    advConds.add(AdvCond('name', 'contains', ''));
    notifyListeners();
  }

  void updateAdvCond(int index, {String? field, String? op, String? value}) {
    if (index < 0 || index >= advConds.length) return;
    final c = advConds[index];
    if (field != null && field != c.field) {
      c.field = field;
      c.op = advFieldDef(field)?.ops.first ?? 'contains';
    }
    if (op != null) c.op = op;
    if (value != null) c.value = value;
    notifyListeners();
  }

  void removeAdvCond(int index) {
    if (index < 0 || index >= advConds.length) return;
    advConds.removeAt(index);
    notifyListeners();
  }

  void setAdvMode(String mode) {
    if (mode != 'all' && mode != 'any') return;
    advMode = mode;
    notifyListeners();
  }

  Map<String, int> _extFacetCache = const {};
  String _extFacetKey = '';

  /// 当前板块内各格式计数（格式精细筛选的候选）。口径：当前页范围
  /// （分类/类型/收藏/最近按页判定，集合页按当前结果）∩ 展示口径，
  /// 不叠加其它筛选——计数是「这个板块里有什么格式」，不是命中数。
  /// O(n) 一遍并按页/分组/数据版本缓存，面板重建不重扫。
  Map<String, int> get formatFacets {
    final key = '$page|${filterGroup?.name}|$_version|${hiddenTypes.length}';
    if (_extFacetKey == key) return _extFacetCache;
    final counts = <String, int>{};
    void tally(MediaItem i) {
      if (!isTypeShown(i.ext)) return;
      counts[i.ext] = (counts[i.ext] ?? 0) + 1;
    }

    if (page.startsWith('col:') || page.startsWith('cat:') ||
        page.startsWith('smart:')) {
      for (final i in filteredForSelection()) {
        tally(i);
      }
    } else {
      for (final i in items) {
        if (!_inFacetScope(i)) continue;
        tally(i);
      }
    }
    final sorted = counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    _extFacetKey = key;
    return _extFacetCache = {for (final e in sorted) e.key: e.value};
  }

  bool _inFacetScope(MediaItem i) {
    if (page.startsWith('center:')) {
      final center = MediaCenter.values.byName(page.substring(7));
      if (!inCenter(i, center)) return false;
      final g = filterGroup;
      return g == null || groupOf(i) == g;
    }
    return switch (page) {
      'photo' || 'video' || 'audio' || 'document' || 'code' =>
        i.kind.category == page,
      'favorites' => favorites.contains(i.rel),
      'recent' => recent.containsKey(i.rel) || detailSeen.containsKey(i.rel),
      _ => true,
    };
  }

  Map<String, Map<String, int>> _extAuditCache = const {};
  String _extAuditKey = '';

  /// 格式审计（2026-12-31 业主定：格式并进左边类型按钮的二级菜单，
  /// 在那里审计和开关）：某分类 / 某类型内各格式计数，全库口径
  /// ∩ 展示口径，不叠加筛选——审计看的是「这一类里有什么、各多少」。
  /// 一遍 O(n) 同时算三分类与各 kind，按数据版本+显隐缓存，菜单
  /// 里开关多选反复重建不重扫。双归属视频在视觉、听觉各记一份，
  /// 与 inCenter 同口径。
  Map<String, Map<String, int>> get _extAudit {
    final key = '$_version|${hiddenTypes.length}';
    if (_extAuditKey == key) return _extAuditCache;
    // 2027-01-02：大库不在 build 里同步扫（实测 43 万条 sidebar
    // 单帧 build 219ms，F4 必红）。审计已并入 _runCounts 分片，
    // 这里只排队并返回旧缓存，计数落地 notify 后自然刷新。
    // 小库（测试夹具）保持同步，断言口径不变。
    if (items.length > 20000) {
      _scheduleCounts();
      return _extAuditCache;
    }
    final byCenter = <String, Map<String, int>>{};
    final byKind = <String, Map<String, int>>{};
    void tally(Map<String, Map<String, int>> into, String bucket, String ext) {
      final m = into.putIfAbsent(bucket, () => <String, int>{});
      m[ext] = (m[ext] ?? 0) + 1;
    }

    for (final i in items) {
      if (!isTypeShown(i.ext)) continue;
      tally(byKind, i.kind.name, i.ext);
      tally(byCenter, centerOf(i).name, i.ext);
      if (hasAudibleAudio(i)) tally(byCenter, MediaCenter.audio.name, i.ext);
    }
    Map<String, int> sorted(Map<String, int> m) {
      final entries = m.entries.toList()
        ..sort((a, b) {
          final byCount = b.value.compareTo(a.value);
          return byCount != 0 ? byCount : a.key.compareTo(b.key);
        });
      return {for (final e in entries) e.key: e.value};
    }

    _extAuditKey = key;
    return _extAuditCache = {
      for (final e in byCenter.entries) 'center:${e.key}': sorted(e.value),
      for (final e in byKind.entries) 'kind:${e.key}': sorted(e.value),
    };
  }

  /// 某分类（视觉/听觉/其它）内各格式计数，降序。
  Map<String, int> formatFacetsForCenter(MediaCenter center) =>
      _extAudit['center:${center.name}'] ?? const {};

  /// 某类型（图片/视频/音频…）内各格式计数，降序。
  Map<String, int> formatFacetsForKind(MediaKind kind) =>
      _extAudit['kind:${kind.name}'] ?? const {};

  void select(MediaItem item,
          {bool toggle = false,
          bool range = false,
          required List<MediaItem> list}) =>
      traceCalc('select', () {
        // 从网格上点选是「换了个目标」，后退栈没有意义了；只有面板内部跳转
        // （inspectorJumpTo / inspectorBackPop）会把这一支留住。
        if (!_keepInspectorHistory) inspectorBack.clear();
        if (range && anchorId != null) {
          final a = list.indexWhere((i) => i.id == anchorId);
          final b = list.indexWhere((i) => i.id == item.id);
          if (a >= 0 && b >= 0) {
            final start = a < b ? a : b;
            final end = a < b ? b : a;
            for (var i = start; i <= end; i++) {
              selected.add(list[i].id);
              _selectedItems[list[i].id] = list[i];
            }
          }
        } else if (toggle) {
          if (selected.remove(item.id)) {
            _selectedItems.remove(item.id);
          } else {
            selected.add(item.id);
            _selectedItems[item.id] = item;
          }
          anchorId = item.id;
        } else {
          selected
            ..clear()
            ..add(item.id);
          _selectedItems
            ..clear()
            ..[item.id] = item;
          anchorId = item.id;
        }
        // 只通知选中态，不惊动整棵壳层：点卡片要的是下一帧就见到边框。
        _bumpSelection();
        // 「最近查看」的时间线要跟着更新，但它只改计数，不重排当前网格。
        markDetailViewed(item);
      });

  void clearSelection() => traceCalc('clearSelection', () {
        if (selected.isEmpty && anchorId == null) return;
        selected.clear();
        _selectedItems.clear();
        anchorId = null;
        inspectorBack.clear();
        _bumpSelection();
      });

  /// 面板内跳转到另一个文件的详情（不开预览），并记住来路。
  ///
  /// 栈上限 40（与页面栈同口径）；跳回栈里已有的文件等于退到那一层，
  /// 截断其后条目，不让 A→B→A→B 把栈越叠越深、返回键永远退不完。
  void inspectorJumpTo(MediaItem item) {
    final cur = selectedItem;
    if (cur != null && cur.id == item.id) return;
    final at = inspectorBack.indexWhere((e) => e.id == item.id);
    if (at >= 0) {
      inspectorBack.removeRange(at, inspectorBack.length);
    } else if (cur != null) {
      inspectorBack.add(cur);
      if (inspectorBack.length > 40) inspectorBack.removeAt(0);
    }
    _keepInspectorHistory = true;
    select(item, list: const []);
    _keepInspectorHistory = false;
    // select 已经通知过一轮，这里栈变了需要再通知一次（返回条要出现）。
    _bumpSelection();
  }

  /// 面板后退一层。成功返回 true。
  ///
  /// 栈里文件已被移出索引时跳过它继续退，不把选中指向不存在的东西；
  /// 全失效则清栈返回 false，交给页面栈。
  bool inspectorBackPop() {
    while (inspectorBack.isNotEmpty) {
      final prev = inspectorBack.removeLast();
      if (!items.any((e) => e.id == prev.id)) continue;
      _keepInspectorHistory = true;
      select(prev, list: const []);
      _keepInspectorHistory = false;
      _bumpSelection();
      return true;
    }
    return false;
  }

  String? _similarForKey;
  List<(MediaItem, String)> _similarForCache = const [];

  /// 信息栏「相似文件」：与同目录异曲同工的另一个出口。
  ///
  /// 信号按强度叠加：相似簇（比例/色调/项目）> 画面指纹距离 >
  /// 共同标签 > 同专辑 > 同艺人 > 文件名相近 > 同拍摄设备 >
  /// 通用兜底（同目录同格式/大小时间接近/同格式/同类型，全格式
  /// 都有出口）。只扫一遍全表，结果按条目+数据版本缓存。
  List<(MediaItem, String)> similarFor(MediaItem item, {int limit = 6}) {
    final key = '${item.id}|$_version|$limit';
    if (_similarForKey == key) return _similarForCache;
    final score = <String, (int, MediaItem, String)>{};
    void offer(MediaItem o, int s, String reason) {
      if (o.id == item.id) return;
      final cur = score[o.id];
      if (cur == null || s > cur.$1) score[o.id] = (s, o, reason);
    }

    for (final c in similarClustersCached()) {
      if (!c.items.any((e) => e.id == item.id)) continue;
      for (final o in c.items) {
        offer(o, 100, c.reason);
      }
    }
    final myTags = tagsOf(item).toSet();
    // 弱信号（通用兜底）限量保留：全库同类型可能十万级，全进 map
    // 再排序是白干，只留分数最高的 24 个候选。
    final weak = <(int, MediaItem, String)>[];
    void offerWeak(MediaItem o, int s, String reason) {
      if (weak.length >= 24 && s <= weak.last.$1) return;
      weak.removeWhere((e) => e.$2.id == o.id);
      weak.add((s, o, reason));
      weak.sort((a, b) => b.$1.compareTo(a.$1));
      if (weak.length > 24) weak.removeLast();
    }

    final myStem = _nameStem(item.name);
    for (final o in items) {
      if (o.id == item.id) continue;
      if (item.dhash != null && o.dhash != null) {
        final d = _dhashDistance(item.dhash!, o.dhash!);
        if (d <= 12) offer(o, 90 - d, '画面相近');
      }
      if (myTags.isNotEmpty) {
        final shared = tagsOf(o).where(myTags.contains).toList();
        if (shared.isNotEmpty) offer(o, 60 + shared.length, '同标签「${shared.first}」');
      }
      final album = item.audio?.album;
      if (album != null && album.isNotEmpty && o.audio?.album == album) {
        offer(o, 80, '同专辑');
      }
      final artist = item.audio?.artist;
      if (artist != null && artist.isNotEmpty && o.audio?.artist == artist) {
        offer(o, 70, '同艺人');
      }
      if (item.camera != null &&
          item.camera!.isNotEmpty &&
          o.camera == item.camera &&
          o.kind == item.kind) {
        offer(o, 40, '同拍摄设备');
      }
      // 通用信号（全格式）：强信号没有的类（文档/设计稿/工程/
      // 电子书/文本/压缩包等）靠这层保证相似出口不整块消失。
      if (o.kind == item.kind && _nameSimilar(myStem, _nameStem(o.name))) {
        offerWeak(o, 45, '文件名相近');
      } else if (o.ext == item.ext && o.dir == item.dir) {
        offerWeak(o, 35, '同目录同格式');
      } else if (o.kind == item.kind &&
          _sizeTimeClose(item, o)) {
        offerWeak(o, 30, '大小时间接近');
      } else if (o.ext.isNotEmpty && o.ext == item.ext) {
        offerWeak(o, 25, '同为 .${item.ext}');
      } else if (o.kind == item.kind) {
        offerWeak(o, 10, '同为${item.kind.label}');
      }
    }
    for (final e in weak) {
      offer(e.$2, e.$1, e.$3);
    }
    final ranked = score.values.toList()
      ..sort((a, b) => b.$1.compareTo(a.$1));
    _similarForKey = key;
    return _similarForCache = [
      for (final e in ranked.take(limit)) (e.$2, e.$3),
    ];
  }

  static int _dhashDistance(String a, String b) {
    var d = 0;
    final n = a.length < b.length ? a.length : b.length;
    for (var i = 0; i < n; i++) {
      var x = int.parse(a[i], radix: 16) ^ int.parse(b[i], radix: 16);
      while (x != 0) {
        d += x & 1;
        x >>= 1;
      }
    }
    return d;
  }

  /// 文件名主干（去扩展名、小写）：文件名相近信号用。
  static String _nameStem(String name) {
    final dot = name.lastIndexOf('.');
    return (dot > 0 ? name.substring(0, dot) : name).toLowerCase();
  }

  /// 主干共同前缀够长（≥4 且占较短者一半）才算相近，如
  /// report-v1 / report-v2、项目方案终稿 / 项目方案初稿。
  static bool _nameSimilar(String a, String b) {
    if (a.isEmpty || b.isEmpty || a == b) return a == b && a.isNotEmpty;
    final n = a.length < b.length ? a.length : b.length;
    var i = 0;
    while (i < n && a[i] == b[i]) {
      i++;
    }
    return i >= 4 && i * 2 >= n;
  }

  static bool _sizeTimeClose(MediaItem a, MediaItem b) {
    if (a.size <= 0 || b.size <= 0) return false;
    final ratio = a.size > b.size ? a.size / b.size : b.size / a.size;
    if (ratio > 1.25) return false;
    return a.modified.difference(b.modified).inDays.abs() <= 7;
  }

  void selectAll(List<MediaItem> list) => traceCalc('selectAll', () {
        for (final i in list) {
          selected.add(i.id);
          _selectedItems[i.id] = i;
        }
        _bumpSelection();
      });

  /* ---------------- metadata ---------------- */
  bool isFav(MediaItem item) => favorites.contains(item.rel);

  Future<void> toggleFav(MediaItem item) async {
    if (!favorites.remove(item.rel)) favorites.add(item.rel);
    _attnCache.remove(item.rel);
    // 只有「收藏」页的成员会变；在别的页面点赞不该导致整页重算。
    if (page == 'favorites') {
      _touchData();
    } else {
      _countsVersion = -1;
    }
    _persistFavorites();
    notifyListeners();
  }

  List<String> tagsOf(MediaItem item) => tags[item.rel] ?? const [];

  Future<void> addTag(MediaItem item, String tag) async {
    tag = tag.trim();
    if (tag.isEmpty) return;
    final list = tags.putIfAbsent(item.rel, () => []);
    if (!list.contains(tag)) list.add(tag);
    _invalidateTagDerived();
    _persistTags();
    notifyListeners();
  }

  Future<void> removeTag(MediaItem item, String tag) async {
    tags[item.rel]?.remove(tag);
    _invalidateTagDerived();
    _persistTags();
    notifyListeners();
  }

  /// 标签只影响标签集合与计数；除非当前就在某个标签集合页里，
  /// 否则不必让当前网格整体重算（那会闪一次骨架屏）。
  void _invalidateTagDerived() {
    if (page.startsWith('col:tag:')) {
      _touchData();
      return;
    }
    _countsVersion = -1;
    _collectionsVersion = -1;
    _homeVersion = -1;
  }

  void markViewed(MediaItem item) => traceCalc('markViewed', () {
        final wasRecent = recent.containsKey(item.rel);
        recent[item.rel] = DateTime.now().millisecondsSinceEpoch;
        var trimmed = false;
        if (recent.length > 300) {
          final sorted = recent.entries.toList()
            ..sort((a, b) => a.value.compareTo(b.value));
          for (var i = 0; i < sorted.length - 300; i++) {
            recent.remove(sorted[i].key);
          }
          trimmed = true;
        }
        viewCounts[item.rel] = (viewCounts[item.rel] ?? 0) + 1;
        _attnCache.remove(item.rel);
        final cat = item.kind.category;
        categoryViews[cat] = (categoryViews[cat] ?? 0) + 1;
        // 打开文件会改变「最近」「常看」排序与若干派生计数，但这不该把当前页
        // 整体重算一遍：预览时列表重建会让背后的网格闪一次骨架屏。
        // 因此只有「最近」页需要真正失效列表，其它页面只失效派生结果。
        if (page == 'recent') {
          _touchData();
        } else {
          // 「最近」这一个数字只跟「这个文件是不是第一次进列表」有关：加一即可。
          // 旧实现在这里把 `_countsVersion` 整体作废，等于每打开一次预览就在
          // UI isolate 上重扫一遍全库（20 万条切 6ms 片）。连开连关的预览
          // （S3）里那就是每张一次重扫，掉帧全落在这一段。
          if (wasRecent || trimmed || _countsCache.isEmpty) {
            _countsVersion = -1;
          } else if (isTypeShown(item.ext)) {
            _countsCache['recent'] = (_countsCache['recent'] ?? 0) + 1;
          }
          _homeVersion = -1;
        }
        _persistRecent();
        _persistActivity();
      });

  /// 「查看详情」：选中并看到信息面板就算看过，不要求打开大图预览。
  /// 与 markViewed 分开记，两个行为各自有自己的时间线。
  void markDetailViewed(MediaItem item) => traceCalc('markDetailViewed', () {
        if (detailSeen[item.rel] != null &&
            DateTime.now().millisecondsSinceEpoch - detailSeen[item.rel]! <
                1500) {
          return;
        }
        final first = detailSeen[item.rel] == null;
        detailSeen[item.rel] = DateTime.now().millisecondsSinceEpoch;
        _attnCache.remove(item.rel);
        if (detailSeen.length > 300) {
          final sorted = detailSeen.entries.toList()
            ..sort((a, b) => a.value.compareTo(b.value));
          for (var i = 0; i < sorted.length - 300; i++) {
            detailSeen.remove(sorted[i].key);
          }
        }
        if (page == 'recent' && recentMode == 'viewed') {
          _touchData();
        } else if (first && _countsCache.isNotEmpty) {
          // 一次「看过」只让一个角标 +1。旧实现把 counts 整体失效，等于每点
          // 一张卡片都在后台重扫 8000 条，只为改一个数字。
          _countsCache['recentViewed'] =
              (_countsCache['recentViewed'] ?? 0) + 1;
        } else if (first) {
          _countsVersion = -1;
        }
        _persistDetailSeen();
      });

  void setRecentMode(String mode) {
    if (mode != 'viewed' && mode != 'previewed') return;
    if (recentMode == mode) return;
    recentMode = mode;
    _persistPrefs();
    notifyListeners();
  }

  List<MapEntry<String, int>> allTags() {
    final map = <String, int>{};
    for (final entry in tags.entries) {
      for (final t in entry.value) {
        map[t] = (map[t] ?? 0) + 1;
      }
    }
    return map.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
  }

  void _syncViewCounts() {
    for (final i in items) {
      i.viewCount = viewCounts[i.rel] ?? 0;
    }
  }

  /* ================================================================
   * PRD 2.0 · Intelligent Media Presentation System
   * ================================================================ */

  /* ---------------- preferences ---------------- */
  void setCropMode(CropMode m) {
    cropMode = m;
    _persistPrefs();
    notifyListeners();
  }

  void setAutoClassify(bool v) {
    autoClassify = v;
    if (!v) _classCache.clear();
    _touchData();
    _persistPrefs();
    notifyListeners();
  }

  void setAutoCollections(bool v) {
    autoCollections = v;
    _touchData();
    _persistPrefs();
    notifyListeners();
  }

  void setLearnPreference(bool v) {
    learnPreference = v;
    _touchData();
    _persistPrefs();
    notifyListeners();
  }

  void setModuleHidden(String id, bool hidden) {
    moduleHidden[id] = hidden;
    _touchData();
    _persistPrefs();
    notifyListeners();
  }

  void moveModule(String id, int delta) {
    final order = List<String>.from(moduleOrder);
    final i = order.indexOf(id);
    if (i < 0) return;
    final j = i + delta;
    if (j < 0 || j >= order.length) return;
    order[i] = order[j];
    order[j] = id;
    moduleOrder = order;
    _touchData();
    _persistPrefs();
    notifyListeners();
  }

  /* ---------------- classification ---------------- */
  String classificationKey(MediaItem i, Classification c) =>
      '${i.rel}|${c.dimension}|${c.value}';

  List<Classification> classificationsOf(MediaItem i) {
    if (!autoClassify) return const [];
    final key = '${i.rel}|${i.width}x${i.height}|${i.dominant ?? ''}|${i.dir}';
    var list = _classCache[key];
    if (list == null) {
      list = classify(i);
      _classCache[key] = list;
    }
    return list
        .where((c) => !_dismissed.contains(classificationKey(i, c)))
        .toList();
  }

  bool isClassificationConfirmed(MediaItem i, Classification c) =>
      _confirmed.contains(classificationKey(i, c));

  void confirmClassification(MediaItem i, Classification c) {
    _confirmed.add(classificationKey(i, c));
    _dismissed.remove(classificationKey(i, c));
    addTag(i, c.value);
    _touchData();
    _persistClassification();
    notifyListeners();
  }

  void dismissClassification(MediaItem i, Classification c) {
    _dismissed.add(classificationKey(i, c));
    _touchData();
    _persistClassification();
    notifyListeners();
  }

  List<Classification> get preferenceSignals {
    final out = <Classification>[];
    if (!learnPreference) return out;
    final cats = categoryViews.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    for (final e in cats.take(3)) {
      out.add(Classification(
        dimension: 'kind',
        value: MediaKind.values
            .firstWhere((k) => k.category == e.key,
                orElse: () => MediaKind.other)
            .label,
        confidence: 0.9,
        source: 'behavior',
        reason: '打开 ${e.value} 次',
      ));
    }
    return out;
  }

  /* ---------------- collections ---------------- */
  List<CollectionView> buildCollections({bool includeHidden = false}) {
    if (_collectionsVersion != _version) _scheduleCollections();
    return (includeHidden ? _collectionsAll : _collectionsVisible) ?? const [];
  }

  void _scheduleCollections() {
    if (_collectionsRunning || _collectionsHold) return;
    _collectionsRunning = true;
    final generation = ++_collectionsGeneration;
    Future<void>.delayed(Duration.zero,
        () => tracePhaseAsync('coll', () => _runCollections(generation)));
  }

  /// 构集合被「用户切页」插队之后，先安静一会儿再重排。
  ///
  /// 后台 isolate 是单线程：构集合和构视图不能同时跑。切页永远优先——用户
  /// 手上正等着那一页，而集合晚 300ms 没人看得出来。
  bool _collectionsHold = false;
  Timer? _collectionsRetry;

  /// 后台连续几次没算出集合（版本抖动 / 搬镜子失败）。到 3 次才退回 UI 跑
  /// 一遍——正常路径一次就够，这个计数是「宁可慢也别算不出来」的保底。
  int _collectionsFails = 0;

  void _retryCollectionsLater() {
    if (_collectionsRetry != null) return;
    _collectionsHold = true;
    _collectionsRetry = Timer(const Duration(milliseconds: 300), () {
      _collectionsRetry = null;
      _collectionsHold = false;
      if (_collectionsVersion != _version) _scheduleCollections();
    });
  }

  Future<void> _runCollections(int generation) async {
    try {
      final version = _version;
      final snapshot = List<MediaItem>.from(items);
      final spec = _buildCollectionsSpec();
      final stage = Stopwatch()..start();
      final all =
          await _runCollectionsJob(spec, snapshot, generation, version, stage);
      if (all == null) return;
      if (generation != _collectionsGeneration || version != _version) return;
      _collectionsAll = all;
      _collectionsVisible = all.where((v) => !v.collection.hidden).toList();
      _collectionsVersion = version;
      // 集合数量变化后刷新计数缓存；不在计数任务里反向同步构建集合。
      final sets = _collectionsVisible!.length;
      _countsCache = Map<String, int>.from(_countsCache)
        ..['smart'] = sets
        ..['collections'] = sets;
      _homeVersion = -1;
      _scheduleHome();
      notifyListeners();
    } on _CancelledJob {
      // 数据又变了：放弃半成品，按最新版本重跑。
    } finally {
      _collectionsRunning = false;
      if (_collectionsVersion != _version) _scheduleCollections();
    }
  }

  /// 把构集合的全部输入打包成一份可跨 isolate 的 spec（同 `_buildViewSpec`：
  /// 只放纯数据，闭包和 RegExp 都过不去）。
  CollectionsJobSpec _buildCollectionsSpec() {
    return CollectionsJobSpec(
      hiddenExts: hiddenTypes,
      tags: tags,
      viewCounts: viewCounts,
      detailSeen: detailSeen,
      recent: recent,
      favorites: favorites,
      attentionOverrides: attentionOverrides,
      dismissed: _dismissed,
      smartPinned: smartPinned,
      smartHidden: smartHidden,
      manuals: [
        for (final m in manualCollections)
          ManualSetSpec(
            id: m.id,
            name: m.name,
            desc: m.desc,
            rels: m.rels.toSet(),
            pinned: m.pinned,
            hidden: m.hidden,
          ),
      ],
      autoCollections: autoCollections,
      autoClassify: autoClassify,
      nowMs: DateTime.now().millisecondsSinceEpoch,
      version: _version,
    );
  }

  /// 构集合：后台优先，失败回退同一份引擎在 UI 上分片跑。
  ///
  /// 这里是那个 9.2 秒停摆的落点。旧实现在 UI isolate 上每 64–256 条
  /// `await Future.delayed(1ms)` 一次，20 万条堆出约 7000 次定时器等待，把
  /// 事件循环喂满，期间一帧都排不进去（`_trace.log` 里 `STALL 9348ms`）。
  /// 现在这段活整段搬到后台，UI 线程只做「下标换对象」这一件事。
  Future<List<CollectionView>?> _runCollectionsJob(
      CollectionsJobSpec spec,
      List<MediaItem> snapshot,
      int generation,
      int version,
      Stopwatch stage) async {
    if (!_viewWorkerOff) {
      var host = _viewWorker;
      if (host == null) {
        host =
            _viewWorker = ViewWorkerHost()..onProgress = _onViewWorkerProgress;
      }
      if (!host.dead) {
        // 索引还在往里灌的时候版本每隔几百毫秒就跳一次，而搬一次镜子是
        // 200ms 级的 UI 阻塞。切页等不起，集合等得起：刚搬过就先别搬，
        // 等数据稳下来再说。
        if (host.mirrorVersion != version && host.pushedWithin(1200)) {
          _retryCollectionsLater();
          return null;
        }
        final t0 = stage.elapsedMilliseconds;
        final pushed = await host.pushMirror(snapshot, version);
        if (pushed) {
          final t1 = stage.elapsedMilliseconds;
          // 下标只对「真正搬过去的那一份」成立。构视图中途可能又搬了一份
          // 新的镜子，所以这里先把引用的那一份定下来。
          final mirrored = host.mirrorRows ?? snapshot;
          final run = await host.runCollections(spec);
          if (generation != _collectionsGeneration || version != _version) {
            return null;
          }
          final out = run.outcome;
          if (out != null && out.version == version) {
            final views = _applyCollectionsOutcome(out, mirrored);
            if (views != null) {
              _collectionsFails = 0;
              traceLog('COLL worker n=${snapshot.length} '
                  'encode=${host.lastEncodeMs}ms push=${t1 - t0}ms '
                  'job=${stage.elapsedMilliseconds - t1}ms sets=${views.length} '
                  '${out.timings}');
              return views;
            }
          }
          traceLog('COLL retry why=${run.note ?? 'bad-index'} '
              'n=${snapshot.length}');
          if (!run.preempted && ++_collectionsFails >= 3) {
            // 连续三次都出不来结果：退回 UI 跑一遍（宁可慢，也算得出）。
            // 正常路径（版本抖动 / 切页插队）走不到这里。
            traceLog('COLL fallback ui fails=$_collectionsFails');
          } else {
            _retryCollectionsLater();
            return null;
          }
        } else {
          if (++_collectionsFails >= 3) {
            traceLog('COLL fallback ui push failed');
          } else {
            _retryCollectionsLater();
            return null;
          }
        }
      }
    }
    // 回退：同一份引擎在 UI isolate 上跑，只在阶段边界让出。
    final job = CollectionsJob(snapshot, spec, breathe: () async {
      await _viewBreath();
      if (generation != _collectionsGeneration || version != _version) {
        throw _CancelledJob();
      }
    });
    final out = await job.run();
    _collectionsFails = 0;
    if (generation != _collectionsGeneration || version != _version) {
      throw _CancelledJob();
    }
    final views = _applyCollectionsOutcome(out, snapshot);
    if (views != null) {
      traceLog('COLL ui n=${snapshot.length} '
          'job=${stage.elapsedMilliseconds}ms sets=${views.length} ${out.timings}');
    }
    return views;
  }

  /// 结果落地：下标换对象、封面、相似簇缓存。两条跑法共用这一段。
  ///
  /// 下标越界说明镜子和快照不是同一份数据，整份作废——宁可回退重算一次，
  /// 也不能把别的文件当成集合成员。
  List<CollectionView>? _applyCollectionsOutcome(
          CollectionsOutcome out, List<MediaItem> rows) =>
      traceSpan('coll.apply', () => _applyCollectionsOutcomeBody(out, rows));

  List<CollectionView>? _applyCollectionsOutcomeBody(
      CollectionsOutcome out, List<MediaItem> rows) {
    final views = <CollectionView>[];
    for (final r in out.collections) {
      final members = r.members;
      final list = <MediaItem>[];
      for (var i = 0; i < members.length; i++) {
        final at = members[i];
        if (at < 0 || at >= rows.length) return null;
        list.add(rows[at]);
      }
      final view = CollectionView(
        Collection(
          id: r.id,
          name: r.name,
          desc: r.desc,
          smart: r.smart,
          ruleLabel: r.ruleLabel,
          accent: r.accent,
          pinned: r.pinned,
          hidden: r.hidden,
          tag: r.tag,
        ),
        list,
      );
      final cover = r.coverIndex;
      if (cover >= 0 && cover < members.length) {
        view.coverRel = rows[members[cover]].rel;
      }
      views.add(view);
    }
    if (out.similarComputed) {
      final cache = <SimilarCluster>[];
      for (final c in out.similar) {
        final list = <MediaItem>[];
        for (final i in c.members) {
          if (i < 0 || i >= rows.length) return null;
          list.add(rows[i]);
        }
        cache.add(SimilarCluster(c.key, list, c.reason));
      }
      _similarCache = cache;
      _similarVersion = out.version;
    }
    // 首页「待整理」的候选（后台顺手算好的，见 CollectionsOutcome.unsorted）。
    // 拿到之后首页要以它重算一次——否则那一块要么缺，要么得由 UI 线程
    // 自己对 20 万条重跑一遍关键词分类（实测 8.9 秒）。
    final firstHint = _homeUnsortedVersion != out.version;
    final hint = <MediaItem>[];
    for (final i in out.unsorted) {
      if (i < 0 || i >= rows.length) continue;
      hint.add(rows[i]);
    }
    _homeUnsortedHint = hint;
    _homeUnsortedVersion = out.version;
    if (firstHint) _scheduleHome();
    return views;
  }

  /// 「待整理」候选（按修改时间倒序），由集合任务在后台算好。
  List<MediaItem> _homeUnsortedHint = const [];
  int _homeUnsortedVersion = -1;

  CollectionView? collectionById(String id) {
    final list =
        _collectionsAll ?? _collectionsVisible ?? const <CollectionView>[];
    for (final v in list) {
      if (v.collection.id == id) return v;
    }
    // 还没算完就先发起后台构建，本体由调用方等待或下一帧再取。
    if (_collectionsVersion != _version) _scheduleCollections();
    return null;
  }

  /// 集合页需要成员的 rel 集合；集合尚未构建时短暂等待，页面期间保持骨架屏。
  Future<CollectionView?> _awaitCollection(String id) async {
    for (var attempt = 0; attempt < 120; attempt++) {
      final view = collectionById(id);
      if (view != null) return view;
      await Future<void>.delayed(const Duration(milliseconds: 16));
    }
    return null;
  }

  /// 相似簇扫描较贵（全表分桶），按数据版本缓存一份展示口径的结果；
  /// 冷启动时后台算，先返回空列表，信息面板不至于阻塞帧。
  List<SimilarCluster> similarClustersCached() {
    if (_similarVersion != _version) {
      _scheduleSimilar();
      return const [];
    }
    return _similarCache;
  }

  int _similarScheduleVersion = -1;

  void _scheduleSimilar() {
    // 自动集合开着时，相似簇是**跟集合一起在后台 isolate 算完的**：
    // `CollectionsJob` 会跑同一套分桶，`_applyCollectionsOutcome` 直接把结果
    // 写进 `_similarCache`。这里再自个儿在 UI isolate 上扫一遍全表是白干——
    // 实测 578 片、每片一次 1ms 定时器，整段把 UI 线程按了 9.6 秒
    // （`STALL 9638ms phase=similar`，正好压在进首页那一刻）。
    // 只有关掉自动集合的用户才需要这条 UI 路径。
    if (autoCollections) return;
    if (_similarRunning || _similarScheduleVersion == _version) return;
    _similarRunning = true;
    _similarScheduleVersion = _version;
    final generation = ++_similarGeneration;
    Future<void>.delayed(Duration.zero, () {
      tracePhaseAsync('similar', () async {
        try {
          final version = _version;
          final pool = visibleItems.toList();
          final clusters = await _computeSimilarAsync(pool, () async {
            await Future<void>.delayed(const Duration(milliseconds: 1));
            if (generation != _similarGeneration || version != _version) {
              throw _CancelledJob();
            }
          });
          if (generation != _similarGeneration || version != _version) return;
          _similarCache = clusters;
          _similarVersion = version;
          // 「与上次相关」模块依赖相似簇，算完后重排一次首页。
          _homeVersion = -1;
          _scheduleHome();
          notifyListeners();
        } on _CancelledJob {
          // 数据变了，重来。
        } finally {
          _similarRunning = false;
          if (_similarVersion != _version &&
              _similarScheduleVersion != _version) {
            _scheduleSimilar();
          }
        }
      });
    });
  }

  Future<List<SimilarCluster>> _computeSimilarAsync(
    List<MediaItem> pool,
    Future<void> Function() breathe,
  ) async {
    final buckets = <String, List<MediaItem>>{};
    // 时间片让出，别按条数（`Timer(1ms)` 在 Windows 上是 15.6ms 一格）。
    final slice = Stopwatch()..start();
    var tick = 0;
    for (var index = 0; index < pool.length; index++) {
      final i = pool[index];
      if (i.kind == MediaKind.image && i.width != null && i.height != null) {
        final key =
            '${aspectBucketOf(i.aspect)}|${toneOf(i) ?? 'x'}|${projectOf(i) ?? ''}';
        buckets.putIfAbsent(key, () => []).add(i);
      }
      if ((++tick & 1023) == 0 && slice.elapsedMilliseconds >= 6) {
        slice.reset();
        await breathe();
      }
    }
    final out = <SimilarCluster>[];
    for (final entry in buckets.entries) {
      if (entry.value.length < 3) continue;
      final parts = entry.key.split('|');
      final bits = <String>[];
      bits.add(switch (parts[0]) {
        'p' => '纵向构图',
        's' => '近似方形',
        _ => '横向构图',
      });
      if (parts[1] != 'x') bits.add(parts[1]);
      if (parts[2].isNotEmpty) bits.add('同一目录');
      out.add(SimilarCluster(entry.key, entry.value, bits.join(' · ')));
    }
    return out;
  }

  /// 钉固状态是纯展示偏好，不属于数据：它不该让集合重算一遍（在 8000 条
  /// 规模上那是一秒级的工作）。所以钉固只持久化 + 通知，界面直接读这个
  /// getter，而不是读构建时快照下来的 `Collection.pinned`。
  bool isPinned(String id) {
    if (id.startsWith('manual:')) {
      for (final m in manualCollections) {
        if ('manual:${m.id}' == id) return m.pinned;
      }
      return false;
    }
    return smartPinned[id] == true;
  }

  void toggleCollectionPin(String id) {
    final pinned = !isPinned(id);
    if (id.startsWith('manual:')) {
      for (final m in manualCollections) {
        if ('manual:${m.id}' == id) m.pinned = pinned;
      }
    } else {
      smartPinned[id] = pinned;
    }
    _persistCollections();
    notifyListeners();
  }

  void toggleCollectionHidden(String id) {
    final view = collectionById(id);
    if (view == null) return;
    if (view.collection.smart) {
      smartHidden[id] = !view.collection.hidden;
    } else {
      final m = manualCollections.firstWhere((e) => 'manual:${e.id}' == id);
      m.hidden = !m.hidden;
    }
    _touchData();
    _persistCollections();
    notifyListeners();
  }

  void recordCollectionOpen(String id) {
    collectionViews[id] = (collectionViews[id] ?? 0) + 1;
    _touchData();
    _persistActivity();
  }

  ManualCollection createManualCollection(String name,
      {String? desc, List<MediaItem> seed = const []}) {
    final id = 'm${DateTime.now().millisecondsSinceEpoch}';
    final m = ManualCollection(
        id: id, name: name, desc: desc, rels: seed.map((e) => e.rel).toList());
    manualCollections.add(m);
    _touchData();
    // 集合视图是后台按「数据版本」缓存出来的：刚加进来的手动集合如果不等
    // 这一份缓存失效重算，`collectionById` 会继续返回旧的那份（里面没有这个
    // 集合，或成员还是空的），页面于是拿到 0 个 rel、整页空白。
    //
    // 这里不再整份置空：信息面板的「所在集合」读的就是这份缓存，置空等于
    // 「刚建好就少一张卡」。改成把**这一张**新视图并进去，后台那一轮算完覆盖。
    _putCollectionView(CollectionView(
      Collection(
        id: 'manual:$id',
        name: m.name,
        desc: m.desc,
        smart: false,
        ruleLabel: '手动集合 · ${m.rels.length} 个文件',
        accent: 1,
        pinned: m.pinned,
        hidden: m.hidden,
      ),
      List<MediaItem>.from(seed),
    ));
    _persistCollections();
    notifyListeners();
    return m;
  }

  void renameManualCollection(String id, String name, {String? desc}) {
    final m = manualCollections.firstWhere((e) => e.id == id);
    m.name = name;
    if (desc != null) m.desc = desc;
    _touchData();
    _persistCollections();
    notifyListeners();
  }

  void deleteManualCollection(String id) {
    manualCollections.removeWhere((e) => e.id == id);
    _touchData();
    _persistCollections();
    notifyListeners();
  }

  void addToManualCollection(String id, List<MediaItem> list) {
    final m = manualCollections.firstWhere((e) => e.id == id);
    final added = <MediaItem>[];
    for (final i in list) {
      if (!m.rels.contains(i.rel)) {
        m.rels.add(i.rel);
        added.add(i);
      }
    }
    _touchData();
    _syncManualMembers(id, added: added);
    _persistCollections();
    notifyListeners();
    toast('已加入「${m.name}」');
  }

  void removeFromManualCollection(String id, MediaItem item) {
    manualCollections.firstWhere((e) => e.id == id).rels.remove(item.rel);
    _touchData();
    _syncManualMembers(id, removed: item);
    _persistCollections();
    notifyListeners();
  }

  /// 把刚加入 / 移除的成员**就地**补进已经算好的集合缓存。
  ///
  /// 集合视图按数据版本在后台重算，算完才 notify：只靠 `_touchData` 的话，
  /// 面板上「所在集合」会一直停在旧结果上（用户看到的是「点了没反应」）。
  /// 这里先改缓存里的那份成员表，这一帧就能多出 / 少掉这张卡；排序与封面
  /// 仍由后台那一轮重算覆盖。版本标脏是为了让那一轮真的重算。
  void _syncManualMembers(String id,
      {List<MediaItem> added = const [], MediaItem? removed}) {
    final key = 'manual:$id';
    for (final list in <List<CollectionView>?>[
      _collectionsAll,
      _collectionsVisible
    ]) {
      if (list == null) continue;
      for (final v in list) {
        if (v.collection.id != key) continue;
        for (final i in added) {
          if (!v.items.any((e) => e.rel == i.rel)) v.items.add(i);
        }
        if (removed != null) v.items.removeWhere((e) => e.rel == removed.rel);
      }
    }
    _collectionsVersion = -1;
    _scheduleCollections();
  }

  /// 把一张视图并进缓存（同 id 覆盖），再让后台按新数据重算一遍。
  void _putCollectionView(CollectionView view) {
    void put(List<CollectionView>? list) {
      if (list == null) return;
      list.removeWhere((v) => v.collection.id == view.collection.id);
      if (!view.collection.hidden) list.add(view);
    }

    put(_collectionsAll);
    put(_collectionsVisible);
    _collectionsVersion = -1;
    _scheduleCollections();
  }

  /* ---------------- home modules ---------------- */
  /// 首页模块在后台算：build 里只取缓存，首帧不因为全库排序而卡住。
  List<HomeModule> homeModules() {
    if (_homeVersion != _version) _scheduleHome();
    return _homeCache;
  }

  void _scheduleHome() {
    if (items.isEmpty) return;
    if (_homeRunning) {
      // 正在算的时候又来了新输入（数据版本变了、或者集合刚把「待整理」
      // 候选带回来）：记一笔，等这一轮结束再排一次，别把这次请求丢掉。
      _homePending = true;
      return;
    }
    // 索引还在流式写入时 `_version` 每隔几百毫秒就跳一次。立刻开算等于
    // 「每跳一次就把 20 万条扫一遍、算到一半被取消、再从头扫一遍」——UI
    // 线程被这些残段长期占着，滚动/切页每一帧都要等它们让出来（实测
    // 每帧 `wait` 十几到三十毫秒）。所以先等版本安静一会儿再开算。
    _homeDebounce?.cancel();
    _homeDebounce = Timer(const Duration(milliseconds: 500), _runHome);
  }

  Timer? _homeDebounce;
  bool _homePending = false;

  void _runHome() {
    _homeDebounce = null;
    if (_homeRunning || items.isEmpty) return;
    _homeRunning = true;
    final version = _version;
    Future<void>.delayed(Duration.zero, () {
      tracePhaseAsync('home', () async {
        try {
          final list = await _computeHome(version);
          if (version != _version) return;
          _homeCache = list;
          _homeVersion = version;
          notifyListeners();
        } on _CancelledJob {
          // 数据版本已变，等下一轮。
        } finally {
          _homeRunning = false;
          if (_homePending) {
            _homePending = false;
            _scheduleHome();
          } else if (_homeVersion != _version) {
            _scheduleHome();
          }
        }
      });
    });
  }

  Future<List<HomeModule>> _computeHome(int version) async {
    Future<void> breathe() async {
      // 首页编排也是全库级的重活（候选池 18.9 万条），同样在焦点期让开。
      await TaskScheduler.instance.yieldForFocus();
      if (version != _version) throw _CancelledJob();
    }

    final now = DateTime.now();
    final cut21 = now.subtract(const Duration(days: 21));
    final muted = muteSink;
    final all = items;
    final watch = traceEnabled ? (Stopwatch()..start()) : null;

    /* 一趟扫完，四类候选各自只留最新的 [kKeep] 条。

       旧写法是「整池排一遍 → 每个模块各扫一遍全库 → 每个模块各排一遍」：
       20 万条上依次是 18.9 万条的归并（比较器里还要现算 `centerOf`）、五次
       全库 `where`、五次全库排序；其中「今日」那趟每条拼一个 dayKey 日期串，
       「最近 21 天」那趟每条造一个 `Duration`。它们全是同步块，一跑就是几百
       毫秒到一秒，帧只能等着（实测 `STALL 7721ms phase=home`，紧随其后的
       那帧 `wait=7609`）。

       那些排序其实全是白做的：`take()` 只取前 6–10 条，而每个模块用的都是
       同一份「按时间倒序」。所以这里改成有界插入：每条只跟当前第 [kKeep]
       名比一次，绝大多数条目一次比较就被挡掉；总代价 O(n) 而不是 O(n log n)，
       也不再需要任何全库排序。 */
    const kKeep = 48;
    final pool = <MediaItem>[];
    final today = <MediaItem>[], todayRank = <int>[];
    final fresh = <MediaItem>[], freshRank = <int>[];
    final cont = <MediaItem>[], contRank = <int>[];
    final unsorted = <MediaItem>[];

    void offer(List<MediaItem> keep, List<int> ranks, MediaItem it, int rank) {
      final n = keep.length;
      if (n >= kKeep && rank <= ranks[n - 1]) return;
      var i = n;
      while (i > 0 && ranks[i - 1] < rank) {
        i--;
      }
      keep.insert(i, it);
      ranks.insert(i, rank);
      if (keep.length > kKeep) {
        keep.removeLast();
        ranks.removeLast();
      }
    }

    var tick = 0;
    final slice = Stopwatch()..start();
    for (var idx = 0; idx < all.length; idx++) {
      // 让出检查放在最前面：被三项口径挡掉的条目也要计入切片，否则一个
      // 「整库都被隐藏类型过滤掉」的库会连续跑完 20 万次而一次不让出。
      if ((++tick & 63) == 0 && slice.elapsedMilliseconds >= 8) {
        // 单片超过 20ms 说明这一片里有单条特别贵（大文件名 / 长路径）；
        // 平时静默，只在真出现长片时留一行。
        if (slice.elapsedMilliseconds >= 20) {
          traceLog('HOME slice ms=${slice.elapsedMilliseconds} at=$idx');
        }
        await breathe();
        slice.reset();
      }
      final it = all[idx];
      // 不关注目录不进首页候选池：首页是「先给你看自己的东西」的地方。
      // 它们仍在索引、仍在「全部文件」、仍能被搜索到——只是不占推荐位。
      if (!isCollectedExt(it.ext) || !isTypeShown(it.ext)) continue;
      if (muted && isMuted(it)) continue;
      pool.add(it);
      final w = it.when;
      final rank = w.microsecondsSinceEpoch;
      // 今日：月日相同。今年就是「今天」，往年就是「往年今日」——旧实现
      // 分两条判据，合起来恰好等价于「月日相同」。
      if (w.month == now.month && w.day == now.day) {
        offer(today, todayRank, it, rank);
      }
      // 最近 21 天。`now.difference(w).inDays < 21` 每条都要造一个 Duration，
      // 等价于「晚于 21 天前」这一个比较。
      if (w.isAfter(cut21)) offer(fresh, freshRank, it, rank);
      final seenAt = recent[it.rel];
      if (seenAt != null) offer(cont, contRank, it, seenAt);
      // 待整理不在这里判：分类结果是集合任务在后台那一趟里算的，这里只取
      // 它带回来的候选（见下面的填充）。UI 侧逐条跑关键词规则实测要 8.9 秒。
    }

    // 待整理：只从后台带回的候选里筛（按时间倒序，已排除用户标签与
    // 「有可靠类别」的条目），这里再按当前展示口径过一遍。
    if (_homeUnsortedVersion == version) {
      for (final it in _homeUnsortedHint) {
        if (!isCollectedExt(it.ext) || !isTypeShown(it.ext)) continue;
        if (muted && isMuted(it)) continue;
        unsorted.add(it);
        if (unsorted.length >= kKeep) break;
      }
    }

    final used = <String>{};
    List<MediaItem> take(List<MediaItem> src, int limit) {
      final out = <MediaItem>[];
      for (final i in src) {
        if (used.contains(i.rel)) continue;
        used.add(i.rel);
        out.add(i);
        if (out.length >= limit) break;
      }
      return out;
    }

    final modules = <String, HomeModule>{};

    // 今日（候选已按时间倒序）
    final todayItems = take(today, 10);
    if (todayItems.isNotEmpty) {
      modules['today'] = HomeModule(
        id: 'today',
        title: '今日',
        caption: '今天变动，或往年今日的内容',
        layout: 'strip',
        items: todayItems,
        reason: '规则：修改时间属于今天，或月日与今天相同',
        collapsed: false,
      );
    }
    await breathe();

    // 最近新增（候选已按时间倒序）
    final recentItems = take(fresh, 8);
    if (recentItems.isNotEmpty) {
      modules['recent'] = HomeModule(
        id: 'recent',
        title: '最近 21 天',
        caption: '新进入媒体库的内容',
        layout: 'grid',
        items: recentItems,
        reason: '规则：修改时间在最近 21 天内，按新→旧排序',
      );
    }
    await breathe();

    // 为你而设
    final cols = buildCollections().where((c) => c.count >= 2).take(3).toList();
    if (cols.isNotEmpty) {
      modules['madefor'] = HomeModule(
        id: 'madefor',
        title: '为你而设',
        caption: '按规则与偏好自动整理的集合',
        layout: 'collections',
        collections: cols,
        reason: '依据：内容规则 + 浏览行为；阈值：至少 2 个文件',
      );
    }

    // 与上次相关
    if (learnPreference && recent.isNotEmpty) {
      final lastRel =
          recent.entries.reduce((a, b) => a.value > b.value ? a : b).key;
      MediaItem? last;
      for (final i in items) {
        if (i.rel == lastRel) last = i;
      }
      if (last != null) {
        final cluster = similarClustersCached()
            .where((c) => c.items.any((e) => e.rel == last!.rel))
            .toList();
        // 只挑「最新的 6 条」，不需要把同目录的几万条整份排一遍：同样用
        // 有界插入，代价与目录里有多少文件无关。
        final cand = <MediaItem>[], candRank = <int>[];
        if (cluster.isNotEmpty) {
          for (final c in cluster) {
            for (final it in c.items) {
              if (it.rel == last.rel) continue;
              offer(cand, candRank, it, it.when.microsecondsSinceEpoch);
            }
          }
        } else {
          for (final it in pool) {
            if (it.dir == last.dir && it.rel != last.rel) {
              offer(cand, candRank, it, it.when.microsecondsSinceEpoch);
            }
          }
        }
        final picked = take(cand, 6);
        if (picked.isNotEmpty) {
          modules['similar'] = HomeModule(
            id: 'similar',
            title: '与「${last.name}」相关',
            caption: '构图、色调或目录接近的其他内容',
            layout: 'similar',
            items: picked,
            reason:
                '依据：最近一次浏览 + 相似聚类（${cluster.isEmpty ? '同目录' : cluster.first.reason}）',
          );
        }
      }
    }

    // 继续浏览（候选已按打开次数倒序）
    final contItems = take(cont, 6);
    if (contItems.isNotEmpty) {
      modules['continue'] = HomeModule(
        id: 'continue',
        title: '继续浏览',
        caption: '上次看到一半或最近打开过的内容',
        layout: 'list',
        items: contItems,
        reason: '规则：最近浏览记录，按打开时间倒序',
      );
    }
    await breathe();

    // 未整理（候选已按时间倒序）
    //
    // 判据原来是 `classificationsOf(i)`（= 完整 `classify()` 再按维度过滤），
    // 对 18.9 万条逐条造四五个 `Classification` + 编四次 RegExp 再 `toList()`。
    // 这里只需要回答「有没有可靠的类别」一个问题，走零分配的
    // [categoryMatchOf]（判定已在上面那一趟里做完），并且照旧守
    // `autoClassify` 与「用户已驳回」两个门槛。
    final unsortedItems = take(unsorted, 6);
    if (unsortedItems.isNotEmpty) {
      modules['unsorted'] = HomeModule(
        id: 'unsorted',
        title: '待整理',
        caption: '还不能可靠归类的内容',
        layout: 'list',
        items: unsortedItems,
        reason: '规则：没有用户标签，也没有可靠的内容归类判断',
      );
    }

    final order =
        moduleOrder.isEmpty ? List<String>.from(kHomeModules) : moduleOrder;
    final out = <HomeModule>[];
    for (final id in order) {
      if (moduleHidden[id] == true) continue;
      final m = modules[id];
      if (m != null) out.add(m);
    }
    if (watch != null) {
      traceLog('HOME n=${all.length} pool=${pool.length}'
          ' ms=${watch.elapsedMilliseconds} modules=${out.length}');
    }
    return out;
  }

  /* ---------------- stats ---------------- */
  int get totalBytes => _totalBytesCache; // counts 后台算，build 不全库 fold

  int _previewableCache = -1;
  int _previewableValue = 0;

  /// 可预览条数。首页每一帧都在标题行读它，而它是对 19 万条的一次遍历——
  /// 不缓存就是每次重建白扫一遍（10ms 级）。
  // 取数只读旧值、后台分片重算：载入反馈那一帧重建设置页/底栏时，
  // 同步扫 18 万条算这几个数就是用户感到的「堵塞一点时间」。
  int get previewableCount {
    _scheduleStats();
    return _previewableValue;
  }

  /// PRD 2.1 §6.1: indexed is its own capability, not "thumbnail ready".
  int get indexedCount => items.length;

  /// 「预览就绪 / 暂不可用」两个数的缓存槽。
  ///
  /// 底栏每重建一次就要读这两个数，而它们原本各自对全库 20 万条做一次
  /// `.where().length`（每条都要过一次闭包与谓词）。底栏在 Shell 的重建
  /// 链路里，一帧里能被重建二十几次：实测 `BLDFRAME statusbar=52/23x`
  /// ——一帧 52ms 全花在同两个遍历上，这帧的 build 直接冲到 50–65ms。
  /// 两个数一起算、按 `_version` 缓存，稳态下一次 O(1)。
  int _thumbStatCache = -1;
  int _thumbReadyValue = 0;
  int _unavailableValue = 0;

  bool _statsRunning = false;

  /// 预览/缩略图统计一趟分片算完，晚一两帧更新脚注数字，不占反馈帧。
  void _scheduleStats() {
    if (_statsRunning || (_thumbStatCache == _version && _previewableCache == _version)) return;
    _statsRunning = true;
    final version = _version;
    unawaited(() async {
      await _viewBreath();
      if (version != _version) { _statsRunning = false; _scheduleStats(); return; }
      final snapshot = List<MediaItem>.of(items);
      var ready = 0, unavailable = 0, previewable = 0;
      final slice = Stopwatch()..start();
      for (var idx = 0; idx < snapshot.length; idx++) {
        final i = snapshot[idx];
        if (i.previewable) previewable++;
        final failed = i.thumbFailed;
        if (!failed &&
            (i.hasFrameThumb || i.isTextLike ||
                i.kind == MediaKind.audio)) {
          ready++;
        }
        if (failed || !i.previewable) unavailable++;
        if ((idx & 1023) == 1023 && slice.elapsedMilliseconds >= 6) {
          await _viewBreath();
          slice.reset();
          if (version != _version) {
            _statsRunning = false; _scheduleStats(); return;
          }
        }
      }
      _previewableCache = version; _previewableValue = previewable;
      _thumbStatCache = version;
      _thumbReadyValue = ready; _unavailableValue = unavailable;
      _statsRunning = false;
      if (hasListeners) notifyListeners();
    }());
  }

  int get thumbnailReadyCount {
    _scheduleStats();
    return _thumbReadyValue;
  }

  int get unavailableCount {
    _scheduleStats();
    return _unavailableValue;
  }

  double get thumbnailCoverage =>
      items.isEmpty ? 0 : thumbnailReadyCount / items.length;

  int get classificationCoveredCount =>
      items.where((i) => classificationsOf(i).isNotEmpty).length;

  double get classificationCoverage =>
      items.isEmpty ? 0 : classificationCoveredCount / items.length;

  double get classificationCorrectionRate {
    final total =
        items.fold<int>(0, (sum, i) => sum + classificationsOf(i).length);
    if (total == 0) return 0;
    return (_dismissed.length + _confirmed.length) / total;
  }

  double get cacheHitRate => thumbs.cacheHitRate;

  Map<String, int> get kindStats {
    final m = <String, int>{};
    for (final i in items) {
      m[i.kind.label] = (m[i.kind.label] ?? 0) + 1;
    }
    return m;
  }
}

/// 一次构视图的成品，按 key 留在 LRU 里。
///
/// 存的是 `MediaItem` 的引用而不是拷贝：索引本身已经常驻，这里多存一份
/// 只是多一套指针，17 万项约 1.4MB —— 换来的是一次切页从 1.5 秒变 0。
class _ViewResult {
  const _ViewResult({
    required this.all,
    required this.limit,
    required this.mutedInView,
    required this.attnHidden,
    required this.scanned,
    required this.matched,
    this.days,
  });

  final List<MediaItem> all;
  final int limit;
  final int mutedInView;
  final int attnHidden;
  final int scanned;
  final int matched;

  /// 顺序无关视图（时间轴）顺带产出的按日聚合：扫描时已经把每条读过了，
  /// 在这里分桶等于免费。键是 `all`（同一个列表对象），缓存命中时直接装回，
  /// 不必再对着 17 万条冷数据走一遍（AOT 实测那一趟 2.3 秒）。
  final Map<DateTime, List<MediaItem>>? days;
}
