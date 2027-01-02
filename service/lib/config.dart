// MED-IARY CONTRACT
// 职责：索引服务配置与盘符探测。
// 边界：只管配置解析与安全目录判断；扫描与 API 留在调用方。
// 红线：配置默认值改动必须同步客户端预期与文档。
// 回归：dart analyze；dart test。
// END CONTRACT

// Mediary · 索引服务配置
//
// 2027-01-01 爬坡拆分第一块：自 bin/mediary_service.dart 机械搬移，
// 注释原样跟随、行为不变。唯一改名：_safeIsDir -> safeIsDir，
// 因 bin 内三处调用（盘符探测、挂载目录、/run/media）在跨文件后
// 够不到私有静态方法；语义与吞错口径未动。
// 回归：dart analyze bin lib test；dart test（service）对照拆分基线。

import 'dart:convert';
import 'dart:io';

/* ------------------------------------------------------------------ */
/* 配置                                                                */
/* ------------------------------------------------------------------ */

class ServiceConfig {
  ServiceConfig({
    required this.roots,
    required this.extraExcludes,
    required this.autoExcludes,
    required this.includeBinary,
    required this.includeArchive,
  });

  final List<String> roots;
  final Set<String> extraExcludes;

  /// 自动排除的目录全路径（小写）：单目录文件数超 5 万时加入，可在设置取消。
  final Set<String> autoExcludes;
  final bool includeBinary;
  final bool includeArchive;

  static ServiceConfig load() {
    final file = File(_configPath());
    if (file.existsSync()) {
      try {
        final map = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
        final roots = (map['roots'] as List?)?.cast<String>();
        return ServiceConfig(
          roots: (roots == null || roots.isEmpty)
              ? defaultRoots()
              : roots.map(_normalizeRoot).toList(),
          extraExcludes: ((map['exclude'] as List?) ?? const [])
              .cast<String>()
              .map((e) => e.toLowerCase())
              .toSet(),
          autoExcludes: ((map['autoExclude'] as List?) ?? const [])
              .cast<String>()
              .map((e) => e.replaceAll('\\', '/').toLowerCase())
              .toSet(),
          includeBinary: map['includeBinary'] == true,
          includeArchive: map['includeArchive'] != false,
        );
      } catch (_) {
        // 配置坏了就用默认值，不影响启动
      }
    }
    return ServiceConfig(
      roots: defaultRoots(),
      extraExcludes: const {},
      autoExcludes: <String>{},
      includeBinary: false,
      includeArchive: true,
    );
  }

  /// 默认扫描范围：Windows 取所有存在的盘符；macOS / Linux 取用户与挂载目录。
  static List<String> defaultRoots() {
    if (Platform.isWindows) {
      final out = <String>[];
      for (var c = 'A'.codeUnitAt(0); c <= 'Z'.codeUnitAt(0); c++) {
        final letter = String.fromCharCode(c);
        if (letter == 'A' || letter == 'B') continue; // 软驱盘符，几乎不会是数据盘
        if (safeIsDir('$letter:/')) out.add('$letter:/');
      }
      if (out.isEmpty)
        out.add('${Directory.current.path.replaceAll('\\', '/')}/');
      return out;
    }
    if (Platform.isMacOS) {
      final out = <String>[];
      if (safeIsDir('/Users')) {
        try {
          for (final e in Directory('/Users').listSync(followLinks: false)) {
            if (e is Directory) out.add('${e.path}/');
          }
        } catch (_) {}
      }
      if (safeIsDir('/Volumes')) out.add('/Volumes/');
      return out.isEmpty ? ['${Platform.environment['HOME'] ?? '/'}/'] : out;
    }
    final out = <String>[];
    for (final p in ['/home', '/media', '/mnt']) {
      if (safeIsDir(p)) out.add('$p/');
    }
    return out.isEmpty ? ['${Platform.environment['HOME'] ?? '/'}/'] : out;
  }

  /// 空光驱、未挂载的移动盘、权限受限目录都会让 existsSync 抛错，
  /// 这里统一吞掉：扫不到就当作不存在。
  static bool safeIsDir(String path) {
    try {
      return Directory(path).existsSync();
    } catch (_) {
      return false;
    }
  }

  static String _normalizeRoot(String raw) {
    var p = raw.replaceAll('\\', '/');
    if (!p.endsWith('/')) p = '$p/';
    return p;
  }

  static String _configPath() {
    final dir = File(Platform.script.toFilePath()).parent.parent.path;
    return '$dir${Platform.pathSeparator}config.json';
  }

  /// 持久化自动排除名单，保留配置里其它字段。
  void saveAutoExcludes() {
    try {
      final file = File(_configPath());
      var map = <String, dynamic>{};
      if (file.existsSync()) {
        final decoded = jsonDecode(file.readAsStringSync());
        if (decoded is Map) map = decoded.cast<String, dynamic>();
      }
      map['autoExclude'] = autoExcludes.toList()..sort();
      file.writeAsStringSync(jsonEncode(map));
    } catch (_) {}
  }
}
