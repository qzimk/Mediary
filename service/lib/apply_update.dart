// MED-IARY CONTRACT
// 职责：Mediary · 静默更新 helper
// 边界：保持服务接口向后兼容；重 I/O 与解码通过 isolate/批处理隔离。
// 红线：不得阻塞服务事件循环，不得因单个坏文件中断全库索引，不得改动用户原文件。
// 回归：dart analyze；dart test；改动接口时补对应协议/探针回归用例。
// END CONTRACT

// Mediary · 静默更新 helper
//
// 更新体验口径（2026-12-28 业主定）：软件关闭 → 知道更新完成 → 软件重启，
// 不能有其他杂项突击到用户眼前。所以安装全程无窗口、无安装器界面：
// 应用点「重启更新」后先退出，由本 helper（服务二进制的临时副本，无窗口
// 进程）等旧进程退出、静默安装、再把新版拉起来。安装失败也把旧版拉
// 回来，用户看到的始终只是「关掉、再打开」，细节只落日志不弹窗。
//
// 静默参数约定：Windows exe 安装包用 NSIS（/S），msi 用 msiexec /quiet；
// macOS dmg 无头挂载替换 .app（-nobrowse 不开 Finder 窗口），pkg 用
// installer 命令行；Linux AppImage 原地替换，tar.gz 解压覆盖安装目录。

import 'dart:async';
import 'dart:io';

/// 一条静默安装命令。dmg/AppImage/tar.gz 不是单命令能完事的，
/// [kind] 区分走命令还是走文件操作。
class SilentInstall {
  const SilentInstall.command(this.executable, this.arguments)
      : kind = 'command';
  const SilentInstall.fileOp(this.kind)
      : executable = '',
        arguments = const [];

  final String kind; // command | dmg | appimage | targz | unsupported
  final String executable;
  final List<String> arguments;
}

/// 按平台与安装包扩展名选静默安装方式。[os] 取 Platform.operatingSystem
/// 的值（windows/macos/linux），抽出来方便单测。
SilentInstall silentInstallFor(String os, String installerPath) {
  final name = installerPath.toLowerCase();
  switch (os) {
    case 'windows':
      if (name.endsWith('.msi')) {
        return SilentInstall.command(
            'msiexec', ['/i', installerPath, '/quiet', '/norestart']);
      }
      if (name.endsWith('.exe')) {
        // NSIS 静默：/S 不出任何界面，装完不自动拉起（拉起归 helper）。
        return SilentInstall.command(installerPath, const ['/S']);
      }
    case 'macos':
      if (name.endsWith('.pkg')) {
        return SilentInstall.command(
            'installer', ['-pkg', installerPath, '-target', '/']);
      }
      if (name.endsWith('.dmg')) return const SilentInstall.fileOp('dmg');
    case 'linux':
      if (name.endsWith('.appimage')) {
        return const SilentInstall.fileOp('appimage');
      }
      if (name.endsWith('.tar.gz') || name.endsWith('.tgz')) {
        return const SilentInstall.fileOp('targz');
      }
  }
  return const SilentInstall.fileOp('unsupported');
}

bool _pidAlive(int pid) {
  try {
    if (Platform.isWindows) {
      final r = Process.runSync(
          'tasklist', ['/FI', 'PID eq $pid', '/NH', '/FO', 'CSV']);
      return r.stdout.toString().contains('"$pid"');
    }
    return Process.runSync('kill', ['-0', '$pid']).exitCode == 0;
  } catch (_) {
    return false;
  }
}

Future<void> _log(String message) async {
  try {
    final dir = Directory(
        '${Directory.systemTemp.path}${Platform.pathSeparator}mediary-update');
    await dir.create(recursive: true);
    await File('${dir.path}${Platform.pathSeparator}update.log')
        .writeAsString('${DateTime.now().toIso8601String()} $message\n',
            mode: FileMode.append);
  } catch (_) {}
}

/// 停掉残留的索引服务：它占着安装目录里的文件，静默安装替换时会失败。
/// helper 副本改名 mediary_update_helper，不会被自己误杀。
Future<void> _stopIndexService() async {
  try {
    if (Platform.isWindows) {
      await Process.run(
          'taskkill', ['/IM', 'mediary_service.exe', '/F']);
    } else {
      await Process.run('pkill', ['-x', 'mediary_service']);
    }
  } catch (_) {}
  await Future<void>.delayed(const Duration(milliseconds: 300));
}

Future<bool> _installDmg(String dmgPath, String appExe) async {
  // appExe: .../Mediary.app/Contents/MacOS/mediary → 包路径往上三级。
  final bundle = File(appExe).parent.parent.parent.path;
  if (!bundle.endsWith('.app')) return false;
  final mount = await Directory.systemTemp.createTemp('mediary-dmg-');
  try {
    final attach = await Process.run('hdiutil', [
      'attach', dmgPath,
      '-nobrowse', '-quiet', '-readonly',
      '-mountpoint', mount.path,
    ]);
    if (attach.exitCode != 0) return false;
    final apps = mount
        .listSync()
        .whereType<Directory>()
        .where((d) => d.path.endsWith('.app'))
        .toList();
    if (apps.isEmpty) return false;
    // 先拷到同盘临时名再换，避免拷一半失败把旧版弄没。
    final staged = '$bundle.update-staged';
    if (Directory(staged).existsSync()) {
      await Directory(staged).delete(recursive: true);
    }
    final copy = await Process.run('cp', ['-R', apps.first.path, staged]);
    if (copy.exitCode != 0) return false;
    if (Directory(bundle).existsSync()) {
      await Directory(bundle).delete(recursive: true);
    }
    await Directory(staged).rename(bundle);
    return true;
  } catch (_) {
    return false;
  } finally {
    try {
      await Process.run('hdiutil', ['detach', mount.path, '-quiet']);
    } catch (_) {}
    try {
      await mount.delete(recursive: true);
    } catch (_) {}
  }
}

Future<bool> _installAppImage(
    String installerPath, String appExe, String? appImagePath) async {
  final target = (appImagePath != null && appImagePath.isNotEmpty)
      ? appImagePath
      : appExe;
  try {
    final staged = '$target.update-staged';
    await File(installerPath).copy(staged);
    await Process.run('chmod', ['+x', staged]);
    await File(staged).rename(target);
    return true;
  } catch (_) {
    return false;
  }
}

Future<bool> _installTarGz(String installerPath, String appExe) async {
  final installDir = File(appExe).parent.path;
  try {
    // 先看包里是不是单层顶目录，是就剥掉一层再覆盖安装目录。
    final list = await Process.run('tar', ['-tzf', installerPath]);
    if (list.exitCode != 0) return false;
    final tops = list.stdout
        .toString()
        .split('\n')
        .where((l) => l.trim().isNotEmpty)
        .map((l) => l.split('/').first)
        .toSet();
    final args = ['-xzf', installerPath, '-C', installDir];
    if (tops.length == 1) args.addAll(['--strip-components=1']);
    final r = await Process.run('tar', args);
    return r.exitCode == 0;
  } catch (_) {
    return false;
  }
}

/// helper 主流程：写 ack（证明新版 helper 在跑，旧二进制不会写，
/// 应用等不到 ack 就不退出）→ 等旧进程退出 → 停索引服务 → 静默安装
/// → 拉起新版（失败拉旧版）。全程无窗口，细节只进 update.log。
Future<int> runApplyUpdate({
  required String installerPath,
  required int parentPid,
  required String appExe,
  String? appImagePath,
}) async {
  final dir = Directory(
      '${Directory.systemTemp.path}${Platform.pathSeparator}mediary-update');
  await dir.create(recursive: true);
  await File('${dir.path}${Platform.pathSeparator}helper.ack')
      .writeAsString('$pid');
  await _log('helper start installer=$installerPath parent=$parentPid');

  // 等旧进程真正退出再动安装目录，最多等 30 秒。
  final deadline = DateTime.now().add(const Duration(seconds: 30));
  while (_pidAlive(parentPid) && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
  await _stopIndexService();

  var ok = false;
  final plan = silentInstallFor(Platform.operatingSystem, installerPath);
  try {
    switch (plan.kind) {
      case 'command':
        final r = await Process.run(plan.executable, plan.arguments)
            .timeout(const Duration(minutes: 10));
        ok = r.exitCode == 0;
        await _log('install exit=${r.exitCode} ${r.stderr}'.trim());
      case 'dmg':
        ok = await _installDmg(installerPath, appExe);
      case 'appimage':
        ok = await _installAppImage(installerPath, appExe, appImagePath);
      case 'targz':
        ok = await _installTarGz(installerPath, appExe);
      default:
        await _log('unsupported installer: $installerPath');
    }
  } catch (e) {
    await _log('install failed: $e');
  }
  await _log(ok ? 'install ok, relaunch' : 'install failed, relaunch old');

  // 无论装没装上都把应用拉回来：用户只经历关闭→重启。
  final relaunch = (appImagePath != null && appImagePath.isNotEmpty)
      ? appImagePath
      : appExe;
  try {
    await Process.start(relaunch, const [],
        mode: ProcessStartMode.detached);
  } catch (e) {
    await _log('relaunch failed: $e');
    return 1;
  }
  return ok ? 0 : 2;
}

/// 解析 `--apply-update --installer=.. --parent-pid=.. --app=.. [--appimage=..]`，
/// 不是这个模式返回 null（正常起索引服务）。
({String installer, int parentPid, String app, String? appImage})?
    parseApplyUpdateArgs(List<String> args) {
  if (!args.contains('--apply-update')) return null;
  String? value(String key) {
    for (final a in args) {
      if (a.startsWith('$key=')) return a.substring(key.length + 1);
    }
    return null;
  }

  final installer = value('--installer');
  final app = value('--app');
  final parentPid = int.tryParse(value('--parent-pid') ?? '');
  if (installer == null || app == null || parentPid == null) return null;
  return (
    installer: installer,
    parentPid: parentPid,
    app: app,
    appImage: value('--appimage'),
  );
}
