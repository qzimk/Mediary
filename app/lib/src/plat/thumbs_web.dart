// MED-IARY CONTRACT
// 职责：Web 实现：<img> / canvas / <video> / WebAudio / pdf.js。
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// Web 实现：`<img>` / canvas / `<video>` / WebAudio / pdf.js。
///
/// 这一份是把原来散在 `thumbs.dart` 里的浏览器专有代码整体搬过来的，
/// 逻辑与数值没有改动（32px 采样、512 边长的矢量栅格化、64px 的分析帧、
/// 0.82 的 JPEG 质量），保证 Web 端缩略图与移植前逐像素一致。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import '../pdf_thumb.dart';
import 'files_web.dart' show objectUrlFor, revokeObjectUrl;
import 'types.dart';

Future<web.HTMLImageElement?> _loadImg(String url) async {
  final img = web.HTMLImageElement();
  final completer = Completer<web.HTMLImageElement?>();
  img.onload = ((web.Event e) {
    if (!completer.isCompleted) completer.complete(img);
  }).toJS;
  img.onerror = ((web.Event e) {
    if (!completer.isCompleted) completer.complete(null);
  }).toJS;
  img.src = url;
  final result = await completer.future.timeout(
    const Duration(seconds: 6),
    onTimeout: () => null,
  );
  if (result == null) img.removeAttribute('src');
  return result;
}

/// 从 svg 源码里抠出画布尺寸：先看 `viewBox`，再退到 `width`/`height`。
(double, double) _svgBox(Uint8List bytes) {
  final head = utf8.decode(
    bytes.length > 8192 ? Uint8List.sublistView(bytes, 0, 8192) : bytes,
    allowMalformed: true,
  );
  final vb = RegExp(r'viewBox\s*=\s*"([^"]+)"', caseSensitive: false).firstMatch(head);
  if (vb != null) {
    final parts = vb.group(1)!.trim().split(RegExp(r'[\s,]+')).where((s) => s.isNotEmpty);
    final nums = parts.map(double.tryParse).toList();
    if (nums.length >= 4 && nums[2] != null && nums[3] != null) {
      final w = nums[2]!, h = nums[3]!;
      if (w > 0 && h > 0) return (w, h);
    }
  }
  final wm = RegExp(r'<svg[^>]*\bwidth\s*=\s*"([\d.]+)', caseSensitive: false).firstMatch(head);
  final hm = RegExp(r'<svg[^>]*\bheight\s*=\s*"([\d.]+)', caseSensitive: false).firstMatch(head);
  final w = double.tryParse(wm?.group(1) ?? '') ?? 0;
  final h = double.tryParse(hm?.group(1) ?? '') ?? 0;
  if (w > 0 && h > 0) return (w, h);
  return (256, 256);
}

Uint8List _decodeDataUrl(String dataUrl) {
  final comma = dataUrl.indexOf(',');
  if (comma < 0) throw StateError('bad data url');
  return Uint8List.fromList(base64Decode(dataUrl.substring(comma + 1)));
}

Uint8List _sampleOf(web.CanvasRenderingContext2D ctx, int size) {
  final data = ctx.getImageData(0, 0, size, size);
  return Uint8List.fromList(data.data.toDart);
}

/// 读图片的固有尺寸，并顺手画一张 32×32 的采样图。
Future<ImageProbe?> probeImage(Uint8List bytes, {String? mime}) async {
  final url = objectUrlFor(bytes, mime ?? 'application/octet-stream');
  if (url == null) return null;
  try {
    final img = await _loadImg(url);
    if (img == null) return null;
    final w = img.naturalWidth, h = img.naturalHeight;
    if (w <= 0 || h <= 0) return null;
    Uint8List? sample;
    const size = 32;
    try {
      final canvas = web.HTMLCanvasElement()
        ..width = size
        ..height = size;
      final ctx = canvas.getContext('2d', {'willReadFrequently': true}.jsify()) as web.CanvasRenderingContext2D;
      ctx.drawImage(img, 0, 0, size, size);
      sample = _sampleOf(ctx, size);
    } catch (_) {
      // 采样是可选增益，失败不影响尺寸。
    }
    return ImageProbe(width: w, height: h, sample: sample, sampleW: size, sampleH: size);
  } finally {
    revokeObjectUrl(url);
  }
}

/// 借浏览器把 Flutter 编不出来的图（svg / ico）画成位图。
///
/// 矢量图直接拉到 512 边长（真能补细节）；位图（ico 常见 32/48/256）
/// 只在自身像素的 3 倍以内重采样：放大太多变糊，一点不放又全是锯齿。
Future<RasterImage?> rasterizeImage(Uint8List bytes, {required String mime, required bool vector}) async {
  if (bytes.isEmpty) return null;
  final url = objectUrlFor(bytes, mime);
  if (url == null) return null;
  try {
    final img = await _loadImg(url);
    if (img == null) return null;

    var w = img.naturalWidth;
    var h = img.naturalHeight;
    if (w <= 0 || h <= 0) {
      // 没有固有尺寸的 svg（只给了 viewBox）在 Chrome 里 naturalWidth 是 0。
      final (vw, vh) = _svgBox(bytes);
      w = vw.round();
      h = vh.round();
    }
    if (w <= 0 || h <= 0) {
      w = 256;
      h = 256;
    }

    final int edge = vector ? 512 : (math.max(w, h) * 3).clamp(96, 512);
    final tw = w >= h ? edge : math.max(1, (edge * w / h).round());
    final th = w >= h ? math.max(1, (edge * h / w).round()) : edge;

    final canvas = web.HTMLCanvasElement()
      ..width = tw
      ..height = th;
    final ctx = canvas.getContext('2d') as web.CanvasRenderingContext2D;
    ctx.drawImage(img, 0, 0, tw, th);

    Uint8List png;
    try {
      png = _decodeDataUrl(canvas.toDataURL('image/png'));
    } on Object {
      // svg 里引了外链图/字体时画布会被标记为污染，导出直接抛 SecurityError。
      return null;
    }
    if (png.isEmpty) return null;

    var sample = Uint8List(0);
    const probeSize = 32;
    try {
      final small = web.HTMLCanvasElement()
        ..width = probeSize
        ..height = probeSize;
      final sctx = small.getContext('2d', {'willReadFrequently': true}.jsify()) as web.CanvasRenderingContext2D;
      sctx.drawImage(img, 0, 0, probeSize, probeSize);
      sample = _sampleOf(sctx, probeSize);
    } catch (_) {}

    return RasterImage(
      png: png,
      width: w,
      height: h,
      sample: sample.isEmpty ? null : sample,
      sampleW: probeSize,
      sampleH: probeSize,
    );
  } catch (_) {
    return null;
  } finally {
    revokeObjectUrl(url);
  }
}

/* ---------------- 视频 ---------------- */

class _Responses {
  _Responses(this.future, this.cancel);
  final Future<void> future;
  final void Function() cancel;
}

_Responses _responses(web.EventTarget target, List<String> events, int timeoutSeconds) {
  final completer = Completer<void>();
  final listeners = <String, JSFunction>{};
  void complete() {
    if (!completer.isCompleted) completer.complete();
  }

  for (final name in events) {
    final listener = ((web.Event e) => complete()).toJS;
    listeners[name] = listener;
    target.addEventListener(name, listener);
  }
  final timer = Timer(Duration(seconds: timeoutSeconds), () {
    if (!completer.isCompleted) completer.completeError(TimeoutException('media timeout'));
  });
  return _Responses(completer.future, () {
    timer.cancel();
    listeners.forEach((name, listener) => target.removeEventListener(name, listener));
  });
}

class _WebVideoSampler implements VideoSampler {
  _WebVideoSampler(this._video);

  final web.HTMLVideoElement _video;
  bool _disposed = false;

  /// 浏览器取帧不花钱（同一个 `<video>` 反复 seek），候选给足。
  @override
  int get analysisSamples => 6;

  /// 浏览器侧由管线自己打分挑帧。
  @override
  bool get picksOwnCover => false;

  @override
  int get width => _video.videoWidth;

  @override
  int get height => _video.videoHeight;

  @override
  double get duration {
    final d = _video.duration;
    return d.isFinite ? d : 0;
  }

  Future<bool> _seek(double seconds) async {
    try {
      final seeked = _responses(_video, <String>['seeked'], 8);
      _video.currentTime = seconds;
      try {
        await seeked.future;
      } finally {
        seeked.cancel();
      }
      return _video.readyState >= 2;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<Uint8List?> frameRgba(double seconds, int size) async {
    if (_disposed) return null;
    if (!await _seek(seconds)) return null;
    try {
      final canvas = web.HTMLCanvasElement()
        ..width = size
        ..height = size;
      final ctx = canvas.getContext('2d', {'willReadFrequently': true}.jsify()) as web.CanvasRenderingContext2D;
      ctx.drawImage(_video, 0, 0, size, size);
      return _sampleOf(ctx, size);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<Uint8List?> coverJpeg(double seconds, int width, int height, {double quality = 0.82}) async {
    if (_disposed) return null;
    if (!await _seek(seconds)) return null;
    try {
      final canvas = web.HTMLCanvasElement()
        ..width = width
        ..height = height;
      final ctx = canvas.getContext('2d') as web.CanvasRenderingContext2D;
      ctx.fillStyle = '#05070a'.toJS;
      ctx.fillRect(0, 0, width, height);
      ctx.drawImage(_video, 0, 0, width, height);
      return _decodeDataUrl(canvas.toDataURL('image/jpeg', quality.toJS));
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    try {
      _video.pause();
      _video.removeAttribute('src');
      _video.load();
    } catch (_) {}
    _video.remove();
  }
}

/// Web 没有"本机路径"这一说，文件一律经由 URL 打开；桌面专用的入口在这里
/// 直接降级，调用方会退回 [openVideo]。
Future<VideoSampler?> openVideoPath(String path) async => null;

Future<VideoSampler?> openVideo(String url) async {
  final video = web.HTMLVideoElement();
  video.setAttribute('muted', '');
  video.setAttribute('playsinline', '');
  video.setAttribute('preload', 'auto');
  video.setAttribute('crossorigin', 'anonymous');
  video.style.opacity = '0';
  video.style.position = 'fixed';
  video.style.pointerEvents = 'none';
  video.style.width = '2px';
  web.document.body?.append(video);

  final meta = _responses(video, <String>['loadeddata', 'canplay', 'loadedmetadata'], 15);
  video.setAttribute('src', url);
  video.load();
  try {
    await meta.future;
  } catch (_) {
    meta.cancel();
    try {
      video.pause();
      video.removeAttribute('src');
      video.load();
    } catch (_) {}
    video.remove();
    return null;
  }
  meta.cancel();

  if (video.videoWidth == 0 || video.videoHeight == 0) {
    try {
      video.pause();
      video.removeAttribute('src');
      video.load();
    } catch (_) {}
    video.remove();
    return null;
  }
  return _WebVideoSampler(video);
}

/* ---------------- 音频 ---------------- */

Future<double?> audioDurationOf(String url) async {
  final audio = web.HTMLAudioElement();
  audio.preload = 'metadata';
  final meta = _responses(audio, <String>['loadedmetadata'], 6);
  audio.setAttribute('src', url);
  audio.load();
  try {
    await meta.future;
  } catch (_) {
    return null;
  } finally {
    meta.cancel();
    audio.removeAttribute('src');
    audio.remove();
  }
  final d = audio.duration;
  return d.isFinite ? d : null;
}

Future<List<double>?> audioSamples(Uint8List bytes, {int maxSamples = 200000}) async {
  web.AudioContext? ctx;
  try {
    ctx = web.AudioContext();
    final buffer = await ctx.decodeAudioData(bytes.buffer.toJS).toDart;
    final channel = buffer.getChannelData(0).toDart;
    // 采样前先降采样：20 万个采样点足够画 96 根柱子，也不会卡住主线程。
    final stride = math.max(1, channel.length ~/ math.max(1, maxSamples));
    final out = <double>[];
    for (var i = 0; i < channel.length; i += stride) {
      out.add(channel[i]);
    }
    return out;
  } catch (_) {
    return null;
  } finally {
    try {
      ctx?.close().toDart;
    } catch (_) {}
  }
}

Future<PageRender?> renderPdfPage(Uint8List? bytes, {String? path}) async {
  if (bytes == null || bytes.isEmpty) return null;
  try {
    // pdf.js transfers the incoming buffer to its worker, which detaches it.
    // Hand over a copy so the caller's bytes stay readable for preview.
    final r = await pdfThumbOf(Uint8List.fromList(bytes).toJS);
    if (r == null) return null;
    return PageRender(png: _decodeDataUrl(r.url), width: r.width.toDouble(), height: r.height.toDouble());
  } catch (_) {
    return null;
  }
}
/// Web 退役口径：不做 gzip 解压，svgz 在 Web 落降级卡。
Uint8List gunzipIfNeeded(Uint8List bytes) => bytes;
