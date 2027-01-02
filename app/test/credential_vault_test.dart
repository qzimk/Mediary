// 凭据库抽象与迁移顺序单测（2027-01-01 功能坡）。
// 只测接口口径与迁移不变量，假实现不冒充任何真实后端：
// 真后端（Credential Manager/DPAPI/Keychain/libsecret）接入时
// 各自补平台实机验证，见 credential_vault.dart 头注释。

import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/core/cloud/credential_vault.dart';

/// 可编程假 vault：mode 决定 save/load 的三态走向，
/// corruptReadBack 模拟回读内容被改坏。
class _FakeVault implements CredentialVault {
  _FakeVault({this.mode = VaultStatus.ok, this.corruptReadBack = false});

  VaultStatus mode;
  bool corruptReadBack;
  final Map<String, String> entries = {};
  int saveCalls = 0;

  @override
  String get backendLabel => '假实现（测试用）';

  @override
  Future<VaultResult<void>> save(String sourceId, String secret) async {
    saveCalls++;
    if (mode == VaultStatus.unavailable) {
      return const VaultResult.unavailable('假库不可用');
    }
    entries[sourceId] = secret;
    return const VaultResult.ok();
  }

  @override
  Future<VaultResult<String>> load(String sourceId) async {
    if (mode == VaultStatus.unavailable) {
      return const VaultResult.unavailable('假库不可用');
    }
    final v = entries[sourceId];
    if (v == null) return const VaultResult.notFound();
    return VaultResult.ok(corruptReadBack ? '$v-坏' : v);
  }

  @override
  Future<VaultResult<void>> remove(String sourceId) async {
    if (mode == VaultStatus.unavailable) {
      return const VaultResult.unavailable('假库不可用');
    }
    entries.remove(sourceId);
    return const VaultResult.ok();
  }
}

void main() {
  group('迁移顺序：写新库→回读校验→才清旧明文', () {
    test('成功路径：新库有值、旧明文被清', () async {
      final vault = _FakeVault();
      String? legacy = '{"password":"p"}';
      final r = await migrateLegacyCredential(
        vault: vault,
        sourceId: 's1',
        readLegacy: () => legacy,
        clearLegacy: () => legacy = null,
      );
      expect(r.isOk, isTrue);
      expect(vault.entries['s1'], '{"password":"p"}');
      expect(legacy, isNull);
    });

    test('库不可用：不静默回退，旧明文原样保留并明说原因', () async {
      final vault = _FakeVault(mode: VaultStatus.unavailable);
      String? legacy = 'secret';
      final r = await migrateLegacyCredential(
        vault: vault,
        sourceId: 's1',
        readLegacy: () => legacy,
        clearLegacy: () => legacy = null,
      );
      expect(r.status, VaultStatus.unavailable);
      expect(r.reason, isNotEmpty);
      expect(legacy, 'secret', reason: '迁移失败不许动旧明文');
    });

    test('回读校验不一致：旧明文保留，不报成功', () async {
      final vault = _FakeVault(corruptReadBack: true);
      String? legacy = 'secret';
      final r = await migrateLegacyCredential(
        vault: vault,
        sourceId: 's1',
        readLegacy: () => legacy,
        clearLegacy: () => legacy = null,
      );
      expect(r.status, VaultStatus.unavailable);
      expect(legacy, 'secret');
    });

    test('无旧明文：无事可迁，不碰 vault', () async {
      final vault = _FakeVault(mode: VaultStatus.unavailable);
      final r = await migrateLegacyCredential(
        vault: vault,
        sourceId: 's1',
        readLegacy: () => null,
        clearLegacy: () => fail('不该清不存在的明文'),
      );
      expect(r.isOk, isTrue);
      expect(vault.saveCalls, 0);
    });
  });

  group('三态口径', () {
    test('条目缺失是 notFound 不是故障；删不存在的条目算 ok', () async {
      final vault = _FakeVault();
      expect((await vault.load('nope')).status, VaultStatus.notFound);
      expect((await vault.remove('nope')).isOk, isTrue);
    });

    test('往返与删除', () async {
      final vault = _FakeVault();
      await vault.save('s1', 'v');
      expect((await vault.load('s1')).value, 'v');
      await vault.remove('s1');
      expect((await vault.load('s1')).status, VaultStatus.notFound);
    });
  });
}
