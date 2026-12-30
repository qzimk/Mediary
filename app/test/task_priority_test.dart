import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/perf/tasks.dart';
import 'package:mediary/src/thumbs.dart';

void main() {
  test('交互期 visible / bulk 不得新开，交互结束后自动放行', () async {
    final scheduler = TaskScheduler.instance;
    scheduler.noteInteraction(grace: const Duration(milliseconds: 40));
    expect(scheduler.interacting, isTrue);
    expect(scheduler.limitOf(TaskTier.visible), 0);
    expect(scheduler.limitOf(TaskTier.bulk), 0);

    final started = <String>[];
    final visible = scheduler.visible(() async {
      started.add('visible');
      return 1;
    });
    final bulk = scheduler.bulk(() async {
      started.add('bulk');
      return 2;
    });

    await Future<void>.delayed(const Duration(milliseconds: 15));
    expect(started, isEmpty, reason: '手还在动的时候，卡片解码与后台重活都不该新开');

    expect(await visible, 1);
    expect(await bulk, 2);
    expect(started, containsAll(<String>['visible', 'bulk']));
    expect(scheduler.interacting, isFalse);
  });

  test('交互期视口预取仍放行，但不占在屏卡片的名额', () async {
    final scheduler = TaskScheduler.instance;
    scheduler.noteInteraction(grace: const Duration(milliseconds: 40));
    expect(scheduler.interacting, isTrue);
    expect(scheduler.limitOf(TaskTier.prefetch), greaterThan(0));
    expect(scheduler.limitOf(TaskTier.visible), 0);

    final started = <String>[];
    final prefetch = scheduler.run(TaskTier.prefetch, () async {
      started.add('prefetch');
      return 3;
    });
    await Future<void>.delayed(const Duration(milliseconds: 15));
    expect(started, <String>['prefetch'], reason: '预取存在的意义就是手还在滚时先把邻域解好');
    expect(await prefetch, 3);
    // 这两个用例共用单例，收尾等交互窗口过期，别把余温带进下一个用例。
    await Future<void>.delayed(const Duration(milliseconds: 60));
  });

  test('可见区排队时预取不开新活，可见区先跑', () async {
    final scheduler = TaskScheduler.instance;
    await Future<void>.delayed(const Duration(milliseconds: 80));
    final started = <String>[];
    // 先塞满 visible 并发，再排一个 visible，预取应被压住。
    final blockers = <Future<int>>[
      for (var i = 0; i < scheduler.limits[TaskTier.visible]!; i++)
        scheduler.visible(() async {
          await Future<void>.delayed(const Duration(milliseconds: 60));
          return i;
        }),
    ];
    final visible = scheduler.visible(() async {
      started.add('visible');
      return 1;
    });
    final prefetch = scheduler.run(TaskTier.prefetch, () async {
      started.add('prefetch');
      return 2;
    });
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(started, isEmpty,
        reason: '可见区还在排队，预取不许抢 CPU/PixelGate');
    expect(await visible, 1);
    expect(await prefetch, 2);
    expect(started.first, 'visible');
    await Future.wait(blockers);
  });

  testWidgets('松手冷却：连续拖拽的间隙里不立刻挂回真卡', (tester) async {
    // 先让交互窗口过期，避免上一个用例的余温影响这里。
    await tester.pump(const Duration(milliseconds: 300));
    ThumbEngine.beginScrub();
    expect(ThumbEngine.scrubSignal.value, isTrue);

    ThumbEngine.endScrubSoon();
    expect(ThumbEngine.scrubSignal.value, isTrue,
        reason: '松手后先进入冷却，下一次拖动可以直接续上');

    await tester.pump(const Duration(milliseconds: 260));
    expect(ThumbEngine.scrubSignal.value, isFalse);
  });
}
