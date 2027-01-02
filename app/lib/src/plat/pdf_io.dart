// MED-IARY CONTRACT
// 职责：桌面 PDF 渲染：pdfium.dll + FFI，整条渲染链在常驻 worker isolate 上。
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 桌面 PDF 渲染：`pdfium.dll` + FFI，整条渲染链在常驻 worker isolate 上。
///
/// 为什么不用系统/浏览器：用户的机器上可能连一个浏览器都没有，也不能假设
/// 装了 Acrobat。pdfium 是 Chromium 自己的 PDF 引擎，纯本地静态渲染，
/// 不开窗口、不走 WebView、不联网；dll 随应用分发（约 7.9MB，放在 exe 同级）。
///
/// 为什么必须离开 UI 线程：`FPDF_RenderPageBitmap` 是同步阻塞的，一页 A4 在
/// 1400px 宽下 60–200ms，复杂矢量页更久。放主 isolate 上就是 F4 那种
/// 「帧等待 1 秒」。这里起一个常驻 worker：文档只解析一次，页面按需渲染，
/// 主 isolate 只负责把 RGBA 交给 `decodeImageFromPixels`。
library;

import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'pdf_types.dart';
import 'trace.dart';

/* ------------------------------------------------------------------ */
/* 可用性：dll 在不在                                                */
/* ------------------------------------------------------------------ */

String? _dllPathCache;
bool _dllProbed = false;

/// pdfium 是否可用。只看「exe 旁边有没有 pdfium.dll」，不猜系统路径——
/// 找不到就是找不到，上层据此给降级卡，而不是转圈或崩。
bool get pdfAvailable {
  if (_dllProbed) return _dllPathCache != null;
  _dllProbed = true;
  try {
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final p = '$exeDir${Platform.pathSeparator}pdfium.dll';
    if (File(p).existsSync()) {
      _dllPathCache = p;
      return true;
    }
  } catch (_) {}
  traceLog('PDFLIB dll missing near ${Platform.resolvedExecutable}');
  return false;
}

/* ------------------------------------------------------------------ */
/* FFI 绑定：只绑用到的那十几个入口                                   */
/* ------------------------------------------------------------------ */

const int _bitmapBgra = 4;
const int _flagAnnot = 0x01;
const int _flagReverseByteOrder = 0x10;

/// pdfium 渲染面积上限：再大就只是把内存喂给纹理上传，画面上看不出来。
const int _maxAreaPx = 12000000;
const int _maxEdgePx = 8192;

typedef _LoadMemC = ffi.Pointer<ffi.Void> Function(
    ffi.Pointer<ffi.Uint8>, ffi.Int32, ffi.Pointer<ffi.Char>);
typedef _LoadMemD = ffi.Pointer<ffi.Void> Function(
    ffi.Pointer<ffi.Uint8>, int, ffi.Pointer<ffi.Char>);
typedef _LoadPathC = ffi.Pointer<ffi.Void> Function(
    ffi.Pointer<ffi.Char>, ffi.Pointer<ffi.Char>);
typedef _LoadPathD = ffi.Pointer<ffi.Void> Function(
    ffi.Pointer<ffi.Char>, ffi.Pointer<ffi.Char>);
typedef _DocHandleC = ffi.Void Function(ffi.Pointer<ffi.Void>);
typedef _DocHandleD = void Function(ffi.Pointer<ffi.Void>);
typedef _DocIntC = ffi.Int32 Function(ffi.Pointer<ffi.Void>);
typedef _DocIntD = int Function(ffi.Pointer<ffi.Void>);
typedef _LoadPageC = ffi.Pointer<ffi.Void> Function(ffi.Pointer<ffi.Void>, ffi.Int32);
typedef _LoadPageD = ffi.Pointer<ffi.Void> Function(ffi.Pointer<ffi.Void>, int);
typedef _PageFloatC = ffi.Float Function(ffi.Pointer<ffi.Void>);
typedef _PageFloatD = double Function(ffi.Pointer<ffi.Void>);
typedef _PageSizeC = ffi.Int32 Function(
    ffi.Pointer<ffi.Void>, ffi.Int32, ffi.Pointer<ffi.Float>);
typedef _PageSizeD = int Function(
    ffi.Pointer<ffi.Void>, int, ffi.Pointer<ffi.Float>);
typedef _BitmapCreateC = ffi.Pointer<ffi.Void> Function(
    ffi.Int32, ffi.Int32, ffi.Int32, ffi.Pointer<ffi.Uint8>, ffi.Int32);
typedef _BitmapCreateD = ffi.Pointer<ffi.Void> Function(
    int, int, int, ffi.Pointer<ffi.Uint8>, int);
typedef _BitmapDestroyC = ffi.Void Function(ffi.Pointer<ffi.Void>);
typedef _BitmapDestroyD = void Function(ffi.Pointer<ffi.Void>);
typedef _RenderC = ffi.Void Function(ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Void>,
    ffi.Int32, ffi.Int32, ffi.Int32, ffi.Int32, ffi.Int32, ffi.Int32);
typedef _RenderD = void Function(ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Void>,
    int, int, int, int, int, int);

class _Pdfium {
  _Pdfium(ffi.DynamicLibrary lib)
      : init = lib.lookupFunction<ffi.Void Function(), void Function()>('FPDF_InitLibrary'),
        loadMem = lib.lookupFunction<_LoadMemC, _LoadMemD>('FPDF_LoadMemDocument'),
        loadPath = lib.lookupFunction<_LoadPathC, _LoadPathD>('FPDF_LoadDocument'),
        lastError =
            lib.lookupFunction<ffi.Uint32 Function(), int Function()>('FPDF_GetLastError'),
        closeDoc = lib.lookupFunction<_DocHandleC, _DocHandleD>('FPDF_CloseDocument'),
        pageCount = lib.lookupFunction<_DocIntC, _DocIntD>('FPDF_GetPageCount'),
        pageSize = lib.lookupFunction<_PageSizeC, _PageSizeD>('FPDF_GetPageSizeByIndexF'),
        loadPage = lib.lookupFunction<_LoadPageC, _LoadPageD>('FPDF_LoadPage'),
        closePage = lib.lookupFunction<_DocHandleC, _DocHandleD>('FPDF_ClosePage'),
        pageWidth = lib.lookupFunction<_PageFloatC, _PageFloatD>('FPDF_GetPageWidthF'),
        pageHeight = lib.lookupFunction<_PageFloatC, _PageFloatD>('FPDF_GetPageHeightF'),
        bitmapCreate = lib.lookupFunction<_BitmapCreateC, _BitmapCreateD>('FPDFBitmap_CreateEx'),
        bitmapDestroy =
            lib.lookupFunction<_BitmapDestroyC, _BitmapDestroyD>('FPDFBitmap_Destroy'),
        renderPage =
            lib.lookupFunction<_RenderC, _RenderD>('FPDF_RenderPageBitmap');

  final void Function() init;
  final _LoadMemD loadMem;
  final _LoadPathD loadPath;
  final int Function() lastError;
  final _DocHandleD closeDoc;
  final _DocIntD pageCount;
  final _PageSizeD pageSize;
  final _LoadPageD loadPage;
  final _DocHandleD closePage;
  final _PageFloatD pageWidth;
  final _PageFloatD pageHeight;
  final _BitmapCreateD bitmapCreate;
  final _BitmapDestroyD bitmapDestroy;
  final _RenderD renderPage;
}

/// 上一次打开失败的原因码（`FPDF_GetLastError` 口径）。上层用它决定
/// 降级卡上写什么，而不是一律「打不开」。
int _lastErr = 0;
int get pdfLastError => _lastErr;

_Pdfium? _openLibrary() {
  if (!pdfAvailable) return null;
  try {
    final lib = ffi.DynamicLibrary.open(_dllPathCache!);
    return _Pdfium(lib);
  } catch (e) {
    traceLog('PDFLIB open failed $e');
    return null;
  }
}

/// `FPDF_GetLastError` 的取值翻译成人话——降级卡上要写真实原因。
String describePdfError(int code) {
  switch (code) {
    case 0:
      return '没有错误';
    case 2:
      return '文件读不到';
    case 3:
      return '文件头不是 PDF';
    case 4:
      return '这份 PDF 有打开密码';
    case 5:
      return '被安全策略拦住';
    case 6:
      return '页数异常';
    default:
      return '解析失败（错误码 $code）';
  }
}

/* ------------------------------------------------------------------ */
/* worker isolate                                                     */
/* ------------------------------------------------------------------ */

/// 常驻渲染线程。收到的每个请求都带 `id`，回包原样带回，主侧按 id 配对。
void _pdfWorker(List<Object?> args) {
  final host = args[0] as SendPort;
  final inbox = ReceivePort();
  host.send(inbox.sendPort);

  final api = _openLibrary();
  if (api == null) {
    host.send(<String, Object?>{'t': 'dead'});
    inbox.close();
    return;
  }
  api.init();

  ffi.Pointer<ffi.Uint8> memBuf = ffi.nullptr;
  ffi.Pointer<ffi.Void> doc = ffi.nullptr;

  void reply(Map<String, Object?> m) => host.send(m);

  inbox.listen((dynamic raw) {
    final msg = raw as Map;
    final id = msg['id'] as int? ?? 0;
    try {
      switch (msg['t'] as String) {
        case 'open':
          if (memBuf != ffi.nullptr) {
            malloc.free(memBuf);
            memBuf = ffi.nullptr;
          }
          if (doc != ffi.nullptr) {
            api.closeDoc(doc);
            doc = ffi.nullptr;
          }
          final path = msg['path'] as String?;
          if (path != null && path.isNotEmpty) {
            final cPath = path.toNativeUtf8();
            doc = api.loadPath(cPath.cast(), ffi.nullptr);
            malloc.free(cPath);
          } else {
            final bytes = msg['bytes'] as Uint8List?;
            if (bytes == null || bytes.isEmpty) {
              reply(<String, Object?>{'id': id, 'ok': false, 'err': 2});
              return;
            }
            memBuf = malloc.call<ffi.Uint8>(bytes.length);
            memBuf.asTypedList(bytes.length).setAll(0, bytes);
            doc = api.loadMem(memBuf, bytes.length, ffi.nullptr);
          }
          if (doc == ffi.nullptr) {
            reply(<String, Object?>{'id': id, 'ok': false, 'err': api.lastError()});
            return;
          }
          final n = api.pageCount(doc);
          final sizes = Float64List(n * 2);
          final sizeOut = malloc.call<ffi.Float>(2);
          for (var i = 0; i < n; i++) {
            sizeOut[0] = 0;
            sizeOut[1] = 0;
            if (api.pageSize(doc, i, sizeOut) != 0) {
              sizes[i * 2] = sizeOut[0];
              sizes[i * 2 + 1] = sizeOut[1];
            }
          }
          malloc.free(sizeOut);
          reply(<String, Object?>{'id': id, 'ok': true, 'n': n, 'sizes': sizes});
        case 'render':
          if (doc == ffi.nullptr) {
            reply(<String, Object?>{'id': id, 'ok': false, 'err': 1});
            return;
          }
          final index = msg['i'] as int;
          final wantW = (msg['w'] as num).toDouble();
          final page = api.loadPage(doc, index);
          if (page == ffi.nullptr) {
            reply(<String, Object?>{'id': id, 'ok': false, 'err': 1});
            return;
          }
          final pw = api.pageWidth(page);
          final ph = api.pageHeight(page);
          var w = wantW.round().clamp(64, 4096);
          var h = ((pw > 0 && ph > 0) ? (w * ph / pw).round() : w).clamp(64, _maxEdgePx);
          if (w * h > _maxAreaPx) {
            final s = math.sqrt(_maxAreaPx / (w * h));
            w = math.max(64, (w * s).round());
            h = math.max(64, (h * s).round());
          }
          final stride = w * 4;
          final buf = malloc.call<ffi.Uint8>(stride * h);
          // 先铺满白+不透明：pdfium 只画内容，空白处保持透明的话，卡片底会透出来。
          buf.asTypedList(stride * h).fillRange(0, stride * h, 0xFF);
          final bmp = api.bitmapCreate(w, h, _bitmapBgra, buf, stride);
          if (bmp == ffi.nullptr) {
            malloc.free(buf);
            api.closePage(page);
            reply(<String, Object?>{'id': id, 'ok': false, 'err': 1});
            return;
          }
          api.renderPage(bmp, page, 0, 0, w, h, 0, _flagAnnot | _flagReverseByteOrder);
          // 用 `TransferableTypedData` 把这一页的 RGBA 交给主 isolate。
          //
          // 一页 1425×2015 是 11.5MB。普通 `Uint8List` 走 isolate 消息要**复制**
          // 一份，而这份复制是在主 isolate 的「帧之外」做的——S12 打开 PDF 时
          // 那几帧 `wait=171ms build=21ms` 就是这类账面外的占用。
          // `TransferableTypedData.fromList` 自己会把数据拷进可转移缓冲区，所以
          // 这里**不再**先 `Uint8List.fromList` 复制一遍：那一跳是纯重复的 11.5MB
          // （单跑 S3 实测每次开 PDF 的渲染段 +78~84MB，其中这一份是白拿的）。
          // 顺序也不能挪：拷贝必须发生在 `malloc.free(buf)` 之前。
          final px = TransferableTypedData.fromList(
              <TypedData>[buf.asTypedList(stride * h)]);
          api.bitmapDestroy(bmp);
          api.closePage(page);
          malloc.free(buf);
          reply(<String, Object?>{
            'id': id,
            'ok': true,
            'w': w,
            'h': h,
            'px': px,
          });
        case 'close':
          if (doc != ffi.nullptr) {
            api.closeDoc(doc);
            doc = ffi.nullptr;
          }
          if (memBuf != ffi.nullptr) {
            malloc.free(memBuf);
            memBuf = ffi.nullptr;
          }
          inbox.close();
      }
    } catch (e) {
      reply(<String, Object?>{'id': id, 'ok': false, 'err': 1, 'msg': '$e'});
    }
  });
}

/* ------------------------------------------------------------------ */
/* 主 isolate 侧                                                      */
/* ------------------------------------------------------------------ */

class _WorkerDoc implements PdfDoc {
  _WorkerDoc._(this._iso, this._tx, this._rx, this.info, this._sw);

  final Isolate _iso;
  final SendPort _tx;
  final ReceivePort _rx;
  final Stopwatch _sw;
  final Map<int, Completer<Map?>> _waiters = <int, Completer<Map?>>{};
  int _seq = 0;
  bool _closed = false;

  @override
  final PdfInfo info;

  @override
  Future<PdfBitmap?> renderPage(int index, {required double width}) async {
    if (_closed) return null;
    final id = ++_seq;
    final c = Completer<Map?>();
    _waiters[id] = c;
    _tx.send(<String, Object?>{'t': 'render', 'id': id, 'i': index, 'w': width});
    final r = await c.future;
    if (r == null || r['ok'] != true) return null;
    final px = r['px'];
    return PdfBitmap(
      width: r['w'] as int,
      height: r['h'] as int,
      // worker 交过来的是所有权，materialize 不复制内存。
      rgba: px is TransferableTypedData
          ? px.materialize().asUint8List()
          : px as Uint8List,
    );
  }

  void _onMsg(dynamic raw) {
    if (raw is SendPort) return;
    final m = raw as Map;
    final id = m['id'] as int?;
    if (id == null) return;
    _waiters.remove(id)?.complete(m.cast<String, Object?>());
  }

  @override
  void dispose() {
    if (_closed) return;
    _closed = true;
    traceLog('PDFLIB close pages=${info.pageCount} ms=${_sw.elapsedMilliseconds}');
    try {
      _tx.send(<String, Object?>{'t': 'close'});
    } catch (_) {}
    for (final c in _waiters.values) {
      if (!c.isCompleted) c.complete(null);
    }
    _waiters.clear();
    _rx.close();
    // 给 close 消息一点时间落地，再硬杀——worker 里没有别的活要收尾。
    Timer(const Duration(milliseconds: 120), () => _iso.kill(priority: Isolate.beforeNextEvent));
  }
}

/// 打开一份 PDF。本地文件优先走路径（不把整份读进内存），否则用字节。
Future<PdfDoc?> openPdf({String? path, Uint8List? bytes}) async {
  if (!pdfAvailable) {
    _lastErr = 2;
    return null;
  }
  if ((path == null || path.isEmpty) && (bytes == null || bytes.isEmpty)) return null;
  final sw = Stopwatch()..start();
  final rx = ReceivePort();
  final waiters = <int, Completer<Map?>>{};
  final ready = Completer<SendPort>();
  var dead = false;
  _WorkerDoc? built;

  late final Isolate iso;
  // 一个 ReceivePort 只能有一个 listener：先自己处理握手与 open，
  // 文档建好之后所有回包都转交给 doc 的等待表。
  void onMsg(dynamic raw) {
    final doc = built;
    if (doc != null) {
      doc._onMsg(raw);
      return;
    }
    if (raw is SendPort) {
      if (!ready.isCompleted) ready.complete(raw);
      return;
    }
    final m = raw as Map;
    if (m['t'] == 'dead') {
      dead = true;
      if (!ready.isCompleted) ready.completeError(StateError('pdfium unavailable'));
      return;
    }
    final id = m['id'] as int?;
    if (id == null) return;
    waiters.remove(id)?.complete(m.cast<String, Object?>());
  }

  rx.listen(onMsg);
  iso = await Isolate.spawn(_pdfWorker, <Object?>[rx.sendPort]);

  SendPort tx;
  try {
    tx = await ready.future.timeout(const Duration(seconds: 8));
  } catch (_) {
    rx.close();
    iso.kill(priority: Isolate.immediate);
    return null;
  }
  if (dead) {
    rx.close();
    iso.kill(priority: Isolate.immediate);
    return null;
  }

  final c = Completer<Map?>();
  waiters[1] = c;
  tx.send(<String, Object?>{
    't': 'open',
    'id': 1,
    if (bytes != null) 'bytes': bytes,
    if (path != null) 'path': path,
  });
  final r = await c.future.timeout(const Duration(seconds: 20), onTimeout: () => null);
  if (r == null || r['ok'] != true) {
    _lastErr = (r?['err'] as int?) ?? 1;
    rx.close();
    iso.kill(priority: Isolate.immediate);
    traceLog('PDFLIB open failed ${r?['err']} ms=${sw.elapsedMilliseconds}');
    return null;
  }
  _lastErr = 0;
  final n = r['n'] as int;
  final flat = r['sizes'] as Float64List;
  final sizes = <PdfPageSize>[
    for (var i = 0; i < n; i++)
      PdfPageSize(
        flat.length > i * 2 + 1 ? flat[i * 2] : 595,
        flat.length > i * 2 + 1 ? flat[i * 2 + 1] : 842,
      ),
  ];
  traceLog('PDFLIB open pages=$n ms=${sw.elapsedMilliseconds}');
  final doc = _WorkerDoc._(iso, tx, rx, PdfInfo(pageCount: n, pageSizes: sizes), sw);
  doc._waiters.addAll(waiters);
  built = doc;
  return doc;
}