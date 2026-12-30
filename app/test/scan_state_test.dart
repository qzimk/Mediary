import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/imps/local_service.dart';

LocalScanState st(
        {int run = 1,
        int found = 0,
        String phase = 'scanning',
        List<String> queued = const []}) =>
    LocalScanState(
        scanning: phase == 'scanning',
        files: 80000 + found,
        dirs: 0,
        current: 'C:/x/a.jpg',
        drive: 'C',
        phase: phase,
        runId: run,
        found: found,
        queuedDrives: queued);

void main() {
  test('横幅显示本轮 found 不显示 preserved 总数', () {
    expect(st(found: 123).summary, contains('本轮已找到 123 个'));
    expect(st(found: 123).summary, isNot(contains('80123')));
  });
  test('同 runId 计数只增不减，新 runId 才归零', () {
    final g = ScanProgressGuard();
    expect(g.apply(st(found: 80000)).found, 80000);
    expect(g.apply(st(found: 79000)).found, 80000);
    expect(g.apply(st(run: 2, found: 10)).found, 10);
  });
  test('终态与排队判定', () {
    expect(st(phase: 'done').isTerminal, isTrue);
    expect(st(phase: 'finalizing').isTerminal, isFalse);
    expect(st(queued: ['D']).summary, contains('D 盘排队'));
  });
  test('解析新字段，老服务缺字段兜底', () {
    final a = LocalScanState.parse(jsonEncode({
      'scanning': true,
      'files': 9,
      'phase': 'scanning',
      'runId': 3,
      'found': 7,
      'queuedDrives': ['D'],
    }))!;
    expect(a.found, 7);
    expect(a.queuedDrives, ['D']);
    final b = LocalScanState.parse('{"scanning":false,"files":9}')!;
    expect(b.isTerminal, isTrue);
  });
}
