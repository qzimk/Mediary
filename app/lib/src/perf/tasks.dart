// MED-IARY CONTRACT
// 职责：按用户焦点与内存压力调度前后台任务。
// 边界：只修改本文件职责内逻辑；跨文件行为变化须同步调用方、实现与测试。
// 红线：不得绕过焦点让路、分档限流、交互静默与 RSS 降级；调并发须附同负载数据。
// 回归：flutter test --no-pub test/task_priority_test.dart test/perf_budget_test.dart。
// END CONTRACT

import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;

import '../plat/files.dart' show cpuCount;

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
/// | [TaskTier.prefetch] | ② 视口前后几屏的缩略图预热 | 滚动方向上的在屏邻域 |
/// | [TaskTier.visible] | ③ 窗口内正在看的媒体内容与缩略图 | 在屏卡片的缩略图、胶片条 |
/// | [TaskTier.bulk] | ④ 后台信息解析与其它缩略图 | PPT/模型/PDF/视频首帧、成批补解 |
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
  ///
  /// visible 从 1 提到 4：一屏卡片停手后要等「串行解码」轮完才出图，40 张
  /// 冷图按单路解码就是十几秒。解码本身在引擎侧异步线程上跑，4 路并发不会
  /// 占住 UI 线程；真正危险的是**纹理上传密度**，那条仍由 `ThumbPace` 按
  /// 时间闸控制，跟这里的解码并发是两件事。
  // visible 按半核封顶 8（2026-12-30 缩略图对齐系统文件管理器）：旧值 3 路时
  // 一屏 40 张冷图排队 4–10 秒，是「稍大一点 10 秒出不来」的主因。
  // 解码在引擎/isolate 侧，纹理上传密度仍由 ThumbPace 时间闸单独管；
  // 内存压力时 visible 降回 1（见 limitOf），重型条目仍走 bulk 串行。
  late final Map<TaskTier, int> limits = <TaskTier, int>{
    TaskTier.focus: 1,
    TaskTier.interactive: 3,
    TaskTier.prefetch: 3,
    TaskTier.visible: (cpuCount ~/ 2).clamp(4, 8),
    TaskTier.bulk: 1,
  };

  /// 用户有输入之后，后台批量任务先安静这么久——手在动的时候不出重活。
  static const Duration interactionGrace = Duration(milliseconds: 220);

  /// 交互期（手还在动）后台协作任务的让出间隔。
  ///
  /// 索引构视图、按日聚合这类活跑在 UI isolate 上，分片之间本来就只让出
  /// 一个事件循环；用户拖滚动条时如果还按这个节奏跑，分片会插在拖动帧前面。
  /// 手在动的时候把让出拉长到一帧的量级：活照跑，但不会挤掉拖动那一帧。
  static const int interactionYieldMs = 12;

  /// 两次后台批量任务之间至少隔这么久。相当于给 CPU/内存加了个泄漏阀，
  /// 只会把「一次冲进去 8 张」摊成「每 40ms 一张」，峰值压力直接砍掉。
  static const Duration bulkGap = Duration(milliseconds: 40);

  /// 已结束记录保留上限：超出后按最旧淘汰。进行中的记录永远不淘汰，
  /// 即使已结束为 0、进行中超过上限也保留。
  static const int terminalRecordLimit = 50;

  final Map<TaskTier, List<_Job>> _queue = <TaskTier, List<_Job>>{
    TaskTier.focus: <_Job>[],
    TaskTier.interactive: <_Job>[],
    TaskTier.prefetch: <_Job>[],
    TaskTier.visible: <_Job>[],
    TaskTier.bulk: <_Job>[],
  };

  final Map<TaskTier, int> _running = <TaskTier, int>{
    TaskTier.focus: 0,
    TaskTier.interactive: 0,
    TaskTier.prefetch: 0,
    TaskTier.visible: 0,
    TaskTier.bulk: 0,
  };

  final Map<TaskTier, int> _started = <TaskTier, int>{
    TaskTier.focus: 0,
    TaskTier.interactive: 0,
    TaskTier.prefetch: 0,
    TaskTier.visible: 0,
    TaskTier.bulk: 0,
  };

  /* ---------------- 可观察任务记录 ----------------
     任务面板是「此刻有哪些写入在排队 / 在跑 / 成了 / 败了」的唯一事实源。
     调度器内部原来只有私有的 `_Job`，外界观察不到；这里在调度层补一份
     只读记录：入队即建档，开始、终态逐项落上去。

     为什么不做进度条：元数据写入没有可报的中间百分比——要么还没起进程，
     要么 exiftool 一把写完。所以状态只有确定的四档（queued/running/ok/
     failed/timeout），记录里**不出现 0.0–1.0 的伪进度字段**；面板只按
     状态渲染文案，不画进度条。

     记录完成后不从列表里摘掉：面板要能回看「刚才那条为什么失败」，一完成
     就消失等于把失败原因也丢了。 */
  final List<TaskRecord> _records = <TaskRecord>[];
  final Map<String, TaskRecord> _byId = <String, TaskRecord>{};
  final ValueNotifier<List<TaskRecord>> _tasks =
      ValueNotifier<List<TaskRecord>>(const []);
  int _taskSeq = 0;

  /// 面板订阅这个：入队、开始、终态都会刷新。对外只给不可变快照。
  ValueListenable<List<TaskRecord>> get taskListenable => _tasks;

  /// 当前全部任务的只读快照（含已完成的）。
  List<TaskRecord> get taskSnapshot => List.unmodifiable(_records);

  bool _publishQueued = false;

  /// 发布合并：批量任务子项在同一同步段里逐个入队/登记，每次发布都让
  /// 面板全量投影快照+重建。同一微任务段内的多次发布合并成一次；
  /// 淘汰是记录表本身的语义，仍同步做。快照直读 [_records] 不受影响。
  void _publishTasks() {
    _pruneTerminal();
    if (_publishQueued) return;
    _publishQueued = true;
    scheduleMicrotask(() {
      _publishQueued = false;
      _tasks.value = List.unmodifiable(_records);
    });
  }

  /// 淘汰已结束记录：只保留最近 [terminalRecordLimit] 条，超出按最旧走。
  /// 以父任务为一组，父淘汰带子项一起走；反过来父保留则子项结构完整。
  /// 组内任一项还在飞，整组保留，不留下孤儿子项。
  void _pruneTerminal() {
    var terminalCount = _records.where((r) => r.isTerminal).length;
    if (terminalCount <= terminalRecordLimit) return;

    // 顶层记录（父或叶子）；父已不在表里的孤儿记录也自成一组。
    final roots = _records
        .where((r) => r.parentId == null || !_byId.containsKey(r.parentId))
        .toList()
      ..sort((a, b) {
        final c = a.enqueuedAt.compareTo(b.enqueuedAt);
        return c != 0 ? c : a.seq.compareTo(b.seq);
      });

    for (final root in roots) {
      if (terminalCount <= terminalRecordLimit) break;
      final members = root.children.isEmpty
          ? <TaskRecord>[root]
          : <TaskRecord>[root, ...root.children];
      // 整组里有在飞的：整组保留。
      if (members.any((m) => m.inFlight)) continue;
      for (final m in members) {
        if (m.isTerminal) terminalCount--;
        _records.remove(m);
        _byId.remove(m.id);
      }
    }
  }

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

  int get focusBusy =>
      _running[TaskTier.focus]! + _queue[TaskTier.focus]!.length;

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

  /// 用户此刻手还在动（拖滚动条 / 滚轮 / 按住内容拖）。
  ///
  /// 这是比 [hasFocus] 更「当下」的一道闸：焦点回答「用户只看这一张」，
  /// 交互回答「用户正在等这一帧」。两者同时存在时，先保交互——焦点里的
  /// 取字节走 focus 档，不受影响；其它档一律不新开。
  bool get interacting => DateTime.now().isBefore(_interactUntil);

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
    if (interacting) {
      // 手在动：拖动那一帧永远排在后台分片前面。醒来一次就继续，不暂停。
      await Future<void>.delayed(
          const Duration(milliseconds: interactionYieldMs));
      return;
    }
    if (deepFocus) {
      // 用户正在看一张图：构视图把手让开，醒来一次就继续，不暂停。
      await Future<void>.delayed(const Duration(milliseconds: focusYieldMs));
      return;
    }
    // 平时（以及只有导航焦点时）：睡 1ms。
    //
    // 试过三个「更聪明」的写法，都被门禁/实测打回来了：
    //  · `Timer(0)`（立刻回队）——事件循环被 timer 填满，平台消息插不进来，
    //    构视图 0.7 秒跑完但一帧没画，帧间隔被记成整段时长（p99=4000ms）。
    //  · 等 `addPostFrameCallback` —— 窗口在后台时 Flutter 根本不来帧，
    //    每次让出都吃满超时，17 万条直接 4 秒。
    //  · `endOfFrame`（帧边界让出）—— 它内部会 `scheduleFrame()`，变成
    //    「每让一次就硬排一帧」，整棵壳子跟着重建，jank 从 20% 涨到 65%
    //    （`app 13:21` 那轮）。让出的代价必须小于一帧，不能要求一帧。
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

  /// 预取专用软闸：压测门禁的 RSS 上限是 420MB，预取先让路。
  ///
  /// 1400MB 那条是「快崩了」的硬线，等它触发时门禁早就红了；预取只是提前
  /// 解后面几屏，没必要为了它把在屏内容挤到 420MB 以上。到 300MB 就停新
  /// 预取，回落到 260MB 再恢复（留 40MB 迟滞，避免阈值上下来回抖）。
  static const int prefetchHoldHighBytes = 300 * 1024 * 1024;
  static const int prefetchHoldLowBytes = 260 * 1024 * 1024;

  bool _prefetchHold = false;

  Timer? _memTimer;
  DateTime _pressureUntil = DateTime.fromMillisecondsSinceEpoch(0);

  bool get calm => DateTime.now().isBefore(_calmUntil);
  int get pressure => _pressure;

  /// 启动时调一次：[calm] 内后台档不干活，[watchMemory] 决定要不要看内存。
  void boot(
      {Duration calmFor = const Duration(seconds: 6),
      bool watchMemory = true}) {
    _calmUntil = DateTime.now().add(calmFor);
    // 安静期内不空转，到点自动唤醒后台档。
    _bulkTimer?.cancel();
    _bulkTimer = Timer(calmFor, () {
      _bulkTimer = null;
      _pump();
    });
    if (watchMemory) {
      // 预取的 360MB 软闸要能及时踩住；1s 一次 ProcessInfo 读数的开销可以忽略。
      _memTimer ??=
          Timer.periodic(const Duration(seconds: 1), (_) => _sampleMemory());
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
    } else if (_pressure > 0 &&
        (rss <= pressureLowBytes || now.isAfter(_pressureUntil))) {
      // 落回去就恢复，但至少要维持 10 秒——免得在阈值上下来回抖。
      _pressure = 0;
      _pump();
    }
    if (rss >= prefetchHoldHighBytes) {
      _prefetchHold = true;
    } else if (rss <= prefetchHoldLowBytes && _prefetchHold) {
      _prefetchHold = false;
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
    if (tier == TaskTier.prefetch) {
      // 预取是唯一在「手还在动」时也允许跑的档：它存在的意义就是把用户
      // 马上要滚到的几屏先解好。焦点期、安静期、内存压力下降档为 0；
      // 交互期不降——那条闸原本是为了保住拖动帧，而预取只产出编码字节，
      // 不往光栅线程上传纹理。
      if (calm || _pressure > 0 || _prefetchHold || hasFocus || _suspended) {
        return 0;
      }
      // 可见区还有排队时预取不开新活：预取不得饿死可见区。
      // 滚动期可见请求是 deferred 不入队，这条不影响滚动预取。
      if (_queue[TaskTier.visible]!.isNotEmpty) return 0;
      return base;
    }
    if (tier == TaskTier.visible) {
      // 焦点期不再新开卡片解码：用户在预览里，卡片没人看。
      // 交互期同理：手在拖动，这一屏的图根本看不清，开解码只会抢帧。
      if (hasFocus || interacting) return 0;
      // 安静期也停可见档：启动瞬间是 family A（flutter_windows.dll memcpy src=FREE）
      // 的高发窗口——缩略图解码上传 + Impeller 自身纹理 + 媒体内核多路纹理同时
      // 灌进光栅线程，驱动顶不住就是 memcpy 源页被提前归还。安静期（当前 8s）
      // 只跑焦点档（预览里那一张）和交互档，可见档完全等光栅线程空了再说。
      if (calm) return 0;
      if (_pressure > 0) return 1;
      return base;
    }
    // 后台档：安静期、高压期、焦点期、交互期都不跑。
    if (calm || _pressure > 0 || hasFocus || interacting) return 0;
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
        ' focus=${hasFocus ? 1 : 0} hand=${interacting ? 1 : 0}'
        ' calm=${calm ? 1 : 0} pressure=$_pressure';
  }

  /// 交互闸门的唤醒定时器。
  ///
  /// `limitOf(visible/bulk)` 在交互期返回 0，队列只会被压住、不会自己醒来。
  /// 这里在交互窗口结束时补一次 [pump]，把压住的活放出来。重复调用只维护
  /// 一个定时器：手一直在动时它到点扑空一次，下一次 [noteInteraction] 再续。
  Timer? _interactTimer;

  void _armInteractionWake() {
    if (_interactTimer != null) return;
    final wait = _interactUntil.difference(DateTime.now());
    _interactTimer = Timer(
      wait > Duration.zero ? wait : const Duration(milliseconds: 1),
      () {
        _interactTimer = null;
        // 到点了手还在动（连续拖拽）：继续等，别把活提前放出来。
        if (interacting) {
          _armInteractionWake();
          return;
        }
        _pump();
      },
    );
  }

  /// 用户刚动过（按下、滚动、拖滚动条、滚轮）。后台任务据此让路。
  void noteInteraction({Duration grace = interactionGrace}) {
    _interactUntil = DateTime.now().add(grace);
    _armInteractionWake();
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
    final job = _Job(tier, () async => await body(), null);
    _enqueueJob(tier, job);
    return job.done.future.then((Object? v) => v as T);
  }

  /// 排入一条**可观察**的任务：入队即生成 [TaskRecord]，面板据此渲染。
  ///
  /// 与 [run] 的唯一区别是多一份对外可见的记录；档位、并发上限、串行节流
  /// 完全沿用既有调度策略。调用方拿到 [ObservedTask] 后 await
  /// [ObservedTask.future]，再把自己那一层的结果（成功 / 失败 / 失败原因）
  /// 用 [TaskRecord.projectResult] 投影回记录。
  ///
  /// [parentId] 非空时这是一条批量父任务下的子项；[itemKey] 是媒体项稳定身份
  /// （= `MediaItem.id`），面板按它归并同一文件的多次尝试。
  ObservedTask<T> runObserved<T>(
    TaskTier tier, {
    required String label,
    required String fileName,
    String? pathTail,
    String? parentId,
    String? itemKey,
    int maxAttempts = 1,
    required Future<T> Function(TaskRecord record) body,
  }) {
    final seq = _taskSeq++;
    final record = TaskRecord._(
      id: 'task_$seq',
      seq: seq,
      label: label,
      fileName: fileName,
      pathTail: pathTail,
      tier: tier,
      enqueuedAt: DateTime.now(),
      parentId: parentId,
      itemKey: itemKey,
      maxAttempts: maxAttempts,
    );
    _records.add(record);
    _byId[record.id] = record;
    if (parentId != null) {
      _byId[parentId]?.attachChild(record);
    }
    final job = _Job(tier, () async => await body(record), record);
    _enqueueJob(tier, job);
    _publishTasks();
    return ObservedTask<T>._(
        record, job.done.future.then((Object? v) => v as T));
  }

  /// 登记一条批量父任务记录：父任务只是分组与汇总，不占调度槽位——否则它占着
  /// bulk 单飞名额，子项会排在父任务后面形成自锁死。子项由 [runObserved] 挂到
  /// 这个父记录下面，父任务状态由子项汇总。
  TaskRecord registerParent({
    required String label,
    required String fileName,
    String? pathTail,
    String? itemKey,
    int maxAttempts = 1,
  }) {
    final seq = _taskSeq++;
    final record = TaskRecord._(
      id: 'task_$seq',
      seq: seq,
      label: label,
      fileName: fileName,
      pathTail: pathTail,
      tier: TaskTier.bulk,
      enqueuedAt: DateTime.now(),
      itemKey: itemKey,
      maxAttempts: maxAttempts,
    );
    record._markRunning();
    _records.add(record);
    _byId[record.id] = record;
    _publishTasks();
    return record;
  }

  /// 登记一条被跳过的子项（格式不支持、无改动等）。它不进调度队列、不起进程，
  /// 但要在父任务计数与面板里可见，所以同样落一份记录。
  TaskRecord registerSkipped({
    required String label,
    required String fileName,
    String? pathTail,
    String? parentId,
    String? itemKey,
    required String reason,
  }) {
    final seq = _taskSeq++;
    final record = TaskRecord._(
      id: 'task_$seq',
      seq: seq,
      label: label,
      fileName: fileName,
      pathTail: pathTail,
      tier: TaskTier.bulk,
      enqueuedAt: DateTime.now(),
      parentId: parentId,
      itemKey: itemKey,
    );
    record.markSkipped(reason);
    _records.add(record);
    _byId[record.id] = record;
    if (parentId != null) _byId[parentId]?.attachChild(record);
    _publishTasks();
    return record;
  }

  /// 面板单条关闭：摘掉这条记录及其全部子项。已在飞的任务不受影响——这里只
  /// 移除展示记录，不取消调度。
  void dismissTask(String id) {
    final target = _byId[id];
    if (target == null) return;
    final ids = <String>{id};
    for (final r in _records) {
      if (r.parentId == id) ids.add(r.id);
    }
    _records.removeWhere((r) => ids.contains(r.id));
    for (final k in ids) {
      _byId.remove(k);
    }
    _publishTasks();
  }

  /// 给批量子项补一条失败记录：body 抛错等调度器没正常落到终态的路径，避免
  /// 面板上留下一条在飞占位。不占调度槽位。
  TaskRecord recordFailure({
    required String parentId,
    required String label,
    required String fileName,
    String? pathTail,
    String? itemKey,
    required String reason,
  }) {
    final seq = _taskSeq++;
    final record = TaskRecord._(
      id: 'task_$seq',
      seq: seq,
      label: label,
      fileName: fileName,
      pathTail: pathTail,
      tier: TaskTier.bulk,
      enqueuedAt: DateTime.now(),
      parentId: parentId,
      itemKey: itemKey,
    );
    record._finish(TaskState.failed, reason);
    _records.add(record);
    _byId[record.id] = record;
    _byId[parentId]?.attachChild(record);
    _publishTasks();
    return record;
  }

  /// 面板整体清空：只摘掉已结束记录；在飞任务不清，其终态会由各自 body
  /// 重新落记录。
  void clearTasks() {
    _records.removeWhere((r) => r.isTerminal);
    _byId.removeWhere((_, v) => v.isTerminal);
    _publishTasks();
  }

  void _enqueueJob(TaskTier tier, _Job job) {
    if (tier == TaskTier.focus) {
      // 后到的那一张插到最前：用户又按了一次「下一张」，前面排队的那张
      // 已经没人要了。焦点档同时只跑一个，所以这里最多挤着两三张。
      _queue[tier]!.insert(0, job);
      focusTick.value++;
    } else {
      _queue[tier]!.add(job);
    }
    _pump();
  }

  /// 最高档：用户此刻正盯着的那一个文件。
  Future<T> focus<T>(Future<T> Function() body) => run(TaskTier.focus, body);

  Future<T> interactive<T>(Future<T> Function() body) =>
      run(TaskTier.interactive, body);

  Future<T> visible<T>(Future<T> Function() body) =>
      run(TaskTier.visible, body);

  Future<T> bulk<T>(Future<T> Function() body) => run(TaskTier.bulk, body);

  void _pump() {
    if (_suspended) return;
    _drain(TaskTier.focus);
    _drain(TaskTier.interactive);
    // 可见区永远先于预取：旧顺序先放预取，停稳后预取与可见区抢
    // CPU/PixelGate，用户看着的那屏反而最后出（2026-12-30 实机反馈）。
    _drain(TaskTier.visible);
    _drain(TaskTier.prefetch);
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
    final record = job.record;
    if (record != null) {
      record._markRunning();
      _publishTasks();
    }
    Future<Object?>.sync(job.body).then<void>((Object? v) {
      if (!job.done.isCompleted) job.done.complete(v);
      // body 正常返回：先落一个成功终态；若调用方随后用 projectResult 把它
      // 改判成失败（结果级失败，比如 exiftool 返回 ok:false），以那次为准。
      if (record != null && !record.isTerminal)
        record._finish(TaskState.ok, null);
    }, onError: (Object e, StackTrace s) {
      if (!job.done.isCompleted) job.done.completeError(e, s);
      // 超时单独成档：进程级等待超时和普通报错在面板上该说的不是一句话。
      record?._finish(
          e is TimeoutException ? TaskState.timeout : TaskState.failed, '$e');
    }).whenComplete(() {
      _running[tier] = _running[tier]! - 1;
      if (tier == TaskTier.focus) focusTick.value++;
      if (record != null) _publishTasks();
      _pump();
    });
  }
}

class _Job {
  _Job(this.tier, this.body, this.record);
  final TaskTier tier;
  final Future<Object?> Function() body;
  final TaskRecord? record;
  final Completer<Object?> done = Completer<Object?>();
}

/// 一条可观察任务的终态。只有确定状态，没有中间百分比。
enum TaskState {
  /// 已入队，还没轮到跑。
  queued,

  /// 正在跑。
  running,

  /// 上一次尝试超时，正在等待下一次重试（第 k/N 次）。
  retrying,

  /// 成功结束。
  ok,

  /// 失败结束，原因原文见 [TaskRecord.error]。
  failed,

  /// 等待/执行超时结束（不重试或重试用尽后的兜底档）。
  timeout,

  /// 被跳过：格式不支持、无改动等，不算失败。
  skipped,

  /// 批量父任务部分失败：既有成功子项，也有失败子项。
  partial,
}

/// 面板可直接读取的一条任务记录。
///
/// 字段对外只读；状态迁移由调度器与调用方通过内部方法推进。记录在任务
/// 结束后仍然留在列表里，供面板回看历史终态与失败原因。
///
/// 父子结构：批量任务 = 一条父记录 + N 条子项记录；单条写入 = 只有一个子项
/// 的任务，不另写一套。父任务状态由子项汇总，**父任务绝不允许在有失败子项
/// 时显示「成功」**。
class TaskRecord {
  TaskRecord._({
    required this.id,
    required this.seq,
    required this.label,
    required this.fileName,
    this.pathTail,
    required this.tier,
    required this.enqueuedAt,
    this.parentId,
    this.itemKey,
    this.maxAttempts = 1,
  });

  /// 单调自增序号：同毫秒入队时按它兜底排序，保证最旧先淘汰。
  final int seq;

  /// 调度器内自增，面板拿它做列表键。
  final String id;

  /// 这次操作是什么，如「写入：标题、拍摄时间」「撤销上次修改」。
  final String label;

  /// 目标文件名（不含目录）。
  final String fileName;

  /// 目标文件所在目录的路径尾段；取不到为 null。
  final String? pathTail;

  final TaskTier tier;

  final DateTime enqueuedAt;
  DateTime? startedAt;
  DateTime? finishedAt;

  TaskState state = TaskState.queued;

  /// 失败 / 超时的原因原文。成功终态为 null。
  String? error;

  /// 父任务记录 id；null 表示这是一条顶层任务（单条写入即顶层单子项）。
  String? parentId;

  /// 媒体项稳定身份（= `MediaItem.id`），面板按它归并同一文件的多次尝试。
  final String? itemKey;

  /// 当前是第几次尝试（从 1 起）。重试段面板据此显示「第 k/N 次」。
  int attempt = 1;

  /// 一共允许几次尝试（1 + 重试次数）。
  int maxAttempts;

  /// 被跳过的原因；仅 [TaskState.skipped] 时非空。
  String? skipReason;

  /// 子项记录。父任务汇总态从这里算；空列表表示这是一条叶子任务。
  final List<TaskRecord> children = <TaskRecord>[];
  TaskRecord? _parent;

  /// 子项计数（父任务用）。叶子任务这三个值恒为 0。
  int get okCount => children.where((c) => c.state == TaskState.ok).length;
  int get failedCount => children
      .where((c) =>
          c.state == TaskState.failed ||
          c.state == TaskState.timeout ||
          c.state == TaskState.partial)
      .length;
  int get skippedCount =>
      children.where((c) => c.state == TaskState.skipped).length;

  bool get isTerminal =>
      state == TaskState.ok ||
      state == TaskState.failed ||
      state == TaskState.timeout ||
      state == TaskState.skipped ||
      state == TaskState.partial;

  /// 还没出终态（排队 / 执行 / 重试中）。
  bool get inFlight =>
      state == TaskState.queued ||
      state == TaskState.running ||
      state == TaskState.retrying;

  /// 已耗时：已结束取终态时刻；还在跑取当前时刻；还没开始返回 null。
  Duration? elapsed([DateTime? now]) {
    final start = startedAt;
    if (start == null) return null;
    final end = finishedAt ?? now ?? DateTime.now();
    final d = end.difference(start);
    return d < Duration.zero ? Duration.zero : d;
  }

  void attachChild(TaskRecord child) {
    children.add(child);
    child._parent = this;
    recomputeFromChildren();
  }

  /// 父任务按子项汇总：有在飞的 → 进行中；全成 → 成功；有成败混杂 → 部分失败；
  /// 全败（跳过不计入成败）→ 失败。跳过子项不拖累成功态。
  void recomputeFromChildren() {
    if (children.isEmpty) return;
    if (children.any((c) => c.inFlight)) {
      if (!isTerminal) state = TaskState.running;
      return;
    }
    final failed = failedCount;
    if (failed == 0) {
      state = TaskState.ok;
    } else if (okCount > 0) {
      state = TaskState.partial;
    } else {
      state = TaskState.failed;
    }
    finishedAt ??= DateTime.now();
    _parent?.recomputeFromChildren();
  }

  void _markRunning() {
    if (state != TaskState.queued) return;
    state = TaskState.running;
    startedAt = DateTime.now();
  }

  /// 进入重试段：上一次尝试超时，文件仍被本层锁住，重新走一次写入。
  void markRetrying(
      {required int attempt, required int maxAttempts, String? reason}) {
    if (isTerminal) return;
    this.attempt = attempt;
    this.maxAttempts = maxAttempts;
    state = TaskState.retrying;
    error = reason;
  }

  void markSkipped(String reason) {
    state = TaskState.skipped;
    finishedAt = DateTime.now();
    skipReason = reason;
    error = reason;
    _parent?.recomputeFromChildren();
  }

  void _finish(TaskState s, String? err) {
    if (isTerminal) return;
    state = s;
    finishedAt = DateTime.now();
    error = err;
    _parent?.recomputeFromChildren();
  }

  /// 结果级投影：body 正常返回了，但返回值本身带失败（如 exiftool
  /// ok:false、快照还原失败）。失败原因必须是原文，不许归一化成空串。
  /// 调度器先落的「成功」终态在这里允许被改判成失败。
  void projectResult(bool ok, String? error) {
    if (ok) {
      if (!isTerminal) _finish(TaskState.ok, null);
      return;
    }
    final err = error == null || error.isEmpty ? '未知错误' : error;
    state = TaskState.failed;
    finishedAt ??= DateTime.now();
    this.error = err;
    _parent?.recomputeFromChildren();
  }
}

/// [TaskScheduler.runObserved] 的返回：记录供面板渲染，future 供调用方 await。
class ObservedTask<T> {
  ObservedTask._(this.record, this.future);
  final TaskRecord record;
  final Future<T> future;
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

  /// 滚动方向上的视口邻域：预热成品字节，交互期也允许跑。
  prefetch,

  /// 屏幕上正被看着的缩略图。
  visible,

  /// 看不见的重活，串行节流。
  bulk,
}
