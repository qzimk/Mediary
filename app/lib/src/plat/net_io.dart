/// 桌面实现：`dart:io` 的 `HttpClient`。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'types.dart';

Future<HttpText?> httpText(String url, {Duration? timeout, String method = 'GET', Map<String, String>? headers}) {
  return _guard(() async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 3);
    try {
      final request = method.toUpperCase() == 'POST'
          ? await client.postUrl(Uri.parse(url))
          : await client.getUrl(Uri.parse(url));
      headers?.forEach((key, value) => request.headers.set(key, value));
      if (method.toUpperCase() == 'POST') request.headers.contentLength = 0;
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();
      return HttpText(response.statusCode, body);
    } finally {
      client.close(force: true);
    }
  }, timeout);
}

Future<HttpBytes?> httpBytes(String url, {Duration? timeout, Map<String, String>? headers}) {
  return _guard(() async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 3);
    try {
      final request = await client.getUrl(Uri.parse(url));
      headers?.forEach((key, value) => request.headers.set(key, value));
      final response = await request.close();
      final builder = BytesBuilder(copy: false);
      await for (final chunk in response) {
        builder.add(chunk);
      }
      return HttpBytes(response.statusCode, builder.takeBytes());
    } finally {
      client.close(force: true);
    }
  }, timeout);
}

Future<T?> _guard<T>(Future<T> Function() body, Duration? timeout) async {
  try {
    final future = body();
    return timeout == null ? await future : await future.timeout(timeout);
  } catch (_) {
    return null;
  }
}

/// 保留给诊断用：把一次失败翻译成人能读的一句话。
String describeNetFailure(Object error) => error is SocketException ? '连接失败：${error.message}' : '$error';

Uint8List emptyBytes() => Uint8List(0);