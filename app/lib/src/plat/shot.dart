import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import 'trace.dart';

/// 文件命令通道：外部把一行文本写进 `_cmd.req`，应用自己执行。
///
/// 比注入鼠标/键盘事件可靠得多——PostMessage 的坐标会随 DPI 和侧栏布局漂移
/// （实测同一个 y 会落到相隔 60px 的两个图标上），而这里直接把意图交给
/// 应用：`page=collections` 就是"切到内容集合页"，不受桌面状态影响。
class DebugCmd {
  static void Function(String line)? on;
}

/// 离屏自截图。
///
/// 为什么不用系统层的取图：`PrintWindow(PW_RENDERFULLCONTENT)` 和从窗口 DC
/// 做 `BitBlt` 在 Impeller 的交换链上都会拿到**旧表面**——实测同一处封面在
/// 三次不同构建下量出来的像素完全相同（#0f1013 / #121214 / #171718），文本
/// 却是新的，等于拿到了半新半旧的合成结果，据此判断"封面有没有画出来"会得出
/// 完全错误的结论。而 `SetForegroundWindow` + 屏幕拷贝又会抢前台、动光标。
///
/// 这里改成从渲染树自己取：根节点包一层 [RepaintBoundary]，按请求把当前帧
/// `toImage` 成 PNG 落盘。它拿到的必然是刚画完的那一帧，且全程不碰桌面。
///
/// 触发方式（只在 `traceEnabled` 打开时生效，正式版零开销）：
///   * 在 exe 同目录或工作目录放一个 `_shot.req`，可选写一行输出文件名；
///   * 300ms 内被消费掉，输出 `_shot.png`（默认落在项目目录）。
class ShotServer extends StatefulWidget {
  const ShotServer({super.key, required this.child});

  final Widget child;

  @override
  State<ShotServer> createState() => _ShotServerState();
}

class _ShotServerState extends State<ShotServer> {
  final GlobalKey _key = GlobalKey();
  Timer? _timer;
  bool _busy = false;
  DateTime _busySince = DateTime.now();
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    if (traceEnabled) {
      _timer = Timer.periodic(const Duration(milliseconds: 300), (_) => _poll());
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  /// 消费 `_cmd.req`：一行一条命令，执行完整个文件删掉。
  void _runCmds() {
    final handler = DebugCmd.on;
    if (handler == null) return;
    final sep = Platform.pathSeparator;
    final exe = Platform.resolvedExecutable;
    final dir = exe.contains(sep) ? exe.substring(0, exe.lastIndexOf(sep)) : '.';
    for (final p in <String>['$dir${sep}_cmd.req', '_cmd.req']) {
      final f = File(p);
      try {
        if (!f.existsSync()) continue;
        final lines = f.readAsLinesSync();
        f.deleteSync();
        for (final line in lines) {
          final t = line.trim();
          if (t.isEmpty) continue;
          traceLog('CMD $t');
          try {
            handler(t);
          } catch (e) {
            traceLog('CMD fail: $e');
          }
        }
      } catch (_) {}
    }
  }

  /// 找请求文件：exe 同目录优先，其次工作目录。
  File? _request() {
    final sep = Platform.pathSeparator;
    final exe = Platform.resolvedExecutable;
    final dir = exe.contains(sep) ? exe.substring(0, exe.lastIndexOf(sep)) : '.';
    for (final p in <String>['$dir${sep}_shot.req', '_shot.req']) {
      try {
        final f = File(p);
        if (f.existsSync()) return f;
      } catch (_) {}
    }
    return null;
  }

  /// 输出目录跟 `_trace.log` 一样落在项目根：那边有目录就用那边。
  Directory _outDir() {
    final fixed = (Platform.environment['USERPROFILE'] ?? '') + r'\Desktop\Mediary';
    try {
      if (Directory(fixed).existsSync()) return Directory(fixed);
    } catch (_) {}
    return Directory.current;
  }

  Future<void> _poll() async {
    if (_busy) {
      // 卡住的 toImage 会把通道焊死：超过 6s 就强行解锁，下一次请求还能用。
      if (DateTime.now().difference(_busySince) < const Duration(seconds: 6)) return;
      traceLog('SHOT unstick after ${DateTime.now().difference(_busySince).inMilliseconds}ms');
      _busy = false;
    }
    _runCmds();
    final req = _request();
    if (req == null) return;
    _busy = true;
    _busySince = DateTime.now();
    traceLog('SHOT start');
    try {
      String name = '';
      try {
        name = req.readAsStringSync().trim();
      } catch (_) {}
      try {
        req.deleteSync();
      } catch (_) {}
      if (name.isEmpty) name = '_shot.png';
      final target = '${_outDir().path}${Platform.pathSeparator}$name';

      final ctx = _key.currentContext;
      final boundary = ctx?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) {
        traceLog('SHOT miss: boundary');
        return;
      }
      final ui.Image img = await boundary.toImage(pixelRatio: 1.0);
      final int w = img.width;
      final int h = img.height;
      final data = await img.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      if (data == null) {
        traceLog('SHOT miss: encode');
        return;
      }
      File(target).writeAsBytesSync(data.buffer.asUint8List(), flush: true);
      _seq++;
      traceLog('SHOT #$_seq $target ${w}x$h ${data.lengthInBytes}B');
    } catch (e) {
      traceLog('SHOT fail: $e');
    } finally {
      _busy = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    // 根节点必须常驻 RepaintBoundary：临时包一层会改变整棵树的合成方式，
    // 量出来的帧时间就不是用户看到的那个了。
    return RepaintBoundary(key: _key, child: widget.child);
  }
}