// MED-IARY CONTRACT
// 职责：维护 mediary_error.dart 已声明的公开接口及其现有单一职责。
// 边界：只修改本文件职责内逻辑；跨文件行为变化须同步调用方、实现与测试。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 结构化错误（0.4，2026-12-28 业主定排进 0.4）。
///
/// 全 app 错误统一 `{code, message, retryable}`，不再靠字符串/空态猜：
/// 客户端按 [MediaryErrorCode] 决定提示文案与可用操作（清出队列、连接
/// 服务、换打开方式…），[MediaryError.retryable] 决定自动重试还是停。
/// 影幕/卡片/队列/设置共用同一套码表；服务 API 与云端 provider 都抛
/// 这一型，为以后接入 AI 复用同一错误面。
///
/// 码表只增不改名：已发布的 code 字符串是跨进程/跨版本契约，改名等于
/// 让旧服务/旧存档的错误变 unknown。新增码往后加，语义相近也不要复用
/// 旧码凑数——UI 按码分流，复用会把两种恢复动作混成一种。
library;

import 'dart:convert';

/// 错误码固定枚举。字符串值即线上契约（JSON `code` 字段）。
enum MediaryErrorCode {
  unknown('unknown'),
  fileMissing('file_missing'),
  serviceNotConnected('service_not_connected'),
  decodeFailed('decode_failed'),
  permissionDenied('permission_denied'),
  timeout('timeout'),
  unsupportedFormat('unsupported_format'),

  /// 云端源未接通/未登录/客户端未运行：不是文件坏了，是源不可用。
  cloudUnavailable('cloud_unavailable'),

  /// 打开占位文件需先从云端拉取，拉取失败或被取消。
  cloudFetchFailed('cloud_fetch_failed'),

  /// 凭据失效（token 过期/被撤销），需用户重新授权，不自动重试。
  credentialExpired('credential_expired'),

  /// 远端限流（429 一类）：可重试，但必须退避，不许紧循环。
  rateLimited('rate_limited'),

  /// 请求本身不合规（缺参数、盘符非法、扩展名不支持一类）：
  /// 改请求才有用，自动重试只会再失败一次（2027-01-01 服务 API
  /// 结构化错误迁移时追加，码表只增不改名）。
  badRequest('bad_request'),

  /// 方法不允许（如只接受 POST 的接口被 GET 调用）：同上，
  /// 换方法才有用，不自动重试（2027-01-01 追加）。
  methodNotAllowed('method_not_allowed');

  const MediaryErrorCode(this.wire);

  final String wire;

  static MediaryErrorCode fromWire(Object? raw) {
    for (final c in values) {
      if (c.wire == raw) return c;
    }
    return unknown;
  }
}

/// 一次失败的结构化表示。抛它、传它、存它都是同一个形状。
class MediaryError implements Exception {
  const MediaryError({
    required this.code,
    required this.message,
    this.retryable = false,
    this.details = const {},
  });

  final MediaryErrorCode code;

  /// 给人看的一句话（中文，可直接上 UI）；不许塞堆栈/路径全集。
  final String message;

  /// true = 自动重试有意义（超时、限流、服务未连接）；
  /// false = 重试只会再失败一次（文件丢失、权限、凭据失效）。
  final bool retryable;

  /// 机器可读的补充（源 id、HTTP 状态等），UI 不直接展示原文。
  final Map<String, Object?> details;

  Map<String, Object?> toJson() => {
        'code': code.wire,
        'message': message,
        'retryable': retryable,
        if (details.isNotEmpty) 'details': details,
      };

  static MediaryError fromJson(Map map) {
    final rawDetails = map['details'];
    return MediaryError(
      code: MediaryErrorCode.fromWire(map['code']),
      message: '${map['message'] ?? '未知错误'}',
      retryable: map['retryable'] == true,
      details: rawDetails is Map
          ? rawDetails.map((k, v) => MapEntry('$k', v))
          : const {},
    );
  }

  /// 解析索引服务错误响应（0.4 迁移，2027-01-01）：新形状
  /// `{code, message, retryable, details}` 直接成型；旧服务只有
  /// `{error: '...'}` 时按 HTTP 状态码兜底映射，旧字符串保存在
  /// details.legacy，信息只加不减。无法解析回 unknown，
  /// 5xx 标 retryable（服务侧内部错误重试可能恢复）。
  static MediaryError fromServiceResponse(int status, String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map && decoded['code'] is String) {
        return MediaryError.fromJson(decoded);
      }
      if (decoded is Map && decoded['error'] is String) {
        return MediaryError(
          code: switch (status) {
            400 => MediaryErrorCode.badRequest,
            403 => MediaryErrorCode.permissionDenied,
            404 => MediaryErrorCode.fileMissing,
            405 => MediaryErrorCode.methodNotAllowed,
            _ => MediaryErrorCode.unknown,
          },
          message: '${decoded['error']}',
          retryable: status >= 500,
          details: {'legacy': decoded['error'], 'status': status},
        );
      }
    } catch (_) {}
    return MediaryError(
      code: MediaryErrorCode.unknown,
      message: '索引服务返回了无法解析的错误',
      retryable: status >= 500,
      details: {'status': status},
    );
  }

  @override
  String toString() => 'MediaryError(${code.wire}, retryable=$retryable): '
      '$message';
}
