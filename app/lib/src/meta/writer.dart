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

  /// 找 exiftool 的顺序：
  /// 1. 环境变量 `MEDIARY_EXIFTOOL`（开发期与调试用，不进产品逻辑）；
  /// 2. 应用 exe 同级 —— 发布包把 exiftool.exe 与 exiftool_files 装在这里；
  /// 3. 工程内 `windows/third_party/exiftool/`（`flutter run` 时的开发态）。
  static List<String> candidatePaths() {
    final out = <String>[];
    final env = Platform.environment['MEDIARY_EXIFTOOL'];
    if (env != null && env.trim().isNotEmpty) out.add(env.trim());
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    out.add('$exeDir${Platform.pathSeparator}exiftool.exe');
    final cwd = Directory.current.path;
    out.add('$cwd${Platform.pathSeparator}windows${Platform.pathSeparator}'
        'third_party${Platform.pathSeparator}exiftool'
        '${Platform.pathSeparator}exiftool.exe');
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
      final r = await Process.run(
        engine.exe,
        [
          ...engine.prefix,
          '-charset', 'filename=utf8',
          '-q', '-q',
          // 坐标要人能读的十进制，而不是 `23 deg 30' 0.00"`。
          '-c', '%.6f',
          '-j',
          for (final n in names) '-$n',
          path,
        ],
        workingDirectory: engine.cwd,
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      ).timeout(timeout);
      if (r.exitCode != 0) return null;
      final decoded = jsonDecode(r.stdout as String);
      if (decoded is! List || decoded.isEmpty) return null;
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

  /// 把 exiftool 的 JSON 值转成我们这一侧的类型。解析不了就当缺失。
  static Object? _readAs(MetaFieldSpec spec, Object raw) {
    switch (spec.type) {
      case MetaFieldType.dateTime:
        return parseExifDateTime('$raw');
      case MetaFieldType.integer:
        return raw is num ? raw.toInt() : int.tryParse('$raw');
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