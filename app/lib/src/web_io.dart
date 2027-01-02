// MED-IARY CONTRACT
// 职责：维护 web_io.dart 已声明的公开接口及其现有单一职责。
// 边界：只修改本文件职责内逻辑；跨文件行为变化须同步调用方、实现与测试。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';
import 'dart:ui_web' as ui_web;

import 'package:web/web.dart' as web;

int _viewSeq = 0;

/// Read a picked [web.File] as bytes.
Future<Uint8List> readFileBytes(web.File file) {
  final completer = Completer<Uint8List>();
  final reader = web.FileReader();
  reader.onload = ((web.Event event) {
    try {
      final result = reader.result;
      if (result == null || result.isUndefinedOrNull) {
        completer.complete(Uint8List(0));
        return;
      }
      final buffer = (result as JSArrayBuffer).toDart;
      completer.complete(buffer.asUint8List());
    } catch (e, st) {
      completer.completeError(e, st);
    }
  }).toJS;
  reader.onerror = ((web.Event event) {
    if (!completer.isCompleted) {
      completer.completeError(Exception('文件读取失败'));
    }
  }).toJS;
  reader.readAsArrayBuffer(file);
  return completer.future;
}

Future<String> readFileText(web.File file) async {
  final bytes = await readFileBytes(file);
  return utf8.decode(bytes, allowMalformed: true);
}

String objectUrlFor(Uint8List bytes, String mime) {
  final blob = web.Blob(<JSAny>[bytes.toJS].toJS, web.BlobPropertyBag(type: mime));
  return web.URL.createObjectURL(blob);
}

void revokeObjectUrl(String url) {
  try {
    web.URL.revokeObjectURL(url);
  } catch (_) {}
}

/// Inflate a raw DEFLATE stream using the browser's own decoder. Used to read
/// embedded previews out of ZIP-based documents (pptx/xlsx/docx/odp).
/// Returns null when the platform cannot decode it, so callers fall back
/// instead of showing a broken image.
Future<Uint8List?> inflateRaw(Uint8List compressed) async {
  try {
    final blob = web.Blob(<JSAny>[compressed.toJS].toJS);
    final ds = web.DecompressionStream('deflate-raw');
    final pair = web.ReadableWritablePair(
      readable: ds.readable,
      writable: ds.writable,
    );
    final stream = blob.stream().pipeThrough(pair);
    final response = web.Response(stream);
    final buffer = await response.arrayBuffer().toDart;
    return buffer.toDart.asUint8List();
  } catch (_) {
    return null;
  }
}

/// Register an HTML element as a Flutter web platform view.
String registerPlatformView(web.Element element) {
  final viewType = 'mediary-view-${_viewSeq++}';
  ui_web.platformViewRegistry.registerViewFactory(viewType, (int viewId) => element);
  return viewType;
}

web.HTMLVideoElement buildVideoElement(String src, {bool muted = false}) {
  final video = web.HTMLVideoElement();
  video.setAttribute('src', src);
  video.setAttribute('controls', '');
  video.setAttribute('playsinline', '');
  video.setAttribute('preload', 'auto');
  if (muted) video.setAttribute('muted', '');
  video.style.width = '100%';
  video.style.height = '100%';
  video.style.objectFit = 'contain';
  video.style.background = '#000';
  video.style.outline = 'none';
  return video;
}

web.HTMLIFrameElement buildIframe(String html, {String sandbox = ''}) {
  final iframe = web.HTMLIFrameElement();
  iframe.setAttribute('sandbox', sandbox);
  iframe.setAttribute('allow', '');
  iframe.srcdoc = html.toJS;
  iframe.style.width = '100%';
  iframe.style.height = '100%';
  iframe.style.border = 'none';
  iframe.style.background = '#101010';
  return iframe;
}

/// Minimal localStorage helpers (favorites, tags, preferences).
String? lsGet(String key) {
  try {
    return web.window.localStorage.getItem(key);
  } catch (_) {
    return null;
  }
}

void lsSet(String key, String value) {
  try {
    web.window.localStorage.setItem(key, value);
  } catch (_) {}
}

void copyToClipboard(String text) {
  try {
    web.window.navigator.clipboard.writeText(text);
  } catch (_) {}
}
