library;

import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart' as pkgffi;
import 'package:image/image.dart' as img;

/// Shell 缓存命中结果：已编码字节（JPEG/PNG）与位图宽高。
class ShellThumb {
  ShellThumb(this.bytes, this.width, this.height);
  final Uint8List bytes;
  final int width;
  final int height;
}

/// 查 Windows 系统缩略图缓存（只查不提取）。非 Windows、未命中、任何
/// 失败都返回 null，调用方降级自有管线；本函数不抛。
///
/// 请求先攒一小批再发 worker isolate：COM 调用是同步阻塞的，绝不能
/// 压 UI isolate；一屏几十张逐张发消息的调度开销也比攒批大。
Future<ShellThumb?> shellCachedThumb(String path, int targetLongEdge) {
  if (!Platform.isWindows || path.isEmpty) return Future.value(null);
  if (_misses.contains('$path|$targetLongEdge')) return Future.value(null);
  final c = Completer<ShellThumb?>();
  _pending.add((path, targetLongEdge, c));
  if (_pending.length >= 64) {
    _flush();
  } else {
    _flushTimer ??= Timer(const Duration(milliseconds: 8), _flush);
  }
  return c.future;
}

/// 未命中负缓存：冷解码失败/无成品时避免每帧重查 Shell。封顶防涨。
final Set<String> _misses = <String>{};
final List<(String, int, Completer<ShellThumb?>)> _pending = [];
Timer? _flushTimer;
SendPort? _workerPort;
Future<SendPort?>? _workerStarting;
int _batchSeq = 0;

void _flush() {
  _flushTimer?.cancel();
  _flushTimer = null;
  if (_pending.isEmpty) return;
  final batch = List.of(_pending);
  _pending.clear();
  unawaited(_runBatch(batch));
}

Future<void> _runBatch(
    List<(String, int, Completer<ShellThumb?>)> batch) async {
  void failAll() {
    for (final (_, _, c) in batch) {
      if (!c.isCompleted) c.complete(null);
    }
  }

  try {
    final port = await _ensureWorker();
    if (port == null) return failAll();
    final reply = ReceivePort();
    final id = ++_batchSeq;
    port.send((
      id,
      [for (final (p, w, _) in batch) (p, w)],
      reply.sendPort,
    ));
    // 单批超时兜底：Shell 卡住时整批降级，worker 杀掉重起，
    // 不能让一屏卡片陪着一个挂死的 COM 调用等。
    final msg = await reply.first.timeout(const Duration(seconds: 3),
        onTimeout: () {
      _killWorker();
      return null;
    });
    reply.close();
    if (msg == null) return failAll();
    final results = msg as List<Object?>;
    for (var i = 0; i < batch.length; i++) {
      final (path, w, c) = batch[i];
      final r = i < results.length ? results[i] : null;
      if (r is (Uint8List, int, int)) {
        c.complete(ShellThumb(r.$1, r.$2, r.$3));
      } else {
        if (_misses.length > 4096) _misses.clear();
        _misses.add('$path|$w');
        c.complete(null);
      }
    }
  } catch (_) {
    failAll();
  }
}

Isolate? _worker;
Future<SendPort?> _ensureWorker() {
  if (_workerPort != null) return Future.value(_workerPort);
  return _workerStarting ??= () async {
    try {
      final ready = ReceivePort();
      _worker = await Isolate.spawn(_workerMain, ready.sendPort,
          errorsAreFatal: false);
      _workerPort =
          await ready.first.timeout(const Duration(seconds: 5)) as SendPort;
      ready.close();
      return _workerPort;
    } catch (_) {
      _workerPort = null;
      return null;
    } finally {
      _workerStarting = null;
    }
  }();
}

void _killWorker() {
  _worker?.kill(priority: Isolate.immediate);
  _worker = null;
  _workerPort = null;
  _workerStarting = null;
}

/* ---------------- worker isolate：COM 只在这里碰 ---------------- */

void _workerMain(SendPort ready) {
  final inbox = ReceivePort();
  ready.send(inbox.sendPort);
  var comReady = false;
  inbox.listen((msg) {
    final (_, jobs, reply) =
        msg as (int, List<(String, int)>, SendPort);
    if (!comReady) comReady = _coInit();
    final out = <Object?>[
      for (final (path, w) in jobs)
        comReady ? _queryOne(path, w) : null,
    ];
    reply.send(out);
  });
}

typedef _CoInitC = ffi.Int32 Function(ffi.Pointer<ffi.Void>, ffi.Uint32);
typedef _CoInitD = int Function(ffi.Pointer<ffi.Void>, int);
typedef _CreateItemC = ffi.Int32 Function(ffi.Pointer<ffi.Uint16>,
    ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Uint8>, ffi.Pointer<ffi.Pointer<ffi.Void>>);
typedef _CreateItemD = int Function(ffi.Pointer<ffi.Uint16>,
    ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Uint8>, ffi.Pointer<ffi.Pointer<ffi.Void>>);
typedef _ReleaseC = ffi.Uint32 Function(ffi.Pointer<ffi.Void>);
typedef _ReleaseD = int Function(ffi.Pointer<ffi.Void>);
typedef _GetImageC = ffi.Int32 Function(
    ffi.Pointer<ffi.Void>, _Size, ffi.Uint32, ffi.Pointer<ffi.Pointer<ffi.Void>>);
typedef _GetImageD = int Function(
    ffi.Pointer<ffi.Void>, _Size, int, ffi.Pointer<ffi.Pointer<ffi.Void>>);
typedef _GetObjectC = ffi.Int32 Function(
    ffi.Pointer<ffi.Void>, ffi.Int32, ffi.Pointer<ffi.Void>);
typedef _GetObjectD = int Function(
    ffi.Pointer<ffi.Void>, int, ffi.Pointer<ffi.Void>);
typedef _CreateDcC = ffi.Pointer<ffi.Void> Function(ffi.Pointer<ffi.Void>);
typedef _CreateDcD = ffi.Pointer<ffi.Void> Function(ffi.Pointer<ffi.Void>);
typedef _SelectObjectC = ffi.Pointer<ffi.Void> Function(
    ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Void>);
typedef _SelectObjectD = ffi.Pointer<ffi.Void> Function(
    ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Void>);
typedef _GetDiBitsC = ffi.Int32 Function(
    ffi.Pointer<ffi.Void>,
    ffi.Pointer<ffi.Void>,
    ffi.Uint32,
    ffi.Uint32,
    ffi.Pointer<ffi.Void>,
    ffi.Pointer<ffi.Void>,
    ffi.Uint32);
typedef _GetDiBitsD = int Function(ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Void>,
    int, int, ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Void>, int);
typedef _DeleteObjectC = ffi.Int32 Function(ffi.Pointer<ffi.Void>);
typedef _DeleteObjectD = int Function(ffi.Pointer<ffi.Void>);

final class _Size extends ffi.Struct {
  @ffi.Int32()
  external int cx;
  @ffi.Int32()
  external int cy;
}

ffi.DynamicLibrary? _ole32, _shell32, _gdi32;

bool _coInit() {
  try {
    _ole32 = ffi.DynamicLibrary.open('ole32.dll');
    _shell32 = ffi.DynamicLibrary.open('shell32.dll');
    _gdi32 = ffi.DynamicLibrary.open('gdi32.dll');
    final coInit = _ole32!
        .lookupFunction<_CoInitC, _CoInitD>('CoInitializeEx');
    // STA：Shell 对象按单线程套间用，worker 本来就是单线程串行处理。
    final hr = coInit(ffi.nullptr, 0x2);
    return hr >= 0 || hr == 1; // S_OK / S_FALSE（已初始化）
  } catch (_) {
    return false;
  }
}

/// IID_IShellItemImageFactory {bcc18b79-ba16-442f-80c4-8a59c30c463b}
/// GUID 内存布局：Data1/2/3 小端，Data4 原样字节。
final _iid = Uint8List.fromList([
  0x79, 0x8b, 0x18, 0xbc, 0x16, 0xba, 0x2f, 0x44, //
  0x80, 0xc4, 0x8a, 0x59, 0xc3, 0x0c, 0x46, 0x3b,
]);

(Uint8List, int, int)? _queryOne(String path, int targetLongEdge) {
  ffi.Pointer<ffi.Pointer<ffi.Void>> ppv = ffi.nullptr;
  ffi.Pointer<ffi.Uint16> wpath = ffi.nullptr;
  ffi.Pointer<ffi.Uint8> riid = ffi.nullptr;
  ffi.Pointer<ffi.Pointer<ffi.Void>> phbm = ffi.nullptr;
  ffi.Pointer<ffi.Void> factory = ffi.nullptr;
  ffi.Pointer<ffi.Void> hbm = ffi.nullptr;
  try {
    final createItem = _shell32!.lookupFunction<_CreateItemC, _CreateItemD>(
        'SHCreateItemFromParsingName');
    wpath = path.toNativeUtf16().cast<ffi.Uint16>();
    riid = pkgffi.calloc<ffi.Uint8>(16);
    riid.asTypedList(16).setAll(0, _iid);
    ppv = pkgffi.calloc<ffi.Pointer<ffi.Void>>();
    var hr = createItem(wpath, ffi.nullptr, riid, ppv);
    if (hr < 0 || ppv.value == ffi.nullptr) return null;
    factory = ppv.value;
    // vtable: IUnknown(3) + GetImage 在槽 3。
    final vtable = factory.cast<ffi.Pointer<ffi.Void>>().value;
    final getImagePtr =
        vtable.cast<ffi.Pointer<ffi.Void>>()[3];
    final getImage =
        getImagePtr.cast<ffi.NativeFunction<_GetImageC>>().asFunction<_GetImageD>();
    phbm = pkgffi.calloc<ffi.Pointer<ffi.Void>>();
    final size = pkgffi.calloc<_Size>()
      ..ref.cx = targetLongEdge
      ..ref.cy = targetLongEdge;
    // THUMBNAILONLY|INCACHEONLY|BIGGERSIZEOK：只查缓存、不要图标、
    // 允许返回更大档（我们自己缩）。不带 CROPTOSQUARE，RESIZETOFIT
    // 等比缩放，宽高比不被裁。
    hr = getImage(factory, size.ref, 0x8 | 0x10 | 0x1, phbm);
    pkgffi.calloc.free(size);
    if (hr < 0 || phbm.value == ffi.nullptr) return null;
    hbm = phbm.value;
    return _bitmapToEncoded(hbm);
  } catch (_) {
    return null;
  } finally {
    final gdi = _gdi32;
    if (hbm != ffi.nullptr && gdi != null) {
      try {
        gdi.lookupFunction<_DeleteObjectC, _DeleteObjectD>('DeleteObject')(
            hbm);
      } catch (_) {}
    }
    if (factory != ffi.nullptr) {
      try {
        final vtable = factory.cast<ffi.Pointer<ffi.Void>>().value;
        final releasePtr =
            vtable.cast<ffi.Pointer<ffi.Void>>()[2];
        releasePtr
            .cast<ffi.NativeFunction<_ReleaseC>>()
            .asFunction<_ReleaseD>()(factory);
      } catch (_) {}
    }
    if (ppv != ffi.nullptr) pkgffi.calloc.free(ppv);
    if (phbm != ffi.nullptr) pkgffi.calloc.free(phbm);
    if (riid != ffi.nullptr) pkgffi.calloc.free(riid);
    if (wpath != ffi.nullptr) pkgffi.calloc.free(wpath);
  }
}

(Uint8List, int, int)? _bitmapToEncoded(ffi.Pointer<ffi.Void> hbm) {
  final gdi = _gdi32!;
  // BITMAP（x64 共 32 字节）：bmWidth@4、bmHeight@8、bmBitsPixel@18。
  final bm = pkgffi.calloc<ffi.Uint8>(32);
  ffi.Pointer<ffi.Void> dc = ffi.nullptr;
  ffi.Pointer<ffi.Uint8> bits = ffi.nullptr;
  ffi.Pointer<ffi.Uint8> bmi = ffi.nullptr;
  try {
    final getObject =
        gdi.lookupFunction<_GetObjectC, _GetObjectD>('GetObjectW');
    if (getObject(hbm, 32, bm.cast()) == 0) return null;
    final view = bm.asTypedList(32).buffer.asByteData();
    final w = view.getInt32(4, Endian.little);
    final h = view.getInt32(8, Endian.little);
    if (w <= 0 || h <= 0 || w > 4096 || h > 4096) return null;
    dc = gdi.lookupFunction<_CreateDcC, _CreateDcD>('CreateCompatibleDC')(
        ffi.nullptr);
    if (dc == ffi.nullptr) return null;
    gdi.lookupFunction<_SelectObjectC, _SelectObjectD>('SelectObject')(
        dc, hbm);
    bits = pkgffi.calloc<ffi.Uint8>(w * h * 4);
    bmi = pkgffi.calloc<ffi.Uint8>(40);
    final bv = bmi.asTypedList(40).buffer.asByteData();
    bv.setUint32(0, 40, Endian.little); // biSize
    bv.setInt32(4, w, Endian.little);
    bv.setInt32(8, -h, Endian.little); // 负高 = 自上而下
    bv.setUint16(12, 1, Endian.little); // biPlanes
    bv.setUint16(14, 32, Endian.little); // biBitCount
    final lines = gdi.lookupFunction<_GetDiBitsC, _GetDiBitsD>('GetDIBits')(
        dc, hbm, 0, h, bits.cast(), bmi.cast(), 0);
    if (lines == 0) return null;
    final bgra = Uint8List.fromList(bits.asTypedList(w * h * 4));
    // GDI 位图 alpha 常为 0（不透明图没写 alpha）：全 0 时补 255，
    // 否则编码出来是透明图；真有半透明像素才走 PNG 保 alpha。
    var hasAlpha = false;
    var allZeroAlpha = true;
    for (var i = 3; i < bgra.length; i += 4) {
      if (bgra[i] != 0) allZeroAlpha = false;
      if (bgra[i] != 0 && bgra[i] != 255) hasAlpha = true;
    }
    if (allZeroAlpha) {
      for (var i = 3; i < bgra.length; i += 4) {
        bgra[i] = 255;
      }
    }
    final image = img.Image.fromBytes(
      width: w,
      height: h,
      bytes: bgra.buffer,
      numChannels: 4,
      order: img.ChannelOrder.bgra,
    );
    final encoded = hasAlpha
        ? img.encodePng(image)
        : img.encodeJpg(image, quality: 88);
    return (encoded, w, h);
  } catch (_) {
    return null;
  } finally {
    if (dc != ffi.nullptr) {
      try {
        gdi.lookupFunction<_DeleteObjectC, _DeleteObjectD>('DeleteDC')(dc);
      } catch (_) {}
    }
    pkgffi.calloc.free(bm);
    if (bits != ffi.nullptr) pkgffi.calloc.free(bits);
    if (bmi != ffi.nullptr) pkgffi.calloc.free(bmi);
  }
}
