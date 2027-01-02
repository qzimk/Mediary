// MED-IARY CONTRACT
// 职责：Web 实现：浏览器原生 picker / FileReader / objectURL / DecompressionStream。
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// Web 实现：浏览器原生 picker / FileReader / objectURL / DecompressionStream。
library;

import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'types.dart';

/// 浏览器没有「随命令带进来的文件路径」这种东西，永远是普通启动。
String? startupFileFromArgs(List<String> args) => null;

/// 浏览器读不到任意磁盘路径，与 [startupFileFromArgs] 同一口径。
Future<PickedFile?> localFileAt(String path) async => null;

Future<bool> localFileExists(String path) async => false;

/// 浏览器读不到任意磁盘路径，探针按「探不出」处理。
Future<Uint8List?> readFileRange(String path, int offset, int length) async =>
    null;
/// 浏览器读不到任意磁盘路径，缩略图字节退回索引服务。
/// Web 拿不到核数，给保守值。
int get cpuCount => 4;

Future<Uint8List?> readLocalBytes(String path, {int? maxBytes}) async => null;

String? directMediaSource(String absPath) => null;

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