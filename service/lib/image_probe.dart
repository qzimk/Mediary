// MED-IARY CONTRACT
// 职责：提取图片尺寸、主色与封面信息，隔离坏图。
// 边界：保持服务接口向后兼容；重 I/O 与解码通过 isolate/批处理隔离。
// 红线：尺寸探测不得无意解码整图；坏图必须局部失败并保留其余索引结果。
// 回归：dart analyze；dart test；改动接口时补对应协议/探针回归用例。
// END CONTRACT

/// 图片「看一眼」就能拿到的东西：尺寸、总色、明度、dHash。
///
/// 为什么放在索引服务里而不是前端：这些值一旦算出来就是**可搜索的元数据**
/// （1920×1080、竖构图、偏暖、和谁重复），必须和文件一起进索引、随缓存落盘，
/// 不能等用户滑到那张卡、缩略图解出来才顺手算——那样只有「看过的图」有数据，
/// 搜索结果会随浏览历史漂移，这在逻辑上就不成立。
///
/// 解码用 `package:image`（纯 Dart，能 `dart compile exe` 出单文件，跨三平台
/// 不需要原生库）。这是索引服务第一次引第三方依赖，代价换来的是图片理解能力。
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

class ImageMeta {
  const ImageMeta({
    required this.width,
    required this.height,
    required this.dHash,
    required this.centerHash,
    required this.r,
    required this.g,
    required this.b,
    required this.luma,
  });

  /// 只知道尺寸时用这个：超大图（>4000 万像素）只读头、不做完整解码。
  const ImageMeta.dimensionsOnly(int w, int h)
      : width = w,
        height = h,
        dHash = null,
        centerHash = null,
        r = null,
        g = null,
        b = null,
        luma = null;

  /// 解码后的真实像素尺寸（已按 EXIF 方向摆正；只读头的大图未摆正）。
  final int width;
  final int height;

  /// 64 位差异哈希。同图不同尺寸/压缩几乎相同，汉明距离 ≤ 6 视为重复。
  /// null = 这张图只做了尺寸探测，没有算哈希。
  final int? dHash;

  /// 只取画面中央 60% 再算一次的 dHash。
  ///
  /// 为什么需要它：9×8 的全幅哈希对「同一种界面的两张截图」几乎无差别——
  /// 边框、工具栏、留白占了大半个画面，两次截图真正不同的那一小块被平均掉了。
  /// 实测两张不同日期的截图 dHash 距离可以是 0。中央裁切后，差别落在哈希里。
  final int? centerHash;

  /// 平均色（0..255）。比「主色」稳定，且足够回答「偏暖/偏冷/近乎黑白」。
  final int? r;
  final int? g;
  final int? b;

  /// 感知明度 0..1。
  final double? luma;

  bool get hashed => dHash != null && centerHash != null;

  /// 落盘格式：16 位十六进制。存字符串而不是整数，是因为前端 dart2js 的 int
  /// 只有 53 位有效，64 位哈希会被悄悄截断，同一张图两端会算出不同的值。
  ///
  /// 注意不能写 `toUnsigned(64)`：位宽 64 的掩码就是全 1，负数原样返回，
  /// 结果会变成 `-7000...` 这种 15 位带符号串，两边解析必炸。手工拆高低 32 位。
  String? get dHashHex => _hex64(dHash);

  String? get centerHashHex => _hex64(centerHash);

  static String? _hex64(int? v) {
    if (v == null) return null;
    final hi = (v >> 32).toUnsigned(32).toRadixString(16).padLeft(8, '0');
    final lo = (v & 0xFFFFFFFF).toRadixString(16).padLeft(8, '0');
    return '$hi$lo';
  }

  int? get rgb24 => (r == null || g == null || b == null) ? null : ((r! << 16) | (g! << 8) | b!);

  /// 明度放大成 0..100 的整数，索引里省一档精度。
  int? get luma100 => luma == null ? null : (luma! * 100).round();

  bool get isPortrait => height > width;
  bool get isLandscape => width > height;
  bool get isSquare => width == height;
  double get aspect => height == 0 ? 1 : width / height;

  /// 近乎黑白：三通道极差很小。
  bool get isGray {
    if (r == null || g == null || b == null) return false;
    final mx = math.max(r!, math.max(g!, b!));
    final mn = math.min(r!, math.min(g!, b!));
    return mx - mn <= 12;
  }

  /// 偏暖 / 偏冷，按 R 与 B 的差额判，绿通道权重低。
  int? get warmth => (r == null || b == null) ? null : (r! - b!);
}

/// 能解码的扩展名。HEIC/AVIF 暂不在内（`package:image` 不认）。
const Set<String> kProbeExts = {
  'jpg', 'jpeg', 'jpe', 'jfif', 'png', 'apng', 'webp', 'gif', 'bmp', 'dib',
  'tif', 'tiff', 'ico', 'cur', 'tga', 'icb', 'vda', 'pnm', 'pbm', 'pgm',
  'ppm', 'exr', 'pvr',
};

/// 超过这个体积不读：本机索引里 >48MB 的图基本是拼接大图或原始素材，
/// 解码一次要几百毫秒，性价比极低。
const int kProbeMaxBytes = 48 * 1024 * 1024;

/// 完整解码的像素上限（约 4000 万，即 6000×6000 量级）。
///
/// 这是本机实测出来的分界：2048×2048 的贴图解码 0.3s 左右，8192×8192 的要
/// 4–8 秒——Maya 素材库里成百上千张 8192 贴图，全算下去扫描会从 3 分钟变成
/// 几小时。超限的图只读头拿尺寸（20ms），仍然可以被 `w>4000`、`横竖` 搜到。
const int kProbeMaxPixels = 40 * 1000 * 1000;

ImageMeta? probeImage(String path, {int size = 0}) {
  if (size > kProbeMaxBytes) return null;
  Uint8List bytes;
  try {
    bytes = File(path).readAsBytesSync();
  } on FileSystemException {
    return null;
  }
  if (bytes.length < 64) return null;

  // 先只问尺寸。`startDecode` 只读文件头，8192×8192 的 TIFF 也只要 20ms 出头，
  // 而完整解码同一张要 4–8 秒。尺寸本身就是可搜索的元数据（`w>4000`、
  // `8192x8192`、横竖构图），所以「大图只记尺寸、不算哈希」不是放弃，
  // 是把预算花在该花的地方：几十万像素的贴图不是照片，也没有重复照片要找。
  img.DecodeInfo? info;
  try {
    info = img.findDecoderForData(bytes)?.startDecode(bytes);
  } catch (_) {
    info = null;
  }
  final pw = info?.width ?? 0;
  final ph = info?.height ?? 0;
  if (pw > 0 && ph > 0 && pw * ph > kProbeMaxPixels) {
    return ImageMeta.dimensionsOnly(pw, ph);
  }

  img.Image? decoded;
  try {
    decoded = img.decodeImage(bytes);
  } catch (_) {
    return null;
  }
  if (decoded == null || decoded.width == 0 || decoded.height == 0) {
    return pw > 0 && ph > 0 ? ImageMeta.dimensionsOnly(pw, ph) : null;
  }
  var pic = decoded;

  // 手机照片大量是「像素横着存、EXIF 说转 90°」。不摆正的话，同一张照片
  // 摆正前后的 dHash 完全是两个值，重复检测会漏。
  try {
    pic = img.bakeOrientation(pic);
  } catch (_) {
    // 没有方向信息或数据有损：按原样算，不因此丢掉尺寸。
  }

  // 9×8 → 8 个水平梯度 → 64 位。插值用 average：缩小 200 倍时
  // 最近邻会丢掉细小结构，average 得到的才是「这张图长什么样」。
  final small = img.copyResize(
    pic,
    width: 9,
    height: 8,
    interpolation: img.Interpolation.average,
  );

  var hash = 0;
  var bit = 0;
  var sumR = 0, sumG = 0, sumB = 0;
  for (var y = 0; y < 8; y++) {
    for (var x = 0; x < 8; x++) {
      final a = small.getPixel(x, y);
      final b = small.getPixel(x + 1, y);
      // 亮度用 Rec.601 权重：与人眼对绿更敏感一致。
      final la = 0.299 * a.r + 0.587 * a.g + 0.114 * a.b;
      final lb = 0.299 * b.r + 0.587 * b.g + 0.114 * b.b;
      if (la > lb) hash |= (1 << bit);
      bit++;
    }
    for (var x = 0; x < 9; x++) {
      final p = small.getPixel(x, y);
      sumR += p.r.toInt();
      sumG += p.g.toInt();
      sumB += p.b.toInt();
    }
  }
  const n = 72;
  final ar = (sumR / n).round();
  final ag = (sumG / n).round();
  final ab = (sumB / n).round();
  final luma = (0.299 * ar + 0.587 * ag + 0.114 * ab) / 255.0;

  // 中央 60% 再算一次。真副本（缩放 / 重新压缩）两次哈希都很近；而两张
  // 同分辨率的不同截图，全幅距离常常是 0，只有中央这块能把它们分开。
  var centerHash = hash;
  try {
    final cw = (pic.width * 0.6).round().clamp(4, pic.width);
    final ch = (pic.height * 0.6).round().clamp(4, pic.height);
    final crop = img.copyCrop(
      pic,
      x: (pic.width - cw) ~/ 2,
      y: (pic.height - ch) ~/ 2,
      width: cw,
      height: ch,
    );
    final csmall = img.copyResize(crop, width: 9, height: 8, interpolation: img.Interpolation.average);
    var chash = 0;
    var cbit = 0;
    for (var y = 0; y < 8; y++) {
      for (var x = 0; x < 8; x++) {
        final a = csmall.getPixel(x, y);
        final b = csmall.getPixel(x + 1, y);
        final la = 0.299 * a.r + 0.587 * a.g + 0.114 * a.b;
        final lb = 0.299 * b.r + 0.587 * b.g + 0.114 * b.b;
        if (la > lb) chash |= (1 << cbit);
        cbit++;
      }
    }
    centerHash = chash;
  } catch (_) {
    // 裁切失败（极小图）：退回全幅哈希，至少不会失去判重能力。
  }

  return ImageMeta(
    width: pic.width,
    height: pic.height,
    dHash: hash,
    centerHash: centerHash,
    r: ar,
    g: ag,
    b: ab,
    luma: luma,
  );
}
/// 两个 dHash 的汉明距离。
int hamming(int a, int b) => (a ^ b).bitCount;

extension on int {
  int get bitCount {
    var v = this;
    var c = 0;
    while (v != 0) {
      c += v & 1;
      v >>= 1;
    }
    return c;
  }
}