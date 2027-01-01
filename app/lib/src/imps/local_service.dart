import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import '../core/errors/mediary_error.dart';
import '../plat/net.dart';
import '../plat/perms.dart';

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

  /// 最近一次服务错误（结构化，0.4 迁移）：旧路径仍返回 null/false
  /// 保行为不变，错误原因收在这里供界面按码分流，不再靠字符串猜。
  /// 成功请求不清它——它记的是「最近一次失败」，不是当前状态。
  static MediaryError? lastError;


  static String? get base => _base;
  static String? get platform => _platform;
  static bool get online => _base != null;

  /// Probe a small port range once per session. Returns true when a service
  /// answering with our tag is found.
  static Future<bool>? _probeInFlight;
  static DateTime _probeFailedAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// 探活：并发去重 + 失败负缓存 5 秒 + 十端口并行。
  /// 旧版串行十端口各等 900ms，服务不在时每次调用挂 ~9 秒；
  /// 缩略图/封面逐卡调用会堆成连锁卡顿。负缓存内直接回 false 降级，
  /// force（用户点连接/重试）绕过负缓存。
  static Future<bool> probe({bool force = false}) {
    if (_base != null && !force) return Future.value(true);
    if (!force &&
        DateTime.now().difference(_probeFailedAt) <
            const Duration(seconds: 5)) {
      return Future.value(false);
    }
    return _probeInFlight ??= _probeNow().whenComplete(() {
      _probeInFlight = null;
    });
  }

  static DateTime _autoStartAt = DateTime.fromMillisecondsSinceEpoch(0);

  static Future<bool> _probeNow() async {
    if (await _probePorts()) return true;
    // 旧端口失效（服务重启换了端口）：放开全范围再探一次，别误判不在。
    if (_cachedPorts != null) {
      _cachedPorts = null;
      if (await _probePorts()) return true;
    }
    // 服务不在就自己拉起来：flutter run / 双击应用即带服务，用户不用单开。
    // 拉起尝试有冷却，免得二进制缺失时每次探活都白等；拉起后轮询等它
    // 绑端口（冷启动要读索引缓存，给足时间但有界）。
    final now = DateTime.now();
    if (now.difference(_autoStartAt) > const Duration(seconds: 30)) {
      _autoStartAt = now;
      if (await ServiceHost.start()) {
        for (var i = 0; i < 20; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 300));
          if (await _probePorts()) return true;
        }
      }
    }
    _base = null;
    _probeFailedAt = DateTime.now();
    return false;
  }

  static Future<bool> _probePorts() async {
    final candidates = _cachedPorts ?? ports;
    final results = await Future.wait(candidates.map((port) async {
      final body = await _getText('http://127.0.0.1:$port/api/health',
          timeout: const Duration(milliseconds: 900));
      return (port, body);
    }));
    for (final (port, body) in results) {
      if (body == null || !body.contains('"$tag"')) continue;
      final platformMatch =
          RegExp(r'"platform"\s*:\s*"([^"]+)"').firstMatch(body);
      _base = 'http://127.0.0.1:$port';
      _platform = platformMatch?.group(1);
      _cachedPorts = [port];
      return true;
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
    // 取字节不取文本：62MB 载荷在 UI isolate 上 utf8 解码 + join 成大串
    // 本身就是一堵；字节搬进 isolate 再解码+解析，UI 只收结果。
    final res = await httpBytes('$_base/api/index$suffix',
        timeout: const Duration(seconds: 40));
    if (res == null || res.status != 200) return null;
    final bytes = res.bytes;
    return Isolate.run(() => LocalIndexPage.parse(utf8.decode(bytes)));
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

  /// 自动排除的目录名单（单目录超 5 万项时服务端自动加入）。
  static Future<List<String>> fetchAutoExcludes() async {
    if (!await probe()) return const [];
    final body = await _getText('$_base/api/excludes');
    if (body == null) return const [];
    try {
      final map = jsonDecode(body) as Map<String, dynamic>;
      return ((map['autoExclude'] as List?) ?? const []).cast<String>();
    } catch (_) {
      return const [];
    }
  }

  static Future<bool> removeAutoExclude(String path) async {
    if (!await probe()) return false;
    final result = await httpText(
        '$_base/api/excludes/remove?p=${Uri.encodeComponent(path)}',
        method: 'POST',
        timeout: const Duration(seconds: 8));
    return result?.status == 200;
  }

  /// 索引**一个盘**，作用域 fail-closed（2026-12-29 P1）：盘符缺失/非法
  /// 直接拒绝，绝不退化成全部盘。旧服务二进制不认 `?d=` 时会全盘扫且
  /// 回包不回显 drive——发现回显不一致立刻取消，不让它继续全盘跑。
  ///
  /// 这是重活：调用方必须先拿到用户同意（许可条），不要顺手自动调。
  static Future<bool> startScan({required String? drive}) async {
    final d = (drive ?? '').trim().toUpperCase();
    if (d.length != 1 || d.codeUnitAt(0) < 0x41 || d.codeUnitAt(0) > 0x5A) {
      return false;
    }
    if (!await probe()) return false;
    final result = await httpText('$_base/api/scan/start?d=$d',
        method: 'POST', timeout: const Duration(seconds: 8));
    if (result?.status != 200) return false;
    // 回显校验：服务端必须明确回 drive==目标盘，否则视为旧二进制
    // 已按全部盘启动，立即取消并报失败。
    var echoed = '';
    try {
      final map = jsonDecode(result!.body) as Map<String, dynamic>;
      echoed = '${map['drive'] ?? ''}'.toUpperCase();
    } catch (_) {}
    if (echoed != d) {
      await cancelScan();
      return false;
    }
    return true;
  }

  /// 取消正在跑的那一轮索引。服务端不会把已经扫完的目录丢掉。
  static Future<bool> cancelScan() async {
    if (!await probe()) return false;
    final result = await httpText('$_base/api/scan/cancel',
        method: 'POST', timeout: const Duration(seconds: 8));
    return result?.status == 200;
  }

  /// 托盘菜单「暂停索引 / 恢复」：只挡下一层目录，不中断正在解码的一批。
  static Future<bool> setPaused(bool pause) async {
    if (!await probe()) return false;
    final result = await httpText('$_base/api/${pause ? 'pause' : 'resume'}',
        method: 'POST', timeout: const Duration(seconds: 8));
    return result?.status == 200;
  }

  /// 退出应用时顺手关服务：让索引服务进程自己收尾退出。
  /// 服务没在跑 / 是旧二进制（无此接口）都安静返回 false，不挡退出。
  static Future<bool> shutdown() async {
    // 关全部实例，不只探活钉住的那一个：历史多开的旧进程
    // （2027-01-01 业主杀出 6 个）退出时一并收掉，不留后台混乱。
    var any = false;
    await Future.wait(ports.map((port) async {
      final base = 'http://127.0.0.1:$port';
      final health = await _getText('$base/api/health',
          timeout: const Duration(milliseconds: 600));
      if (health == null || !health.contains('"$tag"')) return;
      final result = await httpText('$base/api/shutdown',
          method: 'POST', timeout: const Duration(seconds: 3));
      if (result?.status == 200) any = true;
    }));
    if (any) {
      _base = null;
      _cachedPorts = null;
    }
    return any;
  }

  /// 盘的状态面：在线 / 已索引多少 / 上次索引时间 / 需不需要整盘增量。
  static Future<LocalDrives?> fetchDrives() async {
    if (!await probe()) return null;
    final body = await _getText('$_base/api/drives',
        timeout: const Duration(seconds: 8));
    if (body == null) return null;
    try {
      return await Isolate.run(() => LocalDrives.parse(body));
    } catch (_) {
      return null;
    }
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
      timeout: const Duration(seconds: 15),
    );
    if (result == null) return null;
    // 206 = partial content served for a Range request.
    if (result.status != 200 && result.status != 206) return null;
    return result.bytes;
  }

  /// 服务端缩略图成品：应用直读不到文件时的兜底，只收几十 KB JPEG，
  /// 不整文件搬运。204/失败返回 null，调用方退回整文件冷解码。
  static Future<Uint8List?> thumbBytes(String absPath, int width) async {
    if (!await probe()) return null;
    final result = await httpBytes(
      '$_base/api/thumb?p=${Uri.encodeComponent(absPath)}&w=$width',
      timeout: const Duration(seconds: 20),
    );
    if (result == null || result.status != 200) return null;
    return result.bytes.isEmpty ? null : result.bytes;
  }

  static Future<String?> readText(String absPath) async {
    if (!await probe()) return null;
    final result =
        await httpText(fileUrl(absPath), timeout: const Duration(seconds: 15));
    if (result == null) return null;
    if (result.status != 200) {
      lastError =
          MediaryError.fromServiceResponse(result.status, result.body);
      return null;
    }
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
    final result = await httpBytes(
        '$_base/api/cover?p=${Uri.encodeComponent(absPath)}',
        timeout: const Duration(seconds: 8));
    if (result == null) return (settled: false, bytes: null);
    if (result.status == 200) return (settled: true, bytes: result.bytes);
    // 204 = 服务端确认这个文件里没有可取的图，是最终答案。
    if (result.status == 204) return (settled: true, bytes: null);
    return (settled: false, bytes: null);
  }

  /// 软件图标（缩略图规则第二档）：取不到内嵌预览的格式，显示能打开它的
  /// 软件的图标（如 .psd → Photoshop）。服务端按本机已装软件识别，
  /// 只传扩展名。204 = 本机没有可取的图标，是结论（settled）。
  static Future<({bool settled, Uint8List? bytes})> appIconOf(
      String ext) async {
    if (!await probe()) return (settled: false, bytes: null);
    final result = await httpBytes(
        '$_base/api/appicon?ext=${Uri.encodeComponent(ext.toLowerCase())}',
        timeout: const Duration(seconds: 8));
    if (result == null) return (settled: false, bytes: null);
    if (result.status == 200) return (settled: true, bytes: result.bytes);
    if (result.status == 204) return (settled: true, bytes: null);
    return (settled: false, bytes: null);
  }

  /// 网页截图（缩略图规则第一档，网页文件）：服务端借本机浏览器无头截图，
  /// 不内置浏览器。204 = 截不到（无浏览器/打不开），是结论，落浏览器图标。
  static Future<({bool settled, Uint8List? bytes})> webSnapOf(
      String absPath) async {
    if (!await probe()) return (settled: false, bytes: null);
    final result = await httpBytes(
        '$_base/api/websnap?p=${Uri.encodeComponent(absPath)}',
        timeout: const Duration(seconds: 40));
    if (result == null) return (settled: false, bytes: null);
    if (result.status == 200) return (settled: true, bytes: result.bytes);
    if (result.status == 204) return (settled: true, bytes: null);
    return (settled: false, bytes: null);
  }

  /// 影幕高密波形：打开影幕即向服务要 4096 段峰值，
  /// 服务端 isolate/ffmpeg 解析+落盘缓存，应用主线程只等结果。
  /// null = 解析不出/服务未连，影幕退回索引 32 段包络。
  static Future<List<double>?> waveOf(String absPath, {int segs = 4096}) async {
    final r = await waveProbe(absPath, segs: segs);
    return r.peaks;
  }

  /// 波形探针定论语义（2027-01-01 解码失败状态）：200 有峰值、
  /// 204 服务端解析不出（坏文件/无 ffmpeg）都是结论 settled=true；
  /// 服务未连/超时/旧服务无此端点是没问到 settled=false，不许把
  /// 「没问到」当解码失败判死，与 coverOf 同口径。
  static Future<({bool settled, List<double>? peaks})> waveProbe(
      String absPath,
      {int segs = 4096}) async {
    if (!await probe()) return (settled: false, peaks: null);
    Future<HttpText?> ask(String base) => httpText(
        '$base/api/wave?p=${Uri.encodeComponent(absPath)}&segs=$segs',
        timeout: const Duration(seconds: 45));
    var result = await ask(_base!);
    if (result == null || (result.status != 200 && result.status != 204)) {
      // 多个旧服务进程抢端口时，探活可能钉在没有 /api/wave 的旧进程上。
      // 逐端口找能回波形的那个，并把 _base 切过去，后续请求不再走旧的。
      for (final port in ports) {
        final base = 'http://127.0.0.1:$port';
        if (base == _base) continue;
        final health = await _getText('$base/api/health',
            timeout: const Duration(milliseconds: 900));
        if (health == null || !health.contains('"$tag"')) continue;
        result = await ask(base);
        if (result != null && (result.status == 200 || result.status == 204)) {
          _base = base;
          _cachedPorts = [port];
          break;
        }
      }
    }
    if (result == null) return (settled: false, peaks: null);
    if (result.status == 204) return (settled: true, peaks: null);
    if (result.status != 200) return (settled: false, peaks: null);
    try {
      final m = _decodeObject(result.body);
      final raw = m['peaks'];
      if (raw is! List || raw.isEmpty) {
        return (settled: true, peaks: null);
      }
      return (
        settled: true,
        peaks: [
          for (final v in raw) ((v as num).toDouble()).clamp(0.0, 1.0),
        ],
      );
    } catch (_) {
      return (settled: false, peaks: null);
    }
  }

  static Future<String?> _getText(String url, {Duration? timeout}) async {
    // 无超时 = 服务假死时无限等待，所有路径默认 8 秒封顶。
    final result =
        await httpText(url, timeout: timeout ?? const Duration(seconds: 8));
    if (result == null) return null;
    if (result.status != 200) {
      lastError =
          MediaryError.fromServiceResponse(result.status, result.body);
      return null;
    }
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
    this.drive = '',
    this.paused = false,
    this.cancelled = false,
    this.kind = '',
    this.doneDrives = const [],
    this.phase = '',
    this.runId = 0,
    this.found = 0,
    this.queuedDrives = const [],
    this.error = '',
    this.backfillPending = 0,
    this.cloudPlaceholders = 0,
  });

  final bool scanning;
  final int files;
  final int dirs;
  final String current;

  /// 正在索引哪个盘（大写盘符），空 = 还没开始 / 全部。
  final String drive;
  final bool paused;
  final bool cancelled;
  final String kind;
  final List<String> doneDrives;

  /// 状态机阶段：queued/scanning/finalizing/done/cancelled/failed。
  /// 老服务不报时为空，按 scanning/cancelled 兜底。
  final String phase;
  final int runId;

  /// 本轮已确认数（单调）；files 含其它盘 preserved，重扫时会回落，
  /// 横幅只显示 found，免得数字摆上摆下。
  final int found;
  final List<String> queuedDrives;
  final String error;
  final int backfillPending;
  final int cloudPlaceholders;

  bool get isTerminal =>
      phase == 'done' ||
      phase == 'cancelled' ||
      phase == 'failed' ||
      (phase.isEmpty && !scanning);

  LocalScanState withFound(int f) => LocalScanState(
        scanning: scanning,
        files: files,
        dirs: dirs,
        current: current,
        drive: drive,
        paused: paused,
        cancelled: cancelled,
        kind: kind,
        doneDrives: doneDrives,
        phase: phase,
        runId: runId,
        found: f,
        queuedDrives: queuedDrives,
        error: error,
        backfillPending: backfillPending,
        cloudPlaceholders: cloudPlaceholders,
      );

  String get summary {
    final shown = found > 0 ? found : files;
    final queue =
        queuedDrives.isEmpty ? '' : ' · ${queuedDrives.join('/')} 盘排队';
    if (phase == 'failed') return '索引失败${error.isEmpty ? '' : '：$error'}';
    if (phase == 'cancelled' || cancelled) {
      return '已取消 · 本轮已找到 $shown 个';
    }
    if (phase == 'finalizing') return '正在收尾 · 本轮已找到 $shown 个$queue';
    if (phase == 'queued') return '排队等待索引$queue';
    if (scanning) {
      final name = current.isEmpty ? '正在遍历磁盘' : current.split('/').last;
      final where = drive.isEmpty ? '' : '$drive 盘 · ';
      final hold = paused ? '已暂停 · ' : '';
      return '${hold}正在索引 $where本轮已找到 $shown 个 · $name$queue';
    }
    final cloud =
        cloudPlaceholders > 0 ? ' · 云占位 $cloudPlaceholders 个只记账' : '';
    if (backfillPending > 0) {
      return '文件名层可用 · 内容补算剩 $backfillPending 个$cloud';
    }
    return '${drive.isEmpty ? '已索引 $files 个文件' : '$drive 盘已索引 $files 个文件'}$cloud';
  }

  static LocalScanState? parse(String raw) {
    try {
      final map = _decodeObject(raw);
      return LocalScanState(
        scanning: map['scanning'] == true,
        files: _asInt(map['files']),
        dirs: _asInt(map['dirs']),
        current: (map['current'] as String?) ?? '',
        drive: (map['drive'] as String?) ?? '',
        paused: map['paused'] == true,
        cancelled: map['cancelled'] == true,
        kind: (map['kind'] as String?) ?? '',
        doneDrives: ((map['doneDrives'] as List?) ?? const []).cast<String>(),
        phase: (map['phase'] as String?) ?? '',
        runId: _asInt(map['runId']),
        found: _asInt(map['found']),
        queuedDrives:
            ((map['queuedDrives'] as List?) ?? const []).cast<String>(),
        error: (map['error'] as String?) ?? '',
        backfillPending: _asInt(map['backfillPending']),
        cloudPlaceholders: _asInt(map['cloudPlaceholders']),
      );
    } catch (_) {
      return null;
    }
  }
}

/// 一个盘的现状。**「没索引过」和「索引了 0 个」是两件事**：前者要给许可条，
/// 后者就是空盘。`scannedAt == null` 区分它们。
class LocalDrive {
  const LocalDrive({
    required this.letter,
    required this.path,
    required this.online,
    required this.indexed,
    this.scannedAt,
    this.stale = false,
    this.scanning = false,
    this.volumeType = '',
    this.label = '',
  });

  final String letter;
  final String path;
  final bool online;
  final int indexed;
  final String? scannedAt;

  /// 卷类型：`fixed` / `removable` / `remote` / `cdrom` / `ramdisk` / `unknown`。
  /// 老版本服务不报这个字段时为空串，上层按固定盘处理。
  final String volumeType;

  /// 卷标（用户给盘起的名字），没有就是空串。
  final String label;

  /// 服务端的变更通知溢出过：整盘都脏了，需要一次整盘增量（重活，要许可）。
  final bool stale;
  final bool scanning;

  bool get neverIndexed => scannedAt == null;

  DateTime? get scannedTime =>
      scannedAt == null ? null : DateTime.tryParse(scannedAt!);

  static LocalDrive fromMap(Map<String, dynamic> m) => LocalDrive(
        letter: (m['d'] as String?) ?? '',
        path: (m['path'] as String?) ?? '',
        online: m['online'] == true,
        indexed: _asInt(m['indexed']),
        scannedAt: m['scannedAt'] as String?,
        stale: m['stale'] == true,
        scanning: m['scanning'] == true,
        volumeType: (m['type'] as String?) ?? '',
        label: (m['label'] as String?) ?? '',
      );
}

/// `/api/drives` 的整份回答：每盘状态 + 当前这一轮扫描的进度。
class LocalDrives {
  const LocalDrives({
    required this.drives,
    required this.scanning,
    required this.paused,
    required this.rev,
    this.scan,
  });

  final List<LocalDrive> drives;
  final bool scanning;
  final bool paused;
  final int rev;
  final LocalScanState? scan;

  LocalDrive? byLetter(String letter) {
    for (final d in drives) {
      if (d.letter == letter) return d;
    }
    return null;
  }

  static LocalDrives? parse(String raw) {
    try {
      final map = _decodeObject(raw);
      return LocalDrives(
        drives: [
          for (final item in (map['drives'] as List? ?? const []))
            if (item is Map) LocalDrive.fromMap(item.cast<String, dynamic>()),
        ],
        scanning: map['scanning'] == true,
        paused: map['paused'] == true,
        rev: _asInt(map['rev']),
        scan: map['scan'] is Map
            ? LocalScanState.parse(jsonEncode(map['scan']))
            : null,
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
    this.hasTrack = false,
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

  /// 容器里确有音轨（视频用，服务端 at 标记）。
  final bool hasTrack;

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
        hasTrack: m['at'] == 1,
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

/// 横幅计数单调守卫：同一 runId 内只增不减。服务端已保证单调，
/// 这里防旧服务/混口径回包让数字倒退；新 runId 才允许从 0 起。
class ScanProgressGuard {
  int _runId = -1;
  int _shown = 0;
  LocalScanState apply(LocalScanState state) {
    if (state.runId != _runId) {
      _runId = state.runId;
      _shown = 0;
    }
    if (state.found > _shown) _shown = state.found;
    return state.withFound(_shown);
  }
}
