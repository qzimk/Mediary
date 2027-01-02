// MED-IARY CONTRACT
// 职责：桌面实现：dart:io 的 HttpClient。
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 桌面实现：`dart:io` 的 `HttpClient`。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'types.dart';

/// 共享连接池：旧版每次请求新建 HttpClient、用完强制关闭，localhost
/// 也要逐卡握手，缩略图/封面/波形一屏几十次。共享后 keep-alive 复用
/// 连接；并发上限防一屏请求把服务事件循环冲垮。
final HttpClient _client = HttpClient()
  ..connectionTimeout = const Duration(seconds: 3)
  ..idleTimeout = const Duration(seconds: 30)
  ..maxConnectionsPerHost = 8;

Future<HttpText?> httpText(String url,
    {Duration? timeout, String method = 'GET', Map<String, String>? headers}) {
  return _guard(() async {
    final request = method.toUpperCase() == 'POST'
        ? await _client.postUrl(Uri.parse(url))
        : await _client.getUrl(Uri.parse(url));
    headers?.forEach((key, value) => request.headers.set(key, value));
    if (method.toUpperCase() == 'POST') request.headers.contentLength = 0;
    final response = await request.close();
    final body = await response.transform(utf8.decoder).join();
    return HttpText(response.statusCode, body);
  }, timeout);
}

Future<HttpBytes?> httpBytes(String url,
    {Duration? timeout, Map<String, String>? headers}) {
  return _guard(() async {
    final request = await _client.getUrl(Uri.parse(url));
    headers?.forEach((key, value) => request.headers.set(key, value));
    final response = await request.close();
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response) {
      builder.add(chunk);
    }
    return HttpBytes(response.statusCode, builder.takeBytes());
  }, timeout);
}

Future<T?> _guard<T>(Future<T> Function() body, Duration? timeout) async {
  try {
    final future = body();
    if (timeout == null) return await future;
    // 超时只放弃等待；共享连接池不能 force close，迟到响应由
    // HttpClient 自己收尾，localhost 服务不会因此泄漏连接。
    return await future.timeout(timeout);
  } catch (_) {
    return null;
  }
}

/// 保留给诊断用：把一次失败翻译成人能读的一句话。
String describeNetFailure(Object error) => error is SocketException ? '连接失败：${error.message}' : '$error';

Uint8List emptyBytes() => Uint8List(0);