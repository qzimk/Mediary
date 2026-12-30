/// LibreOffice 无头转换实现（桌面）。
///
/// 「PPT 等半天不呈现」的几处旧伤（2026-12-30 修）：
/// * 缓存命中也要排在串行队列后面——前面一个大文件转换堵住，
///   已转好的也等。缓存检查移到排队之前。
/// * Windows 用 soffice.exe（GUI 启动器）会立刻返回、转换在后台
///   脱钩跑，exitCode 回来时产物还没生成，误判失败或干等。
///   优先 soffice.com（控制台版，真正等转换完）；exe 兜底时
///   轮询产物文件出现且大小稳定。
/// * 没装的探测结果永久缓存：用户装好 LibreOffice 后应用内
///   永远说没装。负结果 60 秒过期重探。
/// * 等待无阶段、无取消：加 onPhase 回报（排队/检测/转换）与
///   取消令牌，影幕能给明确状态和取消按钮。
library;

import 'dart:async';
import 'dart:io';

class OfficeConvertResult {
  const OfficeConvertResult(
      {this.pdfPath,
      this.error,
      this.cancelled = false,
      this.missingLibreOffice = false});
  final String? pdfPath;
  final String? error;
  final bool cancelled;

  /// 没装 LibreOffice：pptx 调用方据此回自研渲染兜底，
  /// 与「装了但转换失败」分开（后者也兜底，但文案不同）。
  final bool missingLibreOffice;
}

/// 取消令牌：影幕点取消时调 [cancel]，转换进程被杀、队列放行。
class OfficeConvertCancel {
  bool _cancelled = false;
  void Function()? _onCancel;
  bool get cancelled => _cancelled;
  void cancel() {
    _cancelled = true;
    _onCancel?.call();
  }
}

String? _sofficeCache;
DateTime? _sofficeProbedAt;

Future<String?> _findSoffice() async {
  final probedAt = _sofficeProbedAt;
  if (probedAt != null &&
      DateTime.now().difference(probedAt) < const Duration(seconds: 60)) {
    return _sofficeCache;
  }
  _sofficeProbedAt = DateTime.now();
  _sofficeCache = null;
  final candidates = <String>[
    if (Platform.isWindows) ...[
      // .com 是控制台版：等转换真正完成才返回。exe 是 GUI 启动器，
      // 立刻脱钩返回，产物还没生成（等半天/误判失败的根源之一）。
      r'C:\Program Files\LibreOffice\program\soffice.com',
      r'C:\Program Files\LibreOffice\program\soffice.exe',
      r'C:\Program Files (x86)\LibreOffice\program\soffice.com',
      r'C:\Program Files (x86)\LibreOffice\program\soffice.exe',
    ],
    if (Platform.isMacOS)
      '/Applications/LibreOffice.app/Contents/MacOS/soffice',
    if (Platform.isLinux) ...['/usr/bin/soffice', '/usr/bin/libreoffice'],
  ];
  for (final c in candidates) {
    if (File(c).existsSync()) return _sofficeCache = c;
  }
  // PATH 兜底（用户装在非默认位置）。
  try {
    final r = await Process.run(Platform.isWindows ? 'where' : 'which', [
      Platform.isWindows ? 'soffice.com' : 'soffice'
    ]).timeout(const Duration(seconds: 5));
    if (r.exitCode == 0) {
      final first = '${r.stdout}'.trim().split('\n').first.trim();
      if (first.isNotEmpty && File(first).existsSync()) {
        return _sofficeCache = first;
      }
    }
  } catch (_) {}
  return null;
}

Future<bool> libreOfficeAvailable() async => await _findSoffice() != null;

String? _cacheDir() {
  final env = Platform.environment;
  String? base;
  if (Platform.isWindows) {
    base = env['LOCALAPPDATA'];
  } else if (Platform.isMacOS) {
    final home = env['HOME'];
    base = home == null ? null : '$home/Library/Caches';
  } else {
    base = env['XDG_CACHE_HOME'] ??
        (env['HOME'] == null ? null : '${env['HOME']}/.cache');
  }
  if (base == null || base.isEmpty) return null;
  final sep = Platform.pathSeparator;
  return '$base${sep}Mediary${sep}convert';
}

/// FNV-1a：缓存键只需稳定区分，不需要密码学强度。
String _keyOf(String path, int size, int mtimeMs) {
  var h = 0x811c9dc5;
  for (final c in '$path|$size|$mtimeMs'.codeUnits) {
    h ^= c;
    h = (h * 0x01000193) & 0xFFFFFFFF;
  }
  return h.toRadixString(16).padLeft(8, '0');
}

String? _cachedPdf(String path, int size, int mtimeMs) {
  final dir = _cacheDir();
  if (dir == null) return null;
  final out = '$dir${Platform.pathSeparator}${_keyOf(path, size, mtimeMs)}.pdf';
  final f = File(out);
  return (f.existsSync() && f.lengthSync() > 0) ? out : null;
}

// 转换串行：LibreOffice 单实例锁，并发起多个只会互相等或失败。
Future<void> _queue = Future.value();
int _queued = 0;

Future<OfficeConvertResult> convertOfficeToPdf(String path,
    {required int size,
    required int mtimeMs,
    void Function(String phase)? onPhase,
    OfficeConvertCancel? cancel}) async {
  // 缓存命中不排队：已转好的不该等前面任何转换。
  final hit = _cachedPdf(path, size, mtimeMs);
  if (hit != null) return OfficeConvertResult(pdfPath: hit);
  if (_queued > 0) onPhase?.call('排队等前一个转换完成');
  _queued++;
  final run = _queue.then((_) async {
    _queued--;
    if (cancel?.cancelled ?? false) {
      return const OfficeConvertResult(error: '已取消转换', cancelled: true);
    }
    // 排队期间可能已被同文件转换填好缓存。
    final hit2 = _cachedPdf(path, size, mtimeMs);
    if (hit2 != null) return OfficeConvertResult(pdfPath: hit2);
    return _convert(path, size, mtimeMs, onPhase: onPhase, cancel: cancel);
  });
  _queue = run.then((_) {}, onError: (_) {});
  return run;
}

/// 后台预转：影幕打开一份演示稿后预转列表里下一份，
/// 翻过去时缓存命中秒开。失败静默（真打开时再走正式链报错），
/// 已缓存直接返回不排队。
void prewarmOfficeConvert(String path,
    {required int size, required int mtimeMs}) {
  if (_cachedPdf(path, size, mtimeMs) != null) return;
  convertOfficeToPdf(path, size: size, mtimeMs: mtimeMs)
      .then((_) {}, onError: (_) {});
}

Future<OfficeConvertResult> _convert(String path, int size, int mtimeMs,
    {void Function(String phase)? onPhase, OfficeConvertCancel? cancel}) async {
  if (!File(path).existsSync()) {
    return const OfficeConvertResult(error: '文件不存在，无法转换');
  }
  onPhase?.call('检测 LibreOffice');
  final soffice = await _findSoffice();
  if (soffice == null) {
    return const OfficeConvertResult(
        error: '本机没有 LibreOffice，演示稿无法借它转换逐页查看', missingLibreOffice: true);
  }
  final dir = _cacheDir();
  if (dir == null) {
    return const OfficeConvertResult(error: '拿不到本机缓存目录');
  }
  final sep = Platform.pathSeparator;
  final out = '$dir$sep${_keyOf(path, size, mtimeMs)}.pdf';
  Directory? tmp;
  Process? proc;
  try {
    Directory(dir).createSync(recursive: true);
    tmp = Directory.systemTemp.createTempSync('mediary-convert-');
    onPhase?.call('借 LibreOffice 转换演示稿（大文件可能要几十秒）');
    // 独立 UserInstallation：不跟用户正在开的 LibreOffice 抢单实例锁。
    // profile 常驻缓存目录复用：每次新建 profile 要重走首启初始化，
    // 是「等太久」的大头；转换串行，复用无并发冲突。
    final profile = '$dir${sep}profile';
    Directory(profile).createSync(recursive: true);
    proc = await Process.start(soffice, [
      '--headless',
      '--invisible',
      '--nologo',
      '--norestore',
      '--nofirststartwizard',
      '-env:UserInstallation=file:///${profile.replaceAll('\\', '/')}',
      '--convert-to',
      'pdf',
      '--outdir',
      tmp.path,
      path,
    ]);
    final p = proc;
    cancel?._onCancel = () => p.kill();
    if (cancel?.cancelled ?? false) p.kill();
    final stderrBuf = StringBuffer();
    p.stderr.listen((d) => stderrBuf.write(String.fromCharCodes(d)));
    p.stdout.listen((_) {});
    final deadline = DateTime.now().add(const Duration(seconds: 90));
    var code =
        await p.exitCode.timeout(const Duration(seconds: 90), onTimeout: () {
      p.kill();
      return -1;
    });
    if (cancel?.cancelled ?? false) {
      return const OfficeConvertResult(error: '已取消转换', cancelled: true);
    }
    // 产物名 = 原文件名换 .pdf（LibreOffice 规则）。
    final base = path.split(RegExp(r'[/\\]')).last;
    final stem =
        base.contains('.') ? base.substring(0, base.lastIndexOf('.')) : base;
    final produced = File('${tmp.path}$sep$stem.pdf');
    // GUI 启动器（soffice.exe）会先返回、产物后到：轮询等文件出现
    // 且大小稳定，不把「还没写完」误判成失败。
    var lastSize = -1;
    // 进程已退出后只给 45 秒宽限等产物落盘：LibreOffice 失败时也
    // 可能回 0，旧版轮询到 90 秒截止就是「等半天不呈现」。
    final grace = DateTime.now().add(const Duration(seconds: 45));
    final pollUntil = grace.isBefore(deadline) ? grace : deadline;
    while (DateTime.now().isBefore(pollUntil)) {
      if (cancel?.cancelled ?? false) {
        return const OfficeConvertResult(error: '已取消转换', cancelled: true);
      }
      if (produced.existsSync()) {
        final len = produced.lengthSync();
        if (len > 0 && len == lastSize) break;
        lastSize = len;
      } else if (code != 0) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }
    if (!produced.existsSync() || produced.lengthSync() == 0) {
      return OfficeConvertResult(
          error: code == -1
              ? 'LibreOffice 转换超时（90 秒），文件可能过大或已损坏'
              : 'LibreOffice 转换失败：${stderrBuf.toString().trim().split('\n').first}');
    }
    try {
      produced.renameSync(out);
    } on FileSystemException {
      produced.copySync(out);
    }
    return OfficeConvertResult(pdfPath: out);
  } catch (e) {
    return OfficeConvertResult(error: 'LibreOffice 转换异常：$e');
  } finally {
    cancel?._onCancel = null;
    try {
      tmp?.deleteSync(recursive: true);
    } catch (_) {}
  }
}
