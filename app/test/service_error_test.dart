import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/core/errors/mediary_error.dart';


void main() {
  group('MediaryError.fromServiceResponse', () {
    test('新形状直接成型', () {
      final e = MediaryError.fromServiceResponse(
        404,
        '{"error":"file missing","code":"file_missing",'
        '"message":"文件已不存在","retryable":false}',
      );
      expect(e.code, MediaryErrorCode.fileMissing);
      expect(e.message, '文件已不存在');
      expect(e.retryable, false);
    });

    test('旧形状按状态码兜底，旧字符串保存在 details', () {
      final e = MediaryError.fromServiceResponse(
          403, '{"error":"not indexed"}');
      expect(e.code, MediaryErrorCode.permissionDenied);
      expect(e.details['legacy'], 'not indexed');
    });

    test('无法解析时回 unknown 且 5xx 可重试', () {
      final e = MediaryError.fromServiceResponse(500, 'not json');
      expect(e.code, MediaryErrorCode.unknown);
      expect(e.retryable, true);
    });

    test('新码 wire 值与服务侧常量一致', () {
      expect(MediaryErrorCode.badRequest.wire, 'bad_request');
      expect(MediaryErrorCode.methodNotAllowed.wire, 'method_not_allowed');
    });
  });
}
