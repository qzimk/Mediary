// MED-IARY CONTRACT
// 职责：PRD 2.1 §5–§6: one processing pipeline, incremental plans and explicit
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// PRD 2.1 §5–§6: one processing pipeline, incremental plans and explicit
/// task states. This file is deliberately pure Dart (no browser imports) so
/// the planner can be unit-tested without a Web runtime.
library;

/// Everything IMPS needs to decide whether a file is new, changed or unchanged.
class FileFingerprint {
  const FileFingerprint({
    required this.rel,
    required this.size,
    required this.modifiedMs,
  });

  final String rel;
  final int size;
  final int modifiedMs;

  bool matches(FileFingerprint other) => rel == other.rel && size == other.size && modifiedMs == other.modifiedMs;
}

/// PRD 2.1 §5.2: only the affected tasks should run again.
class FileChangeSet {
  const FileChangeSet({
    required this.added,
    required this.changed,
    required this.unchanged,
    required this.removed,
  });

  final Set<String> added;
  final Set<String> changed;
  final Set<String> unchanged;
  final Set<String> removed;

  int get total => added.length + changed.length + unchanged.length + removed.length;
  int get affected => added.length + changed.length + removed.length;
  bool get isNoop => affected == 0;

  String get summary {
    if (isNoop) return '没有检测到变化';
    final parts = <String>[];
    if (added.isNotEmpty) parts.add('新增 ${added.length}');
    if (changed.isNotEmpty) parts.add('更新 ${changed.length}');
    if (removed.isNotEmpty) parts.add('移除 ${removed.length}');
    return parts.join(' · ');
  }
}

/// Pure planning step used by both the engine and unit tests.
FileChangeSet planChanges({
  required Map<String, FileFingerprint> previous,
  required Map<String, FileFingerprint> incoming,
}) {
  final added = <String>{};
  final changed = <String>{};
  final unchanged = <String>{};

  incoming.forEach((rel, next) {
    final old = previous[rel];
    if (old == null) {
      added.add(rel);
    } else if (old.matches(next)) {
      unchanged.add(rel);
    } else {
      changed.add(rel);
    }
  });

  final removed = previous.keys.where((rel) => !incoming.containsKey(rel)).toSet();
  return FileChangeSet(added: added, changed: changed, unchanged: unchanged, removed: removed);
}

/// 分片版 plan：18 万条双向查表同步跑会堵住反馈帧，每片让出。
Future<FileChangeSet> planChangesChunked({
  required Map<String, FileFingerprint> previous,
  required Map<String, FileFingerprint> incoming,
  required Future<void> Function() breath,
}) async {
  final added = <String>{}, changed = <String>{}, unchanged = <String>{};
  var tick = 0;
  final slice = Stopwatch()..start();
  for (final e in incoming.entries) {
    final old = previous[e.key];
    if (old == null) { added.add(e.key); }
    else if (old.matches(e.value)) { unchanged.add(e.key); }
    else { changed.add(e.key); }
    if ((++tick & 4095) == 4095 && slice.elapsedMilliseconds >= 6) {
      await breath(); slice.reset();
    }
  }
  final removed = <String>{};
  for (final rel in previous.keys) {
    if (!incoming.containsKey(rel)) removed.add(rel);
    if ((++tick & 4095) == 4095 && slice.elapsedMilliseconds >= 6) {
      await breath(); slice.reset();
    }
  }
  return FileChangeSet(
      added: added, changed: changed, unchanged: unchanged, removed: removed);
}

/// PRD 2.1 §6.2: every background stage has an explicit, inspectable state.
enum PipelineStage { discovery, identification, metadata, thumbnail, classification, relationship, presentation }

enum TaskState { pending, processing, completed, failed, skipped, cancelled }

class ImpsRun {
  ImpsRun({required this.sourceId, required this.changes})
      : startedAt = DateTime.now(),
        _states = {
          PipelineStage.discovery: TaskState.completed,
          PipelineStage.identification: TaskState.processing,
          PipelineStage.metadata: TaskState.pending,
          PipelineStage.thumbnail: TaskState.pending,
          PipelineStage.classification: TaskState.pending,
          PipelineStage.relationship: TaskState.pending,
          PipelineStage.presentation: TaskState.pending,
        };

  final String sourceId;
  final FileChangeSet changes;
  final DateTime startedAt;
  final Map<PipelineStage, TaskState> _states;

  TaskState stateOf(PipelineStage stage) => _states[stage] ?? TaskState.pending;

  void mark(PipelineStage stage, TaskState state) => _states[stage] = state;

  /// Called once index rows exist. Thumbnails/relationships continue in the
  /// background; they must never block browsing.
  void indexed() {
    mark(PipelineStage.identification, TaskState.completed);
    mark(PipelineStage.metadata, TaskState.completed);
    mark(PipelineStage.thumbnail, TaskState.processing);
    mark(PipelineStage.classification, TaskState.processing);
    mark(PipelineStage.relationship, TaskState.processing);
    mark(PipelineStage.presentation, TaskState.completed);
  }

  void failed(PipelineStage stage) => mark(stage, TaskState.failed);
}

/// Owns the incremental index and the current run. The UI never needs to know
/// which stage is running; it only consumes [FileChangeSet] summaries.
class ImpsEngine {
  final Map<String, Map<String, FileFingerprint>> _fingerprints = {};
  ImpsRun? lastRun;
  Duration? lastDuration;

  FileChangeSet plan(
    String sourceId,
    Map<String, FileFingerprint> incoming, {
    Map<String, FileFingerprint>? previousOverride,
  }) {
    final previous = previousOverride ?? _fingerprints[sourceId] ?? const <String, FileFingerprint>{};
    final changes = planChanges(previous: previous, incoming: incoming);
    lastRun = ImpsRun(sourceId: sourceId, changes: changes);
    return changes;
  }

  Future<FileChangeSet> planChunked(
    String sourceId,
    Map<String, FileFingerprint> incoming, {
    Map<String, FileFingerprint>? previousOverride,
    required Future<void> Function() breath,
  }) async {
    final previous = previousOverride ?? _fingerprints[sourceId] ?? const <String, FileFingerprint>{};
    final changes = await planChangesChunked(
        previous: previous, incoming: incoming, breath: breath);
    lastRun = ImpsRun(sourceId: sourceId, changes: changes);
    return changes;
  }

  void commit(String sourceId, Map<String, FileFingerprint> incoming, {required Duration duration}) {
    _fingerprints[sourceId] = Map<String, FileFingerprint>.unmodifiable(incoming);
    lastDuration = duration;
    lastRun?.indexed();
  }

  void failCurrentStage(PipelineStage stage) => lastRun?.failed(stage);

  void forgetSource(String sourceId) {
    _fingerprints.remove(sourceId);
    if (lastRun?.sourceId == sourceId) lastRun = null;
  }

  void clear() {
    _fingerprints.clear();
    lastRun = null;
    lastDuration = null;
  }

  int get trackedFiles => _fingerprints.values.fold(0, (sum, map) => sum + map.length);
}

FileFingerprint fingerprintOf({required String rel, required int size, required DateTime modified}) =>
    FileFingerprint(rel: rel, size: size, modifiedMs: modified.millisecondsSinceEpoch);
