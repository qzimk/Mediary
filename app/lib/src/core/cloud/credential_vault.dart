// MED-IARY CONTRACT
// 职责：维护 credential_vault.dart 已声明的公开接口及其现有单一职责。
// 边界：只修改本文件职责内逻辑；跨文件行为变化须同步调用方、实现与测试。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 系统凭据库抽象（0.4 凭据接钥匙串的第一小步，2027-01-01 功能坡）。
///
/// 背景：WebDAV 凭据现存本机 prefs 明文（见 webdav_credentials.dart
/// 头注释，安全等级明说不装）。接系统凭据库前先把接口与三态口径定死，
/// 后端选型（Windows Credential Manager 通用凭据 / DPAPI 加密文件 /
/// macOS Keychain / Linux libsecret）另行拍板——调研结论是这几条路的
/// 安全口径并不等价（例如常用插件的 Windows 实现是 DPAPI 文件、不在
/// Credential Manager 里），所以本文件只定抽象、不冒充已接任何后端，
/// 也不引入插件依赖。未接后端前，现有 prefs 明文口径与同意门文案
/// 一字不变。
///
/// 三态口径（调用方必须逐态处理，不许合并成 null 糊弄）：
/// - [VaultStatus.ok]：操作成功；load 时 value 为凭据载荷。
/// - [VaultStatus.notFound]：库可用但条目不存在（从未存过，或用户在
///   系统凭据管理器里手删了）。这是正常态，走重新输入，不报故障。
/// - [VaultStatus.unavailable]：库不可用或解密失败（无 keyring 守护
///   进程、未签名构建、非交互会话、换机拷贝数据目录等），reason 必填
///   且可直接给用户看。此态**不许静默回退明文**——静默回退等于安全
///   等级撒谎；降级只能由用户显式同意并同步改同意门文案。
///
/// 载荷口径：vault 只存不透明字符串，编码/解码归调用方（WebDAV 侧
/// 沿用现有 JSON 形状）。密码本体永不进日志/文档/异常文案，reason
/// 里也不许带载荷内容。
library;

/// 凭据库操作的三态结果，见文件头注释口径。
enum VaultStatus { ok, notFound, unavailable }

/// 一次 vault 操作的结果。失败不是异常：三态都是预期内状态，
/// 调用方按 [status] 分流；后端实现抛出的平台异常应在实现内
/// 映射成 [VaultStatus.unavailable]，不许穿透到调用方。
class VaultResult<T> {
  const VaultResult._(this.status, {this.value, this.reason});

  const VaultResult.ok([T? value]) : this._(VaultStatus.ok, value: value);

  const VaultResult.notFound() : this._(VaultStatus.notFound);

  const VaultResult.unavailable(String reason)
      : this._(VaultStatus.unavailable, reason: reason);

  final VaultStatus status;

  /// 仅 [VaultStatus.ok] 且操作有返回值时非空（load 的载荷）。
  final T? value;

  /// 仅 [VaultStatus.unavailable] 时非空，用户可读、不含凭据内容。
  final String? reason;

  bool get isOk => status == VaultStatus.ok;
}

/// 系统凭据库后端接口。每个平台一个实现，差异收在实现内，
/// 核心只认三态（与 cloud_availability.dart 的适配口径一致）。
abstract interface class CredentialVault {
  /// 后端真实名称，供设置页/同意门如实标注存放等级。
  /// 必须写实际后端（如「Windows DPAPI 加密文件」），
  /// 不许把 DPAPI 文件标成「系统钥匙串」之类拔高说法。
  String get backendLabel;

  /// 写入/覆盖 [sourceId] 的凭据载荷。
  Future<VaultResult<void>> save(String sourceId, String secret);

  /// 读取 [sourceId] 的凭据载荷；条目缺失返回 notFound，不是故障。
  Future<VaultResult<String>> load(String sourceId);

  /// 删除 [sourceId] 的凭据条目。条目本就不存在也算 ok
  /// （删除语义是「删完不在」，与移除存储源即撤凭据对齐）；
  /// 库不可用导致没删成必须返回 unavailable 明说，不许假装删了。
  Future<VaultResult<void>> remove(String sourceId);
}

/// 把旧 prefs 明文凭据迁进 [vault] 的固定顺序（调研草案 §3 口径）：
/// 读旧明文 → 写新库 → 回读校验逐字一致 → 才清旧明文。
///
/// 任一步失败都保留旧明文原样并返回该步结果——顺序错了会丢凭据，
/// 这是本函数存在的全部理由。没有旧明文（null/空）视为无事可迁，
/// 返回 ok 且不碰 vault。同意标记不在迁移范围：它不是凭据，
/// 迁移前后都留在 prefs（见 webdav_credentials.dart 的 consent 键）。
Future<VaultResult<void>> migrateLegacyCredential({
  required CredentialVault vault,
  required String sourceId,
  required String? Function() readLegacy,
  required void Function() clearLegacy,
}) async {
  final legacy = readLegacy();
  if (legacy == null || legacy.isEmpty) return const VaultResult.ok();

  final saved = await vault.save(sourceId, legacy);
  if (!saved.isOk) return saved;

  final readBack = await vault.load(sourceId);
  if (!readBack.isOk) {
    // 写进去了却读不回来：旧明文是唯一可靠副本，绝不清。
    return readBack.status == VaultStatus.notFound
        ? const VaultResult.unavailable('凭据写入系统库后回读不到条目，未迁移')
        : VaultResult.unavailable(readBack.reason ?? '凭据回读失败，未迁移');
  }
  if (readBack.value != legacy) {
    return const VaultResult.unavailable('凭据回读校验不一致，未迁移');
  }

  clearLegacy();
  return const VaultResult.ok();
}
