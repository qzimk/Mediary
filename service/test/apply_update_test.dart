import 'dart:io';

import 'package:mediary_service/apply_update.dart';
import 'package:test/test.dart';

void main() {
  group('silentInstallFor 静默参数', () {
    test('Windows msi 走 msiexec /quiet 无界面', () {
      final plan = silentInstallFor('windows', r'C:\tmp\mediary.msi');
      expect(plan.kind, 'command');
      expect(plan.executable, 'msiexec');
      expect(plan.arguments, containsAll(['/quiet', '/norestart']));
    });

    test('Windows exe 走 NSIS /S', () {
      final plan = silentInstallFor('windows', r'C:\tmp\mediary-setup.exe');
      expect(plan.kind, 'command');
      expect(plan.arguments, ['/S']);
    });

    test('macOS pkg 命令行、dmg 无头挂载替换', () {
      expect(silentInstallFor('macos', '/tmp/mediary.pkg').executable,
          'installer');
      expect(silentInstallFor('macos', '/tmp/mediary.dmg').kind, 'dmg');
    });

    test('Linux AppImage/tar.gz 文件替换，未知格式不支持', () {
      expect(silentInstallFor('linux', '/tmp/Mediary.AppImage').kind,
          'appimage');
      expect(silentInstallFor('linux', '/tmp/mediary.tar.gz').kind, 'targz');
      expect(silentInstallFor('linux', '/tmp/mediary.zip').kind, 'unsupported');
      expect(silentInstallFor('windows', r'C:\tmp\mediary.zip').kind,
          'unsupported');
    });
  });

  group('parseApplyUpdateArgs', () {
    test('正常解析', () {
      final parsed = parseApplyUpdateArgs([
        '--apply-update',
        '--installer=/tmp/mediary.AppImage',
        '--parent-pid=1234',
        '--app=/opt/mediary/mediary',
        '--appimage=/home/u/Mediary.AppImage',
      ]);
      expect(parsed, isNotNull);
      expect(parsed!.parentPid, 1234);
      expect(parsed.appImage, '/home/u/Mediary.AppImage');
    });

    test('非 helper 模式返回 null', () {
      expect(parseApplyUpdateArgs(['--scan-now']), isNull);
      expect(parseApplyUpdateArgs(['--apply-update']), isNull);
    });
  });

  test('AppImage 原地替换后拉起新版', () async {
    if (!Platform.isLinux) return;
    final tmp = await Directory.systemTemp.createTemp('mediary-upd-');
    addTearDown(() => tmp.delete(recursive: true));
    // 旧版 AppImage 与新版安装包都用小脚本冒充，拉起后写标记文件。
    final marker = File('${tmp.path}/relaunched');
    final oldApp = File('${tmp.path}/Mediary.AppImage');
    await oldApp.writeAsString('#!/bin/sh\necho old\n');
    final newPkg = File('${tmp.path}/new.AppImage');
    await newPkg.writeAsString('#!/bin/sh\ntouch ${marker.path}\n');
    final code = await runApplyUpdate(
      installerPath: newPkg.path,
      parentPid: 999999, // 不存在的 pid，等退出立即通过
      appExe: oldApp.path,
      appImagePath: oldApp.path,
    );
    expect(code, 0);
    expect(await oldApp.readAsString(), contains('touch'));
    // 拉起是 detached，给脚本一点时间落标记。
    for (var i = 0; i < 50 && !marker.existsSync(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(marker.existsSync(), isTrue);
  });
}
