// MED-IARY CONTRACT
// 职责：维护 update_io.dart 已声明的公开接口及其现有单一职责。
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

import 'dart:async';
import 'dart:io';

/// 下载更新包到系统临时目录 mediary-update/，回报 0..1 进度。
/// 后台静默进行，不弹任何窗口。失败返回 null，不抛。
Future<String?> downloadUpdate(String url, String fileName,
    {void Function(double progress)? onProgress}) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final dir = Directory(
        '${Directory.systemTemp.path}${Platform.pathSeparator}mediary-update');
    await dir.create(recursive: true);
    final file = File('${dir.path}${Platform.pathSeparator}$fileName');
    final request = await client.getUrl(Uri.parse(url));
    request.headers.set('User-Agent', 'Mediary-Updater');
    final response = await request.close();
    if (response.statusCode != 200) return null;
    final total = response.contentLength;
    var received = 0;
    final sink = file.openWrite();
    await for (final chunk in response) {
      sink.add(chunk);
      received += chunk.length;
      if (total > 0) onProgress?.call(received / total);
    }
    await sink.close();
    return file.path;
  } catch (_) {
    return null;
  } finally {
    client.close(force: true);
  }
}

/// 索引服务二进制位置（更新 helper 借它当无窗口进程用）。
/// 与 perms_io 的候选同口径，Windows 补 exe 同级与开发期 build 目录。
String? _findServiceBinary() {
  final exe = Platform.resolvedExecutable;
  final dir = File(exe).parent.path;
  final sep = Platform.pathSeparator;
  final candidates = <String>[
    if (Platform.isWindows) ...[
      '$dir${sep}mediary_service.exe',
      '$dir$sep..$sep..$sep..${sep}service${sep}build${sep}mediary_service.exe',
      '$dir$sep..$sep..${sep}service${sep}build${sep}mediary_service.exe',
    ],
    if (Platform.isMacOS) ...[
      '$dir/../Helpers/mediary_service',
      '${Platform.environment['HOME'] ?? ''}/Library/Application Support/Mediary/mediary_service',
    ],
    if (Platform.isLinux) ...[
      '$dir/mediary_service',
      '$dir/../../service/mediary_service',
      '$dir/../../service/build/mediary_service',
    ],
  ];
  for (final p in candidates) {
    try {
      if (File(p).existsSync()) return File(p).absolute.path;
    } catch (_) {}
  }
  return null;
}

/// 点击重启更新：体验口径是软件关闭 → 静默安装 → 软件重启，
/// 中间不能有安装器窗口或任何杂项弹窗。
///
/// 做法：把索引服务二进制复制到临时目录改名当 helper（无窗口进程，
/// 应用本体当 helper 会先闪一个空窗口），helper 等本进程退出后静默
/// 安装（msi /quiet、exe /S、dmg 无头挂载替换、AppImage 原地替换）
/// 再拉起新版。先等 helper 写 ack 再退出：旧版服务二进制不懂
/// --apply-update、不会写 ack，等不到就杀掉它、应用不退出，
/// 绝不让用户面对「关了就回不来」。
Future<bool> restartForUpdate(String? installerPath) async {
  try {
    if (installerPath == null || installerPath.isEmpty) {
      // 无安装包：原地重启自身，同样不弹杂项。
      await Process.start(Platform.resolvedExecutable, const [],
          mode: ProcessStartMode.detached);
      exit(0);
    }
    final service = _findServiceBinary();
    if (service == null) return false;
    final sep = Platform.pathSeparator;
    final dir = Directory('${Directory.systemTemp.path}${sep}mediary-update');
    await dir.create(recursive: true);
    final ack = File('${dir.path}${sep}helper.ack');
    if (await ack.exists()) await ack.delete();
    final helperName =
        Platform.isWindows ? 'mediary_update_helper.exe' : 'mediary_update_helper';
    final helper = await File(service).copy('${dir.path}$sep$helperName');
    if (!Platform.isWindows) {
      await Process.run('chmod', ['+x', helper.path]);
    }
    final appImage = Platform.environment['APPIMAGE'];
    final proc = await Process.start(
      helper.path,
      [
        '--apply-update',
        '--installer=$installerPath',
        '--parent-pid=$pid',
        '--app=${Platform.resolvedExecutable}',
        if (appImage != null && appImage.isNotEmpty) '--appimage=$appImage',
      ],
      mode: ProcessStartMode.detached,
    );
    // 等 ack：helper 确认接管了才退出本进程。
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (DateTime.now().isBefore(deadline)) {
      if (await ack.exists()) exit(0);
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    proc.kill();
    return false;
  } catch (_) {
    return false;
  }
}
