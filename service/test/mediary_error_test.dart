import 'package:mediary_service/mediary_error.dart';
import 'package:test/test.dart';

void main() {
  group('serviceErrorPayload', () {
    test('新形状与旧 error 字段并存', () {
      final p = serviceErrorPayload(
        code: kErrorFileMissing,
        message: '文件已不存在',
        legacy: 'file missing',
      );
      expect(p['error'], 'file missing');
      expect(p['code'], 'file_missing');
      expect(p['message'], '文件已不存在');
      expect(p['retryable'], false);
      expect(p.containsKey('details'), false);
    });

    test('details 与 extra 原样保留', () {
      final p = serviceErrorPayload(
        code: kErrorPermissionDenied,
        message: '该文件不在索引中',
        legacy: 'not indexed',
        details: {'reason': 'not_indexed'},
        extra: {'ok': false},
      );
      expect(p['ok'], false);
      expect((p['details'] as Map)['reason'], 'not_indexed');
    });

    test('码表只增不改名：已发布码都在', () {
      for (final code in [
        'unknown',
        'file_missing',
        'permission_denied',
        'unsupported_format',
        'bad_request',
        'method_not_allowed',
      ]) {
        expect(kAllErrorCodes, contains(code), reason: code);
      }
      expect(kAllErrorCodes.toSet().length, kAllErrorCodes.length);
    });
  });
}
