import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

/// 宕╂簝鏃ュ織鍥哄畾鐨勮惤鐐广€傞」鐩洰褰曢噷鏂逛究鐩存帴鐪嬶紱鐩綍涓嶅湪灏遍€€鍒颁复鏃剁洰褰曘€?File _logFile(String name) {
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

/// 崩溃日志固定的落点。项目目录里方便直接看；目录不在就退到临时目录。
File _logFile(String name) {
  final override = Platform.environment['MEDIARY_PROJECT_DIR'];
  if (override != null && override.isNotEmpty) {
    final dir = Directory(override);
    if (dir.existsSync()) {
      return File('${dir.path}${Platform.pathSeparator}$name');
    }
  }
  // 2027-01-02: project moved off the desktop; derive repo root from exe.
  final derived = _projectDirFromExe();
  if (derived != null) {
    return File('${derived.path}${Platform.pathSeparator}$name');
  }
  return File('${Directory.systemTemp.path}${Platform.pathSeparator}$name');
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
const int _maxBytes = 512 * 1024;

void _append(String file, String line) {
  try {
    final f = _logFile(file);
    if (f.existsSync() && f.lengthSync() > _maxBytes) {
      // 只保留最近的一段：超过 512 KB 就重开，别让日志自己长成问题。
      f.writeAsStringSync('', flush: true);
    }
    f.writeAsStringSync(
      '${DateTime.now().toIso8601String()}  $line\n',
      mode: FileMode.append,
      flush: true,
    );
  } catch (_) {
    // 取证失败绝不能影响界面。
  }
}

String? _lastCrashKey;
DateTime? _lastCrashAt;
int _suppressedCrashes = 0;

/// 记一条异常。[where] 只是给人看的来源标记（frame / async / zone）。
///
/// 同一异常 10 秒内只记第一条、其余计数（2026-12-29 教训）：
/// MouseTracker 毒化后每帧抛同一断言，几分钟就把 512KB 日志刷满
/// 触发截断，真正首个异常（Null check）反而被冲掉，无从追根源。
void crashLog(String where, Object error, [StackTrace? stack]) {
  final key = '$where|$error';
  final now = DateTime.now();
  if (key == _lastCrashKey &&
      _lastCrashAt != null &&
      now.difference(_lastCrashAt!) < const Duration(seconds: 10)) {
    _suppressedCrashes++;
    return;
  }
  if (_suppressedCrashes > 0) {
    _append('_crash.log', '[dedup] 上一条异常重复 $_suppressedCrashes 次已省略');
    _suppressedCrashes = 0;
  }
  _lastCrashKey = key;
  _lastCrashAt = now;
  final buf = StringBuffer('[$where] $error');
  if (stack != null) {
    final lines = stack.toString().trimRight().split('\n');
    // 栈只留前 12 帧：够定位，又不至于把日志写成小说。
    buf.write('\n${lines.take(12).join('\n')}');
  }
  _append('_crash.log', buf.toString());
}

/// 当前 RSS（字节）。任务调度器的内存压力档读它；拿不到时返回 -1。
int currentRssBytes() {
  try {
    return ProcessInfo.currentRss;
  } catch (_) {
    return -1;
  }
}

/// 当前进程的内存读数 + 图片缓存占用。
String memoryLine() {
  var rss = -1;
  try {
    rss = ProcessInfo.currentRss;
  } catch (_) {}
  var cacheBytes = -1;
  var cacheEntries = -1;
  try {
    final cache = PaintingBinding.instance.imageCache;
    cacheBytes = cache.currentSizeBytes;
    cacheEntries = cache.currentSize;
  } catch (_) {}
  final mb = (int v) => v < 0 ? '?' : (v / (1024 * 1024)).toStringAsFixed(1);
  return 'MEM rss=${mb(rss)}MB imgCache=${mb(cacheBytes)}MB/$cacheEntries';
}

/// 装好异常拦截 + 内存采样。启动时调一次。
void installCrashHandlers() {
  try {
    _append('_crash.log',
        'BOOT pid=$pid ${Platform.operatingSystem} ${Platform.resolvedExecutable}');
    _append('_crash.log', memoryLine());
  } catch (_) {}

  final prev = FlutterError.onError;
  FlutterError.onError = (FlutterErrorDetails details) {
    crashLog('frame', details.exception, details.stack);
    prev?.call(details);
  };

  // 未捕获的异步错误：记下来但别让进程就这么走掉——看图软件不该因为一张
  // 怪图解码失败就整个退出。
  PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
    crashLog('async', error, stack);
    return true;
  };
}

/// 每 20 秒写一行内存。硬件 OOM 时 Dart 层来不及说话，这行就是最后线索。
Timer? installMemoryWatch() {
  return Timer.periodic(const Duration(seconds: 20), (_) {
    _append('_crash.log', memoryLine());
  });
}
