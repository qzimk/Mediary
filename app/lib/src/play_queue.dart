import 'package:flutter/foundation.dart';

import 'models.dart';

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
        if (i.kind == MediaKind.audio || i.kind == MediaKind.video) i,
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
