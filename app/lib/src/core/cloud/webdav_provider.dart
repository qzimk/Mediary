// MED-IARY CONTRACT
// 职责：维护 webdav_provider.dart 已声明的公开接口及其现有单一职责。
// 边界：只修改本文件职责内逻辑；跨文件行为变化须同步调用方、实现与测试。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// WebDAV provider（0.4 首个接通的云端 provider）。
///
/// 选 WebDAV 的理由（设计文档 §3 建议序①）：坚果云/Nextcloud/自托管
/// 通用、无 OAuth、凭据 BYOK、本地可起合成服务严测。形态归
/// [CloudForm.downloaderApi]：云端文件不在文件系统，枚举只拿元数据
/// 进同一大索引（占位五态 placeholder），打开才 GET 取回——枚举/
/// 索引/缩略图永不拉内容，浏览触发下载量 = 0（基线判据）。
///
/// 协议面只做首版必需：PROPFIND Depth:1 枚举、GET 取回、Basic 认证。
/// 不做上传/删除/移动（删本地副本与删全端语义未定前不许顺手给入口）。
/// 错误一律映射 [MediaryError]，不把 HTTP 状态码原文甩给 UI 猜。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../errors/mediary_error.dart';
import 'cloud_availability.dart';
import 'cloud_provider.dart';

/// WebDAV 连接参数。密码只活在内存与本机 prefs（见
/// webdav_credentials.dart 的安全等级说明），不进日志/文档/异常文案。
class WebDavConfig {
  const WebDavConfig({
    required this.baseUrl,
    required this.username,
    required this.password,
  });

  /// 服务器根，如 `https://dav.example.com/dav/`（尾斜杠可省）。
  final String baseUrl;
  final String username;
  final String password;

  Uri get baseUri {
    var u = baseUrl.trim();
    if (!u.endsWith('/')) u = '$u/';
    return Uri.parse(u);
  }

  bool get isValid {
    final uri = Uri.tryParse(baseUrl.trim());
    return uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty &&
        username.trim().isNotEmpty;
  }
}

class WebDavProvider implements CloudProvider {
  WebDavProvider(
    this.config, {
    HttpClient? client,
    this.pageSize = 200,
    this.requestTimeout = const Duration(seconds: 30),
  }) : _client = client ?? _sharedClient;

  final WebDavConfig config;

  /// 单页条目上限：PROPFIND 一次回整目录，分页在本地切片，
  /// 目的是让上层边翻边处理、单帧不吞整目录（复杂度 O(条目) 流式）。
  final int pageSize;
  final Duration requestTimeout;
  final HttpClient _client;

  static final HttpClient _sharedClient = HttpClient()
    ..connectionTimeout = const Duration(seconds: 10)
    ..idleTimeout = const Duration(seconds: 30)
    ..maxConnectionsPerHost = 4;

  @override
  CloudForm get form => CloudForm.downloaderApi;

  @override
  CloudCapabilities get capabilities => const CloudCapabilities(
        canEnumerate: true,
        // 首版整文件取回后打开，不宣称流式（能力只声明事实）。
        canStreamRead: false,
        fullIndex: false,
        canPin: false,
        canReleaseSpace: false,
      );

  String get _authHeader =>
      'Basic ${base64Encode(utf8.encode('${config.username}:${config.password}'))}';

  Uri _uriFor(String entryId) {
    final base = config.baseUri;
    final clean = entryId.replaceAll(RegExp(r'^/+'), '');
    if (clean.isEmpty) return base;
    // 逐段编码：中文/空格文件名不许拼出非法 URL，也不许把
    // 已编码的 %XX 二次编码（entryId 内部口径是解码后的相对路径）。
    final encoded = clean.split('/').map(Uri.encodeComponent).join('/');
    return base.resolve(encoded);
  }

  /// HTTP 状态 → 结构化错误。分流口径（任务定）：
  /// 401/403 凭据失效不重试；429 限流可重试须退避；404 文件没了；
  /// 5xx/其它取回语境 cloud_fetch_failed、枚举语境 cloud_unavailable。
  static MediaryError errorForStatus(int status, {required bool fetching}) {
    final details = {'httpStatus': status};
    return switch (status) {
      401 || 403 => MediaryError(
          code: MediaryErrorCode.credentialExpired,
          message: 'WebDAV 账号或密码不对，或权限不足，请重新填写',
          details: details,
        ),
      404 => MediaryError(
          code: MediaryErrorCode.fileMissing,
          message: '云端文件已不存在（可能已被移动或删除）',
          details: details,
        ),
      429 => MediaryError(
          code: MediaryErrorCode.rateLimited,
          message: '服务器限流，稍后再试',
          retryable: true,
          details: details,
        ),
      _ => MediaryError(
          code: fetching
              ? MediaryErrorCode.cloudFetchFailed
              : MediaryErrorCode.cloudUnavailable,
          message: fetching ? '从云端取回失败（HTTP $status）' : 'WebDAV 服务器不可用（HTTP $status）',
          retryable: status >= 500,
          details: details,
        ),
    };
  }

  /// 断网/超时/DNS/TLS 等传输层失败：源不可用、可重试。
  /// 绝不把这类失败当「空目录」——调用方据此冻结索引不判全删。
  static MediaryError transportError(Object e, {required bool fetching}) {
    if (e is MediaryError) return e;
    if (e is TimeoutException) {
      return MediaryError(
        code: fetching
            ? MediaryErrorCode.cloudFetchFailed
            : MediaryErrorCode.cloudUnavailable,
        message: fetching ? '从云端取回超时' : '连接 WebDAV 服务器超时',
        retryable: true,
        details: const {'cause': 'timeout'},
      );
    }
    return MediaryError(
      code: fetching
          ? MediaryErrorCode.cloudFetchFailed
          : MediaryErrorCode.cloudUnavailable,
      message: fetching ? '从云端取回失败（网络中断）' : '连不上 WebDAV 服务器（断网或地址不对）',
      retryable: true,
      details: {'cause': e.runtimeType.toString()},
    );
  }

  Future<HttpClientResponse> _send(
    String method,
    String entryId, {
    Map<String, String> headers = const {},
    String? body,
  }) async {
    final request = await _client.openUrl(method, _uriFor(entryId));
    request.headers.set(HttpHeaders.authorizationHeader, _authHeader);
    headers.forEach(request.headers.set);
    if (body != null) {
      final bytes = utf8.encode(body);
      request.headers.contentType =
          ContentType('application', 'xml', charset: 'utf-8');
      request.headers.contentLength = bytes.length;
      request.add(bytes);
    }
    return request.close().timeout(requestTimeout);
  }

  static const _propfindBody = '<?xml version="1.0" encoding="utf-8"?>'
      '<propfind xmlns="DAV:"><prop>'
      '<displayname/><resourcetype/><getcontentlength/>'
      '<getlastmodified/></prop></propfind>';

  /// 测试连接：对根目录 PROPFIND Depth:0。成功返回，失败抛码。
  Future<void> testConnection() async {
    try {
      final resp = await _send('PROPFIND', '',
          headers: {'Depth': '0'}, body: _propfindBody);
      await resp.drain<void>().timeout(requestTimeout);
      if (resp.statusCode >= 200 && resp.statusCode < 300) return;
      throw errorForStatus(resp.statusCode, fetching: false);
    } catch (e) {
      throw transportError(e, fetching: false);
    }
  }

  @override
  Future<CloudPage> listPage(String parentId, {String? cursor}) async {
    final all = await _listDir(parentId);
    final offset = int.tryParse(cursor ?? '') ?? 0;
    if (offset >= all.length) return const CloudPage(entries: []);
    final end = (offset + pageSize).clamp(0, all.length);
    return CloudPage(
      entries: all.sublist(offset, end),
      nextCursor: end < all.length ? '$end' : null,
    );
  }

  Future<List<CloudEntry>> _listDir(String parentId) async {
    final String xml;
    // 目录带尾斜杠：不少服务器对无斜杠目录回 301，PROPFIND
    // 重定向跟随不可靠，首版直接请求规范形。
    final dirId =
        parentId.isEmpty || parentId.endsWith('/') ? parentId : '$parentId/';
    try {
      final resp = await _send('PROPFIND', dirId,
          headers: {'Depth': '1'}, body: _propfindBody);
      xml = await resp.transform(utf8.decoder).join().timeout(requestTimeout);
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw errorForStatus(resp.statusCode, fetching: false);
      }
    } catch (e) {
      throw transportError(e, fetching: false);
    }
    return parsePropfind(xml, basePath: config.baseUri.path, parentId: parentId);
  }

  /// 解析 PROPFIND multistatus。命名空间前缀各家不同（d:/D:/无），
  /// 只认本地名。href 可能是绝对路径或完整 URL，统一折成
  /// 相对 base 的解码路径作 entryId。父目录自身那条剔除。
  static List<CloudEntry> parsePropfind(
    String xml, {
    required String basePath,
    required String parentId,
  }) {
    final entries = <CloudEntry>[];
    final parentClean = parentId.replaceAll(RegExp(r'^/+|/+$'), '');
    for (final m in RegExp(r'<(?:\w+:)?response[\s>](.*?)</(?:\w+:)?response>',
            dotAll: true)
        .allMatches(xml)) {
      final block = m.group(1)!;
      final href = _tagText(block, 'href');
      if (href == null || href.isEmpty) continue;
      var path = href;
      final asUri = Uri.tryParse(href);
      if (asUri != null && asUri.hasScheme) path = asUri.path;
      path = _safeDecode(path);
      var rel = path;
      final base = basePath.endsWith('/') ? basePath : '$basePath/';
      if (rel.startsWith(base)) {
        rel = rel.substring(base.length);
      } else if (rel == base.substring(0, base.length - 1)) {
        rel = '';
      }
      rel = rel.replaceAll(RegExp(r'^/+|/+$'), '');
      if (rel == parentClean) continue; // 目录自身
      final isDir = RegExp(r'<(?:\w+:)?collection[\s/>]').hasMatch(block);
      final name = _tagText(block, 'displayname') ??
          (rel.isEmpty ? '' : rel.split('/').last);
      if (name.isEmpty) continue;
      final size = int.tryParse(_tagText(block, 'getcontentlength') ?? '') ?? 0;
      final mtimeRaw = _tagText(block, 'getlastmodified');
      var mtimeMs = 0;
      if (mtimeRaw != null) {
        try {
          mtimeMs = HttpDate.parse(mtimeRaw).millisecondsSinceEpoch;
        } catch (_) {
          mtimeMs =
              DateTime.tryParse(mtimeRaw)?.millisecondsSinceEpoch ?? 0;
        }
      }
      entries.add(CloudEntry(
        id: rel,
        name: _safeDecode(name),
        isDir: isDir,
        // 枚举产物一律占位：内容不在本机，打开才取回。
        availability: const CloudAvailability(state: CloudState.placeholder),
        size: size,
        mtimeMs: mtimeMs,
      ));
    }
    entries.sort((a, b) {
      if (a.isDir != b.isDir) return a.isDir ? -1 : 1;
      return a.name.compareTo(b.name);
    });
    return entries;
  }

  /// displayname 按 RFC 是明文、href 是编码形；个别服务器把
  /// displayname 也编码。解不开就原样用，不许一个坏名炸整目录。
  static String _safeDecode(String s) {
    try {
      return Uri.decodeComponent(s);
    } catch (_) {
      return s;
    }
  }

  static String? _tagText(String block, String localName) {
    final m = RegExp('<(?:\\w+:)?$localName[^>]*>(.*?)</(?:\\w+:)?$localName>',
            dotAll: true)
        .firstMatch(block);
    final raw = m?.group(1)?.trim();
    if (raw == null || raw.isEmpty) return null;
    return raw
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'");
  }

  @override
  Future<CloudAvailability> availabilityOf(String entryId) async {
    try {
      final resp = await _send('PROPFIND', entryId,
          headers: {'Depth': '0'}, body: _propfindBody);
      await resp.drain<void>().timeout(requestTimeout);
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        return const CloudAvailability(state: CloudState.placeholder);
      }
      throw errorForStatus(resp.statusCode, fetching: false);
    } catch (e) {
      throw transportError(e, fetching: false);
    }
  }

  @override
  Future<Uint8List> fetch(
    String entryId, {
    CloudFetchProgress? onProgress,
    CloudCancelToken? cancelToken,
  }) async {
    HttpClientRequest? request;
    try {
      request = await _client.getUrl(_uriFor(entryId));
      request.headers.set(HttpHeaders.authorizationHeader, _authHeader);
      final resp = await request.close().timeout(requestTimeout);
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        await resp.drain<void>().timeout(requestTimeout);
        throw errorForStatus(resp.statusCode, fetching: true);
      }
      final total = resp.contentLength;
      final builder = BytesBuilder(copy: false);
      var received = 0;
      await for (final chunk in resp.timeout(requestTimeout)) {
        if (cancelToken?.isCancelled ?? false) {
          request.abort();
          throw const MediaryError(
            code: MediaryErrorCode.cloudFetchFailed,
            message: '已取消取回',
            details: {'cancelled': true},
          );
        }
        builder.add(chunk);
        received += chunk.length;
        onProgress?.call(received, total);
      }
      if (cancelToken?.isCancelled ?? false) {
        throw const MediaryError(
          code: MediaryErrorCode.cloudFetchFailed,
          message: '已取消取回',
          details: {'cancelled': true},
        );
      }
      return builder.takeBytes();
    } catch (e) {
      throw transportError(e, fetching: true);
    }
  }
}
