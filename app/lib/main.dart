// MED-IARY CONTRACT
// 职责：装配 Flutter 桌面入口、全局止损、调度与外壳。
// 边界：构建层只装配与呈现；重活进调度器/isolate，监听与控制器随生命周期释放。
// 红线：不得移除冷启动安静期、imageCache 上限、RSS 探测或原生崩溃取证。
// 回归：flutter analyze --no-pub；test/run_all.ps1 与冷启动、滚动压测。
// END CONTRACT

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import 'src/centers.dart';
import 'src/design/palette.dart';
import 'src/design/theme_controller.dart';
import 'src/design/tokens.dart';
import 'src/library.dart';
import 'src/core/cloud/cloud_provider.dart';
import 'src/core/errors/mediary_error.dart';
import 'src/core/library/storage_source.dart';
import 'src/meta/edit.dart';
import 'src/models.dart';
import 'src/imps/local_service.dart';
import 'src/perf.dart';
import 'src/perf/frames.dart';
import 'src/perf/tasks.dart';
import 'src/perf/tex.dart';
import 'src/play_queue.dart';
import 'src/playback_engine.dart';
import 'src/theme.dart';
import 'src/thumbs.dart';
import 'src/video_guard.dart';
import 'src/plat/a11y_guard.dart';
import 'src/plat/dom.dart';
import 'src/plat/crash.dart';
import 'src/plat/files.dart';
import 'src/plat/shot.dart';
import 'src/plat/trace.dart';
import 'src/plat/tray.dart';
import 'src/ui/common.dart';
import 'src/ui/feature_preview.dart';
import 'src/ui/webdav_dialog.dart';
import 'src/ui/context_menu.dart';
import 'src/ui/file_panel.dart';
import 'src/ui/gallery.dart';
import 'src/ui/inspector.dart';
import 'src/ui/batch_meta.dart';
import 'src/ui/preview.dart';
import 'src/ui/preview_3d.dart';
import 'src/ui/resizable_pane.dart';
import 'src/ui/scroll_memory.dart';
import 'src/ui/selection_bar.dart';
import 'src/ui/task_panel.dart';
import 'src/ui/thumb_pace.dart';
import 'src/app/play_bar.dart';
import 'src/app/title_bar.dart';
import 'src/app_update.dart';

part 'src/app/shell.dart';
part 'src/app/sidebar.dart';
part 'src/app/toolbar.dart';
part 'src/app/filter_chips.dart';
part 'src/app/status_bar.dart';

/// 应用根组件每 2 秒被重建多少次。
var _rootBuilds = 0;

void main(List<String> args) {
  WidgetsFlutterBinding.ensureInitialized();
  // 主题必须在 runApp 之前落定：先读存档 + 系统明暗/高对比，首帧就是最终配色。
  // 放到首帧之后再切，用户会看到一次「深色闪一下变浅色」。
  final dispatcher = WidgetsBinding.instance.platformDispatcher;
  themeController.load(
    systemBrightness: dispatcher.platformBrightness,
    systemHighContrast: dispatcher.accessibilityFeatures.highContrast,
  );
  // 崩溃/内存取证先装：后面任何一步炸了都要留下线索。
  installCrashHandlers();
  installMemoryWatch();
  // 退出取证：Dart 侧的退出请求在 `_MediaryAppState.didRequestAppExit` 里记
  // （这个 Flutter 版本没有 `PlatformDispatcher.onExitRequested`，只有观察者
  // 那个钩子）。原生侧四条路径各写一行 `_exit.log`，两边对时间戳即可指认。
  // 任务调度器的两把闸：冷启动安静期（前 6 秒不出后台活、可见档只放 1 张）
  // 与内存压力档（RSS 超阈值就再降一档）。这两条不是"优化"，是止损——
  // 双击快捷方式启动后 4–8 秒内的闪退，事件日志落在 `nvwgf2umx.dll`
  // （NVIDIA 的 D3D11 用户态驱动），就是纹理上传过密把驱动送走。
  TaskScheduler.instance.rssProbe = currentRssBytes;
  // 启动安静期：前 8 秒只跑焦点/交互档，可见档和后台档全停。
  // family A（flutter_windows.dll memcpy src=FREE）高发在启动瞬间——
  // 缩略图+Impeller+媒体内核多路纹理同时灌进光栅线程时驱动顶不住。
  // 8 秒是"引擎稳定 + 首屏骨架画完 + 媒体内核不再乱抛纹理"的阈值。
  TaskScheduler.instance.boot(calmFor: const Duration(seconds: 8));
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
  //
  // 2026-12-16 再收一档到 160 张 / 32MB：S5（中心与视图切换）里仍然会出
  // 0–3 次 `flutter_windows.dll+0xF8BE3C`，同一族崩溃的落点一直是「同时
  // 驻留的纹理张数」——切换视图时一屏新卡 + 集合封面 + 首页模块会把额度
  // 顶满。32MB ≈ 24 张 640px 缩略图，够一屏用，不够两层页面同时铺满。
  // 2026-12-19 反向验证（S13 A/B）：16MB/96 张这一档在本机把「淘汰」变成了
  // 每帧都在发生的事——一张 640px 缩略图约 1.3MB，16MB 只够 12 张，而一屏
  // 就要 20+ 张。框架淘汰时会 dispose 掉 `ui.Image` 的原生像素，而这张图可能
  // 正好还在本帧的纹理上传队列里，于是 `Texture_InitializeFromImage` 读到
  // 已归还的页（MEM_FREE）→ 0xC0000005。放宽额度让淘汰退到「两层页面都铺满
  // 也只发生一次」的量级，先验证这条是不是主因。
  PaintingBinding.instance.imageCache
    ..maximumSize = 512
    ..maximumSizeBytes = 192 * 1024 * 1024;
  // 关于 `ImageCache` 淘汰：Flutter 的 ImageCache 只淘汰「非 live」条目，释放
  // 由框架自己负责，而且没有 `onEvict` 钩子可挂（试过，`ImageCache` 没有这个
  // setter）。我们**不去碰它**——在这里手动 dispose 反而会制造同一个
  // use-after-free。自持的位图（预览图 / PDF 页图）统一走
  // `disposeImageAfterFrame`，见 ui/common.dart。
  perfInstall();
  // 帧时间采样：只有 MEDIARY_TRACE=1 才开，每 2 秒往 _trace.log 写一行
  // `FRAME ...`。滚动 / 开合预览这类"卡不卡"的判断不能靠体感，要有
  // p50/p99/max 和 jank 比例才谈得上"优化完了"。
  FrameSampler.start();
  // 纹理上传取证：每 2 秒一行 `TEXUP ...`，回答「光栅那些毫秒是不是花在
  // 上传像素上」以及「同一张图有没有在被反复上传」。同样只在 trace 开着时启。
  TexTrace.start();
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
        ' sched=${SchedulerBinding.instance.hasScheduledFrame ? 1 : 0}',
      );
      frames = 0;
      _rootBuilds = 0;
      Library.notifyTicks = 0;
      lastBeat = now;
    });
    // 帧泵探针：每 2 秒把「调度层还愿不愿意出帧」摆出来。
    //
    // 压测里出现过「进程活着、命令照常执行、但整段 FRAMESEG n=0」。那种情况
    // 先要分清是 `framesEnabled=false`（lifecycle 被置成 hidden）还是引擎
    // 不再交付帧——两者的修法完全相反，没有这一行只能猜。
    Timer.periodic(const Duration(seconds: 2), (_) {
      final s = SchedulerBinding.instance;
      traceLog(
        'PROBE life=${s.lifecycleState} frames=${s.framesEnabled}'
        ' sched=${s.hasScheduledFrame ? 1 : 0}'
        ' trans=${s.transientCallbackCount}',
      );
    });
    // 心跳：250ms 一次。若某一跳迟到很久，说明 UI 线程被同步任务堵住了。
    var last = DateTime.now();
    Timer.periodic(const Duration(milliseconds: 250), (_) {
      final now = DateTime.now();
      final gap = now.difference(last).inMilliseconds;
      last = now;
      // 心跳本身就是「主 isolate 多久没跑完一个事件循环」的探针：复用它，
      // 不新增定时器，也不改变被测行为。
      //
      // 注意标称周期就是 250ms：迟到量要减掉它，否则每一次正常心跳都会被记成
      // 「250ms 没响应」。只有明显超过标称周期的才算真的被占住。
      if (gap > 300) {
        IsolateLedger.gap(gap, now.subtract(Duration(milliseconds: gap)), 250);
      }
      if (gap > 600)
        traceLog(
          'STALL ${gap}ms phase=${tracePhase.isEmpty ? '-' : tracePhase}',
        );
    });
  }
  // 首帧之前就按窗口给 grid 面估一个成品宽度：第一屏的缩略图在卡片完成
  // 布局之前就排队解码了，若那时还没有 grid 的值，整屏会按 480 生成一遍，
  // 白解一遍再被后面的真实宽度换掉。这里只做估算（宁可偏大，不能偏小），
  // 卡片真正布局之后会用它自己的实际宽度覆盖（见 `_MediaryAppState.initState`）。
  // 从系统「打开方式 / 双击文件」进来时，路径由原生 runner 作为入口参数递进来。
  // 有它就开机直接落到那个文件的预览（见 `_ShellState.openPath`），没有就是
  // 普通启动。浏览器端这条永远是 null。
  final startupFile = startupFileFromArgs(args);
  runApp(
    a11yGuardedRoot(
      ShotServer(
        child: FrameProbe(child: MediaryApp(initialFile: startupFile)),
      ),
    ),
  );
  // 音频内核预热：首帧之后再建（见 `prewarmAudioEngine` 的注释）。早于首帧会
  // 和首屏抢时间，晚到用户点开音频就等于没做——1.5 秒是「骨架已经铺上、用户
  // 还没开始操作」的那段窗口。
  WidgetsBinding.instance.addPostFrameCallback((_) {
    Timer(const Duration(milliseconds: 1500), prewarmAudioEngine);
    // 元数据引擎也在首帧后预热：exiftool 的常驻进程要 400ms 左右才完成
    // 初始化，等用户点进表格视图再起，那 400ms 就正好压在「第一行有没有
    // 值」上；提前起好后，读一行只剩十几毫秒。
    Timer(const Duration(milliseconds: 1200), () {
      unawaited(MetaEditController.instance.warmUp());
    });
  });
}

/// 用启动时的窗口尺寸估一个「主网格卡片会有多宽」。
///
/// 网格是 `rows/cols/square` 三种都按「可用宽度 ÷ 列数」定卡片宽；这里按
/// 桌面默认密度（约 4–6 列）保守取「窗口宽的 0.22」，扣掉侧栏之后略偏大，
/// 保证首屏解码宽度不低于显示宽度。夹在引擎的 [160,480] 区间。拿不到窗口
/// （无 view）时才退回引擎默认 480。
void _estimateGridTarget(ThumbEngine thumbs) {
  final views = WidgetsBinding.instance.platformDispatcher.views;
  if (views.isEmpty) return;
  final view = views.first;
  final dpr = view.devicePixelRatio;
  final windowW = view.physicalSize.width / dpr;
  if (!dpr.isFinite || dpr <= 0 || !windowW.isFinite || windowW < 200) return;
  thumbs.noteCardWidth(
    (windowW * 0.22).clamp(96.0, 480.0),
    dpr.toDouble(),
    surface: ThumbEngine.thumbSurfaceGrid,
  );
}

/// 指针取证开关。跟随 [traceEnabled]：正式版默认关；需要复查时用
/// `set MEDIARY_TRACE=1` 启动即可拿回全套日志（含每帧 FPS 行）。
final bool kTracePointer = traceEnabled;

String _pt(PointerEvent e) =>
    '${e.position.dx.toStringAsFixed(0)},${e.position.dy.toStringAsFixed(0)}';

/// 界面比例整树缩放：逻辑尺寸除以倍率排版、再放大绘制，边界顺窗口。
///
/// 为什么要 Align 松一层约束：builder 处是窗口的紧约束，直接
/// Transform+SizedBox(宽/倍率) 时 SizedBox 的宽被紧约束盖掉，内容按
/// 未缩放宽排版再放大，右/下直接怼出窗口（140%/175% 实测）。
/// Align 把约束松开，SizedBox 才真按缩小后的逻辑尺寸排版重排。
class UiScale extends StatelessWidget {
  const UiScale({
    super.key,
    required this.scale,
    this.debugTextScale,
    required this.child,
  });
  final double scale;
  final double? debugTextScale;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    var data = mq;
    if (debugTextScale != null) {
      data = data.copyWith(textScaler: TextScaler.linear(debugTextScale!));
    }
    if (scale == 1.0) return MediaQuery(data: data, child: child);
    data = data.copyWith(
      size: mq.size / scale,
      devicePixelRatio: mq.devicePixelRatio * scale,
      padding: mq.padding / scale,
      viewPadding: mq.viewPadding / scale,
      viewInsets: mq.viewInsets / scale,
      systemGestureInsets: mq.systemGestureInsets / scale,
    );
    return MediaQuery(
      data: data,
      child: Transform.scale(
        scale: scale,
        alignment: Alignment.topLeft,
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: mq.size.width / scale,
            height: mq.size.height / scale,
            child: child,
          ),
        ),
      ),
    );
  }
}

class MediaryApp extends StatefulWidget {
  const MediaryApp({super.key, this.initialFile});

  /// 启动参数里要打开的文件（绝对路径）。为空表示普通启动。
  final String? initialFile;

  @override
  State<MediaryApp> createState() => _MediaryAppState();
}

class _MediaryAppState extends State<MediaryApp> with WidgetsBindingObserver {
  late final ThumbEngine thumbs;
  late final Library lib;

  /// 退出取证：这个 Flutter 版本没有 `didRequestAppExit` / `AppExitResponse`
  /// （编译直接报未定义），Dart 侧只能靠已有的 `LIFE <state>` 行——`detached`
  /// 是引擎销毁前最后一拍。能让进程消失的原生路径各自写 `_exit.log`，
  /// 两边对时间戳即可指认谁先动手。

  /// 取证用的手动焦点（`focus=on|off`）。正常路径上这里是 null。
  FocusHandle? _manualFocus;

  /// 取证用的字号放大（`textscale=2`）：只用于验收「200% 字号不破版」。
  /// 默认 null = 跟随系统，不改变用户看到的东西。
  double? _debugTextScale;

  /// 界面比例包裹缓存（见 builder）：键 = 比例+窗口几何，值 = 上次包裹。
  Object? _scaleCacheKey;
  Widget? _scaleCacheChild;

  /// 主题控制器每次落值后重建整棵树。
  ///
  /// 不用换 key 的办法（那会重建 State，滚动位置和展开状态全丢）：这里 rebuild
  /// 会让 MaterialApp → Shell → 各页逐层拿到新的 build 结果，State 原地保留。
  void _onThemeChanged() {
    if (mounted) setState(() {});
  }

  void _syncThemeFromSystem() {
    final d = WidgetsBinding.instance.platformDispatcher;
    themeController.syncSystem(
      systemBrightness: d.platformBrightness,
      systemHighContrast: d.accessibilityFeatures.highContrast,
    );
  }

  /// 系统明暗（Win11 的「应用模式」）变了：跟随系统时立刻换。
  @override
  void didChangePlatformBrightness() => _syncThemeFromSystem();

  /// 系统「高对比度」开关变了：跟随系统时优先用高对比档。
  @override
  void didChangeAccessibilityFeatures() => _syncThemeFromSystem();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    themeController.addListener(_onThemeChanged);
    // 启动到首帧之间系统状态也可能改过，这里再对齐一次（不改变用户的选择）。
    _syncThemeFromSystem();
    thumbs = ThumbEngine();
    lib = Library(thumbs);
    // 首屏缩略图在卡片布局之前就要排队解码：先用窗口尺寸给 grid 面估一个
    // 成品宽度，别让第一屏按 480 白解一遍。
    _estimateGridTarget(thumbs);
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
        } else if (line.startsWith('theme=')) {
          // 换主题：system / dark / light / dark-hc / light-hc。
          // 截图工具靠这条一次跑完四套配色，不必点设置页。
          final v = line.substring(6).trim();
          for (final c in ThemeChoice.values) {
            if (c.id == v) themeController.set(c);
          }
          traceLog(
            'DBG theme=${themeController.choice.id} '
            'palette=${themeController.palette.name}',
          );
        } else if (line.startsWith('textscale=')) {
          // 字号验收：把全局 textScaler 钉到指定倍率（1 = 正常，2 = 200%）。
          final v = double.tryParse(line.substring(10).trim());
          setState(() => _debugTextScale = v == null || v <= 0 ? null : v);
          traceLog('DBG textscale=${_debugTextScale ?? 1}');
        } else if (line == 'demo=1') {
          // 取图用：载入示例库并直接切到「示例库」这页。截图要对着同一批素材，
          // 不受本机索引内容与修改时间排序影响。
          unawaited(
            lib.loadDemo().then((_) {
              // 注意是 sources 不是存储源清单：这里要的正是示例库那个来源。
              for (final s in lib.sources) {
                if (s.isDemo) {
                  final p = 'source:${s.id}';
                  lib.setPage(p);
                  // 取图脚本靠这行拿到示例库的页面 id，直接切过去。
                  traceLog('DBG demo page=$p');
                  break;
                }
              }
            }),
          );
          traceLog('DBG demo requested');
        } else if (line.startsWith('focus=')) {
          // 手动起/停一个焦点：验证「焦点在时 visible/bulk 真的归零」。
          final v = line.substring(6).trim();
          _manualFocus?.end();
          _manualFocus = v == 'on'
              ? TaskScheduler.instance.beginFocus('manual')
              : null;
          traceLog(
            'DBG focus manual=${_manualFocus != null} active=${TaskScheduler.instance.hasFocus}',
          );
        } else if (line == 'pace=1') {
          // 一行读数：焦点、各档实际并发、构视图走到哪、缓存命中几次。
          traceLog(
            'DBG pace focus=${TaskScheduler.instance.hasFocus ? 1 : 0} '
            'vis=${TaskScheduler.instance.limitOf(TaskTier.visible)} '
            'bulk=${TaskScheduler.instance.limitOf(TaskTier.bulk)} '
            'stage=${lib.viewStage} pct=${(lib.viewProgress * 100).round()} '
            'cache=${lib.viewCacheHits} loading=${lib.viewLoading ? 1 : 0} '
            'q="${lib.query}" total=${lib.filteredTotal}',
          );
        } else if (line.startsWith('preempt=')) {
          // 起焦点 → 等 N ms → 收掉，前后各打一行 stage/pct。
          // 「焦点期构视图推进了多少」就是这两行之差。
          final ms = int.tryParse(line.substring(8).trim()) ?? 300;
          final h = TaskScheduler.instance.beginFocus('manual');
          traceLog(
            'DBG preempt start ms=$ms stage=${lib.viewStage} pct=${(lib.viewProgress * 100).round()}',
          );
          Timer(Duration(milliseconds: ms), () {
            h.end();
            traceLog(
              'DBG preempt end ms=$ms stage=${lib.viewStage} pct=${(lib.viewProgress * 100).round()}',
            );
          });
        } else if (line.startsWith('muterule=')) {
          final rest = line.substring(9).trim();
          final cut = rest.indexOf(':');
          if (cut > 0) {
            final scope = rest.substring(0, cut);
            final pat = rest.substring(cut + 1);
            lib.addMuteRule(pat, byName: scope == 'name');
            traceLog(
              'DBG muterule scope=$scope pat=$pat muted=${lib.mutedTotal} inView=${lib.mutedInView}',
            );
          }
        } else if (line.startsWith('mute=')) {
          // 沉底开关：取证要能证明「不关注目录的文件确实还在，只是排在末尾」。
          final m = line.substring(5).trim();
          if (m == 'inline' && lib.muteSink) lib.toggleMuteSink();
          if (m == 'sink' && !lib.muteSink) lib.toggleMuteSink();
          traceLog(
            'DBG mute sink=${lib.muteSink} mutedTotal=${lib.mutedTotal} inView=${lib.mutedInView}',
          );
        } else if (line.startsWith('step=')) {
          // 预览里连按 N 次「下一张」。
          Shell.debugStepPreview?.call(
            int.tryParse(line.substring(5).trim()) ?? 1,
          );
        } else if (line == 'openvideo') {
          Shell.debugOpenFirstVideo?.call();
        } else if (line.startsWith('openfirst=')) {
          Shell.debugOpenFirstKind?.call(line.substring(10).trim());
        } else if (line.startsWith('opennamed=')) {
          Shell.debugOpenNamed?.call(line.substring(10).trim());
        } else if (line == 'side=expand') {
          Shell.debugExpandSidebar?.call();
        } else if (line == 'side=collapse') {
          Shell.debugCollapseSidebar?.call();
        } else if (line.startsWith('inspector=')) {
          // 信息面板开关：开合是跨会话偏好，截一张带面板的图没法靠注入鼠标。
          final v = line.substring(10).trim();
          Shell.debugSetInspector?.call(v != 'closed');
          traceLog(
            'DBG inspector cmd=$v ready=${Shell.debugSetInspector != null}',
          );
        } else if (line.startsWith('inspectorw=')) {
          // 信息面板宽度：取 264 / 560 两档的截图时用。
          final w = double.tryParse(line.substring(11).trim());
          if (w != null) Shell.debugSetInspectorWidth?.call(w);
          traceLog(
            'DBG inspectorw cmd=$w ready=${Shell.debugSetInspectorWidth != null}',
          );
        } else if (line.startsWith('railw=')) {
          // 灯箱右栏宽度：取 220 / 268 两档的截图时用。
          final w = double.tryParse(line.substring(6).trim());
          if (w != null) PreviewOverlay.debugSetRailWidth?.call(w);
          traceLog(
            'DBG railw cmd=$w ready=${PreviewOverlay.debugSetRailWidth != null}',
          );
        } else if (line == 'info=panel') {
          // 面板顶部「信息」那颗按钮：滚到元数据区并聚焦第一个可写字段。
          // 按钮坐标会随窗口/DPI 漂移，这里调的是同一个处理函数。
          final hook = FileInfoPanel.debugInfo;
          hook?.call();
          traceLog('DBG info ready=${hook != null}');
        } else if (line == 'close') {
          Shell.debugClosePreview?.call();
        } else if (line == 'back') {
          // 页面回退：回归脚本要能验「点了侧栏、按了回退，回到原来那页」。
          final ok = lib.goBack();
          traceLog(
            'DBG back cmd ok=$ok page=${lib.page} depth=${lib.navDepth}',
          );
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
        } else if (line.startsWith('searchtext=')) {
          // 回归通道：把文字写进搜索框本体（placeholder / 中文 / 中英混排），
          // 用来量墨迹中心与壳的几何中线差多少。
          Shell.debugSetSearchText?.call(line.substring(11));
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
        } else if (line.startsWith('ptab=')) {
          // 灯箱页签（预览 / 信息）：位置随窗口宽度浮动，注入鼠标点不准。
          final v = line.substring(5).trim();
          traceLog('DBG ptab=$v ready=${PreviewOverlay.debugTab != null}');
          PreviewOverlay.debugTab?.call(v);
        } else if (line.startsWith('p3d=')) {
          // 3D 预览：拖动/缩放/复位都是鼠标动作，坐标同样会随 DPI 漂移。
          // 这条通道直接改相机并让舞台出一帧，用来量帧时间与拍图。
          ModelStage.debug?.call(line.substring(4).trim());
        } else if (line.startsWith('tedit=')) {
          // 表格视图的「双击进编辑」是鼠标事件，注入双击的坐标会随 DPI、
          // 侧栏宽度漂移（PostMessage 已经证明不可靠）。这条通道直接把
          // 第一个可改的单元格切进编辑态，只用来取证，不改产品行为。
          TableView.debugBeginEdit?.call(line.substring(6).trim());
        } else if (line.startsWith('tsort=')) {
          // 表格视图：按列排序一次（等价于点一下表头）。
          TableView.debugSort?.call(line.substring(6).trim());
        } else if (line.startsWith('thscroll=')) {
          // 表格视图：把右侧元数据列横滚到指定位移（负数 = 最右），
          // 用来证明窄窗口下能一路滚到最后一列。
          final px = double.tryParse(line.substring(9).trim()) ?? -1;
          TableView.debugHScroll?.call(px);
        } else if (line.startsWith('tcommit=')) {
          // 表格视图：把正在编辑的单元格改成这段文字并提交（= 打字 + 回车）。
          TableView.debugCommitEdit?.call(line.substring(8));
        } else if (line.startsWith('tcell=')) {
          // 表格视图：按 `行0,列0,行1,列1` 框选一个矩形。拖拽是鼠标手势，
          // 坐标随窗口漂移；截图要证明的是「选区与批量栏长什么样」。
          TableView.debugSelectCell?.call(line.substring(6).trim());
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
      Future<void>.delayed(
        const Duration(milliseconds: 300),
        () => lib.loadDemo(),
      );
    }
    // 托盘常驻：关窗只是收进托盘，真正退出走托盘菜单。菜单里的「暂停索引」
    // 直接打服务端的暂停开关——索引是服务进程的活，界面只是个遥控器。
    if (TrayBridge.supported) {
      TrayBridge.attach();
      TrayBridge.onPauseChanged = (paused) async {
        final ok = await LocalService.setPaused(paused);
        if (!ok) return;
        lib.localPaused = paused;
        lib.localScanning = paused ? false : lib.localScanning;
        lib.toast(paused ? '索引已暂停' : '索引已恢复');
        lib.notify();
      };
      unawaited(TrayBridge.setPaused(false));
    }
    // 盘符在线状态的低频轮询：拔盘 / 插盘 / 远程盘断连都不是需要毫秒级响应
    // 的事，12 秒一次足够，而且不会把一个安静的界面变成一直在做 IO 的界面。
    Timer.periodic(const Duration(seconds: 12), (_) {
      if (!mounted) return;
      unawaited(lib.refreshDriveStates());
    });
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
    traceLog('LIFE $state');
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
    themeController.removeListener(_onThemeChanged);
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
      lib.localScanning =
          !state.isTerminal || state.queuedDrives.isNotEmpty;
      lib.localNote = lib.stableScanNote(state);
      lib.notify();
      if (state.isTerminal && state.queuedDrives.isEmpty) break;
    }
    if (mounted && lib.localOnline) await lib.refreshLocal();
  }

  @override
  Widget build(BuildContext context) {
    _rootBuilds++;
    return MaterialApp(
      title: 'Mediary',
      debugShowCheckedModeBanner: false,
      // 中文界面：框架控件（日历星期/月份等）跟中文走。
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: mediaryTheme(),
      // 换主题要「立刻」：Material 默认给主题切换做 200ms 插值，而我们的
      // Pal.* 是全局直读，自定义控件会瞬间换色、Material 控件却在中间态，
      // 一帧里出现两套颜色。这里把插值关掉，整屏同一帧换完。
      themeAnimationDuration: Duration.zero,
      // 界面比例在一处统一缩放（DisplayScale.ui，设置「展示」里选）：
      // 逻辑尺寸除以倍率、dpr 乘倍率，整棵树（含弹窗菜单）同倍率，
      // 不逐控件乘。系统显示缩放（DPI）仍由系统决定，这里只叠用户档位。
      // 验收字号放大也并到这一处（默认 null，不改变任何东西）。
      builder: (context, child) => ListenableBuilder(
        listenable: lib,
        builder: (context, _) {
          final mq = MediaQuery.of(context);
          final scale = lib.uiScale;
          // lib 任何 notify 都进这里（扫描/播放/悬浮提示都 notify）；
          // 比例与窗口几何没变就原样返回上次那棵包裹，不重建
          // MediaQuery/Transform——整树包裹反复换新会让命中测试与
          // 悬浮区域每帧重算，跨屏拖动时与标题栏挪位叠成抖动。
          final cacheKey = (
            scale,
            mq.size,
            mq.devicePixelRatio,
            _debugTextScale,
            mq.padding,
            mq.viewInsets,
            identityHashCode(child),
          );
          if (_scaleCacheKey == cacheKey && _scaleCacheChild != null) {
            return _scaleCacheChild!;
          }
          _scaleCacheKey = cacheKey;
          return _scaleCacheChild = UiScale(
            scale: scale,
            debugTextScale: _debugTextScale,
            child: child!,
          );
        },
      ),
      scrollBehavior: const AppScrollBehavior(),
      home: kTracePointer
          ? Listener(
              // translucent：只旁听，不抢子树的命中。
              behavior: HitTestBehavior.opaque,
              // 只留「按下」这一条：hover / 滚轮每条事件都记一次，等于给
              // 指针路径挂了个同步写盘的钩子，测出来的卡顿是仪器自己的。
              onPointerDown: (e) {
                final v =
                    WidgetsBinding.instance.platformDispatcher.views.first;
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
    child: WindowResizeFrame(
        child: Shell(lib: lib, thumbs: thumbs, initialFile: widget.initialFile)),
  );
}
