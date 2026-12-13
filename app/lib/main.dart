import 'dart:async';

import 'package:flutter/gestures.dart' show kBackMouseButton;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import 'src/centers.dart';
import 'src/design/shimmer.dart';
import 'src/design/tokens.dart';
import 'src/library.dart';
import 'src/models.dart';
import 'src/imps/local_service.dart';
import 'src/perf.dart';
import 'src/perf/frames.dart';
import 'src/perf/tasks.dart';
import 'src/theme.dart';
import 'src/thumbs.dart';
import 'src/plat/dom.dart';
import 'src/plat/crash.dart';
import 'src/plat/shot.dart';
import 'src/plat/trace.dart';
import 'src/ui/common.dart';
import 'src/ui/gallery.dart';
import 'src/ui/inspector.dart';
import 'src/ui/batch_meta.dart';
import 'src/ui/preview.dart';
import 'src/ui/resizable_pane.dart';
import 'src/ui/scroll_memory.dart';
import 'src/ui/task_panel.dart';
import 'src/ui/thumb_pace.dart';

part 'src/app/shell.dart';
part 'src/app/sidebar.dart';
part 'src/app/toolbar.dart';
part 'src/app/filter_chips.dart';
part 'src/app/status_bar.dart';

/// 应用根组件每 2 秒被重建多少次。
var _rootBuilds = 0;

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // 崩溃/内存取证先装：后面任何一步炸了都要留下线索。
  installCrashHandlers();
  installMemoryWatch();
  // 任务调度器的两把闸：冷启动安静期（前 3 秒不出后台活、可见档只放 1 张）
  // 与内存压力档（RSS 超阈值就再降一档）。这两条不是"优化"，是止损——
  // 双击快捷方式启动后 4–8 秒内的闪退，事件日志落在 `nvwgf2umx.dll`
  // （NVIDIA 的 D3D11 用户态驱动），就是纹理上传过密把驱动送走。
  TaskScheduler.instance.rssProbe = currentRssBytes;
  TaskScheduler.instance.boot(calmFor: const Duration(seconds: 3));
  // 视频内核（media_kit → libmpv）必须在 runApp 之前起来：它会装载解码
  // 动态库、建 mpv 实例。放晚了第一段视频会白屏等它。
  MediaKit.ensureInitialized();
  // 图片缓存收口。
  //
  // 默认是「1000 张 / 100MB」——张数限额几乎永远先被字节限额顶掉，等于没
  // 上限。卡片缩略图是 640px 的位图（约 1.3MB），100MB 只够 70 多张，来回
  // 滚动就反复解；而预览里每张 2400px 的位图要 15MB 起，几张就把额度吃光，
  // 于是「缩略图→被挤掉→重解」和「预览→抢额度」互相踩。
  //
  // 128MB 那档在这台机器上把显存/驱动压死了：滚动 1–2 秒后进程以
  // 0xC0000005（flutter_windows.dll / nvwgf2umx.dll 里）退出。压到
  // 240 张 / 64MB 后同一段滚动连跑 4 次全部存活，所以额度以稳定性为准。
  PaintingBinding.instance.imageCache
    ..maximumSize = 240
    ..maximumSizeBytes = 64 * 1024 * 1024;
  perfInstall();
  // 帧时间采样：只有 MEDIARY_TRACE=1 才开，每 2 秒往 _trace.log 写一行
  // `FRAME ...`。滚动 / 开合预览这类"卡不卡"的判断不能靠体感，要有
  // p50/p99/max 和 jank 比例才谈得上"优化完了"。
  FrameSampler.start();
  if (kTracePointer) {
    traceReset();
    traceLog('BOOT pid-start');
    // 渲染异常也进日志。Release 里 build/layout 抛的错只会让画面停在上一帧，
    // 现象是「窗口不刷新、日志一片安静」——没有这一行，就分不清到底是
    // 「没安排帧」还是「每一帧都在抛」。
    final prevOnError = FlutterError.onError;
    FlutterError.onError = (details) {
      traceLog('ERR ${details.exceptionAsString()}');
      final st = details.stack;
      if (st != null) {
        for (final l in st.toString().split('\n').skip(1).take(3)) {
          traceLog('  ${l.trim()}');
        }
      }
      prevOnError?.call(details);
    };
    // 在最外层截指针数据包：确认到底是「引擎没送来」还是「框架/hitTest 丢了」。
    final prev = WidgetsBinding.instance.platformDispatcher.onPointerDataPacket;
    WidgetsBinding.instance.platformDispatcher.onPointerDataPacket = (packets) {
      traceLog('PKT bytes=${packets.data.length}');
      prev?.call(packets);
    };
    // 帧耗时：只记「慢帧」，用来分清是构建慢还是光栅慢。
    var lastLog = DateTime.fromMillisecondsSinceEpoch(0);
    SchedulerBinding.instance.addTimingsCallback((timings) {
      for (final t in timings) {
        final total = t.totalSpan.inMilliseconds;
        if (total < 400) continue;
        final now = DateTime.now();
        if (now.difference(lastLog).inMilliseconds < 1500) continue;
        lastLog = now;
        traceLog(
          'FRAME total=${total}ms build=${t.buildDuration.inMilliseconds}ms '
          'raster=${t.rasterDuration.inMilliseconds}ms',
        );
      }
    });
    // 心率：每 2 秒报一次「这段时间产出了多少帧」，用来区分「一直在出帧」
    // 与「根本不出帧」——两者都表现为卡，但修法完全相反。
    var frames = 0;
    var lastBeat = DateTime.now();
    SchedulerBinding.instance.addTimingsCallback((timings) {
      frames += timings.length;
      final now = DateTime.now();
      if (now.difference(lastBeat).inMilliseconds < 2000) return;
      traceLog(
        'FPS ${(frames * 1000 / now.difference(lastBeat).inMilliseconds).toStringAsFixed(1)}'
        ' root=$_rootBuilds notify=${Library.notifyTicks}'
        ' dec=${ThumbEngine.decodeStarts}'
        // 空闲时还在出帧，只有两种可能：Dart 侧有 Ticker/动画在要帧
        // （transientCallbackCount > 0），或者引擎自己按 vsync 空转
        // （transient=0 且没排帧）。这两个数就是判据。
        ' trans=${SchedulerBinding.instance.transientCallbackCount}'
        ' sched=${SchedulerBinding.instance.hasScheduledFrame ? 1 : 0}'
        ' shim=$shimmerLive',
      );
      frames = 0;
      _rootBuilds = 0;
      Library.notifyTicks = 0;
      lastBeat = now;
    });
    // 心跳：250ms 一次。若某一跳迟到很久，说明 UI 线程被同步任务堵住了。
    var last = DateTime.now();
    Timer.periodic(const Duration(milliseconds: 250), (_) {
      final now = DateTime.now();
      final gap = now.difference(last).inMilliseconds;
      last = now;
      if (gap > 600) traceLog('STALL ${gap}ms');
    });
  }
  runApp(const ShotServer(child: MediaryApp()));
}

/// 指针取证开关。跟随 [traceEnabled]：正式版默认关；需要复查时用
/// `set MEDIARY_TRACE=1` 启动即可拿回全套日志（含每帧 FPS 行）。
final bool kTracePointer = traceEnabled;

String _pt(PointerEvent e) =>
    '${e.position.dx.toStringAsFixed(0)},${e.position.dy.toStringAsFixed(0)}';

class MediaryApp extends StatefulWidget {
  const MediaryApp({super.key});
  @override
  State<MediaryApp> createState() => _MediaryAppState();
}

class _MediaryAppState extends State<MediaryApp> with WidgetsBindingObserver {
  late final ThumbEngine thumbs;
  late final Library lib;

  /// 取证用的手动焦点（`focus=on|off`）。正常路径上这里是 null。
  FocusHandle? _manualFocus;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    thumbs = ThumbEngine();
    lib = Library(thumbs);
    // A preview that disproves a file's classification must reach the counts.
    // Derived flips are data changes (grouping / centre / covers), so they go
    // through notifyDerived — plain notify no longer invalidates data caches.
    onDerivedChange = () => lib.notifyDerived();
    // 取证用文件命令通道：`page=collections` 之类由外部写文件驱动，
    // 避免为了截一张图去注入鼠标、抢前台。只在开 trace 时挂。
    if (traceEnabled) {
      DebugCmd.on = (line) {
        if (line.startsWith('page=')) {
          lib.setPage(line.substring(5));
        } else if (line.startsWith('focus=')) {
          // 手动起/停一个焦点：验证「焦点在时 visible/bulk 真的归零」。
          final v = line.substring(6).trim();
          _manualFocus?.end();
          _manualFocus = v == 'on' ? TaskScheduler.instance.beginFocus('manual') : null;
          traceLog('DBG focus manual=${_manualFocus != null} active=${TaskScheduler.instance.hasFocus}');
        } else if (line == 'pace=1') {
          // 一行读数：焦点、各档实际并发、构视图走到哪、缓存命中几次。
          traceLog('DBG pace focus=${TaskScheduler.instance.hasFocus ? 1 : 0} '
              'vis=${TaskScheduler.instance.limitOf(TaskTier.visible)} '
              'bulk=${TaskScheduler.instance.limitOf(TaskTier.bulk)} '
              'stage=${lib.viewStage} pct=${(lib.viewProgress * 100).round()} '
              'cache=${lib.viewCacheHits} loading=${lib.viewLoading ? 1 : 0} '
              'q="${lib.query}" total=${lib.filteredTotal}');
        } else if (line.startsWith('preempt=')) {
          // 起焦点 → 等 N ms → 收掉，前后各打一行 stage/pct。
          // 「焦点期构视图推进了多少」就是这两行之差。
          final ms = int.tryParse(line.substring(8).trim()) ?? 300;
          final h = TaskScheduler.instance.beginFocus('manual');
          traceLog('DBG preempt start ms=$ms stage=${lib.viewStage} pct=${(lib.viewProgress * 100).round()}');
          Timer(Duration(milliseconds: ms), () {
            h.end();
            traceLog('DBG preempt end ms=$ms stage=${lib.viewStage} pct=${(lib.viewProgress * 100).round()}');
          });
        } else if (line.startsWith('muterule=')) {
          final rest = line.substring(9).trim();
          final cut = rest.indexOf(':');
          if (cut > 0) {
            final scope = rest.substring(0, cut);
            final pat = rest.substring(cut + 1);
            lib.addMuteRule(pat, byName: scope == 'name');
            traceLog('DBG muterule scope=$scope pat=$pat muted=${lib.mutedTotal} inView=${lib.mutedInView}');
          }
        } else if (line.startsWith('mute=')) {
          // 沉底开关：取证要能证明「不关注目录的文件确实还在，只是排在末尾」。
          final m = line.substring(5).trim();
          if (m == 'inline' && lib.muteSink) lib.toggleMuteSink();
          if (m == 'sink' && !lib.muteSink) lib.toggleMuteSink();
          traceLog('DBG mute sink=${lib.muteSink} mutedTotal=${lib.mutedTotal} inView=${lib.mutedInView}');
        } else if (line.startsWith('step=')) {
          // 预览里连按 N 次「下一张」。
          Shell.debugStepPreview?.call(int.tryParse(line.substring(5).trim()) ?? 1);
        } else if (line == 'openvideo') {
          Shell.debugOpenFirstVideo?.call();
        } else if (line.startsWith('openfirst=')) {
          Shell.debugOpenFirstKind?.call(line.substring(10).trim());
        } else if (line == 'side=expand') {
          Shell.debugExpandSidebar?.call();
        } else if (line == 'side=collapse') {
          Shell.debugCollapseSidebar?.call();
        } else if (line == 'close') {
          Shell.debugClosePreview?.call();
        } else if (line == 'back') {
          // 页面回退：回归脚本要能验「点了侧栏、按了回退，回到原来那页」。
          final ok = lib.goBack();
          traceLog('DBG back cmd ok=$ok page=${lib.page} depth=${lib.navDepth}');
        } else if (line.startsWith('stat=')) {
          // 分段帧统计：测试用「先标记、只做滚动、再标记」把进页重建和
          // 持续交互分开量，避免一次性重建被算进滚动预算。
          FrameSampler.markSegment(line.substring(5).trim());
        } else if (line.startsWith('wheel=')) {
          // 滚轮跟手探针：框架内合成若干个滚轮 tick，逐个记延迟与位移。
          // 用来判「触底补批、卡片正在进内存的时候，滚轮还跟不跟手」。
          final n = int.tryParse(line.substring(6).trim()) ?? 40;
          traceLog('DBG wheel n=$n ready=${debugWheelPump != null}');
          debugWheelPump?.call(n);
        } else if (line.startsWith('wheelflick=')) {
          // 甩一下：同一帧里连发 N 格，量「本该走多少 / 实际走了多少」。
          final n = int.tryParse(line.substring(11).trim()) ?? 24;
          traceLog('DBG wheelflick n=$n ready=${debugWheelFlick != null}');
          debugWheelFlick?.call(n);
        } else if (line.startsWith('scrub=')) {
          // 连续多次拖拽滚动条：每段一次按下 + 若干次移动 + 松手，
          // 逐次记录跟手延迟。用来验「拖动永远排在后台任务前面」。
          final n = int.tryParse(line.substring(6).trim()) ?? 3;
          traceLog('DBG scrub n=$n ready=${debugScrubDrag != null}');
          debugScrubDrag?.call(n);
        } else if (line.startsWith('scroll=')) {
          final suffix = line.substring(7).trim();
          final dy = double.tryParse(suffix);
          if (dy != null) {
            debugScrollJump?.call(dy);
          } else if (suffix == 'bottom') {
            debugScrollJump?.call(-1); // 哨兵：scroll_memory 里转成 maxScrollExtent
          }
        } else if (line.startsWith('search=')) {
          lib.setQuery(line.substring(7));
        } else if (line.startsWith('select=')) {
          // 选中前 N 个：选择条是「有选中才出现」的组件，回归脚本要能
          // 不注入鼠标就把它调出来。
          final n = int.tryParse(line.substring(7).trim()) ?? 0;
          final list = lib.filteredForSelection().take(n).toList();
          if (list.isEmpty) {
            lib.clearSelection();
          } else {
            lib.selectAll(list);
          }
          traceLog('DBG select n=${list.length}');
        } else if (line.startsWith('density=')) {
          final d = int.tryParse(line.substring(8).trim());
          if (d != null) lib.setDensity(d);
        } else if (line.startsWith('colrows=')) {
          lib.setCollectionRows(line.substring(8).trim() == '1');
        } else if (line.startsWith('home=')) {
          // 首页三档：modules / grid / list。首页不靠鼠标注入验收。
          lib.setHomeView(line.substring(5).trim());
        } else if (line.startsWith('htype=')) {
          // 首页类型胶囊：all / image / video / audio / doc。
          lib.setHomeFilter(line.substring(6).trim());
        } else if (line.startsWith('view=')) {
          final v = line.substring(5).trim();
          for (final candidate in LibraryView.values) {
            if (candidate.name == v) lib.setView(candidate);
          }
        } else if (line.startsWith('tl=')) {
          // 时间轴的「点开年月选择器 / 切到单日」没法用鼠标注入复现，
          // 走一条只在这个调试通道里存在的命令。
          final v = line.substring(3).trim();
          if (v == 'open') {
            timelineCmd.value = 1;
          } else if (v == 'day') {
            timelineCmd.value = 2;
          }
          traceLog('DBG tl=$v');
        } else {
          traceLog('CMD unknown: $line');
        }
      };
    }
    traceSpan('lib.init', lib.init, thresholdMs: 30);
    // Desktop File Access Layer: if the local index service is running, attach
    // silently so the library is already populated without picking a folder.
    // Reads the cached index first, then the service keeps scanning in the
    // background and the library refreshes when it is done.
    Future<void>.delayed(const Duration(milliseconds: 120), () async {
      await traceAwait('connectLocal', lib.connectLocal());
      if (lib.localScanning) _watchLocalScan();
      // 应用先开、服务后开是常态（双击启动器时两个进程几乎同时起，服务还要
      // 先读缓存、挂端口）。以前只在启动那一刻探一次，探不到就永远停在空库，
      // 用户看到的是「库里一个文件都没有」——所以这里持续重试，连上就收工。
      if (!lib.localOnline) unawaited(_retryLocalUntilOnline());
    });
    // demo mode for quick evaluation: ?demo=1
    final href = Uri.base.toString();
    if (href.contains('demo=1')) {
      Future<void>.delayed(const Duration(milliseconds: 300), () => lib.loadDemo());
    }
    if (kTracePointer) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final v = WidgetsBinding.instance.platformDispatcher.views.first;
        traceLog(
          'VIEW phys=${v.physicalSize.width}x${v.physicalSize.height}'
          ' dpr=${v.devicePixelRatio}',
        );
      });
    }
  }

  /// 最小化/进后台时把解码停掉。
  ///
  /// 最小化会把窗口的 surface 拆掉，之后恢复时重建。如果这期间还有一堆
  /// 解码、纹理上传、图片缓存在飞，引擎那边就很容易在「旧 surface 已经没了、
  /// 新 surface 还没好」的窗口里踩空——这正是「最大化最小化时闪退」最像的
  /// 成因。停掉之后恢复时会自动接着干，用户看不到差别。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
        TaskScheduler.instance.suspend();
      case AppLifecycleState.resumed:
        TaskScheduler.instance.resume();
      case AppLifecycleState.inactive:
      case AppLifecycleState.detached:
        break;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// 服务晚于应用启动时，每两秒重探一次，直到连上为止。
  Future<void> _retryLocalUntilOnline() async {
    while (mounted && !lib.localOnline) {
      await Future<void>.delayed(const Duration(seconds: 2));
      if (!mounted || lib.localOnline) return;
      await lib.connectLocal();
      if (lib.localOnline) {
        if (lib.localScanning) _watchLocalScan();
        return;
      }
    }
  }

  /// Follow the service's background scan, then merge the new index once.
  Future<void> _watchLocalScan() async {
    while (mounted && lib.localScanning) {
      await Future<void>.delayed(const Duration(seconds: 3));
      final state = await LocalService.fetchScan();
      if (state == null) {
        // 服务中途没了（重启 / 崩溃 / 新进程还在读缓存）：这里必须把标记清掉。
        // 否则侧栏那颗「正在更新…」的小转圈会永远留着——它是无限循环的
        // `AnimationController.repeat()`，只要挂在树上，引擎就一直按刷新率
        // 出帧（165 Hz 屏上实测 165 fps、1.6 个核），看起来就是「点一下卡很久」。
        lib.localScanning = false;
        lib.notify();
        break;
      }
      lib.localScanning = state.scanning;
      lib.localNote = state.summary;
      lib.notify();
      if (!state.scanning) break;
    }
    if (mounted && lib.localOnline) await lib.refreshLocal();
  }

  @override
  Widget build(BuildContext context) {
    _rootBuilds++;
    return MaterialApp(
      title: 'Mediary',
      debugShowCheckedModeBanner: false,
      theme: mediaryTheme(),
      scrollBehavior: const AppScrollBehavior(),
      home: kTracePointer
          ? Listener(
              // translucent：只旁听，不抢子树的命中。
              behavior: HitTestBehavior.opaque,
              // 只留「按下」这一条：hover / 滚轮每条事件都记一次，等于给
              // 指针路径挂了个同步写盘的钩子，测出来的卡顿是仪器自己的。
              onPointerDown: (e) {
                final v = WidgetsBinding.instance.platformDispatcher.views.first;
                traceLog(
                  'DOWN kind=${e.kind} btn=${e.buttons} pos=${_pt(e)}'
                  ' phys=${v.physicalSize.width}x${v.physicalSize.height}'
                  ' dpr=${v.devicePixelRatio}',
                );
              },
              child: _shell(),
            )
          : _shell(),
    );
  }

  /// 全局旁听「用户正在动手」：按下和滚轮都算。后台批量任务据此让路。
  Widget _shell() => Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (_) => TaskScheduler.instance.noteInteraction(),
        onPointerSignal: (_) => TaskScheduler.instance.noteInteraction(),
        child: Shell(lib: lib, thumbs: thumbs),
      );
}

