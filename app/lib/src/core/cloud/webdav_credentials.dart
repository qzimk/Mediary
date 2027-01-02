// MED-IARY CONTRACT
// 职责：维护 webdav_credentials.dart 已声明的公开接口及其现有单一职责。
// 边界：只修改本文件职责内逻辑；跨文件行为变化须同步调用方、实现与测试。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// WebDAV 凭据存放（BYOK）：用户自备服务器与账号，Mediary 不经手、
/// 不中转，请求从本机直达用户填的服务器。
///
/// 安全等级（首版，明说不装）：存本机既有 prefs 机制（桌面
/// `%APPDATA%\Mediary\prefs.json` / `~/.config/Mediary/prefs.json`，
/// 见 plat/dom_io.dart），JSON 明文——同一系统用户可读，与浏览器
/// localStorage 同级。**不是**系统钥匙串级。待办：接 Windows
/// Credential Manager / macOS Keychain / libsecret 后迁移，届时
/// prefs 里只留引用。同意门文案必须把这一条讲给用户（阻挡层口径），
/// 密码永不进日志/文档/异常文案。
///
/// 2027-01-01 补记：系统凭据库抽象已落 credential_vault.dart
/// （三态接口 + 迁移顺序），但后端未接、选型未拍板；接通前
/// 本文件仍是唯一实际存放路径，上面明文口径不变。
library;

import 'dart:convert';

import '../../plat/dom.dart';
import 'webdav_provider.dart';

typedef PrefsGet = String? Function(String key);
typedef PrefsSet = void Function(String key, String value);

class WebDavCredentialStore {
  WebDavCredentialStore({PrefsGet? get, PrefsSet? set})
      : _get = get ?? lsGet,
        _set = set ?? lsSet;

  final PrefsGet _get;
  final PrefsSet _set;

  static String keyFor(String sourceId) => 'mediary.webdav.cred.$sourceId';
  static String consentKeyFor(String sourceId) =>
      'mediary.webdav.consent.$sourceId';

  void save(String sourceId, WebDavConfig config) {
    _set(
      keyFor(sourceId),
      jsonEncode({
        'baseUrl': config.baseUrl,
        'username': config.username,
        'password': config.password,
      }),
    );
  }

  WebDavConfig? load(String sourceId) {
    final raw = _get(keyFor(sourceId));
    if (raw == null || raw.isEmpty) return null;
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final config = WebDavConfig(
        baseUrl: '${map['baseUrl'] ?? ''}',
        username: '${map['username'] ?? ''}',
        password: '${map['password'] ?? ''}',
      );
      return config.isValid ? config : null;
    } catch (_) {
      return null;
    }
  }

  void remove(String sourceId) {
    _set(keyFor(sourceId), '');
    _set(consentKeyFor(sourceId), '');
  }

  /// 联网同意门：用户勾选同意才为 true，未同意永不发起连接。
  bool hasConsent(String sourceId) => _get(consentKeyFor(sourceId)) == '1';

  void setConsent(String sourceId, bool agreed) =>
      _set(consentKeyFor(sourceId), agreed ? '1' : '');
}
