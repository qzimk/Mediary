// MED-IARY CONTRACT
// 职责：3D 模型预览舞台（v0.2.0 第一条功能）。
// 边界：构建层只装配与呈现；重活进调度器/isolate，监听与控制器随生命周期释放。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 3D 模型预览舞台（v0.2.0 第一条功能）。
///
/// 范围照 `docs/adr/0003-3d-preview-mvp.md`：静态网格 stl / obj / glb，拖动旋转、
/// 滚轮缩放、平移、复位；不做动画、材质编辑、场景树、剖切，也不开原生 GL 子窗口。
/// 渲染复用 `src/imps/mesh.dart` 的软件光栅：拖动期目标边长 320px，松手后
/// 800–1024px 出一张高质量帧。
///
/// 三件事值得单独说：
///
/// 1. **光栅在独立 isolate 里跑**。20 万面一帧是几十毫秒级的纯 CPU 活，
///    放在 UI 线程上会把拖动打成幻灯片。网格只传一次，之后每次只发相机参数
///    （5 个 double），帧用 `TransferableTypedData` 零拷贝拿回来。
/// 2. **请求合并**。拖动时指针事件的频率远高于出帧速度，同一时刻只允许一帧在
///    渲、只保留最新的一条待渲请求——用户看到的是「永远在渲当前姿态」，
///    而不是排一长队渲过期姿态。
/// 3. **占位是单色中性面**。按 R25 不放任何提示性文字；读失败时才直出原因
///    （属例外①：失败原因 + 可执行动作），并给一个真的「用系统程序打开」入口。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../design/tokens.dart';
import '../imps/local_service.dart';
import '../imps/mesh.dart';
import '../imps/mesh_texture.dart';
import '../models.dart';
import '../perf/tasks.dart';
import '../plat/files.dart';
import '../plat/trace.dart';
import '../theme.dart';
import 'common.dart';

/// 拖动期目标边长（ADR-0003：约 320px）。
const double kModelDragSide = 320;

/// 松手后目标边长上限（ADR-0003：800–1024px 一帧）。
const double kModelHiSide = 1024;

/// 松手后不低于这个边长；舞台本身比它小就不放大。
const double kModelHiFloor = 800;

/// 预览阶段只解这一档以内的文件（ADR-0003：沿用缩略图的 64MB 阈值）。
const int kModelMaxBytes = 64 * 1024 * 1024;

class ModelStage extends StatefulWidget {
  const ModelStage({
    super.key,
    required this.item,
    required this.onOpenExternal,
  });

  final MediaItem item;
  final VoidCallback onOpenExternal;

  /// 取证通道：`_cmd.req` 里写 `p3d=spin:12` 之类即可驱动，只在开 trace 时挂。
  /// 和 `PreviewOverlay.debugTab` 同一种做法，避免为了拍一张图去注入鼠标。
  static void Function(String arg)? debug;

  @override
  State<ModelStage> createState() => _ModelStageState();
}

class _FrameReq {
  const _FrameReq(this.seq, this.cam, this.w, this.h, this.hi);
  final int seq;
  final MeshCamera cam;
  final int w;
  final int h;
  final bool hi;
}

class _ModelStageState extends State<ModelStage> {
  Mesh? _mesh;
  String? _fail;
  bool _loading = true;
  MeshCamera _cam = const MeshCamera();
  ui.Image? _img;

  Size _stage = Size.zero;
  double _dpr = 1;

  Isolate? _worker;
  SendPort? _toWorker;
  ReceivePort? _rx;
  bool _ready = false;

  int _seq = 0;
  int _inflight = 0;
  int _paintedSeq = 0;
  _FrameReq? _queued;
  Timer? _hiTimer;

  int _shown = 0;
  double _lastRasterMs = 0;
  double _lastTotalMs = 0;

  @override
  void initState() {
    super.initState();
    ModelStage.debug = _debug;
    unawaited(_load());
  }

  @override
  void dispose() {
    if (ModelStage.debug == _debug) ModelStage.debug = null;
    _hiTimer?.cancel();
    _rx?.close();
    _worker?.kill(priority: Isolate.immediate);
    disposeImageAfterFrame(_img);
    super.dispose();
  }

  /* ---------------- 取字节 / 解析 ---------------- */

  Future<void> _load() async {
    final item = widget.item;
    final sw = Stopwatch()..start();
    try {
      if (item.size > kModelMaxBytes) {
        _failNow('文件 ${_mb(item.size)}，超过 64MB 的查看上限');
        return;
      }
      final bytes = await TaskScheduler.instance.focus(() => _bytesFor(item));
      final ext = item.ext.toLowerCase();

      // OBJ 的材质在同目录的 .mtl 里；读不到就当没有材质，不报错。
      String? mtlText;
      if (ext == 'obj') {
        final name = _mtlName(bytes);
        if (name != null) {
          final mtlBytes = await _sibling(item, name);
          if (mtlBytes != null) {
            mtlText = utf8.decode(mtlBytes, allowMalformed: true);
          }
        }
      }

      final mesh = readMesh(
        ext,
        bytes,
        maxTriangles: kMaxPreviewTriangles,
        mtlText: mtlText,
      );
      if (mesh == null || mesh.isEmpty) {
        _failNow('这个 ${ext.toUpperCase()} 没有读到可用的三角面');
        return;
      }
      // 贴图解码走 dart:ui，只能在这一侧做；解不出来只是退回纯色。
      final texCount = await attachMeshTextures(
        mesh,
        resolveRef: (ref) => _sibling(item, ref),
      );
      if (!mounted) return;
      _mesh = mesh;
      traceLog('P3D parse ext=$ext tris=${mesh.triangleCount} '
          'verts=${mesh.positions.length ~/ 3} mats=${mesh.materials.length} '
          'tex=$texCount mtl=${mtlText != null ? 1 : 0} '
          'ms=${sw.elapsedMilliseconds}');
      await _startWorker(mesh);
    } catch (e) {
      if (!mounted) return;
      _failNow('读取或解析失败：$e');
    }
  }

  void _failNow(String why) {
    traceLog('P3D fail $why');
    if (!mounted) return;
    setState(() {
      _loading = false;
      _fail = why;
    });
  }

  Future<Uint8List> _bytesFor(MediaItem item) async {
    if (item.demoBytes != null) return item.demoBytes!;
    if (item.file != null) return item.file!.readBytes();
    if (item.absPath != null) {
      final local = await localFileAt(item.absPath!);
      if (local != null) return local.readBytes();
      final bytes = await LocalService.readBytes(item.absPath!);
      if (bytes != null) return bytes;
      throw StateError(await localFileExists(item.absPath!)
          ? '文件读不到（权限或被占用）'
          : '文件已丢失或不可达');
    }
    throw StateError('没有可读的本地路径');
  }

  /// 同目录取外部资源（.mtl、map_Kd 贴图）。拿不到返回 null。
  Future<Uint8List?> _sibling(MediaItem item, String ref) async {
    final abs = item.absPath;
    if (abs == null) return null;
    return readSiblingBytes(abs, ref);
  }

  String _mb(int bytes) => '${(bytes / (1024 * 1024)).toStringAsFixed(1)}MB';

  /// OBJ 的 `mtllib` 行；只看前 64KB，足够的。
  String? _mtlName(Uint8List bytes) {
    final head = bytes.length > 65536 ? bytes.sublist(0, 65536) : bytes;
    final text = utf8.decode(head, allowMalformed: true);
    final m = RegExp(r'^\s*mtllib\s+(.+)$', multiLine: true).firstMatch(text);
    final name = m?.group(1)?.trim();
    return (name == null || name.isEmpty) ? null : name;
  }

  /* ---------------- 渲染工人 ---------------- */

  Future<void> _startWorker(Mesh mesh) async {
    _rx = ReceivePort();
    _rx!.listen(_onWorkerMsg);
    _worker = await Isolate.spawn(
      _meshWorker,
      _rx!.sendPort,
      debugName: 'mediary-mesh',
    );
  }

  void _onWorkerMsg(dynamic msg) {
    if (msg is SendPort) {
      _toWorker = msg;
      msg.send(<Object?>['init', _meshPayload(_mesh!)]);
      return;
    }
    if (msg is! List) return;
    if (msg[0] == 'ready') {
      _ready = true;
      _requestFrame(hi: true);
      return;
    }
    if (msg[0] != 'frame') return;
    final seq = msg[1] as int;
    final w = msg[2] as int;
    final h = msg[3] as int;
    final rgba = (msg[4] as TransferableTypedData).materialize().asUint8List();
    final rasterMs = (msg[5] as int) / 1000;
    final hi = (msg[6] as int) == 1;
    final totalMs = (msg[7] as int) / 1000;
    _inflight = 0;
    _lastRasterMs = rasterMs;
    _lastTotalMs = totalMs;
    traceLog('P3D frame seq=$seq hi=${hi ? 1 : 0} ${w}x$h '
        'raster=${rasterMs.toStringAsFixed(1)}ms total=${totalMs.toStringAsFixed(1)}ms');
    if (!mounted) return;
    // 过期帧也要画：20 万面一帧要 90ms，而拖动事件 16ms 就来一次——只画
    // 「最新那一帧」的结果是拖动期间几乎一帧都上不了屏。画的是稍旧一点的
    // 姿态，但比停着不动诚实得多；更新的请求已经在队列里了。
    if (seq > _paintedSeq) {
      _paintedSeq = seq;
      unawaited(_paint(rgba, w, h));
    }
    final q = _queued;
    _queued = null;
    if (q != null) _send(q);
  }

  Future<void> _paint(Uint8List rgba, int w, int h) async {
    final image = await _toImage(rgba, w, h);
    if (!mounted) {
      image.dispose();
      return;
    }
    final old = _img;
    setState(() {
      _img = image;
      _loading = false;
    });
    _shown++;
    disposeImageAfterFrame(old);
  }

  Future<ui.Image> _toImage(Uint8List rgba, int w, int h) {
    final c = Completer<ui.Image>();
    ui.decodeImageFromPixels(rgba, w, h, ui.PixelFormat.rgba8888, c.complete);
    return c.future;
  }

  void _requestFrame({required bool hi}) {
    if (!_ready || _stage.isEmpty) return;
    final req = _build(hi);
    if (_inflight != 0) {
      _queued = req;
      return;
    }
    _send(req);
  }

  _FrameReq _build(bool hi) {
    final (w, h) = _targetSize(_stage, _dpr, hi);
    return _FrameReq(++_seq, _cam, w, h, hi);
  }

  void _send(_FrameReq req) {
    final port = _toWorker;
    if (port == null) return;
    _inflight = req.seq;
    port.send(<Object?>[
      'render',
      req.seq,
      req.w,
      req.h,
      req.cam.yaw,
      req.cam.pitch,
      req.cam.zoom,
      req.cam.panX,
      req.cam.panY,
      req.hi ? 1 : 0,
      DateTime.now().microsecondsSinceEpoch,
    ]);
  }

  /// 目标画布尺寸：舞台逻辑尺寸 × dpr，再按边长上限等比缩。
  (int, int) _targetSize(Size stage, double dpr, bool hi) {
    final longSide = math.max(stage.width, stage.height) * dpr;
    if (longSide <= 0) return (2, 2);
    final want = hi
        ? math.min(kModelHiSide, math.max(kModelHiFloor, longSide))
        : math.min(kModelDragSide, longSide);
    final scale = (want / longSide).clamp(0.0, 1.0);
    return (
      math.max(2, (stage.width * dpr * scale).round()),
      math.max(2, (stage.height * dpr * scale).round()),
    );
  }

  /* ---------------- 交互 ---------------- */

  int _dragMode = 0; // 0 = 没有拖动，1 = 旋转，2 = 平移
  Offset _lastPos = Offset.zero;

  void _onDown(PointerDownEvent e) {
    final shift = HardwareKeyboard.instance.isShiftPressed;
    final pan = (e.buttons & kMiddleMouseButton) != 0 ||
        (e.buttons & kSecondaryMouseButton) != 0 ||
        shift;
    final rotate = (e.buttons & kPrimaryMouseButton) != 0 ||
        e.kind == PointerDeviceKind.touch;
    if (pan) {
      _dragMode = 2;
    } else if (rotate) {
      _dragMode = 1;
    } else {
      return;
    }
    _lastPos = e.localPosition;
    _hiTimer?.cancel();
  }

  void _onMove(PointerMoveEvent e) {
    if (_dragMode == 0 || !_ready) return;
    final d = e.localPosition - _lastPos;
    _lastPos = e.localPosition;
    // 0.011 弧度/像素：拖满一屏（约 1000px）转 11 弧度，手感约等于「拖 1/4 屏
    // 转 90°」，既不飘也不呆。
    _cam = _dragMode == 1
        ? _cam.copyWith(
            yaw: _cam.yaw + d.dx * 0.011,
            pitch: (_cam.pitch + d.dy * 0.011).clamp(-1.5, 1.5),
          )
        : _cam.copyWith(
            panX: _cam.panX + d.dx * _dpr,
            panY: _cam.panY + d.dy * _dpr,
          );
    _requestFrame(hi: false);
  }

  void _onUp(PointerEvent e) {
    if (_dragMode == 0) return;
    _dragMode = 0;
    _scheduleHi();
  }

  void _onWheel(PointerSignalEvent e) {
    if (e is! PointerScrollEvent || !_ready) return;
    final k = math.exp(-e.scrollDelta.dy * 0.0018);
    _cam = _cam.copyWith(zoom: (_cam.zoom * k).clamp(0.12, 16.0));
    _requestFrame(hi: false);
    _scheduleHi();
  }

  /// 停手 60ms 后补一张高质量帧：连续滚轮/拖动期间一直只出低清帧。
  void _scheduleHi() {
    _hiTimer?.cancel();
    _hiTimer = Timer(const Duration(milliseconds: 60), () {
      if (mounted) _requestFrame(hi: true);
    });
  }

  void _reset() {
    _cam = const MeshCamera();
    _requestFrame(hi: true);
  }

  /* ---------------- 取证通道 ---------------- */

  void _debug(String arg) {
    final cut = arg.indexOf(':');
    final cmd = cut < 0 ? arg : arg.substring(0, cut);
    final val = cut < 0 ? '' : arg.substring(cut + 1);
    switch (cmd) {
      case 'spin':
        unawaited(_debugSpin(int.tryParse(val) ?? 12));
      case 'hi':
        _requestFrame(hi: true);
      case 'zoom':
        final z = double.tryParse(val);
        if (z != null) {
          _cam = _cam.copyWith(zoom: z);
          _requestFrame(hi: true);
        }
      case 'reset':
        _reset();
      case 'info':
        final m = _mesh;
        traceLog(
            'P3D info ready=${_ready ? 1 : 0} tris=${m?.triangleCount ?? 0} '
            'mats=${m?.materials.length ?? 0} '
            'tex=${m?.materials.where((x) => x.texture != null).length ?? 0} '
            'shown=$_shown size=${_stage.width.round()}x${_stage.height.round()} '
            'raster=${_lastRasterMs.toStringAsFixed(1)}ms '
            'total=${_lastTotalMs.toStringAsFixed(1)}ms');
      default:
        traceLog('P3D debug unknown "$arg"');
    }
  }

  /// 合成一次拖动：每 16ms 一步（模拟 60Hz 指针事件），末了补高质量帧。
  ///
  /// 斜着拖（yaw + pitch）而不是只转 yaw：绕 Y 轴转对球、环面这类回转体是
  /// 视觉恒等的，只转 yaw 的截图证明不了「拖动生效」。
  Future<void> _debugSpin(int steps) async {
    if (!_ready) {
      traceLog('P3D spin: 未就绪');
      return;
    }
    final sw = Stopwatch()..start();
    final before = _shown;
    for (var i = 0; i < steps; i++) {
      _cam = _cam.copyWith(
        yaw: _cam.yaw + 0.03,
        pitch: (_cam.pitch + 0.012).clamp(-1.5, 1.5),
      );
      _requestFrame(hi: false);
      await Future<void>.delayed(const Duration(milliseconds: 16));
    }
    final wall = sw.elapsedMilliseconds;
    // 等最后一帧落地再记账，否则「渲完没画上去」会被算成没出帧。
    await Future<void>.delayed(const Duration(milliseconds: 400));
    final frames = _shown - before;
    traceLog('P3D spin steps=$steps wall=${wall}ms frames=$frames '
        'fps=${(frames * 1000 / math.max(1, wall)).toStringAsFixed(1)} '
        'raster=${_lastRasterMs.toStringAsFixed(1)}ms');
    _requestFrame(hi: true);
  }

  /* ---------------- UI ---------------- */

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return LayoutBuilder(builder: (context, box) {
      final size = Size(box.maxWidth, box.maxHeight);
      // 舞台尺寸决定出帧分辨率，所以尺寸也在这里收：窗口拉伸、右栏开合之后
      // 补一张对应分辨率的高质量帧。
      if (size != _stage || dpr != _dpr) {
        _stage = size;
        _dpr = dpr;
        if (_ready) _scheduleHi();
      }
      final media = _img;
      if (media != null) return _interactive(media);
      if (_loading) {
        // 单色中性面，不做动画、不放提示文字（R16 / R25）。
        return ColoredBox(color: Pal.bg1);
      }
      return _failView();
    });
  }

  Widget _interactive(ui.Image media) {
    return Listener(
      onPointerDown: _onDown,
      onPointerMove: _onMove,
      onPointerUp: _onUp,
      onPointerCancel: _onUp,
      onPointerSignal: _onWheel,
      child: GestureDetector(
        onDoubleTap: _reset,
        child: SizedBox.expand(
          child: RawImage(image: media, fit: BoxFit.contain),
        ),
      ),
    );
  }

  Widget _failView() {
    return ColoredBox(
      color: Pal.bg1,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Insets.x4l),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(widget.item.kind.icon, size: 46, color: Pal.text4),
              const SizedBox(height: Insets.lg),
              Text('${widget.item.kind.label} 读不出来', style: Tx.h2),
              const SizedBox(height: Insets.sm),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 460),
                child: Text(
                  _fail ?? '没有可用的网格数据',
                  textAlign: TextAlign.center,
                  style: Tx.body2,
                ),
              ),
              const SizedBox(height: Insets.lg),
              TextButton(
                onPressed: widget.onOpenExternal,
                style: TextButton.styleFrom(foregroundColor: Pal.text),
                child: const Text('用系统程序打开'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/* ---------------- 工人 isolate ---------------- */

void _meshWorker(SendPort toMain) {
  final rx = ReceivePort();
  Mesh? mesh;
  toMain.send(rx.sendPort);
  rx.listen((dynamic msg) {
    if (msg is! List) return;
    if (msg[0] == 'init') {
      mesh = _meshFromPayload(msg[1] as List);
      toMain.send(<Object?>['ready']);
      return;
    }
    if (msg[0] != 'render') return;
    final m = mesh;
    if (m == null) return;
    final seq = msg[1] as int;
    final w = msg[2] as int;
    final h = msg[3] as int;
    final cam = MeshCamera(
      yaw: msg[4] as double,
      pitch: msg[5] as double,
      zoom: msg[6] as double,
      panX: msg[7] as double,
      panY: msg[8] as double,
    );
    final hi = msg[9] as int;
    final asked = msg[10] as int;
    final sw = Stopwatch()..start();
    final rgba = renderMeshRgba(m, w, h, camera: cam);
    final raster = sw.elapsedMicroseconds;
    final total = DateTime.now().microsecondsSinceEpoch - asked;
    toMain.send(<Object?>[
      'frame',
      seq,
      w,
      h,
      TransferableTypedData.fromList(<Uint8List>[rgba]),
      raster,
      hi,
      total,
    ]);
  });
}

List<Object?> _meshPayload(Mesh m) {
  final mats = <Object?>[];
  for (final mat in m.materials) {
    final t = mat.texture;
    mats.add(<Object?>[
      mat.r,
      mat.g,
      mat.b,
      mat.metallic,
      mat.roughness,
      t?.width ?? 0,
      t?.height ?? 0,
      t == null ? null : TransferableTypedData.fromList(<Uint8List>[t.rgba]),
    ]);
  }
  return <Object?>[m.positions, m.indices, m.triMaterial, m.uvs, mats];
}

Mesh _meshFromPayload(List p) {
  final mats = <MeshMaterial>[];
  for (final raw in (p[4] as List)) {
    final l = raw as List;
    MeshTexture? tex;
    final td = l[7];
    if (td is TransferableTypedData) {
      tex = MeshTexture(
        l[5] as int,
        l[6] as int,
        td.materialize().asUint8List(),
      );
    }
    mats.add(MeshMaterial(
      r: l[0] as double,
      g: l[1] as double,
      b: l[2] as double,
      metallic: l[3] as double,
      roughness: l[4] as double,
      texture: tex,
    ));
  }
  return Mesh(
    p[0] as Float32List,
    p[1] as Uint32List,
    materials: mats,
    triMaterial: p[2] as Uint16List?,
    uvs: p[3] as Float32List?,
  );
}
