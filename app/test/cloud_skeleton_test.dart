import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/core/cloud/cloud_availability.dart';
import 'package:mediary/src/core/cloud/cloud_provider.dart';
import 'package:mediary/src/core/errors/mediary_error.dart';

void main() {
  group('结构化错误', () {
    test('JSON 往返保码/文案/retryable/details', () {
      const e = MediaryError(
        code: MediaryErrorCode.rateLimited,
        message: '远端限流，稍后重试',
        retryable: true,
        details: {'httpStatus': 429},
      );
      final back = MediaryError.fromJson(e.toJson());
      expect(back.code, MediaryErrorCode.rateLimited);
      expect(back.message, '远端限流，稍后重试');
      expect(back.retryable, isTrue);
      expect(back.details['httpStatus'], 429);
    });

    test('未知码落 unknown，不崩、不冒充已知码', () {
      final e = MediaryError.fromJson(
          {'code': 'future_code', 'message': 'x', 'retryable': false});
      expect(e.code, MediaryErrorCode.unknown);
    });

    test('码表 wire 值唯一（跨进程契约不撞）', () {
      final wires = MediaryErrorCode.values.map((c) => c.wire).toSet();
      expect(wires.length, MediaryErrorCode.values.length);
    });
  });

  group('云端五态', () {
    test('只有 local 可无拉取读；placeholder 打开须明示拉取', () {
      for (final s in CloudState.values) {
        final a = CloudAvailability(state: s);
        expect(a.readableWithoutFetch, s == CloudState.local,
            reason: '$s');
        expect(a.openNeedsFetch, s == CloudState.placeholder,
            reason: '$s');
      }
    });

    test('pinned/conflict/onlyCopy 是正交标记不改状态', () {
      const a = CloudAvailability(
        state: CloudState.local,
        pinned: true,
        conflictCopy: true,
      );
      expect(a.state, CloudState.local);
      expect(a.readableWithoutFetch, isTrue);
    });
  });

  group('未接通 provider', () {
    test('能力全无，操作抛 cloud_unavailable 不返回空页', () async {
      const p = UnconnectedCloudProvider(CloudForm.downloaderApi);
      expect(p.capabilities.canEnumerate, isFalse);
      await expectLater(
        p.listPage('root'),
        throwsA(isA<MediaryError>().having(
            (e) => e.code, 'code', MediaryErrorCode.cloudUnavailable)),
      );
      await expectLater(
        p.availabilityOf('x'),
        throwsA(isA<MediaryError>()),
      );
    });
  });
}
