import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/app_update.dart';

void main() {
  test('现版本与 pubspec 同步', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final v = RegExp(r'^version:\s*(\S+)', multiLine: true)
        .firstMatch(pubspec)!
        .group(1);
    expect(kAppVersion, v);
  });

  group('版本比较矩阵', () {
    test('三段大小', () {
      expect(compareVersions('0.3.5', '0.3.4+11'), greaterThan(0));
      expect(compareVersions('0.3.4', '0.3.5'), lessThan(0));
      expect(compareVersions('v0.4.0', '0.3.9+99'), greaterThan(0));
    });
    test('同三段比构建号（P0 覆盖同 Release）', () {
      expect(compareVersions('0.3.4+12', '0.3.4+11'), greaterThan(0));
      expect(compareVersions('0.3.4+11', '0.3.4+11'), 0);
      expect(compareVersions('0.3.4+10', '0.3.4+11'), lessThan(0));
    });
    test('远程只有 tag 三段时同三段不算新', () {
      expect(compareVersions('0.3.4', '0.3.4+11'), lessThan(0));
    });
  });

  group('远程版本号解析', () {
    test('Release 名带构建号优先', () {
      expect(
          remoteVersionOf(tag: 'v0.3.4', name: 'Mediary 0.3.4+12'), '0.3.4+12');
    });
    test('只有 tag', () {
      expect(remoteVersionOf(tag: 'v0.4.0', name: 'Mediary'), '0.4.0');
    });
    test('解析不出返回 null 不误报', () {
      expect(remoteVersionOf(tag: '', name: ''), isNull);
      expect(remoteVersionOf(tag: 'nightly', name: 'x'), isNull);
    });
  });

  group('是否提示更新', () {
    test('相等/本地更新不提示', () {
      expect(
          decideUpdate(current: '0.3.4+11', remote: '0.3.4+11', hasAsset: true),
          UpdateDecision.upToDate);
      expect(
          decideUpdate(current: '0.3.4+11', remote: '0.3.4+10', hasAsset: true),
          UpdateDecision.upToDate);
      expect(
          decideUpdate(current: '0.4.0+1', remote: '0.3.9+99', hasAsset: true),
          UpdateDecision.upToDate);
    });
    test('远程更新且有资产才提示下载', () {
      expect(
          decideUpdate(current: '0.3.4+11', remote: '0.3.4+12', hasAsset: true),
          UpdateDecision.available);
      expect(decideUpdate(current: '0.3.4+11', remote: '0.4.0', hasAsset: true),
          UpdateDecision.available);
    });
    test('远程更新无资产只告知不提示下载', () {
      expect(
          decideUpdate(current: '0.3.4+11', remote: '0.4.0', hasAsset: false),
          UpdateDecision.availableNoDownload);
    });
    test('远程解析不出不提示', () {
      expect(decideUpdate(current: '0.3.4+11', remote: null, hasAsset: true),
          UpdateDecision.upToDate);
    });
  });
}
