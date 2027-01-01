// MED-IARY CONTRACT
// 职责：元数据所在的「段」在哪里 —— 只定位，不复制。
// 边界：只修改本文件职责内逻辑；跨文件行为变化须同步调用方、实现与测试。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 元数据所在的「段」在哪里 —— 只定位，不复制。
///
/// 为什么要有这一层：写入元数据最怕的不是写错字段，而是**写完之后没法原样
/// 退回去**。要让「撤销」是字节级的，就必须先知道「这个文件的元数据占哪几个
/// 字节区间、图像数据从哪里开始」。图像数据一旦被重写一次，就再也回不到
/// 原始字节了，所以这里的每一行都在守一条线：**只碰元数据区，绝不碰内容区**。
///
/// 各类容器的元数据天然分成两种形态：
///   · 连续块：JPEG 的 APPn/COM 区（SOI 之后到 SOS 之前）、MP3 的 ID3v2 tag
///     （文件开头一整块）。备份 = 抄这一段，还原 = 换这一段。
///   · 散块：PNG 的 tEXt/eXIf/iTXt、FLAC 的 VORBIS_COMMENT/PICTURE，分散在
///     文件不同位置。备份 = 逐块抄，还原 = 删掉同类再插回。
///
/// HEIC/M4A/TIFF 的元数据靠 box/IFD 之间的绝对偏移互相引用，切一段就会连带
/// 打断别的结构，所以这三个格式退化成「整文件备份」——宁可占空间，也不要
/// 造出一个"元数据对了、图打不开"的文件。
library;

import 'dart:io';
import 'dart:typed_data';

/// 能被读取（部分也能写入）元数据的容器格式。
///
/// [mp4] 目前只读：视频容器的元数据 box 与索引偏移互相咬合，写入要先证明
/// 「改完还能正常播放」，这一轮只把值读出来显示。
enum MetaFormat { jpeg, png, mp3, flac, m4a, heic, tiff, mp4, unknown }

extension MetaFormatLabel on MetaFormat {
  String get label => switch (this) {
        MetaFormat.jpeg => 'JPEG',
        MetaFormat.png => 'PNG',
        MetaFormat.mp3 => 'MP3',
        MetaFormat.flac => 'FLAC',
        MetaFormat.m4a => 'M4A',
        MetaFormat.heic => 'HEIC',
        MetaFormat.tiff => 'TIFF',
        MetaFormat.mp4 => 'MP4',
        MetaFormat.unknown => '未知',
      };

  /// 这份格式到底能不能写。理由写在 [unsupportedReason] 里，界面直接用。
  bool get writable =>
      this != MetaFormat.unknown &&
      this != MetaFormat.tiff &&
      this != MetaFormat.mp4;
}

/// 按文件名猜容器格式。
///
/// 只给界面用（决定这一栏显示哪些字段），判断要不要写、怎么写一律以文件头
/// 为准（[sniffFormat]）——改名的 `.png` 里装着 GIF 这种事在媒体库里很常见，
/// 扩展名只够用来决定"先把哪些格子画出来"。
MetaFormat formatOfName(String name) {
  final dot = name.lastIndexOf('.');
  // dot == 0 是 `.gitignore` 这种：整个名字就是名字，没有扩展名。
  if (dot <= 0 || dot == name.length - 1) return MetaFormat.unknown;
  return switch (name.substring(dot + 1).toLowerCase()) {
    'jpg' || 'jpeg' || 'jpe' => MetaFormat.jpeg,
    'png' => MetaFormat.png,
    'heic' || 'heif' => MetaFormat.heic,
    'tif' || 'tiff' => MetaFormat.tiff,
    'mp3' => MetaFormat.mp3,
    'flac' => MetaFormat.flac,
    // MP4 容器家族同 box 结构（2027-01-01 全系统审计）：此前只有
    // m4a/mp4/m4v/mov，m4b 有声书等信息栏无字段可改。
    'm4a' || 'm4b' || 'm4p' || 'm4r' || 'f4a' || 'f4b' || 'alac' =>
      MetaFormat.m4a,
    'mp4' || 'm4v' || 'mov' || 'qt' || '3gp' || '3g2' || 'f4v' || 'f4p' ||
            'insv' || 'lrv' || '360' =>
      MetaFormat.mp4,
    _ => MetaFormat.unknown,
  };
}

/// TIFF 暂时只读不写。
///
/// 不是因为 exiftool 做不到，而是因为 TIFF 的每一个 IFD 条目都用**绝对文件
/// 偏移**指向数据块，包括它自己不认识的自定义 tag。写进去一点东西就要重排
/// 偏移，别人写在我们不认识的 tag 里的偏移就会失效——照片打不开、扫描件
/// 只剩一条白边，都是这么来的。等有了明确的验证手段再放开。
String? unsupportedReason(MetaFormat f) => switch (f) {
      MetaFormat.tiff => 'TIFF 的偏移结构太脆，暂不支持写入（可以先读、不能改）',
      MetaFormat.mp4 => '视频元数据暂时只读（表格里能看，不能改）',
      MetaFormat.unknown => '不认识的格式，没有可改的元数据段',
      _ => null,
    };

/// 快照形态。
enum SnapshotKind {
  /// 文件头里一段连续字节（JPEG 的 APPn 区、MP3 的 ID3v2）。
  contiguous,

  /// 散落的独立块（PNG chunk、FLAC metadata block）。
  chunks,

  /// 段切不安全，整文件备份（HEIC / M4A）。
  wholeFile,
}

/// 一个块的位置。`offset` 是块头在文件里的绝对偏移（JPEG 是 0xFF 那一位）。
class BlockRange {
  const BlockRange(this.offset, this.length, this.label);
  final int offset;
  final int length;
  final String label;

  int get end => offset + length;
  @override
  String toString() => '$label@$offset+$length';
}

/// 扫描结果：元数据区在哪、内容区从哪开始。
class FormatLayout {
  const FormatLayout({
    required this.format,
    required this.kind,
    this.metaStart = 0,
    this.metaEnd = 0,
    this.blocks = const [],
    this.contentStart = 0,
    this.absent = false,
  });

  final MetaFormat format;
  final SnapshotKind kind;

  /// `contiguous` 专用：元数据区间 `[metaStart, metaEnd)`。
  final int metaStart;
  final int metaEnd;

  /// `chunks` 专用：每一块的区间。
  final List<BlockRange> blocks;

  /// 内容区从这里到 EOF 原样搬运（JPEG 是 SOS，MP3/FLAC 是音频帧起点）。
  final int contentStart;

  /// 原始文件里根本没有这段元数据。还原时要把后加的删掉。
  final bool absent;

  int get metaLength => metaEnd - metaStart;
}

/// 段层的错误。`code` 给上层分流用，不要拿 message 做判断。
class MetaError implements Exception {
  MetaError(this.code, this.message);
  final String code;
  final String message;
  @override
  String toString() => 'MetaError($code): $message';
}

const int _kHeadWindow = 1 << 20; // 先读 1MB，绝大多数照片的段区都在里面
const int _kHeadMax = 32 << 20; // 再大就认为不是正常文件

/// 读文件头，够扫描用就行。返回的字节可能比请求的短（文件本身就小）。
Future<Uint8List> _readHead(String path, [int want = _kHeadWindow]) async {
  final raf = await File(path).open();
  try {
    final size = await raf.length();
    final n = want < size ? want : size;
    await raf.setPosition(0);
    return await raf.read(n);
  } finally {
    await raf.close();
  }
}

/// 只看魔数，决定它是谁。扩展名只在魔数说不清时作参考——`.png` 里装着 JPEG
/// 的文件在这个库里并不罕见。
MetaFormat sniffFormat(Uint8List h, [String? name]) {
  bool at(int i, List<int> sig) {
    if (h.length < i + sig.length) return false;
    for (var k = 0; k < sig.length; k++) {
      if (h[i + k] != sig[k]) return false;
    }
    return true;
  }

  if (at(0, const [0xFF, 0xD8, 0xFF])) return MetaFormat.jpeg;
  if (at(0, const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])) {
    return MetaFormat.png;
  }
  if (at(0, const [0x66, 0x4C, 0x61, 0x43])) return MetaFormat.flac; // fLaC
  if (at(0, const [0x49, 0x44, 0x33])) return MetaFormat.mp3; // ID3
  if (h.length > 1 && h[0] == 0xFF && (h[1] & 0xE0) == 0xE0) {
    // MPEG 帧同步（无 ID3 头的裸 mp3）
    return MetaFormat.mp3;
  }
  if (at(0, const [0x49, 0x49, 0x2A, 0x00]) || at(0, const [0x4D, 0x4D, 0x00, 0x2A])) {
    return MetaFormat.tiff;
  }
  if (at(4, const [0x66, 0x74, 0x79, 0x70])) {
    // 扩展名先判视频：MP4/MOV 的 ftyp brand 也常是 `isom`/`mp42`，只看 brand
    // 会把视频认成 M4A，进而拿音频的 tag 去写它。
    final ext = name == null ? '' : name.toLowerCase();
    if (ext.endsWith('.mp4') || ext.endsWith('.m4v') || ext.endsWith('.mov')) {
      return MetaFormat.mp4;
    }
    final brand = h.length >= 12
        ? String.fromCharCodes(h.sublist(8, 12))
        : '';
    if (brand.startsWith('heic') || brand.startsWith('heix') || brand == 'mif1') {
      return MetaFormat.heic;
    }
    if (brand.startsWith('M4A') || brand.startsWith('mp42') || brand == 'isom') {
      return MetaFormat.m4a;
    }
    return MetaFormat.m4a;
  }
  return MetaFormat.unknown;
}

/// 扫描元数据区。只读头部，遇到段区超出窗口会按需放大一次。
Future<FormatLayout> scanLayout(String path) async {
  var head = await _readHead(path);
  var fmt = sniffFormat(head);
  if (fmt == MetaFormat.unknown) {
    return const FormatLayout(
      format: MetaFormat.unknown,
      kind: SnapshotKind.wholeFile,
    );
  }
  var layout = _scan(head, fmt);
  // 段区被窗口截断：把窗口放大到上限再扫一次，不动文件内容。
  if (layout == null) {
    head = await _readHead(path, _kHeadMax);
    layout = _scan(head, fmt);
  }
  if (layout == null) {
    throw MetaError('head-too-large', '元数据段超出 ${_kHeadMax ~/ (1 << 20)}MB，不敢写');
  }
  return layout;
}

FormatLayout? _scan(Uint8List h, MetaFormat fmt) => switch (fmt) {
      MetaFormat.jpeg => _scanJpeg(h),
      MetaFormat.png => _scanPng(h),
      MetaFormat.mp3 => _scanMp3(h),
      MetaFormat.flac => _scanFlac(h),
      MetaFormat.heic || MetaFormat.m4a || MetaFormat.mp4 => FormatLayout(
          format: fmt,
          kind: SnapshotKind.wholeFile,
        ),
      MetaFormat.tiff => FormatLayout(format: fmt, kind: SnapshotKind.wholeFile),
      MetaFormat.unknown => null,
    };

int _be16(Uint8List b, int i) => (b[i] << 8) | b[i + 1];
int _be24(Uint8List b, int i) => (b[i] << 16) | (b[i + 1] << 8) | b[i + 2];
int _be32(Uint8List b, int i) =>
    (b[i] << 24) | (b[i + 1] << 16) | (b[i + 2] << 8) | b[i + 3];

/// JPEG：SOI 之后是一串 `FFxx + 长度` 段，SOS(`FFDA`) 之后就是熵编码图像数据，
/// 再往后不再有任何 APP 段。所以「元数据区」= `[2, SOS)` 这一整段连续字节，
/// 一个区间就能覆盖 Exif / XMP / IPTC / ICC / 厂商私有段，连我们不认识的
/// 段也一起备份——还原时才可能做到字节级一致。
FormatLayout? _scanJpeg(Uint8List h) {
  var i = 2;
  while (i + 1 < h.length) {
    if (h[i] != 0xFF) {
      i++;
      continue;
    }
    final marker = h[i + 1];
    if (marker == 0xFF) {
      i++; // 填充字节
      continue;
    }
    if (marker == 0xD8 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) {
      i += 2;
      continue;
    }
    if (marker == 0xDA || marker == 0xD9) {
      return FormatLayout(
        format: MetaFormat.jpeg,
        kind: SnapshotKind.contiguous,
        metaStart: 2,
        metaEnd: i,
        contentStart: i,
        absent: i == 2,
      );
    }
    if (i + 4 > h.length) return null;
    final len = _be16(h, i + 2);
    if (len < 2) return null;
    i += 2 + len;
  }
  return null; // 头部被截断，交给上层放大窗口重扫
}

/// 只认真正承载文本/EXIF 的块。pHYs / gAMA / cHRM / sRGB 是显示属性，
/// 把它们也纳入"备份-还原"会在别的工具调过色之后被我们悄悄改回去。
const Set<String> pngMetaChunks = {'eXIf', 'tEXt', 'zTXt', 'iTXt', 'tIME'};

/// PNG：8 字节签名 + 一连串 `长度(4) 类型(4) 数据 CRC(4)`。
FormatLayout? _scanPng(Uint8List h) {
  final blocks = <BlockRange>[];
  var i = 8;
  var contentStart = 8;
  var sawIdat = false;
  while (i + 12 <= h.length) {
    final len = _be32(h, i);
    if (len < 0 || i + 12 + len > h.length) return null; // 截断
    final type = String.fromCharCodes(h.sublist(i + 4, i + 8));
    final total = 12 + len;
    if (type == 'IDAT' && !sawIdat) {
      sawIdat = true;
      contentStart = i;
    }
    if (pngMetaChunks.contains(type)) {
      blocks.add(BlockRange(i, total, 'chunk:$type'));
    }
    i += total;
    if (type == 'IEND') break;
  }
  return FormatLayout(
    format: MetaFormat.png,
    kind: SnapshotKind.chunks,
    blocks: blocks,
    contentStart: contentStart,
    absent: blocks.isEmpty,
  );
}

/// MP3：ID3v2 在文件开头，10 字节头 + 可选 10 字节 footer + 数据。
/// 尺寸是「同步安全整数」——每字节只用 7 位。
FormatLayout? _scanMp3(Uint8List h) {
  if (!(h.length >= 10 && h[0] == 0x49 && h[1] == 0x44 && h[2] == 0x33)) {
    return const FormatLayout(
      format: MetaFormat.mp3,
      kind: SnapshotKind.contiguous,
      metaStart: 0,
      metaEnd: 0,
      contentStart: 0,
      absent: true,
    );
  }
  final size = ((h[6] & 0x7F) << 21) |
      ((h[7] & 0x7F) << 14) |
      ((h[8] & 0x7F) << 7) |
      (h[9] & 0x7F);
  final footer = (h[5] & 0x10) != 0 ? 10 : 0;
  final total = 10 + size + footer;
  return FormatLayout(
    format: MetaFormat.mp3,
    kind: SnapshotKind.contiguous,
    metaStart: 0,
    metaEnd: total,
    contentStart: total,
  );
}

/// FLAC：`fLaC` 之后是 metadata block 串，每块 4 字节头（last 位 + 类型 + 24 位
/// 长度）。STREAMINFO 必须是第一块且不能删，所以还原时只在它后面插回。
/// VORBIS_COMMENT(4) 与 PICTURE(6) 是我们要备份的两类。
FormatLayout? _scanFlac(Uint8List h) {
  final blocks = <BlockRange>[];
  var i = 4;
  while (i + 4 <= h.length) {
    final flagType = h[i];
    final last = (flagType & 0x80) != 0;
    final type = flagType & 0x7F;
    final len = _be24(h, i + 1);
    final total = 4 + len;
    if (i + total > h.length) return null;
    if (type == 4 || type == 6) {
      blocks.add(BlockRange(i, total, 'block:$type'));
    }
    i += total;
    if (last) break;
  }
  return FormatLayout(
    format: MetaFormat.flac,
    kind: SnapshotKind.chunks,
    blocks: blocks,
    contentStart: i,
    absent: blocks.isEmpty,
  );
}

/// 从文件里抄出 `[start, end)` 这段字节。
Future<Uint8List> readRange(String path, int start, int end) async {
  if (end <= start) return Uint8List(0);
  final raf = await File(path).open();
  try {
    await raf.setPosition(start);
    return await raf.read(end - start);
  } finally {
    await raf.close();
  }
}