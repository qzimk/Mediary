// MED-IARY CONTRACT
// 职责：服务单例锁。
// 边界：只管单例判定；业务启动留在入口。
// 红线：抢不到锁必须明确退出，不双开服务。
// 回归：dart analyze；dart test。
// END CONTRACT

import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// 服务单例调度（2027-01-01 业主实测杀出 6 个 mediary_service）。
///
/// 根因：旧版绑不到 8790 就顺延 8791…8799，每次误判「服务不在」
/// 再拉一个，个个都活着；退出只关探活钉住的那一个，其余继续占内存
/// 抢索引。单例必须在服务自己身上成立，不能靠应用自觉：
/// 1. 启动先探 8790–8799，已有带 tag 的实例 → 本进程直接退出；
/// 2. 探活与绑定之间的竞态用临时目录排他锁文件堵住：抢到锁才准
///    继续启动，抢不到就等已有实例绑好端口再退出；
/// 3. 锁文件残留（被 taskkill / 崩溃）时探不到健康实例就判定陈旧，
///    夺锁继续，不让死锁把服务永久挡在门外。
class ServiceSingleton {
  ServiceSingleton({File? lockFile, this.tag = 'mediary-local-scan'})
      : _lockFile = lockFile ??
            File('${Directory.systemTemp.path}'
                '${Platform.pathSeparator}mediary_service.lock');

  final File _lockFile;
  final String tag;
  bool _held = false;

  /// 探一遍端口段，返回已有实例端口；没有返回 null。
  Future<int?> probeExisting({int firstPort = 8790, int span = 10}) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(milliseconds: 400);
    try {
      final results = await Future.wait([
        for (var i = 0; i < span; i++)
          _probePort(client, firstPort + i),
      ]);
      for (final p in results) {
        if (p != null) return p;
      }
      return null;
    } finally {
      client.close(force: true);
    }
  }

  Future<int?> _probePort(HttpClient client, int port) async {
    try {
      final req = await client
          .getUrl(Uri.parse('http://127.0.0.1:$port/api/health'))
          .timeout(const Duration(milliseconds: 600));
      final res = await req.close().timeout(const Duration(milliseconds: 600));
      if (res.statusCode != 200) return null;
      final body = await res.transform(utf8.decoder).join();
      return body.contains('"$tag"') ? port : null;
    } catch (_) {
      return null;
    }
  }

  /// 尝试成为唯一实例。返回已有实例端口表示「别起了，退出」；
  /// 返回 null 表示本进程拿到单例资格。
  Future<int?> acquire({int firstPort = 8790, int span = 10}) async {
    final existing = await probeExisting(firstPort: firstPort, span: span);
    if (existing != null) return existing;
    if (_tryCreateLock()) return null;
    // 锁被占：对方可能正在启动（还没绑端口）或已死（残留锁）。
    // 等它绑端口，最多约 3 秒；等不到健康实例就夺锁。
    for (var i = 0; i < 10; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final p = await probeExisting(firstPort: firstPort, span: span);
      if (p != null) return p;
    }
    try {
      _lockFile.deleteSync();
    } catch (_) {}
    if (_tryCreateLock()) return null;
    // 夺锁仍失败：宁可退出也不多开一个。
    return await probeExisting(firstPort: firstPort, span: span) ?? firstPort;
  }

  bool _tryCreateLock() {
    try {
      _lockFile.createSync(exclusive: true);
      _lockFile.writeAsStringSync('$pid');
      _held = true;
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 正常退出时释放；被强杀时残留锁由下次启动的陈旧判定回收。
  void release() {
    if (!_held) return;
    _held = false;
    try {
      if (_lockFile.readAsStringSync().trim() == '$pid') {
        _lockFile.deleteSync();
      }
    } catch (_) {}
  }
}
