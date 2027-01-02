// MED-IARY CONTRACT
// 职责：任务面板的只读数据源：从调度器记录投影成面板可直接渲染的快照。
// 边界：只修改本文件职责内逻辑；跨文件行为变化须同步调用方、实现与测试。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

// 任务面板的只读数据源：从调度器记录投影成面板可直接渲染的快照。
//
// 面板不直接碰调度器内部状态，也不另立一套「锁 / 忙」的状态；它只订阅这里的
// 快照。任务排队、并发上限、终态全部以调度器为唯一事实源，这里只做投影，
// 不做二次判断。
//
// 为什么快照不可变：面板只是消费者，不允许回写任务状态；状态迁移只发生在
// 调度器与编辑控制器里。面板每次取快照拿到的都是新列表，旧快照不会被悄悄改。

import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models.dart';
import '../perf/tasks.dart';
import '../plat/dom.dart';
import 'edit.dart';
import 'spec.dart';

/// 取绝对路径的目录尾段：`C:\media\2023\shot.jpg` → `2023`；取不到返回 null。
///
/// 面板一行要同时摆文件名和它所在的目录尾段；完整路径太长，整段贴出来既挤
/// 又泄隐私，所以只留最后一级目录。
String? pathTailOf(String? absPath) {
  if (absPath == null || absPath.isEmpty) return null;
  final sep = Platform.pathSeparator;
  final i = absPath.lastIndexOf(sep);
  if (i <= 0) return null;
  final dir = absPath.substring(0, i);
  final j = dir.lastIndexOf(sep);
  return j < 0 ? dir : dir.substring(j + 1);
}

/// 批量任务里被跳过的一个子项：格式不支持、无改动、不在本机索引等。
///
/// 跳过不是失败：不计入成功也不计入失败，但要在父任务计数与面板里看得见。
class MetaSkip {
  const MetaSkip({
    required this.id,
    required this.name,
    this.pathTail,
    required this.reason,
  });

  /// 媒体项稳定身份（= `MediaItem.id`）。
  final String id;

  /// 文件名（不含目录）。
  final String name;

  /// 所在目录的路径尾段；取不到为 null。
  final String? pathTail;

  /// 为什么跳过。
  final String reason;
}

/// 一批写入的汇总结果：成功数 / 失败数 / 跳过数。
class MetaBatchOutcome {
  const MetaBatchOutcome({
    required this.ok,
    required this.failed,
    required this.skipped,
  });

  final int ok;
  final int failed;
  final int skipped;
}

/// 单文件写入的超时阈值与重试次数。
///
/// 读写走仓库现成的 `lsGet` / `lsSet`（桌面落 `%APPDATA%\Mediary\prefs.json`，
/// 浏览器落 localStorage），不另造存储。每次使用时现读，改完立即生效，重启后
/// 还在。
class MetaWriteConfig {
  MetaWriteConfig._();

  static const String kTimeoutSeconds = 'mediary.meta.timeoutSeconds';
  static const String kRetries = 'mediary.meta.retries';

  /// 默认超时 10 秒。
  ///
  /// 依据：在这台机器上用 `app/assets/demo` 里的真实 JPEG（165–283KB）走现有
  /// `ExifToolWriter.write` 路径连跑 15 次，单文件写入 633–758ms、中位 709ms；
  /// 10s 约为实测最大值的 13 倍，给大文件、磁盘抖动、杀软扫描留余量，又不至于
  /// 让一个卡死的进程把批量任务挂住。
  static const int defaultTimeoutSeconds = 10;

  /// 默认重试 1 次（即首次失败后再试 1 次，共 2 次尝试）。
  static const int defaultRetries = 1;

  /// 阈值合法区间：短于 3s 容易把正常的大文件误判成超时；长于 120s 就失去
  /// 「卡住就释放」的意义。
  static const int minTimeoutSeconds = 3;
  static const int maxTimeoutSeconds = 120;
  static const int maxRetries = 5;

  static int timeoutSeconds() {
    final v = int.tryParse(lsGet(kTimeoutSeconds) ?? '');
    if (v == null) return defaultTimeoutSeconds;
    return v.clamp(minTimeoutSeconds, maxTimeoutSeconds);
  }

  static Duration writeTimeout() => Duration(seconds: timeoutSeconds());

  /// 重试次数（首次之后再试几次）。
  static int retries() {
    final v = int.tryParse(lsGet(kRetries) ?? '');
    if (v == null) return defaultRetries;
    return v.clamp(0, maxRetries);
  }

  /// 一共允许几次尝试（1 + 重试次数）。
  static int maxAttempts() => 1 + retries();

  static void setTimeoutSeconds(int v) =>
      lsSet(kTimeoutSeconds, v.clamp(minTimeoutSeconds, maxTimeoutSeconds).toString());

  static void setRetries(int v) =>
      lsSet(kRetries, v.clamp(0, maxRetries).toString());
}

/// 判断一次失败是不是超时。
///
/// 只有进程级等待超时才重试；文件被独占、格式不支持、退出码报错等属于确定
/// 结论，直接失败，不重写。
bool isTimeoutError(String? message) {
  if (message == null || message.isEmpty) return false;
  return message.startsWith('写入超时') || message.contains('TimeoutException');
}

/// 批量写入入口：一条父任务 + N 个子项，子项状态独立。
///
/// 单条写入也是「只有一个子项的任务」，不另写一套。实际执行落在
/// [MetaEditController.runBatch]；门面只是按名字调用的薄委托。
///
/// [controller] 可注入测试替身控制器；不传时用进程内共享 `instance`。
/// 门面与控制器方法走的是同一条实现，生产态不会绕过锁 / 快照 / 索引回写任何一层。
Future<MetaBatchOutcome> runMetaBatch({
  required String label,
  required List<MediaItem> items,
  required Map<MetaField, Object?> changes,
  List<MetaSkip> skipped = const [],
  MetaEditController? controller,
}) {
  return (controller ?? MetaEditController.instance).runBatch(
    label: label,
    items: items,
    changes: changes,
    skipped: skipped,
  );
}

/// 面板可直接渲染的一条任务快照。
///
/// 注意：这里没有 0.0–1.0 的进度字段。元数据写入没有可报的中间百分比，
/// 面板只按 [state] 渲染确定状态（排队中 / 写入中 / 重试中 / 已完成 / 失败 /
/// 超时 / 已跳过 / 部分失败），不画进度条。
class MetaTaskSnapshot {
  MetaTaskSnapshot({
    required this.id,
    required this.label,
    required this.fileName,
    required this.pathTail,
    required this.state,
    required this.enqueuedAt,
    this.parentId,
    this.itemKey,
    this.startedAt,
    this.finishedAt,
    this.error,
    this.attempt = 1,
    this.maxAttempts = 1,
    this.skipReason,
    this.okCount = 0,
    this.failedCount = 0,
    this.skippedCount = 0,
    this.children = const [],
  });

  factory MetaTaskSnapshot.fromRecord(TaskRecord r) => MetaTaskSnapshot(
        id: r.id,
        label: r.label,
        fileName: r.fileName,
        pathTail: r.pathTail,
        state: r.state,
        enqueuedAt: r.enqueuedAt,
        parentId: r.parentId,
        itemKey: r.itemKey,
        startedAt: r.startedAt,
        finishedAt: r.finishedAt,
        error: r.error,
        attempt: r.attempt,
        maxAttempts: r.maxAttempts,
        skipReason: r.skipReason,
        okCount: r.okCount,
        failedCount: r.failedCount,
        skippedCount: r.skippedCount,
        children: [for (final c in r.children) MetaTaskSnapshot.fromRecord(c)],
      );

  /// 面板列表键。
  final String id;

  /// 这次操作是什么，如「写入：标题、拍摄时间」「撤销上次修改」。
  final String label;

  /// 目标文件名（不含目录）。
  final String fileName;

  /// 目标文件所在目录的路径尾段；取不到为 null。
  final String? pathTail;

  final TaskState state;

  /// 父任务记录 id；null 表示顶层任务。
  final String? parentId;

  /// 媒体项稳定身份（= `MediaItem.id`）。
  final String? itemKey;

  /// 入队时间、开始时间、结束时间；未到的阶段为 null。
  final DateTime enqueuedAt;
  final DateTime? startedAt;
  final DateTime? finishedAt;

  /// 失败 / 超时的原因原文；成功终态为 null。
  final String? error;

  /// 当前第几次尝试（从 1 起）。
  final int attempt;

  /// 一共允许几次尝试。
  final int maxAttempts;

  /// 被跳过的原因；仅 [TaskState.skipped] 时非空。
  final String? skipReason;

  /// 父任务子项计数；叶子任务恒为 0。
  final int okCount;
  final int failedCount;
  final int skippedCount;

  /// 子项快照；空列表表示叶子任务。
  final List<MetaTaskSnapshot> children;

  /// 是否还没出终态。面板据此决定要不要在这一项旁边放「忙碌」标记。
  bool get inFlight =>
      state == TaskState.queued ||
      state == TaskState.running ||
      state == TaskState.retrying;

  /// 当前步骤文案。只给确定状态，不给百分比。
  String get stepText {
    switch (state) {
      case TaskState.queued:
        return '排队中';
      case TaskState.running:
        return '写入中';
      case TaskState.retrying:
        return '超时，重试中（第 $attempt/$maxAttempts 次）';
      case TaskState.ok:
        return '已完成';
      case TaskState.failed:
        return '失败';
      case TaskState.timeout:
        return '超时';
      case TaskState.skipped:
        return '已跳过';
      case TaskState.partial:
        return '部分失败';
    }
  }

  /// 已耗时：已结束取终态时刻；还在跑取当前时刻；还没开始返回 null。
  ///
  /// 耗时不在快照里存可变时钟值，面板刷新时现算——否则隔一秒就全过期。
  Duration? elapsedNow([DateTime? now]) {
    final start = startedAt;
    if (start == null) return null;
    final end = finishedAt ?? now ?? DateTime.now();
    final d = end.difference(start);
    return d < Duration.zero ? Duration.zero : d;
  }
}

/// 面板接线用的数据源。
///
/// 用法见文件末尾的接线示例：面板订阅 [listenable]，每次回调读 [snapshots]
/// 渲染即可。除调度器单例外不引入别的状态源。
class MetaTaskSource {
  MetaTaskSource({TaskScheduler? scheduler})
      : _scheduler = scheduler ?? TaskScheduler.instance;

  final TaskScheduler _scheduler;

  /// 面板订阅这个：记录入队、开始、终态都会触发刷新。
  ValueListenable<List<TaskRecord>> get listenable => _scheduler.taskListenable;

  /// 当前全部任务的渲染快照（含已完成的——完成后不摘除，面板要能回看
  /// 刚才那条为什么失败）。每次返回新列表，不改原记录。
  ///
  /// 顺序：父任务在前，其子项紧随其后；面板可直接按这个顺序渲染，也可按
  /// [MetaTaskSnapshot.parentId] 折叠分组。
  List<MetaTaskSnapshot> get snapshots {
    final all = <MetaTaskSnapshot>[
      for (final r in _scheduler.taskSnapshot) MetaTaskSnapshot.fromRecord(r),
    ];
    final roots = all.where((s) => s.parentId == null).toList();
    final out = <MetaTaskSnapshot>[];
    for (final parent in roots) {
      out.add(parent);
      out.addAll(all.where((s) => s.parentId == parent.id));
    }
    // 没有挂到父任务上的孤儿记录（理论上不存在）兜底也带上。
    for (final s in all) {
      if (!out.contains(s)) out.add(s);
    }
    return out;
  }

  /// 单条关闭：摘掉这条记录及其子项。
  void dismiss(String id) => _scheduler.dismissTask(id);

  /// 整体清空。
  void clear() => _scheduler.clearTasks();
}
