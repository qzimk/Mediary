import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'models.dart';
import 'plat/dom.dart';

/// 应用级播放队列：一条队列，音频和视频都往里塞。
///
/// 它不属于任何页面，也不跟灯箱绑定：关掉预览、换页、换视图，队列都还在，
/// 底栏那条播放条也还在。这一层只负责「有哪些、当前第几条」；真正出声的是
/// 预览里的解码器，所以「从队列里点一条」的语义是「打开它并开始播」。
class PlayQueue extends ChangeNotifier {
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

  /// 只纳一条：已在队列里就跟随当前位（不重建用户队列），
  /// 不在则队列只剩这一条。呈现单个文件时用这个，不 seed 全视图。
  void seedOne(MediaItem item) {
    if (!isPlayable(item)) return;
    final at = _items.indexWhere((e) => e.id == item.id);
    if (at >= 0) {
      _index = at;
    } else {
      _items
        ..clear()
        ..add(item);
      _index = 0;
    }
    notifyListeners();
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
    final base = _index < 0 ? 0 : _index;
    _index = (base + d + _items.length) % _items.length;
    notifyListeners();
  }

  void removeAt(int i) {
    if (i < 0 || i >= _items.length) return;
    _items.removeAt(i);
    if (_items.isEmpty) {
      _index = -1;
    } else if (_index >= _items.length) {
      _index = _items.length - 1;
    }
    notifyListeners();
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
  NamedQueue(
      {required this.id,
      required this.name,
      required this.itemIds,
      required this.createdAt});
  final String id;
  String name;
  final List<String> itemIds;
  final DateTime createdAt;
  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'items': itemIds,
        'createdAt': createdAt.toIso8601String()
      };
  static NamedQueue? fromJson(Map map) {
    final id = '${map['id'] ?? ''}'.trim();
    final name = '${map['name'] ?? ''}'.trim();
    if (id.isEmpty || name.isEmpty) return null;
    final raw = map['items'];
    return NamedQueue(
        id: id,
        name: name,
        itemIds: [
          if (raw is List)
            for (final e in raw)
              if ('$e'.isNotEmpty) '$e'
        ],
        createdAt:
            DateTime.tryParse('${map['createdAt'] ?? ''}') ?? DateTime.now());
  }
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
        if (e is Map) {
          final q = NamedQueue.fromJson(e);
          if (q != null) _queues.add(q);
        }
      }
    } catch (_) {
      _queues.clear();
    }
  }

  void _persist() {
    lsSet(_key, jsonEncode(_queues.map((q) => q.toJson()).toList()));
    notifyListeners();
  }

  ({NamedQueue queue, int accepted, int rejected}) create(
      String name, Iterable<MediaItem> seed) {
    load();
    final ids = <String>[];
    var rejected = 0;
    for (final item in seed) {
      if (!isPlayable(item)) {
        rejected++;
      } else if (!ids.contains(item.id)) {
        ids.add(item.id);
      }
    }
    final q = NamedQueue(
        id: 'q${DateTime.now().microsecondsSinceEpoch}',
        name: name.trim().isEmpty ? '未命名队列' : name.trim(),
        itemIds: ids,
        createdAt: DateTime.now());
    _queues.add(q);
    _persist();
    return (queue: q, accepted: ids.length, rejected: rejected);
  }

  void rename(String id, String name) {
    for (final q in _queues) {
      if (q.id == id && name.trim().isNotEmpty) q.name = name.trim();
    }
    _persist();
  }

  void delete(String id) {
    _queues.removeWhere((q) => q.id == id);
    _persist();
  }

  int addItems(String id, Iterable<MediaItem> items) {
    NamedQueue? target;
    for (final q in _queues) {
      if (q.id == id) target = q;
    }
    if (target == null) return 0;
    var added = 0;
    for (final item in items) {
      if (isPlayable(item) && !target.itemIds.contains(item.id)) {
        target.itemIds.add(item.id);
        added++;
      }
    }
    if (added > 0) _persist();
    return added;
  }

  void removeItem(String id, String itemId) {
    for (final q in _queues) {
      if (q.id == id) q.itemIds.remove(itemId);
    }
    _persist();
  }
}

/// 一组智能推荐：必须说明来源和参照。
class QueueRecommendation {
  const QueueRecommendation(
      {required this.title, required this.reason, required this.items});
  final String title;
  final String reason;
  final List<MediaItem> items;
}

/// 按队列已有内容（或建队列种子）生成推荐组。只用已有数据：
/// 音频标签、所在目录、观看计数、收藏。每组带来源说明。
List<QueueRecommendation> recommendForQueue(
    {required List<MediaItem> seed,
    required List<MediaItem> library,
    required Map<String, int> viewCounts,
    required Set<String> favorites,
    int perGroupCap = 50}) {
  final inQueue = seed.map((e) => e.id).toSet();
  bool candidate(MediaItem e) => isPlayable(e) && !inQueue.contains(e.id);
  final groups = <QueueRecommendation>[];
  void addGroup(String title, String reason, List<MediaItem> items) {
    if (items.isEmpty) return;
    groups.add(QueueRecommendation(
        title: title, reason: reason, items: items.take(perGroupCap).toList()));
  }

  final albums = <String, int>{};
  final artists = <String, int>{};
  final dirs = <String, int>{};
  for (final e in seed) {
    final album = e.audio?.album?.trim() ?? '';
    final artist = e.audio?.artist?.trim() ?? '';
    if (album.isNotEmpty) albums[album] = (albums[album] ?? 0) + 1;
    if (artist.isNotEmpty) artists[artist] = (artists[artist] ?? 0) + 1;
    if (e.dir.isNotEmpty) dirs[e.dir] = (dirs[e.dir] ?? 0) + 1;
  }
  for (final entry in albums.entries) {
    addGroup('同专辑', '与《${entry.key}》同专辑，参照队列里已有的 ${entry.value} 首', [
      for (final e in library)
        if (candidate(e) && (e.audio?.album?.trim() ?? '') == entry.key) e
    ]);
  }
  for (final entry in artists.entries) {
    addGroup('同艺人', '与 ${entry.key} 同艺人，参照队列里已有的 ${entry.value} 首', [
      for (final e in library)
        if (candidate(e) && (e.audio?.artist?.trim() ?? '') == entry.key) e
    ]);
  }
  for (final entry in dirs.entries) {
    addGroup('同目录', '与队列里 ${entry.value} 项同在「${entry.key}」文件夹', [
      for (final e in library)
        if (candidate(e) && e.dir == entry.key) e
    ]);
  }
  final often = [
    for (final e in library)
      if (candidate(e) && (viewCounts[e.rel] ?? 0) > 1) e
  ]..sort((a, b) => (viewCounts[b.rel] ?? 0).compareTo(viewCounts[a.rel] ?? 0));
  addGroup('常播', '参照你的打开次数，打开过不止一次的可播文件', often);
  addGroup('收藏', '参照你的收藏，里面可播的文件', [
    for (final e in library)
      if (candidate(e) && favorites.contains(e.rel)) e
  ]);
  return groups;
}
