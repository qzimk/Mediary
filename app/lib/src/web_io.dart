import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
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

/// Folder picker: uses the standard webkitdirectory input.
Future<web.FileList?> pickFolder() {
  final input = web.document.createElement('input') as web.HTMLInputElement;
  input.type = 'file';
  input.multiple = true;
  input.setAttribute('webkitdirectory', '');
  input.setAttribute('directory', '');
  final completer = Completer<web.FileList?>();
  input.onchange = ((web.Event event) {
    if (!completer.isCompleted) {
      completer.complete(input.files);
    }
  }).toJS;
  input.click();
  return completer.future;
}

String relativePathOf(web.File file) {
  try {
    final value = file.getProperty('webkitRelativePath'.toJS);
    if (value.isUndefinedOrNull) return file.name;
    final path = (value as JSString).toDart;
    return path.isEmpty ? file.name : path;
  } catch (_) {
    return file.name;
  }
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
