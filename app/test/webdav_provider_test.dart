import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/core/cloud/cloud_availability.dart';
import 'package:mediary/src/core/cloud/cloud_provider.dart';
import 'package:mediary/src/core/cloud/webdav_credentials.dart';
import 'package:mediary/src/core/cloud/webdav_provider.dart';
import 'package:mediary/src/core/errors/mediary_error.dart';
import 'package:mediary/src/core/library/storage_source.dart';
import 'package:mediary/src/library.dart';
import 'package:mediary/src/thumbs.dart';
import 'package:mediary/src/ui/webdav_dialog.dart';

/// 本地假 WebDAV 服务器（合成探针，不当实机）：PROPFIND/GET +
/// 可编程状态码。真实服务器（坚果云/Nextcloud）待业主手测。
class FakeDav {
  HttpServer? _server;
  int forceStatus = 0;
  bool requireAuth = true;
  int propfindCount = 0;
  int getCount = 0;

  String get base => 'http://127.0.0.1:${_server!.port}/dav/';

  static String _resp(String href, {bool dir = false, int size = 0}) =>
      '<d:response><d:href>$href</d:href><d:propstat><d:prop>'
      '<d:displayname>${Uri.decodeComponent(href.split('/').where((s) => s.isNotEmpty).lastOrNull ?? '')}</d:displayname>'
      '<d:resourcetype>${dir ? '<d:collection/>' : ''}</d:resourcetype>'
      '<d:getcontentlength>$size</d:getcontentlength>'
      '<d:getlastmodified>Thu, 01 Jan 2027 00:00:00 GMT</d:getlastmodified>'
      '</d:prop></d:propstat></d:response>';

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen((req) async {
      if (forceStatus != 0) {
        req.response.statusCode = forceStatus;
        await req.response.close();
        return;
      }
      final auth = req.headers.value(HttpHeaders.authorizationHeader);
      final want =
          'Basic ${base64Encode(utf8.encode('alice:s3cret'))}';
      if (requireAuth && auth != want) {
        req.response.statusCode = 401;
        await req.response.close();
        return;
      }
      final path = Uri.decodeComponent(req.uri.path);
      if (req.method == 'PROPFIND') {
        propfindCount++;
        await req.drain<void>();
        final depth = req.headers.value('Depth');
        String body;
        if (depth == '0') {
          body = _resp(path, dir: path.endsWith('/'));
        } else if (path == '/dav/' || path == '/dav') {
          body = _resp('/dav/', dir: true) +
              _resp('/dav/photos/', dir: true) +
              _resp('/dav/a%20b.jpg', size: 11) +
              _resp('/dav/song.mp3', size: 5);
        } else if (path == '/dav/photos/') {
          body = _resp('/dav/photos/', dir: true) +
              _resp('/dav/photos/%E4%B8%AD%E6%96%87.png', size: 7);
        } else {
          req.response.statusCode = 404;
          await req.response.close();
          return;
        }
        req.response.statusCode = 207;
        req.response.headers.contentType =
            ContentType('application', 'xml', charset: 'utf-8');
        req.response.write(
            '<?xml version="1.0"?><d:multistatus xmlns:d="DAV:">$body</d:multistatus>');
        await req.response.close();
        return;
      }
      if (req.method == 'GET') {
        getCount++;
        if (path == '/dav/a b.jpg') {
          req.response.add(utf8.encode('hello-bytes'));
        } else if (path == '/dav/song.mp3') {
          // 慢流：给取消留窗口。
          req.response.headers.contentLength = 100000;
          for (var i = 0; i < 50; i++) {
            req.response.add(List.filled(2000, 65));
            await req.response.flush();
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
        } else {
          req.response.statusCode = 404;
        }
        await req.response.close();
        return;
      }
      req.response.statusCode = 405;
      await req.response.close();
    });
  }

  Future<void> stop() => _server?.close(force: true) ?? Future.value();
}

WebDavProvider providerFor(FakeDav dav, {String pass = 's3cret'}) =>
    WebDavProvider(
      WebDavConfig(baseUrl: dav.base, username: 'alice', password: pass),
      pageSize: 2,
    );

/// flutter_test 默认 mock HttpClient（恒 400）；本套要真连本地假
/// 服务器，恢复真实实现（super 即 dart:io 原生客户端）。
class _RealHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context);
}

void main() {
  consentGateTests();
  HttpOverrides.global = _RealHttpOverrides();
  late FakeDav dav;
  setUp(() async {
    dav = FakeDav();
    await dav.start();
  });
  tearDown(() => dav.stop());

  test('枚举分页：占位五态、不拉内容、中文名解码', () async {
    final p = providerFor(dav);
    final page1 = await p.listPage('');
    expect(page1.entries.length, 2);
    expect(page1.nextCursor, isNotNull);
    final page2 = await p.listPage('', cursor: page1.nextCursor);
    final all = [...page1.entries, ...page2.entries];
    expect(all.map((e) => e.name), containsAll(['photos', 'a b.jpg', 'song.mp3']));
    expect(all.every((e) => e.availability.state == CloudState.placeholder),
        isTrue);
    expect(all.firstWhere((e) => e.name == 'a b.jpg').size, 11);
    expect(dav.getCount, 0, reason: '枚举不许触发内容拉取');
    final sub = await p.listPage('photos');
    expect(sub.entries.single.name, '中文.png');
    expect(sub.entries.single.id, 'photos/中文.png');
  });

  test('取回：字节+进度；404→file_missing', () async {
    final p = providerFor(dav);
    var lastReceived = 0;
    final bytes = await p.fetch('a b.jpg',
        onProgress: (r, t) => lastReceived = r);
    expect(utf8.decode(bytes), 'hello-bytes');
    expect(lastReceived, 11);
    await expectLater(
      p.fetch('nope.jpg'),
      throwsA(isA<MediaryError>()
          .having((e) => e.code, 'code', MediaryErrorCode.fileMissing)),
    );
  });

  test('401→credential_expired 不重试；429→rate_limited 可重试', () async {
    await expectLater(
      providerFor(dav, pass: 'wrong').listPage(''),
      throwsA(isA<MediaryError>()
          .having((e) => e.code, 'code', MediaryErrorCode.credentialExpired)
          .having((e) => e.retryable, 'retryable', isFalse)),
    );
    dav.forceStatus = 429;
    await expectLater(
      providerFor(dav).listPage(''),
      throwsA(isA<MediaryError>()
          .having((e) => e.code, 'code', MediaryErrorCode.rateLimited)
          .having((e) => e.retryable, 'retryable', isTrue)),
    );
    dav.forceStatus = 403;
    await expectLater(
      providerFor(dav).fetch('a b.jpg'),
      throwsA(isA<MediaryError>()
          .having((e) => e.code, 'code', MediaryErrorCode.credentialExpired)),
    );
  });

  test('断网→cloud_unavailable 可重试，不返回空页', () async {
    final base = dav.base;
    await dav.stop();
    final p = WebDavProvider(WebDavConfig(
        baseUrl: base, username: 'alice', password: 's3cret'));
    await expectLater(
      p.listPage(''),
      throwsA(isA<MediaryError>()
          .having((e) => e.code, 'code', MediaryErrorCode.cloudUnavailable)
          .having((e) => e.retryable, 'retryable', isTrue)),
    );
    await expectLater(
      p.fetch('a b.jpg'),
      throwsA(isA<MediaryError>()
          .having((e) => e.code, 'code', MediaryErrorCode.cloudFetchFailed)
          .having((e) => e.retryable, 'retryable', isTrue)),
    );
  });

  test('取回取消→cloud_fetch_failed 且标 cancelled', () async {
    final p = providerFor(dav);
    final token = CloudCancelToken();
    final future = p.fetch('song.mp3',
        cancelToken: token, onProgress: (r, t) => token.cancel());
    await expectLater(
      future,
      throwsA(isA<MediaryError>()
          .having((e) => e.code, 'code', MediaryErrorCode.cloudFetchFailed)
          .having((e) => e.details['cancelled'], 'cancelled', isTrue)),
    );
  });

  test('凭据存储往返+同意门默认关', () {
    final mem = <String, String>{};
    final store = WebDavCredentialStore(
        get: (k) => mem[k], set: (k, v) => mem[k] = v);
    expect(store.hasConsent('s1'), isFalse);
    store.save(
        's1',
        const WebDavConfig(
            baseUrl: 'https://dav.example.com/', username: 'u', password: 'p'));
    expect(store.load('s1')?.username, 'u');
    store.setConsent('s1', true);
    expect(store.hasConsent('s1'), isTrue);
    store.remove('s1');
    expect(store.load('s1'), isNull);
    expect(store.hasConsent('s1'), isFalse);
  });

  test('接入索引：占位进 items、断网冻结不判全删、取回填字节', () async {
    final lib = Library(ThumbEngine());
    final source = StorageSource(
      id: 'remote:webdav:test-${dav.base}',
      kind: StorageSourceKind.webdav,
      name: '测试 WebDAV',
      connected: true,
      config: {'baseUrl': dav.base},
    );
    lib.addWebDavSource(
      source,
      WebDavConfig(baseUrl: dav.base, username: 'alice', password: 's3cret'),
    );
    // 枚举是异步递归，等它落定（合成服务本地回环，轮询上限防挂死）。
    for (var i = 0; i < 100 && lib.items.length < 3; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    final cloud = lib.items.where((i) => i.cloudPlaceholder).toList();
    expect(cloud.length, 3, reason: 'a b.jpg + song.mp3 + photos/中文.png');
    expect(cloud.every((i) => i.absPath == null), isTrue);
    expect(dav.getCount, 0, reason: '枚举进索引不拉内容');

    final jpg = cloud.firstWhere((i) => i.name == 'a b.jpg');
    await lib.fetchCloudItem(jpg);
    expect(utf8.decode(jpg.demoBytes!), 'hello-bytes');

    // 断网后重枚举：冻结旧条目，不判全删。
    await dav.stop();
    await lib.enumerateWebDav(source);
    expect(lib.items.where((i) => i.cloudPlaceholder).length, 3);
    lib.removeStorageSource(source.id);
    expect(lib.items.where((i) => i.cloudPlaceholder), isEmpty);
  });
}

void consentGateTests() {
  testWidgets('同意门：未勾选同意「测试并连接」禁用，勾选+填齐才启用',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: SizedBox()),
    ));
    final context = tester.element(find.byType(Scaffold));
    showWebDavAddDialog(context);
    await tester.pumpAndSettle();
    expect(find.text('启用前请确认'), findsOneWidget);
    expect(find.textContaining('明文'), findsOneWidget);
    TextButton connectBtn() => tester.widget<TextButton>(
        find.widgetWithText(TextButton, '测试并连接'));
    expect(connectBtn().onPressed, isNull, reason: '未同意不许联网');
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'https://dav.example.com/dav/');
    await tester.enterText(fields.at(1), 'alice');
    await tester.enterText(fields.at(2), 's3cret');
    await tester.pump();
    expect(connectBtn().onPressed, isNull, reason: '填齐但未勾选仍禁用');
    await tester.ensureVisible(find.textContaining('我已了解'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('我已了解'));
    await tester.pump();
    expect(connectBtn().onPressed, isNotNull);
  });
}
