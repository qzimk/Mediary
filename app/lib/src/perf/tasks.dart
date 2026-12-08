import 'dart:async';

import 'package:flutter/foundation.dart' show ValueNotifier;

/// 应用内任务分级调度。
///
/// 为什么要有它：缩略图、预览取字节、视频首帧、PPT 栅格化以前全挤在一个
/// FIFO 闸门（`_Gate(3)`）里排队。用户在预览里按「下一张」，请求得排在一屏
/// 卡片的冷解码后面；反过来，用户刚停下来看的那一屏，又要等一堆后台重活。
/// 结果是两头都不顺：该快的慢，不该急的抢着吃内存。闪退多半也是这样攒出来的
/// ——同一时刻在飞的解码太多，内存/显存顶到天花板。
///
/// 四档语义（从高到低）：
///
/// | 档位 | 对应 | 典型任务 |
/// | --- | --- | --- |
/// | [TaskTier.focus] | 用户此刻**正盯着的那一张** | 预览里当前文件的取字节与解码 |
/// | [TaskTier.interactive] | ① 用户操作（UIUX） | 点开文件、切页、切下一张 |
/// | [TaskTier.visible] | ② 窗口内正在看的媒体内容与缩略图 | 在屏卡片的缩略图、胶片条 |
/// | [TaskTier.bulk] | ③ 后台信息解析与其它缩略图 | PPT/模型/PDF/视频首帧、成批补解 |
///
/// 四档不共享名额：用户点下去的那一刻不需要等后台让位。③ 额外串行 +
/// 节流——一次只跑一个，两次之间至少隔 [bulkGap]，用户刚有输入时
/// （[noteInteraction]）再安静 [interactionGrace]。
///
/// **焦点**（[beginFocus]）是这一层最上面的那道闸：它不是第四种任务，而是
/// 「现在只有一张图对用户有意义」这个事实本身。焦点在的时候，卡片缩略图
/// 和后台重活一律不再新开（已在飞的跑完为止），构视图这类协作任务也会
/// 把让出间隔从 1ms 拉到 24ms —— 不暂停、不丢弃，只是把手让开。
///
/// 这就是「操作系统级的取舍」在应用内的最小实现：不是把所有活都丢进线程池
/// 比谁快，而是明确回答「谁先跑、同时跑几个、多久允许再开一个」。
class TaskScheduler {
  TaskScheduler._();

  static final TaskScheduler instance = TaskScheduler._();

  /// 每档并发上限。前台不和后台共享名额，所以后台再忙也不会让点击变慢。
  final Map<TaskTier, int> limits = <TaskTier, int>{
    TaskTier.focus: 1,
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
    TaskTier.focus: <_Job>[],
    TaskTier.interactive: <_Job>[],
    TaskTier.visible: <_Job>[],
    TaskTier.bulk: <_Job>[],
  };

  final Map<TaskTier, int> _running = <TaskTier, int>{
    TaskTier.focus: 0,
    TaskTier.interactive: 0,
    TaskTier.visible: 0,
    TaskTier.bulk: 0,
  };

  final Map<TaskTier, int> _started = <TaskTier, int>{
    TaskTier.focus: 0,
    TaskTier.interactive: 0,
    TaskTier.visible: 0,
    TaskTier.bulk: 0,
  };

  DateTime _interactUntil = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _bulkNextAt = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _bulkTimer;
  bool _suspended = false;

  /* ---------------- 焦点 ----------------
     用户打开预览，等于当场宣布「此刻只有这一张图有意义」。在这之前，
     18.9 万条的构视图、在屏卡片的解码、PPT 首帧的补解会一起摊在同一块
     CPU 上，用户按「下一张」时等的是别人没干完的活。

     焦点不是「又一档任务」，而是这个事实的开关：它在的时候，visible 和
     bulk 不再新开（已在飞的跑完），构视图的让出间隔从 1ms 拉到 24ms
     —— 降速继续，不暂停、不丢弃，只是把手让开。

     过期是必须的兜底：任何一个调用方忘了 end，整个应用就会永远慢半拍。
     所以每次 begin 都带一个到期时间（默认 [focusMaxHold]），用户每动一下
     就顺手续期（[noteInteraction]），真忘了也不会超过这个上限。 */
  FocusHandle? _focus;

  /// 焦点与焦点队列的每次变化都会 +1。
  ///
  /// 界面据此回答一个很具体的问题：「用户正在看的那一张，现在还在不在载入」。
  /// 预览底栏那句「· 载入中」就挂在这上面——不是在猜时间，是真的看队列。
  final ValueNotifier<int> focusTick = ValueNotifier<int>(0);

  int get focusBusy => _running[TaskTier.focus]! + _queue[TaskTier.focus]!.length;

  /// 焦点最长能撑多久不被续期。手机上没人会盯着一张图超过这个时间还不动手；
  /// 真超了就是调用方漏了 end，这时候宁可恢复速度。
  static const Duration focusMaxHold = Duration(seconds: 8);

  /// 焦点期协作任务的让出间隔。24ms ≈ 每 42 帧才让出一次心跳，
  /// 18.9 万条按 256 一条块算是 738 块，满速 0.7s，焦点期约 18s ——
  /// 也就是「用户看完一张图的时间，刚好够它在背后慢慢挪一段」。
  static const int focusYieldMs = 24;

  /// 平时的让出间隔。
  ///
  /// **必须是 0，不能是 1。** Windows 的等待定时器粒度是 15.6ms，`Timer(1ms)`
  /// 和 `Timer(15ms)` 一样慢；18.9 万条 185 个让出点白白多花 2.9 秒，门禁
  /// F4（进页 p99 ≤ 400ms）就是这么红的。0 走的是「立刻投递到事件队列」，
  /// 一样把控制权交回给 Flutter 的帧回调，只是不陪系统定时器睡觉。
  static const int normalYieldMs = 0;

  /// 当前是否有焦点。轻量：只读，不触发调度，可以在 `limitOf` 里放心调。
  bool get hasFocus {
    final f = _focus;
    if (f == null || f._ended) return false;
    return DateTime.now().isBefore(f._until);
  }

  String get focusWhy => hasFocus ? (_focus?._why ?? '') : '';

  /// 「用户真的在看某个东西」——预览、取字节这类焦点。
  ///
  /// 导航焦点（`nav`）不在此列：它只是为了让新页面的缩略图先于后台任务，
  /// 不该把构视图的让出间隔也从 1ms 拉到 24ms。否则用户切到「全部文件」时，
  /// 扫 18.9 万条要 185 × 24ms ≈ 4.4 秒才出内容 —— 门禁 F4 直接红。
  bool get deepFocus => hasFocus && (_focus?._why != 'nav');

  /// 打开预览 / 切到下一张时调用。同一时刻只有一个焦点，后到的接管先到的。
  FocusHandle beginFocus(String why) {
    final handle = FocusHandle._(this, why, DateTime.now().add(focusMaxHold));
    _focus = handle;
    _pump();
    focusTick.value++;
    return handle;
  }

  void _release(FocusHandle handle) {
    if (handle._ended) return;
    handle._ended = true;
    if (identical(_focus, handle)) {
      _focus = null;
      _pump();
      focusTick.value++;
    }
  }

  /// 协作任务的让出点。
  ///
  /// 焦点期睡 [focusYieldMs]，否则睡 [normalMs]。**只睡这一口气就继续干活**，
  /// 不在这里等焦点结束 —— 等就成了暂停，用户关掉预览时会发现自己刚才那一页
  /// 一步没动。
  Future<void> yieldForFocus([int normalMs = normalYieldMs]) async {
    if (deepFocus) {
      // 用户正在看一张图：构视图把手让开，醒来一次就继续，不暂停。
      await Future<void>.delayed(const Duration(milliseconds: focusYieldMs));
      return;
    }
    // 平时（以及只有导航焦点时）：睡 1ms。
    //
    // 试过两个「更聪明」的写法，都被门禁打回来了：
    //  · `Timer(0)`（立刻回队）——事件循环被 timer 填满，平台消息插不进来，
    //    构视图 0.7 秒跑完但一帧没画，帧间隔被记成整段时长（p99=4000ms）。
    //  · 等 `addPostFrameCallback` —— 窗口在后台时 Flutter 根本不来帧，
    //    每次让出都吃满超时，17 万条直接 4 秒。
    await Future<void>.delayed(Duration(milliseconds: normalMs));
  }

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
    // 焦点租约到期的兜底：调用方漏了 end，也最多让应用慢一个租约周期。
    final f = _focus;
    if (f != null && (!f.active || f._ended)) {
      _focus = null;
      _pump();
    }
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
    // 用户盯着的那一张：任何时候都只有一张在飞，也不受压力降档影响。
    if (tier == TaskTier.focus) return 1;
    final base = limits[tier]!;
    if (tier == TaskTier.interactive) {
      // 用户点下去的那一下永远不让位；压力下也只从 3 收到 2。
      return _pressure > 0 ? (base > 1 ? 2 : base) : base;
    }
    if (tier == TaskTier.visible) {
      // 焦点期不再新开卡片解码：用户在预览里，卡片没人看。
      if (hasFocus) return 0;
      if (calm || _pressure > 0) return 1;
      return base;
    }
    // 后台档：安静期、高压期、焦点期都不跑。
    if (calm || _pressure > 0 || hasFocus) return 0;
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
        ' focus=${hasFocus ? 1 : 0} calm=${calm ? 1 : 0} pressure=$_pressure';
  }

  /// 用户刚动过（按下、滚动、切图）。后台批量任务据此让路。
  void noteInteraction() {
    _interactUntil = DateTime.now().add(interactionGrace);
    // 手还在动，说明预览没关：顺手续期，免得一份 8 秒的租约在长视频播放
    // 到第 9 秒时突然到期，后台重活凭空插回 40ms 的节奏里。
    final f = _focus;
    if (f != null && !f._ended) {
      final until = DateTime.now().add(focusMaxHold);
      if (until.isAfter(f._until)) f._until = until;
    }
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
    if (tier == TaskTier.focus) {
      // 后到的那一张插到最前：用户又按了一次「下一张」，前面排队的那张
      // 已经没人要了。焦点档同时只跑一个，所以这里最多挤着两三张。
      _queue[tier]!.insert(0, job);
      focusTick.value++;
    } else {
      _queue[tier]!.add(job);
    }
    _pump();
    return job.done.future.then((Object? v) => v as T);
  }

  /// 最高档：用户此刻正盯着的那一个文件。
  Future<T> focus<T>(Future<T> Function() body) => run(TaskTier.focus, body);

  Future<T> interactive<T>(Future<T> Function() body) =>
      run(TaskTier.interactive, body);

  Future<T> visible<T>(Future<T> Function() body) => run(TaskTier.visible, body);

  Future<T> bulk<T>(Future<T> Function() body) => run(TaskTier.bulk, body);

  void _pump() {
    if (_suspended) return;
    _drain(TaskTier.focus);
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
      if (tier == TaskTier.focus) focusTick.value++;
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

/// 一个焦点的租约。
///
/// 由 [TaskScheduler.beginFocus] 发出，调用方在「用户不再看这个」时 [end]。
/// end 可以重复调（快速连点下一张会连着 end 好几个），只有最后发出去的那份
/// 真的能关掉闸门 —— 前面几张的结束不该把后一张的地盘一起收走。
class FocusHandle {
  FocusHandle._(this._owner, this._why, this._until);

  final TaskScheduler _owner;
  final String _why;
  DateTime _until;
  bool _ended = false;

  String get why => _why;
  bool get active => !_ended && DateTime.now().isBefore(_until);

  void end() => _owner._release(this);
}

/// 任务档位，从高到低。
enum TaskTier {
  /// 用户此刻正盯着的那一个文件（预览里的当前项）。
  focus,

  /// 用户此刻正等着的结果。
  interactive,

  /// 屏幕上正被看着的缩略图。
  visible,

  /// 看不见的重活，串行节流。
  bulk,
}