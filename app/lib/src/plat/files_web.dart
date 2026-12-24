/// Web 实现：浏览器原生 picker / FileReader / objectURL / DecompressionStream。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'types.dart';

class _WebPickedFile implements PickedFile {
  _WebPickedFile(this._file);

  final web.File _file;

  @override
  String get name => _file.name;

  @override
  String get relativePath => _relativePathOf(_file);

  @override
  int get size => _file.size;

  @override
  DateTime get lastModified => DateTime.fromMillisecondsSinceEpoch(_file.lastModified);

  @override
  Future<Uint8List> readBytes() => _readBytes(_file);
}

Future<Uint8List> _readBytes(web.File file) {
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

String _relativePathOf(web.File file) {
  try {
    final value = file.getProperty('webkitRelativePath'.toJS);
    if (value.isUndefinedOrNull) return file.name;
    final path = (value as JSString).toDart;
    return path.isEmpty ? file.name : path;
  } catch (_) {
    return file.name;
  }
}

/// 标准的 webkitdirectory 目录选择器。
Future<List<PickedFile>?> pickFolder() async {
  final raw = await _pickRaw();
  if (raw == null) return null;
  final out = <PickedFile>[];
  for (var i = 0; i < raw.length; i++) {
    final file = raw.item(i);
    if (file == null) continue;
    out.add(_WebPickedFile(file));
  }
  return out;
}

Future<web.FileList?> _pickRaw() {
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

/// 浏览器没有「随命令带进来的文件路径」这种东西，永远是普通启动。
String? startupFileFromArgs(List<String> args) => null;

/// 浏览器读不到任意磁盘路径，与 [startupFileFromArgs] 同一口径。
Future<PickedFile?> localFileAt(String path) async => null;

String? objectUrlFor(Uint8List bytes, String mime) {
  final blob = web.Blob(<JSAny>[bytes.toJS].toJS, web.BlobPropertyBag(type: mime));
  return web.URL.createObjectURL(blob);
}

void revokeObjectUrl(String url) {
  try {
    web.URL.revokeObjectURL(url);
  } catch (_) {}
}

/// 浏览器里没有「路径」这个概念（挑目录拿到的是 File 句柄），同目录资源解不出来。
/// 返回 null 让调用方退回「无材质」这一档，不报错。
Future<Uint8List?> readSiblingBytes(String absPath, String ref,
        {int maxBytes = 8 * 1024 * 1024}) async =>
    null;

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

String describePlatform() => 'web';

String? localPathOf(PickedFile file) => null;

String decodeUtf8(List<int> bytes) => utf8.decode(bytes, allowMalformed: true);