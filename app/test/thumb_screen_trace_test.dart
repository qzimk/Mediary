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

  test('切页动作是起点：actionLag 与首张/停稳分开记，路径不进日志', () {
    trace.notePageAction(r'path:C:/Users/someone/Pictures');
    // 动作后 250ms 批首请求才到（数据/构视图等待），
    // 首张真图在动作后 400ms、最后一张 900ms。
    now += 250;
    final a = trace.join();
    trace.join();
    now += 150;
    trace.done(a, 'disk');
    now += 500;
    trace.done(a, 'cold');
    now += ThumbScreenTrace.settleQuietMs;
    expect(trace.checkSettle(), isTrue);
    expect(lines.single, contains('origin=page'));
    expect(lines.single, contains('pageKind=path'));
    expect(lines.single, isNot(contains('someone')));
    expect(lines.single, contains('actionLagMs=250'));
    expect(lines.single, contains('firstMs=400'));
    expect(lines.single, contains('settleMs=900'));
    expect(lines.single, contains('settled=1'));
  });

  test('切页先结旧批：未完 settled=0，新批认新动作不串账', () {
    final old = trace.join();
    trace.join();
    now += 100;
    trace.done(old, 'mem');
    // 旧批还有一张未终态就切页：旧批立刻落账明说未停稳。
    trace.notePageAction('center:visual');
    expect(lines, hasLength(1));
    expect(lines.single, contains('cohort=$old'));
    expect(lines.single, contains('origin=batch'));
    expect(lines.single, contains('settled=0'));
    // 新页请求 80ms 后到，认新动作；旧批迟到终态不串入。
    now += 80;
    final next = trace.join();
    trace.done(old, 'cold');
    now += 120;
    trace.done(next, 'cold');
    now += ThumbScreenTrace.settleQuietMs;
    expect(trace.checkSettle(), isTrue);
    expect(lines, hasLength(2));
    expect(lines.last, contains('n=1 done=1'));
    expect(lines.last, contains('origin=page'));
    expect(lines.last, contains('pageKind=center'));
    expect(lines.last, contains('actionLagMs=80'));
    expect(lines.last, contains('firstMs=200'));
  });

  test('动作过期不认亲、连切只认最后一页', () {
    trace.notePageAction('settings');
    now += ThumbScreenTrace.pageActionWindowMs + 1;
    final stale = trace.join();
    trace.done(stale, 'mem');
    now += ThumbScreenTrace.settleQuietMs;
    expect(trace.checkSettle(), isTrue);
    expect(lines.single, contains('origin=batch'));
    expect(lines.single, contains('pageKind=-'));
    expect(lines.single, contains('actionLagMs=-1'));
    expect(lines.single, contains('firstMs=0'));

    // 连切两页、第一页没发出网格请求：只认最后一页，
    // 且不为第一页造空批。
    trace.notePageAction('all');
    now += 30;
    trace.notePageAction('col:abc');
    now += 70;
    final a = trace.join();
    trace.done(a, 'pending');
    now += ThumbScreenTrace.settleQuietMs;
    expect(trace.checkSettle(), isTrue);
    expect(lines, hasLength(2));
    expect(lines.last, contains('pageKind=col'));
    expect(lines.last, contains('actionLagMs=70'));
    expect(lines.last, contains('firstMs=70'));
  });

  test('视口全部上屏：只认冻结分母，预取带先完成不冒充', () {
    // 严格视口 2 张（a/b），预取带另有 1 张（tail）。
    trace.noteViewport(<String>{'a', 'b'});
    final id = trace.join();
    trace.join();
    trace.join();
    now += 50;
    trace.done(id, 'cold', 'tail');
    now += 50;
    trace.done(id, 'disk', 'a');
    // b 先 deferred：视口没齐，vpMs 不许记。
    trace.done(id, 'deferred-paused', 'b');
    now += ThumbScreenTrace.settleQuietMs;
    expect(trace.checkSettle(), isTrue);
    expect(lines.single, contains('vp=2 vpDone=1'));
    expect(lines.single, contains('vpMs=-1'));
    expect(lines.single, isNot(contains('tail')));
  });

  test('视口集齐记 vpMs；无视口报告 vp=-1 不拿 n 冒充', () {
    trace.noteViewport(<String>{'a', 'b'});
    final id = trace.join();
    trace.join();
    now += 120;
    trace.done(id, 'mem', 'a');
    now += 180;
    trace.done(id, 'cold', 'b');
    now += ThumbScreenTrace.settleQuietMs;
    expect(trace.checkSettle(), isTrue);
    expect(lines.single, contains('vp=2 vpDone=2'));
    expect(lines.single, contains('vpMs=300'));

    // 新账从未收到视口报告：分母明说 -1。
    final bare = ThumbScreenTrace(log: lines.add, nowMs: () => now);
    final b = bare.join();
    bare.done(b, 'mem', 'x');
    now += ThumbScreenTrace.settleQuietMs;
    expect(bare.checkSettle(), isTrue);
    expect(lines.last, contains('vp=-1 vpDone=0'));
    expect(lines.last, contains('vpMs=-1'));
  });
}
