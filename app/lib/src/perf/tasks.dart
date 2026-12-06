import 'dart:async';

/// 应用内任务分级调度。
///
/// 为什么要有它：缩略图、预览取字节、视频首帧、PPT 栅格化以前全挤在一个
/// FIFO 闸门（`_Gate(3)`）里排队。用户在预览里按「下一张」，请求得排在一屏
/// 卡片的冷解码后面；反过来，用户刚停下来看的那一屏，又要等一堆后台重活。
/// 结果是两头都不顺：该快的慢，不该急的抢着吃内存。闪退多半也是这样攒出来的
/// ——同一时刻在飞的解码太多，内存/显存顶到天花板。
///
/// 三档语义（从高到低，和你给的那条线一致）：
///
/// | 档位 | 对应你说的 | 典型任务 |
/// | --- | --- | --- |
/// | [TaskTier.interactive] | ① 用户操作（UIUX） | 点开文件、打开预览、切下一张 |
/// | [TaskTier.visible] | ② 窗口内正在看的媒体内容与缩略图 | 在屏卡片的缩略图、胶片条 |
/// | [TaskTier.bulk] | ③ 后台信息解析与其它缩略图 | PPT/模型/PDF/视频首帧、成批补解 |
///
/// ①②③ 不共享名额：用户点下去的那一刻不需要等后台让位。③ 额外串行 +
/// 节流——一次只跑一个，两次之间至少隔 [bulkGap]，用户刚有输入时
/// （[noteInteraction]）再安静 [interactionGrace]。
///
/// 这就是「操作系统级的取舍」在应用内的最小实现：不是把所有活都丢进线程池
/// 比谁快，而是明确回答「谁先跑、同时跑几个、多久允许再开一个」。
class TaskScheduler {
  TaskScheduler._();

  static final TaskScheduler instance = TaskScheduler._();

  /// 每档并发上限。前台不和后台共享名额，所以后台再忙也不会让点击变慢。
  final Map<TaskTier, int> limits = <TaskTier, int>{
    TaskTier.interactive: 3,
    TaskTier.visible: 2,
    TaskTier.bulk: 1,
  };

  /// 用户有输入之后，后台批量任务先安静这么久——手在动的时候不出重活。
  static const Duration interactionGrace = Duration(milliseconds: 220);

  /// 两次后台批量任务之间至少隔这么久。相当于给 CPU/内存加了个泄漏阀，
  /// 只会把「一次冲进去 8 张」摊成「每 40ms 一张」，峰值压力直接砍掉。
  static const Duration bulkGap = Duration(milliseconds: 40);

  final Map<TaskTier, List<_Job>> _queue = <TaskTier, List<_Job>>{
    TaskTier.interactive: <_Job>[],
    TaskTier.visible: <_Job>[],
    TaskTier.bulk: <_Job>[],
  };

  final Map<TaskTier, int> _running = <TaskTier, int>{
    TaskTier.interactive: 0,
    TaskTier.visible: 0,
    TaskTier.bulk: 0,
  };

  final Map<TaskTier, int> _started = <TaskTier, int>{
    TaskTier.interactive: 0,
    TaskTier.visible: 0,
    TaskTier.bulk: 0,
  };

  DateTime _interactUntil = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _bulkNextAt = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _bulkTimer;
  bool _suspended = false;

  int pendingOf(TaskTier tier) => _queue[tier]!.length;
  int runningOf(TaskTier tier) => _running[tier]!;
  int startedOf(TaskTier tier) => _started[tier]!;

  /// 一行读数，供调试面板/日志用。
  String get stats {
    String one(TaskTier t) =>
        '${t.name}:${_running[t]}/${_queue[t]!.length}(${_started[t]})';
    return TaskTier.values.map(one).join(' ');
  }

  /// 用户刚动过（按下、滚动、切图）。后台批量任务据此让路。
  void noteInteraction() {
    _interactUntil = DateTime.now().add(interactionGrace);
  }

  /// 窗口最小化/进后台：所有排队和解码先停住。
  ///
  /// 最小化会把窗口 surface 拆掉，这时候还在飞的解码/纹理上传最容易把引擎
  /// 送走；停住既省电，也把「最大化最小化闪退」这条路径上的一半风险摘掉。
  void suspend() {
    _suspended = true;
    _bulkTimer?.cancel();
    _bulkTimer = null;
  }

  void resume() {
    if (!_suspended) return;
    _suspended = false;
    _pump();
  }

  bool get suspended => _suspended;

  Future<T> run<T>(TaskTier tier, Future<T> Function() body) {
    final job = _Job(tier, () async => await body());
    _queue[tier]!.add(job);
    _pump();
    return job.done.future.then((Object? v) => v as T);
  }

  Future<T> interactive<T>(Future<T> Function() body) =>
      run(TaskTier.interactive, body);

  Future<T> visible<T>(Future<T> Function() body) => run(TaskTier.visible, body);

  Future<T> bulk<T>(Future<T> Function() body) => run(TaskTier.bulk, body);

  void _pump() {
    if (_suspended) return;
    _drain(TaskTier.interactive);
    _drain(TaskTier.visible);
    _drainBulk();
  }

  void _drain(TaskTier tier) {
    while (_queue[tier]!.isNotEmpty && _running[tier]! < limits[tier]!) {
      _start(_queue[tier]!.removeAt(0));
    }
  }

  void _drainBulk() {
    const tier = TaskTier.bulk;
    while (_queue[tier]!.isNotEmpty && _running[tier]! < limits[tier]!) {
      final now = DateTime.now();
      var wait = _interactUntil.difference(now);
      final gap = _bulkNextAt.difference(now);
      if (gap > wait) wait = gap;
      if (wait > Duration.zero) {
        // 到点再回来；不轮询、不空转。
        _bulkTimer?.cancel();
        _bulkTimer = Timer(wait, () {
          _bulkTimer = null;
          _pump();
        });
        return;
      }
      _bulkNextAt = now.add(bulkGap);
      _start(_queue[tier]!.removeAt(0));
    }
  }

  void _start(_Job job) {
    final tier = job.tier;
    _running[tier] = _running[tier]! + 1;
    _started[tier] = _started[tier]! + 1;
    Future<Object?>.sync(job.body).then<void>((Object? v) {
      if (!job.done.isCompleted) job.done.complete(v);
    }, onError: (Object e, StackTrace s) {
      if (!job.done.isCompleted) job.done.completeError(e, s);
    }).whenComplete(() {
      _running[tier] = _running[tier]! - 1;
      _pump();
    });
  }
}

class _Job {
  _Job(this.tier, this.body);
  final TaskTier tier;
  final Future<Object?> Function() body;
  final Completer<Object?> done = Completer<Object?>();
}

/// 任务档位，从高到低。
enum TaskTier {
  /// 用户此刻正等着的结果。
  interactive,

  /// 屏幕上正被看着的缩略图。
  visible,

  /// 看不见的重活，串行节流。
  bulk,
}