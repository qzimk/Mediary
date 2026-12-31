import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/imps/local_service.dart';

void main() {
  test('补算中横幅说清文件名层可用与云占位只记账', () {
    final s = LocalScanState.parse(
        '{"scanning":false,"phase":"done","files":100,"backfillPending":42,"cloudPlaceholders":7}');
    expect(s, isNotNull);
    expect(s!.summary, contains('文件名层可用'));
    expect(s.summary, contains('42'));
    expect(s.summary, contains('云占位 7'));
  });
}
