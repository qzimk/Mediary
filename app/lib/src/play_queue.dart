// MED-IARY CONTRACT
// 职责：维护 play_queue.dart 已声明的公开接口及其现有单一职责。
// 边界：只修改本文件职责内逻辑；跨文件行为变化须同步调用方、实现与测试。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import 'models.dart';
import 'plat/dom.dart';
import 'plat/files.dart';

/// 应用级播放队列：一条队列，音频和视频都往里塞。
///
/// 它不属于任何页面，也不跟灯箱绑定：关掉预览、换页、换视图，队列都还在，
/// 底栏那条播放条也还在。这一层只负责「有哪些、当前第几条」；真正出声的是
/// 预览里的解码器，所以「从队列里点一条」的语义是「打开它并开始播」。
/// build 期 notify 会触发 setState/markNeedsBuild during build：
/// 影幕 initState 里 claimStage/follow 正是此路。延到帧后合并通知。
mixin SafeNotify on ChangeNotifier {
  bool _notifyPending = false;
  @override
  void notifyListeners() {
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      if (_notifyPending) return;
      _notifyPending = true;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        _notifyPending = false;
        super.notifyListeners();
      });
      return;
    }
    super.notifyListeners();
  }
}

class PlayQueue extends ChangeNotifier with SafeNotify {
  PlayQueue._();

  static final PlayQueue i = PlayQueue._();

  final List<MediaItem> _items = <MediaItem>[];

  List<MediaItem> get items => List<MediaItem>.unmodifiable(_items);

  int get length => _items.length;

  bool get isEmpty => _items.isEmpty;

  int _index = -1;

  int get index => _index;

  MediaItem? get current =>
      _index >= 0 && _index < _items.length ? _items[_index] : null;

  /// 用这一批条目重建队列，并把当前指向 [current]。
  ///
  /// 队列只收能播的（音频、视频）。同一批数据重复进来时不去重建：先比 id
  /// 序列，一样就只把当前位挪过去——否则每开一次预览，队列的滚动位置和
  /// 「接下来」都会被无形的手打回原样。
  void seed(Iterable<MediaItem> source, MediaItem current) {
    final next = <MediaItem>[
      for (final i in source)
        if (isPlayable(i)) i,
    ];
    var same = next.length == _items.length;
    if (same) {
      for (var i = 0; i < next.length; i++) {
        if (next[i].id != _items[i].id) {
          same = false;
          break;
        }
      }
    }
    if (!same) {
      _items
        ..clear()
        ..addAll(next);
    }
    _index = _items.indexWhere((e) => e.id == current.id);
    notifyListeners();
  }

  /// 只纳一条：已在队列里就跟随当前位，不在则追加到队尾并指向它。
  /// 呈现单个文件时用这个，不 seed 全视图。
  ///
  /// 不许清空重建（2026-12-31 业主报 bug）：先把一首加入队列、再打开
  /// 第二首，旧实现把队列清成只剩正播这首，用户建的队列被无声吃掉。
  /// 「点击呈现只把单个文件纳入队列」是纳入，不是替换。
  void seedOne(MediaItem item) {
    if (!isPlayable(item)) return;
    final at = _items.indexWhere((e) => e.id == item.id);
    if (at >= 0) {
      _index = at;
    } else {
      _items.add(item);
      _index = _items.length - 1;
    }
    notifyListeners();
  }

  /// 追加到队尾。已在队列返回 false（不重复塞同一条）。
  bool add(MediaItem item) {
    if (!isPlayable(item)) return false;
    if (_items.any((e) => e.id == item.id)) return false;
    _items.add(item);
    if (_index < 0) _index = 0;
    notifyListeners();
    return true;
  }

  /// 插到当前条目之后（下一首播放）。已在队列则挪到下一首位置。
  bool insertNext(MediaItem item) {
    if (!isPlayable(item)) return false;
    final at = _items.indexWhere((e) => e.id == item.id);
    if (at >= 0 && at == _index) return false;
    if (at >= 0) {
      _items.removeAt(at);
      if (at < _index) _index--;
    }
    final pos = _index < 0 ? 0 : _index + 1;
    _items.insert(pos.clamp(0, _items.length), item);
    if (_index < 0) _index = 0;
    notifyListeners();
    return true;
  }

  void jumpTo(int i) {
    if (i < 0 || i >= _items.length) return;
    _index = i;
    notifyListeners();
  }

  /// 当前条目跟着预览走：灯箱里翻到下一首，队列的「当前」也要跟着动。
  void follow(MediaItem item) {
    final at = _items.indexWhere((e) => e.id == item.id);
    if (at >= 0 && at != _index) {
      _index = at;
      notifyListeners();
    }
  }

  void next() => _step(1);

  void prev() => _step(-1);

  void _step(int d) {
    if (_items.isEmpty) return;
    _index = nextIndex(d);
    notifyListeners();
  }

  void removeAt(int i) {
    if (i < 0 || i >= _items.length) return;
    _items.removeAt(i);
    if (_items.isEmpty) {
      _index = -1;
    } else if (i < _index) {
      // 删的是当前项之前的：当前位左移一格，否则「当前」悄悄换了首。
      _index--;
    } else if (_index >= _items.length) {
      _index = _items.length - 1;
    }
    notifyListeners();
  }

  bool removeById(String id) {
    final at = _items.indexWhere((e) => e.id == id);
    if (at < 0) return false;
    removeAt(at);
    return true;
  }

  bool shuffle = false;
  final math.Random _rng = math.Random();

  void setShuffle(bool v) {
    shuffle = v;
    notifyListeners();
  }

  /// 下一位下标：随机开时避开当前项（只有一项时还是它），
  /// 关时顺序绕回。引擎 step 与队列 next 共用这一处口径。
  int nextIndex(int delta) {
    if (_items.isEmpty) return -1;
    if (shuffle && _items.length > 1) {
      var n = _index;
      while (n == _index) {
        n = _rng.nextInt(_items.length);
      }
      return n;
    }
    final base = _index < 0 ? 0 : _index;
    return (base + delta + _items.length) % _items.length;
  }

  /// 批量追加（多选/整集合加入）：按序入队、已在队列跳过不重复，
  /// 返回实际加入数。正播不被打断（不动当前位）。
  int addAll(Iterable<MediaItem> items) {
    var added = 0;
    for (final item in items) {
      if (!isPlayable(item)) continue;
      if (_items.any((e) => e.id == item.id)) continue;
      _items.add(item);
      added++;
    }
    if (added > 0) {
      if (_index < 0) _index = 0;
      notifyListeners();
    }
    return added;
  }

  /// 拖动排序的落点逻辑：移动后当前位跟着同一首走。
  void move(int from, int to) {
    if (from < 0 || from >= _items.length) return;
    final target = to.clamp(0, _items.length - 1);
    if (from == target) return;
    final curId = current?.id;
    final item = _items.removeAt(from);
    _items.insert(target, item);
    if (curId != null) _index = _items.indexWhere((e) => e.id == curId);
    notifyListeners();
  }

  static const String _persistKey = 'mediary.playQueue.current.v1';
  bool _restored = false;

  @override
  void notifyListeners() {
    // 当前队列持久化：重启恢复清单与当前位（不自动出声）。
    try {
      lsSet(
          _persistKey,
          jsonEncode({
            'items': [for (final e in _items) e.id],
            'paths': {
              for (final e in _items)
                if (e.absPath != null) e.id: e.absPath,
            },
            'names': {for (final e in _items) e.id: e.name},
            'index': _index,
            'shuffle': shuffle,
          }));
    } catch (_) {}
    super.notifyListeners();
  }

  /// 启动恢复一次：顺 id/路径解析，丢失的跳过。只恢复清单不播放。
  Future<void> restore(List<MediaItem> library) async {
    if (_restored) return;
    _restored = true;
    final raw = lsGet(_persistKey);
    if (raw == null || _items.isNotEmpty) return;
    try {
      final map = jsonDecode(raw) as Map;
      final q = NamedQueue.fromJson({
        'id': 'current',
        'name': 'current',
        'items': map['items'],
        'paths': map['paths'],
        'names': map['names'],
      });
      if (q == null) return;
      final r = await resolveNamedQueue(q, library);
      if (r.items.isEmpty || _items.isNotEmpty) return;
      _items.addAll(r.items);
      final idx = (map['index'] as num?)?.toInt() ?? 0;
      _index = idx.clamp(0, _items.length - 1);
      shuffle = map['shuffle'] == true;
      notifyListeners();
    } catch (_) {}
  }

  void clear() {
    if (_items.isEmpty && _index < 0) return;
    _items.clear();
    _index = -1;
    notifyListeners();
  }
}

/// 能不能进播放队列：只有「播放式」文件——音频、视频、动图。
/// 动图按内容签名判定（[MediaItem.isAnimatedImage]），不看扩展名。
bool isPlayable(MediaItem item) =>
    item.kind == MediaKind.audio ||
    item.kind == MediaKind.video ||
    item.isAnimatedImage;

/// 一份命名的播放队列：可保存、可切换的清单。只存条目 id，
/// 装载时 id 对不上的条目跳过，不让旧队列把应用带崩。
class NamedQueue {
  NamedQueue({required this.id, required this.name, required this.itemIds, required this.createdAt, Map<String,String>? itemPaths, Map<String,String>? itemNames})
      : itemPaths = itemPaths ?? {}, itemNames = itemNames ?? {};
  final String id;
  String name;
  final List<String> itemIds;
  /// id → 原文件绝对路径。队列不能只存 id：索引没载入/没返存时，
  /// 点播放要顺路径找原文件；路径也不在了才是丢失。
  final Map<String, String> itemPaths;
  final Map<String, String> itemNames;
  final DateTime createdAt;
  Map<String, Object?> toJson() => {'id': id, 'name': name, 'items': itemIds, 'paths': itemPaths, 'names': itemNames, 'createdAt': createdAt.toIso8601String()};
  static NamedQueue? fromJson(Map map) {
    final id = '${map['id'] ?? ''}'.trim();
    final name = '${map['name'] ?? ''}'.trim();
    if (id.isEmpty || name.isEmpty) return null;
    final raw = map['items'];
    Map<String,String> strMap(Object? v) => v is Map ? {for (final e in v.entries) '${e.key}': '${e.value}'} : {};
    return NamedQueue(id: id, name: name, itemIds: [if (raw is List) for (final e in raw) if ('$e'.isNotEmpty) '$e'], createdAt: DateTime.tryParse('${map['createdAt'] ?? ''}') ?? DateTime.now(), itemPaths: strMap(map['paths']), itemNames: strMap(map['names']));
  }
  void remember(MediaItem item) {
    if (item.absPath != null) itemPaths[item.id] = item.absPath!;
    itemNames[item.id] = item.name;
  }
}

/// 队列装载解析：先按 id 对当前索引，索引里没有就顺存下的路径重建条目
/// （文件还在就能播）；路径也没有/文件不在的归入 missing，不静默吞掉。
Future<({List<MediaItem> items, List<({String id, String name, String? path})> missing})>
    resolveNamedQueue(NamedQueue queue, List<MediaItem> library) async {
  final byId = {for (final e in library) e.id: e};
  final items = <MediaItem>[];
  final missing = <({String id, String name, String? path})>[];
  for (final id in queue.itemIds) {
    final hit = byId[id];
    if (hit != null) { items.add(hit); continue; }
    final path = queue.itemPaths[id];
    final name = queue.itemNames[id] ?? (path == null ? id : path.replaceAll('\\','/').split('/').last);
    if (path != null && await localFileExists(path)) {
      final cut = id.indexOf('|');
      items.add(MediaItem(
        sourceId: cut > 0 ? id.substring(0, cut) : 'queue',
        rel: cut > 0 ? id.substring(cut + 1) : name,
        name: name, dir: '', kind: kindForName(name),
        size: 0, modified: DateTime.fromMillisecondsSinceEpoch(0), absPath: path));
    } else {
      missing.add((id: id, name: name, path: path));
    }
  }
  return (items: items, missing: missing);
}

/// 全部命名队列的存取。落盘走与集合同一 prefs 通道，键名独立。
class PlayQueueStore extends ChangeNotifier {
  PlayQueueStore._();
  static final PlayQueueStore i = PlayQueueStore._();
  static const String _key = 'mediary.playQueues.v1';
  final List<NamedQueue> _queues = [];
  bool _loaded = false;
  List<NamedQueue> get queues => List.unmodifiable(_queues);
  void load() {
    if (_loaded) return;
    _loaded = true;
    final raw = lsGet(_key);
    if (raw == null) return;
    try {
      for (final e in jsonDecode(raw) as List) {
        if (e is Map) { final q = NamedQueue.fromJson(e); if (q != null) _queues.add(q); }
      }
    } catch (_) { _queues.clear(); }
  }
  void _persist() { lsSet(_key, jsonEncode(_queues.map((q) => q.toJson()).toList())); notifyListeners(); }
  ({NamedQueue queue, int accepted, int rejected}) create(String name, Iterable<MediaItem> seed) {
    load();
    final ids = <String>[]; var rejected = 0;
    for (final item in seed) {
      if (!isPlayable(item)) { rejected++; } else if (!ids.contains(item.id)) { ids.add(item.id); }
    }
    final q = NamedQueue(id: 'q${DateTime.now().microsecondsSinceEpoch}', name: name.trim().isEmpty ? '未命名队列' : name.trim(), itemIds: ids, createdAt: DateTime.now());
    for (final item in seed) { if (ids.contains(item.id)) q.remember(item); }
    _queues.add(q); _persist();
    return (queue: q, accepted: ids.length, rejected: rejected);
  }
  void rename(String id, String name) { for (final q in _queues) { if (q.id == id && name.trim().isNotEmpty) q.name = name.trim(); } _persist(); }
  void delete(String id) { _queues.removeWhere((q) => q.id == id); _persist(); }
  int addItems(String id, Iterable<MediaItem> items) {
    NamedQueue? target;
    for (final q in _queues) { if (q.id == id) target = q; }
    if (target == null) return 0;
    var added = 0;
    for (final item in items) { if (isPlayable(item)) { target.remember(item); if (!target.itemIds.contains(item.id)) { target.itemIds.add(item.id); added++; } } }
    if (added > 0) _persist();
    return added;
  }
  void removeItem(String id, String itemId) { for (final q in _queues) { if (q.id == id) { q.itemIds.remove(itemId); q.itemPaths.remove(itemId); q.itemNames.remove(itemId); } } _persist(); }
  /// 清出所有命名队列（文件丢失时一键清）。
  void removeItemEverywhere(String itemId) { load(); for (final q in _queues) { q.itemIds.remove(itemId); q.itemPaths.remove(itemId); q.itemNames.remove(itemId); } _persist(); }
}

/// 一组智能推荐：必须说明来源和参照。
class QueueRecommendation {
  const QueueRecommendation({required this.title, required this.reason, required this.items});
  final String title;
  final String reason;
  final List<MediaItem> items;
}

/// 按队列已有内容（或建队列种子）生成推荐组。只用已有数据：
/// 音频标签、所在目录、观看计数、收藏。每组带来源说明。
List<QueueRecommendation> recommendForQueue({required List<MediaItem> seed, required List<MediaItem> library, required Map<String, int> viewCounts, required Set<String> favorites, int perGroupCap = 50}) {
  final inQueue = seed.map((e) => e.id).toSet();
  bool candidate(MediaItem e) => isPlayable(e) && !inQueue.contains(e.id);
  final groups = <QueueRecommendation>[];
  void addGroup(String title, String reason, List<MediaItem> items) {
    if (items.isEmpty) return;
    groups.add(QueueRecommendation(title: title, reason: reason, items: items.take(perGroupCap).toList()));
  }
  final albums = <String, int>{}; final artists = <String, int>{}; final dirs = <String, int>{};
  for (final e in seed) {
    final album = e.audio?.album?.trim() ?? ''; final artist = e.audio?.artist?.trim() ?? '';
    if (album.isNotEmpty) albums[album] = (albums[album] ?? 0) + 1;
    if (artist.isNotEmpty) artists[artist] = (artists[artist] ?? 0) + 1;
    if (e.dir.isNotEmpty) dirs[e.dir] = (dirs[e.dir] ?? 0) + 1;
  }
  for (final entry in albums.entries) {
    addGroup('同专辑', '与《${entry.key}》同专辑，参照队列里已有的 ${entry.value} 首', [for (final e in library) if (candidate(e) && (e.audio?.album?.trim() ?? '') == entry.key) e]);
  }
  for (final entry in artists.entries) {
    addGroup('同艺人', '与 ${entry.key} 同艺人，参照队列里已有的 ${entry.value} 首', [for (final e in library) if (candidate(e) && (e.audio?.artist?.trim() ?? '') == entry.key) e]);
  }
  for (final entry in dirs.entries) {
    addGroup('同目录', '与队列里 ${entry.value} 项同在「${entry.key}」文件夹', [for (final e in library) if (candidate(e) && e.dir == entry.key) e]);
  }
  final often = [for (final e in library) if (candidate(e) && (viewCounts[e.rel] ?? 0) > 1) e]..sort((a, b) => (viewCounts[b.rel] ?? 0).compareTo(viewCounts[a.rel] ?? 0));
  addGroup('常播', '参照你的打开次数，打开过不止一次的可播文件', often);
  addGroup('收藏', '参照你的收藏，里面可播的文件', [for (final e in library) if (candidate(e) && favorites.contains(e.rel)) e]);
  return groups;
}
