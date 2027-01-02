// MED-IARY CONTRACT
// 职责：Web 实现：window.fetch。
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// Web 实现：`window.fetch`。
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'types.dart';

Future<HttpText?> httpText(String url, {Duration? timeout, String method = 'GET', Map<String, String>? headers}) async {
  try {
    final request = web.window.fetch(url.toJS, _init(method, headers)).toDart;
    final response = timeout == null ? await request : await request.timeout(timeout);
    return HttpText(response.status, (await response.text().toDart).toDart);
  } catch (_) {
    return null;
  }
}

Future<HttpBytes?> httpBytes(String url, {Duration? timeout, Map<String, String>? headers}) async {
  try {
    final request = web.window.fetch(url.toJS, _init('GET', headers)).toDart;
    final response = timeout == null ? await request : await request.timeout(timeout);
    final buffer = await response.arrayBuffer().toDart;
    return HttpBytes(response.status, buffer.toDart.asUint8List());
  } catch (_) {
    return null;
  }
}

web.RequestInit _init(String method, Map<String, String>? headers) {
  final bag = web.Headers();
  headers?.forEach((key, value) => bag.append(key, value));
  return web.RequestInit(method: method, headers: bag);
}

String describeNetFailure(Object error) => '$error';

Uint8List emptyBytes() => Uint8List(0);