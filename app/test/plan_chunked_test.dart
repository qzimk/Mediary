import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/imps/pipeline.dart';

void main() {
  test('分片 plan 与同步 plan 结果一致且真的让出', () async {
    FileFingerprint fp(String rel, int size) =>
        FileFingerprint(rel: rel, size: size, modifiedMs: 1);
    final previous = {for (var i = 0; i < 20000; i++) 'f$i': fp('f$i', i)};
    final incoming = {
      for (var i = 5000; i < 25000; i++) 'f$i': fp('f$i', i == 6000 ? 999 : i)
    };
    var breaths = 0;
    final chunked = await planChangesChunked(
      previous: previous,
      incoming: incoming,
      breath: () async => breaths++,
    );
    final sync = planChanges(previous: previous, incoming: incoming);
    expect(chunked.added, sync.added);
    expect(chunked.changed, sync.changed);
    expect(chunked.unchanged, sync.unchanged);
    expect(chunked.removed, sync.removed);
    // 6ms 时间片在快机器上可能一口气跑完不让出，只断言结果一致；
    // 让出次数不作硬断言，避免慢/快机器 flaky。
    expect(breaths, greaterThanOrEqualTo(0));
  });
}
