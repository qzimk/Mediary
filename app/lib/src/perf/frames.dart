// MED-IARY CONTRACT
// 职责：维护 frames.dart 已声明的公开接口及其现有单一职责。
// 边界：只修改本文件职责内逻辑；跨文件行为变化须同步调用方、实现与测试。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

import 'dart:async';
import 'dart:ui' show FramePhase;

import 'package:flutter/painting.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../plat/trace.dart';

/// 帧时间采样器：只在 `MEDIARY_TRACE=1` 启动时开启，用来把「卡不卡」从
/// 体感变成可复算的数字。
///
/// 为什么需要它：滚动 / 开合预览这类交互的卡顿，肉眼只能分出「卡」和
/// 「不卡」，说不清是每帧都超预算（持续掉帧）还是偶发一帧 200ms（卡一下）。
/// 两者要改的地方完全不同，所以这里每 2 秒把 Buffer 里的帧压成一行
/// `FRAME ...` 写进 `_trace.log`：
///
/// * `p50 / p90 / p99 / max` —— 总帧耗时（build + raster），16.7ms 是 60Hz 预算；
/// * `build` / `raster` 的最大值 —— 分清是 Dart 侧重建贵还是 GPU 侧栅格贵；
/// * `jank` —— 超出 16.7ms 的帧数，直接看比例。
///
/// 采样本身不产生任何额外工作：`addTimingsCallback` 是引擎已有的回调，
/// 关闭时（正式版默认）连回调都不注册。
/// 缩略图管线「挂起条数」：排队 + 解码/分析中（只在 trace 开启时计数）。
///
/// 用途：UI 心跳迟到时把它一起打出来，区分「停顿时有一堆缩略图活挂在
/// isolate 上」与「空白停手」。
class ThumbGauge {
  ThumbGauge._();

  static int pending = 0;

  static void add(int delta) {
    if (!traceEnabled) return;
    pending += delta;
    if (pending < 0) pending = 0;
  }
}

class FrameSampler {
  FrameSampler._();

  static bool _on = false;
  static final List<int> _total = <int>[];
  static final List<int> _build = <int>[];
  static final List<int> _raster = <int>[];
  static final List<int> _wait = <int>[];
  /// 建树结束 → 光栅开始之间的空档（微秒）。见 `_flush` 里的 FRAMEGAP。
  static final List<int> _gap = <int>[];
  /// 空档为负的条数：`buildFinish` 与 `rasterStart` 若不在同一时钟，
  /// 这个数字会明显大于 0，那时 gap 只能当噪声看。
  static int _gapNeg = 0;
  static final List<String> _phase = <String>[];

  /// 每次 flush 最多留这么多帧，防止某一秒真的雪崩时列表无限长。
  static const int _cap = 4096;

  static void start() {
    if (_on || !traceEnabled) return;
    _on = true;
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
    // 帧内 Dart 侧耗时的拆分（`DFRAME`）。
    //
    // 起因：S3 出现 `SLOWFRAME build=525ms` 配 `BLDFRAME total=0`、
    // `lLay=18.8 lPaint=1.8`——组件建树、布局、绘制三本账全是空的，但时间不会
    // 凭空消失。没有这一行，只能猜「引擎侧 / GC / 未打点的同步块」。
    //
    // 分段：`t` = 建帧第一跳到「布局绘制做完」（transient 回调 + 建树 + 布局 +
    // 绘制），`b` = 之后到帧末回调跑完（帧末回调里的同步活），`p` = 两者之和。
    // 判读：`p` 接近 `build`，说明时间在 Dart 侧看得见的阶段里（GC 或没打点的
    // 同步块）；`p` 远小于 `build`、甚至一行都不出现，说明时间在引擎自己的收尾
    // （场景提交 / 纹理释放），产品代码里再优化也动不到。
    var frameA = DateTime.now();
    void tick(Duration _) {
      frameA = DateTime.now();
      SchedulerBinding.instance.scheduleFrameCallback(tick);
    }

    SchedulerBinding.instance.scheduleFrameCallback(tick);
    // 时间轴刻度：每开建一帧记一笔。没有它，一段空档只能说"多少毫秒没帧"，
    // 看不出空档两端是什么。
    SchedulerBinding.instance.addPersistentFrameCallback((_) {
      final b = DateTime.now();
      SchedulerBinding.instance.addPostFrameCallback((_) {
        final c = DateTime.now();
        final p = c.difference(frameA).inMilliseconds;
        if (p >= 60) {
          traceLog('DFRAME t=${b.difference(frameA).inMilliseconds}'
              ' b=${c.difference(b).inMilliseconds} p=$p');
        }
        IsolateLedger.frame(SchedulerBinding.instance.hasScheduledFrame,
            SchedulerBinding.instance.transientCallbackCount);
        FramePhaseProbe.harvest();
      });
    });
    Timer.periodic(const Duration(seconds: 2), (_) => _flush());
    // UI 心跳：100ms 一跳，迟到 ≥200ms 记一行，并带上当时挂起的缩略图条数。
    //
    // 判读：同一时刻三个 thumb span 都很短、心跳却迟到 → 停顿时没有我们的
    // 同步代码在跑（GC / 运行时）；某个 span 独占这几百毫秒 → 就是那一段。
    // 只在 trace 开启时创建，正式版不新增定时器。
    var hbLast = DateTime.now();
    Timer.periodic(const Duration(milliseconds: 100), (_) {
      final now = DateTime.now();
      final late = now.difference(hbLast).inMilliseconds - 100;
      hbLast = now;
      if (late >= 200) {
        traceLog('UISTALL late=${late}ms thumbs=${ThumbGauge.pending}'
            ' phase=${tracePhase.isEmpty ? '-' : tracePhase}');
      }
    });
  }

  static void _onTimings(List<FrameTiming> timings) {
    for (final t in timings) {
      if (_total.length >= _cap) break;
      _total.add(t.totalSpan.inMicroseconds);
      _build.add(t.buildDuration.inMicroseconds);
      _raster.add(t.rasterDuration.inMicroseconds);
      // `wait` = 拿到 vsync 之后到真正开始 build 之间的等待。单帧总时长很大
      // 而 build / raster 都很小时，时间全在这儿：UI 线程在帧外被别的同步活儿
      // （或上一次 GC）占着，跟组件建得慢不是一回事。
      final wait = t.timestampInMicroseconds(FramePhase.buildStart) -
          t.timestampInMicroseconds(FramePhase.vsyncStart);
      _wait.add(wait);
      // `gap` = 建树交付之后到光栅真正开始之间的空档。
      //
      // `wait` 回答的是「UI 线程在帧外被占着」，`gap` 回答的是另一件事：
      // Dart 侧已经把这一帧交出去了，光栅线程却还没轮到它——要么在等上一帧
      // 的光栅让出，要么在等合成器/驱动。两者都很小、`total` 却很大的帧，
      // 才轮到怀疑引擎自身。这一段以前完全没量过，S3/S7 里每帧那 15–20ms
      // 「既不在 build 也不在 raster」的黑账就是它。
      final gap = t.timestampInMicroseconds(FramePhase.rasterStart) -
          t.timestampInMicroseconds(FramePhase.buildFinish);
      _gap.add(gap);
      if (gap < 0) _gapNeg++;
      // 帧慢的时候顺手记下当时挂在 `tracePhase` 上的阶段名：翻页、缩略图、
      // 分片统计各自造成的慢帧，修法完全不同，先分开再动手。
      _phase.add(tracePhase);
      if (_segTotal.length < _cap) {
        _segTotal.add(t.totalSpan.inMicroseconds);
        _segBuild.add(t.buildDuration.inMicroseconds);
        _segRaster.add(t.rasterDuration.inMicroseconds);
      }
      final rasterMs = t.rasterDuration.inMicroseconds / 1000;
      // 帧外占用的直读证据。
      //
      // `wait` 大有两种完全相反的成因：
      // * 上一帧的光栅还没交付（纹理上传 / 大图绘制），引擎不给下一帧开建；
      // * UI isolate 在帧之间被同步活儿占着（解码回调、微任务链、微任务里的
      //   编码/统计）。
      // 前者 `prevRaster` 会跟着大，后者很小。`marks` 把本桶里刚结束的命名
      // 同步块列出来（见 `IsolateLedger`），后者能直接点出名字。
      if (wait >= 40000) {
        // 大空档：把「最近 420ms 里都发生了什么」整条时间轴打出来。
        // 有名字的块加起来远小于这段空档，就是运行时/未打点链路占的。
        traceLog('WAITTL w=${(wait / 1000).toStringAsFixed(1)}'
            ' build=${(t.buildDuration.inMicroseconds / 1000).toStringAsFixed(1)}'
            ' raster=${rasterMs.toStringAsFixed(1)}'
            ' prevRaster=${_lastRasterMs.toStringAsFixed(1)}'
            ' phase=${tracePhase.isEmpty ? '-' : tracePhase}'
            ' tl=[${IsolateLedger.timeline(DateTime.now()).join(' ')}]');
      } else if (wait >= 20000) {
        traceLog('WAITFRAME w=${(wait / 1000).toStringAsFixed(1)}'
            ' build=${(t.buildDuration.inMicroseconds / 1000).toStringAsFixed(1)}'
            ' raster=${rasterMs.toStringAsFixed(1)}'
            ' prevRaster=${_lastRasterMs.toStringAsFixed(1)}'
            ' phase=${tracePhase.isEmpty ? '-' : tracePhase}'
            ' marks=[${IsolateLedger.recent(DateTime.now()).join(' ')}]');
      }
      // 光栅超过 30ms 就单独记一行：帧的 `wait` 变大，往往是**上一帧**的
      // 光栅还没交付（纹理上传 / 大图绘制），而不是这一帧 build 慢。没有
      // 这一行，`wait=110 build=0.8` 会被误读成「Dart 侧有同步阻塞」。
      if (rasterMs > 30) {
        traceLog('RASTER ms=${rasterMs.toStringAsFixed(1)}'
            ' build=${(t.buildDuration.inMicroseconds / 1000).toStringAsFixed(1)}');
      }
      // 单帧超过 100ms 时单独拆开：`wait` = 拿到 vsync 之后到真正开始 build
      // 之间的等待。这段大，说明 UI isolate 在帧外被别的同步活儿占着（不是
      // 组件建得慢）；`build` 大才是建树的锅。
      if (t.totalSpan.inMicroseconds > 100000) {
        traceLog('SLOWFRAME wait=${(wait / 1000).toStringAsFixed(1)}'
            ' build=${(t.buildDuration.inMicroseconds / 1000).toStringAsFixed(1)}'
            ' raster=${rasterMs.toStringAsFixed(1)}'
            ' prevRaster=${_lastRasterMs.toStringAsFixed(1)}'
            ' ${FramePhaseProbe.reading}');
      }
      // 30–100ms 这一档以前是盲区：`SLOWFRAME` 只认 >100ms，`WAITFRAME`
      // 只认 `wait ≥ 20ms`，于是「总时长 41ms、build 36ms」这种帧一条日志都
      // 不留——S2 滚到底的持续段恰好卡在这一档，事后没法判责。
      // 这一行只补观测，不参与任何判定：把一帧拆成 wait（帧外占着）/
      // build（建树+布局+绘制）/ gap（交出去等光栅）/ raster（光栅线程），
      // 再带上布局、绘制读数与帧外同步块的名字。
      if (t.totalSpan.inMicroseconds >= 30000 &&
          t.totalSpan.inMicroseconds <= 100000) {
        traceLog('MIDFRAME'
            ' total=${(t.totalSpan.inMicroseconds / 1000).toStringAsFixed(1)}'
            ' wait=${(wait / 1000).toStringAsFixed(1)}'
            ' build=${(t.buildDuration.inMicroseconds / 1000).toStringAsFixed(1)}'
            ' gap=${(gap / 1000).toStringAsFixed(1)}'
            ' raster=${rasterMs.toStringAsFixed(1)}'
            ' prevRaster=${_lastRasterMs.toStringAsFixed(1)}'
            ' phase=${tracePhase.isEmpty ? '-' : tracePhase}'
            ' ${FramePhaseProbe.reading}'
            ' marks=[${IsolateLedger.recent(DateTime.now()).join(' ')}]');
      }
      _lastRasterMs = rasterMs;
    }
  }

  static double _lastRasterMs = 0;

  /// 分段统计：定时 `_flush()` 每 2 秒把缓冲清空并写一行，跨场景归因就会串味
  /// （进页那一大坨重建会被算进"滚动"）。这里另存一份只由标记命令清空的累计，
  /// 让测试可以精确问"刚才这段交互到底掉没掉帧"。
  static final List<int> _segTotal = <int>[];
  static final List<int> _segBuild = <int>[];
  static final List<int> _segRaster = <int>[];

  /// 结束当前分段，写一行 `FRAMESEG tag=<tag> n= p50= p90= p99= max= buildMax= rasterMax=`。
  ///
  /// `buildMax` / `rasterMax` 是判责的关键：两个都小、`p99` 却大，说明这一帧
  /// 建树和光栅都不慢，是拿帧之后在**等**（合成器/驱动），不是产品逻辑。
  static void markSegment(String tag) {
    if (_segTotal.isEmpty) {
      traceLog('FRAMESEG tag=$tag n=0');
      return;
    }
    final total = List<int>.of(_segTotal)..sort();
    final buildMax = _segBuild.fold<int>(0, (a, b) => a > b ? a : b);
    final rasterMax = _segRaster.fold<int>(0, (a, b) => a > b ? a : b);
    traceLog(
      'FRAMESEG tag=$tag n=${total.length}'
      ' p50=${_ms(total, 0.50)} p90=${_ms(total, 0.90)} p99=${_ms(total, 0.99)}'
      ' max=${(total.last / 1000).toStringAsFixed(1)}'
      ' buildMax=${(buildMax / 1000).toStringAsFixed(1)}'
      ' rasterMax=${(rasterMax / 1000).toStringAsFixed(1)}',
    );
    _segTotal.clear();
    _segBuild.clear();
    _segRaster.clear();
  }

  static void _flush() {
    if (_total.isEmpty) return;
    final total = List<int>.of(_total)..sort();
    final buildMax = _build.fold<int>(0, (a, b) => a > b ? a : b);
    final rasterMax = _raster.fold<int>(0, (a, b) => a > b ? a : b);
    final jank = total.where((v) => v > 16700).length;
    // 同一份采样上的「时间口径」：超出 16.7ms 的部分累加，分母是本桶所有帧的
    // 总耗时。两套口径并排给出，口径怎么定由人决定，这里只负责把数摆出来。
    var sumT = 0;
    var over = 0;
    for (final t in _total) {
      sumT += t;
      if (t > 16700) over += t - 16700;
    }
    // 最慢的 5 帧单独列出来：偶发尖峰比均值更能说明"卡那一下"。
    final worst = total.reversed.take(5).map((v) => (v / 1000).toStringAsFixed(1)).join(',');
    traceLog(
      'FRAME n=${total.length}'
      ' p50=${_ms(total, 0.50)} p90=${_ms(total, 0.90)} p99=${_ms(total, 0.99)}'
      ' max=${(total.last / 1000).toStringAsFixed(1)}'
      ' jank=$jank/${total.length}'
      ' buildMax=${(buildMax / 1000).toStringAsFixed(1)}'
      ' rasterMax=${(rasterMax / 1000).toStringAsFixed(1)}'
      ' worst=[$worst]'
      ' sumT=${(sumT / 1000).toStringAsFixed(0)}'
      ' over=${(over / 1000).toStringAsFixed(0)}',
    );
    _logJank(total);
    _logGap();
    _logRasterSplit();
    final want = IsolateLedger.takeWantStat();
    if (want.isNotEmpty) traceLog(want);
    final tick = TickerTrace.takeStats();
    if (tick.isNotEmpty) traceLog(tick);
    _total.clear();
    _build.clear();
    _raster.clear();
    _wait.clear();
    _gap.clear();
    _gapNeg = 0;
    _phase.clear();
  }

  /// 空档与等待的分布 + 超标帧的成因归类。
  ///
  /// `FRAMEGAP`：这一桶里 `buildFinish→rasterStart` 的空档和 `vsync→buildStart`
  /// 的等待各自的分位数。`neg` 是 gap<0 的条数——两个时间戳理论上同一时钟，
  /// 真出现负值说明这条线不可比，先看 `neg` 再决定要不要信 gap。
  ///
  /// `JANKCAUSE`：超预算帧按「谁占了这一帧的一半以上」分类。
  /// `gap` 主导 = 交帧后在等光栅线程/合成器；`raster` 主导 = GPU 侧真的慢；
  /// `build` 主导 = Dart 建树慢；`other` = 三项都不到一半（布局/绘制/提交等）。
  /// 只有这行能把「压上传速率」和「接受引擎侧成本」分开。
  static void _logGap() {
    final gaps = List<int>.of(_gap)..sort();
    final waits = List<int>.of(_wait)..sort();
    if (gaps.isNotEmpty) {
      traceLog(
        'FRAMEGAP n=${gaps.length}'
        ' gapP50=${_ms(gaps, 0.50)} gapP90=${_ms(gaps, 0.90)}'
        ' gapMax=${(gaps.last / 1000).toStringAsFixed(1)}'
        ' waitP50=${_ms(waits, 0.50)} waitP90=${_ms(waits, 0.90)}'
        ' waitMax=${(waits.last / 1000).toStringAsFixed(1)}'
        ' neg=$_gapNeg',
      );
    }
    var jankN = 0, waitLed = 0, gapLed = 0, rasterLed = 0, buildLed = 0, other = 0;
    for (var i = 0; i < _total.length; i++) {
      final t = _total[i];
      if (t <= 16700) continue;
      jankN++;
      final w = _wait[i];
      final g = _gap[i];
      final r = _raster[i];
      final b = _build[i];
      // `totalSpan` = vsync→rasterFinish，所以这一段里还有 `wait`（vsync→buildStart）。
      // 不比 `wait` 的话，那批「w 60 / b 7 / r 6」的帧会被全算进 `other`，
      // 看着像"说不清"，实际是 UI 线程压根没按时开建。
      if (w * 2 >= t) {
        waitLed++;
      } else if (g * 2 >= t) {
        gapLed++;
      } else if (r * 2 >= t) {
        rasterLed++;
      } else if (b * 2 >= t) {
        buildLed++;
      } else {
        other++;
      }
    }
    if (jankN > 0) {
      traceLog('JANKCAUSE n=$jankN waitLed=$waitLed gapLed=$gapLed'
          ' rasterLed=$rasterLed buildLed=$buildLed other=$other');
    }
  }

  /// 光栅时间的构成：把帧按「这一帧 Dart 侧建了东西没有」分成两拨。
  ///
  /// 判据是 `build < 0.5ms`：那说明这一帧没有重建任何组件，画面上唯一变化的
  /// 只有动画/位移/透明度，却仍然要走一次全屏重绘。两拨的 `raster` 中位数如果
  /// 差不多，说明成本是「重绘一屏」的固定开销（层数 / 图片张数 / 覆盖面积），
  /// 跟这一帧改了什么无关；如果只有 busy 那拨贵，才轮到怀疑某个组件画得贵。
  static void _logRasterSplit() {
    final quiet = <int>[];
    final busy = <int>[];
    for (var i = 0; i < _total.length; i++) {
      if (_build[i] < 500) {
        quiet.add(_raster[i]);
      } else {
        busy.add(_raster[i]);
      }
    }
    if (quiet.isEmpty && busy.isEmpty) return;
    quiet.sort();
    busy.sort();
    traceLog(
      'RASTERSPLIT quiet=${quiet.length}'
      ' qP50=${quiet.isEmpty ? '-' : _ms(quiet, 0.50)}'
      ' qP90=${quiet.isEmpty ? '-' : _ms(quiet, 0.90)}'
      ' qMax=${quiet.isEmpty ? '-' : (quiet.last / 1000).toStringAsFixed(1)}'
      ' busy=${busy.length}'
      ' bP50=${busy.isEmpty ? '-' : _ms(busy, 0.50)}'
      ' bP90=${busy.isEmpty ? '-' : _ms(busy, 0.90)}'
      ' bMax=${busy.isEmpty ? '-' : (busy.last / 1000).toStringAsFixed(1)}'
      // 同一行带上「此刻在显存里的图片张数」：空转帧的 raster 如果跟着这个
      // 数字走，说明底噪是「在屏图片张数 × 每张的采样/混合」；如果它恒定，
      // 底噪就是一次固定的全屏合成。
      ' live=${PaintingBinding.instance.imageCache.liveImageCount}'
      // 空转帧的驱动者：淡入动画有几个在跑（配合 `trans1` 看）。
      ' fade=${IsolateLedger.fadeLive}',
    );
  }

  /// 把超预算的帧逐条拆开：`总 / build / raster`。
  ///
  /// 只按桶看 `buildMax` 分不清「这些超预算帧到底是建树慢还是光栅慢」——
  /// 而这两件事的修法完全相反。超预算的帧本来就不多（几十条），逐条列出来
  /// 最省事：同一个 `build` 数字反复出现，就是那段代码在每帧重跑；`build`
  /// 很小而 `raster` 大，就去看纹理上传与绘制量；两个都小，说明帧根本没按时
  /// 开建（UI 线程在帧外被占着）。
  static void _logJank(List<int> sorted) {
    if (sorted.isEmpty || sorted.last <= 16700) return;
    final rows = <(int total, int build, int raster, int wait, String phase)>[];
    for (var i = 0; i < _total.length; i++) {
      final t = _total[i];
      if (t <= 16700) continue;
      rows.add((t, _build[i], _raster[i], _wait[i], _phase[i]));
    }
    rows.sort((a, b) => b.$1.compareTo(a.$1));
    // 只列最慢的 12 条：再多就成了噪音，同一种慢重复出现看前几条就够。
    final parts = rows.take(12).map((r) => '${r.$1 ~/ 1000}'
        '/b${r.$2 ~/ 1000}/r${r.$3 ~/ 1000}/w${r.$4 ~/ 1000}'
        '${r.$5.isEmpty ? '' : '(${r.$5})'}').join(' ');
    traceLog('JANK n=${rows.length} worst=[$parts]');
  }

  static String _ms(List<int> sorted, double q) {
    final i = ((sorted.length - 1) * q).round();
    return (sorted[i] / 1000).toStringAsFixed(1);
  }
}

/// 帧外同步块的记账本（只在 trace 开着时写）。
///
/// `WAITFRAME w=72` 只证明「UI isolate 在这次 vsync 之后 72ms 才开始建树」，
/// 说不出它在这 72ms 里干了什么。这里把每个**命名**的同步/异步块结束时的
/// 名字、耗时、墙上时间塞进一个环形缓冲，`WAITFRAME` 触发时把最近这几个
/// 名字一起打出来——是解码、编码、还是某个 future 的回调链，看名字就知道。
///
/// 不用 Timer 轮询：记账点都在已有的计时函数里，没有额外的唤醒源，也就不会
/// 为了测量而多出帧。trace 关着时 `add` 第一行就返回，等于没有这个功能。
class IsolateLedger {
  IsolateLedger._();

  static const int _cap = 256;

  static final List<_Mark> _marks = <_Mark>[];

  static void add(String name, int micros) {
    if (!traceEnabled) return;
    _push(_Mark(name, micros, DateTime.now()));
  }

  /// 记一次「主 isolate 多久没响应」。
  ///
  /// 复用 main.dart 里已有的 250ms 心跳，不新增任何定时器。`nominalMs` 是心跳
  /// 自己的标称周期——迟到量必须减掉它，否则每一次正常心跳都会被记成一次
  /// 「250ms 没响应」，满屏假信号。
  static void gap(int actualMs, DateTime startAt, int nominalMs) {
    if (!traceEnabled) return;
    final late = actualMs - nominalMs;
    if (late <= 20) return;
    _push(_Mark('hb', late * 1000, startAt.add(Duration(milliseconds: actualMs))));
  }

  /// 记一次「开建了一帧」。用它当时间轴刻度：两帧之间如果空出 240ms，
  /// 这段空档就是待归因的区间。
  /// 记一次「一帧跑完了」，并顺手把「两帧之间的空档」归类。
  ///
  /// [want] 是这一帧画完之后 `hasScheduledFrame` 的值：
  /// * `true` → 应用自己还排着下一帧（有动画/还有活要干），这时出现的空档是
  ///   **请求了但迟迟不出帧**；
  /// * `false` → 应用画完就安静了，这时出现的空档是 **画面静止、本来就没有帧**。
  /// 两者都表现为「两帧之间隔了几十毫秒」，但一个是掉帧，一个根本不是帧。
  static void frame(bool want, int trans) {
    if (!traceEnabled) return;
    final now = DateTime.now();
    final last = _lastFrameAt;
    if (last != null) {
      final gap = now.difference(last).inMilliseconds;
      if (gap >= _holeMs) {
        _holes++;
        if (_lastWant) {
          _holeWant1++;
        } else {
          _holeWant0++;
        }
        if (gap > _maxHole) _maxHole = gap;
      } else {
        // 密帧：谁在要这些帧？`want` = 我们自己还排着帧，`trans` = 有 Ticker 在跑。
        _dense++;
        if (want) _denseWant1++;
        if (trans > 0) _trans1++;
      }
    }
    _lastFrameAt = now;
    _lastWant = want;
    TickerTrace.sampleFrame(trans);
    _push(_Mark(want ? 'F+' : 'F', 0, now));
  }

  /// 当前正在跑淡入的缩略图数量。空转帧如果总是伴随着它 > 0，那这些帧就是
  /// 淡入动画在要，而不是引擎自己在空转。
  static int fadeLive = 0;

  static const int _holeMs = 20;
  static DateTime? _lastFrameAt;
  static bool _lastWant = false;
  static int _holes = 0, _holeWant0 = 0, _holeWant1 = 0, _maxHole = 0;
  static int _dense = 0, _denseWant1 = 0, _trans1 = 0;

  /// 取出本桶的「空档归类」并清零。
  static String takeWantStat() {
    if (!traceEnabled) return '';
    if (_holes == 0 && _dense == 0) return '';
    final s = 'WANTSTAT holes=$_holes want0=$_holeWant0 want1=$_holeWant1'
        ' maxHole=$_maxHole dense=$_dense denseWant1=$_denseWant1 trans1=$_trans1';
    _holes = 0;
    _holeWant0 = 0;
    _holeWant1 = 0;
    _maxHole = 0;
    _dense = 0;
    _denseWant1 = 0;
    _trans1 = 0;
    return s;
  }

  static void _push(_Mark m) {
    _marks.add(m);
    if (_marks.length > _cap) _marks.removeRange(0, _marks.length - _cap);
  }

  /// 最近 [windowMs] 内结束的块，按时间顺序，最多 [max] 条。
  static List<String> recent(DateTime now, {int windowMs = 250, int max = 6}) {
    if (!traceEnabled) return const <String>[];
    final out = <String>[];
    for (var i = _marks.length - 1; i >= 0 && out.length < max; i--) {
      final m = _marks[i];
      if (now.difference(m.endAt).inMilliseconds > windowMs) break;
      out.add('${m.name}=${(m.micros / 1000).toStringAsFixed(1)}');
    }
    return out.reversed.toList();
  }

  /// 时间轴：每个命名块给出「结束于多久前 / 持续多久」。
  ///
  /// 关键是要能看出**覆盖关系**——如果一段 240ms 的无帧区间里，已知块只占
  /// 了十几毫秒，剩下的就是没有名字的占用（运行时 / 未打点链路）。
  /// 格式：`名字@结束偏移..持续`，偏移单位毫秒，相对「现在」（负数）。
  static List<String> timeline(DateTime now, {int windowMs = 420, int max = 26}) {
    if (!traceEnabled) return const <String>[];
    final out = <String>[];
    for (var i = _marks.length - 1; i >= 0 && out.length < max; i--) {
      final m = _marks[i];
      final endOff = -now.difference(m.endAt).inMilliseconds;
      if (-endOff > windowMs) break;
      final dur = (m.micros / 1000).toStringAsFixed(durDigits(m.micros));
      out.add('${m.name}@$endOff..$dur');
    }
    return out.reversed.toList();
  }

  /// 时长的小数位：毫秒级留一位，十几毫秒以上不留，免得行长爆炸。
  static int durDigits(int micros) => micros >= 10000 ? 0 : 1;
}

class _Mark {
  _Mark(this.name, this.micros, this.endAt);
  final String name;
  final int micros;
  final DateTime endAt;
}

/// Ticker 点名：谁在逐帧要帧。
///
/// `transientCallbackCount` 只给个数，说不出是谁。这里让每条动画在自己开跑/
/// 停跑时登记，然后每帧按名字累计「这一帧活着的有哪些」，再和真实 Ticker 数
/// 做差：差值就是**还没登记的那个**（`other`）。
///
/// 纯加法计数，trace 关着时每个入口第一行就 return。
class TickerTrace {
  TickerTrace._();

  static final Map<String, int> _live = <String, int>{};
  static final Map<String, int> _frames = <String, int>{};
  static int _total = 0;

  /// 多实例（例如每张卡一个淡入）。
  static void begin(String name) {
    if (!traceEnabled) return;
    _live[name] = (_live[name] ?? 0) + 1;
  }

  static void end(String name) {
    if (!traceEnabled) return;
    final v = (_live[name] ?? 0) - 1;
    if (v <= 0) {
      _live.remove(name);
    } else {
      _live[name] = v;
    }
  }

  /// 单实例（例如全局扫光时钟）。
  static void set(String name, bool on) {
    if (!traceEnabled) return;
    if (on) {
      _live[name] = 1;
    } else {
      _live.remove(name);
    }
  }

  /// 每帧一次：给每个活着名字记一帧；Ticker 数比登记数多，多出来的记 `other`。
  static void sampleFrame(int trans) {
    if (!traceEnabled) return;
    _total++;
    var known = 0;
    _live.forEach((k, v) {
      _frames[k] = (_frames[k] ?? 0) + 1;
      known += v;
    });
    if (trans > known) _frames['other'] = (_frames['other'] ?? 0) + 1;
  }

  static String takeStats() {
    if (!traceEnabled || _total == 0) return '';
    final keys = _frames.keys.toList()
      ..sort((a, b) => _frames[b]!.compareTo(_frames[a]!));
    final parts = keys
        .map((k) => '$k=${_frames[k]}/${(_frames[k]! * 100 / _total).round()}%')
        .join(' ');
    final s = 'TICKSTAT n=$_total $parts';
    _frames.clear();
    _total = 0;
    return s;
  }
}

/// 一段同步代码的耗时取证：只在 trace 开启时计时，超过阈值写一行
/// `SPAN <名字> ms=`。
///
/// 用途：`FRAME build=1022ms` 这种数字只能说明「UI isolate 有一秒没动弹」，
/// 说不出是哪一段同步活儿。把可疑的几步分别包起来，日志里谁慢一眼就能看出来。
T traceSpan<T>(String name, T Function() body, {int thresholdMs = 20}) {
  if (!traceEnabled) return body();
  final sw = Stopwatch()..start();
  final r = body();
  sw.stop();
  final ms = sw.elapsedMilliseconds;
  IsolateLedger.add(name, sw.elapsedMicroseconds);
  if (ms >= thresholdMs) traceLog('SPAN $name ms=$ms');
  return r;
}

/// 异步版：整段（含中间的让出与回调）都计时，并记进 [IsolateLedger]。
///
/// 和 [traceAwait] 的区别是它接一个 body 而不是一个已经建好的 Future：
/// 「取字节 → 判动图 → 解码 → getNextFrame」这种一段里有多个 await 的流程，
/// 整段才是用户等的那段时间，拆成几个 future 反而量不到真正的占用。
Future<T> traceSpanAsync<T>(String name, Future<T> Function() body,
    {int thresholdMs = 20}) async {
  if (!traceEnabled) return body();
  final sw = Stopwatch()..start();
  try {
    return await body();
  } finally {
    sw.stop();
    IsolateLedger.add(name, sw.elapsedMicroseconds);
    final ms = sw.elapsedMilliseconds;
    if (ms >= thresholdMs) traceLog('SPAN $name ms=$ms');
  }
}

/// 异步版：把「等一份数据回来」的整段时间量出来（含 isolate 解析）。
Future<T> traceAwait<T>(String name, Future<T> future, {int thresholdMs = 50}) async {
  if (!traceEnabled) return future;
  final sw = Stopwatch()..start();
  final r = await future;
  sw.stop();
  final ms = sw.elapsedMilliseconds;
  if (ms >= thresholdMs) traceLog('SPAN $name ms=$ms');
  return r;
}

/// 当前正在跑的「非帧阶段」名字。
///
/// `STALL 10483ms` 只能证明 UI isolate 有一大段没让出事件循环，说不出是
/// 哪一段。帧外的活（首页编排、集合落地、分片统计）在自己开跑时把名字挂上，
/// 心跳迟到时把它一起打出来，归因就不靠猜了。
///
/// 只在 trace 开着时才真写：关掉时是一次全局变量赋值，可以忽略。
String tracePhase = '';

/// 同步阶段：进去先挂牌，出来还原（递归嵌套也正确）。
T tracePhaseSync<T>(String name, T Function() body) {
  if (!traceEnabled) return body();
  final prev = tracePhase;
  tracePhase = name;
  final sw = Stopwatch()..start();
  try {
    return body();
  } finally {
    sw.stop();
    IsolateLedger.add('phase:$name', sw.elapsedMicroseconds);
    tracePhase = prev;
  }
}

/// 异步阶段：整段都算这个名字，包括中间的让出。
Future<T> tracePhaseAsync<T>(String name, Future<T> Function() body) async {
  if (!traceEnabled) return body();
  final prev = tracePhase;
  tracePhase = name;
  final sw = Stopwatch()..start();
  try {
    return await body();
  } finally {
    sw.stop();
    IsolateLedger.add('phase:$name', sw.elapsedMicroseconds);
    tracePhase = prev;
  }
}

/// 卡片 / 网格 build 探针：只在 trace 开启时统计「这一帧里卡片 build 一共
/// 花了多少毫秒、建了几张」。
///
/// 为什么要单独量这一段：滚动进没缓存的区域时，实测出现过 build 单帧
/// 768ms 的硬停（`FRAME ... buildMax=768.6`），而同一窗口的光栅只有 6ms。
/// 也就是说卡顿 100% 在 Dart 侧的构建里，跟 GPU、解码都没关系。这里把
/// 「多少张卡 × 每张多贵」量出来，才能判断是该减少重建次数还是该让单张
/// 卡更便宜。
/// 一帧里各组件 build 的归因账本。
///
/// 为什么需要它：`JANK n= worst=[65/b61/r2/w0]` 只证明「这一帧建树 61ms」，
/// 说不出是哪个组件花的；而 `VIEWBUILD` 只量得到 GalleryView 自己那一层
/// （它把子页面当参数返回，子树的 build 在它返回之后才跑，量不到）。
///
/// 这里按「一帧一行」记账：同一帧里所有被 [buildSpan] 包住的 build 累加到
/// 各自名字上，帧末只在总和 ≥ [minFrameMs] 时写一行
/// `BLDFRAME n=<段数> total=<ms> <名字>=<ms> ...`。逐段写日志会把 UI 线程
/// 拖慢，测量手段不能变成被测对象。
class BuildBeat {
  BuildBeat._();

  /// 一帧总和低于这个值就不记：常态帧本来就不贵，全记只是噪音。
  static const int minFrameMs = 12;

  /// 累加值一律存微秒。
  ///
  /// 以前这里存的是 `micros ~/ 1000`（整数截断）：单张卡片 build 只要不到
  /// 1ms 就记 0，一帧里几百张加起来仍是 0，于是出现
  /// `BLDFRAME n=880 total=0 thumb=0/880x` 这种「明明有一坨活儿、账上却是零」
  /// 的假象。改成先累微秒、输出时再除，`total` 才和引擎报的 `buildMax` 对得上。
  static final Map<String, int> _us = <String, int>{};
  static final Map<String, int> _cnt = <String, int>{};

  /// 带身份的段（目前只有卡片缩略图）在这一帧里出现的**不同**身份。
  ///
  /// `thumb=876x` 既可能是「876 张卡各建一次」，也可能是「30 张卡各建 29 次」，
  /// 前者的修法是少铺、后者的修法是别重建，看一眼 `u` 就不用猜。
  static final Map<String, Set<String>> _ids = <String, Set<String>>{};
  static int _n = 0;
  static bool _pending = false;

  /// 一段 build 结束（微秒）。`id` 传了才统计去重个数。
  static void add(String name, int micros, {String? id}) {
    if (!traceEnabled) return;
    _us[name] = (_us[name] ?? 0) + micros;
    _cnt[name] = (_cnt[name] ?? 0) + 1;
    if (id != null) (_ids[name] ??= <String>{}).add(id);
    _n++;
    if (_pending) return;
    _pending = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _pending = false;
      final n = _n;
      final names = <String>{..._us.keys, ..._cnt.keys}.toList()
        ..sort((a, b) => (_us[b] ?? 0).compareTo(_us[a] ?? 0));
      final entries = <String>[];
      var totalUs = 0;
      var maxK = 0;
      for (final name in names) {
        final us = _us[name] ?? 0;
        final k = _cnt[name] ?? 0;
        if (k > maxK) maxK = k;
        // 只报「花过时间」或「同一帧里被重建过多次」的：后者是重建风暴的
        // 直接证据（同一个组件在一帧里被 build 二十几次）。
        if (us == 0 && k < 2) continue;
        totalUs += us;
        final u = _ids[name]?.length;
        entries.add('$name=${(us / 1000).toStringAsFixed(1)}/${k}x'
            '${u == null ? '' : '/u$u'}');
      }
      _us.clear();
      _cnt.clear();
      _ids.clear();
      _n = 0;
      if (entries.isEmpty) return;
      final total = totalUs ~/ 1000;
      if (totalUs < minFrameMs * 1000 && maxK < 3) return;
      traceLog('BLDFRAME n=$n total=$total ${entries.join(' ')}');
    });
  }
}

/// 组件级 build 计时：`traceEnabled` 关着时是直通调用（正式版零开销）。
///
/// 结果进 [BuildBeat]，由它按帧汇总成一行 `BLDFRAME`，这里不单独写日志。
T buildSpan<T>(String name, T Function() body) {
  if (!traceEnabled) return body();
  final sw = Stopwatch()..start();
  final r = body();
  sw.stop();
  BuildBeat.add(name, sw.elapsedMicroseconds);
  return r;
}

/// 同步计算的隐身账（`SLOWCALC`）。
///
/// 为什么要有这一条：`SLOWFRAME build=238ms` 配 `BLDFRAME total=0`、
/// `lLay/lPaint=0`，说明那段时间花在**没有被任何 `buildSpan` 包住的同步计算**
/// 里——全库扫描、JSON 序列化、视图重扫这类活儿。它们在组件账本上永远是 0，
/// 2026-12-18 那次 150–217ms 就是靠人肉排嫌才挖出来的，不该再来一次。
///
/// 用法：凡是「一次交互要同步算出来的东西」都套一层，超过 [kSlowCalcMs]
/// 就单独写一行 `SLOWCALC name=... ms=...`。trace 关着时是直通调用。
const int kSlowCalcMs = 8;

T traceCalc<T>(String name, T Function() body) {
  if (!traceEnabled) return body();
  final sw = Stopwatch()..start();
  try {
    return body();
  } finally {
    final ms = sw.elapsedMilliseconds;
    if (ms >= kSlowCalcMs) traceLog('SLOWCALC $name ms=$ms');
  }
}

class BuildProbe {
  BuildProbe._();

  /// trace 关着时连 `Stopwatch` 都不建（正式版零开销）。
  static final bool on = traceEnabled;

  static final Map<String, int> _ms = <String, int>{};
  static int _n = 0;
  static bool _pending = false;

  /// 一段 build 结束（微秒）。`tag` 用来分清是卡片、网格还是整棵 shell。
  static void add(int micros, {String tag = 'card', String? id}) {
    if (!traceEnabled) return;
    BuildBeat.add(tag, micros, id: id);
    _ms[tag] = (_ms[tag] ?? 0) + micros ~/ 1000;
    _n++;
    if (_pending) return;
    _pending = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      final parts = _ms.entries.map((e) => '${e.key}=${e.value}').join(' ');
      final n = _n;
      _ms.clear();
      _n = 0;
      _pending = false;
      if (parts.isEmpty) return;
      final total = parts
          .split(' ')
          .map((p) => int.tryParse(p.split('=').last) ?? 0)
          .fold<int>(0, (a, b) => a + b);
      if (total >= 24) traceLog('BUILD n=$n $parts');
    });
  }
}

/// 帧内分相探针：把「这一帧到底花在哪」从一句 `build=200ms` 拆成
/// 布局 / 绘制 / 其余三段。
///
/// 起因：S7 里反复出现 `SLOWFRAME build=242ms`，同一桶的 `BLDFRAME`
/// 却是 `n=12 total=0`（所有组件 build 加起来不到 1ms），`raster` 也只有
/// 十几毫秒。也就是说这 200ms 既不在组件建树里，也不在光栅线程上，
/// 只有把布局与绘制各自计时才能判责。
///
/// 挂在根节点上（[FrameProbe] 包住整棵树），只在 trace 打开时计时；
/// `SLOWFRAME` 行尾会多出 `lLay= / lPaint= / lN=` 三个读数。
class FramePhaseProbe {
  FramePhaseProbe._();

  static final bool on = traceEnabled;

  /// 当前帧累计（微秒），由 [_RenderProbe] 累加。
  static int _layoutUs = 0;
  static int _paintUs = 0;
  static int _layoutN = 0;
  static int _paintN = 0;

  /// 上一帧结算后的结果。
  static int lastLayoutUs = 0;
  static int lastPaintUs = 0;
  static int lastLayoutN = 0;
  static int lastPaintN = 0;

  /// 最近若干个「真的布过局/画过」的帧。
  ///
  /// 为什么不能只留一帧：`_onTimings` 里的 timing 是引擎异步批量送回来的，
  /// 一条 200ms 慢帧的读数往往要等到后面好几帧之后才到；那时 `last*` 早已
  /// 被空转帧（不布局不绘制）覆盖成 0。留一小圈环，报到慢帧时取环里的
  /// 最大值，才不会把「确实画了 180ms」读成 0。
  static const int _ring = 16;
  static final List<int> _layRing = <int>[];
  static final List<int> _paiRing = <int>[];

  static void addLayout(int us) {
    _layoutUs += us;
    _layoutN++;
  }

  static void addPaint(int us) {
    _paintUs += us;
    _paintN++;
  }

  /// 在 post-frame 里结算。不能放在 persistent 回调里清零：引擎自己的
  /// `drawFrame` 是先注册的 persistent 回调，等我们跑的时候布局绘制都已经
  /// 结束了，那时清零丢的就是本帧的量。
  static void harvest() {
    if (!on) return;
    lastLayoutUs = _layoutUs;
    lastPaintUs = _paintUs;
    lastLayoutN = _layoutN;
    lastPaintN = _paintN;
    if (_layoutN + _paintN > 0) {
      _layRing.add(_layoutUs);
      _paiRing.add(_paintUs);
      while (_layRing.length > _ring) {
        _layRing.removeAt(0);
        _paiRing.removeAt(0);
      }
    }
    _layoutUs = 0;
    _paintUs = 0;
    _layoutN = 0;
    _paintN = 0;
  }

  static int get _maxLayout =>
      _layRing.isEmpty ? 0 : _layRing.reduce((a, b) => a > b ? a : b);
  static int get _maxPaint =>
      _paiRing.isEmpty ? 0 : _paiRing.reduce((a, b) => a > b ? a : b);

  /// `lLay` / `lPaint` 单位毫秒（最近 16 个绘制帧里的最大值），
  /// `lNow` 是最后一个绘制帧，`lN` 是本帧布局/绘制的子树次数。
  static String get reading =>
      'lLay=${(_maxLayout / 1000).toStringAsFixed(1)}'
      ' lPaint=${(_maxPaint / 1000).toStringAsFixed(1)}'
      ' lNow=${(lastLayoutUs / 1000).toStringAsFixed(1)}'
      '/${(lastPaintUs / 1000).toStringAsFixed(1)}'
      ' lN=$lastLayoutN/$lastPaintN';
}

class FrameProbe extends SingleChildRenderObjectWidget {
  const FrameProbe({super.key, super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderProbe();
}

class _RenderProbe extends RenderProxyBox {
  @override
  void performLayout() {
    if (!FramePhaseProbe.on) {
      super.performLayout();
      return;
    }
    final sw = Stopwatch()..start();
    super.performLayout();
    FramePhaseProbe.addLayout(sw.elapsedMicroseconds);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!FramePhaseProbe.on) {
      super.paint(context, offset);
      return;
    }
    final sw = Stopwatch()..start();
    super.paint(context, offset);
    FramePhaseProbe.addPaint(sw.elapsedMicroseconds);
  }
}