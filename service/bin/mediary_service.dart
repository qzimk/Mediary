// Mediary · 本机文件索引服务
//
// 目的：让 Mediary 在桌面端启动后就能“后台静默读取”本机文件，
// 而不需要用户每次手选文件夹（浏览器安全模型不允许网页这样做）。
//
// 设计要点
//  - 纯 dart:io，无第三方依赖；Windows / macOS / Linux 同一份实现。
//  - 只监听 127.0.0.1，只服务索引里登记过的文件，不接受任意路径读取。
//  - 首次全量扫描，之后启动做增量比对（size + mtime），缓存落盘，秒开。
//  - 扫描在后台进行，界面可先用上次缓存，扫描结束再刷新。
//
// 运行：dart run bin/mediary_service.dart
// 编译：dart compile exe bin/mediary_service.dart -o build/mediary_service.exe

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:mediary_service/audio_probe.dart';
import 'package:mediary_service/image_probe.dart';
import 'package:mediary_service/query.dart';

const String kTag = 'mediary-local-scan';
/// v3：条目多了 `t`（EXIF 拍摄时间）与 `c`（相机）。
/// v4：条目多了 `W/H`（解码后的真实尺寸）、`x`（64 位 dHash，十六进制串）、
///     `g`（平均色）、`lu`（明度）。版本一升旧缓存自动作废，客户端不需要迁移逻辑。
/// v8：EXIF 读取扩到 PNG 的 `eXIf` 块，并把体积门槛从 2048 降到 512。旧缓存里
///     这两类文件的拍摄时间是空的，且「大小+修改时间」没变就不会被重读——
///     不升版本，它们会永远停在空值上。代价是升级后的一次全量重扫。
const int kIndexVersion = 8;
const int kDefaultPort = 8790;
const int kPortSpan = 10;
const int kMaxEntries = 200000;

/* ------------------------------------------------------------------ */
/* 配置                                                                */
/* ------------------------------------------------------------------ */

class ServiceConfig {
  ServiceConfig({
    required this.roots,
    required this.extraExcludes,
    required this.includeBinary,
    required this.includeArchive,
  });

  final List<String> roots;
  final Set<String> extraExcludes;
  final bool includeBinary;
  final bool includeArchive;

  static ServiceConfig load() {
    final file = File(_configPath());
    if (file.existsSync()) {
      try {
        final map = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
        final roots = (map['roots'] as List?)?.cast<String>();
        return ServiceConfig(
          roots: (roots == null || roots.isEmpty) ? defaultRoots() : roots.map(_normalizeRoot).toList(),
          extraExcludes: ((map['exclude'] as List?) ?? const []).cast<String>().map((e) => e.toLowerCase()).toSet(),
          includeBinary: map['includeBinary'] == true,
          includeArchive: map['includeArchive'] != false,
        );
      } catch (_) {
        // 配置坏了就用默认值，不影响启动
      }
    }
    return ServiceConfig(
      roots: defaultRoots(),
      extraExcludes: const {},
      includeBinary: false,
      includeArchive: true,
    );
  }

  /// 默认扫描范围：Windows 取所有存在的盘符；macOS / Linux 取用户与挂载目录。
  static List<String> defaultRoots() {
    if (Platform.isWindows) {
      final out = <String>[];
      for (var c = 'A'.codeUnitAt(0); c <= 'Z'.codeUnitAt(0); c++) {
        final letter = String.fromCharCode(c);
        if (letter == 'A' || letter == 'B') continue; // 软驱盘符，几乎不会是数据盘
        if (_safeIsDir('$letter:/')) out.add('$letter:/');
      }
      if (out.isEmpty) out.add('${Directory.current.path.replaceAll('\\', '/')}/');
      return out;
    }
    if (Platform.isMacOS) {
      final out = <String>[];
      if (_safeIsDir('/Users')) {
        try {
          for (final e in Directory('/Users').listSync(followLinks: false)) {
            if (e is Directory) out.add('${e.path}/');
          }
        } catch (_) {}
      }
      if (_safeIsDir('/Volumes')) out.add('/Volumes/');
      return out.isEmpty ? ['${Platform.environment['HOME'] ?? '/'}/'] : out;
    }
    final out = <String>[];
    for (final p in ['/home', '/media', '/mnt']) {
      if (_safeIsDir(p)) out.add('$p/');
    }
    return out.isEmpty ? ['${Platform.environment['HOME'] ?? '/'}/'] : out;
  }

  /// 空光驱、未挂载的移动盘、权限受限目录都会让 existsSync 抛错，
  /// 这里统一吞掉：扫不到就当作不存在。
  static bool _safeIsDir(String path) {
    try {
      return Directory(path).existsSync();
    } catch (_) {
      return false;
    }
  }

  static String _normalizeRoot(String raw) {
    var p = raw.replaceAll('\\', '/');
    if (!p.endsWith('/')) p = '$p/';
    return p;
  }

  static String _configPath() {
    final dir = File(Platform.script.toFilePath()).parent.parent.path;
    return '$dir${Platform.pathSeparator}config.json';
  }
}

/* ------------------------------------------------------------------ */
/* 重复 / 相似图片                                                      */
/* ------------------------------------------------------------------ */

/// 两张图在 dHash 上的汉明距离。64 位会被拆成两段 32 位来算：
/// Dart 的 int 在原生端是 64 位，直接 `(a ^ b) >>> i` 也行，但拆两段更直观。
int _hamming(String a, String b) {
  if (a == b) return 0;
  final ha = int.parse(a.substring(0, 8), radix: 16);
  final la = int.parse(a.substring(8), radix: 16);
  final hb = int.parse(b.substring(0, 8), radix: 16);
  final lb = int.parse(b.substring(8), radix: 16);
  return _pop(ha ^ hb) + _pop(la ^ lb);
}

int _pop(int v) {
  var x = v & 0xFFFFFFFF;
  var c = 0;
  while (x != 0) {
    c += x & 1;
    x >>= 1;
  }
  return c;
}

/// 相似分组的结果缓存：键是索引的生成时间，扫描一结束自然失效。
Map<String, Object?>? _dupCache;
DateTime? _dupCacheFor;

/// 供 `dup` 检索词用：所有「存在重复副本」的路径。与分组结果同一份缓存。
Set<String>? _dupPathCache;
DateTime? _dupPathCacheFor;

Set<String> _dupPathSet(IndexStore store) {
  final gen = store.generatedAt;
  if (_dupPathCache != null && _dupPathCacheFor == gen) return _dupPathCache!;
  final payload = duplicatePayload(store);
  final set = <String>{};
  for (final g in (payload['groups'] as List).cast<Map<String, Object?>>()) {
    for (final f in (g['files'] as List).cast<Map<String, Object?>>()) {
      final p = f['p'] as String?;
      if (p != null) set.add(p);
    }
  }
  _dupPathCache = set;
  _dupPathCacheFor = gen;
  return set;
}

/// 以 dHash 聚出「同一张图的不同副本」。
///
/// 三条判定同时成立才算一组：
///  1. 汉明距离 ≤ 6（经验值：再松会把「同一场景连拍」也算进来）；
///  2. 长宽比相差 ≤ 8%（防止把同一张图裁成两种构图后硬凑）；
///  3. 像素尺寸相差不超过 4 倍（缩略图与原件可以同组，1280 与 12000 不同组）。
///
/// 复杂度是 O(n²)，但 n 只是「解得出图的那部分」（本机约 5000 张），
/// 且结果按索引版本缓存，只在扫描结束后算一次。真到十万张再换分桶。
Map<String, Object?> duplicatePayload(IndexStore store) {
  final gen = store.generatedAt;
  if (_dupCache != null && _dupCacheFor == gen) return _dupCache!;

  final items = <Entry>[];
  for (final e in store.entries.values) {
    if (e.dhash != null && e.width != null && e.height != null) items.add(e);
  }
  final parent = List<int>.generate(items.length, (i) => i);
  int find(int x) {
    while (parent[x] != x) {
      parent[x] = parent[parent[x]];
      x = parent[x];
    }
    return x;
  }

  void union(int a, int b) {
    final ra = find(a), rb = find(b);
    if (ra != rb) parent[rb] = ra;
  }

  for (var i = 0; i < items.length; i++) {
    final a = items[i];
    final aw = a.width!, ah = a.height!;
    for (var j = i + 1; j < items.length; j++) {
      final b = items[j];
      final bw = b.width!, bh = b.height!;
      final ratioA = aw / ah, ratioB = bw / bh;
      if ((ratioA - ratioB).abs() > 0.08) continue;
      final areaA = aw * ah, areaB = bw * bh;
      final big = areaA > areaB ? areaA : areaB;
      final small = areaA > areaB ? areaB : areaA;
      if (small == 0 || big / small > 4) continue;
      // 两道关：全幅结构像，且中央那一块也像。
      // 只看全幅会把「同一种界面的不同截图」判成重复——实测两张
      // 相隔一天的 PixPin 截图 full-frame 汉明是 0，中央裁切后立刻分开。
      if (_hamming(a.dhash!, b.dhash!) > 6) continue;
      final ca = a.dhash2, cb = b.dhash2;
      if (ca != null && cb != null && _hamming(ca, cb) > 4) continue;
      union(i, j);
    }
  }

  final buckets = <int, List<Entry>>{};
  for (var i = 0; i < items.length; i++) {
    buckets.putIfAbsent(find(i), () => <Entry>[]).add(items[i]);
  }
  final groups = buckets.values.where((g) => g.length > 1).toList()
    ..sort((a, b) => b.length.compareTo(a.length));

  final payload = <String, Object?>{
    'tag': kTag,
    'version': kIndexVersion,
    'generatedAt': (gen ?? DateTime.now()).toIso8601String(),
    'scanned': items.length,
    'groups': [
      for (final g in groups)
        {
          'n': g.length,
          // 组内按体积从小到大：最小的那份通常是缩略图/转发件，最大的那份是原件。
          'files': [
            for (final e in (g..sort((x, y) => x.size.compareTo(y.size))))
              {
                'p': e.path,
                'n': e.name,
                's': e.size,
                'W': e.width,
                'H': e.height,
                if (e.shotMs != null) 't': e.shotMs,
              }
          ],
        }
    ],
  };
  _dupCache = payload;
  _dupCacheFor = gen;
  return payload;
}
/* ------------------------------------------------------------------ */
/* 索引条目                                                            */
/* ------------------------------------------------------------------ */

class Entry implements QueryEntry {
  Entry({
    required this.path,
    required this.name,
    required this.dir,
    required this.size,
    required this.modifiedMs,
    this.shotMs,
    this.camera,
    this.width,
    this.height,
    this.dhash,
    this.dhash2,
    this.rgb,
    this.luma,
    this.audio,
  });

  final String path; // 绝对路径，统一使用正斜杠
  final String name;
  final String dir;
  final int size;
  final int modifiedMs;

  /// EXIF 拍摄时间（毫秒）。照片从手机/相机导出后 mtime 会被改写，
  /// 时间轴要按「什么时候拍的」排，而不是「什么时候拷进这台机器」。
  final int? shotMs;

  /// EXIF 里的相机标识，形如 "Apple iPhone 15 Pro"。
  final String? camera;

  /// 解码后的真实像素尺寸（已按 EXIF 方向摆正）。读不出图时为 null。
  final int? width;
  final int? height;

  /// 64 位差异哈希，存成 16 位十六进制串：**故意不存整数**。
  /// 前端是 dart2js，int 落到 JS number（53 位有效），64 位哈希会被悄悄截断，
  /// 于是「同一张图」在 Web 端算出另一个值。字符串在两端都无损。
  final String? dhash;

  /// 中央裁切后算的第二个 64 位 dHash，用来把「同一种界面的两张截图」分开。
  final String? dhash2;

  /// 平均色 0xRRGGBB。
  final int? rgb;

  /// 感知明度 0..100。
  final int? luma;

  /// 音频探针结果（时长 / 码率 / 采样率 / 响度 / 包络 / 标签）。
  /// 一次性挂上来，省得给每个字段都开一个参数位。
  final AudioMeta? audio;

  // ---- QueryEntry 的音频部分：全部从 [audio] 转出去 ----
  @override
  int? get durationMs => audio?.durationMs;
  @override
  int? get sampleRate => audio?.sampleRate;
  @override
  int? get bitrateKbps => audio?.bitrateKbps;
  @override
  String? get title => audio?.title;
  @override
  String? get artist => audio?.artist;
  @override
  String? get album => audio?.album;

  /// 补上像素元数据，返回新条目。扫描先记路径与 EXIF，解码结果稍后到，
  /// 所以必须有这一步——否则「先记账、后补算」的流水线收不回来。
  Entry withPixel(ImageMeta? m) => Entry(
        path: path,
        name: name,
        dir: dir,
        size: size,
        modifiedMs: modifiedMs,
        shotMs: shotMs,
        camera: camera,
        width: m?.width ?? width,
        height: m?.height ?? height,
        dhash: m?.dHashHex ?? dhash,
        dhash2: m?.centerHashHex ?? dhash2,
        rgb: m?.rgb24 ?? rgb,
        luma: m?.luma100 ?? luma,
        audio: audio,
      );

  /// 音频元数据补挂，返回新条目（与 [withPixel] 同理：先记账、后补算）。
  Entry withAudio(AudioMeta? m) => m == null
      ? this
      : Entry(
          path: path,
          name: name,
          dir: dir,
          size: size,
          modifiedMs: modifiedMs,
          shotMs: shotMs,
          camera: camera,
          width: width,
          height: height,
          dhash: dhash,
          dhash2: dhash2,
          rgb: rgb,
          luma: luma,
          audio: m,
        );

  Map<String, Object?> toJson() => {
        'p': path,
        'n': name,
        'd': dir,
        's': size,
        'm': modifiedMs,
        if (shotMs != null) 't': shotMs,
        if (camera != null && camera!.isNotEmpty) 'c': camera,
        if (width != null) 'W': width,
        if (height != null) 'H': height,
        if (dhash != null) 'x': dhash,
        if (dhash2 != null) 'x2': dhash2,
        if (rgb != null) 'g': rgb,
        if (luma != null) 'lu': luma,
        if (audio != null) 'au': audio!.toJson(),
      };

  static Entry? fromJson(Map<String, dynamic> m) {
    final p = m['p'];
    if (p is! String || p.isEmpty) return null;
    return Entry(
      path: p,
      name: (m['n'] as String?) ?? p.split('/').last,
      dir: (m['d'] as String?) ?? '',
      size: (m['s'] as num?)?.toInt() ?? 0,
      modifiedMs: (m['m'] as num?)?.toInt() ?? 0,
      shotMs: (m['t'] as num?)?.toInt(),
      camera: m['c'] as String?,
      width: (m['W'] as num?)?.toInt(),
      height: (m['H'] as num?)?.toInt(),
      dhash: m['x'] as String?,
      dhash2: m['x2'] as String?,
      rgb: (m['g'] as num?)?.toInt(),
      luma: (m['lu'] as num?)?.toInt(),
      audio: (m['au'] is Map) ? AudioMeta.fromJson((m['au'] as Map).cast<String, Object?>()) : null,
    );
  }
}

/* ------------------------------------------------------------------ */
/* EXIF（只读拍摄时间与相机，够时间轴用）                                */
/* ------------------------------------------------------------------ */

/// EXIF 的最小读取：JPEG / TIFF 的 APP1 段，只取三个 tag。
///
/// 为什么自己写而不是引包：服务端目前零第三方依赖（`pubspec.yaml` 只有 SDK），
/// 为了三个 ASCII 字段引一个图像库，会把「一份源码跨三平台编译」这件事变复杂。
/// 这里只做**读头部**的活，不解析像素，不碰 ICC/缩略图。
class ExifInfo {
  const ExifInfo(this.shotMs, this.camera);
  final int? shotMs;
  final String? camera;
}

/// 只读前 96KB：EXIF 在 APP1 里，永远紧跟在 SOI 之后；
/// 把 20MB 的原图整读进内存既慢又会把扫描的内存峰值拉高。
const int _exifHeadBytes = 96 * 1024;

Future<ExifInfo?> readExif(String path) async {
  RandomAccessFile? f;
  try {
    f = await File(path).open();
    final head = await f.read(_exifHeadBytes);
    if (head.length < 32) return null;
    final tiffStart = _findTiffStart(head);
    if (tiffStart < 0 || tiffStart + 8 > head.length) return null;
    final r = _TiffReader(head, tiffStart);
    if (!r.valid) return null;

    String? make;
    String? model;
    int? dateTimeMs;
    int? exifIfd;

    final ifd0 = r.ifdOffset();
    final entries0 = r.entries(ifd0);
    for (final e in entries0) {
      switch (e.tag) {
        case 0x010F: // Make
          make = r.ascii(e);
        case 0x0110: // Model
          model = r.ascii(e);
        case 0x0132: // DateTime（修改时间，仅作兜底）
          dateTimeMs ??= _parseExifDate(r.ascii(e));
        case 0x8769: // ExifIFD 指针
          exifIfd = r.intValue(e);
      }
    }
    if (exifIfd != null) {
      for (final e in r.entries(exifIfd)) {
        if (e.tag == 0x9003) {
          // DateTimeOriginal 才是"拍下来的那一刻"
          final t = _parseExifDate(r.ascii(e));
          if (t != null) dateTimeMs = t;
        }
      }
    }
    final cameraText = [make, model].where((s) => s != null && s.trim().isNotEmpty).join(' ').trim();
    if (dateTimeMs == null && cameraText.isEmpty) return null;
    return ExifInfo(dateTimeMs, cameraText.isEmpty ? null : cameraText);
  } catch (_) {
    return null;
  } finally {
    try {
      await f?.close();
    } catch (_) {}
  }
}

/// JPEG 的 APP1 段内是 "Exif\0\0" + TIFF header；TIFF 文件则直接以 TIFF header 开头；
/// PNG 的 EXIF 在 `eXIf` 块里，块数据就是一整段 TIFF（没有 "Exif\0\0" 前缀）。
int _findTiffStart(List<int> b) {
  if (b.length > 4 && b[0] == 0xFF && b[1] == 0xD8) {
    var i = 2;
    while (i + 4 < b.length) {
      if (b[i] != 0xFF) return -1;
      final marker = b[i + 1];
      final len = (b[i + 2] << 8) | b[i + 3];
      if (marker == 0xE1) {
        // "Exif\0\0" 之后就是 TIFF header
        final s = i + 4 + 6;
        if (s + 8 <= b.length && b[i + 4] == 0x45 && b[i + 5] == 0x78) return s;
      }
      if (marker == 0xDA) return -1; // 到图像数据了，不可能再有 EXIF
      i += 2 + len;
    }
    return -1;
  }
  if (_isPng(b)) return _pngExifStart(b);
  if (b.length > 8 && ((b[0] == 0x49 && b[1] == 0x49) || (b[0] == 0x4D && b[1] == 0x4D))) return 0;
  return -1;
}

bool _isPng(List<int> b) =>
    b.length > 8 &&
    b[0] == 0x89 &&
    b[1] == 0x50 &&
    b[2] == 0x4E &&
    b[3] == 0x47 &&
    b[4] == 0x0D &&
    b[5] == 0x0A &&
    b[6] == 0x1A &&
    b[7] == 0x0A;

/// 在 PNG 块链里找 `eXIf`，返回它块数据的起点。
///
/// 为什么要加这一段：v1 的元数据写入是覆盖 PNG 的，exiftool 把 EXIF 写进
/// `eXIf` 块。索引侧如果只认 JPEG 的 APP1，用户改完拍摄时间、时间轴不动，
/// 看起来就是「写了没生效」——那是最糟的一种失败。
int _pngExifStart(List<int> b) {
  var i = 8;
  while (i + 8 <= b.length) {
    final len = (b[i] << 24) | (b[i + 1] << 16) | (b[i + 2] << 8) | b[i + 3];
    if (len < 0 || i + 8 + len > b.length) return -1;
    final isExif = b[i + 4] == 0x65 && // e
        b[i + 5] == 0x58 && // X
        b[i + 6] == 0x49 && // I
        b[i + 7] == 0x66; // f
    if (isExif) return len >= 8 ? i + 8 : -1;
    if (b[i + 4] == 0x49 && b[i + 5] == 0x44 && b[i + 6] == 0x41 && b[i + 7] == 0x54) {
      return -1; // IDAT 之后不会再有 eXIf
    }
    i += 8 + len + 4; // 数据 + CRC
  }
  return -1;
}

class _IfdEntry {
  const _IfdEntry(this.tag, this.type, this.count, this.rawOffset);
  final int tag;
  final int type;
  final int count;
  final int rawOffset; // 值在文件里的偏移（已是绝对下标）
}

class _TiffReader {
  _TiffReader(this.b, this.base) {
    big = b[base] == 0x4D;
    final magic = _u16(base + 2);
    valid = magic == 42;
  }

  final List<int> b;
  final int base;
  late final bool big;
  bool valid = false;

  int _u16(int at) => big ? (b[at] << 8) | b[at + 1] : b[at] | (b[at + 1] << 8);

  int _u32(int at) => big
      ? (b[at] << 24) | (b[at + 1] << 16) | (b[at + 2] << 8) | b[at + 3]
      : b[at] | (b[at + 1] << 8) | (b[at + 2] << 16) | (b[at + 3] << 24);

  int ifdOffset() => _u32(base + 4);

  List<_IfdEntry> entries(int ifd) {
    final at = base + ifd;
    if (at + 2 > b.length) return const [];
    final n = _u16(at);
    final out = <_IfdEntry>[];
    for (var i = 0; i < n; i++) {
      final e = at + 2 + i * 12;
      if (e + 12 > b.length) break;
      final tag = _u16(e);
      final type = _u16(e + 2);
      final count = _u32(e + 4);
      final size = _typeSize(type) * count;
      // 值 ≤ 4 字节时内联在条目里，否则在 e+8 指向的位置
      final valueAt = size <= 4 ? e + 8 : base + _u32(e + 8);
      out.add(_IfdEntry(tag, type, count, valueAt));
    }
    return out;
  }

  int _typeSize(int type) => switch (type) {
        1 || 2 || 6 || 7 => 1, // BYTE / ASCII / SBYTE / UNDEFINED
        3 || 8 => 2, // SHORT / SSHORT
        4 || 9 || 11 => 4, // LONG / SLONG / FLOAT
        5 || 10 || 12 => 8, // RATIONAL / SRATIONAL / DOUBLE
        _ => 1,
      };

  int? intValue(_IfdEntry e) {
    if (e.rawOffset + 4 > b.length) return null;
    if (e.type == 3) return _u16(e.rawOffset);
    return _u32(e.rawOffset);
  }

  String? ascii(_IfdEntry e) {
    if (e.type != 2) return null;
    final end = (e.rawOffset + e.count).clamp(0, b.length);
    if (e.rawOffset >= end) return null;
    final bytes = b.sublist(e.rawOffset, end);
    final zero = bytes.indexOf(0);
    final cut = zero < 0 ? bytes : bytes.sublist(0, zero);
    if (cut.isEmpty) return null;
    // EXIF 里的 ASCII 按字节看是 ASCII/Latin-1；中文机型名极少见，直接按 UTF-8 容错解码。
    return utf8.decode(cut, allowMalformed: true).trim();
  }
}

/// "2023:07:14 18:22:05" → 毫秒时间戳（按本地时间理解，和 mtime 同口径）。
int? _parseExifDate(String? s) {
  if (s == null || s.length < 19) return null;
  final y = int.tryParse(s.substring(0, 4));
  final mo = int.tryParse(s.substring(5, 7));
  final d = int.tryParse(s.substring(8, 10));
  final h = int.tryParse(s.substring(11, 13));
  final mi = int.tryParse(s.substring(14, 16));
  final se = int.tryParse(s.substring(17, 19));
  if (y == null || mo == null || d == null || h == null || mi == null || se == null) return null;
  if (y < 1900 || mo < 1 || mo > 12 || d < 1 || d > 31) return null;
  return DateTime(y, mo, d, h, mi, se).millisecondsSinceEpoch;
}

/* ------------------------------------------------------------------ */
/* 索引状态                                                            */
/* ------------------------------------------------------------------ */

class ScanState {
  bool scanning = false;
  int files = 0;
  int dirs = 0;
  int skippedDirs = 0;
  String current = '';
  DateTime? startedAt;
  DateTime? finishedAt;

  Map<String, Object?> toJson() => {
        'scanning': scanning,
        'files': files,
        'dirs': dirs,
        'skippedDirs': skippedDirs,
        'current': current,
        'startedAt': startedAt?.toIso8601String(),
        'finishedAt': finishedAt?.toIso8601String(),
      };
}

class IndexStore {
  final Map<String, Entry> entries = {};
  final ScanState state = ScanState();
  List<Entry>? _sortedCache;
  DateTime? generatedAt;

  int get total => entries.length;

  /// 按修改时间倒序的条目列表，排序结果缓存：索引不变时 /api/index 不再
  /// 每次请求都对二十万条做全量排序（排序本身会长时间占住事件循环）。
  List<Entry> get sortedByModified {
    final cached = _sortedCache;
    if (cached != null) return cached;
    final list = entries.values.toList(growable: false);
    list.sort((a, b) => b.modifiedMs.compareTo(a.modifiedMs));
    return _sortedCache = list;
  }

  void replaceAll(Map<String, Entry> next) {
    entries
      ..clear()
      ..addAll(next);
    _sortedCache = null;
    generatedAt = DateTime.now();
  }

  /// 单条替换。批量写元数据会连着改几百条，走 [replaceAll] 等于把整个索引
  /// 换一遍——既没必要，也会让排序缓存每次都被推倒重排。
  void put(Entry e) {
    entries[e.path] = e;
    // 排序缓存存的是 Entry 对象的引用，条目被替换后旧对象还留在里面，
    // 不清就等于继续对外发旧值。
    _sortedCache = null;
    generatedAt = DateTime.now();
  }

  /// 单条摘除（文件被删掉了）。返回被摘掉的那条，没摘到返回 null。
  Entry? remove(String path) {
    final gone = entries.remove(path);
    if (gone != null) {
      _sortedCache = null;
      generatedAt = DateTime.now();
    }
    return gone;
  }

  Map<String, Object?> toJson(List<String> roots) => {
        'tag': kTag,
        'version': kIndexVersion,
        'generatedAt': (generatedAt ?? DateTime.now()).toIso8601String(),
        'roots': roots,
        'stats': {'total': total},
        'files': entries.values.map((e) => e.toJson()).toList(growable: false),
      };

  void loadFrom(Map<String, dynamic> map) {
    final raw = map['files'];
    if (raw is! List) return;
    final next = <String, Entry>{};
    for (final item in raw) {
      if (item is! Map) continue;
      final entry = Entry.fromJson(item.cast<String, dynamic>());
      if (entry != null) next[entry.path] = entry;
    }
    entries
      ..clear()
      ..addAll(next);
    _sortedCache = null;
    final at = map['generatedAt'];
    generatedAt = at is String ? DateTime.tryParse(at) : null;
  }
}

/* ------------------------------------------------------------------ */
/* 扫描器                                                              */
/* ------------------------------------------------------------------ */

/// 收纳范围内的扩展名（目标书 v3.6）：媒体、可展示网页、有阅读意义的文档。
/// 源码、配置、结构化/表格数据、归档、字体、程序文件一律不收。
const Set<String> _mediaExts = {
  // images
  'jpg', 'jpeg', 'jpe', 'png', 'gif', 'webp', 'bmp', 'tif', 'tiff', 'avif', 'heic', 'ico', 'svg',
  // video
  'mp4', 'm4v', 'mov', 'webm', 'mkv', 'avi', 'ogv', 'wmv', 'flv',
  // audio
  'mp3', 'wav', 'aac', 'm4a', 'flac', 'ogg', 'opus', 'wma', 'aiff',
  // documents
  'pdf', 'md', 'markdown', 'txt', 'log', 'epub',
  'docx', 'doc', 'rtf', 'xlsx', 'xls', 'pptx', 'ppt', 'pps', 'ppsx', 'key',
  'odt', 'ods', 'odp',
  // web pages (kept: renderable page stays in the visual centre)
  'html', 'htm',
  // design / model
  'psd', 'ai', 'fig', 'sketch', 'glb', 'gltf', 'obj', 'fbx', 'stl',
  // 工程源文件（v3.10 起收纳）。只收「打开的工程」，不收编译/导入中间产物
  // —— `.asset` `.meta` `.pak` `.manifest` `.dat` `.pdb` 这些仍一律不收。
  // 3D：建模 / 场景 / 雕刻 / CAD 实体
  'skp', 'blend', 'blend1', 'max', 'c4d', 'ma', 'mb', '3dm', '3ds', 'dae', 'ply',
  'lwo', 'lws', 'x3d', 'wrl', 'usd', 'usda', 'usdc', 'usdz', 'abc', 'vrm',
  'ztl', 'zpr', 'hip', 'hipnc', 'f3d', 'sldprt', 'sldasm', 'prt', 'stp', 'step',
  'iges', 'igs',
  // 2D：插画 / 排版 / 矢量设计稿
  'psb', 'kra', 'clip', 'afdesign', 'afphoto', 'afpub', 'indd', 'idml', 'cdr',
  'xcf', 'sai', 'sai2', 'eps', 'xd', 'fh', 'procreate',
  // 建筑 / 工程图
  'dwg', 'dxf', 'dgn', 'rvt', 'rfa', 'ifc',
  // 剪辑 / 合成 / 音频工程
  'prproj', 'aep', 'aepx', 'veg', 'kdenlive', 'drp', 'fcpxml', 'mogrt',
  'flp', 'als', 'rpp', 'cpr', 'sesx', 'ptx', 'band',
  // 引擎工程包：一个文件就代表一份可打开的工程
  'unitypackage', 'uasset', 'umap',
};

const Set<String> _archiveExts = {'zip', 'rar', '7z', 'tar', 'gz'};
const Set<String> _binaryExts = {'exe', 'dll', 'so', 'bin', 'dmg', 'iso', 'msi', 'sys', 'pak'};

/// 值得读 EXIF 的格式。HEIC 的 EXIF 在 ISO-BMFF 的 box 里，不走 APP1，
/// 需要另一套解析；先不给它开，等真有 HEIC 图库再补。
/// PNG 走 `eXIf` 块（v1 元数据写入会写它，不读就会出现「改完时间轴不动」）。
const Set<String> _exifExts = {'jpg', 'jpeg', 'jpe', 'tif', 'tiff', 'png'};

/// 小于这个体积不读 EXIF。
///
/// 原先是 2048，用来跳过图标与缩略图；但一张 887 字节的测试图带上 EXIF 之后
/// 就被这条挡在门外——用户改完拍摄时间，索引里永远是空的，看起来就是没生效。
/// 读一次只是开文件读 96KB，对这种文件等于读整个文件，成本可以忽略，所以降到
/// 512。**扫描与单条重探必须用同一个值**，否则同一个文件换个入口就有两种结果。
const int _exifMinBytes = 512;

const Set<String> _skipFileNames = {
  'desktop.ini',
  'thumbs.db',
  'ehthumbs.db',
  '.ds_store',
  'iconcache.db',
  'iconcache',
};

const Set<String> _skipDirNames = {
  // 系统
  'windows', 'program files', 'program files (x86)', 'programdata', 'windowsapps',
  r'$recycle.bin', 'system volume information', 'recovery', r'$windows.~bt', r'$windows.~ws',
  'perflogs', 'config.msi', 'msocache',
  // 用户缓存 / 应用数据
  'appdata', 'application data', 'local settings',
  // 开发产物与依赖
  'node_modules', '.git', '.svn', '.hg', '__pycache__', '.cache', '.gradle',
  '.dart_tool', '.pub-cache', '.nuget', '.npm', '.m2', '.cargo', '.rustup',
  'target', 'build', 'dist', 'obj', '.next', '.nuxt', '.terraform',
  '.venv', 'venv', '.idea', '.vscode',
  // macOS
  'library', 'deriveddata', '.trash', '.trashes', '.spotlight-v100', '.fseventsd',
  // 其它
  'temp', 'tmp',
};

/// 解码池。`package:image` 是纯 Dart，一个核跑几十万次解码是浪费，
/// 而扫描的主干（列目录、stat）几乎不吃 CPU——正好可以把解码甩到别的核上。
///
/// 每个 isolate 一次处理一小批，避免「每个文件 spawn 一个 isolate」的调度开销；
/// 一批 16 个：太少则 spawn 开销占比升高，太多则一个大图会拖住整批。
///
/// 并发口径（2026-12 改）：以前是「核数 - 2」，16 线程机器上就是 14 个 worker，
/// 实测扫描期这台机器被吃掉 6.76 个核，界面线程排不上队——「明明是后台扫描，
/// 为什么前台跟着卡」就是这么来的。扫描的主干是列目录 + stat（等 I/O，不吃核），
/// 真正吃核的只有解码，所以并发收到「逻辑核的一半、最多 6」：吞吐几乎不掉
/// （瓶颈本来就在 I/O），但剩下的核永远留给界面、缩略图和系统。
class _ProbePool {
  static int defaultWorkers() => (Platform.numberOfProcessors ~/ 2).clamp(2, 6);

  _ProbePool({int? workers}) : workers = (workers ?? defaultWorkers()).clamp(1, 32);

  final int workers;

  Future<Map<String, ImageMeta?>> probeAll(Map<String, int> pending) async {
    if (pending.isEmpty) return const {};
    final entries = pending.entries.toList(growable: false);
    final out = <String, ImageMeta?>{};
    var next = 0;
    Future<void> work() async {
      while (true) {
        final start = next;
        if (start >= entries.length) return;
        final end = math.min(start + 16, entries.length);
        next = end;
        final paths = [for (var i = start; i < end; i++) entries[i].key];
        final sizes = [for (var i = start; i < end; i++) entries[i].value];
        final part = await Isolate.run(() => _probeChunk(paths, sizes));
        out.addAll(part);
      }
    }

    await Future.wait([for (var i = 0; i < workers; i++) work()]);
    return out;
  }
}

Map<String, ImageMeta?> _probeChunk(List<String> paths, List<int> sizes) {
  final result = <String, ImageMeta?>{};
  for (var i = 0; i < paths.length; i++) {
    try {
      result[paths[i]] = probeImage(paths[i], size: sizes[i]);
    } catch (_) {
      // 一张坏图不能带走整次扫描：`package:image` 在截断的 JPEG、非标准
      // ICO/BMP 上会抛 RangeError（实测一次把 52 分钟的扫描全部作废）。
      // 解不出来的就记 null，条目仍在索引里，只是没有像素字段。
      result[paths[i]] = null;
    }
  }
  return result;
}

class Scanner {
  Scanner(this.config, this.store, {int? workers})
      : _pool = _ProbePool(workers: workers);

  final _ProbePool _pool;

  final ServiceConfig config;
  final IndexStore store;
  bool _running = false;
  /// 这一轮有多少条目是从缓存原样沿用的（没重新解码）。
  int _reused = 0;
  Completer<void>? _done;

  bool get running => _running;

  /// 本进程实际用的解码并发（日志与横幅都读这个）。
  int get poolWorkers => _pool.workers;

  Timer? _saveTimer;

  /// 单条改写不立刻落盘。
  ///
  /// 20 万条目压缩一次要几百毫秒；批量改 300 个文件就会连着压 300 次，
  /// 期间磁盘和 CPU 全被这个吃掉。这里攒 3 秒合并成一次，最后一次改动
  /// 一定会在 3 秒后落到磁盘上（进程被强杀最多丢最后 3 秒的索引更新，
  /// 而元数据本身早就写进文件了，重启扫描能重新校准）。
  void saveCacheSoon() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(seconds: 3), () {
      _saveTimer = null;
      unawaited(_saveCache());
    });
  }

  /// 单文件重探：写元数据之后，把这一条按磁盘现状重新读一遍。
  ///
  /// 规则必须和 [_walkRoot] 一致，否则同一个文件会因入口不同得到两种结果。
  ///
  /// [reusePixel] 默认 true：写元数据不会改变像素，尺寸、dHash、平均色、
  /// 明度沿用旧条目即可。重新解码一张几千万像素的原图要一两秒，批量写
  /// 一批照片时这是唯一真正重的成本，而它算出来的值必然和之前一样。
  /// 只有在文件**内容**可能被外部换掉时才需要 false。
  Future<Entry?> reprobe(String path, {bool reusePixel = true}) async {
    final norm = path.replaceAll('\\', '/');
    FileStat stat;
    try {
      stat = await File(norm).stat();
    } on FileSystemException {
      return null;
    }
    if (stat.type != FileSystemEntityType.file) return null;
    final size = stat.size;
    final mtime = stat.modified.millisecondsSinceEpoch;
    final name = norm.split('/').last;
    final ext = _extOf(name);

    ExifInfo? exif;
    if (_exifExts.contains(ext) && size > _exifMinBytes) {
      exif = await readExif(norm);
    }
    AudioMeta? audio;
    if (kAudioExts.contains(ext) && size > 512) {
      audio = await probeAudio(norm, size: size);
    }
    final base = reusePixel ? store.entries[norm] : null;
    final needPixel = base == null &&
        kProbeExts.contains(ext) &&
        size > 512 &&
        size <= kProbeMaxBytes;
    ImageMeta? pixel;
    if (needPixel) {
      final metas = await _pool.probeAll({norm: size});
      pixel = metas[norm];
    }

    return Entry(
      path: norm,
      name: name,
      dir: norm.contains('/') ? norm.substring(0, norm.lastIndexOf('/')) : '',
      size: size,
      modifiedMs: mtime,
      shotMs: exif?.shotMs,
      camera: exif?.camera,
      width: pixel?.width ?? base?.width,
      height: pixel?.height ?? base?.height,
      dhash: pixel?.dHashHex ?? base?.dhash,
      dhash2: pixel?.centerHashHex ?? base?.dhash2,
      rgb: pixel?.rgb24 ?? base?.rgb,
      luma: pixel?.luma100 ?? base?.luma,
      audio: audio,
    );
  }

  Future<void> start() {
    if (_running) return _done?.future ?? Future<void>.value();
    _running = true;
    _done = Completer<void>();
    unawaited(_run());
    return _done!.future;
  }

  Future<void> _run() async {
    final started = DateTime.now();
    store.state
      ..scanning = true
      ..files = 0
      ..dirs = 0
      ..skippedDirs = 0
      ..current = ''
      ..startedAt = started;
    _log('scan start · roots=${config.roots.join(', ')} · workers=${_pool.workers}');

    final found = <String, Entry>{};
    _reused = 0;
    try {
      for (final root in config.roots) {
        await _walkRoot(root, found);
      }
      store.replaceAll(found);
      await _saveCache();
      final ms = DateTime.now().difference(started).inMilliseconds;
      _log('scan done · ${found.length} files · reused $_reused · ${(ms / 1000).toStringAsFixed(1)}s');
    } catch (e) {
      // 已经走完的目录是有价值的结果，不能因为最后一步抛异常就全丢：
      // 落一次盘，至少让这一轮的解码成果留在索引里。
      _log('scan failed · $e');
      if (found.isNotEmpty) {
        store.replaceAll(found);
        await _saveCache();
        _log('partial saved · ${found.length} files');
      }
    } finally {
      store.state
        ..scanning = false
        ..current = ''
        ..finishedAt = DateTime.now();
      _running = false;
      _done?.complete();
    }
  }

  Future<void> _walkRoot(String root, Map<String, Entry> found) async {
    final stack = <String>[root];
    final pendingProbe = <String, int>{};

    Future<void> flushProbe() async {
      if (pendingProbe.isEmpty) return;
      final metas = await _pool.probeAll(Map.of(pendingProbe));
      pendingProbe.clear();
      for (final e in metas.entries) {
        final cur = found[e.key];
        if (cur != null) found[e.key] = cur.withPixel(e.value);
      }
    }

    while (stack.isNotEmpty) {
      if (found.length >= kMaxEntries) {
        stack.clear();
        break;
      }
      final dirPath = stack.removeLast();
      store.state.current = dirPath;
      List<FileSystemEntity> children;
      try {
        // 异步列目录：目录再大也不会把整个事件循环占死，
        // 扫描期间 /api/file、/api/health 照常可响应。
        children = await Directory(dirPath).list(followLinks: false).toList();
      } on FileSystemException {
        store.state.skippedDirs++;
        continue;
      }
      store.state.dirs++;
      for (final child in children) {
        final path = child.path.replaceAll('\\', '/');
        final name = path.split('/').last;
        if (name.startsWith('.')) continue;
        if (child is Directory) {
          if (_skipDir(name, path)) {
            store.state.skippedDirs++;
            continue;
          }
          stack.add(path);
          continue;
        }
        if (child is! File) continue;
        final lowerName = name.toLowerCase();
        if (_skipFileNames.contains(lowerName)) continue;
        if (lowerName.startsWith(r'~$') || lowerName.endsWith('.tmp') || lowerName.endsWith('.crdownload')) continue;
        final ext = _extOf(name);
        if (!_keepExt(ext)) continue;
        int size;
        int mtime;
        try {
          // 异步 stat：逐文件把控制权还给事件循环，接口请求得以穿插处理。
          final stat = await child.stat();
          size = stat.size;
          mtime = stat.modified.millisecondsSinceEpoch;
        } on FileSystemException {
          continue;
        }
        if (size <= 0) continue;
        // 增量复用：路径 + 大小 + 修改时间都没动，就直接沿用缓存里的条目，
        // 不读 EXIF、不解码、不算 dHash。以前是全盘重解一遍——18 万个文件要
        // 跑十几分钟，7 个核占满，机器上别的东西全跟着卡。现在只走目录 + stat。
        final prev = store.entries[path];
        if (prev != null && prev.size == size && prev.modifiedMs == mtime) {
          found[path] = prev;
          _reused++;
          store.state.files = found.length;
          continue;
        }
        // EXIF 只在图片上读，读的是文件头 96KB，不影响大文件扫描速度。
        ExifInfo? exif;
        if (_exifExts.contains(ext) && size > _exifMinBytes) {
          exif = await readExif(path);
        }
        // 音频：标签与时长解析很轻（实测每首 10–65ms），而且库里音频是
        // 几百个量级，直接在记账阶段同步做掉，不像图片那样需要排进池子。
        // WAV 会顺带解 PCM 算响度与包络，也给同一份结果。
        AudioMeta? audio;
        if (kAudioExts.contains(ext) && size > 512) {
          audio = await probeAudio(path, size: size);
        }
        found[path] = Entry(
          path: path,
          name: name,
          dir: path.contains('/') ? path.substring(0, path.lastIndexOf('/')) : '',
          size: size,
          modifiedMs: mtime,
          shotMs: exif?.shotMs,
          camera: exif?.camera,
          audio: audio,
        );
        store.state.files = found.length;
        // 像素级元数据（尺寸 / dHash / 平均色 / 明度）单独排队：解码是整条
        // 扫描链路里唯一的重活，放在目录循环里同步做，一个满是大图的目录
        // 就能把整个扫描卡住几分钟。这里先记账，等这个目录看完再并发补。
        if (kProbeExts.contains(ext) && size > 512 && size <= kProbeMaxBytes) {
          pendingProbe[path] = size;
          // 攒够一批再解码，而不是「每个目录解一批」。后者在「一个目录只有
          // 两三张图」的盘上会把并行度压到 1，实测只有 32 文件/秒；攒到 128
          // 再交给 8 个 worker，同样的机器能跑到几百文件/秒。
          if (pendingProbe.length >= 128) await flushProbe();
        }
      }
      // 每个目录处理完再让出一次，保证长目录里的请求也不会饿死。
      await Future<void>.delayed(Duration.zero);
    }
    // 收尾：不足一批的那些（可能是几十张散落在各处的图）也要落地。
    await flushProbe();
  }

  bool _skipDir(String name, String path) {
    final lower = name.toLowerCase();
    if (_skipDirNames.contains(lower)) return true;
    if (config.extraExcludes.contains(lower)) return true;
    // OneDrive / Dropbox 之类的云占位目录照常扫描，但跳过回收站式的隐藏目录
    if (lower == r'$recycle.bin') return true;
    return false;
  }

  bool _keepExt(String ext) {
    if (ext.isEmpty) return false;
    // v3.6：归档 / 字体 / 程序文件不再收纳；下列集合保留以备将来重新开放。
    if (_archiveExts.contains(ext) || _binaryExts.contains(ext)) return false;
    return _mediaExts.contains(ext);
  }

  static String _extOf(String name) {
    final dot = name.lastIndexOf('.');
    if (dot < 0 || dot == name.length - 1) return '';
    return name.substring(dot + 1).toLowerCase();
  }

  static String get cachePath {
    final dir = File(Platform.script.toFilePath()).parent.parent.path;
    return '$dir${Platform.pathSeparator}.cache${Platform.pathSeparator}index.json.gz';
  }

  Future<void> _saveCache() async {
    try {
      final file = File(cachePath);
      await file.parent.create(recursive: true);
      // 20 万条目一次性 jsonEncode + gzip 会把事件循环占死一两秒。
      // 编码按批让出调度，压缩放到独立 isolate，落盘期间接口照常响应。
      final sb = StringBuffer();
      sb.write('{"tag":${jsonEncode(kTag)},"version":$kIndexVersion,'
          '"generatedAt":${jsonEncode((store.generatedAt ?? DateTime.now()).toIso8601String())},'
          '"roots":${jsonEncode(config.roots)},"stats":{"total":${store.total}},"files":[');
      var i = 0;
      for (final e in store.entries.values) {
        if (i > 0) sb.write(',');
        sb.write(jsonEncode(e.toJson()));
        if (++i % 5000 == 0) await Future<void>.delayed(Duration.zero);
      }
      sb.write(']}');
      final text = sb.toString();
      final gz = await Isolate.run(() => gzip.encode(utf8.encode(text)));
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsBytes(gz, flush: true);
      await tmp.rename(file.path);
      _log('cache saved · ${(gz.length / 1024 / 1024).toStringAsFixed(1)} MB');
    } catch (e) {
      _log('cache save failed · $e');
    }
  }

  static Future<bool> loadCache(IndexStore store) async {
    try {
      final file = File(cachePath);
      if (!file.existsSync()) return false;
      final bytes = await file.readAsBytes();
      final map = jsonDecode(utf8.decode(gzip.decode(bytes))) as Map<String, dynamic>;
      if (map['tag'] != kTag) return false;
      store.loadFrom(map);
      _log('cache loaded · ${store.total} files · ${map['generatedAt']}');
      return store.total > 0;
    } catch (e) {
      _log('cache load failed · $e');
      return false;
    }
  }
}

void _log(String message) {
  final ts = DateTime.now().toIso8601String().substring(11, 19);
  stdout.writeln('[$ts] $message');
}

/* ------------------------------------------------------------------ */
/* HTTP 接口                                                           */
/* ------------------------------------------------------------------ */

const Map<String, String> _mimeByExt = {
  'html': 'text/html; charset=utf-8',
  'htm': 'text/html; charset=utf-8',
  'css': 'text/css; charset=utf-8',
  'js': 'text/javascript; charset=utf-8',
  'mjs': 'text/javascript; charset=utf-8',
  'json': 'application/json; charset=utf-8',
  'md': 'text/markdown; charset=utf-8',
  'markdown': 'text/markdown; charset=utf-8',
  'txt': 'text/plain; charset=utf-8',
  'log': 'text/plain; charset=utf-8',
  'csv': 'text/csv; charset=utf-8',
  'tsv': 'text/tab-separated-values; charset=utf-8',
  'svg': 'image/svg+xml',
  'png': 'image/png',
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'gif': 'image/gif',
  'webp': 'image/webp',
  'bmp': 'image/bmp',
  'avif': 'image/avif',
  'ico': 'image/x-icon',
  'mp4': 'video/mp4',
  'm4v': 'video/x-m4v',
  'webm': 'video/webm',
  'mov': 'video/quicktime',
  'ogv': 'video/ogg',
  'mkv': 'video/x-matroska',
  'mp3': 'audio/mpeg',
  'wav': 'audio/wav',
  'm4a': 'audio/mp4',
  'aac': 'audio/aac',
  'flac': 'audio/flac',
  'ogg': 'audio/ogg',
  'opus': 'audio/opus',
  'pdf': 'application/pdf',
  'ttf': 'font/ttf',
  'otf': 'font/otf',
  'woff': 'font/woff',
  'woff2': 'font/woff2',
};

/* ------------------------------------------------------------------ */
/* 磁盘权限审计                                                         */
/* ------------------------------------------------------------------ */

/// 一次真实的「能不能读」探测。
///
/// `existsSync` 只说明路径在，说明不了有权进去：macOS 的 TCC 会让桌面 / 文稿 /
/// 下载变成「看得见、打不开」，Linux 上是普通 EACCES，沙盒化的发行包（Flatpak /
/// Snap）又是另一层。这三种在 Dart 里都表现为 `Directory.list` 抛
/// `FileSystemException`，所以拿「列一条」当探针最准，也最便宜。
Future<Map<String, dynamic>> _probePath(String path, String label, String role) async {
  final item = <String, dynamic>{'p': path, 'label': label, 'role': role};
  try {
    // 只取第一条就够判断了，绝不为「列个目录」把几万个入口读进来。
    await Directory(path)
        .list(followLinks: false)
        .take(1)
        .toList()
        .timeout(const Duration(seconds: 3));
    item['exists'] = true;
    item['read'] = true;
    item['status'] = 'ok';
  } on FileSystemException catch (e) {
    final code = e.osError?.errorCode ?? 0;
    // 2 = ENOENT、3 = ESRCH、20 = ENOTDIR：都是「没这个东西」。
    // 其余（1 = EPERM、13 = EACCES …）才是「在，但不让你进」。
    final missing = code == 2 || code == 3 || code == 20;
    item['exists'] = !missing;
    item['read'] = false;
    item['status'] = missing ? 'missing' : 'denied';
    item['code'] = code;
    item['reason'] = e.osError?.message ?? e.message;
  } catch (e) {
    item['exists'] = true;
    item['read'] = false;
    item['status'] = 'error';
    item['reason'] = '$e';
  }
  return item;
}

/// 权限面：扫描范围里的每个根 + 各平台额外会拦一道的目录。
///
/// 这个接口是给应用侧「磁盘权限」面板用的，只做观测，不改任何权限——
/// 真要授权必须由用户点在系统设置里，服务替不了他。
Future<Map<String, dynamic>> permsPayload(ServiceConfig config) async {
  final env = Platform.environment;
  final home = env['HOME'] ?? '';
  final items = <Map<String, dynamic>>[];

  for (final root in config.roots) {
    items.add(await _probePath(root, '扫描范围', 'root'));
  }

  final extras = <Map<String, String>>[];
  if (Platform.isMacOS && home.isNotEmpty) {
    for (final e in const {
      'Desktop': '桌面',
      'Documents': '文稿',
      'Downloads': '下载',
      'Pictures': '图片',
      'Movies': '影片',
      'Music': '音乐',
    }.entries) {
      extras.add({'p': '$home/${e.key}', 'label': e.value});
    }
  } else if (Platform.isLinux && home.isNotEmpty) {
    extras.add({'p': home, 'label': '主目录'});
    if (ServiceConfig._safeIsDir('/run/media')) extras.add({'p': '/run/media', 'label': '可移动介质'});
  }

  for (final e in extras) {
    final path = e['p']!;
    if (items.any((i) => i['p'] == path)) continue;
    items.add(await _probePath(path, e['label']!, 'extra'));
  }

  var denied = 0;
  for (final i in items) {
    if (i['status'] == 'denied') denied++;
  }

  return {
    'platform': Platform.operatingSystem,
    'home': home,
    // 三道闸：App Sandbox（我们自己关了，但第三方打包可能又打开）、Flatpak、Snap。
    'sandboxed': (env['APP_SANDBOX_CONTAINER_ID'] ?? '').isNotEmpty,
    'flatpak': File('/.flatpak-info').existsSync(),
    'snap': (env['SNAP'] ?? '').isNotEmpty,
    'items': items,
    'denied': denied,
  };
}

class ApiServer {
  ApiServer(this.store, this.scanner);

  final IndexStore store;
  final Scanner scanner;
  HttpServer? _server;
  int port = 0;

  /// 封面内存缓存：key = 路径+大小+mtime 的摘要。null 值表示「这首歌确实没有
  /// 内嵌封面」，也缓存——否则每次滚动到这首都要再读一遍文件才知道没有。
  final Map<String, AudioCover?> _coverMem = {};

  Future<void> bind() async {
    Object? lastError;
    for (var i = 0; i < kPortSpan; i++) {
      final candidate = kDefaultPort + i;
      try {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, candidate, shared: false);
        _server = server;
        port = candidate;
        server.listen(_handle);
        _log('listening · http://127.0.0.1:$port');
        return;
      } on SocketException catch (e) {
        lastError = e;
      }
    }
    throw StateError('无法绑定本地端口 $kDefaultPort–${kDefaultPort + kPortSpan - 1}：$lastError');
  }

  Future<void> close() async {
    await _server?.close(force: true);
  }

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    _cors(res);
    if (req.method == 'OPTIONS') {
      res.statusCode = HttpStatus.noContent;
      await res.close();
      return;
    }

    final path = req.uri.path;
    try {
      switch (path) {
        case '/api/health':
          await _json(res, {
            'tag': kTag,
            'version': kIndexVersion,
            'port': port,
            'platform': Platform.operatingSystem,
            'total': store.total,
            'scanning': scanner.running,
            'roots': scanner.config.roots,
            'generatedAt': store.generatedAt?.toIso8601String(),
          });
          return;
        case '/api/scan':
          await _json(res, store.state.toJson());
          return;
        case '/api/index':
          await _index(req, res);
          return;
        case '/api/rescan':
          if (req.method != 'POST') {
            res.statusCode = HttpStatus.methodNotAllowed;
            await res.close();
            return;
          }
          if (!scanner.running) unawaited(scanner.start());
          await _json(res, {'accepted': true, 'scanning': scanner.running});
          return;
        case '/api/dups':
          await _json(res, duplicatePayload(store));
          return;
        case '/api/perms':
          await _json(res, await permsPayload(scanner.config));
          return;
        case '/api/file':
          await _file(req, res);
          return;
        case '/api/patch':
          await _patch(req, res);
          return;
        case '/api/cover':
          await _cover(req, res);
          return;
        default:
          res.statusCode = HttpStatus.notFound;
          await _json(res, {'error': 'not found'});
          return;
      }
    } catch (e) {
      try {
        res.statusCode = HttpStatus.internalServerError;
        await _json(res, {'error': '$e'});
      } catch (_) {
        await res.close();
      }
    }
  }

  Future<void> _index(HttpRequest req, HttpResponse res) async {
    final limitRaw = req.uri.queryParameters['limit'];
    final offsetRaw = req.uri.queryParameters['offset'];

    final limit = int.tryParse(limitRaw ?? '') ?? 0;
    final offset = int.tryParse(offsetRaw ?? '') ?? 0;

    // 从缓存好的时间倒序列表过滤，不再每次请求对二十万条重新排序。
    // 查询交给 IndexQuery：自由词走 contains，`w>2560` / `竖` / `暖` / `year:2019`
    // / `dup` 这些走索引里的像素与 EXIF 字段——这才是「能搜出来」的部分。
    final query = IndexQuery.parse(req.uri.queryParameters['q'] ?? '');
    final dupPaths = query.tokens.any((t) => t == 'dup' || t == '重复' || t == '重复图片')
        ? _dupPathSet(store)
        : null;
    final Iterable<Entry> rows = query.isEmpty
        ? store.sortedByModified
        : store.sortedByModified.where((e) => query.matches(e, dupPaths: dupPaths));
    final total = rows.length;
    final slice = limit > 0 ? rows.skip(offset).take(limit) : rows.skip(offset);

    await _json(res, {
      'tag': kTag,
      'version': kIndexVersion,
      'generatedAt': store.generatedAt?.toIso8601String(),
      'total': total,
      'indexTotal': store.total,
      'offset': offset,
      'scanning': scanner.running,
      'scan': store.state.toJson(),
      'files': slice.map((e) => e.toJson()).toList(growable: false),
    });
  }

  /// 内嵌专辑封面：`GET /api/cover?p=<path>`。
  ///
  /// 为什么不做进索引：封面是二进制，塞进 20 万条的索引 JSON 会把缓存撑成几百 MB，
  /// 而且扫描期每首歌都要读整文件。这里按需取、取完落盘（`.covers/<摘要>.bin`），
  /// 之后就是一次文件读取；没有封面的也记一个 `.none` 标记，免得反复解析。
  Future<void> _cover(HttpRequest req, HttpResponse res) async {
    final raw = req.uri.queryParameters['p'];
    if (raw == null || raw.isEmpty) {
      res.statusCode = HttpStatus.badRequest;
      await _json(res, {'error': 'missing p'});
      return;
    }
    final path = raw.replaceAll('\\', '/');
    if (!store.entries.containsKey(path)) {
      res.statusCode = HttpStatus.forbidden;
      await _json(res, {'error': 'not indexed'});
      return;
    }
    final file = File(path);
    if (!file.existsSync()) {
      res.statusCode = HttpStatus.notFound;
      await _json(res, {'error': 'file missing'});
      return;
    }

    final stat = file.statSync();
    final key = _coverKey(path, stat.size, stat.modified.millisecondsSinceEpoch);
    final dir = Directory(_coverDir());
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final sep = Platform.pathSeparator;
    final img = File('${dir.path}$sep$key.bin');
    final typeFile = File('${dir.path}$sep$key.type');
    final none = File('${dir.path}$sep$key.none');

    Uint8List? bytes;
    var mime = 'image/jpeg';
    if (img.existsSync()) {
      bytes = img.readAsBytesSync();
      if (typeFile.existsSync()) {
        final t = typeFile.readAsStringSync().trim();
        if (t.isNotEmpty) mime = t;
      }
    } else if (none.existsSync()) {
      res.statusCode = HttpStatus.noContent;
      await res.close();
      return;
    } else if (_coverMem.containsKey(key)) {
      final c = _coverMem[key];
      if (c == null) {
        res.statusCode = HttpStatus.noContent;
        await res.close();
        return;
      }
      bytes = c.bytes;
      mime = c.mime;
    } else {
      // 读整文件 + 解标签：放到 isolate，别堵住事件循环（索引接口还要回话）。
      final size = stat.size;
      final got = await Isolate.run(() => probeCoverSync(path, size: size));
      if (_coverMem.length > 400) _coverMem.clear();
      _coverMem[key] = got;
      if (got == null) {
        try {
          none.writeAsStringSync('');
        } catch (_) {}
        res.statusCode = HttpStatus.noContent;
        await res.close();
        return;
      }
      try {
        img.writeAsBytesSync(got.bytes, flush: true);
        typeFile.writeAsStringSync(got.mime);
      } catch (_) {}
      bytes = got.bytes;
      mime = got.mime;
    }

    res.headers
      ..set('Content-Type', mime)
      ..set('Cache-Control', 'public, max-age=604800')
      ..set(HttpHeaders.contentLengthHeader, '${bytes.length}');
    res.add(bytes);
    await res.close();
  }

  /// 封面缓存目录：跟 config.json 放一起（service 目录下的 `.covers`）。
  static String _coverDir() {
    final dir = File(Platform.script.toFilePath()).parent.parent.path;
    return '$dir${Platform.pathSeparator}.covers';
  }

  /// FNV-1a 64 位摘要。Dart 的 `String.hashCode` 不保证跨版本稳定，
  /// 缓存文件名必须自己能复算，所以手算。
  static String _coverKey(String path, int size, int mtimeMs) {
    const int offset = 0xcbf29ce484222325;
    const int prime = 0x100000001b3;
    var h = offset;
    void mix(String s) {
      for (final c in s.codeUnits) {
        h ^= c;
        h = (h * prime) & 0xFFFFFFFFFFFFFFFF;
      }
    }

    mix(path);
    mix('|$size|$mtimeMs');
    // Dart 的 int 是有符号 64 位，混到最后会变成负数；直接 toRadixString(16)
    // 会得到 "-1ab…" 这种带符号的文件名。走 BigInt 取无符号位再转，稳定 16 位小写。
    return BigInt.from(h).toUnsigned(64).toRadixString(16).padLeft(16, '0');
  }

  /// 单条重探 + 索引回写：`POST /api/patch?p=<path>&full=1`。
  ///
  /// 为什么需要这个接口：元数据是 exiftool 直接写进文件的，索引里存的
  /// 拍摄时间、相机、体积、音频标签不会自己跟着变。没有回写这一步，用户
  /// 改完拍摄时间，时间轴还是按旧值排——功能看起来"写了没生效"。
  ///
  /// 为什么不做成"写元数据顺带重扫整个盘"：一次全量重扫 18 万个文件要十几
  /// 分钟，为了改一张照片的标题付这个代价不可接受。这里只重读一个文件。
  ///
  /// `full=1` 会重新解码像素算 dHash。默认不重算：写元数据不动像素，
  /// 重算出来的值必然一样，却是整条链路里唯一真正耗时的一步。
  Future<void> _patch(HttpRequest req, HttpResponse res) async {
    if (req.method != 'POST') {
      res.statusCode = HttpStatus.methodNotAllowed;
      await _json(res, {'ok': false, 'error': 'POST only'});
      return;
    }
    final raw = req.uri.queryParameters['p'];
    if (raw == null || raw.isEmpty) {
      res.statusCode = HttpStatus.badRequest;
      await _json(res, {'ok': false, 'error': 'missing p'});
      return;
    }
    final path = raw.replaceAll('\\', '/');
    // 与 /api/file 同一条边界：只处理索引里登记过的路径，不接受任意路径。
    if (!store.entries.containsKey(path)) {
      res.statusCode = HttpStatus.forbidden;
      await _json(res, {'ok': false, 'error': 'not indexed'});
      return;
    }
    final full = (req.uri.queryParameters['full'] ?? '') == '1';
    final next = await scanner.reprobe(path, reusePixel: !full);
    if (next == null) {
      // 文件不在了：从索引里摘掉，别留一条指向空文件的记录。
      store.remove(path);
      scanner.saveCacheSoon();
      res.statusCode = HttpStatus.notFound;
      await _json(res, {'ok': false, 'error': 'file missing', 'removed': true});
      return;
    }
    store.put(next);
    scanner.saveCacheSoon();
    await _json(res, {
      'ok': true,
      'pixelReused': !full,
      'entry': next.toJson(),
    });
  }

  Future<void> _file(HttpRequest req, HttpResponse res) async {
    final raw = req.uri.queryParameters['p'];
    if (raw == null || raw.isEmpty) {
      res.statusCode = HttpStatus.badRequest;
      await _json(res, {'error': 'missing p'});
      return;
    }
    final path = raw.replaceAll('\\', '/');
    // 安全边界：只服务索引里登记过的文件，拒绝任意路径读取。
    if (!store.entries.containsKey(path)) {
      res.statusCode = HttpStatus.forbidden;
      await _json(res, {'error': 'not indexed'});
      return;
    }
    final file = File(path);
    if (!file.existsSync()) {
      res.statusCode = HttpStatus.notFound;
      await _json(res, {'error': 'file missing'});
      return;
    }

    final length = file.lengthSync();
    final ext = path.split('.').last.toLowerCase();
    var contentType = _mimeByExt[ext] ?? 'application/octet-stream';
    res.headers
      ..set('Content-Type', contentType)
      ..set('Accept-Ranges', 'bytes')
      ..set('Cache-Control', 'no-cache');

    final range = req.headers.value(HttpHeaders.rangeHeader);
    if (range != null && range.startsWith('bytes=')) {
      final spec = range.substring(6).split(',').first.trim();
      final dash = spec.indexOf('-');
      if (dash >= 0) {
        final startRaw = spec.substring(0, dash);
        final endRaw = spec.substring(dash + 1);
        var start = int.tryParse(startRaw);
        var end = int.tryParse(endRaw);
        if (start == null && end != null) {
          // 后缀范围：最后 N 字节
          start = length - end;
          end = length - 1;
        }
        start ??= 0;
        end = (end == null || end >= length) ? length - 1 : end;
        if (start < 0) start = 0;
        if (start > end || start >= length) {
          res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          res.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$length');
          await res.close();
          return;
        }
        res.statusCode = HttpStatus.partialContent;
        res.headers
          ..set(HttpHeaders.contentRangeHeader, 'bytes $start-$end/$length')
          ..set(HttpHeaders.contentLengthHeader, '${end - start + 1}');
        await res.addStream(file.openRead(start, end + 1));
        await res.close();
        return;
      }
    }

    res.headers.set(HttpHeaders.contentLengthHeader, '$length');
    await res.addStream(file.openRead());
    await res.close();
  }

  void _cors(HttpResponse res) {
    res.headers
      ..set('Access-Control-Allow-Origin', '*')
      ..set('Access-Control-Allow-Methods', 'GET, POST, OPTIONS')
      ..set('Access-Control-Allow-Headers', 'Content-Type, Range')
      ..set('Access-Control-Expose-Headers', 'Content-Range, Content-Length, Accept-Ranges');
  }

  Future<void> _json(HttpResponse res, Object? payload) async {
    final bytes = utf8.encode(jsonEncode(payload));
    res.headers
      ..set('Content-Type', 'application/json; charset=utf-8')
      ..set(HttpHeaders.contentLengthHeader, '${bytes.length}');
    res.add(bytes);
    await res.close();
  }
}

/* ------------------------------------------------------------------ */
/* 入口                                                                */
/* ------------------------------------------------------------------ */

/// 把整个服务降到「后台优先级」——三个桌面端各有各的叫法，效果一致。
///
/// Windows 走 `SetPriorityClass(BELOW_NORMAL)`；macOS 与 Linux 都是 POSIX，
/// libc 里就有 `setpriority(PRIO_PROCESS, 0, n)`，等价于 `nice +10`（给谁都不抢）。
///
/// 扫描是纯后台活，前台永远应该先拿到 CPU。进程级降级比任何手写限速都稳：
/// 系统忙的时候把时间片让出去，界面闲下来它又自己跑满，不需要我们猜「现在算不算忙」。
///
/// 返回给横幅显示的实际档位；拿不到就用默认优先级，扫描本身照旧。
String _setBackgroundPriority() {
  try {
    if (Platform.isWindows) {
      final k32 = DynamicLibrary.open('kernel32.dll');
      final getCurrentProcess =
          k32.lookupFunction<IntPtr Function(), int Function()>('GetCurrentProcess');
      final setPriorityClass = k32.lookupFunction<Int32 Function(IntPtr, Uint32),
          int Function(int, int)>('SetPriorityClass');
      const belowNormalPriorityClass = 0x00004000;
      final ok = setPriorityClass(getCurrentProcess(), belowNormalPriorityClass);
      return ok != 0 ? 'below-normal' : 'normal';
    }
    // macOS / Linux：DynamicLibrary.process() 能解析到 libc 导出的 POSIX 符号。
    final setpriority = DynamicLibrary.process()
        .lookupFunction<Int32 Function(Int32, Uint32, Int32), int Function(int, int, int)>(
            'setpriority');
    const prioProcess = 0; // PRIO_PROCESS
    const who = 0; // 自己
    const nice = 10; // 越低越让路，10 = nice +10
    final rc = setpriority(prioProcess, who, nice);
    return rc == 0 ? 'nice +$nice' : 'normal';
  } catch (_) {
    return 'normal';
  }
}

Future<void> main(List<String> args) async {
  final priorityLabel = _setBackgroundPriority();
  final cliRoots = args.where((a) => a.startsWith('--root=')).map((a) => a.substring(7).replaceAll('\\', '/')).toList();
  final cliWorkers = args
      .where((a) => a.startsWith('--workers='))
      .map((a) => int.tryParse(a.substring(10)))
      .whereType<int>()
      .toList();
  final base = ServiceConfig.load();
  final config = cliRoots.isEmpty
      ? base
      : ServiceConfig(
          roots: cliRoots.map((r) => r.endsWith('/') ? r : '$r/').toList(),
          extraExcludes: base.extraExcludes,
          includeBinary: base.includeBinary,
          includeArchive: base.includeArchive,
        );
  final store = IndexStore();
  final scanner = Scanner(config, store, workers: cliWorkers.isEmpty ? null : cliWorkers.first);

  final loaded = await Scanner.loadCache(store);
  final server = ApiServer(store, scanner);
  await server.bind();

  stdout.writeln('');
  stdout.writeln('  Mediary · 本机索引服务');
  stdout.writeln('  ---------------------------------------------');
  stdout.writeln('  地址      http://127.0.0.1:${server.port}');
  stdout.writeln('  平台      ${Platform.operatingSystem}');
  stdout.writeln('  扫描范围  ${config.roots.join('  ')}');
  stdout.writeln('  并发      ${scanner.poolWorkers} 个解码 worker / ${Platform.numberOfProcessors} 逻辑核 · 进程优先级 $priorityLabel');
  stdout.writeln('  缓存      ${loaded ? '${store.total} 个文件' : '无（首次全量扫描）'}');
  stdout.writeln('  端口      仅监听 127.0.0.1，不对外网开放');
  stdout.writeln('');

  if (args.contains('--scan-now') || !loaded) {
    unawaited(scanner.start());
  } else {
    // 有缓存时也做一次增量检查，保证启动即最新；先让界面用上缓存。
    // 改成：缓存 6 小时内有效就直接用，不再启动即全量重扫。
    //
    // 原来这里无条件 scanner.start()：18 万个文件、每个都要探测元数据，
    // 一启动就占满一个核跑好几分钟，`scanning` 长时间为 true，应用侧
    // 「正在更新…」常亮——那个小转圈是 `AnimationController..repeat()`，
    // 只要它在树上引擎就按垂直同步一直出帧（这台 165 Hz 机器上实测
    // 165 fps / 1.6 核）。要立刻刷新走 POST /api/rescan，界面已经接了。
    final age = store.generatedAt == null
        ? null
        : DateTime.now().difference(store.generatedAt!);
    if (args.contains('--reuse-cache') ||
        (age != null && age < const Duration(hours: 24))) {
      _log('scan skipped · cache ${age?.inMinutes} min old');
      stdout.writeln(
          '  索引      缓存 ${age?.inMinutes} 分钟前生成，跳过启动扫描（需要重扫用 /api/rescan）');
    } else {
      unawaited(scanner.start());
    }
  }

  ProcessSignal.sigint.watch().listen((_) async {
    _log('shutting down');
    await server.close();
    exit(0);
  });
}
