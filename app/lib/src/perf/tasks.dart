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

  /* ---------------- 冷启动安静期与内存压力 ----------------
     这两条是「宁可慢，也别崩」的落点。

     实测过的崩法：双击桌面快捷方式，进程起来 4–8 秒内直接消失，事件日志里
     是 `nvwgf2umx.dll 0xC0000005`（NVIDIA 的 D3D11 用户态驱动）。崩溃不在
     Dart 里，而是**纹理上传过密**把驱动送走：冷启动那一刻，索引一次性灌进
     十八万条、恢复的滚动位置又是几万像素，一屏卡片、集合封面、首页模块同时
     开始解图，几十张纹理挤在几帧里上传，驱动先崩，进程随后。

     所以启动不再「尽快把能看到的东西全画出来」，而是分两段：
       ① [calm] 安静期（默认 3 秒）：前台照常、可见档降到 1、后台档完全停摆；
       ② [pressure] 内存压力：RSS 超阈值就再降一档，等它落回去才恢复。

     代价是首屏出图慢一两秒——这正是「宁愿慢一点处理完不重要的事件」。 */

  /// 安静期终点。启动后由 `boot()` 设置。
  DateTime _calmUntil = DateTime.fromMillisecondsSinceEpoch(0);

  /// 内存压力档位：0 正常，1 高压（只在临界时用）。
  int _pressure = 0;

  /// RSS 探针。桌面端由 `main()` 注入（`dart:io` 的 ProcessInfo），
  /// web 端不注入，压力档永远为 0。
  int Function()? rssProbe;

  /// 高压阈值：这台机器实测稳定运行在 350–500MB，到 1.4GB 说明已经在
  /// 「解码结果来不及释放」的区间里，再往上就是上面那条崩溃路径。
  static const int pressureHighBytes = 1400 * 1024 * 1024;
  static const int pressureLowBytes = 1000 * 1024 * 1024;

  Timer? _memTimer;
  DateTime _pressureUntil = DateTime.fromMillisecondsSinceEpoch(0);

  bool get calm => DateTime.now().isBefore(_calmUntil);
  int get pressure => _pressure;

  /// 启动时调一次：[calm] 内后台档不干活，[watchMemory] 决定要不要看内存。
  void boot({Duration calmFor = const Duration(seconds: 3), bool watchMemory = true}) {
    _calmUntil = DateTime.now().add(calmFor);
    // 安静期内不空转，到点自动唤醒后台档。
    _bulkTimer?.cancel();
    _bulkTimer = Timer(calmFor, () {
      _bulkTimer = null;
      _pump();
    });
    if (watchMemory) {
      _memTimer ??= Timer.periodic(const Duration(seconds: 2), (_) => _sampleMemory());
    }
  }

  void _sampleMemory() {
    final probe = rssProbe;
    if (probe == null) return;
    int rss;
    try {
      rss = probe();
    } catch (_) {
      return;
    }
    if (rss <= 0) return;
    final now = DateTime.now();
    if (rss >= pressureHighBytes) {
      final was = _pressure;
      _pressure = 1;
      _pressureUntil = now.add(const Duration(seconds: 10));
      if (was == 0) _pump();
    } else if (_pressure > 0 && (rss <= pressureLowBytes || now.isAfter(_pressureUntil))) {
      // 落回去就恢复，但至少要维持 10 秒——免得在阈值上下来回抖。
      _pressure = 0;
      _pump();
    }
  }

  /// 某一档此刻实际允许的并发数。
  int limitOf(TaskTier tier) {
    final base = limits[tier]!;
    if (tier == TaskTier.interactive) {
      // 用户点下去的那一下永远不让位；压力下也只从 3 收到 2。
      return _pressure > 0 ? (base > 1 ? 2 : base) : base;
    }
    if (tier == TaskTier.visible) {
      if (calm || _pressure > 0) return 1;
      return base;
    }
    // 后台档：安静期与高压期都不跑。
    if (calm || _pressure > 0) return 0;
    return base;
  }

  int pendingOf(TaskTier tier) => _queue[tier]!.length;
  int runningOf(TaskTier tier) => _running[tier]!;
  int startedOf(TaskTier tier) => _started[tier]!;

  /// 一行读数，供调试面板/日志用。
  String get stats {
    String one(TaskTier t) =>
        '${t.name}:${_running[t]}/${_queue[t]!.length}(${_started[t]})';
    return '${TaskTier.values.map(one).join(' ')}'
        ' calm=${calm ? 1 : 0} pressure=$_pressure';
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
    final limit = limitOf(tier);
    while (_queue[tier]!.isNotEmpty && _running[tier]! < limit) {
      _start(_queue[tier]!.removeAt(0));
    }
  }

  void _drainBulk() {
    const tier = TaskTier.bulk;
    if (limitOf(tier) <= 0) return;
    while (_queue[tier]!.isNotEmpty && _running[tier]! < limitOf(tier)) {
      final now = DateTime.now();
      var wait = _interactUntil.difference(now);
      final gap = _bulkNextAt.difference(now);
      if (gap > wait) wait = gap;
      // 安静期没到点就不开后台活；到点由 boot() 里那个定时器唤醒。
      if (calm) return;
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