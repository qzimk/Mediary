// MED-IARY CONTRACT
// 职责：内嵌预览提取（缩略图生成规则第一档，2026-12-28 业主定）。
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 内嵌预览提取（缩略图生成规则第一档，2026-12-28 业主定）。
///
/// 规则：文档 / 设计稿 / 工程文件，能生成缩略图（视觉稿）就生成；
/// 不能生成的，取能打开它的软件的图标（第二档，见服务端 `/api/appicon`）。
///
/// 这里只做「文件自己带着一张图」的格式：不渲染、不猜测——
/// * PSD/PSB：Image Resources 里的 Thumbnail 资源（0x040C，JPEG 合成图）；
/// * zip 容器（Sketch / XD / Krita / Procreate / Office / ODF / EPUB /
///   Keynote / Figma）：包内作者工具写好的 preview 图；
/// * Blender：文件头附近的 REND 块缩略图（128×128 RGBA）。
/// AI 若是 PDF 兼容格式，由缩略图管线走 PDF 首页渲染，不在这里。
/// 其余格式（CLIP / XCF / SAI / Affinity / CDR / INDD / DWG / 工程文件…）
/// 没有可无损取出的内嵌图，一律落第二档软件图标，不编造画面。
library;

import 'dart:typed_data';

import 'zip.dart';

/// 能尝试提取内嵌预览的扩展名。管线据此决定要不要读文件字节。
const Set<String> kEmbeddedPreviewExts = {
  // 设计稿
  'psd', 'psb', 'sketch', 'xd', 'kra', 'procreate', 'fig',
  // 矢量/导图 zip 容器（2027-01-01）：Visio/XMind/ODG 包内
  // thumbnail、OpenRaster mergedimage，取不到落骨架+回退图标。
  'vsdx', 'vssx', 'vstx', 'xmind', 'odg', 'otg', 'ora',
  // 文档（Office / ODF / EPUB / iWork 都是 zip 包，包里常带 thumbnail）
  'docx', 'xlsx', 'pptx', 'ppsx', 'odt', 'ods', 'odp', 'epub', 'key',
  // 工程 / 模型
  'blend',
};

/// zip 容器里内嵌预览的候选路径，按可信度排序。
const Map<String, List<String>> _zipPreviewNames = {
  'sketch': ['previews/preview.png'],
  'xd': ['preview.png', 'renditions/preview.png'],
  'kra': ['mergedimage.png', 'preview.png'],
  'procreate': ['QuickLook/Thumbnail.png', 'QuickLook/Preview.png'],
  'fig': ['thumbnail.png', 'preview.png'],
  'xmind': ['Thumbnails/thumbnail.png'],
  'ora': ['mergedimage.png'],
  'epub': [
    'OEBPS/cover.jpg', 'OEBPS/cover.png', 'cover.jpg', 'cover.png',
    'images/cover.jpg', 'images/cover.png',
  ],
};

const List<String> _genericZipPreviewNames = [
  'docProps/thumbnail.jpeg',
  'docProps/thumbnail.jpg',
  'docProps/thumbnail.png',
  'Thumbnails/thumbnail.png',
  'preview.jpg',
  'preview.png',
  'QuickLook/Thumbnail.jpg',
  'QuickLook/Thumbnail.png',
];

/// 一份提取结果。[bytes] 是可直接解码的图片字节（JPEG/PNG/BMP）。
class EmbeddedPreview {
  const EmbeddedPreview(this.bytes, {this.width, this.height});
  final Uint8List bytes;
  final int? width;
  final int? height;
}

/// 同步提取（zip 的 deflate 条目除外，见 [embeddedPreviewEntry]）。
///
/// PSD / Blender 的预览都在文件前部，调用方可以只喂前缀字节；
/// zip 容器必须喂完整文件（中央目录在尾部）。
EmbeddedPreview? extractEmbeddedPreview(String ext, Uint8List bytes) {
  switch (ext.toLowerCase()) {
    case 'psd':
    case 'psb':
      return _psdThumbnail(bytes);
    case 'blend':
      return _blendThumbnail(bytes);
    default:
      return null;
  }
}

/// zip 容器：先定位预览条目，调用方负责 inflate 后再校验图片签名。
ZipEntry? embeddedPreviewEntry(String ext, Uint8List bytes) {
  final names = <String>[
    ...?_zipPreviewNames[ext.toLowerCase()],
    ..._genericZipPreviewNames,
  ];
  return zipFind(bytes, names);
}

bool isZipPreviewExt(String ext) =>
    kEmbeddedPreviewExts.contains(ext.toLowerCase()) &&
    ext.toLowerCase() != 'psd' &&
    ext.toLowerCase() != 'psb' &&
    ext.toLowerCase() != 'blend';

/* ---------------- PSD / PSB ---------------- */

/// PSD 文件头 26 字节，之后依次是 Color Mode Data 与 Image Resources，
/// 两段都带 4 字节大端长度。Thumbnail 资源 id 0x040C（新）/ 0x0409（旧），
/// 数据头 28 字节（宽高、行字节、总大小、压缩后大小、位深、平面数），
/// 之后就是一整张 JPEG 合成图——这正是 Photoshop 自己在文件对话框里
/// 显示的那张，不需要解图层。
EmbeddedPreview? _psdThumbnail(Uint8List b) {
  if (b.length < 34) return null;
  // '8BPS' + version 1 (PSD) / 2 (PSB)
  if (b[0] != 0x38 || b[1] != 0x42 || b[2] != 0x50 || b[3] != 0x53) return null;
  final bd = ByteData.sublistView(b);
  final version = bd.getUint16(4, Endian.big);
  if (version != 1 && version != 2) return null;
  var p = 26;
  // Color Mode Data
  if (p + 4 > b.length) return null;
  p += 4 + bd.getUint32(p, Endian.big);
  // Image Resources 总长度
  if (p + 4 > b.length) return null;
  final resLen = bd.getUint32(p, Endian.big);
  p += 4;
  final resEnd = (p + resLen).clamp(0, b.length);
  while (p + 12 <= resEnd) {
    // '8BIM' + uint16 id + Pascal 名（偶数对齐）+ uint32 数据长（偶数对齐）
    if (b[p] != 0x38 || b[p + 1] != 0x42 || b[p + 2] != 0x49 || b[p + 3] != 0x4D) {
      return null;
    }
    final id = bd.getUint16(p + 4, Endian.big);
    var q = p + 6;
    final nameLen = b[q];
    q += 1 + nameLen;
    if ((nameLen + 1).isOdd) q++; // 名字段总长对齐到偶数
    if (q + 4 > resEnd) return null;
    final dataLen = bd.getUint32(q, Endian.big);
    q += 4;
    if ((id == 0x040C || id == 0x0409) && dataLen > 28 && q + dataLen <= b.length) {
      final w = bd.getUint32(q, Endian.big);
      final h = bd.getUint32(q + 4, Endian.big);
      final jpeg = b.sublist(q + 28, q + dataLen);
      if (jpeg.length > 3 && jpeg[0] == 0xFF && jpeg[1] == 0xD8) {
        return EmbeddedPreview(jpeg,
            width: w > 0 ? w : null, height: h > 0 ? h : null);
      }
      return null;
    }
    q += dataLen;
    if (dataLen.isOdd) q++;
    p = q;
  }
  return null;
}

/* ---------------- Blender ---------------- */

/// .blend 头 12 字节（'BLENDER' + 指针宽 + 端序 + 版本），之后是块链：
/// 每块 4 字节码 + 4/8 字节长 + 指针 + SDNAnr + 计数。
/// REND 块里存着保存时的缩略图：宽、高各 int32，随后 RGBA 像素。
/// 像素转成 32 位 BMP 字节交给图片解码器，省得在这里写 PNG 编码。
EmbeddedPreview? _blendThumbnail(Uint8List b) {
  if (b.length < 32) return null;
  const magic = 'BLENDER';
  for (var i = 0; i < 7; i++) {
    if (b[i] != magic.codeUnitAt(i)) return null;
  }
  final ptr64 = b[7] == 0x2D; // '-' = 64 位指针，'_' = 32 位
  final little = b[8] == 0x76; // 'v' 小端，'V' 大端
  final endian = little ? Endian.little : Endian.big;
  final bd = ByteData.sublistView(b);
  final headerLen = 4 + 4 + (ptr64 ? 8 : 4) + 4 + 4;
  var p = 12;
  // REND 在文件最前面几块里；扫过 64 块还没见到就放弃，不整文件走链。
  for (var block = 0; block < 64 && p + headerLen <= b.length; block++) {
    final code = String.fromCharCodes(b.sublist(p, p + 4));
    final len = bd.getUint32(p + 4, endian);
    final dataAt = p + headerLen;
    if (code == 'REND') {
      if (len < 8 || dataAt + len > b.length) return null;
      final w = bd.getInt32(dataAt, endian);
      final h = bd.getInt32(dataAt + 4, endian);
      if (w <= 0 || h <= 0 || w > 1024 || h > 1024) return null;
      final px = dataAt + 8;
      if (px + w * h * 4 > b.length) return null;
      return EmbeddedPreview(_rgbaToBmp(b, px, w, h), width: w, height: h);
    }
    if (code == 'ENDB') return null;
    p = dataAt + len;
  }
  return null;
}

/// RGBA（自上而下）→ 32 位 BMP（自下而上，BGRA）。
Uint8List _rgbaToBmp(Uint8List src, int offset, int w, int h) {
  final rowBytes = w * 4;
  final fileSize = 54 + rowBytes * h;
  final out = Uint8List(fileSize);
  final bd = ByteData.sublistView(out);
  out[0] = 0x42; // B
  out[1] = 0x4D; // M
  bd.setUint32(2, fileSize, Endian.little);
  bd.setUint32(10, 54, Endian.little);
  bd.setUint32(14, 40, Endian.little);
  bd.setInt32(18, w, Endian.little);
  bd.setInt32(22, h, Endian.little);
  bd.setUint16(26, 1, Endian.little);
  bd.setUint16(28, 32, Endian.little);
  bd.setUint32(34, rowBytes * h, Endian.little);
  for (var y = 0; y < h; y++) {
    final srcRow = offset + (h - 1 - y) * rowBytes;
    final dstRow = 54 + y * rowBytes;
    for (var x = 0; x < w; x++) {
      final s = srcRow + x * 4;
      final d = dstRow + x * 4;
      out[d] = src[s + 2];
      out[d + 1] = src[s + 1];
      out[d + 2] = src[s];
      out[d + 3] = src[s + 3];
    }
  }
  return out;
}
