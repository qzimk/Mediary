// Mediary · 文件系统 watcher（live index）
//
// 目的：文件一变，库就变，不再只依赖启动时比对。
//
// 设计要点
//  - 只用 dart:io（Directory.watch），不引新依赖，与服务端「纯 dart:io」
//    的约束一致；本文件不认识 Entry / IndexStore / Scanner，只负责
//    「把文件系统事件收敛成一批干净的、已去重的路径事件」，再交给
//    service/bin/mediary_service.dart 去建索引（回调式，便于单测）。
//  - 防抖 + 合并：800ms 内同一路径的多次事件合并成一条（写文件常伴随
//    create → modify → modify；批量复制一次可能有上百个事件）。
//  - move（重命名 / 移动）在 dart:io 里只有旧路径、没有新路径：按
//    delete 处理，改名后的新路径通常会紧跟着以 create 事件到达；
//    如果没到达（例如移出监听范围），条目被保守地删掉，下次启动
//    扫描会把它加回来——宁可漏一次，不可留一条指向不存在文件的记录。
//  - 监听失败是可预期的：Linux inotify 有监听数上限，Windows 整盘
//    递归监听句柄多、权限受限的目录会直接报错。某个 root 起不来时
//    只记下 failedRoots、继续监听其他 root，调用方退回启动扫描兜底。
//  - 递归监听无法排除子目录：被跳过的目录（.git、node_modules 等）
//    的事件也会到达，由调用方按扫描的同一套跳过规则过滤（shouldIgnore）。
library;

import 'dart:async';
import 'dart:io';

/// 事件合并后剩下的三种动作。目录事件也用同一套：目录删除意味着
/// 其下全部条目都要清掉，由调用方按 isDirectory 处理。
enum WatchEventKind { created, modified, deleted }

/// 一条已去重的文件系统事件。
class WatchEvent {
  const WatchEvent({
    required this.kind,
    required this.path,
    required this.isDirectory,
  });

  final WatchEventKind kind;

  /// 绝对路径，统一用正斜杠（与索引里的 `p` 同一口径）。
  final String path;

  final bool isDirectory;

  @override
  String toString() => 'WatchEvent($kind, $path, dir=$isDirectory)';
}

/// 路径归一化：反斜杠转正斜杠（Windows 的 watch 事件带反斜杠）。
String normalizeWatchPath(String raw) => raw.replaceAll('\\', '/');

/// 把同一路径上的事件按时间顺序合并成一条；不同路径互不影响。
///
/// 规则（写文件 / 覆盖保存 / 批量复制的常见序列都收敛到一条）：
///   created + modified → created
///   created + deleted  → 抵消（文件建完又删了，索引里从未有过它）
///   modified + deleted → deleted
///   deleted + created  → modified（同名文件被替换：旧条目必须失效重建）
///   其余情况取后者。
WatchEvent? coalesceWatchEvent(WatchEvent? previous, WatchEvent next) {
  if (previous == null) return next;
  return switch ((previous.kind, next.kind)) {
    (WatchEventKind.created, WatchEventKind.deleted) => null,
    (WatchEventKind.created, _) => previous,
    (WatchEventKind.deleted, WatchEventKind.created) => WatchEvent(
        kind: WatchEventKind.modified,
        path: next.path,
        isDirectory: next.isDirectory,
      ),
    _ => next,
  };
}

/// 对一批事件按路径合并，保留首次出现的顺序。
List<WatchEvent> coalesceWatchEvents(List<WatchEvent> events) {
  final merged = <String, WatchEvent>{};
  final order = <String>[];
  for (final event in events) {
    if (!merged.containsKey(event.path)) order.add(event.path);
    final next = coalesceWatchEvent(merged[event.path], event);
    if (next == null) {
      merged.remove(event.path);
      order.remove(event.path);
    } else {
      merged[event.path] = next;
    }
  }
  return [for (final path in order) merged[path]!];
}

/// 递归监听一组根目录，把文件系统事件防抖合并后批量交给 [onBatch]。
///
/// 本类只做事件收敛，不碰索引：哪些路径要、哪些跳过由调用方通过
/// [shouldIgnore] 按扫描的同一套规则决定；批处理（建 / 改 / 删索引、
/// 落盘）由调用方实现。
class LiveIndexWatcher {
  LiveIndexWatcher({
    required this.roots,
    required this.shouldIgnore,
    required this.onBatch,
    this.debounce = const Duration(milliseconds: 800),
    this.maxBatch = 500,
    this.onLog,
    this.onRootError,
  });

  final List<String> roots;

  /// 该路径的事件是否应忽略（调用方按扫描的跳过规则实现）。
  final bool Function(String path, bool isDirectory) shouldIgnore;

  /// 一批已合并的事件。实现方应只动变化的条目，不要重扫。
  final Future<void> Function(List<WatchEvent> events) onBatch;

  /// 无新事件后等多久才交批。写文件常带一串连续 modify，太短会
  /// 把一次保存拆成多批、反复重建同一条目。
  final Duration debounce;

  /// 待处理事件达到这个数就立即交批，不再等防抖到期（批量复制时
  /// 避免内存里攒着上万个未处理事件）。
  final int maxBatch;

  final void Function(String message)? onLog;
  final void Function(String root, Object error)? onRootError;

  final List<StreamSubscription<FileSystemEvent>> _subscriptions = [];
  final Map<String, WatchEvent> _pending = {};
  final List<String> _pendingOrder = [];
  Timer? _flushTimer;
  bool _started = false;
  bool _stopping = false;
  DateTime? _lastEventAt;
  final List<String> _failedRoots = [];

  bool get running => _started && _subscriptions.isNotEmpty;
  List<String> get failedRoots => List.unmodifiable(_failedRoots);
  DateTime? get lastEventAt => _lastEventAt;
  int get pendingCount => _pendingOrder.length;

  Future<void> start() async {
    if (_started) return;
    _started = true;
    for (final root in roots) {
      final dir = Directory(root);
      if (!dir.existsSync()) {
        _failRoot(root, 'root does not exist');
        continue;
      }
      try {
        final sub = dir.watch(recursive: true).listen(
              _onEvent,
              onError: (Object error) {
                _failRoot(root, error);
              },
              cancelOnError: false,
            );
        _subscriptions.add(sub);
      } catch (e) {
        _failRoot(root, e);
      }
    }
    _log('watcher listening · ${_subscriptions.length}/${roots.length} roots');
  }

  void _onEvent(FileSystemEvent event) {
    if (_stopping) return;
    final path = normalizeWatchPath(event.path);
    final isDir = event.isDirectory;
    if (shouldIgnore(path, isDir)) return;
    final WatchEventKind kind;
    switch (event.type) {
      case FileSystemEvent.create:
        kind = WatchEventKind.created;
      case FileSystemEvent.modify:
        kind = WatchEventKind.modified;
      case FileSystemEvent.delete:
        kind = WatchEventKind.deleted;
      case FileSystemEvent.move:
        // 重命名 / 移动：dart:io 只给旧路径。按 delete 处理，新路径
        // 通常会紧跟着以 create 到达；没到达时下次启动扫描会补回。
        kind = WatchEventKind.deleted;
      default:
        return;
    }
    _lastEventAt = DateTime.now();
    final next = WatchEvent(kind: kind, path: path, isDirectory: isDir);
    final merged = coalesceWatchEvent(_pending[path], next);
    if (merged == null) {
      _pending.remove(path);
      _pendingOrder.remove(path);
    } else {
      if (!_pending.containsKey(path)) _pendingOrder.add(path);
      _pending[path] = merged;
    }
    if (_pendingOrder.length >= maxBatch) {
      unawaited(_flush());
      return;
    }
    _flushTimer?.cancel();
    _flushTimer = Timer(debounce, () => unawaited(_flush()));
  }

  Future<void> _flush() async {
    _flushTimer?.cancel();
    _flushTimer = null;
    if (_pendingOrder.isEmpty) return;
    final batch = [for (final path in _pendingOrder) _pending[path]!];
    _pending.clear();
    _pendingOrder.clear();
    try {
      await onBatch(batch);
    } catch (e) {
      // 批处理失败不能把 watcher 一起带走：记日志，事件已消费；
      // 丢掉的更新由下次启动扫描兜底（索引是只读的，不会因此丢文件，
      // 只是这次的新文件要等到下次启动才出现）。
      _log('watcher batch failed · $e');
    }
  }

  /// 停止监听。停之前把未发出的事件先 flush 一次，免得关服务丢更新。
  Future<void> stop() async {
    if (!_started) return;
    _stopping = true;
    await _flush();
    _flushTimer?.cancel();
    for (final sub in _subscriptions) {
      await sub.cancel();
    }
    _subscriptions.clear();
    _started = false;
    _stopping = false;
    _log('watcher stopped');
  }

  void _failRoot(String root, Object error) {
    if (!_failedRoots.contains(root)) _failedRoots.add(root);
    if (onRootError != null) {
      onRootError!(root, error);
    } else {
      _log('watcher root failed · $root · $error');
    }
  }

  void _log(String message) => onLog?.call(message);
}
