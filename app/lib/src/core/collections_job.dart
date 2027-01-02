// MED-IARY CONTRACT
// 职责：维护 collections_job.dart 已声明的公开接口及其现有单一职责。
// 边界：保持纯数据/纯逻辑，不引入 dart:io、网络、平台通道或 Flutter UI。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

import 'dart:typed_data';

import '../attention.dart';
import '../classify.dart';
import '../models.dart';
import 'view_job.dart' show autoTagsOf;

/// 集合构建（时间 / 目录 / 内容类别 / 色调 / 构图 / 关注度 / 相似 / 标签 /
/// 手动）的唯一实现。
///
/// 为什么要单独成文件：这段活以前写在 `Library._computeCollectionsAsync` 里，
/// 每 64–256 条 `await Future.delayed(1ms)` 一次。Windows 的等待定时器粒度是
/// 15.6ms，`Timer(1ms)` 实测每次就是 1–2ms；20 万条下来约 7000 次让出、9.2 秒
/// 的等待链（`_trace.log` 里那条 `STALL 9348ms`），事件循环被定时器喂满，
/// 期间一帧都排不进去。问题不在算得慢，而在这条等待链。
///
/// 现在它只依赖 `MediaItem` 与纯规则，于是**同一份代码**有两种跑法：
///
///   * 后台 isolate：阶段之间让出事件循环，UI 线程完全不参与；
///   * UI isolate（worker 起不来时的回退）：同样的阶段边界让出 + 取消检查。
///
/// 两种跑法共用同一份实现，成员与顺序不会分叉。返回的成员一律是**下标**
/// （指向调用方传进来的 rows），由 UI 侧再换回对象。

/// 一次集合构建需要的全部输入。纯数据：只放 String / int / bool / List /
/// Map / Set，不放闭包，因此可以整份发给后台 isolate。
class CollectionsJobSpec {
  CollectionsJobSpec({
    required this.hiddenExts,
    required this.tags,
    required this.viewCounts,
    required this.detailSeen,
    required this.recent,
    required this.favorites,
    required this.attentionOverrides,
    required this.dismissed,
    required this.smartPinned,
    required this.smartHidden,
    required this.manuals,
    required this.autoCollections,
    required this.autoClassify,
    required this.nowMs,
    required this.version,
  });

  /// 展示口径：全局隐藏的类型不进集合，与网格保持一致。
  final Set<String> hiddenExts;
  final Map<String, List<String>> tags;
  final Map<String, int> viewCounts;
  final Map<String, int> detailSeen;
  final Map<String, int> recent;
  final Set<String> favorites;
  final Map<String, String> attentionOverrides;

  /// 已被用户驳回的分类（`rel|dimension|value`）。
  final Set<String> dismissed;

  final Map<String, bool> smartPinned;
  final Map<String, bool> smartHidden;

  /// 手动集合。成员用 Set 存：20 万条一遍就是 20 万次命中。
  final List<ManualSetSpec> manuals;

  final bool autoCollections;
  final bool autoClassify;
  final int nowMs;

  /// 数据版本：结果回来时对不上就整份作废。
  final int version;
}

class ManualSetSpec {
  ManualSetSpec({
    required this.id,
    required this.name,
    this.desc,
    required this.rels,
    required this.pinned,
    required this.hidden,
  });

  final String id;
  final String name;
  final String? desc;
  final Set<String> rels;
  final bool pinned;
  final bool hidden;
}

/// 一个集合：身份 + 成员下标。
class CollectionResult {
  CollectionResult({
    required this.id,
    required this.name,
    this.desc,
    required this.ruleLabel,
    required this.accent,
    required this.smart,
    required this.tag,
    required this.pinned,
    required this.hidden,
    required this.coverIndex,
    required this.members,
  });

  final String id;
  final String name;
  final String? desc;
  final String ruleLabel;
  final int accent;
  final bool smart;
  final bool tag;
  final bool pinned;
  final bool hidden;

  /// 封面在 [members] 里的位置，-1 = 这一组没有可当封面的条目。
  final int coverIndex;

  final Int32List members;
}

/// 一个相似簇：键 + 文案 + 成员下标。
class SimilarResult {
  SimilarResult(this.key, this.reason, this.members);

  final String key;
  final String reason;
  final Int32List members;
}

class CollectionsOutcome {
  CollectionsOutcome({
    required this.collections,
    required this.similar,
    required this.version,
    required this.similarComputed,
    this.unsorted = const <int>[],
    this.timings = '',
  });

  final List<CollectionResult> collections;
  final List<SimilarResult> similar;
  final int version;

  /// [similar] 是不是这次真的算过（关掉自动集合时不算，界面那份缓存也就不动）。
  final bool similarComputed;

  /// 首页「待整理」的候选下标，按修改时间倒序。
  ///
  /// 这一段本来在 UI isolate 上做：20 万条逐条跑关键词分类，实测
  /// `HOME n=202706 ms=8874`——八秒多的分片把 UI 线程长期占着，滚动/切页
  /// 每一帧都在等它让出来。这里本来就要按类别分桶，顺手把「没有可靠类别」
  /// 的最新若干条带回去，UI 侧只做一次「取前 6 条」。
  final List<int> unsorted;

  /// 分段耗时（`months=12 dirs=40 …`），只进 trace。
  final String timings;
}

class _Draft {
  _Draft(this.id, this.name, this.desc, this.ruleLabel, this.accent, this.smart,
      this.tag, this.pinned, this.hidden, this.members);

  final String id;
  final String name;
  final String? desc;
  final String ruleLabel;
  final int accent;
  final bool smart;
  final bool tag;
  final bool pinned;
  final bool hidden;
  final Int32List members;
  int cover = -1;
}

class CollectionsJob {
  CollectionsJob(this.rows, this.spec, {this.breathe});

  final List<MediaItem> rows;
  final CollectionsJobSpec spec;

  /// 分片让出点：后台传「让出事件循环 + 检查插队」，UI 回退传「让出 + 检查
  /// 取消」。null = 不让出（只有单测会这么用）。
  final Future<void> Function()? breathe;

  /* ---------------- 跨 job 缓存 ----------------
     分类与主色都只跟「文件名 / 目录 / 这一条的主色」有关，换一版数据仍然成立，
     所以按内容存一份。没有它们，每次构集合都要重跑 20 万条 `classify`
     （10 条关键词规则 + 4 条正则）和 20 万次十六进制解析。 */

  /// rel → 内容类别，`\u0000` 表示没有类别。
  static final Map<String, String> _catCache = <String, String>{};

  /// 主色 → 冷暖，`\u0000` 表示解析不出来。
  static final Map<String, String> _toneCache = <String, String>{};

  /// 关注度打分缓存（跨 job 保留）。20 万条打一遍分是几十毫秒，每次构集合都
  /// 重打没有意义；数据版本 / 依据表一变就整份丢掉。
  static final Map<String, Attention> _attnCache = <String, Attention>{};
  static String _attnKey = '';
  static Map<String, int>? _fanoutCache;
  static String _fanoutKey = '';

  static const String _none = '\u0000';
  static final RegExp _driveRe = RegExp(r'^[A-Za-z]:$');

  Future<void> _breathe() async {
    final b = breathe;
    if (b != null) await b();
  }

  /// 分段计时：只进 trace 一行，用来盯住「哪一段又把后台拖长了」。
  final List<String> _tm = <String>[];
  final Stopwatch _phase = Stopwatch()..start();

  void mark(String name) {
    _tm.add('$name=${_phase.elapsedMilliseconds}');
    _phase
      ..reset()
      ..start();
  }

  Future<CollectionsOutcome> run() async {
    final alive = <int>[];
    for (var i = 0; i < rows.length; i++) {
      if (!spec.hiddenExts.contains(rows[i].ext)) alive.add(i);
    }
    await _breathe();
    mark('alive');

    /* 首页「待整理」的候选：没有用户标签、也没有可靠内容类别的最新一档。
       判定要用的分类结果本来就在这一趟里算（`cats` 段），所以顺手带走，
       UI 侧不再对全库逐条跑一遍关键词规则（实测那一段 8.9 秒）。
       256 条足够 UI 侧再按「隐藏类型 / 不关注目录」筛一遍后取 6 条。 */
    const unsortedKeep = 256;
    final unsortedIdx = <int>[];
    final unsortedRank = <int>[];

    void offerUnsorted(int idx, int rank) {
      if (unsortedIdx.length >= unsortedKeep && rank <= unsortedRank.last) {
        return;
      }
      var i = unsortedIdx.length;
      while (i > 0 && unsortedRank[i - 1] < rank) {
        i--;
      }
      unsortedIdx.insert(i, idx);
      unsortedRank.insert(i, rank);
      if (unsortedIdx.length > unsortedKeep) {
        unsortedIdx.removeLast();
        unsortedRank.removeLast();
      }
    }

    for (var k = 0; k < alive.length; k++) {
      final r = rows[alive[k]];
      if (!isCollectedExt(r.ext)) continue;
      if ((spec.tags[r.rel] ?? const <String>[]).isNotEmpty) continue;
      if (spec.autoClassify && _categoryOf(r) != null) continue;
      offerUnsorted(alive[k], r.when.microsecondsSinceEpoch);
      if ((k & 8191) == 8191) await _breathe();
    }
    mark('unsorted');

    final out = <_Draft>[];
    final seen = <int, List<Int32List>>{};

    Future<void> add(
      String id,
      String name,
      String? desc,
      String rule,
      List<int> list, {
      int accent = 0,
    }) async {
      if (list.length < 2) return;
      final canon = Int32List.fromList(list)..sort();
      if (!_remember(seen, canon)) return;
      _sortByWhen(list);
      out.add(_Draft(
        id,
        name,
        desc,
        rule,
        accent,
        true,
        false,
        spec.smartPinned[id] == true,
        spec.smartHidden[id] == true,
        Int32List.fromList(list),
      ));
      await _breathe();
    }

    var similar = const <SimilarResult>[];

    if (spec.autoCollections) {
      // 时间 · 月（键用 y*100+m：20 万条拼字符串 + padLeft 是白花的分配）
      final months = <int, List<int>>{};
      for (var k = 0; k < alive.length; k++) {
        final w = rows[alive[k]].when;
        (months[w.year * 100 + w.month] ??= <int>[]).add(alive[k]);
        if ((k & 32767) == 32767) await _breathe();
      }
      mark('months');
      for (final entry in months.entries) {
        await add('time:${entry.key ~/ 100}-${(entry.key % 100).toString().padLeft(2, '0')}',
            '${entry.key ~/ 100} 年 ${entry.key % 100} 月', '按修改时间自动归档的月度集合',
            '时间 · 月', entry.value);
      }
      mark('monthsAdd');

      // 目录
      final dirs = <String, List<int>>{};
      for (var k = 0; k < alive.length; k++) {
        final d = rows[alive[k]].dir.trim();
        if (d.isEmpty) continue;
        final at = d.indexOf('/');
        final top = at < 0 ? d : (at == 0 ? '' : d.substring(0, at));
        (dirs[top] ??= <int>[]).add(alive[k]);
        if ((k & 32767) == 32767) await _breathe();
      }
      mark('dirs');
      for (final entry in dirs.entries) {
        final d = entry.key;
        // 盘符根（C: / D:）不该作为一个"目录集合"出现，改叫"本机 · C 盘"。
        final isDrive = _driveRe.hasMatch(d);
        final label = isDrive ? '本机 · ${d[0].toUpperCase()} 盘' : d;
        await add('dir:$d', label, isDrive ? '这台电脑上的文件夹' : '同一目录下的内容',
            isDrive ? '本机' : '目录', entry.value);
      }

      // 内容类别
      if (spec.autoClassify) {
        final cats = <String, List<int>>{};
        for (var k = 0; k < alive.length; k++) {
          final c = _categoryOf(rows[alive[k]]);
          if (c != null) (cats[c] ??= <int>[]).add(alive[k]);
          if ((k & 8191) == 8191) await _breathe();
        }
        mark('cats');
        for (final entry in cats.entries) {
          await add('cat:${entry.key}', entry.key, '按内容识别出的类别', '内容归类',
              entry.value);
        }
      }
      mark('dirsAdd');

      // 色调
      final tones = <String, List<int>>{};
      for (var k = 0; k < alive.length; k++) {
        final r = rows[alive[k]];
        if (r.kind == MediaKind.image && r.dominant != null) {
          final tone = _toneOf(r);
          if (tone != null) (tones[tone] ??= <int>[]).add(alive[k]);
        }
        if ((k & 32767) == 32767) await _breathe();
      }
      mark('tones');
      for (final entry in tones.entries) {
        await add('tone:${entry.key}', entry.key, '按主色调归类的图像', '色调', entry.value);
      }

      // 构图
      final orients = <String, List<int>>{};
      for (var k = 0; k < alive.length; k++) {
        final r = rows[alive[k]];
        if (r.kind == MediaKind.image && r.width != null) {
          (orients[orientationOf(r)] ??= <int>[]).add(alive[k]);
        }
        if ((k & 32767) == 32767) await _breathe();
      }
      mark('orients');
      for (final entry in orients.entries) {
        await add('orient:${entry.key}', entry.key, '按画面方向归类的图像', '构图',
            entry.value);
      }

      // 关注度：把自动判为低关注（缓存、素材、构建产物）的文件收成一档。
      // 手动标「关注」的不进；手动标「不关注」的一定进——用户的判定优先。
      final lowAttn = <int>[];
      for (var k = 0; k < alive.length; k++) {
        final r = rows[alive[k]];
        final manual = spec.attentionOverrides[r.rel];
        final low = manual == 'mute' ||
            (manual != 'keep' && _attentionOf(r).score < kAttentionLow);
        if (low) lowAttn.add(alive[k]);
        if ((k & 16383) == 16383) await _breathe();
      }
      mark('attn');
      await add('attn:low', '低关注 · 待整理', '缓存、图标素材与构建产物', '关注度',
          lowAttn,
          accent: 3);

      // 相似
      similar = await _similarOf(alive);
      mark('similar');
      for (final c in similar) {
        await add('similar:${c.key}', '相似 · ${c.reason.split(' · ').first}',
            c.reason, '相似度', c.members.toList());
      }

      // 最近新增
      final now = DateTime.fromMillisecondsSinceEpoch(spec.nowMs);
      final fresh = <int>[];
      for (var k = 0; k < alive.length; k++) {
        if (now.difference(rows[alive[k]].when).inDays < 7) fresh.add(alive[k]);
        if ((k & 32767) == 32767) await _breathe();
      }
      await add('fresh7', '本周新增', '最近 7 天进入媒体库的内容', '时间 · 最近 7 天', fresh);

      // 常看 / 大文件原有的「先按打开次数 / 体积排一遍」是白做的：`add()` 最后
      // 一律按时间倒序重排，那两遍只影响同一刻的先后，这里省掉。
      final hot = <int>[];
      for (var k = 0; k < alive.length; k++) {
        if ((spec.viewCounts[rows[alive[k]].rel] ?? 0) >= 2) hot.add(alive[k]);
        if ((k & 32767) == 32767) await _breathe();
      }
      await add('often', '常看内容', '按打开次数排序', '行为 · 打开 ≥ 2 次', hot);

      final big = <int>[];
      for (var k = 0; k < alive.length; k++) {
        if (rows[alive[k]].size >= 20 * 1024 * 1024) big.add(alive[k]);
        if ((k & 32767) == 32767) await _breathe();
      }
      await add('big', '大文件', '20 MB 以上、占空间的素材', '体积 · ≥ 20 MB', big);
      mark('big');
    }

    /* ---------------- 标签集合 ----------------
       每个标签就是一个集合：手动打的标签即刻成组（哪怕只有 1 个文件），
       自动标签沿用「至少 2 个文件」的门槛。 */
    final byTag = <String, List<int>>{};
    final tagIsManual = <String, bool>{};
    for (var k = 0; k < alive.length; k++) {
      final r = rows[alive[k]];
      final own = spec.tags[r.rel];
      final seenTag = <String>{};
      if (own != null) {
        for (final t in own) {
          if (t.isEmpty) continue;
          if (seenTag.add(t)) (byTag[t] ??= <int>[]).add(alive[k]);
          tagIsManual[t] = true;
        }
      }
      for (final t in autoTagsOf(r)) {
        if (seenTag.add(t)) (byTag[t] ??= <int>[]).add(alive[k]);
      }
      if ((k & 8191) == 8191) await _breathe();
    }
    mark('tags');
    final tagNames = byTag.keys.toList()
      ..sort((a, b) {
        final d = byTag[b]!.length.compareTo(byTag[a]!.length);
        return d != 0 ? d : a.compareTo(b);
      });
    for (final t in tagNames) {
      final list = byTag[t]!;
      // 手动标签永远成组；自动标签没有用户意图背书，仍要 2 个起。
      if (tagIsManual[t] != true && list.length < 2) continue;
      _sortByWhen(list);
      out.add(_Draft(
        'tag:$t',
        '#$t',
        tagIsManual[t] == true ? '你打的标签「$t」聚合的内容' : '自动标签「$t」聚合的内容',
        '标签 · $t',
        2,
        true,
        true,
        spec.smartPinned['tag:$t'] == true,
        spec.smartHidden['tag:$t'] == true,
        Int32List.fromList(list),
      ));
    }

    for (final m in spec.manuals) {
      final list = <int>[];
      for (var k = 0; k < alive.length; k++) {
        if (m.rels.contains(rows[alive[k]].rel)) list.add(alive[k]);
        if ((k & 32767) == 32767) await _breathe();
      }
      out.add(_Draft(
        'manual:${m.id}',
        m.name,
        m.desc,
        '手动集合 · ${list.length} 个文件',
        1,
        false,
        false,
        m.pinned,
        m.hidden,
        Int32List.fromList(list),
      ));
    }

    // 隐藏的不进列表（与旧口径一致），其余按 钉固 → 数量 → 名称 排。
    mark('manual');
    final visible = out.where((v) => !v.hidden).toList();
    visible.sort((a, b) {
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      if (a.members.length != b.members.length) {
        return b.members.length.compareTo(a.members.length);
      }
      return a.name.compareTo(b.name);
    });
    mark('sort');

    // 封面：同一张图尽量别同时当几个集合的封面。
    final coverUses = <int, int>{};
    for (var k = 0; k < visible.length; k++) {
      final v = visible[k];
      final members = v.members;
      var best = -1;
      var bestUse = 0;
      for (var i = 0; i < members.length; i++) {
        final row = members[i];
        if (!rows[row].hasFrameThumb) continue;
        final use = coverUses[row] ?? 0;
        if (best < 0 || use < bestUse) {
          best = i;
          bestUse = use;
        }
      }
      if (best < 0) continue;
      v.cover = best;
      coverUses[members[best]] = bestUse + 1;
      if ((k & 63) == 63) await _breathe();
    }
    mark('cover');

    return CollectionsOutcome(
      collections: [
        for (final v in visible)
          CollectionResult(
            id: v.id,
            name: v.name,
            desc: v.desc,
            ruleLabel: v.ruleLabel,
            accent: v.accent,
            smart: v.smart,
            tag: v.tag,
            pinned: v.pinned,
            hidden: v.hidden,
            coverIndex: v.cover,
            members: v.members,
          ),
      ],
      similar: similar,
      version: spec.version,
      similarComputed: spec.autoCollections,
      unsorted: unsortedIdx,
      timings: _tm.join(' '),
    );
  }

  /* ---------------- 明细 ---------------- */

  /// 按「属于哪一刻」倒序。同一刻按下标排：桶是按行序填的，所以这等价于
  /// 稳定排序，与 UI 侧归并排序的结果一致。
  void _sortByWhen(List<int> list) {
    list.sort((a, b) {
      final c = rows[b].when.compareTo(rows[a].when);
      return c != 0 ? c : a - b;
    });
  }

  /// 成员完全相同的集合只留先出现的那个（旧口径：把所有 rel 排序后拼串比较）。
  /// 这里换成「排序后的下标」：与 rel 一一对应，但不用拼 20 万次长字符串。
  bool _remember(Map<int, List<Int32List>> seen, Int32List canon) {
    var h = 0x811C9DC5;
    for (var i = 0; i < canon.length; i++) {
      h = (h ^ canon[i]) * 0x01000193;
      h &= 0x7FFFFFFF;
    }
    final bucket = seen[h];
    if (bucket == null) {
      seen[h] = <Int32List>[canon];
      return true;
    }
    for (final other in bucket) {
      if (other.length != canon.length) continue;
      var same = true;
      for (var i = 0; i < canon.length; i++) {
        if (other[i] != canon[i]) {
          same = false;
          break;
        }
      }
      if (same) return false;
    }
    bucket.add(canon);
    return true;
  }

  String? _categoryOf(MediaItem i) {
    var value = _catCache[i.rel];
    if (value == null) {
      // 只算类别那一段：`classify()` 会给每条多造四五个对象，后台这么分配会
      // 把共享堆的 UI 线程一起拖进停顿（见 `categoryValueOf` 的注释）。
      final hit = categoryValueOf(i);
      value = hit ?? _none;
      if (_catCache.length > 400000) _catCache.clear();
      _catCache[i.rel] = value;
    }
    if (value == _none) return null;
    if (spec.dismissed.contains('${i.rel}|category|$value')) return null;
    return value;
  }

  String? _toneOf(MediaItem i) {
    final hex = i.dominant;
    if (hex == null) return null;
    var hit = _toneCache[hex];
    if (hit == null) {
      hit = toneOf(i) ?? _none;
      if (_toneCache.length > 20000) _toneCache.clear();
      _toneCache[hex] = hit;
    }
    return hit == _none ? null : hit;
  }

  Map<String, int> get _fanout {
    final key = '${spec.version}|${rows.length}';
    final cached = _fanoutCache;
    if (cached != null && _fanoutKey == key) return cached;
    final map = <String, int>{};
    for (final i in rows) {
      map[i.dir] = (map[i.dir] ?? 0) + 1;
    }
    _fanoutKey = key;
    return _fanoutCache = map;
  }

  Attention _attentionOf(MediaItem i) {
    final manual = spec.attentionOverrides[i.rel];
    if (manual == 'keep') return const Attention(100, ['你手动标记为关注']);
    if (manual == 'mute') return const Attention(0, ['你手动标记为不关注']);
    final key = '${spec.version}|${rows.length}';
    if (_attnKey != key) {
      _attnCache.clear();
      _attnKey = key;
    }
    final cached = _attnCache[i.rel];
    if (cached != null) return cached;
    final a = AttentionScorer(
      viewCounts: spec.viewCounts,
      detailSeen: spec.detailSeen,
      recent: spec.recent,
      favorites: spec.favorites,
    ).score(i, _fanout[i.dir] ?? 0);
    _attnCache[i.rel] = a;
    return a;
  }

  Future<List<SimilarResult>> _similarOf(List<int> alive) async {
    final buckets = <String, List<int>>{};
    for (var k = 0; k < alive.length; k++) {
      final r = rows[alive[k]];
      if (r.kind == MediaKind.image && r.width != null && r.height != null) {
        final key =
            '${aspectBucketOf(r.aspect)}|${_toneOf(r) ?? 'x'}|${projectOf(r) ?? ''}';
        (buckets[key] ??= <int>[]).add(alive[k]);
      }
      if ((k & 32767) == 32767) await _breathe();
    }
    final out = <SimilarResult>[];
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
      out.add(SimilarResult(
          entry.key, bits.join(' · '), Int32List.fromList(entry.value)));
    }
    return out;
  }
}
