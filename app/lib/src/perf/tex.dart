// MED-IARY CONTRACT
// 职责：维护 tex.dart 已声明的公开接口及其现有单一职责。
// 边界：只修改本文件职责内逻辑；跨文件行为变化须同步调用方、实现与测试。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

import 'dart:async';

import 'package:flutter/painting.dart';
import 'package:flutter/scheduler.dart';

import '../plat/trace.dart';

/// 纹理上传取证（只在 `MEDIARY_TRACE=1` 时计数）。
///
/// 为什么需要它：`RASTER ms=20` / `rasterMax=23` 只证明「光栅线程这一帧花了
/// 20ms」，说不出这些时间是不是花在**纹理上传**上。Impeller(GLES) 上一张
/// `ui.Image` 第一次被画到画布时要把像素上传成纹理，成本按像素量走，不按
/// 张数走——同样 20 张 176px 的图标和 20 张 480px 的照片，光栅开销差一个
/// 数量级。所以这里统计的是「每帧落地了多少像素」，不是「多少张」。
///
/// 计数点在 [note]：卡片拿到字节、`setState` 之后的第一帧就是这张图的首绘，
/// 也就是一次新的上传。像素量取那次布局实际要求的解码尺寸
/// （`cacheWidth × cacheWidth × aspect`），与 `Image.memory` 解码出来的位图
/// 一致。磁盘缓存命中同样会走这里——命中只是省掉「解原图」，位图仍要在
/// 光栅线程上传一次，这部分成本必须一起算进去，否则会误判为「命中就免费」。
///
/// `rep` 是第二件事：同一个条目在一个采样窗口里被落地多次。两种成因要分开：
/// * 同一 surface 重复 → 内存缓存被挤掉后重新落地（`cacheMB` 顶到 `maxMB`）；
/// * 不同 surface → 同一张图在网格 / 胶片条 / 预览各上传一份（键本身是分开的，
///   但显存里是三份纹理）。
class TexTrace {
  TexTrace._();

  static Timer? _timer;

  /// 当前帧累计。
  static int _frameImgs = 0;
  static int _framePx = 0;
  static bool _pending = false;

  /// 本窗口内每帧的像素量（只记有图落地的帧）。
  static final List<int> _frames = <int>[];
  static int _imgs = 0;
  static int _px = 0;
  static int _maxImgPx = 0;

  /// 本窗口内「单帧落地张数」的最大值。
  ///
  /// 直接对应限流口径「每帧最多 2 张」（见 `ui/thumb_pace.dart` 的
  /// [maxPerFrame]）：这个数 >2 就说明那一帧挤进来了更多新纹理，
  /// 限流没有生效或者被别的来源绕过了。只记账，不参与判定。
  static int _frameImgsMax = 0;

  /// 条目 → 本窗口内落地过的 `<surface>@<宽>` 序列。
  static final Map<String, List<String>> _rep = <String, List<String>>{};

  /// 重置并开始每 2 秒刷一行。trace 关着时什么都不做。
  static void start() {
    if (!traceEnabled || _timer != null) return;
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _flush());
  }

  /// 一张缩略图刚落到控件树上：下一帧首绘 = 一次新的纹理上传。
  ///
  /// [id] 用 `MediaItem.cacheKey`（含 revision），同一个文件被替换后算新条目。
  /// [w] / [h] 是这次解码出来的位图尺寸（设备像素）。
  static void note({
    required String id,
    required String surface,
    required int w,
    required int h,
  }) {
    if (!traceEnabled || w <= 0 || h <= 0) return;
    final px = w * h;
    _imgs++;
    _px += px;
    if (px > _maxImgPx) _maxImgPx = px;
    final key = _short(id);
    (_rep[key] ??= <String>[]).add('$surface@$w');
    _frameImgs++;
    _framePx += px;
    // 帧界用 post-frame：同一帧里落地的多张图要合成一个「这帧上传了多少像素」，
    // 分成多条就失去了「单帧尖峰」这个关键信息。
    if (_pending) return;
    _pending = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _pending = false;
      if (_frameImgs == 0) return;
      _frames.add(_framePx);
      if (_frameImgs > _frameImgsMax) _frameImgsMax = _frameImgs;
      _frameImgs = 0;
      _framePx = 0;
    });
  }

  static void _flush() {
    if (_imgs == 0) {
      _rep.clear();
      return;
    }
    final sorted = List<int>.of(_frames)..sort();
    final cache = PaintingBinding.instance.imageCache;
    final reps = _rep.entries.where((e) => e.value.length >= 2).toList()
      ..sort((a, b) => b.value.length.compareTo(a.value.length));
    final repStr = reps
        .take(5)
        .map((e) => '${e.value.length}x${e.key}[${_surfaces(e.value)}]')
        .join(' ');
    final cacheBytes = cache.currentSizeBytes;
    // 缓存顶到上限就必然发生淘汰：淘汰出去的位图没有监听者时会被 dispose，
    // 再滚回来就是一次重新解码 + 重新上传。`churn=1` 就是这件事的直接证据。
    final churn = cache.maximumSizeBytes > 0 &&
            cacheBytes >= cache.maximumSizeBytes * 0.95
        ? 1
        : 0;
    traceLog(
      'TEXUP frames=${sorted.length} imgs=$_imgs px=$_px'
      ' pxP50=${_at(sorted, 0.50)} pxP90=${_at(sorted, 0.90)}'
      ' pxMax=${sorted.isEmpty ? 0 : sorted.last}'
      ' imgMax=$_maxImgPx'
      ' frameImgsMax=$_frameImgsMax'
      ' repN=${reps.length}${repStr.isEmpty ? '' : ' rep=[$repStr]'}'
      ' cache=${cache.currentSize}/${cache.maximumSize}'
      ' live=${cache.liveImageCount}'
      ' cacheMB=${(cacheBytes / 1048576).toStringAsFixed(1)}'
      ' maxMB=${(cache.maximumSizeBytes / 1048576).toStringAsFixed(0)}'
      ' churn=$churn',
    );
    _frames.clear();
    _imgs = 0;
    _px = 0;
    _maxImgPx = 0;
    _frameImgsMax = 0;
    _rep.clear();
  }

  /// 同一条目落地过的面去重（`grid@368 grid@368` → `grid`）。
  static String _surfaces(List<String> landed) {
    final seen = <String>{};
    for (final l in landed) {
      seen.add(l.split('@').first);
    }
    return seen.join(',');
  }

  /// `cacheKey` 是 `id#revision`，可能很长；日志里只留能唯一区分的短哈希。
  static String _short(String id) => id.hashCode.toRadixString(16);

  static int _at(List<int> sorted, double q) {
    if (sorted.isEmpty) return 0;
    final i = ((sorted.length - 1) * q).round();
    return sorted[i];
  }
}
