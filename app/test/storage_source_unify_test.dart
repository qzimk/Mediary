import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/ui/settings.dart';
import 'package:mediary/src/core/library/storage_source.dart';
import 'package:mediary/src/library.dart';
import 'package:mediary/src/thumbs.dart';

/// 存储源逻辑统一回归（2026-12-31 业主定）：服务 roots 与应用
/// storageSources 两套注册表并存时，后出现的 Google Drive 虚拟盘 G
/// 在设置页以「扫描范围 · G:/」残余行露出，无文件数/只扫/移除。
/// 现在单一注册表：在线盘自动收编一盘一行，虚拟盘只标注类型，
/// 用户移除过的盘符墓碑不复活。
void main() {
  group('reconcileStorageSources', () {
    test('G 虚拟盘自动收编，与 C/E 同等一行', () {
      final out = reconcileStorageSources(
        existing: [
          StorageSource.local(
              letter: 'C', kind: StorageSourceKind.localDisk),
          StorageSource.local(
              letter: 'E', kind: StorageSourceKind.localDisk),
        ],
        drives: const [
          DrivePresence(letter: 'C', volumeType: 'fixed'),
          DrivePresence(letter: 'E', volumeType: 'fixed'),
          DrivePresence(
              letter: 'G', volumeType: 'remote', label: 'Google Drive'),
        ],
        removedLetters: const {},
      );
      expect(out.map((s) => s.letter), ['C', 'E', 'G']);
      final g = out.last;
      expect(g.kind, StorageSourceKind.virtualDisk);
      expect(g.kind.label, '虚拟盘');
      expect(g.isLocal, isTrue, reason: '虚拟盘行为与本地盘一致');
      expect(g.name, 'G 盘 · Google Drive');
      expect(g.pageId, 'drive:G');
    });

    test('DriveFS 报 fixed 也按卷标认虚拟盘', () {
      expect(
          StorageSourceKind.kindForVolume('fixed', 'Google Drive'),
          StorageSourceKind.virtualDisk);
      expect(StorageSourceKind.kindForVolume('remote', 'NAS-Share'),
          StorageSourceKind.networkShare);
      expect(StorageSourceKind.kindForVolume('removable', 'KINGSTON'),
          StorageSourceKind.removable);
    });

    test('移除墓碑不复活，离线未登记不收编', () {
      final out = reconcileStorageSources(
        existing: [
          StorageSource.local(
              letter: 'C', kind: StorageSourceKind.localDisk),
        ],
        drives: const [
          DrivePresence(letter: 'C', volumeType: 'fixed'),
          DrivePresence(
              letter: 'G', volumeType: 'remote', label: 'Google Drive'),
          DrivePresence(letter: 'H', volumeType: 'removable', online: false),
        ],
        removedLetters: const {'G'},
      );
      expect(out.map((s) => s.letter), ['C']);
    });

    test('已登记盘类型校正，虚拟盘卷标取不到不降级', () {
      final out = reconcileStorageSources(
        existing: [
          StorageSource.local(
              letter: 'G', kind: StorageSourceKind.networkShare),
          StorageSource.local(
              letter: 'F', kind: StorageSourceKind.virtualDisk),
        ],
        drives: const [
          DrivePresence(
              letter: 'G', volumeType: 'remote', label: 'Google Drive'),
          DrivePresence(letter: 'F', volumeType: 'remote'),
        ],
        removedLetters: const {},
      );
      expect(out.firstWhere((s) => s.letter == 'G').kind,
          StorageSourceKind.virtualDisk);
      expect(out.firstWhere((s) => s.letter == 'F').kind,
          StorageSourceKind.virtualDisk);
    });
  });

  testWidgets('设置页：C/E/G 三盘统一行，无扫描范围残余（截图）', (tester) async {
    tester.view.physicalSize = const Size(1100, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final thumbs = ThumbEngine();
    final lib = Library(thumbs);
    lib.storageSources = reconcileStorageSources(
      existing: [
        StorageSource.local(letter: 'C', kind: StorageSourceKind.localDisk),
        StorageSource.local(letter: 'E', kind: StorageSourceKind.localDisk),
      ],
      drives: const [
        DrivePresence(letter: 'C', volumeType: 'fixed'),
        DrivePresence(letter: 'E', volumeType: 'fixed'),
        DrivePresence(
            letter: 'G', volumeType: 'remote', label: 'Google Drive'),
      ],
      removedLetters: const {},
    );
    lib.driveOnline = {'C': true, 'E': true, 'G': true};
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ListenableBuilder(
          listenable: lib,
          builder: (context, _) =>
              SettingsPage(lib: lib, thumbs: thumbs),
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('扫描范围'), findsNothing);
    expect(find.text('G 盘 · Google Drive'), findsOneWidget);
    expect(find.textContaining('虚拟盘'), findsWidgets);
    // 三盘同等：只扫此盘/移除各三份。
    expect(find.text('只扫此盘'), findsNWidgets(3));
    expect(find.text('移除'), findsNWidgets(3));
    await expectLater(find.byType(SettingsPage),
        matchesGoldenFile('goldens/storage_source_unify.png'));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 600));
  });
}
