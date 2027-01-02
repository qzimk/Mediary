// MED-IARY CONTRACT
// 鑱岃矗锛氱淮鎶?trace_io.dart 宸插０鏄庣殑鍏紑鎺ュ彛鍙婂叾鐜版湁鍗曚竴鑱岃矗銆?// 杈圭晫锛氬钩鍙板樊寮傜暀鍦ㄩ€傞厤灞傦紱澶辫触椤诲彲闄嶇骇锛屼笉鍚戜笂娉勬紡鍘熺敓璧勬簮鐢熷懡鍛ㄦ湡銆?// 绾㈢嚎锛氫笉寰楅潤榛樺悶鎺夎嚧鍛介敊璇紱涓嶅緱娉勬紡鏂囦欢鍙ユ焺銆佽繘绋嬨€丆odec/Image 鎴栧師鐢熻祫婧愩€?// 鍥炲綊锛歠lutter analyze --no-pub锛沠lutter test --no-pub锛涙敼鍔ㄨ涓哄繀椤昏ˉ鎴栨洿鏂板搴旂敤渚嬨€?// END CONTRACT

import 'dart:async';
import 'dart:io';

/// 鍙栬瘉鎬诲紑鍏炽€?///
import 'dart:async';
import 'dart:io';

/// 取证总开关。
///
/// 正式版默认关闭：`traceLog` 是同步写盘 + flush，指针每动一下都要落一次盘，
/// 开着它本身就是卡顿源。要复现性能问题时设环境变量 `MEDIARY_TRACE=1`
/// 再启动，就能拿回同一套日志，不用改代码重编。
///
/// 也可以用「标记文件」开关：在 mediary.exe 同目录放一个 `_trace.on`，
/// 效果和环境变量一致。之所以要这条，是因为从外部（自动化）启动 exe 时
/// 改不了它的环境变量——而性能测量恰恰必须从「用户怎么点就怎么点」的
/// 真实入口启动，才量得到真实数字。
bool traceEnabled = _envOn() || _markerOn();

/// 开发期内存探针：当前进程 RSS（MB）。trace 关闭时返回 0，调用方据此跳过日志，
/// 正式版不会多读一次系统计数器。
double rssMB() => traceEnabled ? ProcessInfo.currentRss / (1 << 20) : 0.0;

bool _envOn() => Platform.environment['MEDIARY_TRACE'] == '1';

/// 缩略图管线总闸（**只给崩溃定位用**，默认关）。
///
/// 崩溃取证文档（`_crash_forensics/dump-analysis-nv-family.md`）里记过一条：
/// 关掉缩略图生成时 22/22 轮不崩。要在当前代码上复验这个结论，就需要一个
/// 外部开关把缩略图整条链停掉。`MEDIARY_NOTHUMB=1` 时 `ThumbEngine` 直接返回
/// 占位图，不解码、不上传。正式版不设这个变量，行为不变。
bool noThumbDebug = Platform.environment['MEDIARY_NOTHUMB'] == '1';

bool _markerOn() {
  // 找两个位置：exe 同目录（从资源管理器/自动化启动时的真实位置）和当前
  // 工作目录（从 IDE / 命令行带工作目录启动）。哪个有就用哪个。
  final exe = Platform.resolvedExecutable;
  final sep = Platform.pathSeparator;
  final dir = exe.contains(sep) ? exe.substring(0, exe.lastIndexOf(sep)) : '.';
  for (final p in <String>['$dir${sep}_trace.on', '_trace.on']) {
    try {
      if (File(p).existsSync()) return true;
    } catch (_) {}
  }
  return false;
}

/// 桌面端：把取证写进项目目录的 _trace.log。
///
/// **必须聚批写**：早先每行一次 `writeAsStringSync(flush: true)`，滚动时缩略图
/// 一秒几十行，等于每行一次「打开文件 + 写入 + 刷盘」，UI isolate 被这些同步
/// 系统调用打断几十上百毫秒——量出来的 `SLOWFRAME wait=100ms` 全是仪器自己的
/// 开销，把真问题埋掉了。现在只在内存里排队，120ms 一次批量追加。
String? _cachedPath;

String get _tracePath {
  final cached = _cachedPath;
  if (cached != null) return cached;
  // worktree/自动化：允许用环境变量指定取证落点，别把 A 树的日志写到 B 树。
  final override = Platform.environment['MEDIARY_PROJECT_DIR'];
  if (override != null && override.isNotEmpty) {
    _cachedPath = '$override${Platform.pathSeparator}_trace.log';
    return _cachedPath!;
  }
  // 2027-01-02: project moved off the desktop; derive repo root from exe.
  var p =
      '${Directory.systemTemp.path}${Platform.pathSeparator}mediary_trace.log';
  final derived = _projectDirFromExe();
  if (derived != null) {
    p = '${derived.path}${Platform.pathSeparator}_trace.log';
  }
  _cachedPath = p;
  return p;
}

// 2027-01-02: project moved off the desktop; the old Desktop guess broke
// screenshot/trace landing (gate C8 could not find its shots). Derive the
// repo root from the exe location instead: walk up until a directory
// containing app/ + service/ + docs/ is found.
Directory? _projectDirFromExe() {
  var dir = File(Platform.resolvedExecutable).parent;
  for (var i = 0; i < 8; i++) {
    final sep = Platform.pathSeparator;
    if (Directory('${dir.path}${sep}app').existsSync() &&
        Directory('${dir.path}${sep}service').existsSync() &&
        Directory('${dir.path}${sep}docs').existsSync()) {
      return dir;
    }
    final parent = dir.parent;
    if (parent.path == dir.path) break;
    dir = parent;
  }
  return null;
}
RandomAccessFile? _raf;
final List<String> _pending = <String>[];
Timer? _flushTimer;
int _dropped = 0;

void traceLog(String line) {
  if (!traceEnabled) return;
  _pending.add('${DateTime.now().toIso8601String()}  $line\n');
  // 疯狂刷屏时截断最老的，宁可少几行也不能把内存吃干净。
  if (_pending.length > 40000) {
    _pending.removeRange(0, 20000);
    _dropped += 20000;
  }
  _flushTimer ??= Timer(const Duration(milliseconds: 120), _flushTrace);
}

void _flushTrace() {
  _flushTimer = null;
  if (_pending.isEmpty) return;
  final batch = StringBuffer();
  if (_dropped > 0) {
    batch.write('… 丢弃 $_dropped 行（写盘跟不上）\n');
    _dropped = 0;
  }
  for (final l in _pending) {
    batch.write(l);
  }
  _pending.clear();
  try {
    _raf ??= File(_tracePath).openSync(mode: FileMode.append);
    _raf!.writeStringSync(batch.toString());
  } catch (_) {
    try {
      _raf?.closeSync();
    } catch (_) {}
    _raf = null;
  }
}

/// 启动时清一次，保证每次运行日志只反映本次。
void traceReset() {
  if (!traceEnabled) return;
  try {
    _raf?.closeSync();
  } catch (_) {}
  _raf = null;
  _pending.clear();
  try {
    final f = File(_tracePath);
    if (f.existsSync()) f.deleteSync();
  } catch (_) {}
}
