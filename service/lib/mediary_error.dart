// MED-IARY CONTRACT
// 职责：服务侧结构化错误码表与响应形状，与客户端 MediaryError 同构。
// 边界：只定义线上契约常量与载荷组装；路由与业务判断留在调用方。
// 红线：码表只增不改名；旧 `error` 字符串字段保留兼容旧客户端。
// 回归：dart analyze；dart test；改动码表必须同步客户端枚举与测试。
// END CONTRACT

/// 服务 API 结构化错误（0.4 迁移，2027-01-01）。
///
/// 为什么服务侧另有一份码表而不是共享代码：`service/` 与 `app/` 是
/// 两个独立 package，服务要能 `dart compile exe` 单独出二进制，
/// 不能反向依赖 Flutter 应用包。两边靠线上字符串契约对齐——
/// 本文件的常量值必须与客户端 `MediaryErrorCode.wire` 逐字一致，
/// 新增码两边同批追加，测试守这条（见 mediary_error_test.dart）。
///
/// 响应形状：`{error, code, message, retryable, details?}`。
/// `error` 是旧口径英文短串，保留给旧客户端与日志检索；
/// `code/message/retryable` 是新口径，客户端按码分流。
library;

/// 未知/内部错误。retryable 由调用方按场景定，不在此写死。
const String kErrorUnknown = 'unknown';

/// 文件已不存在（索引里有、磁盘上没了）。
const String kErrorFileMissing = 'file_missing';

/// 权限不足；「不在索引中」也归此码，details.reason 区分。
const String kErrorPermissionDenied = 'permission_denied';

/// 不支持的格式（扩展名不在白名单一类）。
const String kErrorUnsupportedFormat = 'unsupported_format';

/// 请求不合规（缺参数、盘符非法）：改请求才有用，不自动重试。
const String kErrorBadRequest = 'bad_request';

/// 方法不允许（只接受 POST 的接口被 GET 调用）：不自动重试。
const String kErrorMethodNotAllowed = 'method_not_allowed';

/// 全部已发布码（服务侧会发出的子集与客户端全表对齐校验用）。
/// 客户端还有 service_not_connected / decode_failed / timeout 与
/// 云端四码，服务侧不发出，但登记在此防止两边码表漂移时无人察觉。
const List<String> kAllErrorCodes = [
  'unknown',
  'file_missing',
  'service_not_connected',
  'decode_failed',
  'permission_denied',
  'timeout',
  'unsupported_format',
  'cloud_unavailable',
  'cloud_fetch_failed',
  'credential_expired',
  'rate_limited',
  'bad_request',
  'method_not_allowed',
];

/// 组装结构化错误载荷。纯函数，便于单测守形状。
Map<String, Object?> serviceErrorPayload({
  required String code,
  required String message,
  required String legacy,
  bool retryable = false,
  Map<String, Object?> details = const {},
  Map<String, Object?> extra = const {},
}) {
  return {
    ...extra,
    'error': legacy,
    'code': code,
    'message': message,
    'retryable': retryable,
    if (details.isNotEmpty) 'details': details,
  };
}
