import 'package:mediary_service/scanner.dart';
import 'package:test/test.dart';

// 自家产物排除（2027-01-02 索引坡长跑定位）：旧 %USERPROFILE% 字面量
// 前缀从未命中真实事件路径，worktree 的报告与缓存被当用户文件收纳，
// 写报告即 dirty rescan、连带反复重写索引缓存。本测试钉住位置无关
// 判定与不误伤普通用户目录两条口径。
void main() {
  group('isSelfArtifactPath 命中自家产物', () {
    test('缓存段名在任何位置都挡', () {
      expect(isSelfArtifactPath('E:/Workspace/Mediary/service/.waves/a.png'),
          isTrue);
      expect(isSelfArtifactPath('E:/Workspace/Mediary/service/.websnaps/b.png'),
          isTrue);
      expect(isSelfArtifactPath('D:/x/.thumbs/c.jpg'), isTrue);
      expect(isSelfArtifactPath('D:/x/.cache/index.json.gz'), isTrue);
    });

    test('mediary 祖先下的 test 产物与 service 整棵', () {
      expect(
          isSelfArtifactPath(
              'E:/Workspace/Mediary-worktrees/climb-index/test/reports/20270102/report.md'),
          isTrue);
      expect(
          isSelfArtifactPath(
              'E:/Workspace/Mediary-worktrees/main-candidate/test/artifacts/x.png'),
          isTrue);
      expect(isSelfArtifactPath('E:/Workspace/Mediary/test/reports'), isTrue);
      expect(
          isSelfArtifactPath(
              'E:/Workspace/Mediary-worktrees/climb-index/service'),
          isTrue);
      expect(isSelfArtifactPath('E:/Workspace/Mediary/service/bin'), isTrue);
    });

    test('USERPROFILE 前缀展开后与字面形态都认', () {
      const home = r'C:\Users\someone';
      expect(
          isSelfArtifactPath('C:/Users/someone/AppData/Local/Mediary/x.log',
              userProfile: home),
          isTrue);
      expect(
          isSelfArtifactPath(
              'C:/Users/someone/Desktop/Mediary/test/reports/r.md',
              userProfile: home),
          isTrue);
      expect(isSelfArtifactPath('%USERPROFILE%/appdata/roaming/mediary/x'),
          isTrue);
    });
  });

  group('isSelfArtifactPath 不误伤用户目录', () {
    test('无 mediary 祖先的同名目录照常收纳', () {
      expect(isSelfArtifactPath('E:/photos/2026/test/reports/a.jpg'), isFalse);
      expect(isSelfArtifactPath('E:/workspace/other/service/a.jpg'), isFalse);
      expect(isSelfArtifactPath('D:/mediary/photos/family.jpg'), isFalse);
      expect(isSelfArtifactPath('E:/mediary-2024-photos/family.jpg'), isFalse);
      expect(
          isSelfArtifactPath('E:/Workspace/Mediary/docs/readme.md'), isFalse);
    });
  });
}
