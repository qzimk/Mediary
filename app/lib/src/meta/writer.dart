/// 写入引擎：把「字段 → 新值」交给 exiftool 落地。
///
/// 为什么是 exiftool 而不是自己改字节：EXIF 的 MakerNote 里有一堆**指向 IFD0
/// 的绝对偏移**（佳能、尼康都这么干），我们自己插入或删除一个 tag 就会让这些
/// 偏移失效——照片能打开，但相机型号、镜头、连拍信息全变成乱码。exiftool 有
/// 二十年处理这些坑的经验，这块不值得重写。
///
/// exiftool 是独立子进程，所以：
///   · 主 isolate 不会被 I/O 或解析卡住，帧率不受影响；
///   · 崩了只死子进程，应用还在；
///   · 每个文件单独一次调用，结果能精确归到「哪个文件失败、为什么」，
///     而不是一个批次一个笼统的失败。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'segments.dart';
import 'spec.dart';
import '../plat/trace.dart';

/// 一次写入请求：哪个文件、要改哪些字段。`null` 值表示清空该字段。
class MetaWrite {
  MetaWrite({required this.path, required this.values});

  final String path;
  final Map<MetaField, Object?> values;

  bool get isEmpty => values.isEmpty;
}

class WriteOutcome {
  const WriteOutcome({
    required this.path,
    required this.ok,
    required this.ms,
    this.error,
    this.written = const [],
    this.skipped = const [],
  });

  final String path;
  final bool ok;
  final int ms;
  final String? error;

  /// 真正写下去的 tag（用于日志与「改了哪几项」的展示）。
  final List<String> written;

  /// 这个格式不支持、被跳过的字段（不是错误，但要让人知道）。
  final List<String> skipped;

  @override
  String toString() => ok
      ? 'ok ${_base(path)} ${written.length} 项 ${ms}ms'
      : 'fail ${_base(path)}: $error';
}

String _base(String p) {
  final i = p.lastIndexOf(Platform.pathSeparator);
  return i < 0 ? p : p.substring(i + 1);
}

/// 1×1 的 png（67 字节）。只给引擎预热用：要有一条真实命令才能让 exiftool
/// 把 Perl 模块加载完，读一个自己造的小文件最干净，不碰用户的任何数据。
const List<int> _kOnePixelPng = <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0D, 0x49, 0x44, 0x41, 0x54, 0x78, 0xDA, 0x63, 0xFC, 0xCF, 0xC0, 0xF0,
  0x1F, 0x00, 0x05, 0x00, 0x01, 0xFF, 0xAB, 0xCE, 0x36, 0x89, 0x00, 0x00,
  0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
];

abstract class MetaWriter {
  /// 引擎在不在。不在时上层给明确的降级说明，不要静默失败。
  Future<bool> available();

  /// 引擎自报的身份（版本号）。诊断用。
  Future<String?> version();

  Future<WriteOutcome> write(MetaWrite w, {Duration timeout = const Duration(seconds: 45)});

  /// 读回这个格式所有可写字段的当前值。缺失的字段不出现在 Map 里。
  ///
  /// 返回 null 表示"读不出来"（引擎缺失、超时、JSON 解析失败）——这和
  /// "这个文件确实没写那些字段"是两件事，界面必须区别对待：前者不能给出一排
  /// 空白输入框，那会让人以为文件是空的。
  Future<Map<MetaField, Object?>?> readValues(
    String path,
    MetaFormat fmt, {
    Duration timeout = const Duration(seconds: 25),
  });

  /// 一批文件一次读完：起一次进程读 N 个文件。
  ///
  /// 表格一屏几十行，逐行读就是几十次 exiftool 起停。实测单文件一次
  /// 280–370ms，其中大头是进程启动，跟文件大小几乎无关——所以「一行一个
  /// 进程」这种写法天生慢，批量的成本是 1 次启动 + N 次解析。
  ///
  /// 返回以**传入路径**为键的 Map；某个路径读不出来时值为 null。
  Future<Map<String, Map<MetaField, Object?>?>> readValuesMany(
    List<MapEntry<String, MetaFormat>> jobs, {
    Duration timeout = const Duration(seconds: 40),
  });

  /// 预热读取引擎（常驻进程 / 引擎句柄）。界面一打开就调，把首次冷启动
  /// 挪到用户还没盯住某一行的时候。默认什么都不做。
  Future<void> warmUp() async {}

  /// 上一次批读是否走了「常驻通道超时/坏掉 → 一次性进程重试」这条路。
  /// 只用于日志（`METAREAD ... fallback=1`），不参与业务判断。
  bool get lastReadFellBack => false;
}

/// 一条可执行的引擎命令：可执行文件 + 前置参数 + 工作目录。
///
/// 两种形态：`perl.exe exiftool.pl`（优先）或 `exiftool.exe`（launcher，兜底）。
class _Engine {
  const _Engine(this.exe, this.prefix, this.cwd);

  final String exe;
  final List<String> prefix;
  final String cwd;
}

class ExifToolWriter implements MetaWriter {
  ExifToolWriter({this.exePath});

  /// 不传就用 [locate] 的顺序探测。
  final String? exePath;

  _Engine? _resolved;
  bool _probed = false;
  String? _version;

  // ---- 常驻进程（-stay_open）----
  //
  // 实测一次 exiftool 起停约 350–400ms，读一个文件本身只要几毫秒；表格一屏
  // 几十行，这个启动费就是「元数据看起来读不出来」的全部原因。`-stay_open`
  // 让 exiftool 挂在后台吃标准输入，每次只发参数 + `-execute`，省掉启动。
  //
  // **分帧：靠 stderr 上的 `{ready}` 行，不靠 JSON 方括号配平。**
  // 踩过的坑，后来用真实 exiftool 逐条验证过：
  //   · 启动参数里带 `-q -q` 时，`-echo4 {ready}` 不落 stdout，等它等于等超时；
  //   · 但把 `-echo4 {ready}` 放进**每批命令**里，标记会稳定落在 stderr，
  //     每批一条，且排在「这批的所有 stdout 之后」；
  //   · 只有方括号配平一个判据不可靠：请求的文件全部不存在时 stdout 是空的
  //     （错误只在 stderr），配平永远不会成立，只能干等到超时；
  //     文件名里带 `[` `]` 时也要靠「跳过字符串内容」才不误判，规则太脆。
  // 所以现在：stdout 只负责装 JSON，是否读完由 stderr 的 `{ready}` 说了算；
  // 方括号配平只当「早退」的加速判据（已配平就不必等那 30ms 的确认窗口）。
  //
  // **串行：同一时刻只允许一批占用这条管道。** 这条是那次 20.4 秒的根因：
  // 表格第一批还在等结果时，滚动又入队了几行，`_pumpMeta` 起了第二条批，
  // 两条批共用一个 completer 和一个缓冲——先回来的输出被后发车的批领走，
  // 先发车的那批永远收不到完成信号，只能等满超时。
  Process? _stay;
  StreamSubscription<String>? _stayOut;
  StreamSubscription<String>? _stayErrSub;
  final StringBuffer _stayBuf = StringBuffer();
  final StringBuffer _stayErr = StringBuffer();
  Completer<String>? _stayWait;

  /// 常驻进程「已就绪」的共享 Future：预热与首次读等同一个事件，
  /// 避免两次读在同一条管道上抢一个 completer。
  Future<bool>? _ready;

  /// 「一批读完」的结束标记。放进行命令里，落在 stderr。
  static const String _readyMark = '{ready}';

  /// 单批在常驻通道上的等待上限。
  ///
  /// 正常一批是 16–24 个文件、几十毫秒到半秒（冷启动那批含 Perl 模块加载，
  /// 实测 520ms）。2 秒 = 「明显不对」的分界：超过它就没有理由再等，杀掉
  /// 重建比继续等更划算。
  static const Duration _batchTimeout = Duration(seconds: 2);

  /// 一次性进程重试的上限。正常一处 300–600ms，6 秒是止损线。
  static const Duration _retryTimeout = Duration(seconds: 6);

  /// 连续失败几次就彻底放弃常驻通道（这台机器上它就是不work），
  /// 免得每批都先白等 2 秒。读到一次成功的就归零。
  int _stayFailures = 0;
  static const int _stayMaxFailures = 3;

  /// 批间互斥：后来的批排在前一批后面，绝不并发。
  Future<void> _stayLock = Future<void>.value();

  /// 上一批是否走了「常驻超时/坏掉 → 一次性重试」这条路。
  /// 上层把它写进 `METAREAD ... fallback=1`，方便 grep 定位。
  @override
  bool lastReadFellBack = false;

  /// 把一批排进常驻通道的队尾。
  Future<String?> _stayRead(
    _Engine engine,
    List<String> args, {
    Duration? timeout,
  }) {
    final prev = _stayLock;
    final gate = Completer<void>();
    _stayLock = gate.future;
    return prev.catchError((Object _) {}).then((_) async {
      try {
        return await _stayReadOne(engine, args, timeout ?? _batchTimeout);
      } finally {
        gate.complete();
      }
    });
  }

  Future<String?> _stayReadOne(
    _Engine engine,
    List<String> args,
    Duration timeout,
  ) async {
    if (_stayFailures >= _stayMaxFailures) return null;
    if (!await _ensureReady(engine)) return null;
    final p = _stay;
    if (p == null) return null;

    final c = Completer<String>();
    _stayBuf.clear();
    _stayErr.clear();
    _stayWait = c;

    final payload = <String>[...args, '-echo4', _readyMark, '-execute'].join('\n');
    try {
      p.stdin.write('$payload\n');
      await p.stdin.flush();
    } on Object {
      await _dropStay();
      _stayFailures++;
      return null;
    }

    try {
      final text = await c.future.timeout(timeout);
      _stayFailures = 0;
      // 空串也是正常结果：这批文件全都读不到（文件已不在），不是通道故障。
      return text.trim();
    } on TimeoutException {
      // 不是「再等等」：这一批已经判死。杀进程、下次重建、交给一次性重试。
      _stayFailures++;
      final err = _short(_stayErr.toString());
      await _dropStay();
      if (traceEnabled) {
        traceLog('STAY timeout ms=${timeout.inMilliseconds}'
            ' args=${args.length} failures=$_stayFailures err="$err"');
      }
      return null;
    } on Object catch (e) {
      _stayFailures++;
      await _dropStay();
      if (traceEnabled) traceLog('STAY error $e');
      return null;
    }
  }

  /// 把常驻进程拉起来（已经起来就直接返回）。
  Future<bool> _ensureStay(_Engine engine) async {
    if (_stay != null) return true;
    try {
      final p = await Process.start(
        engine.exe,
        [...engine.prefix, '-stay_open', 'True', '-@', '-', '-q', '-q'],
        workingDirectory: engine.cwd,
      );
      _stay = p;
      _stayBuf.clear();
      _stayErr.clear();
      _stayOut = p.stdout
          .transform(const Utf8Decoder(allowMalformed: true))
          .listen(_stayBuf.write, onDone: _onStayGone, onError: (Object _) {
        _onStayGone();
      });
      // stderr 必须读：它既是错误信息的去处（不读会堵管道），也是这批
      // 读完的信号来源。`{ready}` 混在里面，按整行匹配剔掉。
      _stayErrSub = p.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .listen((chunk) {
        _stayErr.write(chunk);
        if (_readyLineSeen(_stayErr.toString())) _maybeCompleteStay();
      }, onDone: _onStayGone, onError: (Object _) {
        _onStayGone();
      });
      return true;
    } on Object {
      return false;
    }
  }

  /// stderr 里有没有独立成行的 `{ready}`。
  ///
  /// 要求整行相等，是为了不被文件名里恰好出现 `{ready}` 的错误信息骗到。
  static bool _readyLineSeen(String s) {
    for (final line in const LineSplitter().convert(s)) {
      if (line.trim() == _readyMark) return true;
    }
    return false;
  }

  /// 标记到了，再决定用哪份 stdout 交货。
  ///
  /// 标记和 JSON 走的是两条不同的管道，到达顺序没有强保证，所以给一个 30ms
  /// 的确认窗口：JSON 已经配平就立刻交，没配平/是空的就再等一拍把迟到的
  /// 字节收进来。空输出也是合法结果（这批文件全都不在），不能因此挂住。
  void _maybeCompleteStay() {
    final wait = _stayWait;
    if (wait == null || wait.isCompleted) return;
    final text = _stayBuf.toString();
    if (text.trim().isNotEmpty && _jsonComplete(text)) {
      wait.complete(text);
      return;
    }
    Future<void>.delayed(const Duration(milliseconds: 30), () {
      if (!wait.isCompleted) wait.complete(_stayBuf.toString());
    });
  }

  /// 常驻进程自己没了（崩溃 / 被杀）：立刻把在等的那批叫醒，别让它数秒。
  void _onStayGone() {
    if (_stay == null) return;
    _stay = null;
    _stayOut = null;
    _stayErrSub = null;
    _ready = null;
    if (_stayFailures < _stayMaxFailures) _stayFailures++;
    final wait = _stayWait;
    _stayWait = null;
    if (wait != null && !wait.isCompleted) {
      wait.completeError(StateError('stay process gone'));
    }
  }

  /// 常驻进程只起一次；`Process.start` 返回后它在后台加载 Perl 模块
  /// （实测 ~400ms），这期间发过去的命令会排队，等它准备好了自然一起处理。
  Future<bool> _ensureReady(_Engine engine) async {
    if (_stay != null) return true;
    var f = _ready;
    if (f == null) {
      f = _ensureStay(engine);
      _ready = f;
    }
    final ok = await f;
    // 失败（或进程已经死了）就把这个 Future 清掉，下一批重新尝试握手。
    if (!ok || _stay == null) _ready = null;
    return ok;
  }

  @override
  Future<void> warmUp() async {
    final engine = _engine();
    if (engine == null) return;
    if (!await _ensureReady(engine)) return;
    // 光起进程不够：exiftool 的 Perl 模块是「收到第一条命令」才加载的
    // （实测 ~450ms）。所以预热要真的读一个文件——用一张 1×1 的临时 png，
    // 读完立刻删，不碰用户文件。
    Directory? dir;
    try {
      dir = await Directory.systemTemp.createTemp('mediary-meta-warm');
      final probe = File('${dir.path}${Platform.pathSeparator}warm.png');
      await probe.writeAsBytes(_kOnePixelPng, flush: true);
      await _stayRead(engine, ['-q', '-q', '-j', '-FileName', probe.path]);
    } on Object {
      // 预热失败不影响功能：真读的时候会走同一条路。
    } finally {
      try {
        await dir?.delete(recursive: true);
      } on Object {
        // 删不掉也不影响结果。
      }
    }
  }

  /// 这段文本是不是一个已经闭合的 JSON 数组/对象（字符串里的括号不算）。
  static bool _jsonComplete(String s) {
    var depth = 0;
    var started = false;
    var inStr = false;
    var escape = false;
    for (final unit in s.codeUnits) {
      if (inStr) {
        if (escape) {
          escape = false;
        } else if (unit == 0x5C) {
          escape = true;
        } else if (unit == 0x22) {
          inStr = false;
        }
        continue;
      }
      if (unit == 0x22) {
        inStr = true;
      } else if (unit == 0x5B || unit == 0x7B) {
        depth++;
        started = true;
      } else if (unit == 0x5D || unit == 0x7D) {
        depth--;
        if (started && depth == 0) return true;
      }
    }
    return false;
  }

  /// 丢掉常驻进程：取消两条订阅、杀掉子进程、把「已就绪」清空，
  /// 下一批调用会重新握手。
  Future<void> _dropStay() async {
    _stayWait = null;
    _ready = null;
    final p = _stay;
    _stay = null;
    await _stayOut?.cancel();
    _stayOut = null;
    await _stayErrSub?.cancel();
    _stayErrSub = null;
    try {
      p?.kill();
    } on Object {
      // 已经退出就算了。
    }
  }

  /// 读一批 JSON：先走常驻进程，超时/坏掉就杀掉重建，再用一次性进程重试一次。
  ///
  /// 两条路都有硬上限，不存在「无限等」：常驻 2 秒、一次性 6 秒。都失败就
  /// 返回 null，上层把那几格显示成「读不出」——这是确定结论，不是还在转圈。
  Future<List<dynamic>?> _readJson(
    _Engine engine,
    List<String> args,
    Duration timeout,
  ) async {
    lastReadFellBack = false;
    final stay = await _stayRead(engine, args);
    if (stay != null) {
      // 标记到了、stdout 是空的：这批文件一个都没读到（不在/读不出）。
      // 这是确定结论，不必再起一次性进程重试。
      if (stay.isEmpty) return const <dynamic>[];
      final decoded = _decodeList(stay);
      if (decoded != null) return decoded;
      // 标记到了但吐出来的不是 JSON：当作这条通道脏了，重建后再走一次性。
      await _dropStay();
      lastReadFellBack = true;
      if (traceEnabled) traceLog('STAY bad-json, rebuilt');
    } else if (_stayFailures > 0) {
      // 超时 / 进程没了 / 通道脏了：这一批已经落下闸门，转一次性。
      lastReadFellBack = true;
    }
    final retry = timeout < _retryTimeout ? timeout : _retryTimeout;
    try {
      final r = await Process.run(
        engine.exe,
        [...engine.prefix, ...args],
        workingDirectory: engine.cwd,
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      ).timeout(retry);
      if (r.exitCode != 0) {
        if (traceEnabled) {
          traceLog('META onshot exit=${r.exitCode} err="${_short('${r.stderr}')}"');
        }
        return null;
      }
      if (traceEnabled && lastReadFellBack) {
        traceLog('METAFALLBACK oneshot ok ms<=${retry.inMilliseconds}');
      }
      return _decodeList(r.stdout as String);
    } on Object catch (e) {
      if (traceEnabled) traceLog('META onshot fail $e');
      return null;
    }
  }

  static List<dynamic>? _decodeList(String text) {
    final t = text.trim();
    if (t.isEmpty) return null;
    try {
      final decoded = jsonDecode(t);
      return decoded is List ? decoded : null;
    } on Object {
      return null;
    }
  }

  /// 找 exiftool 的顺序：
  /// 1. 环境变量 `MEDIARY_EXIFTOOL`（开发期与调试用，不进产品逻辑）；
  /// 2. 应用 exe 同级 —— 发布包把 exiftool.exe 与 exiftool_files 装在这里；
  /// 3. 工程内 `windows/third_party/exiftool/`（`flutter run` 时的开发态）。
  static List<String> candidatePaths() {
    final out = <String>[];
    final env = Platform.environment['MEDIARY_EXIFTOOL'];
    if (env != null && env.trim().isNotEmpty) out.add(env.trim());
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final sep = Platform.pathSeparator;
    if (Platform.isWindows) {
      out.add('$exeDir${sep}exiftool.exe');
    } else {
      // Linux/macOS：系统包管理器装的 exiftool 优先，其次 exe 同级自带。
      // 打包位优先：macOS .app/Contents/Resources 与 exe 同级 third_party，
      // 其次 Homebrew（Apple Silicon /opt/homebrew、Intel /usr/local）与系统。
      out.addAll([
        '$exeDir$sep..${sep}Resources${sep}exiftool',
        '$exeDir${sep}third_party${sep}exiftool',
        '$exeDir${sep}exiftool',
        '/opt/homebrew/bin/exiftool',
        '/usr/local/bin/exiftool',
        '/usr/bin/exiftool',
      ]);
    }
    final cwd = Directory.current.path;
    final plat = Platform.isWindows ? 'windows' : (Platform.isMacOS ? 'macos' : 'linux');
    final exe = Platform.isWindows ? 'exiftool.exe' : 'exiftool';
    out.add('$cwd$sep$plat${sep}third_party${sep}exiftool$sep$exe');
    return out;
  }

  _Engine? _engine() {
    if (_probed) return _resolved;
    _probed = true;
    final explicit = exePath;
    if (explicit != null && explicit.isNotEmpty) {
      if (!File(explicit).existsSync()) {
        _resolved = null;
        return null;
      }
      _resolved = _engineFor(explicit);
      return _resolved;
    }
    for (final p in candidatePaths()) {
      if (File(p).existsSync()) {
        _resolved = _engineFor(p);
        return _resolved;
      }
    }
    _resolved = null;
    return null;
  }

  /// 把「一个 exiftool 路径」翻译成「一条能跑的进程命令」。
  ///
  /// 关键点：Windows 包里的 `exiftool.exe` 只是个 launcher，它运行时会去
  /// 动态加载 `exiftool_files\perl532.dll`。实测连续拉起 120 次有 17–18 次
  /// 失败（`Failed to load Perl DLL "perl532.dll" code 126`），而且把工作目录
  /// 固定到它旁边也照样失败——这是 launcher 自身的问题，不是我们传参的问题。
  /// 改走同一目录下的 `perl.exe exiftool.pl`（标准导入表加载 DLL），连打
  /// 120 次 0 失败。所以只要包里有 perl.exe + exiftool.pl 就优先走这条。
  static _Engine _engineFor(String path) {
    final file = File(path);
    var dir = file.parent.path;
    // 传进来的可能是 exiftool.exe，也可能是 exiftool_files\exiftool.pl。
    if (dir.toLowerCase().endsWith('exiftool_files')) {
      dir = Directory(dir).parent.path;
    }
    final sep = Platform.pathSeparator;
    final files = '$dir${sep}exiftool_files';
    final perl = '$files${sep}perl.exe';
    final pl = '$files${sep}exiftool.pl';
    if (File(perl).existsSync() && File(pl).existsSync()) {
      return _Engine(perl, [pl], files);
    }
    return _Engine(path, const [], dir);
  }

  @override
  Future<bool> available() async => _engine() != null;

  @override
  Future<String?> version() async {
    if (_version != null) return _version;
    final e = _engine();
    if (e == null) return null;
    try {
      final r = await Process.run(
        e.exe,
        [...e.prefix, '-ver'],
        workingDirectory: e.cwd,
      ).timeout(const Duration(seconds: 10));
      if (r.exitCode == 0) {
        _version = (r.stdout as String).trim();
        return _version;
      }
    } on Object {
      // 探测失败不是错误路径：调用方会看到 null 并给出「组件不可用」。
    }
    return null;
  }

  @override
  Future<WriteOutcome> write(
    MetaWrite w, {
    Duration timeout = const Duration(seconds: 45),
  }) async {
    final started = DateTime.now();
    // 先判格式、再判引擎：格式不支持是产品的确定结论（TIFF 就是不给写），
    // 引擎缺失只是这台机器少个组件。先报前者，用户不会以为是环境问题。
    final MetaFormat fmt;
    try {
      fmt = sniffFormat(await _head(w.path), w.path);
    } on MetaError catch (e) {
      return WriteOutcome(path: w.path, ok: false, ms: 0, error: e.message);
    }
    if (fmt == MetaFormat.unknown) {
      return WriteOutcome(path: w.path, ok: false, ms: 0, error: '不认识的格式');
    }
    final reason = unsupportedReason(fmt);
    if (reason != null) {
      return WriteOutcome(path: w.path, ok: false, ms: 0, error: reason);
    }
    final engine = _engine();
    if (engine == null) {
      return WriteOutcome(
        path: w.path,
        ok: false,
        ms: 0,
        error: '找不到 exiftool（程序目录里没有写入组件）',
      );
    }

    final args = <String>[
      '-charset', 'filename=utf8',
      // 保持文件修改时间：改的是元数据，不是这个文件的"最后改动"。
      // 少了这一个开关，时间轴会按"现在"重排，用户会以为顺序被打乱了。
      '-P',
      // 不生成 _original 副本：我们自己有段级快照，两份备份只会让人分不清
      // 哪个才是能撤销的那份。
      '-overwrite_original',
      '-q', '-q',
    ];
    // 字段值走参数文件（UTF-8），不走命令行。
    //
    // 实测：把中文直接放进 argv，Windows 上 perl 拿到的是被转成 ANSI 代码页
    // 的字节，`檐下采趣` 落盘成 `???²?Ȥ`，回读就是乱码——参数在到达 exiftool
    // 之前就已经坏了，加多少 `-charset` 都救不回来。改成写一个 UTF-8 的
    // 参数文件、用 `-@ 文件`（两个独立参数，不是 `-@文件`），写进去的字节
    // 就是原样 UTF-8，回读也正确。
    final valueArgs = <String>[];
    final written = <String>[];
    final skipped = <String>[];

    for (final entry in w.values.entries) {
      final spec = specOf(entry.key);
      // 只读字段（拍摄参数、视频那几个）连 tag 都不必算：界面上不给入口，
      // 真有人从别处塞进来也不写，直接记成跳过。
      if (!spec.writable) {
        skipped.add(spec.label);
        continue;
      }
      final tag = spec.tagFor(fmt);
      if (tag == null) {
        skipped.add(spec.label);
        continue;
      }
      final v = entry.value;
      if (v == null) {
        valueArgs.add('-$tag=');
        written.add('$tag=∅');
        continue;
      }
      try {
        switch (spec.type) {
          case MetaFieldType.dateTime:
            valueArgs.add('-$tag=${formatExifDateTime(v as DateTime)}');
          case MetaFieldType.multiText:
            final list = v is Iterable ? v : [v];
            for (final one in list) {
              // `+=` 是追加：文件里已有的关键词不丢。批量打标签最需要的就是这个，
              // 用 `=` 会把别人（或别的软件）写过的关键词整段抹掉。
              valueArgs.add('-$tag+=${_check(spec, '$one')}');
            }
          case MetaFieldType.integer:
            valueArgs.add('-$tag=${_check(spec, '$v')}');
          case MetaFieldType.seconds:
            valueArgs.add('-$tag=${_check(spec, '$v')}');
          case MetaFieldType.coordinate:
          case MetaFieldType.text:
            valueArgs.add('-$tag=${_check(spec, '$v')}');
        }
      } on MetaError catch (e) {
        // 值本身不合法（太长、带换行）是"这个文件没写成功"，不是让整批崩掉。
        return WriteOutcome(
          path: w.path,
          ok: false,
          ms: DateTime.now().difference(started).inMilliseconds,
          error: e.message,
          written: written,
          skipped: skipped,
        );
      }
      written.add(tag);
    }

    if (written.isEmpty) {
      return WriteOutcome(
        path: w.path,
        ok: false,
        ms: 0,
        error: '没有这个格式能写的字段',
        skipped: skipped,
      );
    }
    args.add(w.path);

    final argFile = File(
      '${Directory.systemTemp.path}${Platform.pathSeparator}'
      'mediary_meta_${DateTime.now().microsecondsSinceEpoch}.args',
    );
    try {
      await argFile.writeAsString('${valueArgs.join('\n')}\n', encoding: utf8, flush: true);
      final p = await Process.start(
        engine.exe,
        [...engine.prefix, ...args, '-@', argFile.path],
        workingDirectory: engine.cwd,
        runInShell: false,
      );
      final outBuf = StringBuffer();
      final errBuf = StringBuffer();
      final outDone = p.stdout.transform(utf8.decoder).listen(outBuf.write).asFuture<void>();
      final errDone = p.stderr.transform(utf8.decoder).listen(errBuf.write).asFuture<void>();
      var timedOut = false;
      final code = await p.exitCode.timeout(timeout, onTimeout: () {
        timedOut = true;
        p.kill();
        return -1;
      });
      await outDone;
      await errDone;
      final ms = DateTime.now().difference(started).inMilliseconds;
      if (timedOut) {
        return WriteOutcome(
          path: w.path,
          ok: false,
          ms: ms,
          error: '写入超时（${timeout.inSeconds}s 没回来）',
          written: written,
          skipped: skipped,
        );
      }
      if (code == 0) {
        return WriteOutcome(
          path: w.path,
          ok: true,
          ms: ms,
          written: written,
          skipped: skipped,
        );
      }
      final err = errBuf.isEmpty ? outBuf.toString() : errBuf.toString();
      return WriteOutcome(
        path: w.path,
        ok: false,
        ms: ms,
        error: 'exiftool 退出码 $code：${_short(err)}',
        written: written,
        skipped: skipped,
      );
    } on Object catch (e) {
      return WriteOutcome(
        path: w.path,
        ok: false,
        ms: DateTime.now().difference(started).inMilliseconds,
        error: '$e',
        written: written,
        skipped: skipped,
      );
    } finally {
      // 参数文件里有用户的内容，用完就删，不在 temp 里留痕。
      try {
        if (await argFile.exists()) await argFile.delete();
      } on Object {
        // 删不掉也不影响这次写入的结果。
      }
    }
  }

  @override
  Future<Map<MetaField, Object?>?> readValues(
    String path,
    MetaFormat fmt, {
    Duration timeout = const Duration(seconds: 25),
  }) async {
    final engine = _engine();
    if (engine == null) return null;
    final specs = specsFor(fmt);
    if (specs.isEmpty) return const {};

    // 用短名（去掉 `EXIF:`/`XMP:` 这类分组前缀）读：exiftool 会按文件实际
    // 容器挑出那一个有效值，我们不用先知道它是写的 IFD 还是写的 XMP。
    final shortBySpec = <MetaFieldSpec, String>{};
    final names = <String>{};
    for (final s in specs) {
      final tag = s.tagFor(fmt);
      if (tag == null) continue;
      final colon = tag.indexOf(':');
      final short = colon < 0 ? tag : tag.substring(colon + 1);
      shortBySpec[s] = short;
      names.add(short);
    }
    if (names.isEmpty) return const {};

    try {
      final decoded = await _readJson(
        engine,
        [
          '-charset', 'filename=utf8',
          '-q', '-q',
          // 坐标要人能读的十进制，而不是 `23 deg 30' 0.00"`。
          '-c', '%.6f',
          '-j',
          for (final n in names) '-$n',
          path,
        ],
        timeout,
      );
      if (decoded == null || decoded.isEmpty) return null;
      final raw = decoded.first;
      if (raw is! Map) return null;

      final out = <MetaField, Object?>{};
      for (final entry in shortBySpec.entries) {
        final spec = entry.key;
        final value = raw[entry.value];
        if (value == null) continue;
        final parsed = _readAs(spec, value);
        if (parsed != null) out[spec.field] = parsed;
      }
      return out;
    } on Object {
      return null;
    }
  }

  @override
  Future<Map<String, Map<MetaField, Object?>?>> readValuesMany(
    List<MapEntry<String, MetaFormat>> jobs, {
    Duration timeout = const Duration(seconds: 40),
  }) async {
    final out = <String, Map<MetaField, Object?>?>{};
    if (jobs.isEmpty) return out;
    final engine = _engine();
    if (engine == null) {
      for (final j in jobs) {
        out[j.key] = null;
      }
      return out;
    }

    // 每种格式要读的短名不一样（图片读 XMP:Subject、音频读 ID3 的 Title），
    // 一批里取并集发一次命令，回来再按各自格式筛。这样 N 个文件只有一次
    // 进程启动，标签多一点不影响启动耗时。
    final names = <String>{};
    final byFmt = <MetaFormat, Map<String, MetaFieldSpec>>{};
    final paths = <String>[];
    for (final job in jobs) {
      final map = byFmt.putIfAbsent(job.value, () {
        final m = <String, MetaFieldSpec>{};
        for (final s in specsFor(job.value)) {
          final tag = s.tagFor(job.value);
          if (tag == null) continue;
          final colon = tag.indexOf(':');
          final short = colon < 0 ? tag : tag.substring(colon + 1);
          m[short] = s;
          names.add(short);
        }
        return m;
      });
      if (map.isEmpty) {
        out[job.key] = const {};
      } else {
        paths.add(job.key);
      }
    }
    if (paths.isEmpty || names.isEmpty) return out;

    // exiftool 回传的 SourceFile 可能把分隔符写成 `/`，按规范化后的形式对回
    // 我们传进去的路径；对不上就再按文件名兜一次。
    String norm(String p) => p.replaceAll('\\', '/').toLowerCase();
    final byPath = <String, MapEntry<String, MetaFormat>>{
      for (final j in jobs)
        if (paths.contains(j.key)) norm(j.key): j
    };
    final byBase = <String, MapEntry<String, MetaFormat>>{
      for (final j in jobs)
        if (paths.contains(j.key)) norm(_base(j.key)): j
    };

    try {
      final decoded = await _readJson(
        engine,
        [
          '-charset', 'filename=utf8',
          '-q', '-q',
          '-c', '%.6f',
          '-j',
          for (final n in names) '-$n',
          ...paths,
        ],
        timeout,
      );
      if (decoded == null) {
        for (final p in paths) {
          out[p] = null;
        }
        return out;
      }
      for (final raw in decoded) {
        if (raw is! Map) continue;
        final src = raw['SourceFile'];
        if (src is! String) continue;
        final job =
            byPath[norm(src)] ?? byBase[norm(src.split('/').last.split('\\').last)];
        if (job == null) continue;
        final shortMap = byFmt[job.value];
        if (shortMap == null) continue;
        final values = <MetaField, Object?>{};
        for (final e in shortMap.entries) {
          final v = raw[e.key];
          if (v == null) continue;
          final parsed = _readAs(e.value, v);
          if (parsed != null) values[e.value.field] = parsed;
        }
        out[job.key] = values;
      }
      // 命令成功但某个文件没出现在结果里：它读不出来，不是"空的"。
      for (final p in paths) {
        out.putIfAbsent(p, () => null);
      }
      return out;
    } on Object {
      for (final p in paths) {
        out[p] = null;
      }
      return out;
    }
  }

  /// 把 exiftool 的 JSON 值转成我们这一侧的类型。解析不了就当缺失。
  static Object? _readAs(MetaFieldSpec spec, Object raw) {
    switch (spec.type) {
      case MetaFieldType.dateTime:
        return parseExifDateTime('$raw');
      case MetaFieldType.integer:
        // 有的整数 tag 回来时带单位（海拔是 `12 m`），只认前导数字；纯数字照常。
        // 方向是唯一的例外：exiftool 默认给英文描述（`Rotate 180`），
        // 里面那个 180 不是 EXIF 的取值，必须按定义翻译，不能当数字抓。
        if (raw is num) return raw.toInt();
        final t = '$raw'.trim();
        if (spec.field == MetaField.orientation) return _orientationCode(t);
        final m = RegExp(r'-?\d+').firstMatch(t);
        return m == null ? null : int.tryParse(m.group(0)!);
      case MetaFieldType.seconds:
        // `Duration` 有时是秒数，有时是 `15.04 s` 这种带单位的串（取决于
        // 容器与 exiftool 的 print 转换），两种都收；取一位小数就够看。
        final num? d = raw is num
            ? raw.toDouble()
            : double.tryParse(
                RegExp(r'-?\d+(?:\.\d+)?').firstMatch('$raw')?.group(0) ?? '');
        if (d == null || d <= 0) return null;
        return (d * 10).round() / 10;
      case MetaFieldType.multiText:
        if (raw is List) {
          final list = [for (final e in raw) if ('$e'.trim().isNotEmpty) '$e'.trim()];
          return list.isEmpty ? null : list;
        }
        final one = '$raw'.trim();
        return one.isEmpty ? null : [one];
      case MetaFieldType.coordinate:
        return _readCoordinate('$raw');
      case MetaFieldType.text:
        final t = '$raw'.trim();
        return t.isEmpty ? null : t;
    }
  }
  /// exiftool 把 `Orientation` 渲染成英文描述（`Horizontal (normal)`、
  /// `Rotate 180`、`Mirror horizontal and rotate 270 CW`），不是 1/3/6/8。
  /// 这里按 EXIF 定义翻回编号；认不出就返回 null，不猜一个「差不多的角度」。
  static int? _orientationCode(String raw) {
    final t = raw.toLowerCase();
    final n = int.tryParse(t);
    if (n != null) return (n >= 1 && n <= 8) ? n : null;
    final mirror = t.contains('mirror');
    if (t.contains('horizontal (normal)')) return 1;
    if (t.contains('mirror vertical')) return 4;
    if (mirror && !t.contains('rotate')) return 2;
    if (t.contains('180')) return 3;
    if (t.contains('90')) return mirror ? 5 : 6;
    if (t.contains('270')) return mirror ? 7 : 8;
    return null;
  }

  /// `23 deg 30' 0.00" N` / `23.500000 N` / `N23.5` 都收成 `23.5N`。
  ///
  /// 归一化是为了回写：用户看到一个值再原样提交时，写下去的必须是 exiftool
  /// 能稳定解析的形态，而不是它自己的显示串。
  static String? _readCoordinate(String raw) {
    final t = raw.trim();
    if (t.isEmpty) return null;
    final hemi = RegExp(r'[NSEWnsew]').firstMatch(t)?.group(0)?.toUpperCase();
    final deg = RegExp(r'(\d+(?:\.\d+)?)\s*deg').firstMatch(t);
    final num m = deg != null
        ? double.tryParse(deg.group(1)!) ?? 0
        : double.tryParse(t.replaceAll(RegExp(r'[^0-9.\-]'), '')) ?? 0;
    if (m == 0) return null;
    final sign = m < 0 ? -1 : 1;
    final abs = m.abs();
    final text = abs == abs.roundToDouble() ? abs.toStringAsFixed(0) : abs.toStringAsFixed(6);
    // 负号在 exiftool 里等价于 S/W，但我们保留半字母更直观。
    final dir = hemi ?? (sign < 0 ? (abs <= 90 ? 'S' : 'W') : (abs <= 90 ? 'N' : 'E'));
    return '$text$dir';
  }

  static Future<Uint8List> _head(String path) async {
    final f = File(path);
    if (!await f.exists()) {
      throw MetaError('missing', '文件不在了：$path');
    }
    final raf = await f.open();
    try {
      return await raf.read(64);
    } finally {
      await raf.close();
    }
  }

  static String _check(MetaFieldSpec spec, String v) {
    final max = spec.maxLength;
    if (max != null && v.length > max) {
      throw MetaError('too-long', '${spec.label} 超过 $max 个字符');
    }
    if (v.contains('\u0000') || v.contains('\n')) {
      // 换行与 NUL 在 EXIF/IPTC 里会截断整个字段，而且不报错——最难查的那类坑。
      throw MetaError('bad-char', '${spec.label} 里不能有换行或控制字符');
    }
    return v;
  }

  static String _short(String s) {
    final t = s.trim().replaceAll('\n', ' ');
    return t.length <= 200 ? t : '${t.substring(0, 200)}…';
  }
}

/// EXIF 的日期写法：`2023:08:15 14:22:33`。exiftool 也接受 ISO，但中文
/// 环境下 ISO 里那个 `T` 会被某些相机固件当成字面量，统一用 EXIF 原生格式。
String formatExifDateTime(DateTime d) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${d.year.toString().padLeft(4, '0')}:${two(d.month)}:${two(d.day)} '
      '${two(d.hour)}:${two(d.minute)}:${two(d.second)}';
}

/// 把 EXIF 的 `2023:08:15 14:22:33` 解析回 DateTime。解析不了返回 null，
/// 调用方据此判断"这个文件的时间是坏的"，而不是拿一个假日期顶上。
DateTime? parseExifDateTime(String raw) {
  final t = raw.trim();
  if (t.length < 19) return null;
  int? n(int start, int len) => int.tryParse(t.substring(start, start + len));
  final y = n(0, 4), mo = n(5, 2), d = n(8, 2);
  final h = n(11, 2), mi = n(14, 2), s = n(17, 2);
  if (y == null || mo == null || d == null || h == null || mi == null || s == null) {
    return null;
  }
  if (mo < 1 || mo > 12 || d < 1 || d > 31 || h > 23 || mi > 59 || s > 60) {
    return null;
  }
  return DateTime(y, mo, d, h, mi, s);
}