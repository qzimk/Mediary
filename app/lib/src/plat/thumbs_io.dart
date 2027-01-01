// MED-IARY CONTRACT
// 职责：桌面实现：图片探针走 Flutter 自己的编解码器，其余全部降级。
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 桌面实现：图片探针走 Flutter 自己的编解码器，其余全部降级。
///
/// 图片是唯一一条在桌面端完整可用的路径：`ui.ImageDescriptor` 能只读文件头
/// 拿到真实像素尺寸（不解码整张图），再按 32px 宽解一次拿主色采样。这比
/// 浏览器那套"造 objectURL → 建 `<img>` → 等 onload → 画进 canvas"又快又稳。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_svg/flutter_svg.dart';

import 'pdf_io.dart';
import 'pdf_types.dart';
import 'types.dart';
import 'trace.dart';

/// 读图片的固有尺寸，并顺手解一张 32px 宽的采样图。
///
/// 失败（不是图片 / 编解码器不支持）返回 null，调用方按"没有缩略图"处理。
Future<ImageProbe?> probeImage(Uint8List bytes, {String? mime}) async {
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? image;
  try {
    buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final width = descriptor.width;
    final height = descriptor.height;
    if (width <= 0 || height <= 0) return null;

    codec = await descriptor.instantiateCodec(targetWidth: 32);
    final frame = await codec.getNextFrame();
    image = frame.image;
    final sampleW = image.width;
    final sampleH = image.height;
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final sample = data == null ? null : data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    return ImageProbe(width: width, height: height, sample: sample, sampleW: sampleW, sampleH: sampleH);
  } catch (_) {
    return null;
  } finally {
    image?.dispose();
    codec?.dispose();
    descriptor?.dispose();
    buffer?.dispose();
  }
}

/// svgz 解压：gzip 魔数才解，普通 svg 原样。影幕与栅格化共用。
Uint8List gunzipIfNeeded(Uint8List bytes) {
  if (bytes.length > 2 && bytes[0] == 0x1F && bytes[1] == 0x8B) {
    return Uint8List.fromList(gzip.decode(bytes));
  }
  return bytes;
}

/// svg/svgz 栅格化（2027-01-01 接 flutter_svg）：矢量真渲染成
/// 512 边 PNG 给卡片。ico/cur 不在这里——image 包兜底解。
/// 解析失败返回 null，管线落骨架+回退图标，不冒充。
Future<RasterImage?> rasterizeImage(Uint8List bytes,
    {required String mime, required bool vector}) async {
  if (!vector || bytes.isEmpty) return null;
  try {
    final text = utf8.decode(gunzipIfNeeded(bytes), allowMalformed: true);
    final info = await vg.loadPicture(SvgStringLoader(text), null);
    final size = info.size;
    if (size.width <= 0 || size.height <= 0) {
      info.picture.dispose();
      return null;
    }
    const edge = 512.0;
    final scale = edge /
        (size.width > size.height ? size.width : size.height);
    final tw = math.max(1, (size.width * scale).round());
    final th = math.max(1, (size.height * scale).round());
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.scale(scale);
    canvas.drawPicture(info.picture);
    final picture = recorder.endRecording();
    final image = await picture.toImage(tw, th);
    picture.dispose();
    info.picture.dispose();
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    final raw =
        await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    image.dispose();
    if (data == null) return null;
    return RasterImage(
      png: data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      width: size.width.round(),
      height: size.height.round(),
      sample: raw?.buffer
          .asUint8List(raw.offsetInBytes, raw.lengthInBytes),
      sampleW: tw,
      sampleH: th,
    );
  } catch (_) {
    return null;
  }
}

/// 视频取帧：ffmpeg 子进程。
///
/// 桌面侧此前一直是 `return null`，于是视频卡永远只有占位、底部胶片条永远空白
/// —— 不是"慢"，而是这条路径根本没实现。这里补上：`ffprobe` 读一次宽高与时长，
/// 之后每次取帧起一次 `ffmpeg`，一帧一进程。
///
/// 为什么不走 `media_kit`：它已经在依赖里，但 `Player` 是播放器不是取帧器，
/// 拿单帧要走 `screenshot()`，必须先把画面渲染起来并等首帧回调，重（要建渲染
/// 上下文、要走 vsync），一次性取帧用不上。ffmpeg 一次调用就是一次纯解码，
/// 不碰 GPU、不影响主进程帧率。
Future<VideoSampler?> openVideoPath(String path) async => _FfmpegSampler.open(path);

/// 原接口保留给"只给 URL"的调用方（Web 侧语义），桌面拿到的是本机文件路径，
/// 走 [openVideoPath]；这里能读出路径就转过去，读不出就降级。
Future<VideoSampler?> openVideo(String url) async {
  final path = _pathOfFileUrl(url);
  return path == null ? null : _FfmpegSampler.open(path);
}

/// `http://127.0.0.1:8790/file?path=<encoded>` → 本机路径。
String? _pathOfFileUrl(String url) {
  try {
    final uri = Uri.parse(url);
    final p = uri.queryParameters['path'] ?? uri.queryParameters['p'];
    if (p != null && p.isNotEmpty) return p;
  } catch (_) {}
  return null;
}

/// 探测闸门：同一时刻只允许一个 ffprobe 在跑。
///
/// 2026-12-26（S6 卡顿）：分组/排序一切换，一次涌入多个视频文件，每个都要先
/// `ffprobe` 探宽高、再起 `ffmpeg` 取帧；几路一起上会把 CPU 抢满，UI isolate
/// 被饿住。现场日志 `STALL 676ms` / `UISTALL late=527ms` / `VSAMP open 682ms`
/// 三条对在同一时刻。缩略图的排队与抢占顺序不动（滚动到哪、视口里的图先出），
/// 这里只给「探测」和「取帧」各加一个并发上限：探测 1 路、取帧 2 路。
Future<void> _probeGate = Future<void>.value();

Future<T> _serialProbe<T>(Future<T> Function() body) async {
  final prev = _probeGate;
  final gate = Completer<void>();
  _probeGate = gate.future;
  try {
    await prev;
    return await body();
  } finally {
    gate.complete();
  }
}

int _extractRunning = 0;
final List<Completer<void>> _extractWaiters = <Completer<void>>[];

Future<T> _withExtractSlot<T>(Future<T> Function() body) async {
  while (_extractRunning >= 2) {
    final waiter = Completer<void>();
    _extractWaiters.add(waiter);
    await waiter.future;
  }
  _extractRunning++;
  try {
    return await body();
  } finally {
    _extractRunning--;
    if (_extractWaiters.isNotEmpty) _extractWaiters.removeAt(0).complete();
  }
}

class _FfmpegSampler implements VideoSampler {
  _FfmpegSampler(this.path, this._ffmpeg, this.width, this.height, this.duration);

  final String path;
  final String _ffmpeg;

  @override
  final int width;
  @override
  final int height;
  @override
  final double duration;

  @override
  /// 浏览器取帧不花钱（同一个 `<video>` 反复 seek），候选给足。
  @override
  int get analysisSamples => 3;

  /// ffmpeg 的 `thumbnail` 滤镜在内部比较候选帧，管线不用自己打分。
  @override
  bool get picksOwnCover => true;

  static String? _ffCache;
  static bool _probed = false;

  /// ffmpeg 位置：PATH 优先，其次 WinGet 的转发目录，再次常见安装位。
  static String? _find(String exe) {
    final local = Platform.environment['LOCALAPPDATA'];
    final candidates = <String>[
      exe,
      if (local != null) '$local\\Microsoft\\WinGet\\Links\\$exe.exe',
      'C:\\ffmpeg\\bin\\$exe.exe',
      'C:\\Program Files\\ffmpeg\\bin\\$exe.exe',
    ];
    for (final c in candidates) {
      if (!c.contains('\\') && !c.contains('/')) return c; // 交给 PATH
      if (File(c).existsSync()) return c;
    }
    return null;
  }

  static Future<VideoSampler?> open(String path) =>
      _serialProbe(() => _openNow(path));

  static Future<VideoSampler?> _openNow(String path) async {
    if (!_probed) {
      _probed = true;
      _ffCache = _find('ffmpeg');
    }
    final ff = _ffCache;
    if (ff == null) return null;
    if (!File(path).existsSync()) return null;

    final sw = Stopwatch()..start();
    var w = 0;
    var h = 0;
    var dur = 0.0;
    try {
      final r = await Process.run(
        _find('ffprobe') ?? 'ffprobe',
        [
          '-v', 'error',
          '-select_streams', 'v:0',
          '-show_entries', 'stream=width,height:format=duration',
          '-of', 'json',
          path,
        ],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      ).timeout(const Duration(seconds: 15));
      final json = jsonDecode(r.stdout as String) as Map<String, dynamic>;
      final streams = (json['streams'] as List?) ?? const [];
      if (streams.isNotEmpty) {
        final s = streams.first as Map<String, dynamic>;
        w = (s['width'] as num?)?.toInt() ?? 0;
        h = (s['height'] as num?)?.toInt() ?? 0;
      }
      final fmt = json['format'] as Map<String, dynamic>?;
      final d = double.tryParse('${fmt?['duration'] ?? ''}') ?? 0;
      if (d.isFinite && d > 0) dur = d;
    } catch (_) {
      return null;
    }
    if (w <= 0 || h <= 0) return null;
    if (traceEnabled) traceLog('VSAMP open ${sw.elapsedMilliseconds}ms ${w}x$h d=${dur.toStringAsFixed(2)}');
    return _FfmpegSampler(path, ff, w, h, dur);
  }

  Future<Uint8List?> _run(List<String> args) =>
      _withExtractSlot(() => _runNow(args));

  Future<Uint8List?> _runNow(List<String> args) async {
    final sw = Stopwatch()..start();
    Process? p;
    try {
      // 抽帧只是为了一张缩略图，不该按「全部核心」并行解码：ffmpeg 默认会用满
      // 所有线程，进页时和 UI 线程抢 CPU，实测封面那一次 `THUMB video mp4 666ms`
      // 紧跟着就是一帧 `wait=487ms`（F4 进页构建 495ms > 400ms 的唯一来源）。
      // 限成 2 线程后单张封面略慢几十毫秒，但整机不再被抽帧顶住。
      // `-filter_threads` 是全局选项，`-threads` 是输入选项，两者都必须在 `-i` 之前。
      // `Process.start` 的 stdout 是原始字节流（无编码参数），正好直接收 JPEG/RGBA。
      p = await Process.start(_ffmpeg, ['-threads', '2', '-filter_threads', '2', ...args]);
      final chunks = <int>[];
      final done = p.stdout.listen(chunks.addAll).asFuture<void>();
      await done.timeout(const Duration(seconds: 25));
      await p.exitCode.timeout(const Duration(seconds: 5), onTimeout: () {
        p?.kill();
        return -1;
      });
      if (chunks.isEmpty) return null;
      if (traceEnabled) {
        traceLog('VSAMP run ${sw.elapsedMilliseconds}ms out=${chunks.length}B'
            ' ${args.contains('-pix_fmt') ? 'rgba' : 'jpeg'}');
      }
      return Uint8List.fromList(chunks);
    } catch (_) {
      p?.kill();
      return null;
    } finally {
      p?.stdin.close().catchError((_) {});
    }
  }

  @override
  Future<Uint8List?> frameRgba(double seconds, int size) {
    final t = _stamp(seconds);
    return _run([
      '-v', 'error',
      // `-ss` 放在 `-i` 之前：按关键帧快速定位，不把前面整段解一遍。
      '-ss', t, '-i', path,
      '-frames:v', '1',
      // 等比缩进正方形再补黑边：打分器（cover.dart）按 size×size 读像素。
      '-vf', 'scale=$size:$size:force_original_aspect_ratio=decrease,'
          'pad=$size:$size:(ow-iw)/2:(oh-ih)/2:color=black',
      '-pix_fmt', 'rgba',
      '-f', 'rawvideo',
      '-',
    ]);
  }

  @override
  Future<Uint8List?> coverJpeg(double seconds, int width, int height, {double quality = 0.82}) {
    final q = (31 - (quality * 31).round()).clamp(2, 31);
    final edge = 'scale=$width:$height:force_original_aspect_ratio=decrease';
    // 负数 = "自己挑代表帧"：从 8% 处开始，让 `thumbnail` 在随后的一小段里
    // 挑一帧最有代表性的（躲开纯黑开场、标题卡），仍然只解一小段因此很快。
    if (seconds < 0) {
      final from = duration > 0
          ? (duration * 0.08).clamp(0.0, math.max(0.0, duration - 1.0))
          : 0.0;
      return _run([
        '-v', 'error',
        '-ss', from.toStringAsFixed(3), '-i', path,
        '-frames:v', '1',
        '-vf', 'thumbnail=60,$edge',
        '-q:v', '$q',
        '-f', 'mjpeg',
        '-',
      ]);
    }
    final t = _stamp(seconds);
    return _run([
      '-v', 'error',
      '-ss', t, '-i', path,
      '-frames:v', '1',
      '-vf', edge,
      '-q:v', '$q',
      '-f', 'mjpeg',
      '-',
    ]);
  }

  String _stamp(double seconds) {
    var t = seconds;
    if (!t.isFinite || t < 0) t = 0;
    if (duration > 0) t = t.clamp(0, math.max(0, duration - 0.15));
    return t.toStringAsFixed(3);
  }

  @override
  Future<void> dispose() async {}
}

/// 音频时长：桌面端不需要单独读——索引服务已经在 `/api/index` 里给了 `au.d`。
Future<double?> audioDurationOf(String url) async => null;

/// 音频采样：需要解码后端。
///
/// 桌面端的波形来自索引侧的 `au.wv`（目前 WAV 才有），所以这里返回 null
/// 不会让波形消失，只是 MP3/FLAC 暂时没有真实包络。
Future<List<double>?> audioSamples(Uint8List bytes, {int maxSamples = 200000}) async => null;

/// PDF 首页渲染：走随包分发的 pdfium（与影幕阅读同一条链，worker isolate
/// 渲染，不占 UI 线程）。此前这里是 `return null` 的空桩——影幕能读 PDF，
/// 卡片却永远拿不到首页图（2026-12-28 用户实测）。本地文件优先传 [path]，
/// 大 PDF 不整份读进内存；pdfium 不在/解析失败返回 null，上层落软件图标档。
Future<PageRender?> renderPdfPage(Uint8List? bytes, {String? path}) async {
  if (!pdfAvailable) return null;
  if ((path == null || path.isEmpty) && (bytes == null || bytes.isEmpty)) {
    return null;
  }
  PdfDoc? doc;
  try {
    doc = await openPdf(path: path, bytes: bytes);
    if (doc == null || doc.info.pageCount <= 0) return null;
    final bmp = await doc.renderPage(0, width: 480);
    if (bmp == null) return null;
    final completer = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      bmp.rgba,
      bmp.width,
      bmp.height,
      ui.PixelFormat.rgba8888,
      completer.complete,
    );
    final image = await completer.future;
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) return null;
      return PageRender(
        png: data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        width: bmp.width.toDouble(),
        height: bmp.height.toDouble(),
      );
    } finally {
      image.dispose();
    }
  } catch (_) {
    return null;
  } finally {
    doc?.dispose();
  }
}