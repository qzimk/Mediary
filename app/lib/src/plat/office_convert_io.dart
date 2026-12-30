/// LibreOffice 无头转换实现（桌面）。
library;

import 'dart:async';
import 'dart:io';

class OfficeConvertResult {
  const OfficeConvertResult({this.pdfPath, this.error});
  final String? pdfPath;
  final String? error;
}

String? _sofficeCache;
bool _sofficeProbed = false;

Future<String?> _findSoffice() async {
  if (_sofficeProbed) return _sofficeCache;
  _sofficeProbed = true;
  final candidates = <String>[
    if (Platform.isWindows) ...[
      r'C:\Program Files\LibreOffice\program\soffice.exe',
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
    final r = await Process.run(
        Platform.isWindows ? 'where' : 'which',
        [Platform.isWindows ? 'soffice.exe' : 'soffice'])
        .timeout(const Duration(seconds: 5));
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

// 转换串行：LibreOffice 单实例锁，并发起多个只会互相等或失败。
Future<void> _queue = Future.value();

Future<OfficeConvertResult> convertOfficeToPdf(String path,
    {required int size, required int mtimeMs}) {
  final run = _queue.then((_) => _convert(path, size, mtimeMs));
  _queue = run.then((_) {}, onError: (_) {});
  return run;
}

Future<OfficeConvertResult> _convert(
    String path, int size, int mtimeMs) async {
  final soffice = await _findSoffice();
  if (soffice == null) {
    return const OfficeConvertResult(
        error: '本机没有 LibreOffice，旧格式演示稿无法在影幕里逐页查看');
  }
  final dir = _cacheDir();
  if (dir == null) {
    return const OfficeConvertResult(error: '拿不到本机缓存目录');
  }
  final sep = Platform.pathSeparator;
  final out = '$dir$sep${_keyOf(path, size, mtimeMs)}.pdf';
  if (File(out).existsSync() && File(out).lengthSync() > 0) {
    return OfficeConvertResult(pdfPath: out);
  }
  Directory? tmp;
  try {
    Directory(dir).createSync(recursive: true);
    tmp = Directory.systemTemp.createTempSync('mediary-convert-');
    // 独立 UserInstallation：不跟用户正在开的 LibreOffice 抢单实例锁。
    final profile = '${tmp.path}${sep}profile';
    final proc = await Process.start(soffice, [
      '--headless',
      '--norestore',
      '-env:UserInstallation=file:///${profile.replaceAll('\\', '/')}',
      '--convert-to',
      'pdf',
      '--outdir',
      tmp.path,
      path,
    ]);
    final stderrBuf = StringBuffer();
    proc.stderr.listen((d) => stderrBuf.write(String.fromCharCodes(d)));
    proc.stdout.listen((_) {});
    final code = await proc.exitCode.timeout(
        const Duration(seconds: 120), onTimeout: () {
      proc.kill();
      return -1;
    });
    // 产物名 = 原文件名换 .pdf（LibreOffice 规则）。
    final base = path.split(RegExp(r'[/\\]')).last;
    final stem = base.contains('.')
        ? base.substring(0, base.lastIndexOf('.'))
        : base;
    final produced = File('${tmp.path}$sep$stem.pdf');
    if (code != 0 || !produced.existsSync()) {
      return OfficeConvertResult(
          error: code == -1
              ? 'LibreOffice 转换超时（120 秒）'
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
    try {
      tmp?.deleteSync(recursive: true);
    } catch (_) {}
  }
}
