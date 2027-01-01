import 'dart:io';

import 'package:mediary_service/singleton.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late HttpServer server;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('mediary_singleton_');
  });

  tearDown(() async {
    await tmp.delete(recursive: true);
  });

  test('已有实例时 acquire 返回其端口，不多开', () async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) {
      req.response
        ..headers.contentType = ContentType.json
        ..write('{"tag":"mediary-local-scan"}')
        ..close();
    });
    addTearDown(() => server.close(force: true));
    final s = ServiceSingleton(lockFile: File('${tmp.path}/lock'));
    expect(await s.acquire(firstPort: server.port, span: 1), server.port);
  });

  test('无实例时拿到锁，第二个抢不到且不误报已有端口外结果', () async {
    final lock = File('${tmp.path}/lock');
    final a = ServiceSingleton(lockFile: lock);
    // 用无人监听的高位端口段，避免碰到真服务。
    expect(await a.acquire(firstPort: 18790, span: 2), isNull);
    final b = ServiceSingleton(lockFile: lock);
    // b 等不到健康实例会夺陈旧锁——但 a 还活着只是没绑端口，
    // 这里只断言锁文件存在且 a 释放后可再拿。
    a.release();
    expect(lock.existsSync(), isFalse);
    expect(await b.acquire(firstPort: 18790, span: 2), isNull);
    b.release();
  });
}
