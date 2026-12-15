import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import '../plat/net.dart';

/// PRD 2.1 · File Access Layer, desktop backend.
///
/// The browser cannot read a disk silently, so on desktop Mediary talks to a
/// small local index service (`service/`). The same service source runs on
/// Windows, macOS and Linux, which is what makes "one design, every desktop"
/// possible: the app only ever sees an index plus per-file URLs.
///
/// The service binds 127.0.0.1 and only serves paths it has indexed, so this
/// client can never be used to read arbitrary files.
class LocalService {
  LocalService._();

  static const String tag = 'mediary-local-scan';
  static const List<int> ports = [
    8790,
    8791,
    8792,
    8793,
    8794,
    8795,
    8796,
    8797,
    8798,
    8799
  ];

  static String? _base;
  static String? _platform;
  static List<int>? _cachedPorts;

  static String? get base => _base;
  static String? get platform => _platform;
  static bool get online => _base != null;

  /// Probe a small port range once per session. Returns true when a service
  /// answering with our tag is found.
  static Future<bool> probe({bool force = false}) async {
    if (_base != null && !force) return true;
    _base = null;
    for (final port in _cachedPorts ?? ports) {
      final url = 'http://127.0.0.1:$port/api/health';
      try {
        final body =
            await _getText(url, timeout: const Duration(milliseconds: 900));
        if (body == null || !body.contains('"$tag"')) continue;
        final platformMatch =
            RegExp(r'"platform"\s*:\s*"([^"]+)"').firstMatch(body);
        _base = 'http://127.0.0.1:$port';
        _platform = platformMatch?.group(1);
        _cachedPorts = [port];
        return true;
      } catch (_) {
        continue;
      }
    }
    return false;
  }

  static Future<LocalHealth?> health() async {
    if (!await probe()) return null;
    final body = await _getText('$_base/api/health');
    if (body == null) return null;
    return LocalHealth.parse(body);
  }

  static Future<LocalIndexPage?> fetchIndex(
      {int limit = 0, int offset = 0, String? query}) async {
    if (!await probe()) return null;
    final params = <String>[
      if (limit > 0) 'limit=$limit',
      if (offset > 0) 'offset=$offset',
      if (query != null && query.isNotEmpty) 'q=${Uri.encodeComponent(query)}',
    ];
    final suffix = params.isEmpty ? '' : '?${params.join('&')}';
    final body = await _getText('$_base/api/index$suffix',
        timeout: const Duration(seconds: 40));
    if (body == null) return null;
    // 解析必须离开 UI isolate：`?limit=all` 的载荷是 62MB / 18 万条，同步
    // `jsonDecode` 会把界面钉住几百毫秒到几秒——扫描刚结束、界面正好要刷新的
    // 那一刻最容易撞上，被读成「扫完卡一下」。`Isolate.run` 的返回值是转移而不是
    // 深拷贝（Isolate.exit），所以搬出去几乎不额外花钱。
    return Isolate.run(() => LocalIndexPage.parse(body));
  }

  /// 相似 / 重复图片分组。服务端按 dHash 聚类，这里只做传输与解析。
  static Future<DupReport?> fetchDups() async {
    if (!await probe()) return null;
    final body =
        await _getText('$_base/api/dups', timeout: const Duration(seconds: 60));
    if (body == null) return null;
    try {
      // 同样搬出 UI isolate：重复组可能上千组、每组几十条。
      return await Isolate.run(() => DupReport.parse(body));
    } catch (_) {
      return null;
    }
  }

  static Future<LocalScanState?> fetchScan() async {
    if (!await probe()) return null;
    final body = await _getText('$_base/api/scan');
    if (body == null) return null;
    return LocalScanState.parse(body);
  }

  /// 磁盘权限面：每个扫描根 + 各平台会额外拦一道的目录，能不能真读到。
  ///
  /// 这里只观测、不授权——授权必须用户在系统设置里点，任何替用户点
  /// 「允许」的做法都是越权。应用侧拿这份结果画权限面板。
  static Future<PermReport?> fetchPerms() async {
    if (!await probe()) return null;
    final body = await _getText('$_base/api/perms',
        timeout: const Duration(seconds: 12));
    if (body == null) return null;
    try {
      return PermReport.parse(body);
    } catch (_) {
      return null;
    }
  }

  static Future<bool> requestRescan() async {
    if (!await probe()) return false;
    final result = await httpText('$_base/api/rescan', method: 'POST');
    return result?.status == 200;
  }

  /// 写完元数据让服务端重探这一个文件，返回更新后的索引条目。
  ///
  /// 走服务端而不是本地猜测：拍摄时间、相机、音频标签这些字段的解析规则只有
  /// 服务端有（它的 EXIF 读取和扫描时的口径完全一致）。服务不在线或这个文件
  /// 不在索引里时返回 null，调用方退回本地能确定的部分（体积、刚写的时间）。
  static Future<Map<String, dynamic>?> patchEntry(String absPath) async {
    if (!await probe()) return null;
    final url = '$_base/api/patch?p=${Uri.encodeComponent(absPath)}';
    final result = await httpText(url,
        method: 'POST', timeout: const Duration(seconds: 20));
    if (result == null || result.status != 200) return null;
    try {
      final body = jsonDecode(result.body);
      if (body is! Map) return null;
      if (body['ok'] != true) return null;
      final entry = body['entry'];
      return entry is Map ? entry.cast<String, dynamic>() : null;
    } catch (_) {
      return null;
    }
  }

  /// Stream URL for video / audio / iframe sources. Supports HTTP Range, so a
  /// 2 GB video seeks without copying it into memory.
  static String fileUrl(String absPath) =>
      '$_base/api/file?p=${Uri.encodeComponent(absPath)}';

  /// Read a file's bytes from the local service.
  ///
  /// [maxBytes] caps the transfer with an HTTP Range request, so callers that
  /// only need a prefix (text preview, signature sniff) never drag a 500 MB
  /// log through the network stack and the JS heap.
  static Future<Uint8List?> readBytes(String absPath, {int? maxBytes}) async {
    if (!await probe()) return null;
    final result = await httpBytes(
      fileUrl(absPath),
      headers: maxBytes != null ? {'Range': 'bytes=0-${maxBytes - 1}'} : null,
    );
    if (result == null) return null;
    // 206 = partial content served for a Range request.
    if (result.status != 200 && result.status != 206) return null;
    return result.bytes;
  }

  static Future<String?> readText(String absPath) async {
    if (!await probe()) return null;
    final result = await httpText(fileUrl(absPath));
    if (result == null || result.status != 200) return null;
    return result.body;
  }

  /// 音频内嵌封面（专辑图）。服务端从 ID3 / FLAC PICTURE / MP4 covr 里取，
  /// 取不到回 204——**「没有封面」和「取失败」要分开**，前者不该反复重试。
  static Future<Uint8List?> coverBytes(String absPath) async {
    final r = await coverOf(absPath);
    return r.bytes;
  }

  /// 取专辑封面，并把「确实没有封面」和「这次没问到」分开：
  /// 前者是结论（settled=true, bytes=null），调用方可以永久记住；
  /// 后者（服务还没起来 / 连接断了）不能当成结论，否则一次抖动就把这张
  /// 卡的封面永久判死，之后再也不问。
  static Future<({bool settled, Uint8List? bytes})> coverOf(
      String absPath) async {
    if (!await probe()) return (settled: false, bytes: null);
    final result =
        await httpBytes('$_base/api/cover?p=${Uri.encodeComponent(absPath)}');
    if (result == null) return (settled: false, bytes: null);
    if (result.status == 200) return (settled: true, bytes: result.bytes);
    // 204 = 服务端确认这个文件里没有可取的图，是最终答案。
    if (result.status == 204) return (settled: true, bytes: null);
    return (settled: false, bytes: null);
  }

  static Future<String?> _getText(String url, {Duration? timeout}) async {
    final result = await httpText(url, timeout: timeout);
    if (result == null || result.status != 200) return null;
    return result.body;
  }
}

class LocalHealth {
  const LocalHealth(
      {required this.port,
      required this.total,
      required this.scanning,
      required this.platform});

  final int port;
  final int total;
  final bool scanning;
  final String platform;

  static LocalHealth? parse(String raw) {
    try {
      final map = _decodeObject(raw);
      return LocalHealth(
        port: _asInt(map['port']),
        total: _asInt(map['total']),
        scanning: map['scanning'] == true,
        platform: (map['platform'] as String?) ?? '',
      );
    } catch (_) {
      return null;
    }
  }
}

class LocalScanState {
  const LocalScanState({
    required this.scanning,
    required this.files,
    required this.dirs,
    required this.current,
  });

  final bool scanning;
  final int files;
  final int dirs;
  final String current;

  String get summary {
    if (scanning) {
      final name = current.isEmpty ? '正在遍历磁盘' : current.split('/').last;
      return '正在扫描 · 已找到 $files 个 · $name';
    }
    return '已索引 $files 个文件';
  }

  static LocalScanState? parse(String raw) {
    try {
      final map = _decodeObject(raw);
      return LocalScanState(
        scanning: map['scanning'] == true,
        files: _asInt(map['files']),
        dirs: _asInt(map['dirs']),
        current: (map['current'] as String?) ?? '',
      );
    } catch (_) {
      return null;
    }
  }
}

/// 一条路径的权限探测结果。
class PermItem {
  const PermItem({
    required this.path,
    required this.label,
    required this.role,
    required this.exists,
    required this.read,
    required this.status,
    this.code,
    this.reason,
  });

  final String path;
  final String label;

  /// `root` = 扫描范围里的根，`extra` = 平台额外会拦的目录。
  final String role;
  final bool exists;
  final bool read;
  final String status;
  final int? code;
  final String? reason;

  bool get denied => status == 'denied';
  bool get missing => status == 'missing';

  String get statusLabel => switch (status) {
        'ok' => '可读',
        'denied' => '被拒绝',
        'missing' => '不存在',
        _ => '无法判断',
      };

  /// 一句话说清「为什么」，别只丢一个 errno。
  String get explain => switch (status) {
        'ok' => role == 'root' ? '索引服务能进这个位置' : '这个位置已授权',
        'missing' => '路径不在了，可能盘没插或目录被删',
        'denied' => (code == 1 || code == 13)
            ? '系统拦住了这一层（macOS 是「完全磁盘访问」，Linux 是文件属主）'
            : code == 5
                ? 'Windows 的 ACL 挡住了，需要管理员权限；个人文件通常不受影响'
                : (reason ?? '系统拒绝了访问'),
        _ => reason ?? '探测超时或出现未知错误',
      };

  static PermItem fromMap(Map<String, dynamic> m) => PermItem(
        path: (m['p'] as String?) ?? '',
        label: (m['label'] as String?) ?? '',
        role: (m['role'] as String?) ?? 'extra',
        exists: m['exists'] == true,
        read: m['read'] == true,
        status: (m['status'] as String?) ?? 'error',
        code: (m['code'] as num?)?.toInt(),
        reason: m['reason'] as String?,
      );
}

/// 权限面汇总：给「磁盘权限」面板直接渲染。
class PermReport {
  const PermReport({
    required this.platform,
    required this.home,
    required this.sandboxed,
    required this.flatpak,
    required this.snap,
    required this.items,
    required this.denied,
  });

  final String platform;
  final String home;
  final bool sandboxed;
  final bool flatpak;
  final bool snap;
  final List<PermItem> items;
  final int denied;

  List<PermItem> get roots => items.where((i) => i.role == 'root').toList();
  List<PermItem> get extras => items.where((i) => i.role == 'extra').toList();
  bool get clean => denied == 0;

  /// 打包层是否把「全盘可读」这件事堵死了（跟我们自己无关的那种）。
  bool get boxed => sandboxed || flatpak || snap;

  static PermReport parse(String raw) {
    final map = _decodeObject(raw);
    return PermReport(
      platform: (map['platform'] as String?) ?? '',
      home: (map['home'] as String?) ?? '',
      sandboxed: map['sandboxed'] == true,
      flatpak: map['flatpak'] == true,
      snap: map['snap'] == true,
      denied: _asInt(map['denied']),
      items: [
        for (final i in (map['items'] as List? ?? const []))
          if (i is Map) PermItem.fromMap(i.cast<String, dynamic>()),
      ],
    );
  }
}

class LocalIndexPage {
  const LocalIndexPage({
    required this.total,
    required this.scanning,
    required this.generatedAt,
    required this.files,
  });

  final int total;
  final bool scanning;
  final String generatedAt;
  final List<LocalFile> files;

  LocalFile? byPath(String path) {
    for (final f in files) {
      if (f.path == path) return f;
    }
    return null;
  }

  static LocalIndexPage? parse(String raw) {
    try {
      final map = _decodeObject(raw);
      final list = (map['files'] as List?) ?? const [];
      return LocalIndexPage(
        total: _asInt(map['total']),
        scanning: map['scanning'] == true,
        generatedAt: (map['generatedAt'] as String?) ?? '',
        files: [
          for (final item in list)
            if (item is Map) LocalFile.fromMap(item.cast<String, dynamic>()),
        ],
      );
    } catch (_) {
      return null;
    }
  }
}

class LocalFile {
  const LocalFile({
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
    this.rgb,
    this.luma,
    this.audio,
  });

  final String path;
  final String name;
  final String dir;
  final int size;
  final int modifiedMs;

  /// EXIF 拍摄时间（索引 v3 起）。老缓存没有这项时为 null。
  final int? shotMs;

  /// EXIF 相机标识，如 "Apple iPhone 15 Pro"。
  final String? camera;

  /// 解码后的真实像素尺寸（索引 v4 起，已按 EXIF 方向摆正）。
  final int? width;
  final int? height;

  /// 64 位差异哈希，16 位十六进制串。判断「同一张图」用，别当整数解析。
  final String? dhash;

  /// 平均色 0xRRGGBB 与明度 0..100，用来做「偏暖 / 偏冷 / 偏暗」这类检索。
  final int? rgb;
  final int? luma;

  /// 音频探针结果（索引 v7 起）。图片为 null。
  final AudioInfo? audio;

  /// 时长毫秒（音频）。
  int? get durationMs => audio?.durationMs;

  double? get aspect => (width == null || height == null || height == 0)
      ? null
      : width! / height!;

  /// 横 / 竖 / 方，按 5% 容差判，避免 4032×3024 这种被算成「方」。
  String get orientation {
    final a = aspect;
    if (a == null) return 'unknown';
    if (a > 1.05) return 'landscape';
    if (a < 0.95) return 'portrait';
    return 'square';
  }

  DateTime get modified => DateTime.fromMillisecondsSinceEpoch(modifiedMs);

  static LocalFile fromMap(Map<String, dynamic> map) => LocalFile(
        path: (map['p'] as String?) ?? '',
        name: (map['n'] as String?) ?? '',
        dir: (map['d'] as String?) ?? '',
        size: _asInt(map['s']),
        modifiedMs: _asInt(map['m']),
        shotMs: (map['t'] as num?)?.toInt(),
        camera: map['c'] as String?,
        width: (map['W'] as num?)?.toInt(),
        height: (map['H'] as num?)?.toInt(),
        dhash: map['x'] as String?,
        rgb: (map['g'] as num?)?.toInt(),
        luma: (map['lu'] as num?)?.toInt(),
        audio: map['au'] is Map
            ? AudioInfo.fromMap((map['au'] as Map).cast<String, dynamic>())
            : null,
      );
}

/// 音频元数据：容器信息 + 标签 + （WAV 才有的）响度与包络。
///
/// 全部来自索引，前端不再需要为了「这首歌多长」去加载音频：
/// `<audio>` 只在真正播放时才解码，桌面端千万不能拿它当元数据源。
class AudioInfo {
  const AudioInfo({
    this.durationMs,
    this.sampleRate,
    this.bitrateKbps,
    this.channels,
    this.title,
    this.artist,
    this.album,
    this.year,
    this.loudness,
    this.wave,
  });

  final int? durationMs;
  final int? sampleRate;
  final int? bitrateKbps;
  final int? channels;
  final String? title;
  final String? artist;
  final String? album;
  final int? year;

  /// 响度 0–100（dBFS 映射）。
  final int? loudness;

  /// 32 段峰值包络，每段一个十六进制字符（0–f）。目前只有 WAV 有。
  final String? wave;

  static AudioInfo fromMap(Map<String, dynamic> m) => AudioInfo(
        durationMs: (m['d'] as num?)?.toInt(),
        sampleRate: (m['sr'] as num?)?.toInt(),
        bitrateKbps: (m['br'] as num?)?.toInt(),
        channels: (m['ch'] as num?)?.toInt(),
        title: m['ti'] as String?,
        artist: m['ar'] as String?,
        album: m['al'] as String?,
        year: (m['yr'] as num?)?.toInt(),
        loudness: (m['lo'] as num?)?.toInt(),
        wave: m['wv'] as String?,
      );

  /// 0.0–1.0 的条高序列，直接喂给波形绘制。
  List<double>? get bars {
    final w = wave;
    if (w == null || w.isEmpty) return null;
    return [
      for (final c in w.split(''))
        ((int.tryParse(c, radix: 16) ?? 0) / 15).clamp(0.0, 1.0),
    ];
  }

  String get durationLabel {
    final ms = durationMs;
    if (ms == null) return '';
    final total = ms ~/ 1000;
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    if (h > 0)
      return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
    return '$m:${s.toString().padLeft(2, '0')}';
  }
}

/// Tiny JSON reader for the index payload.
Map<String, dynamic> _decodeObject(String raw) =>
    jsonDecode(raw) as Map<String, dynamic>;

int _asInt(Object? value) =>
    value is num ? value.toInt() : int.tryParse('$value') ?? 0;

/// 一组「同一张图的不同副本」。
class DupGroup {
  DupGroup(this.files) : redundantBytes = _calculateRedundantBytes(files);
  final List<DupFile> files;

  /// 构造时落定。排序比较器会读取 O(n log n) 次，不能每次再扫两遍文件。
  final int redundantBytes;

  static int _calculateRedundantBytes(List<DupFile> files) {
    if (files.length < 2) return 0;
    var largest = 0;
    var total = 0;
    for (final f in files) {
      if (f.size > largest) largest = f.size;
      total += f.size;
    }
    return total - largest;
  }
}

class DupFile {
  DupFile(
      {required this.path,
      required this.name,
      required this.size,
      this.width,
      this.height,
      this.shotMs});
  final String path;
  final String name;
  final int size;
  final int? width;
  final int? height;
  final int? shotMs;
}

class DupReport {
  DupReport({required this.scanned, required List<DupGroup> groups})
      : groups = groups,
        fileCount = _countFiles(groups),
        redundantBytes = _countRedundantBytes(groups);
  final int scanned;
  final List<DupGroup> groups;
  final int fileCount;
  final int redundantBytes;

  static int _countFiles(List<DupGroup> groups) {
    var n = 0;
    for (final g in groups) {
      n += g.files.length;
    }
    return n;
  }

  static int _countRedundantBytes(List<DupGroup> groups) {
    var n = 0;
    for (final g in groups) {
      n += g.redundantBytes;
    }
    return n;
  }

  static DupReport parse(String raw) {
    final map = _decodeObject(raw);
    final list = (map['groups'] as List?) ?? const [];
    final groups = <DupGroup>[];
    for (final g in list) {
      final gm = g as Map<String, dynamic>;
      final files = <DupFile>[
        for (final f in (gm['files'] as List? ?? const []))
          DupFile(
            path: ((f as Map<String, dynamic>)['p'] as String?) ?? '',
            name: (f['n'] as String?) ?? '',
            size: _asInt(f['s']),
            width: (f['W'] as num?)?.toInt(),
            height: (f['H'] as num?)?.toInt(),
            shotMs: (f['t'] as num?)?.toInt(),
          ),
      ];
      if (files.length > 1) groups.add(DupGroup(files));
    }
    return DupReport(
        scanned: (map['scanned'] as num?)?.toInt() ?? 0, groups: groups);
  }
}
