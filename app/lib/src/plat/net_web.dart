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