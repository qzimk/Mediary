// MED-IARY CONTRACT
// 职责：索引服务入口组装。
// 边界：只组装配置、扫描器与 API 并启动；业务逻辑留在 lib。
// 红线：入口不得新增业务逻辑，新逻辑进对应模块。
// 回归：dart analyze；dart test。
// END CONTRACT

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

import 'package:mediary_service/apply_update.dart';
import 'package:mediary_service/app_icon.dart';
import 'package:mediary_service/audio_probe.dart';
import 'package:mediary_service/dir_enum.dart';
import 'package:mediary_service/image_probe.dart';
import 'package:mediary_service/mediary_error.dart';
import 'package:mediary_service/query.dart';
import 'package:mediary_service/singleton.dart';
import 'package:mediary_service/thumb_gen.dart';
import 'package:mediary_service/web_snap.dart';

const String kTag = 'mediary-local-scan';

/// 单例锁句柄：shutdown 时释放，强杀残留由下次启动回收。
final ServiceSingleton kSingleton = ServiceSingleton(tag: kTag);

/// v3：条目多了 `t`（EXIF 拍摄时间）与 `c`（相机）。
/// v4：条目多了 `W/H`（解码后的真实尺寸）、`x`（64 位 dHash，十六进制串）、
///     `g`（平均色）、`lu`（明度）。版本一升旧缓存自动作废，客户端不需要迁移逻辑。
/// v8：EXIF 读取扩到 PNG 的 `eXIf` 块，并把体积门槛从 2048 降到 512。旧缓存里
///     这两类文件的拍摄时间是空的，且「大小+修改时间」没变就不会被重读——
///     不升版本，它们会永远停在空值上。代价是升级后的一次全量重扫。
/// v9：索引按盘记账（`drives`），并把「盘」变成唯一的索引单位——启动不再
///     自动全量扫，每个盘第一次索引必须由用户显式发起。
const int kIndexVersion = 9;
const int kDefaultPort = 8790;
const int kPortSpan = 10;

/// 索引条目上限。原先 20 万，实测本机索引已到 203068 条——上限先于
/// 盘扫完就把后面的目录截断了。抬到 100 万：缓存文件与内存随条数线性涨
/// （20 万时缓存约 6 MB），真正的约束是界面侧的视图计算与门禁的内存口径，
/// 不是这个数本身；再往上抬之前先看门禁读数。
const int kMaxEntries = 1000000;

/* ------------------------------------------------------------------ */
/* 配置                                                                */
/* ------------------------------------------------------------------ */

class ServiceConfig {
  ServiceConfig({
    required this.roots,
    required this.extraExcludes,
    required this.autoExcludes,
    required this.includeBinary,
    required this.includeArchive,
  });

  final List<String> roots;
  final Set<String> extraExcludes;

  /// 自动排除的目录全路径（小写）：单目录文件数超 5 万时加入，可在设置取消。
  final Set<String> autoExcludes;
  final bool includeBinary;
  final bool includeArchive;

  static ServiceConfig load() {
    final file = File(_configPath());
    if (file.existsSync()) {
      try {
        final map = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
        final roots = (map['roots'] as List?)?.cast<String>();
        return ServiceConfig(
          roots: (roots == null || roots.isEmpty)
              ? defaultRoots()
              : roots.map(_normalizeRoot).toList(),
          extraExcludes: ((map['exclude'] as List?) ?? const [])
              .cast<String>()
              .map((e) => e.toLowerCase())
              .toSet(),
          autoExcludes: ((map['autoExclude'] as List?) ?? const [])
              .cast<String>()
              .map((e) => e.replaceAll('\\', '/').toLowerCase())
              .toSet(),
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
      autoExcludes: <String>{},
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
      if (out.isEmpty)
        out.add('${Directory.current.path.replaceAll('\\', '/')}/');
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

  /// 持久化自动排除名单，保留配置里其它字段。
  void saveAutoExcludes() {
    try {
      final file = File(_configPath());
      var map = <String, dynamic>{};
      if (file.existsSync()) {
        final decoded = jsonDecode(file.readAsStringSync());
        if (decoded is Map) map = decoded.cast<String, dynamic>();
      }
      map['autoExclude'] = autoExcludes.toList()..sort();
      file.writeAsStringSync(jsonEncode(map));
    } catch (_) {}
  }
}

/* ------------------------------------------------------------------ */
/* 重复 / 相似图片                                                      */
/* ------------------------------------------------------------------ */

/// dHash 十六进制串拆成高低两个 32 位整数。聚类前每条只解析一次：
/// 旧版在每一对比较里对两个串各 parse 两次，比较次数乘上解析成本，
/// 是 O(n²) 之外再叠一层大常数。
(int, int) _hashParts(String s) => (
      int.parse(s.substring(0, 8), radix: 16),
      int.parse(s.substring(8), radix: 16),
    );

/// 32 位 popcount（SWAR 位并行计数，常数步）。
int _pop(int v) {
  var x = v & 0xFFFFFFFF;
  x -= (x >> 1) & 0x55555555;
  x = (x & 0x33333333) + ((x >> 2) & 0x33333333);
  return (((x + (x >> 4)) & 0x0F0F0F0F) * 0x01010101) >> 24;
}

int _hammingParts(int ha, int la, int hb, int lb) =>
    _pop(ha ^ hb) + _pop(la ^ lb);

/// 相似分组的结果缓存：键是索引的生成时间，扫描一结束自然失效。
Map<String, Object?>? _dupCache;
DateTime? _dupCacheFor;

/// 供 `dup` 检索词用：所有「存在重复副本」的路径。与分组结果同一份缓存。
Set<String>? _dupPathCache;
DateTime? _dupPathCacheFor;

Future<Set<String>> _dupPathSet(IndexStore store) async {
  final gen = store.generatedAt;
  if (_dupPathCache != null && _dupPathCacheFor == gen) return _dupPathCache!;
  // dup 检索词也不能在服务主线程同步算聚类：走 isolate 异步版。
  final payload = await duplicatePayloadAsync(store);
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
/// 候选对用多索引哈希生成，不做全对比较：64 位哈希切 4 段 16 位，
/// 汉明距离 ≤6 的两条必有一段距离 ≤1，枚举该段邻居查桶即可。
/// 期望复杂度 O(n + 候选对数)；极端情况下大量条目哈希高度聚集
/// （如海量同哈希截图）候选会退化，仍在 isolate 里跑、不堵主线程，
/// 且结果按索引版本缓存。
Future<Map<String, Object?>>? _dupInFlight;
DateTime? _dupInFlightFor;

Future<Map<String, Object?>> duplicatePayloadAsync(IndexStore store) {
  final gen = store.generatedAt;
  if (_dupCache != null && _dupCacheFor == gen) return Future.value(_dupCache!);
  // stale-while-revalidate：generatedAt 每次 put/remove 都变，缓存几乎
  // 永远失效；有旧结果先回旧的，后台重算，不让请求等聚类。
  if (_dupCache != null) {
    if (_dupInFlight == null) {
      final entries0 = store.entries.values.toList();
      _dupInFlight =
          Isolate.run(() => _duplicateCompute(entries0, gen)).then((payload) {
        _dupCache = payload;
        _dupCacheFor = gen;
        _dupInFlight = null;
        return payload;
      });
      _dupInFlightFor = gen;
    }
    return Future.value(_dupCache!);
  }
  // 在飞去重：并发请求共用同一次 isolate 计算，不重复算。
  if (_dupInFlight != null && _dupInFlightFor == gen) return _dupInFlight!;
  final entries = store.entries.values.toList();
  final future =
      Isolate.run(() => _duplicateCompute(entries, gen)).then((payload) {
    _dupCache = payload;
    _dupCacheFor = gen;
    if (_dupInFlightFor == gen) _dupInFlight = null;
    return payload;
  });
  _dupInFlight = future;
  _dupInFlightFor = gen;
  return future;
}

Map<String, Object?> _duplicateCompute(List<Entry> all, DateTime? gen) {
  final items = <Entry>[];
  for (final e in all) {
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

  // 预解析哈希与几何量：每条只算一次，候选比较里只剩整数运算。
  final n = items.length;
  final hi = List<int>.filled(n, 0), lo = List<int>.filled(n, 0);
  final chi = List<int?>.filled(n, null), clo = List<int?>.filled(n, null);
  final ratio = List<double>.filled(n, 0), area = List<int>.filled(n, 0);
  for (var i = 0; i < n; i++) {
    final e = items[i];
    final parts = _hashParts(e.dhash!);
    hi[i] = parts.$1;
    lo[i] = parts.$2;
    final c = e.dhash2;
    if (c != null) {
      final center = _hashParts(c);
      chi[i] = center.$1;
      clo[i] = center.$2;
    }
    ratio[i] = e.width! / e.height!;
    area[i] = e.width! * e.height!;
  }

  // 多索引哈希：64 位切 4 段 16 位，总距离 ≤6 则必有一段距离 ≤1
  // （四段都 ≥2 时总距离 ≥8）。每段枚举自身 + 16 个一位翻转邻居查桶，
  // 每条 68 次查表，候选量远小于全对比较。桶增量建：处理 i 时桶里
  // 只有 j<i；同一对可能多段命中，用小 Set 去重（只装当前 i 的候选）。
  int segment(int i, int s) =>
      s < 2 ? (lo[i] >> (s * 16)) & 0xFFFF : (hi[i] >> ((s - 2) * 16)) & 0xFFFF;

  final segBuckets = <int, List<int>>{};
  for (var i = 0; i < n; i++) {
    final candidates = <int>{};
    for (var s = 0; s < 4; s++) {
      final v = segment(i, s);
      final exact = segBuckets[(s << 16) | v];
      if (exact != null) candidates.addAll(exact);
      for (var b = 0; b < 16; b++) {
        final bucket = segBuckets[(s << 16) | (v ^ (1 << b))];
        if (bucket != null) candidates.addAll(bucket);
      }
    }
    for (final j in candidates) {
      if ((ratio[i] - ratio[j]).abs() > 0.08) continue;
      final big = area[i] > area[j] ? area[i] : area[j];
      final small = area[i] > area[j] ? area[j] : area[i];
      if (small == 0 || big / small > 4) continue;
      // 两道关：全幅结构像，且中央那一块也像。
      // 只看全幅会把「同一种界面的不同截图」判成重复——实测两张
      // 相隔一天的 PixPin 截图 full-frame 汉明是 0，中央裁切后立刻分开。
      if (_hammingParts(hi[i], lo[i], hi[j], lo[j]) > 6) continue;
      final ca = chi[i], cb = chi[j];
      if (ca != null &&
          cb != null &&
          _hammingParts(ca, clo[i]!, cb, clo[j]!) > 4) {
        continue;
      }
      union(i, j);
    }
    for (var s = 0; s < 4; s++) {
      (segBuckets[(s << 16) | segment(i, s)] ??= <int>[]).add(i);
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
    this.audioProbed = false,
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

  /// 视频音轨探过没有（探过仍无音频也要记，防每次扫描反复探）。
  final bool audioProbed;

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
        audioProbed: audioProbed,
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
          audioProbed: audioProbed,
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
        if (audioProbed) 'ap': 1,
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
      audio: (m['au'] is Map)
          ? AudioMeta.fromJson((m['au'] as Map).cast<String, Object?>())
          : null,
      audioProbed: m['ap'] == 1,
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
    final cameraText = [make, model]
        .where((s) => s != null && s.trim().isNotEmpty)
        .join(' ')
        .trim();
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
  if (b.length > 8 &&
      ((b[0] == 0x49 && b[1] == 0x49) || (b[0] == 0x4D && b[1] == 0x4D)))
    return 0;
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
    if (b[i + 4] == 0x49 &&
        b[i + 5] == 0x44 &&
        b[i + 6] == 0x41 &&
        b[i + 7] == 0x54) {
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
  if (y == null ||
      mo == null ||
      d == null ||
      h == null ||
      mi == null ||
      se == null) return null;
  if (y < 1900 || mo < 1 || mo > 12 || d < 1 || d > 31) return null;
  return DateTime(y, mo, d, h, mi, se).millisecondsSinceEpoch;
}

/* ------------------------------------------------------------------ */
/* 索引状态                                                            */
/* ------------------------------------------------------------------ */

/// 扫描状态机：idle → queued → scanning → finalizing →
/// done/cancelled/failed。结束只认终态阶段，不靠计数猜。
/// [found] 是本轮新确认数、[files] 是 preserved+found，两者同一
/// runId 内只增不减；新一轮 runId+1 后 found 从 0 起，界面按
/// runId 分段显示，数字不会跨轮摆动。
class ScanState {
  bool scanning = false;
  String phase = 'idle';
  int runId = 0;
  int found = 0;
  int files = 0;
  String error = '';
  final List<String> queuedDrives = [];

  bool get terminal =>
      phase == 'done' || phase == 'cancelled' || phase == 'failed';

  void reportFound(int base, int total) {
    final f = total - base;
    if (f > found) found = f;
    if (total > files) files = total;
  }

  int dirs = 0;
  int skippedDirs = 0;
  String current = '';

  /// 正在索引哪个盘（大写盘符）。`scanning=false` 时保留最后一个盘。
  String drive = '';

  /// 本轮是「用户显式要的重扫」还是「文件变更后的脏目录增量」。
  /// 界面上这两件事的说法不同，别混成一句话。
  String kind = '';

  bool paused = false;
  bool cancelled = false;

  /// 分段计时（本轮累计）：枚举 / 记账 / 内容补算各占多少。
  /// 优化顺序靠这个定，不靠猜（2026-12-30 索引对齐）。
  int enumMs = 0;
  int bookMs = 0;
  int backfillMs = 0;

  /// 内容补算进度：文件名层先可用，EXIF/音频/像素后台补。
  int backfillTotal = 0;
  int backfillDone = 0;
  int backfillPending = 0;

  /// 本轮云占位文件数：只记账不探针（读=触发云端下载）。
  int cloudPlaceholders = 0;
  DateTime? startedAt;
  DateTime? finishedAt;

  /// 这一轮已经写完的盘（多盘全量扫描时用来画进度）。
  final List<String> doneDrives = [];

  Map<String, Object?> toJson() => {
        'scanning': scanning,
        'phase': phase,
        'runId': runId,
        'found': found,
        'files': files,
        'error': error,
        'queuedDrives': queuedDrives,
        'dirs': dirs,
        'skippedDirs': skippedDirs,
        'current': current,
        'drive': drive,
        'kind': kind,
        'paused': paused,
        'cancelled': cancelled,
        'doneDrives': doneDrives,
        'enumMs': enumMs,
        'bookMs': bookMs,
        'backfillMs': backfillMs,
        'backfillTotal': backfillTotal,
        'backfillDone': backfillDone,
        'backfillPending': backfillPending,
        'cloudPlaceholders': cloudPlaceholders,
        'startedAt': startedAt?.toIso8601String(),
        'finishedAt': finishedAt?.toIso8601String(),
      };
}

class IndexStore {
  final Map<String, Entry> entries = {};
  final ScanState state = ScanState();
  List<Entry>? _sortedCache;
  DateTime? generatedAt;

  /// 每个盘最后一次索引完成的时间。**索引的单位是盘**：没有这个键的盘
  /// 就是「还没索引过」，界面会把它显示成待索引，而不是悄悄给一份空列表。
  final Map<String, DateTime> driveScanAt = {};

  /// 索引内容版本。应用侧靠它判断「服务端数据变了」，只在真正改动条目时 +1。
  int rev = 0;

  int get total => entries.length;

  /// 每盘条目数。一次遍历算完按 rev 缓存：`/api/drives` 每 12 秒被问一次，
  /// 每个盘各扫一遍二十万条是纯浪费。
  Map<String, int> _driveCounts = const {};
  int _driveCountsRev = -1;

  Map<String, int> get driveCounts {
    if (_driveCountsRev == rev) return _driveCounts;
    final map = <String, int>{};
    for (final e in entries.values) {
      final d = driveKeyOf(e.path);
      map[d] = (map[d] ?? 0) + 1;
    }
    _driveCounts = map;
    _driveCountsRev = rev;
    return map;
  }

  /// 某个盘在索引里的条目数。
  int countOfDrive(String letter) => driveCounts[letter] ?? 0;

  /// 父目录 → 直接位于这一层的条目路径。按 rev 缓存一份。
  ///
  /// 脏目录增量要回答两个问题：「这个目录下已经有条目了吗」「这一层哪些条目
  /// 没了」。早先这两个问题都是「每问一次就把二十万条全扫一遍」，一个目录几
  /// 百个子项乘下来就是上亿次前缀比较——实测把服务进程按在一个核上，`/api/watch`
  /// 十几秒不响应，用户那边的请求全部排队。改成一次建表 + 哈希查找。
  Map<String, List<String>> _byParent = const {};
  int _byParentRev = -1;

  Map<String, List<String>> get byParent {
    if (_byParentRev == rev) return _byParent;
    final map = <String, List<String>>{};
    for (final path in entries.keys) {
      final slash = path.lastIndexOf('/');
      if (slash <= 0) continue;
      (map[path.substring(0, slash)] ??= <String>[]).add(path);
    }
    _byParent = map;
    _byParentRev = rev;
    return map;
  }

  /// 按修改时间倒序的条目列表，排序结果缓存：索引不变时 /api/index 不再
  /// 每次请求都对二十万条做全量排序（排序本身会长时间占住事件循环）。
  List<Entry> get sortedByModified {
    final cached = _sortedCache;
    if (cached != null) return cached;
    final list = entries.values.toList();
    list.sort((a, b) => b.modifiedMs.compareTo(a.modifiedMs));
    _sortedPos = {
      for (var i = 0; i < list.length; i++) list[i].path: i,
    };
    return _sortedCache = list;
  }

  Map<String, int> _sortedPos = const {};

  void replaceAll(Map<String, Entry> next) {
    entries
      ..clear()
      ..addAll(next);
    _sortedCache = null;
    generatedAt = DateTime.now();
    rev++;
  }

  /// 单条替换。批量写元数据会连着改几百条，走 [replaceAll] 等于把整个索引
  /// 换一遍——既没必要，也会让排序缓存每次都被推倒重排。
  void put(Entry e) {
    final prev = entries[e.path];
    entries[e.path] = e;
    // 补算写回不改 modifiedMs、路径不变：原位替换排序缓存那一格，
    // 不推倒重排。旧版每批补算（64 条）rev++ 并清缓存，索引期间
    // 应用一取 /api/index 就在服务事件循环上重排 24 万条（实测
    // ~120ms/次），横幅轮询与打开文件全排在后面。
    final cached = _sortedCache;
    final pos = _sortedPos[e.path];
    if (cached != null &&
        pos != null &&
        prev != null &&
        prev.modifiedMs == e.modifiedMs &&
        pos < cached.length &&
        cached[pos].path == e.path) {
      cached[pos] = e;
    } else {
      _sortedCache = null;
      _sortedPos = const {};
    }
    generatedAt = DateTime.now();
    rev++;
  }

  /// 补算写回：不抬 rev（批末统一抬）、不推倒排序缓存。
  void putBackfill(Entry e) {
    final prev = entries[e.path];
    entries[e.path] = e;
    final cached = _sortedCache;
    final pos = _sortedPos[e.path];
    if (cached != null &&
        pos != null &&
        prev != null &&
        prev.modifiedMs == e.modifiedMs &&
        pos < cached.length &&
        cached[pos].path == e.path) {
      cached[pos] = e;
    } else if (cached != null) {
      _sortedCache = null;
      _sortedPos = const {};
    }
  }

  /// 单条摘除（文件被删掉了）。返回被摘掉的那条，没摘到返回 null。
  Entry? remove(String path) {
    final gone = entries.remove(path);
    if (gone != null) {
      _sortedCache = null;
      generatedAt = DateTime.now();
      rev++;
    }
    return gone;
  }

  Map<String, Object?> toJson(List<String> roots) => {
        'tag': kTag,
        'version': kIndexVersion,
        'generatedAt': (generatedAt ?? DateTime.now()).toIso8601String(),
        'roots': roots,
        'stats': {'total': total},
        'drives': {
          for (final e in driveScanAt.entries) e.key: e.value.toIso8601String(),
        },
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
    driveScanAt.clear();
    final drives = map['drives'];
    if (drives is Map) {
      drives.forEach((k, v) {
        final t = v is String ? DateTime.tryParse(v) : null;
        if (t != null) driveScanAt['$k'] = t;
      });
    }
    // 老缓存（v8 及以前）没有按盘记账。里面已经有条目的盘，就是「在
    // generatedAt 那一刻索引过」——按这个补齐，否则升级后每个盘都会被判成
    // 「从没索引过」，界面上每进一个盘都要弹一次许可条。
    final stamp = generatedAt ?? DateTime.now();
    for (final d in driveCounts.keys) {
      if (d == '/') continue;
      driveScanAt.putIfAbsent(d, () => stamp);
    }
  }
}

/// 路径属于哪个盘（大写盘符字母）。非 Windows 路径统一归到 `/`。
String driveKeyOf(String path) {
  if (path.length < 2 || path.codeUnitAt(1) != 0x3A /* : */) return '/';
  var c = path.codeUnitAt(0);
  if (c >= 0x61 && c <= 0x7A) c -= 0x20;
  if (c < 0x41 || c > 0x5A) return '/';
  return String.fromCharCode(c);
}

/// 盘根是否在线。「设备未就绪」的空光驱 / 已拔的移动盘会在 `existsSync` 抛错，
/// 一律按离线处理——离线不是错误，是这一层要如实呈现的一种状态。
bool driveOnline(String letter) {
  if (letter == '/') return true;
  return ServiceConfig._safeIsDir('$letter:/');
}

/* ------------------------------------------------------------------ */
/* 卷类型与卷标（Windows）                                              */
/* ------------------------------------------------------------------ */

DynamicLibrary? _kernel32;
DynamicLibrary? _msvcrt;

/// 一块盘是哪一类载体：`fixed` / `removable` / `remote` / `cdrom` /
/// `ramdisk` / `unknown`。
///
/// 界面靠它区分「本机磁盘 / U 盘 / 映射网络盘」，而不是把所有盘符都画成
/// 同一个图标。非 Windows 一律报 `fixed`（挂载点语义由上层再细分）。
String volumeTypeOf(String letter) {
  if (!Platform.isWindows || letter.length != 1) return 'fixed';
  try {
    final kernel = _kernel32 ??= DynamicLibrary.open('kernel32.dll');
    final crt = _msvcrt ??= DynamicLibrary.open('msvcrt.dll');
    final getDriveType = kernel.lookupFunction<Uint32 Function(Pointer<Uint16>),
        int Function(Pointer<Uint16>)>('GetDriveTypeW');
    final malloc = crt.lookupFunction<Pointer<Uint8> Function(IntPtr),
        Pointer<Uint8> Function(int)>('malloc');
    final free = crt.lookupFunction<Void Function(Pointer<Uint8>),
        void Function(Pointer<Uint8>)>('free');
    final p = malloc(8).cast<Uint16>();
    p[0] = letter.codeUnitAt(0);
    p[1] = 0x3A; // :
    p[2] = 0x5C; // backslash
    p[3] = 0;
    final type = getDriveType(p);
    free(p.cast<Uint8>());
    return switch (type) {
      2 => 'removable',
      3 => 'fixed',
      4 => 'remote',
      5 => 'cdrom',
      6 => 'ramdisk',
      _ => 'unknown',
    };
  } catch (_) {
    return 'unknown';
  }
}

/// 卷标（用户在资源管理器里给盘起的名字）。取不到就是空串，不编造。
String volumeLabelOf(String letter) {
  if (!Platform.isWindows || letter.length != 1) return '';
  try {
    final kernel = _kernel32 ??= DynamicLibrary.open('kernel32.dll');
    final crt = _msvcrt ??= DynamicLibrary.open('msvcrt.dll');
    final getInfo = kernel.lookupFunction<
        Int32 Function(
            Pointer<Uint16>,
            Pointer<Uint16>,
            Uint32,
            Pointer<Uint32>,
            Pointer<Uint32>,
            Pointer<Uint32>,
            Pointer<Uint16>,
            Uint32),
        int Function(
            Pointer<Uint16>,
            Pointer<Uint16>,
            int,
            Pointer<Uint32>,
            Pointer<Uint32>,
            Pointer<Uint32>,
            Pointer<Uint16>,
            int)>('GetVolumeInformationW');
    final malloc = crt.lookupFunction<Pointer<Uint8> Function(IntPtr),
        Pointer<Uint8> Function(int)>('malloc');
    final free = crt.lookupFunction<Void Function(Pointer<Uint8>),
        void Function(Pointer<Uint8>)>('free');

    final root = malloc(8).cast<Uint16>();
    root[0] = letter.codeUnitAt(0);
    root[1] = 0x3A;
    root[2] = 0x5C;
    root[3] = 0;
    const labelChars = 256;
    final label = malloc(labelChars * 2).cast<Uint16>();
    final fsName = malloc(64 * 2).cast<Uint16>();
    final ok =
        getInfo(root, label, labelChars, nullptr, nullptr, nullptr, fsName, 64);
    var out = '';
    if (ok != 0) {
      final buf = StringBuffer();
      for (var i = 0; i < labelChars; i++) {
        final c = label[i];
        if (c == 0) break;
        buf.writeCharCode(c);
      }
      out = buf.toString().trim();
    }
    free(root.cast<Uint8>());
    free(label.cast<Uint8>());
    free(fsName.cast<Uint8>());
    return out;
  } catch (_) {
    return '';
  }
}

/// 变更通知溢出（或目录句柄失效）后「整盘都脏了」的盘。服务不会自动跑整盘
/// 增量——那是重活，得由界面上的许可条发起，跑完再清掉这个标记。
final Set<String> kStaleDrives = <String>{};

/* ------------------------------------------------------------------ */
/* 扫描器                                                              */
/* ------------------------------------------------------------------ */

/// 收纳范围内的扩展名（目标书 v3.6）：媒体、可展示网页、有阅读意义的文档。
/// 源码、配置、结构化/表格数据、归档、字体、程序文件一律不收。
const Set<String> _mediaExts = {
  // images
  'jpg', 'jpeg', 'jpe', 'png', 'gif', 'webp', 'bmp', 'tif', 'tiff', 'avif',
  'heic', 'ico', 'svg',
  // 位图/矢量全格式（2027-01-01，与 app extKindMap 同步，矩阵测试守）
  'jfif', 'pjpeg', 'pjp', 'jfi', 'apng', 'cur', 'ani', 'dib',
  'heif', 'heics', 'heifs', 'hif', 'avifs', 'jxl', 'jp2', 'j2k',
  'jpf', 'jpx', 'jpm', 'j2c', 'jpc', 'tga', 'icb', 'vda',
  'pcx', 'pnm', 'pbm', 'pgm', 'ppm', 'pam', 'pfm', 'exr',
  'hdr', 'rgbe', 'qoi', 'dds', 'ktx', 'ktx2', 'xbm', 'xpm',
  'mpo', 'wbmp', 'jxr', 'hdp', 'wdp', 'jng', 'mng', 'fpx',
  'pcd', 'pict', 'pct', 'ras', 'sun', 'sgi', 'rgb', 'rgba',
  'bw', 'int', 'inta', 'xwd', 'cin', 'dpx', 'fits', 'fit',
  'fts', 'flif', 'bpg', 'miff', 'otb', 'sct', 'vtf', 'astc',
  'pvr', 'basis', 'iff', 'ilbm', 'lbm', 'koa', 'ora', 'icns',
  'ecw', 'jls', 'cr2', 'cr3', 'crw', 'nef', 'nrw', 'arw',
  'srf', 'sr2', 'dng', 'orf', 'rw2', 'raf', 'srw', 'pef',
  'erf', 'kdc', 'dcr', 'mos', 'mrw', 'x3f', 'iiq', '3fr',
  'fff', 'gpr', 'rwl', 'mef', 'svgz', 'emf', 'wmf', 'emz',
  'wmz', 'vsd', 'vsdx', 'vss', 'vssx', 'vst', 'vstx', 'vdx',
  'vsdm', 'vssm', 'vstm', 'drawio', 'dio', 'mmd', 'mermaid', 'puml',
  'plantuml', 'pu', 'iuml', 'wsd', 'dot', 'gv', 'xmind', 'mm',
  'mindnode', 'mind', 'mmap', 'opml', 'excalidraw', 'excalidrawlib', 'tldraw', 'tldr',
  'dia', 'odg', 'otg', 'fodg', 'sxd', 'graffle', 'cgm', 'hpgl',
  'plt', 'hgl', 'ipe', 'gml', 'graphml', 'gexf', 'drw', 'wpg',
  'cmx',
  // video
  'mp4', 'm4v', 'mov', 'webm', 'mkv', 'avi', 'ogv', 'wmv', 'flv', 'asf',
  'mpg', 'mpeg', 'mpe', 'm2ts', 'mts', '3gp', '3g2', 'f4v',
  'rm', 'rmvb', 'vob', 'qt',
  '264', '265', '360', '3gp2', '3gpp', '3gpp2', 'amv', 'av1', 'avc', 'axv',
  'bik', 'bk2', 'cine', 'cpk', 'dif', 'divx', 'dpg', 'dv', 'dvr', 'dvr-ms',
  'dxa', 'evo', 'f4p', 'film', 'flc', 'fli', 'gifv', 'gxf', 'h261', 'h263',
  'h264', 'h265', 'hevc', 'insv', 'ivf', 'lrf', 'lrv', 'm1v', 'm2p', 'm2t',
  'm2v', 'm4s', 'mj2', 'mk3d', 'mjpg', 'mod', 'mods', 'moflex', 'mp4v',
  'mpeg4', 'mpg4', 'mpv', 'mtv', 'mve', 'mxf', 'nut', 'ogx', 'pva', 'rec',
  'roq', 'smk', 'swf', 'tod', 'tp', 'trp', 'viv', 'vivo', 'vmd', 'vp8',
  'vp9', 'vro', 'wm', 'wtv', 'xvid', 'y4m',
  'crf', 'drc', 'gvi', 'mp2v', 'mpeg1', 'mpeg2', 'mpv2', 'mxg', 'nsv', 'nuv', 'ogm', 'ps', 'rpl', 'thp', 'tts', 'txd', 'xesc', 'r3d', 'braw', 'ari', 'arx', 'crm', 'nev', 'h266', 'vvc', 'jxs',
  // audio
  'mp3', 'wav', 'aac', 'm4a', 'flac', 'ogg', 'oga', 'opus', 'wma', 'aiff', 'aif',
  '669', '8svx', 'aa', 'aax', 'ac3', 'ac4', 'adx', 'aifc', 'amb', 'amr',
  'amf', 'ape', 'ast', 'at3', 'at9', 'au', 'awb', 'bfstm', 'bonk', 'brstm',
  'bwf', 'c2', 'caf', 'dff', 'dsf', 'dsm', 'dss', 'dts', 'dtshd', 'dtsma',
  'dvf', 'eac3', 'ec3', 'f4a', 'f4b', 'far', 'gdm', 'gsm', 'gym', 'hca',
  'hes', 'ilbc', 'it', 'kar', 'kss', 'm4b', 'm4p', 'm4r', 'med', 'mid',
  'midi', 'mka', 'mlp', 'mmf', 'mp+', 'mp1', 'mp2', 'mpa', 'mpc', 'mpp',
  'msv', 'mtm', 'nmf', 'nsf', 'nsfe', 'ofr', 'ofs', 'okt', 'oma', 'omg',
  'psm', 'ptm', 'ra', 'ram', 'rf64', 'rmi', 's3m', 'sap', 'sd2', 'shn',
  'sid', 'snd', 'son', 'spc', 'spx', 'stm', 'tak', 'thd', 'tta', 'ult',
  'uni', 'vgm', 'vgz', 'voc', 'vox', 'w64', 'weba', 'wv', 'xi', 'xm',
  '3ga', 'a52', 'adt', 'adts', 'aob', 'm5p', 'mpga', 'mus', 'qcp', 'vqf', 'xa', 'iamf', 'mha1', 'mhm1', 'alac',
  // documents
  'pdf', 'md', 'markdown', 'txt', 'log', 'epub',
  'docx', 'doc', 'rtf', 'xlsx', 'xls', 'pptx', 'ppt', 'pps', 'ppsx', 'key',
  'odt', 'ods', 'odp',
  // web pages (kept: renderable page stays in the visual centre)
  // 网页快捷方式同规则收纳：能截图作缩略图，截不到显示浏览器图标。
  'html', 'htm', 'url', 'webloc',
  // design / model
  'psd', 'ai', 'fig', 'sketch', 'glb', 'gltf', 'obj', 'fbx', 'stl',
  // 工程源文件（v3.10 起收纳）。只收「打开的工程」，不收编译/导入中间产物
  // —— `.asset` `.meta` `.pak` `.manifest` `.dat` `.pdb` 这些仍一律不收。
  // 3D：建模 / 场景 / 雕刻 / CAD 实体
  'skp', 'blend', 'blend1', 'max', 'c4d', 'ma', 'mb', '3dm', '3ds', 'dae',
  'ply',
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
const Set<String> _binaryExts = {
  'exe',
  'dll',
  'so',
  'bin',
  'dmg',
  'iso',
  'msi',
  'sys',
  'pak'
};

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
  'windows', 'program files', 'program files (x86)', 'programdata',
  'windowsapps',
  r'$recycle.bin', 'system volume information', 'recovery', r'$windows.~bt',
  r'$windows.~ws',
  'perflogs', 'config.msi', 'msocache',
  // 用户缓存 / 应用数据
  'appdata', 'application data', 'local settings',
  // 开发产物与依赖
  'node_modules', '.git', '.svn', '.hg', '__pycache__', '.cache', '.gradle',
  '.dart_tool', '.pub-cache', '.nuget', '.npm', '.m2', '.cargo', '.rustup',
  'target', 'build', 'dist', 'obj', '.next', '.nuxt', '.terraform',
  '.venv', 'venv', '.idea', '.vscode',
  // macOS
  'library', 'deriveddata', '.trash', '.trashes', '.spotlight-v100',
  '.fseventsd',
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

  _ProbePool({int? workers})
      : workers = (workers ?? defaultWorkers()).clamp(1, 32);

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

class _BackfillJob {
  const _BackfillJob(this.path, this.size, this.mtimeMs, this.ext,
      {required this.needExif,
      required this.needAudio,
      required this.needPixel});
  final String path;
  final int size;
  final int mtimeMs;
  final String ext;
  final bool needExif;
  final bool needAudio;
  final bool needPixel;
}

class Scanner {
  Scanner(this.config, this.store, {int? workers})
      : _pool = _ProbePool(workers: workers);

  final _ProbePool _pool;
  final DirEnumPool _enumPool =
      DirEnumPool((Platform.numberOfProcessors ~/ 2).clamp(2, 6));

  final ServiceConfig config;
  final IndexStore store;
  bool _running = false;

  /// 暂停：只挡「下一层目录」，不打断正在解码的那批——硬中断会让这批
  /// 像素元数据白算一遍。tray 的「暂停索引 / 恢复」改的就是它。
  bool paused = false;

  bool _cancelRequested = false;
  List<String>? _onlyDrives;
  String _kind = 'manual';

  /// 排队中的后续盘：扫 C 时点 D 不再静默丢弃，C 完自动接 D。
  final List<({List<String>? drives, String kind, Completer<void> done})>
      _queue = [];

  /// 脏目录增量与主扫描互斥：两者都写 found/replaceAll，并发会让
  /// 横幅计数在两份口径间跳、且互相覆盖条目。
  bool _dirtyRunning = false;
  int _baseCount = 0;

  /// 这一轮有多少条目是从缓存原样沿用的（没重新解码）。
  int _reused = 0;
  Completer<void>? _done;

  bool get running => _running;

  /// 本进程实际用的解码并发（日志与横幅都读这个）。
  int get poolWorkers => _pool.workers;

  Timer? _saveTimer;

  /// 上次真正写盘时的内容版本：`(rev, total)` 没变就不再写（见 [_saveCache]）。
  int _savedRev = -1;
  int _savedTotal = -1;

  /// 上次真正落盘的时刻：两次之间至少隔 30 秒（见 [saveCacheSoon]）。
  DateTime? _lastSaveAt;

  /// 单条改写不立刻落盘。
  ///
  /// 20 万条目压缩一次要几百毫秒；批量改 300 个文件就会连着压 300 次，
  /// 期间磁盘和 CPU 全被这个吃掉。这里攒 3 秒合并成一次，最后一次改动
  /// 一定会在 3 秒后落到磁盘上（进程被强杀最多丢最后 3 秒的索引更新，
  /// 而元数据本身早就写进文件了，重启扫描能重新校准）。
  void saveCacheSoon() {
    _saveTimer?.cancel();
    var delay = const Duration(seconds: 3);
    final last = _lastSaveAt;
    if (last != null) {
      // 两次落盘之间至少隔 30 秒：缓存只是「重启免扫」的加速副本，晚 30 秒
      // 没有任何风险；但每 3 秒重写一次 6 MB，就等于给自己造了一条持续的
      // 事件源（用户看到的「cache saved 反复刷」）。期间又改了就顺延。
      const minGap = Duration(seconds: 30);
      final since = DateTime.now().difference(last);
      if (since < minGap) {
        delay = minGap - since + const Duration(milliseconds: 200);
      }
    }
    _saveTimer = Timer(delay, () {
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

    // 云占位不读内容（见 _walkRoot）：只回记账条目。
    final cloudOnly = isCloudPlaceholderAttrs(fileAttrsSync(norm));
    ExifInfo? exif;
    if (!cloudOnly && _exifExts.contains(ext) && size > _exifMinBytes) {
      exif = await readExif(norm);
    }
    AudioMeta? audio;
    if (!cloudOnly &&
        (kAudioExts.contains(ext) || kVideoAudioExts.contains(ext)) &&
        size > 512) {
      audio = await probeAudio(norm, size: size);
    }
    final base = reusePixel ? store.entries[norm] : null;
    final needPixel = !cloudOnly &&
        base == null &&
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
      audioProbed: kVideoAudioExts.contains(ext),
    );
  }

  /// 请求扫描；正在扫则排队。返回是否排队（界面据此说清状态）。
  bool requestScan({List<String>? drives, String kind = 'manual'}) {
    if (_running) {
      final dup = _queue.any(
          (j) => j.drives?.join(',') == drives?.join(',') && j.kind == kind);
      if (!dup) {
        _queue.add((drives: drives, kind: kind, done: Completer<void>()));
        _syncQueued();
      }
      return true;
    }
    _running = true;
    _cancelRequested = false;
    _onlyDrives = drives;
    _kind = kind;
    _done = Completer<void>();
    unawaited(_run());
    return false;
  }

  Future<void> start({List<String>? drives, String kind = 'manual'}) {
    if (_running) {
      final c = Completer<void>();
      _queue.add((drives: drives, kind: kind, done: c));
      _syncQueued();
      return c.future;
    }
    requestScan(drives: drives, kind: kind);
    return _done!.future;
  }

  void _syncQueued() {
    store.state.queuedDrives
      ..clear()
      ..addAll([
        for (final j in _queue)
          ...(j.drives ?? const ['全部']).map((d) => d.toUpperCase()),
      ]);
  }

  /// 用户点「取消」：**不立刻抛异常**，让正在走的那一层把结果落盘后安静收尾。
  /// 丢掉已经扫完的目录等于让下一次重扫重付一遍代价。
  void cancel() {
    if (!_running) return;
    _cancelRequested = true;
    store.state.cancelled = true;
    // 取消连排队的一起取消，否则用户以为停了、下一盘又自己开扫。
    for (final j in _queue) {
      if (!j.done.isCompleted) j.done.complete();
    }
    _queue.clear();
    _syncQueued();
    _backfillQueue.clear();
    _backfillQueued.clear();
    store.state.backfillPending = 0;
    _log('scan cancel requested');
  }

  void pause() {
    if (paused) return;
    paused = true;
    store.state.paused = true;
    _log('scan paused');
  }

  void resume() {
    if (!paused) return;
    paused = false;
    store.state.paused = false;
    _log('scan resumed');
  }

  Future<void> _run() async {
    while (true) {
      await _runJob();
      if (_cancelRequested || _queue.isEmpty) break;
      final next = _queue.removeAt(0);
      _syncQueued();
      _onlyDrives = next.drives;
      _kind = next.kind;
      _done = next.done;
      _cancelRequested = false;
    }
    _running = false;
    _onlyDrives = null;
  }

  Future<void> _runJob() async {
    final started = DateTime.now();
    final roots = _rootsFor(_onlyDrives);
    // 等脏目录增量收尾再开扫，见 _dirtyRunning。
    if (_dirtyRunning) {
      store.state
        ..scanning = true
        ..phase = 'queued';
      while (_dirtyRunning && !_cancelRequested) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
    store.state
      ..scanning = true
      ..phase = 'scanning'
      ..runId += 1
      ..found = 0
      ..files = 0
      ..error = ''
      ..dirs = 0
      ..skippedDirs = 0
      ..enumMs = 0
      ..bookMs = 0
      ..backfillMs = 0
      ..backfillTotal = 0
      ..backfillDone = 0
      ..backfillPending = 0
      ..cloudPlaceholders = 0
      ..current = ''
      ..drive = ''
      ..kind = _kind
      ..cancelled = false
      ..paused = paused
      ..startedAt = started
      ..doneDrives.clear();
    _log(
        'scan start · roots=${roots.join(', ')} · kind=$_kind · workers=${_pool.workers}');

    // 只重扫指定盘时，其它盘的条目必须原样留下——否则「索引 C 盘」会把
    // D 盘的内容一起抹掉，用户看到的就是「点了一下，别的盘空了」。
    final found = <String, Entry>{};
    final rootPrefixes = roots.toList();
    for (final e in store.entries.values) {
      var inside = false;
      for (final r in rootPrefixes) {
        if (e.path.startsWith(r)) {
          inside = true;
          break;
        }
      }
      if (!inside) found[e.path] = e;
    }
    _reused = 0;
    _baseCount = found.length;
    store.state.files = _baseCount;
    final snapshot = Map<String, Entry>.from(store.entries);
    final startedRoots = <String>{};
    // 取消（或被暂停拖到超时）时还没轮到扫的盘：把它们原来的条目补回去。
    // 少了这一步，「扫全部盘」被中途取消就等于把后面那些盘的条目全抹掉
    // ——实测 S4 取消一次扫描，E 盘 8 万条从索引里凭空消失，界面显示空盘。
    void backfillUnstarted() {
      for (final root in roots) {
        if (startedRoots.contains(root)) continue;
        for (final e in snapshot.values) {
          if (e.path.startsWith(root)) found[e.path] = e;
        }
      }
    }

    try {
      for (final root in roots) {
        if (_cancelRequested) break;
        startedRoots.add(root);
        store.state.drive = driveKeyOf(root);
        await _walkRoot(root, found);
        // 取消是半程，不能标成扫完——否则界面以为这盘已索引完。
        if (!_cancelRequested) {
          store.driveScanAt[driveKeyOf(root)] = DateTime.now();
        }
        store.state.doneDrives.add(driveKeyOf(root));
        store.replaceAll(found);
        saveCacheSoon();
      }
      // 取消（或被暂停拖到超时）时还没轮到扫的盘：把它们原来的条目补回去。
      // 少了这一步，「扫全部盘」被中途取消就等于把后面那些盘的条目全抹掉
      // ——实测 S4 取消一次扫描，E 盘 8 万条从索引里凭空消失，界面显示空盘。
      backfillUnstarted();
      store.state.phase = 'finalizing';
      store.state.reportFound(_baseCount, found.length);
      store.replaceAll(found);
      await _saveCache();
      store.state.phase =
          _cancelRequested ? 'cancelled' : (roots.isEmpty ? 'failed' : 'done');
      // 文件名层已落账可用；内容补算后台跑，不挡扫描终态与横幅收尾。
      if (!_cancelRequested) _startBackfill();
      if (roots.isEmpty) store.state.error = '目标盘不在线';
      final ms = DateTime.now().difference(started).inMilliseconds;
      _log(
          'scan done · ${found.length} files · reused $_reused · ${(ms / 1000).toStringAsFixed(1)}s'
          '${_cancelRequested ? ' · cancelled' : ''}');
    } catch (e) {
      // 已经走完的目录是有价值的结果，不能因为最后一步抛异常就全丢：
      // 落一次盘，至少让这一轮的解码成果留在索引里。
      _log('scan failed · $e');
      store.state
        ..phase = 'failed'
        ..error = '$e';
      backfillUnstarted();
      if (found.isNotEmpty) {
        store.replaceAll(found);
        await _saveCache();
        _log('partial saved · ${found.length} files');
      }
    } finally {
      if (!store.state.terminal) {
        store.state.phase = _cancelRequested ? 'cancelled' : 'done';
      }
      store.state
        ..scanning = _queue.isNotEmpty
        ..current = ''
        ..finishedAt = DateTime.now();
      if (_queue.isEmpty) store.state.drive = '';
      _done?.complete();
    }
  }

  /// 盘符 → 扫描根。用户给的是 `C` 这样的字母；配置里是 `C:/`。
  List<String> _rootsFor(List<String>? drives) {
    if (drives == null || drives.isEmpty) return config.roots;
    final want = drives.map((d) => d.toUpperCase()).toSet();
    final out = <String>[];
    for (final r in config.roots) {
      if (want.contains(driveKeyOf(r))) out.add(r);
    }
    // 配置里没有的盘（用户后来插上的移动盘）按 `X:/` 现算，不用重启服务。
    for (final d in want) {
      if (d == '/') continue;
      if (out.any((r) => driveKeyOf(r) == d)) continue;
      final p = '$d:/';
      if (ServiceConfig._safeIsDir(p)) out.add(p);
    }
    return out;
  }

  /// 文件名层扫描：只记账（路径/大小/mtime），内容元数据进补算队列。
  ///
  /// 旧主干逐文件串行 await stat+EXIF+音频，图片探针攒批阻塞遍历——
  /// 2 万文件合成树实测 67.7s。现在：目录枚举走 isolate 池并行
  /// （Windows FindFirstFileExW 批量带回大小/时间，非 Windows 同步
  /// list+stat 在 worker 里），记账在主 isolate，EXIF/音频/像素全部
  /// 排进 [_backfill] 后台补算，扫描终态不再等内容层。
  Future<void> _walkRoot(String root, Map<String, Entry> found,
      {bool report = true}) async {
    final queue = <String>[root];
    var active = 0;
    final done = Completer<void>();
    final enumWatch = Stopwatch();
    final bookWatch = Stopwatch();

    void maybeDone() {
      if (queue.isEmpty && active == 0 && !done.isCompleted) {
        done.complete();
      }
    }

    Future<void> worker() async {
      while (true) {
        if (_cancelRequested || found.length >= kMaxEntries) {
          queue.clear();
          maybeDone();
          return;
        }
        while (paused && !_cancelRequested) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
        if (queue.isEmpty) {
          if (active == 0) {
            maybeDone();
            return;
          }
          await Future<void>.delayed(const Duration(milliseconds: 2));
          continue;
        }
        final dirPath = queue.removeLast();
        active++;
        try {
          if (report) store.state.current = dirPath;
          enumWatch.start();
          var children = await _enumPool.enumDir(dirPath);
          if (children == null) {
            // 枚举池/FFI 失败降级：旧异步列目录+逐文件 stat，扫描不挂。
            children = await _enumFallback(dirPath);
          }
          enumWatch.stop();
          if (children == null) {
            store.state.skippedDirs++;
            continue;
          }
          store.state.dirs++;
          final normDir = dirPath.replaceAll('\\', '/');
          if (children.length > 50000 &&
              normDir.split('/').where((s) => s.isNotEmpty).length > 1) {
            if (config.autoExcludes.add(normDir.toLowerCase())) {
              config.saveAutoExcludes();
            }
            store.state.skippedDirs++;
            continue;
          }
          bookWatch.start();
          final base = normDir.endsWith('/')
              ? normDir.substring(0, normDir.length - 1)
              : normDir;
          for (final child in children) {
            final name = child.name;
            if (name.startsWith('.')) continue;
            final path = '$base/$name';
            if (child.isDir) {
              if (_skipDir(name, path)) {
                store.state.skippedDirs++;
                continue;
              }
              queue.add(path);
              continue;
            }
            final lowerName = name.toLowerCase();
            if (_skipFileNames.contains(lowerName)) continue;
            if (lowerName.startsWith(r'~$') ||
                lowerName.endsWith('.tmp') ||
                lowerName.endsWith('.crdownload')) continue;
            final ext = _extOf(name);
            if (!_keepExt(ext)) continue;
            final size = child.size;
            final mtime = child.mtimeMs;
            if (size <= 0) continue;
            // 增量复用：path+size+mtime 没动就沿用旧条目（含已补算的
            // 内容元数据），不进补算队列。
            final prev = store.entries[path];
            final needAudioReprobe = kVideoAudioExts.contains(ext) &&
                prev != null &&
                !prev.audioProbed &&
                (prev.audio == null ||
                    (prev.audio!.sampleRate == null &&
                        !prev.audio!.hasTrack));
            if (prev != null &&
                prev.size == size &&
                prev.modifiedMs == mtime &&
                !needAudioReprobe) {
              found[path] = prev;
              _reused++;
              if (report) store.state.reportFound(_baseCount, found.length);
              continue;
            }
            // 只记账：内容字段先空，补算队列随后填。消费方对空字段
            // 本就有占位（宽高比默认、排序回退 mtime、dHash 缺席不聚类），
            // 补到后 rev++ 渐进修正。
            found[path] = Entry(
              path: path,
              name: name,
              dir: base,
              size: size,
              modifiedMs: mtime,
              shotMs: prev?.shotMs,
              camera: prev?.camera,
              width: prev?.width,
              height: prev?.height,
              dhash: prev?.dhash,
              dhash2: prev?.dhash2,
              rgb: prev?.rgb,
              luma: prev?.luma,
              audio: prev?.audio,
              audioProbed: prev?.audioProbed ?? false,
            );
            if (report) store.state.reportFound(_baseCount, found.length);
            // 云占位只记账：EXIF 读头/音频标签/像素整读都会触发云端
            // 下载，G 盘几分钟走不完就是逐个拉文件。用户真打开时
            // 呈现器直读自然拉取，索引不替他预下载整个云盘。
            if (child.isCloudPlaceholder) {
              store.state.cloudPlaceholders++;
            } else {
              _enqueueBackfill(path, size, mtime, ext,
                  needAudioReprobe: needAudioReprobe);
            }
          }
          bookWatch.stop();
        } finally {
          active--;
          maybeDone();
        }
      }
    }

    final workers = (Platform.numberOfProcessors ~/ 2).clamp(2, 6);
    await Future.wait([for (var i = 0; i < workers; i++) worker()]);
    store.state.enumMs += enumWatch.elapsedMilliseconds;
    store.state.bookMs += bookWatch.elapsedMilliseconds;
  }

  /// 枚举降级路径：旧 Directory.list + 逐文件 stat。
  Future<List<DirEntry>?> _enumFallback(String dirPath) async {
    try {
      final out = <DirEntry>[];
      await for (final e in Directory(dirPath).list(followLinks: false)) {
        final name = e.path.replaceAll('\\', '/').split('/').last;
        if (e is Directory) {
          out.add(DirEntry(name, true, 0, 0));
        } else if (e is File) {
          try {
            final st = await e.stat();
            out.add(DirEntry(
                name, false, st.size, st.modified.millisecondsSinceEpoch));
          } on FileSystemException {
            continue;
          }
        }
      }
      return out;
    } on FileSystemException {
      return null;
    }
  }

  /* ---------------- 内容补算队列 ---------------- */

  final List<_BackfillJob> _backfillQueue = [];
  final Set<String> _backfillQueued = {};
  bool _backfillRunning = false;

  void _enqueueBackfill(String path, int size, int mtime, String ext,
      {bool needAudioReprobe = false}) {
    final needExif = _exifExts.contains(ext) && size > _exifMinBytes;
    final needAudio = (kAudioExts.contains(ext) ||
            kVideoAudioExts.contains(ext)) &&
        size > 512;
    final needPixel =
        kProbeExts.contains(ext) && size > 512 && size <= kProbeMaxBytes;
    if (!needExif && !needAudio && !needPixel) return;
    if (!_backfillQueued.add(path)) return;
    _backfillQueue.add(_BackfillJob(path, size, mtime, ext,
        needExif: needExif, needAudio: needAudio, needPixel: needPixel));
    store.state.backfillTotal++;
    store.state.backfillPending = _backfillQueue.length;
  }

  /// 可见区优先接口：界面报当前可见路径，队列里这些条目提到最前。
  /// 与缩略图同一口径——用户正看的先补，上下邻域随后。
  void prioritizeBackfill(List<String> paths) {
    if (_backfillQueue.isEmpty || paths.isEmpty) return;
    final want = paths.map((p) => p.replaceAll('\\', '/')).toSet();
    final front = <_BackfillJob>[];
    _backfillQueue.removeWhere((j) {
      if (want.contains(j.path)) {
        front.add(j);
        return true;
      }
      return false;
    });
    _backfillQueue.insertAll(0, front);
  }

  /// 补算 runner：扫描落账（replaceAll）后启动，逐批探 EXIF/音频/像素
  /// 并写回 store（校验 size+mtime 未变才写，防覆盖更新的条目）。
  /// 暂停时停、取消时清队列；进度在 ScanState 可查。
  void _startBackfill() {
    if (_backfillRunning || _backfillQueue.isEmpty) return;
    _backfillRunning = true;
    unawaited(() async {
      final watch = Stopwatch()..start();
      try {
        // 最近修改优先：新文件更可能是用户正要看的。
        _backfillQueue.sort((a, b) => b.mtimeMs.compareTo(a.mtimeMs));
        while (_backfillQueue.isNotEmpty) {
          if (_cancelRequested) {
            _backfillQueue.clear();
            _backfillQueued.clear();
            break;
          }
          while (paused && !_cancelRequested) {
            await Future<void>.delayed(const Duration(milliseconds: 200));
          }
          // 一批 64：EXIF/音频在 isolate 里并行探，像素走既有探针池。
          final batch = _backfillQueue.take(64).toList();
          _backfillQueue.removeRange(0, batch.length);
          for (final j in batch) {
            _backfillQueued.remove(j.path);
          }
          final metaJobs = [
            for (final j in batch)
              if (j.needExif || j.needAudio) j,
          ];
          final metas = metaJobs.isEmpty
              ? const <String, (ExifInfo?, AudioMeta?)>{}
              : await _probeMetaBatch(metaJobs);
          final pixelJobs = {
            for (final j in batch)
              if (j.needPixel) j.path: j.size,
          };
          final pixels = pixelJobs.isEmpty
              ? const <String, ImageMeta?>{}
              : await _pool.probeAll(pixelJobs);
          var changed = false;
          for (final j in batch) {
            final cur = store.entries[j.path];
            if (cur == null ||
                cur.size != j.size ||
                cur.modifiedMs != j.mtimeMs) {
              continue;
            }
            final meta = metas[j.path];
            var next = Entry(
              path: cur.path,
              name: cur.name,
              dir: cur.dir,
              size: cur.size,
              modifiedMs: cur.modifiedMs,
              shotMs: meta?.$1?.shotMs ?? cur.shotMs,
              camera: meta?.$1?.camera ?? cur.camera,
              width: cur.width,
              height: cur.height,
              dhash: cur.dhash,
              dhash2: cur.dhash2,
              rgb: cur.rgb,
              luma: cur.luma,
              audio: meta?.$2 ?? cur.audio,
              audioProbed:
                  kVideoAudioExts.contains(j.ext) || cur.audioProbed,
            );
            if (j.needPixel) next = next.withPixel(pixels[j.path]);
            store.putBackfill(next);
            changed = true;
            store.state.backfillDone++;
          }
          store.state.backfillPending = _backfillQueue.length;
          if (changed) {
            store.rev++;
            saveCacheSoon();
          }
          await Future<void>.delayed(Duration.zero);
        }
      } catch (e) {
        _log('backfill failed · $e');
      } finally {
        watch.stop();
        store.state.backfillMs += watch.elapsedMilliseconds;
        store.state.backfillPending = _backfillQueue.length;
        _backfillRunning = false;
        _log('backfill done · ${store.state.backfillDone}/'
            '${store.state.backfillTotal} · '
            '${(watch.elapsedMilliseconds / 1000).toStringAsFixed(1)}s');
        if (_backfillQueue.isNotEmpty && !_cancelRequested) {
          _startBackfill();
        }
      }
    }());
  }

  /// EXIF+音频批量探：分片进 isolate 并行（旧版主干串行 await 是
  /// 扫描慢的主因之一）。readExif/probeAudio 本身是文件读+解析，
  /// 同步段不小，必须离开主 isolate。
  Future<Map<String, (ExifInfo?, AudioMeta?)>> _probeMetaBatch(
      List<_BackfillJob> jobs) async {
    final workers = (Platform.numberOfProcessors ~/ 2).clamp(2, 6);
    final out = <String, (ExifInfo?, AudioMeta?)>{};
    var next = 0;
    Future<void> work() async {
      while (true) {
        final start = next;
        if (start >= jobs.length) return;
        final end = math.min(start + 16, jobs.length);
        next = end;
        final slice = jobs.sublist(start, end);
        final part = await Isolate.run(() async {
          final r = <String, (ExifInfo?, AudioMeta?)>{};
          for (final j in slice) {
            ExifInfo? exif;
            AudioMeta? audio;
            try {
              if (j.needExif) exif = await readExif(j.path);
            } catch (_) {}
            try {
              if (j.needAudio) audio = await probeAudio(j.path, size: j.size);
            } catch (_) {}
            r[j.path] = (exif, audio);
          }
          return r;
        });
        out.addAll(part);
      }
    }

    await Future.wait([for (var i = 0; i < workers; i++) work()]);
    return out;
  }

  /// 文件系统变更后的「脏目录增量」：只重列发生变化的目录本身，不动全盘。
  ///
  /// 为什么不做「一有变化就重扫这个盘」：一次按盘重扫是 76–214 秒的活，
  /// 用户只是往桌面拖了一张图，付这个代价完全不成比例。变更事件已经把
  /// 「哪个目录变了」告诉我们了，这里只补那一层。
  ///
  /// 盘离线时直接跳过：条目原样留着，等盘回来再对账。
  Future<int> rescanDirs(Iterable<String> dirs) async {
    if (_running || _dirtyRunning) return 0; // 主扫描会看到新文件
    _dirtyRunning = true;
    try {
      return await _rescanDirsInner(dirs);
    } finally {
      _dirtyRunning = false;
    }
  }

  Future<int> _rescanDirsInner(Iterable<String> dirs) async {
    kDirtyStats['entered'] = (kDirtyStats['entered'] as int) + 1;
    var changed = 0;
    final seen = <String>{};
    final newDirs = <String>[];
    // 进这一趟时就取一份「父目录 → 条目」的快照：下面的 `put/remove` 会不停
    // 抬 rev，若每问一次都让 getter 重建，二十万条 × 子项数又是一场灾难。
    final parentIdx = store.byParent;
    for (final raw in dirs) {
      final norm = raw.replaceAll('\\', '/');
      if (!seen.add(norm)) continue;
      final dirKey = norm.length > 1 && norm.endsWith('/')
          ? norm.substring(0, norm.length - 1)
          : norm;
      final key = driveKeyOf(norm);
      if (!driveOnline(key)) continue;
      if (_skipPath(dirKey)) continue;
      if (paused) return changed;
      // 批量枚举带回大小/时间，不再逐文件 stat；失败降级旧路径。
      var children = await _enumPool.enumDir(norm);
      children ??= await _enumFallback(norm);
      if (children == null) continue;
      kDirtyStats['listed'] = (kDirtyStats['listed'] as int) + 1;
      final live = <String>{};
      for (final child in children) {
        final name = child.name;
        final path = '$dirKey/$name';
        if (name.startsWith('.')) continue;
        if (child.isDir) {
          if (_skipDir(name, path)) continue;
          // 新目录整棵补进来；老目录不重复走（它的子目录有自己的事件）。
          if (!parentIdx.containsKey(path)) newDirs.add(path);
          continue;
        }
        final lowerName = name.toLowerCase();
        if (_skipFileNames.contains(lowerName)) continue;
        if (lowerName.startsWith(r'~$') ||
            lowerName.endsWith('.tmp') ||
            lowerName.endsWith('.crdownload')) {
          continue;
        }
        final ext = _extOf(name);
        if (!_keepExt(ext)) continue;
        final size = child.size;
        final mtime = child.mtimeMs;
        if (size <= 0) continue;
        live.add(path);
        final prev = store.entries[path];
        if (prev != null && prev.size == size && prev.modifiedMs == mtime)
          continue;
        final next = await reprobe(path, reusePixel: prev != null);
        if (next != null) {
          store.put(next);
          changed++;
        }
      }
      // 本层已经消失的文件：从索引里摘掉。只处理「直接在这一层」的条目，
      // 更深层的删除由它们自己那一层的目录事件负责。
      final kids = parentIdx[dirKey];
      if (kids != null) {
        for (final path in kids) {
          if (live.contains(path)) continue;
          store.remove(path);
          changed++;
        }
      }
    }
    if (newDirs.isNotEmpty) {
      // 一份工作副本走完所有新目录：每个新目录各复制一遍二十万条同样是白烧 CPU。
      final found = Map<String, Entry>.from(store.entries);
      for (final d in newDirs) {
        await _walkRoot(d, found, report: false);
        changed++;
      }
      store.replaceAll(found);
      _startBackfill();
    }
    if (changed > 0) {
      _log('dirty rescan · dirs=${seen.length} · changed=$changed');
      store.rev++;
      saveCacheSoon();
    }
    return changed;
  }

  /// 清掉「排除目录」里的历史条目。
  ///
  /// 增量重算早期没挡事件点名进来的 `node_modules` / `%TEMP%`，于是一次构建
  /// 就把一千多条垃圾塞进了索引（实测 203068 → 204253）。全量扫描本来从不会
  /// 收这些路径，索引里也不该留。启动后异步跑一次，不挡「只读落盘索引」。
  Future<int> pruneExcluded() async {
    final gone = <String>[];
    var seen = 0;
    for (final path in store.entries.keys) {
      final segs = path.split('/');
      // 最后一段是文件名，只看中间那些目录名。
      for (var i = 1; i < segs.length - 1; i++) {
        final name = segs[i].toLowerCase();
        if (name.isEmpty) continue;
        if (_skipDirNames.contains(name) ||
            config.extraExcludes.contains(name)) {
          gone.add(path);
          break;
        }
      }
      if (++seen % 20000 == 0) await Future<void>.delayed(Duration.zero);
    }
    if (gone.isEmpty) return 0;
    for (final p in gone) {
      store.remove(p);
    }
    _log('startup · 清掉排除目录里的历史条目 ${gone.length} 条');
    saveCacheSoon();
    return gone.length;
  }

  /// 我们自己的产物目录：索引缓存、封面缓存、构建输出、回归报告。
  ///
  /// 这些都在监听范围内（盘＝scope，C:/ 是根），而它们**每写一次就产生事件**：
  /// 落缓存 → `.cache` 变脏 → 重算 → 再落缓存，用户看到的就是
  /// 「dirty rescan / cache saved」来回刷。自身产物不该被自己当成用户文件。
  static const Set<String> _selfSegmentNames = {'.cache', '.covers', '.thumbs'};

  static const List<String> _selfPathPrefixes = [
    '%USERPROFILE%/appdata/local/mediary/',
    '%USERPROFILE%/appdata/roaming/mediary/',
    '%USERPROFILE%/desktop/mediary/build/',
    '%USERPROFILE%/desktop/mediary/app/build/',
    '%USERPROFILE%/desktop/mediary/service/build/',
    '%USERPROFILE%/desktop/mediary/test/reports/',
    '%USERPROFILE%/desktop/mediary/test/artifacts/',
  ];

  /// 这个「已经被事件点名」的目录是不是整条都在排除范围里。
  ///
  /// [_skipDir] 只在「列父目录、遇到子项」时生效，事件直接送进来的
  /// `%TEMP%/xxx`、`node_modules/xxx`、`build/xxx` 根本不会经过那道关，
  /// 于是它们每次写入都会被当成脏目录重新列一遍。实测桌面上的
  /// `node_modules` 与 Tencent 的临时日志目录在 90 秒里制造了 9000 多条
  /// 变更、并把两个盘的事件量顶到一万五——服务吃满一个核，界面的请求排队。
  bool _skipPath(String norm) {
    final lower = norm.toLowerCase();
    for (final p in config.autoExcludes) {
      if (lower == p || lower.startsWith('$p/')) return true;
    }
    if (lower.startsWith('c:/') || lower.startsWith('e:/')) {
      for (final p in _selfPathPrefixes) {
        if (lower.startsWith(p)) return true;
      }
    }
    final parts = norm.split('/');
    // parts[0] 是盘符（C:），从 1 开始看目录名。
    for (var i = 1; i < parts.length; i++) {
      final name = parts[i].toLowerCase();
      if (name.isEmpty) continue;
      if (_selfSegmentNames.contains(name)) return true;
      if (_skipDirNames.contains(name)) return true;
      if (config.extraExcludes.contains(name)) return true;
    }
    return false;
  }

  bool _skipDir(String name, String path) {
    final lower = name.toLowerCase();
    if (_skipDirNames.contains(lower)) return true;
    if (config.extraExcludes.contains(lower)) return true;
    if (config.autoExcludes
        .contains(path.replaceAll('\\', '/').toLowerCase())) {
      return true;
    }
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
      // 内容没变就不写。「重算 → 落缓存 → 缓存文件自己触发事件 → 重算」这条
      // 回路里，最省事的一刀是别写：写一次就是一次事件源。
      if (_savedRev == store.rev && _savedTotal == store.total) return;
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
      _savedRev = store.rev;
      _savedTotal = store.total;
      _lastSaveAt = DateTime.now();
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
      // 冷启动：24 万条 gzip+JSON 同步解码实测 ~580ms 占死主 isolate，
      // 服务端口迟迟不绑、应用探活重试。搬进 isolate，主线程只收结果。
      final map = await Isolate.run(
          () => jsonDecode(utf8.decode(gzip.decode(bytes)))
              as Map<String, dynamic>);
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

/* ------------------------------------------------------------------ */
/* 文件系统变更监听（ReadDirectoryChangesW）                            */
/* ------------------------------------------------------------------ */

/// 递归监听一个盘。**只用 ReadDirectoryChangesW，不用 USN Journal**：
/// USN 要管理员权限，而这个应用的定位是「装上就能用」。
///
/// 每个盘一个后台 isolate，在里面做阻塞式 `ReadDirectoryChangesW`。之所以
/// 放进 isolate：这个调用在没有事件时会一直阻塞线程，留在主 isolate 上等于
/// 把 HTTP 服务一起冻住。
///
/// 事件只用来「标脏」，绝不在回调里刷新任何东西；真正的重算由主 isolate
/// 在盘静止 ≥2 秒后跑一次脏目录增量。
void _watchIsolateEntry(Map<String, Object?> args) {
  final root = (args['root'] as String).replaceAll('/', '\\');
  final send = args['send'] as SendPort;
  final drive = driveKeyOf(args['root'] as String);
  try {
    final kernel = DynamicLibrary.open('kernel32.dll');
    final crt = DynamicLibrary.open('msvcrt.dll');
    final createFile = kernel.lookupFunction<
        IntPtr Function(Pointer<Uint16>, Uint32, Uint32, Pointer<Void>, Uint32,
            Uint32, IntPtr),
        int Function(Pointer<Uint16>, int, int, Pointer<Void>, int, int,
            int)>('CreateFileW');
    final readChanges = kernel.lookupFunction<
        Int32 Function(IntPtr, Pointer<Uint8>, Uint32, Int32, Uint32,
            Pointer<Uint32>, Pointer<Void>, Pointer<Void>),
        int Function(int, Pointer<Uint8>, int, int, int, Pointer<Uint32>,
            Pointer<Void>, Pointer<Void>)>('ReadDirectoryChangesW');
    final closeHandle =
        kernel.lookupFunction<Int32 Function(IntPtr), int Function(int)>(
            'CloseHandle');
    final malloc = crt.lookupFunction<Pointer<Uint8> Function(IntPtr),
        Pointer<Uint8> Function(int)>('malloc');

    final wide = malloc((root.length + 1) * 2).cast<Uint16>();
    for (var i = 0; i < root.length; i++) {
      wide[i] = root.codeUnitAt(i);
    }
    wide[root.length] = 0;
    // FILE_LIST_DIRECTORY / share read+write+delete / OPEN_EXISTING /
    // FILE_FLAG_BACKUP_SEMANTICS（打开目录必须带这一位，不需要管理员）。
    final handle = createFile(wide, 0x1, 0x7, nullptr, 3, 0x02000000, 0);
    if (handle == 0 || handle == -1) {
      send.send({'drive': drive, 'fatal': true});
      return;
    }
    send.send({'drive': drive, 'ready': true});
    const bufLen = 64 * 1024;
    final buf = malloc(bufLen);
    final got = malloc(4).cast<Uint32>();
    const filter = 0x1 | 0x2 | 0x8 | 0x10; // 文件名/目录名/大小/修改时间
    while (true) {
      got.value = 0;
      final ok =
          readChanges(handle, buf, bufLen, 1, filter, got, nullptr, nullptr);
      if (ok == 0) {
        // 目录句柄失效（盘拔了 / 权限被撤）：告诉上层，然后自杀。
        send.send({'drive': drive, 'fatal': true});
        closeHandle(handle);
        return;
      }
      final n = got.value;
      if (n == 0) {
        // 缓冲区溢出：这一段变更已经丢了，只能整盘标脏。
        send.send({'drive': drive, 'overflow': true});
        continue;
      }
      final bytes = buf.asTypedList(n);
      final dirs = <String>{};
      var off = 0;
      while (off + 12 <= n) {
        final next = _u32At(bytes, off);
        final nameLen = _u32At(bytes, off + 8);
        final units = <int>[];
        for (var i = off + 12;
            i + 1 < off + 12 + nameLen && i + 1 < n;
            i += 2) {
          units.add(bytes[i] | (bytes[i + 1] << 8));
        }
        final name = String.fromCharCodes(units).replaceAll('\\', '/');
        if (name.isNotEmpty) {
          final full = name.startsWith('/')
              ? '${args['root']}${name.substring(1)}'
              : '${args['root']}$name';
          final cut = full.lastIndexOf('/');
          if (cut > 2) {
            dirs.add(full.substring(0, cut));
          } else {
            dirs.add(args['root'] as String);
          }
        }
        if (next == 0) break;
        off += next;
      }
      if (dirs.isNotEmpty) {
        send.send({'drive': drive, 'dirs': dirs.toList(), 'bytes': n});
      } else {
        // 解析出 0 个目录也要上报：说明「读到了但没解析出来」，与「一直阻塞」
        // 是两种完全不同的故障，日志里必须能区分。
        send.send({'drive': drive, 'dirs': const <String>[], 'bytes': n});
      }
    }
  } catch (e) {
    try {
      send.send({'drive': drive, 'fatal': true});
    } catch (_) {}
  }
}

int _u32At(Uint8List b, int off) =>
    b[off] | (b[off + 1] << 8) | (b[off + 2] << 16) | (b[off + 3] << 24);

/// 监听器的自检面。`/api/watch` 直接读它——文件变更这条路是「看不见的」，
/// 没有计数就只能靠猜。
class WatchStats {
  int messages = 0;
  int events = 0;
  int bytes = 0;
  bool ready = false;
  bool fatal = false;
  String error = '';
  DateTime? lastAt;
  Map<String, Object?> toJson() => {
        'ready': ready,
        'fatal': fatal,
        'error': error,
        'messages': messages,
        'events': events,
        'bytes': bytes,
        'lastAt': lastAt?.toIso8601String(),
      };
}

final Map<String, WatchStats> kWatchStats = {};

/// 脏目录增量的记账：跑了几轮、一共改了几条、最后一次的目录与错误。
/// 和 [kWatchStats] 一样，是给「看不见的这条链路」留的证据。
final Map<String, Object?> kDirtyStats = {
  'rounds': 0,
  'entered': 0,
  'listed': 0,
  'changed': 0,
  'lastDirs': <String>[],
  'lastError': '',
  'lastAt': '',
};

/// 主 isolate 侧的登记处：一个盘一个 isolate，收到的事件原样交给上层。
class DirWatcher {
  DirWatcher(this.onEvent);

  /// [overflow]=true 表示这一段变更不可枚举（缓冲区溢出），上层应把它当成
  /// 「整盘都脏了」，退化为一次整盘增量。
  final void Function(String drive, List<String> dirs, bool overflow) onEvent;

  final Map<String, Isolate> _isolates = {};
  final Map<String, StreamSubscription<FileSystemEvent>> _subs = {};
  final Set<String> _dead = {};

  bool watching(String drive) =>
      _isolates.containsKey(drive) || _subs.containsKey(drive);

  Future<void> watchRoot(String root) async {
    final drive = driveKeyOf(root);
    if (_isolates.containsKey(drive) || _subs.containsKey(drive)) return;
    if (!Platform.isWindows) {
      // macOS FSEvents / Linux inotify：Dart Directory.watch(recursive) 在
      // 两平台分别落到 FSEvents 与 inotify，事件同样只标脏目录。
      final stats = kWatchStats.putIfAbsent(drive, () => WatchStats());
      try {
        final sub = Directory(root).watch(recursive: true).listen((e) {
          stats.messages++;
          stats.events++;
          stats.lastAt = DateTime.now();
          final p = e.path.replaceAll('\\', '/');
          final cut = p.lastIndexOf('/');
          onEvent(drive, [cut > 0 ? p.substring(0, cut) : root], false);
        }, onError: (Object e) {
          stats.fatal = true;
          stats.error = '$e';
          _dead.add(drive);
          _subs.remove(drive);
          onEvent(drive, const [], true);
        });
        _subs[drive] = sub;
        stats.ready = true;
        _log('watch · $drive: 递归监听中（${Platform.operatingSystem}）');
      } catch (e) {
        stats.error = '$e';
        _log('watch · $drive 起不来：$e');
      }
      return;
    }
    final rp = ReceivePort();
    final errors = ReceivePort();
    final stats = kWatchStats.putIfAbsent(drive, () => WatchStats());
    try {
      final iso = await Isolate.spawn(
          _watchIsolateEntry,
          {
            'root': root,
            'send': rp.sendPort,
          },
          debugName: 'watch-$drive',
          onError: errors.sendPort,
          errorsAreFatal: false);
      _isolates[drive] = iso;
      errors.listen((msg) {
        stats
          ..fatal = true
          ..error =
              '$msg'.length > 200 ? '${'$msg'.substring(0, 200)}…' : '$msg';
        _log('watch · $drive isolate error: $msg');
      });
      rp.listen((msg) {
        stats.messages++;
        stats.lastAt = DateTime.now();
        if (msg is! Map) return;
        if (msg['ready'] == true) {
          stats.ready = true;
          _log('watch · $drive 句柄就绪');
          return;
        }
        if (msg['fatal'] == true) {
          stats.fatal = true;
          _dead.add(drive);
          _isolates.remove(drive);
          onEvent(drive, const [], true);
          return;
        }
        final bytes = msg['bytes'];
        if (bytes is int) stats.bytes += bytes;
        final dirs = (msg['dirs'] as List?)?.cast<String>() ?? const <String>[];
        if (dirs.isNotEmpty) stats.events++;
        onEvent(drive, dirs, msg['overflow'] == true);
      });
      _log('watch · $drive: 递归监听中');
    } catch (e) {
      kWatchStats[drive] = WatchStats()..error = '$e';
      _log('watch · $drive 起不来：$e');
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
  'jfif': 'image/jpeg', 'pjpeg': 'image/jpeg', 'pjp': 'image/jpeg',
  'jfi': 'image/jpeg', 'apng': 'image/apng', 'cur': 'image/x-icon',
  'ani': 'image/x-icon', 'dib': 'image/bmp', 'heif': 'image/heif',
  'heics': 'image/heif', 'heifs': 'image/heif', 'hif': 'image/heif',
  'avifs': 'image/avif', 'jxl': 'image/jxl', 'jp2': 'image/jp2',
  'j2k': 'image/jp2', 'jpf': 'image/jpx', 'jpx': 'image/jpx',
  'jpm': 'image/jpm', 'j2c': 'image/jp2', 'jpc': 'image/jp2',
  'tga': 'image/x-tga', 'icb': 'image/x-tga', 'vda': 'image/x-tga',
  'pcx': 'image/x-pcx', 'pnm': 'image/x-portable-anymap', 'pbm': 'image/x-portable-bitmap',
  'pgm': 'image/x-portable-graymap', 'ppm': 'image/x-portable-pixmap', 'pam': 'image/x-portable-arbitrarymap',
  'pfm': 'image/x-portable-floatmap', 'exr': 'image/x-exr', 'hdr': 'image/vnd.radiance',
  'rgbe': 'image/vnd.radiance', 'qoi': 'image/qoi', 'dds': 'image/vnd-ms.dds',
  'ktx': 'image/ktx', 'ktx2': 'image/ktx2', 'xbm': 'image/x-xbitmap',
  'xpm': 'image/x-xpixmap', 'mpo': 'image/jpeg', 'wbmp': 'image/vnd.wap.wbmp',
  'jxr': 'image/jxr', 'hdp': 'image/jxr', 'wdp': 'image/jxr',
  'jng': 'image/x-jng', 'mng': 'video/x-mng', 'fpx': 'image/vnd.fpx',
  'pcd': 'image/x-photo-cd', 'pict': 'image/x-pict', 'pct': 'image/x-pict',
  'ras': 'image/x-cmu-raster', 'sun': 'image/x-cmu-raster', 'sgi': 'image/sgi',
  'rgb': 'image/sgi', 'rgba': 'image/sgi', 'bw': 'image/sgi',
  'int': 'image/sgi', 'inta': 'image/sgi', 'xwd': 'image/x-xwindowdump',
  'cin': 'image/x-cineon', 'dpx': 'image/x-dpx', 'fits': 'image/fits',
  'fit': 'image/fits', 'fts': 'image/fits', 'flif': 'image/flif',
  'bpg': 'image/bpg', 'miff': 'image/x-miff', 'otb': 'image/x-otb',
  'sct': 'image/x-sct', 'vtf': 'image/x-vtf', 'astc': 'image/x-astc',
  'pvr': 'image/x-pvr', 'basis': 'image/x-basis', 'iff': 'image/x-iff',
  'ilbm': 'image/x-ilbm', 'lbm': 'image/x-ilbm', 'koa': 'image/x-koa',
  'ora': 'image/openraster', 'icns': 'image/x-icns', 'ecw': 'image/x-ecw',
  'jls': 'image/jls', 'cr2': 'image/x-dcraw', 'cr3': 'image/x-dcraw',
  'crw': 'image/x-dcraw', 'nef': 'image/x-dcraw', 'nrw': 'image/x-dcraw',
  'arw': 'image/x-dcraw', 'srf': 'image/x-dcraw', 'sr2': 'image/x-dcraw',
  'dng': 'image/x-dcraw', 'orf': 'image/x-dcraw', 'rw2': 'image/x-dcraw',
  'raf': 'image/x-dcraw', 'srw': 'image/x-dcraw', 'pef': 'image/x-dcraw',
  'erf': 'image/x-dcraw', 'kdc': 'image/x-dcraw', 'dcr': 'image/x-dcraw',
  'mos': 'image/x-dcraw', 'mrw': 'image/x-dcraw', 'x3f': 'image/x-dcraw',
  'iiq': 'image/x-dcraw', '3fr': 'image/x-dcraw', 'fff': 'image/x-dcraw',
  'gpr': 'image/x-dcraw', 'rwl': 'image/x-dcraw', 'mef': 'image/x-dcraw',
  'svgz': 'image/svg+xml', 'emf': 'image/emf', 'wmf': 'image/wmf',
  'emz': 'image/emf', 'wmz': 'image/wmf', 'vsd': 'application/vnd.visio',
  'vsdx': 'application/vnd.ms-visio.drawing', 'vss': 'application/vnd.visio', 'vssx': 'application/vnd.ms-visio.stencil',
  'vst': 'application/vnd.visio', 'vstx': 'application/vnd.ms-visio.template', 'vdx': 'application/vnd.ms-visio.viewer',
  'vsdm': 'application/vnd.ms-visio.drawing.macroEnabled.12', 'vssm': 'application/vnd.ms-visio.stencil.macroEnabled.12', 'vstm': 'application/vnd.ms-visio.template.macroEnabled.12',
  'drawio': 'application/vnd.jgraph.mxfile', 'dio': 'application/vnd.jgraph.mxfile', 'mmd': 'text/vnd.mermaid',
  'mermaid': 'text/vnd.mermaid', 'puml': 'text/x-plantuml', 'plantuml': 'text/x-plantuml',
  'pu': 'text/x-plantuml', 'iuml': 'text/x-plantuml', 'wsd': 'text/x-plantuml',
  'dot': 'text/vnd.graphviz', 'gv': 'text/vnd.graphviz', 'xmind': 'application/vnd.xmind.workbook',
  'mm': 'application/x-freemind', 'mindnode': 'application/x-mindnode', 'mind': 'application/x-mindmap',
  'mmap': 'application/vnd.mindjet.mindmanager', 'opml': 'text/x-opml', 'excalidraw': 'application/vnd.excalidraw+json',
  'excalidrawlib': 'application/vnd.excalidrawlib+json', 'tldraw': 'application/vnd.tldraw+json', 'tldr': 'application/vnd.tldraw+json',
  'dia': 'application/x-dia-diagram', 'odg': 'application/vnd.oasis.opendocument.graphics', 'otg': 'application/vnd.oasis.opendocument.graphics-template',
  'fodg': 'application/vnd.oasis.opendocument.graphics-flat-xml', 'sxd': 'application/vnd.sun.xml.draw', 'graffle': 'application/x-graffle',
  'cgm': 'image/cgm', 'hpgl': 'application/vnd.hp-hpgl', 'plt': 'application/vnd.hp-hpgl',
  'hgl': 'application/vnd.hp-hpgl', 'ipe': 'application/x-ipe', 'gml': 'text/x-gml',
  'graphml': 'application/graphml+xml', 'gexf': 'application/gexf+xml', 'drw': 'image/x-drw',
  'wpg': 'image/x-wpg', 'cmx': 'image/x-cmx',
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
  'avi': 'video/x-msvideo',
  'wmv': 'video/x-ms-wmv',
  'flv': 'video/x-flv',
  'asf': 'video/x-ms-asf',
  'mpg': 'video/mpeg',
  'mpeg': 'video/mpeg',
  'mpe': 'video/mpeg',
  'm2ts': 'video/mp2t',
  'mts': 'video/mp2t',
  '3gp': 'video/3gpp',
  '3g2': 'video/3gpp2',
  'f4v': 'video/x-f4v',
  'rm': 'application/vnd.rn-realmedia',
  'rmvb': 'application/vnd.rn-realmedia-vbr',
  'vob': 'video/x-ms-vob',
  'qt': 'video/quicktime',
  'mp3': 'audio/mpeg',
  'wav': 'audio/wav',
  'aiff': 'audio/aiff',
  'aif': 'audio/aiff',
  'oga': 'audio/ogg',
  'wma': 'audio/x-ms-wma',
  'm4a': 'audio/mp4',
  'aac': 'audio/aac',
  'flac': 'audio/flac',
  'ogg': 'audio/ogg',
  'opus': 'audio/opus',
  '264': 'video/h264', '265': 'video/h265', '360': 'video/mp4',
  '3gp2': 'video/3gpp2', '3gpp': 'video/3gpp', '3gpp2': 'video/3gpp2',
  'amv': 'video/x-amv', 'av1': 'video/av1', 'avc': 'video/h264',
  'axv': 'video/ogg', 'bik': 'video/x-bik', 'bk2': 'video/x-bk2',
  'cine': 'video/x-cine', 'cpk': 'video/x-cpk', 'dif': 'video/x-dif',
  'divx': 'video/divx', 'dpg': 'video/x-dpg', 'dv': 'video/x-dv',
  'dvr': 'video/x-dvr', 'dvr-ms': 'video/x-ms-dvr', 'dxa': 'video/x-dxa',
  'evo': 'video/x-ms-vob', 'f4p': 'video/x-f4p', 'film': 'video/x-film',
  'flc': 'video/x-flc', 'fli': 'video/x-fli', 'gifv': 'video/mp4',
  'gxf': 'video/x-gxf', 'h261': 'video/x-h261', 'h263': 'video/x-h263',
  'h264': 'video/h264', 'h265': 'video/h265', 'hevc': 'video/h265',
  'insv': 'video/mp4', 'ivf': 'video/x-ivf', 'lrf': 'video/x-lrf',
  'lrv': 'video/mp4', 'm1v': 'video/mpeg', 'm2p': 'video/mp2t',
  'm2t': 'video/mp2t', 'm2v': 'video/mpeg', 'm4s': 'video/iso.segment',
  'mj2': 'video/mj2', 'mk3d': 'video/x-matroska', 'mjpg': 'video/x-mjpg',
  'mod': 'video/mpeg', 'mods': 'video/x-mods', 'moflex': 'video/x-moflex',
  'mp4v': 'video/mp4', 'mpeg4': 'video/mp4', 'mpg4': 'video/mp4',
  'mpv': 'video/mpeg', 'mtv': 'video/x-mtv', 'mve': 'video/x-mve',
  'mxf': 'application/mxf', 'nut': 'video/x-nut', 'ogx': 'application/ogg',
  'pva': 'video/x-pva', 'rec': 'video/x-rec', 'roq': 'video/x-roq',
  'smk': 'video/x-smk', 'swf': 'application/x-shockwave-flash',
  'tod': 'video/mp2t', 'tp': 'video/mp2t', 'trp': 'video/mp2t',
  'viv': 'video/x-viv', 'vivo': 'video/x-vivo', 'vmd': 'video/x-vmd',
  'vp8': 'video/vp8', 'vp9': 'video/vp9', 'vro': 'video/x-ms-vob',
  'wm': 'video/x-ms-wmv', 'wtv': 'video/x-ms-wtv', 'xvid': 'video/x-xvid',
  'y4m': 'video/y4m',
  '669': 'audio/x-669', '8svx': 'audio/x-8svx', 'aa': 'audio/audible',
  'aax': 'audio/audible', 'ac3': 'audio/ac3', 'ac4': 'audio/x-ac4',
  'adx': 'audio/x-adx', 'aifc': 'audio/aiff', 'amb': 'audio/wav',
  'amr': 'audio/amr', 'amf': 'audio/x-amf', 'ape': 'audio/x-ape',
  'ast': 'audio/x-ast', 'at3': 'audio/x-at3', 'at9': 'audio/x-at9',
  'au': 'audio/basic', 'awb': 'audio/amr-wb', 'bfstm': 'audio/x-bfstm',
  'bonk': 'audio/x-bonk', 'brstm': 'audio/x-brstm', 'bwf': 'audio/wav',
  'c2': 'audio/x-c2', 'caf': 'audio/x-caf', 'dff': 'audio/x-dff',
  'dsf': 'audio/x-dsf', 'dsm': 'audio/x-dsm', 'dss': 'audio/x-dss',
  'dts': 'audio/vnd.dts', 'dtshd': 'audio/vnd.dts.hd',
  'dtsma': 'audio/x-dtsma', 'dvf': 'audio/x-dvf', 'eac3': 'audio/eac3',
  'ec3': 'audio/eac3', 'f4a': 'audio/mp4', 'f4b': 'audio/mp4',
  'far': 'audio/x-far', 'gdm': 'audio/x-gdm', 'gsm': 'audio/x-gsm',
  'gym': 'audio/x-gym', 'hca': 'audio/x-hca', 'hes': 'audio/x-hes',
  'ilbc': 'audio/x-ilbc', 'it': 'audio/x-it', 'kar': 'audio/midi',
  'kss': 'audio/x-kss', 'm4b': 'audio/mp4', 'm4p': 'audio/mp4',
  'm4r': 'audio/mp4', 'med': 'audio/x-med', 'mid': 'audio/midi',
  'midi': 'audio/midi', 'mka': 'audio/x-matroska', 'mlp': 'audio/x-mlp',
  'mmf': 'audio/x-mmf', 'mp+': 'audio/x-mp+', 'mp1': 'audio/mpeg',
  'mp2': 'audio/mpeg', 'mpa': 'audio/mpeg', 'mpc': 'audio/x-musepack',
  'mpp': 'audio/x-mpp', 'msv': 'audio/x-msv', 'mtm': 'audio/x-mtm',
  'nmf': 'audio/x-nmf', 'nsf': 'audio/x-nsf', 'nsfe': 'audio/x-nsfe',
  'ofr': 'audio/x-ofr', 'ofs': 'audio/x-ofs', 'okt': 'audio/x-okt',
  'oma': 'audio/x-oma', 'omg': 'audio/x-omg', 'psm': 'audio/x-psm',
  'ptm': 'audio/x-ptm', 'ra': 'audio/x-realaudio',
  'ram': 'audio/x-pn-realaudio', 'rf64': 'audio/wav', 'rmi': 'audio/midi',
  's3m': 'audio/x-s3m', 'sap': 'audio/x-sap', 'sd2': 'audio/x-sd2',
  'shn': 'audio/x-shn', 'sid': 'audio/x-sid', 'snd': 'audio/basic',
  'son': 'audio/x-son', 'spc': 'audio/x-spc', 'spx': 'audio/ogg',
  'stm': 'audio/x-stm', 'tak': 'audio/x-tak', 'thd': 'audio/x-thd',
  'tta': 'audio/x-tta', 'ult': 'audio/x-ult', 'uni': 'audio/x-uni',
  'vgm': 'audio/x-vgm', 'vgz': 'audio/x-vgz', 'voc': 'audio/x-voc',
  'vox': 'audio/x-vox', 'w64': 'audio/x-w64', 'weba': 'audio/webm',
  'wv': 'audio/x-wavpack', 'xi': 'audio/x-xi', 'xm': 'audio/x-xm',
  'crf': 'video/x-crf',
  'drc': 'video/x-drc',
  'gvi': 'video/x-gvi',
  'mp2v': 'video/mpeg',
  'mpeg1': 'video/mpeg',
  'mpeg2': 'video/mpeg',
  'mpv2': 'video/mpeg',
  'mxg': 'video/x-mxg',
  'nsv': 'video/x-nsv',
  'nuv': 'video/x-nuv',
  'ogm': 'video/ogg',
  'ps': 'video/mp2t',
  'rpl': 'video/x-rpl',
  'thp': 'video/x-thp',
  'tts': 'video/mp2t',
  'txd': 'video/x-txd',
  'xesc': 'video/x-xesc',
  'r3d': 'video/x-red',
  'braw': 'video/x-braw',
  'ari': 'video/x-arriraw',
  'arx': 'video/x-arriraw',
  'crm': 'video/x-canon-raw',
  'nev': 'video/x-nikon-raw',
  'h266': 'video/h266',
  'vvc': 'video/vvc',
  'jxs': 'video/jxs',
  '3ga': 'audio/3gpp',
  'a52': 'audio/ac3',
  'adt': 'audio/aac',
  'adts': 'audio/aac',
  'aob': 'audio/x-aob',
  'm5p': 'audio/x-m5p',
  'mpga': 'audio/mpeg',
  'mus': 'audio/x-mus',
  'qcp': 'audio/qcelp',
  'vqf': 'audio/x-vqf',
  'xa': 'audio/x-xa',
  'iamf': 'audio/iamf',
  'mha1': 'audio/mpeg-h',
  'mhm1': 'audio/mpeg-h',
  'alac': 'audio/alac',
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
Future<Map<String, dynamic>> _probePath(
    String path, String label, String role) async {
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
    items.add(await _probePath(root, '存储位置', 'root'));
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
    if (ServiceConfig._safeIsDir('/run/media'))
      extras.add({'p': '/run/media', 'label': '可移动介质'});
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

/// 并发闸：图标抽取/网页截图这类重活的上限。2026-12-28 卡死事故：
/// 截图无上限时一屏网页卡同时起几十个无头浏览器，整机 CPU 打满。
class _Gate {
  _Gate(this.max);
  final int max;
  int _live = 0;
  final List<Completer<void>> _waiting = <Completer<void>>[];
  int get waiting => _waiting.length;

  Future<T> run<T>(Future<T> Function() body) async {
    if (_live < max) {
      _live++;
    } else {
      final c = Completer<void>();
      _waiting.add(c);
      await c.future;
    }
    try {
      return await body();
    } finally {
      if (_waiting.isNotEmpty) {
        _waiting.removeAt(0).complete();
      } else {
        _live--;
      }
    }
  }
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

  /// 服务端缩略图生成并发闸：纯 Dart 解码吃 CPU，限 4 路防一屏请求
  /// 把服务事件循环与整机一起冲垮；超出的排队等。
  int _thumbRunning = 0;
  final List<Completer<void>> _thumbWaiters = [];

  Future<void> _thumbAcquire() async {
    if (_thumbRunning < 4) {
      _thumbRunning++;
      return;
    }
    final c = Completer<void>();
    _thumbWaiters.add(c);
    await c.future;
  }

  void _thumbRelease() {
    if (_thumbWaiters.isNotEmpty) {
      _thumbWaiters.removeAt(0).complete();
    } else {
      _thumbRunning--;
    }
  }

  /// 软件图标内存缓存：扩展名 → PNG 字节（null = 本机没有可取的图标）。
  /// 图标只取决于本机装了什么软件，与具体文件无关，所以按扩展名缓存，
  /// 服务重启后重新识别（装/卸软件自然生效）。
  final Map<String, Uint8List?> _appIconMem = {};

  /// 图标/截图在飞去重 + 并发闸：同扩展名/同文件只算一次，
  /// 图标最多 2 路 isolate、截图最多 1 个浏览器进程。
  final Map<String, Future<Uint8List?>> _appIconFlight = {};
  final Map<String, Future<Uint8List?>> _webSnapFlight = {};
  final _Gate _iconGate = _Gate(2);
  final _Gate _snapGate = _Gate(1);

  Future<void> bind() async {
    Object? lastError;
    for (var i = 0; i < kPortSpan; i++) {
      final candidate = kDefaultPort + i;
      try {
        final server = await HttpServer.bind(
            InternetAddress.loopbackIPv4, candidate,
            shared: false);
        _server = server;
        port = candidate;
        server.listen(_handle);
        _log('listening · http://127.0.0.1:$port');
        return;
      } on SocketException catch (e) {
        lastError = e;
      }
    }
    throw StateError(
        '无法绑定本地端口 $kDefaultPort–${kDefaultPort + kPortSpan - 1}：$lastError');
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
            'paused': scanner.paused,
            'rev': store.rev,
            'roots': scanner.config.roots,
            'generatedAt': store.generatedAt?.toIso8601String(),
          });
          return;
        case '/api/scan':
          await _json(res, store.state.toJson());
          return;
        case '/api/watch':
          await _json(res, {
            'tag': kTag,
            'stale': kStaleDrives.toList(),
            'dirty': kDirtyStats,
            'watchers': {
              for (final e in kWatchStats.entries) e.key: e.value.toJson(),
            },
          });
          return;
        case '/api/drives':
          await _json(res, {
            'tag': kTag,
            'version': kIndexVersion,
            'rev': store.rev,
            'scanning': scanner.running,
            'paused': scanner.paused,
            'scan': store.state.toJson(),
            'drives': [
              for (final r in _driveRoots()) _driveJson(r),
            ],
          });
          return;
        case '/api/scan/start':
          if (req.method != 'POST') {
            await _error(res,
                status: HttpStatus.methodNotAllowed,
                code: kErrorMethodNotAllowed,
                message: '该接口只接受 POST',
                legacy: 'POST only');
            return;
          }
          final d = (req.uri.queryParameters['d'] ?? '').trim().toUpperCase();
          // fail-closed（2026-12-29 P1）：必须指定单块盘，空/非法盘符
          // 直接 400，绝不退化成全部盘。
          if (d.length != 1 ||
              d.codeUnitAt(0) < 0x41 ||
              d.codeUnitAt(0) > 0x5A) {
            await _error(res,
                status: HttpStatus.badRequest,
                code: kErrorBadRequest,
                message: '必须指定要索引的盘',
                legacy: 'drive required',
                extra: {'accepted': false});
            return;
          }
          kStaleDrives.remove(d);
          final queued = scanner.requestScan(drives: [d], kind: 'manual');
          await _json(res, {
            'accepted': true,
            'scanning': scanner.running,
            'queued': queued,
            'drive': d,
          });
          return;
        case '/api/backfill/prioritize':
          // 界面报可见区路径，补算队列提到最前（与缩略图同一优先级口径）。
          if (req.method != 'POST') {
            await _error(res,
                status: HttpStatus.methodNotAllowed,
                code: kErrorMethodNotAllowed,
                message: '该接口只接受 POST',
                legacy: 'POST only');
            return;
          }
          try {
            final body = await utf8.decoder.bind(req).join();
            final decoded = jsonDecode(body);
            final paths = decoded is Map && decoded['paths'] is List
                ? [for (final e in decoded['paths'] as List) '$e']
                : <String>[];
            scanner.prioritizeBackfill(paths);
          } catch (_) {}
          await _json(res, {
            'ok': true,
            'backfillPending': store.state.backfillPending,
          });
          return;
        case '/api/scan/cancel':
          scanner.cancel();
          await _json(res, {'ok': true, 'scanning': scanner.running});
          return;
        case '/api/pause':
          scanner.pause();
          await _json(res, {'ok': true, 'paused': scanner.paused});
          return;
        case '/api/resume':
          scanner.resume();
          await _json(res, {'ok': true, 'paused': scanner.paused});
          return;
        case '/api/shutdown':
          // 退出应用顺手关服务（自制标题栏实验）：先回话再退出，
          // 给索引落盘留一拍，不直接 exit 砍在写一半的缓存上。
          if (req.method != 'POST') {
            await _error(res,
                status: HttpStatus.methodNotAllowed,
                code: kErrorMethodNotAllowed,
                message: '该接口只接受 POST',
                legacy: 'POST only');
            return;
          }
          await _json(res, {'ok': true});
          Timer(const Duration(milliseconds: 200), () async {
            await scanner._saveCache();
            kSingleton.release();
            exit(0);
          });
          return;
        case '/api/index':
          await _index(req, res);
          return;
        case '/api/rescan':
          if (req.method != 'POST') {
            await _error(res,
                status: HttpStatus.methodNotAllowed,
                code: kErrorMethodNotAllowed,
                message: '该接口只接受 POST',
                legacy: 'POST only');
            return;
          }
          // 同 scan/start：必须指定单块盘，不许无参全盘。
          final d = (req.uri.queryParameters['d'] ?? '').trim().toUpperCase();
          if (d.length != 1 ||
              d.codeUnitAt(0) < 0x41 ||
              d.codeUnitAt(0) > 0x5A) {
            await _error(res,
                status: HttpStatus.badRequest,
                code: kErrorBadRequest,
                message: '必须指定要索引的盘',
                legacy: 'drive required',
                extra: {'accepted': false});
            return;
          }
          final queued = scanner.requestScan(drives: [d], kind: 'manual');
          await _json(res, {
            'accepted': true,
            'scanning': scanner.running,
            'queued': queued,
            'drive': d,
          });
          return;
        case '/api/dups':
          await _json(res, await duplicatePayloadAsync(store));
          return;
        case '/api/excludes':
          await _json(res, {
            'autoExclude': scanner.config.autoExcludes.toList()..sort(),
          });
          return;
        case '/api/excludes/remove':
          if (req.method != 'POST') {
            await _error(res,
                status: HttpStatus.methodNotAllowed,
                code: kErrorMethodNotAllowed,
                message: '该接口只接受 POST',
                legacy: 'POST only');
            return;
          }
          final p = (req.uri.queryParameters['p'] ?? '')
              .replaceAll('\\', '/')
              .toLowerCase();
          final removed = scanner.config.autoExcludes.remove(p);
          if (removed) scanner.config.saveAutoExcludes();
          await _json(res, {'ok': removed});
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
        case '/api/appicon':
          await _appIcon(req, res);
          return;
        case '/api/websnap':
          await _webSnap(req, res);
          return;
        case '/api/wave':
          await _wave(req, res);
          return;
        case '/api/thumb':
          await _thumb(req, res);
          return;
        default:
          await _error(res,
              status: HttpStatus.notFound,
              code: kErrorUnknown,
              message: '接口不存在',
              legacy: 'not found',
              details: {'reason': 'route_not_found'});
          return;
      }
    } catch (e) {
      try {
        await _error(res,
            status: HttpStatus.internalServerError,
            code: kErrorUnknown,
            message: '索引服务内部错误',
            legacy: '$e',
            retryable: true);
      } catch (_) {
        await res.close();
      }
    }
  }

  /// 该报哪些盘：配置里的根 + 此刻在线的盘符 + 索引里出现过的盘。
  ///
  /// 三份都要有：配置只覆盖「服务启动那一刻在线」的盘（后来插上的 U 盘不在
  /// 里面）；索引里的盘可能已经拔了，但界面要把它显示成**离线**而不是让它
  /// 凭空消失。
  List<String> _driveRoots() {
    final out = <String>{...scanner.config.roots};
    if (Platform.isWindows) {
      for (var c = 0x43; c <= 0x5A; c++) {
        final d = String.fromCharCode(c);
        if (driveOnline(d)) out.add('$d:/');
      }
    }
    for (final e in store.entries.values) {
      final d = driveKeyOf(e.path);
      if (d != '/') out.add('$d:/');
    }
    return out.toList()..sort();
  }

  /// 一个盘的现状：在线 / 已索引多少 / 上次索引时间 / 是否还没索引过。
  /// 「没索引过」和「索引了 0 个」是两件事，必须分开报，否则界面无法区分
  /// 「这个盘是空的」和「这个盘还没扫过」。
  Map<String, Object?> _driveJson(String root) {
    final d = driveKeyOf(root);
    final online = driveOnline(d);
    final at = store.driveScanAt[d];
    return {
      'd': d,
      'path': root,
      'online': online,
      'indexed': store.countOfDrive(d),
      'scannedAt': at?.toIso8601String(),
      'stale': kStaleDrives.contains(d),
      'scanning': scanner.running && store.state.drive == d,
      // 卷类型 / 卷标：界面用它把「本机磁盘 / U 盘 / 映射网络盘」分开，
      // 而不是把所有盘符都画成同一个图标。
      //
      // 只对在线盘问：拔掉的盘 / 空光驱去查卷信息会卡在系统调用上，
      // 而 `/api/drives` 是每 12 秒都要回的轻量接口。
      'type': online ? volumeTypeOf(d) : 'unknown',
      'label': online ? volumeLabelOf(d) : '',
    };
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
    final dupPaths =
        query.tokens.any((t) => t == 'dup' || t == '重复' || t == '重复图片')
            ? await _dupPathSet(store)
            : null;
    final Iterable<Entry> rows = query.isEmpty
        ? store.sortedByModified
        : store.sortedByModified
            .where((e) => query.matches(e, dupPaths: dupPaths));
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
      await _error(res,
          status: HttpStatus.badRequest,
          code: kErrorBadRequest,
          message: '缺少文件路径参数',
          legacy: 'missing p');
      return;
    }
    final path = raw.replaceAll('\\', '/');
    if (!store.entries.containsKey(path)) {
      await _error(res,
          status: HttpStatus.forbidden,
          code: kErrorPermissionDenied,
          message: '该文件不在索引中',
          legacy: 'not indexed',
          details: {'reason': 'not_indexed'});
      return;
    }
    final file = File(path);
    if (!file.existsSync()) {
      await _error(res,
          status: HttpStatus.notFound,
          code: kErrorFileMissing,
          message: '文件已不存在',
          legacy: 'file missing');
      return;
    }

    final stat = file.statSync();
    final key =
        _coverKey(path, stat.size, stat.modified.millisecondsSinceEpoch);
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

  /// 服务端缩略图：`GET /api/thumb?p=<path>&w=360`。
  ///
  /// 应用直读不到文件（权限受限）或多端共享时用：服务本地读原图、
  /// isolate 里解码缩放、成品落 `.thumbs/` 共享磁盘缓存，应用只收
  /// 几十 KB JPEG，不再整文件搬运。与 /api/file 同一条安全边界：
  /// 只服务索引里登记过的路径。204 = 生成不出，应用退回冷解码。
  Future<void> _thumb(HttpRequest req, HttpResponse res) async {
    final raw = req.uri.queryParameters['p'];
    if (raw == null || raw.isEmpty) {
      await _error(res,
          status: HttpStatus.badRequest,
          code: kErrorBadRequest,
          message: '缺少文件路径参数',
          legacy: 'missing p');
      return;
    }
    final path = raw.replaceAll('\\', '/');
    if (!store.entries.containsKey(path)) {
      await _error(res,
          status: HttpStatus.forbidden,
          code: kErrorPermissionDenied,
          message: '该文件不在索引中',
          legacy: 'not indexed',
          details: {'reason': 'not_indexed'});
      return;
    }
    final file = File(path);
    if (!file.existsSync()) {
      await _error(res,
          status: HttpStatus.notFound,
          code: kErrorFileMissing,
          message: '文件已不存在',
          legacy: 'file missing');
      return;
    }
    final w = (int.tryParse(req.uri.queryParameters['w'] ?? '') ?? 360)
        .clamp(64, 720);
    final stat = file.statSync();
    final key =
        '${_coverKey(path, stat.size, stat.modified.millisecondsSinceEpoch)}-$w';
    final dir = Directory(_thumbDir());
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final sep = Platform.pathSeparator;
    final cached = File('${dir.path}$sep$key.jpg');
    final none = File('${dir.path}$sep$key.none');
    Uint8List? bytes;
    if (cached.existsSync()) {
      bytes = cached.readAsBytesSync();
    } else if (none.existsSync()) {
      res.statusCode = HttpStatus.noContent;
      await res.close();
      return;
    } else {
      await _thumbAcquire();
      try {
        bytes = await Isolate.run(() => makeThumbSync(path, w));
      } finally {
        _thumbRelease();
      }
      if (bytes == null || bytes.isEmpty) {
        try {
          none.writeAsStringSync('');
        } catch (_) {}
        res.statusCode = HttpStatus.noContent;
        await res.close();
        return;
      }
      try {
        cached.writeAsBytesSync(bytes, flush: true);
      } catch (_) {}
    }
    res.headers
      ..set('Content-Type', 'image/jpeg')
      ..set('Cache-Control', 'public, max-age=604800')
      ..set(HttpHeaders.contentLengthHeader, '${bytes.length}');
    res.add(bytes);
    await res.close();
  }

  static String _thumbDir() {
    final dir = File(Platform.script.toFilePath()).parent.parent.path;
    return '$dir${Platform.pathSeparator}.thumbs';
  }

  /// 影幕高密波形：`GET /api/wave?p=<path>&segs=1024`（2026-12-28）。
  ///
  /// 索引期包络只有 32 段，影幕打开时按需高密解析（WAV 解 PCM、其它借
  /// 本机 ffmpeg），结果落 `.waves/` 缓存；解析在 isolate 里跑，不堵事件
  /// 循环。204 = 解析不出（无 ffmpeg/坏文件），影幕退回索引包络，不重试风暴。
  Future<void> _wave(HttpRequest req, HttpResponse res) async {
    final raw = req.uri.queryParameters['p'];
    if (raw == null || raw.isEmpty) {
      await _error(res,
          status: HttpStatus.badRequest,
          code: kErrorBadRequest,
          message: '缺少文件路径参数',
          legacy: 'missing p');
      return;
    }
    final path = raw.replaceAll('\\', '/');
    if (!store.entries.containsKey(path)) {
      await _error(res,
          status: HttpStatus.forbidden,
          code: kErrorPermissionDenied,
          message: '该文件不在索引中',
          legacy: 'not indexed',
          details: {'reason': 'not_indexed'});
      return;
    }
    final file = File(path);
    if (!file.existsSync()) {
      await _error(res,
          status: HttpStatus.notFound,
          code: kErrorFileMissing,
          message: '文件已不存在',
          legacy: 'file missing');
      return;
    }
    final segs = (int.tryParse(req.uri.queryParameters['segs'] ?? '') ?? 1024)
        .clamp(64, 4096);
    final stat = file.statSync();
    // v2：0.02 秒窗细采样。旧缓存是 0.1 秒窗拉伸的假细，必须失效；
    // .none 负缓存只认 24 小时，ffmpeg 后装/服务换新后能自愈。
    final key =
        '${_coverKey(path, stat.size, stat.modified.millisecondsSinceEpoch)}-$segs-v2';
    final sep = Platform.pathSeparator;
    final dir = Directory(
        '${File(Platform.script.toFilePath()).parent.parent.path}$sep.waves');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final cache = File('${dir.path}$sep$key.json');
    final none = File('${dir.path}$sep$key.none');
    if (cache.existsSync()) {
      res.headers.set('Content-Type', 'application/json; charset=utf-8');
      res.add(cache.readAsBytesSync());
      await res.close();
      return;
    }
    if (none.existsSync() &&
        DateTime.now().difference(none.statSync().modified) <
            const Duration(hours: 24)) {
      res.statusCode = HttpStatus.noContent;
      await res.close();
      return;
    }
    final peaks = await Isolate.run(() => probeWavePeaks(path, segs: segs));
    if (peaks == null || peaks.isEmpty) {
      try {
        none.writeAsStringSync('');
      } catch (_) {}
      res.statusCode = HttpStatus.noContent;
      await res.close();
      return;
    }
    final body = jsonEncode({
      'segs': peaks.length,
      'peaks': [for (final v in peaks) double.parse(v.toStringAsFixed(3))],
    });
    try {
      cache.writeAsStringSync(body);
    } catch (_) {}
    res.headers.set('Content-Type', 'application/json; charset=utf-8');
    res.write(body);
    await res.close();
  }

  /// 软件图标：`GET /api/appicon?ext=psd`（缩略图规则第二档）。
  ///
  /// 只收扩展名、不收路径：图标取决于本机装了什么软件，与具体文件无关。
  /// 取不到回 204——「本机没有可取的图标」是结论，前端据此画类型字形，
  /// 不反复重试。识别逻辑见 `lib/app_icon.dart`。
  Future<void> _appIcon(HttpRequest req, HttpResponse res) async {
    final ext = (req.uri.queryParameters['ext'] ?? '').toLowerCase();
    if (!RegExp(r'^[a-z0-9]{1,12}$').hasMatch(ext)) {
      await _error(res,
          status: HttpStatus.badRequest,
          code: kErrorUnsupportedFormat,
          message: '不支持的文件格式',
          legacy: 'bad ext');
      return;
    }
    Uint8List? bytes;
    if (_appIconMem.containsKey(ext)) {
      bytes = _appIconMem[ext];
    } else {
      // 注册表 + 图标抽取是同步 FFI，挪到 isolate，别堵索引接口；
      // 同扩展名在飞只算一次，最多 2 路并发。
      bytes = await _appIconFlight.putIfAbsent(ext, () async {
        try {
          final got =
              await _iconGate.run(() => Isolate.run(() => appIconPng(ext)));
          _appIconMem[ext] = got;
          return got;
        } finally {
          _appIconFlight.remove(ext);
        }
      });
    }
    if (bytes == null || bytes.isEmpty) {
      res.statusCode = HttpStatus.noContent;
      await res.close();
      return;
    }
    res.headers
      ..set('Content-Type', 'image/png')
      ..set('Cache-Control', 'public, max-age=604800')
      ..set(HttpHeaders.contentLengthHeader, '${bytes.length}');
    res.add(bytes);
    await res.close();
  }

  /// 网页截图：`GET /api/websnap?p=<path>`（缩略图规则第一档，网页文件）。
  ///
  /// 不内置浏览器：借本机已装浏览器无头截图。只服务索引内文件；
  /// .url/.webloc 先解析目标 URL，本地 html 直接截文件。
  /// 结果落盘 `.websnaps/`，失败记 `.none` 不反复起浏览器进程。
  Future<void> _webSnap(HttpRequest req, HttpResponse res) async {
    final raw = req.uri.queryParameters['p'];
    if (raw == null || raw.isEmpty) {
      await _error(res,
          status: HttpStatus.badRequest,
          code: kErrorBadRequest,
          message: '缺少文件路径参数',
          legacy: 'missing p');
      return;
    }
    final path = raw.replaceAll('\\', '/');
    if (!store.entries.containsKey(path)) {
      await _error(res,
          status: HttpStatus.forbidden,
          code: kErrorPermissionDenied,
          message: '该文件不在索引中',
          legacy: 'not indexed',
          details: {'reason': 'not_indexed'});
      return;
    }
    final file = File(path);
    if (!file.existsSync()) {
      await _error(res,
          status: HttpStatus.notFound,
          code: kErrorFileMissing,
          message: '文件已不存在',
          legacy: 'file missing');
      return;
    }
    final stat = file.statSync();
    final key =
        _coverKey(path, stat.size, stat.modified.millisecondsSinceEpoch);
    final dir = Directory(
        '${File(Platform.script.toFilePath()).parent.parent.path}${Platform.pathSeparator}.websnaps');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final sep = Platform.pathSeparator;
    final img = File('${dir.path}$sep$key.png');
    final none = File('${dir.path}$sep$key.none');
    Uint8List? bytes;
    if (img.existsSync()) {
      bytes = img.readAsBytesSync();
    } else if (none.existsSync()) {
      res.statusCode = HttpStatus.noContent;
      await res.close();
      return;
    } else {
      final ext = path.split('.').last.toLowerCase();
      String? target;
      var isLocal = false;
      if (ext == 'html' || ext == 'htm') {
        target = path;
        isLocal = true;
      } else if (ext == 'url' || ext == 'webloc') {
        final head = await file
            .openRead(0, 65536)
            .fold<BytesBuilder>(BytesBuilder(), (b, chunk) => b..add(chunk));
        target = parseWebShortcut(ext, head.toBytes());
      }
      if (target == null) {
        bytes = null;
      } else if (!_webSnapFlight.containsKey(key) && _snapGate.waiting >= 4) {
        // 排队已满：回 503 让前端负缓存一阵再试，不写 .none
        // （不是截不到，是现在太忙），更不新起浏览器进程。
        res.statusCode = HttpStatus.serviceUnavailable;
        await res.close();
        return;
      } else {
        // 同文件在飞只截一次；全局最多 1 个无头浏览器。
        bytes = await _webSnapFlight.putIfAbsent(key, () async {
          try {
            return await _snapGate
                .run(() => snapWebPage(target!, isLocalFile: isLocal));
          } finally {
            _webSnapFlight.remove(key);
          }
        });
      }
      try {
        if (bytes != null) {
          img.writeAsBytesSync(bytes, flush: true);
        } else {
          none.writeAsStringSync('');
        }
      } catch (_) {}
    }
    if (bytes == null || bytes.isEmpty) {
      res.statusCode = HttpStatus.noContent;
      await res.close();
      return;
    }
    res.headers
      ..set('Content-Type', 'image/png')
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
      await _error(res,
          status: HttpStatus.methodNotAllowed,
          code: kErrorMethodNotAllowed,
          message: '该接口只接受 POST',
          legacy: 'POST only',
          extra: {'ok': false});
      return;
    }
    final raw = req.uri.queryParameters['p'];
    if (raw == null || raw.isEmpty) {
      await _error(res,
          status: HttpStatus.badRequest,
          code: kErrorBadRequest,
          message: '缺少文件路径参数',
          legacy: 'missing p',
          extra: {'ok': false});
      return;
    }
    final path = raw.replaceAll('\\', '/');
    // 与 /api/file 同一条边界：只处理索引里登记过的路径，不接受任意路径。
    if (!store.entries.containsKey(path)) {
      await _error(res,
          status: HttpStatus.forbidden,
          code: kErrorPermissionDenied,
          message: '该文件不在索引中',
          legacy: 'not indexed',
          details: {'reason': 'not_indexed'},
          extra: {'ok': false});
      return;
    }
    final full = (req.uri.queryParameters['full'] ?? '') == '1';
    final next = await scanner.reprobe(path, reusePixel: !full);
    if (next == null) {
      // 文件不在了：从索引里摘掉，别留一条指向空文件的记录。
      store.remove(path);
      scanner.saveCacheSoon();
      await _error(res,
          status: HttpStatus.notFound,
          code: kErrorFileMissing,
          message: '文件已不存在',
          legacy: 'file missing',
          extra: {'ok': false, 'removed': true});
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
      await _error(res,
          status: HttpStatus.badRequest,
          code: kErrorBadRequest,
          message: '缺少文件路径参数',
          legacy: 'missing p');
      return;
    }
    final path = raw.replaceAll('\\', '/');
    // 安全边界：只服务索引里登记过的文件，拒绝任意路径读取。
    if (!store.entries.containsKey(path)) {
      await _error(res,
          status: HttpStatus.forbidden,
          code: kErrorPermissionDenied,
          message: '该文件不在索引中',
          legacy: 'not indexed',
          details: {'reason': 'not_indexed'});
      return;
    }
    final file = File(path);
    if (!file.existsSync()) {
      await _error(res,
          status: HttpStatus.notFound,
          code: kErrorFileMissing,
          message: '文件已不存在',
          legacy: 'file missing');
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
      ..set('Access-Control-Expose-Headers',
          'Content-Range, Content-Length, Accept-Ranges');
  }

  Future<void> _json(HttpResponse res, Object? payload) async {
    final bytes = utf8.encode(jsonEncode(payload));
    res.headers
      ..set('Content-Type', 'application/json; charset=utf-8')
      ..set(HttpHeaders.contentLengthHeader, '${bytes.length}');
    res.add(bytes);
    await res.close();
  }

  /// 结构化错误响应（0.4 迁移，2027-01-01）：形状与客户端
  /// `MediaryError.toJson()` 同构 `{code, message, retryable, details}`，
  /// 另保留旧 `error` 字符串字段兼容旧客户端（信息只加不减）。
  /// [legacy] 是旧口径的英文短串，原样保留；[message] 是给人看的中文。
  Future<void> _error(
    HttpResponse res, {
    required int status,
    required String code,
    required String message,
    required String legacy,
    bool retryable = false,
    Map<String, Object?> details = const {},
    Map<String, Object?> extra = const {},
  }) async {
    res.statusCode = status;
    await _json(res, {
      ...extra,
      'error': legacy,
      'code': code,
      'message': message,
      'retryable': retryable,
      if (details.isNotEmpty) 'details': details,
    });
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
          k32.lookupFunction<IntPtr Function(), int Function()>(
              'GetCurrentProcess');
      final setPriorityClass = k32.lookupFunction<
          Int32 Function(IntPtr, Uint32),
          int Function(int, int)>('SetPriorityClass');
      const belowNormalPriorityClass = 0x00004000;
      final ok =
          setPriorityClass(getCurrentProcess(), belowNormalPriorityClass);
      return ok != 0 ? 'below-normal' : 'normal';
    }
    // macOS / Linux：DynamicLibrary.process() 能解析到 libc 导出的 POSIX 符号。
    final setpriority = DynamicLibrary.process().lookupFunction<
        Int32 Function(Int32, Uint32, Int32),
        int Function(int, int, int)>('setpriority');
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
  // 静默更新 helper 模式：应用退出后由本二进制的临时副本等旧进程退出、
  // 静默安装、拉起新版，全程无窗口（见 lib/apply_update.dart）。
  final applyUpdate = parseApplyUpdateArgs(args);
  if (applyUpdate != null) {
    exit(await runApplyUpdate(
      installerPath: applyUpdate.installer,
      parentPid: applyUpdate.parentPid,
      appExe: applyUpdate.app,
      appImagePath: applyUpdate.appImage,
    ));
  }
  // 单例调度：已有实例在跑就直接退出，绝不顺延端口再开一个
  // （2027-01-01 业主杀出 6 个服务进程）。--allow-multi 仅供测试。
  if (!args.contains('--allow-multi')) {
    final existing = await kSingleton.acquire(
        firstPort: kDefaultPort, span: kPortSpan);
    if (existing != null) {
      stdout.writeln('mediary_service 已在 127.0.0.1:$existing 运行，本进程退出');
      return;
    }
  }
  final priorityLabel = _setBackgroundPriority();
  final cliRoots = args
      .where((a) => a.startsWith('--root='))
      .map((a) => a.substring(7).replaceAll('\\', '/'))
      .toList();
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
          autoExcludes: base.autoExcludes,
          includeBinary: base.includeBinary,
          includeArchive: base.includeArchive,
        );
  final store = IndexStore();
  final scanner = Scanner(config, store,
      workers: cliWorkers.isEmpty ? null : cliWorkers.first);

  final loaded = await Scanner.loadCache(store);
  final server = ApiServer(store, scanner);
  await server.bind();

  stdout.writeln('');
  stdout.writeln('  Mediary · 本机索引服务');
  stdout.writeln('  ---------------------------------------------');
  stdout.writeln('  地址      http://127.0.0.1:${server.port}');
  stdout.writeln('  平台      ${Platform.operatingSystem}');
  stdout.writeln('  扫描范围  ${config.roots.join('  ')}');
  stdout.writeln(
      '  并发      ${scanner.poolWorkers} 个解码 worker / ${Platform.numberOfProcessors} 逻辑核 · 进程优先级 $priorityLabel');
  stdout.writeln('  缓存      ${loaded ? '${store.total} 个文件' : '无（首次全量扫描）'}');
  stdout.writeln('  端口      仅监听 127.0.0.1，不对外网开放');
  stdout.writeln('');

  if (args.contains('--scan-now')) {
    unawaited(scanner.start(kind: 'cli'));
  } else {
    // **启动不扫全盘。** 以前这里「没有缓存就全量扫、缓存超过 24 小时也全量
    // 扫」：一次全盘扫描实测 76–214 秒，用户双击图标只是想看一眼库，却先
    // 被这个后台活按住一个多核。现在启动只做两件事：读落盘索引、校验盘符。
    // 真要索引某个盘，由界面上的许可条发起（`POST /api/scan/start?d=C`）。
    _log('startup · 不做全量重扫（索引 ${store.total} 条，'
        '缓存 ${loaded ? '已载入' : '不存在'}）');
    // 排除目录里的历史条目：异步清，不挡启动。
    unawaited(scanner.pruneExcluded());

    // 文件系统变更：递归监听在线盘，事件只标脏，静止 2 秒后才补脏目录。
    if (!args.contains('--no-watch')) {
      final dirtyDirs = <String, Set<String>>{};
      Timer? retry;
      DateTime? burstStart;
      void schedule() {
        final now = DateTime.now();
        burstStart ??= now;
        retry?.cancel();
        // 「该 scope 静止 ≥2 秒」才重算：一次拖拽会连着丢几十个事件，每个都
        // 算一遍等于把磁盘按在墙上摩擦。
        //
        // 但**纯 debounce 会被无穷事件饿死**（实测：构建/解压时事件连着来，
        // 2 秒的定时器被一次次重置，永远不触发，整条增量链路等于不存在）。
        // 所以加一个 10 秒上限：一个连续突发最多等 10 秒就必须算一次。
        final waited = now.difference(burstStart!);
        final delay = waited >= const Duration(seconds: 10)
            ? Duration.zero
            : const Duration(seconds: 2);
        retry = Timer(delay, () async {
          kDirtyStats['fire'] = ((kDirtyStats['fire'] as int?) ?? 0) + 1;
          if (dirtyDirs.isEmpty) {
            burstStart = null;
            return;
          }
          if (scanner.paused || scanner.running) {
            kDirtyStats['guardSkip'] =
                ((kDirtyStats['guardSkip'] as int?) ?? 0) + 1;
            retry?.cancel();
            retry = Timer(const Duration(seconds: 2), () {});
            return;
          }
          final taken = Map<String, Set<String>>.from(dirtyDirs);
          dirtyDirs.clear();
          burstStart = null;
          for (final entry in taken.entries) {
            try {
              final n = await scanner.rescanDirs(entry.value);
              kDirtyStats['rounds'] = (kDirtyStats['rounds'] as int) + 1;
              kDirtyStats['changed'] = (kDirtyStats['changed'] as int) + n;
              kDirtyStats['lastDirs'] = entry.value.take(5).toList();
              kDirtyStats['lastAt'] = DateTime.now().toIso8601String();
            } catch (e) {
              // 增量失败不能连累监听：记下来，等下一次事件再来。
              kDirtyStats['lastError'] = '$e';
              _log('dirty rescan failed · $e');
            }
          }
        });
      }

      final watcher = DirWatcher((drive, dirs, overflow) {
        if (drive == '/') return;
        if (overflow) {
          // 缓冲区溢出：这一段变更已经不可枚举，只能整盘标脏。整盘重扫是
          // 重活，服务不自己跑——界面看到 stale 会发许可条。
          if (kStaleDrives.add(drive)) {
            _log('dirty overflow · $drive 标脏，等界面发整盘增量');
          }
        }
        if (dirs.isNotEmpty) (dirtyDirs[drive] ??= <String>{}).addAll(dirs);
        schedule();
      });
      for (final r in config.roots) {
        if (driveOnline(driveKeyOf(r))) {
          unawaited(watcher.watchRoot(r));
        } else {
          _log('watch · ${driveKeyOf(r)} 离线，先不挂监听');
        }
      }
    } else {
      _log('watch · 已按 --no-watch 关闭');
    }
  }

  ProcessSignal.sigint.watch().listen((_) async {
    _log('shutting down');
    await server.close();
    exit(0);
  });
}
