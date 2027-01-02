// MED-IARY CONTRACT
// 鑱岃矗锛氱淮鎶?shot.dart 宸插０鏄庣殑鍏紑鎺ュ彛鍙婂叾鐜版湁鍗曚竴鑱岃矗銆?// 杈圭晫锛氬钩鍙板樊寮傜暀鍦ㄩ€傞厤灞傦紱澶辫触椤诲彲闄嶇骇锛屼笉鍚戜笂娉勬紡鍘熺敓璧勬簮鐢熷懡鍛ㄦ湡銆?// 绾㈢嚎锛氫笉寰楅潤榛樺悶鎺夎嚧鍛介敊璇紱涓嶅緱娉勬紡鏂囦欢鍙ユ焺銆佽繘绋嬨€丆odec/Image 鎴栧師鐢熻祫婧愩€?// 鍥炲綊锛歠lutter analyze --no-pub锛沠lutter test --no-pub锛涙敼鍔ㄨ涓哄繀椤昏ˉ鎴栨洿鏂板搴旂敤渚嬨€?// END CONTRACT

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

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
      _timer =
          Timer.periodic(const Duration(milliseconds: 300), (_) => _poll());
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
    final dir =
        exe.contains(sep) ? exe.substring(0, exe.lastIndexOf(sep)) : '.';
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
            final sw = Stopwatch()..start();
            handler(t);
            // 命令在收下的那一拍是同步执行的：切页 / 切视图这类命令如果在这里
            // 就花掉几百毫秒，后面无论怎么优化建树都白搭。慢命令逐条记下来。
            if (sw.elapsedMilliseconds >= 30) {
              traceLog('CMDSYNC $t ms=${sw.elapsedMilliseconds}');
            }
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
    final dir =
        exe.contains(sep) ? exe.substring(0, exe.lastIndexOf(sep)) : '.';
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
    final override = Platform.environment['MEDIARY_PROJECT_DIR'];
    if (override != null && override.isNotEmpty) {
      final dir = Directory(override);
      if (dir.existsSync()) return dir;
    }
    final derived = _projectDirFromExe();
    if (derived != null) return derived;
    return Directory.current;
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

  Future<void> _poll() async {
    if (_busy) {
      // 卡住的 toImage 会把通道焊死：超过 6s 就强行解锁，下一次请求还能用。
      if (DateTime.now().difference(_busySince) < const Duration(seconds: 6))
        return;
      traceLog(
          'SHOT unstick after ${DateTime.now().difference(_busySince).inMilliseconds}ms');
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
      // 先强制跑一帧再取图。
      //
      // 窗口被最小化 / 被别的窗口盖住 / 在另一个虚拟桌面时，Windows 这边
      // 拿不到 vsync，出帧泵会停：`toImage` 仍然能返回一张图，但那是**最后
      // 画过的那一帧**（实测最小化后换页再截，两次的 PNG 字节数完全相同）。
      // `scheduleWarmUpFrame` 不走 vsync，直接让框架走完 build/layout/paint，
      // 层树因此是新的；随后 `toImage` 自己栅格化这一层，拿到的就是
      // 「命令生效之后」的新帧。
      final binding = WidgetsBinding.instance;
      try {
        binding.ensureVisualUpdate();
        binding.scheduleWarmUpFrame();
        await binding.endOfFrame;
      } catch (e) {
        traceLog('SHOT warmup fail: $e');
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
