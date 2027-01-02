import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/thumbs.dart';

// 一屏批次里程碑账（THUMBSCREEN）的纯逻辑口径：假时钟推进，
// 落账行收集断言。不碰真文件、不起引擎，合成证据只证记账
// 口径，不冒充实机出图速度。
void main() {
  late List<String> lines;
  late int now;
  late ThumbScreenTrace trace;

  setUp(() {
    lines = <String>[];
    now = 100000;
    trace = ThumbScreenTrace(log: lines.add, nowMs: () => now);
  });

  test('首张真图与停稳补齐：deferred 不算上屏', () {
    final a = trace.join();
    now += 10;
    final b = trace.join();
    now += 10;
    final c = trace.join();
    expect(a, b);
    expect(b, c);
    now += 30;
    trace.done(a, 'deferred-paused');
    now += 70;
    trace.done(b, 'disk');
    now += 380;
    trace.done(c, 'cold');
    // 全终态但安静不够，不许提前报停稳。
    expect(trace.checkSettle(), isFalse);
    expect(lines, isEmpty);
    now += ThumbScreenTrace.settleQuietMs;
    expect(trace.checkSettle(), isTrue);
    expect(lines, hasLength(1));
    // 起点为批首请求（t=0）：首张真图 t=120，最后一张 t=500。
    expect(lines.single, contains('n=3 done=3'));
    expect(lines.single, contains('firstMs=120'));
    expect(lines.single, contains('settleMs=500'));
    expect(lines.single, contains('disk=1 cold=1'));
    expect(lines.single, contains('deferred=1'));
    expect(lines.single, contains('settled=1'));
  });

  test('未停稳被下一批顶掉：settled=0 落账，迟到终态不串账', () {
    final a = trace.join();
    trace.join();
    now += 50;
    trace.done(a, 'mem');
    // 间隔超过新批阈值且旧批未全终态：旧批明说被顶掉。
    now += ThumbScreenTrace.newBatchGapMs + 1;
    final next = trace.join();
    expect(next, isNot(a));
    expect(lines, hasLength(1));
    expect(lines.single, contains('cohort=$a'));
    expect(lines.single, contains('n=2 done=1'));
    expect(lines.single, contains('settled=0'));
    // 旧批迟到终态不许记进新批。
    trace.done(a, 'cold');
    trace.done(next, 'failed-cold');
    now += ThumbScreenTrace.settleQuietMs;
    expect(trace.checkSettle(), isTrue);
    expect(lines, hasLength(2));
    expect(lines.last, contains('cohort=$next'));
    expect(lines.last, contains('n=1 done=1'));
    expect(lines.last, contains('failed=1'));
    // 全失败批没有真图上屏，firstMs 保持 -1 不许造数。
    expect(lines.last, contains('firstMs=-1'));
  });

  test('已全终态的旧批在新批到来时按停稳结账', () {
    final a = trace.join();
    now += 40;
    trace.done(a, 'pending');
    now += ThumbScreenTrace.newBatchGapMs + 1;
    trace.join();
    expect(lines, hasLength(1));
    expect(lines.single, contains('pending=1'));
    expect(lines.single, contains('firstMs=40'));
    expect(lines.single, contains('settled=1'));
  });
}
