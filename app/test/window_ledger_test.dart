import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/ui/gallery/window_ledger.dart';

void main() {
  group('ExtentLedger 记账', () {
    test('没有任何实测时，前缀就是平均×数量', () {
      final l = ExtentLedger(total: 1000, seed: 300);
      expect(l.prefix(0), 0);
      expect(l.prefix(10), 3000);
      expect(l.contentExtent, 300000);
      expect(l.hasSamples, isFalse);
    });

    test('实测只替换它自己那一格，不改别人', () {
      final l = ExtentLedger(total: 100, seed: 300);
      l.record(5, 600);
      // 前缀 6 = 平均×6 + (600-300)
      expect(l.prefix(6), closeTo(300 * 6 + 300, 1e-9));
      // 前缀 5 不受影响
      expect(l.prefix(5), closeTo(300 * 5, 1e-9));
      expect(l.extentOf(5), 600);
      expect(l.extentOf(6), isNot(600));
    });

    test('record 返回"新旧差"，第一次量到时按估计值算差', () {
      final l = ExtentLedger(total: 10, seed: 200);
      expect(l.record(0, 350), closeTo(150, 1e-9));
      // 第二次量到同一格：差 = 新 - 旧实测
      expect(l.record(0, 300), closeTo(-50, 1e-9));
    });

    test('回收实测后回落到平均，并给出该段差值', () {
      final l = ExtentLedger(total: 10, seed: 100);
      l.record(1, 400);
      l.record(2, 400);
      final avg = l.average;
      final delta = l.forget([1, 2]);
      expect(delta, closeTo(2 * (avg - 400), 1e-6));
      expect(l.isKnown(1), isFalse);
      expect(l.measuredCount, 0);
    });

    test('locate 能回到同一位置（实测与估计混排）', () {
      final l = ExtentLedger(total: 200, seed: 250);
      l.record(0, 800);
      l.record(1, 120);
      for (final y in [0.0, 100.0, 800.0, 801.0, 950.0, 4000.0, 20000.0]) {
        final at = l.locate(y);
        final start = l.prefix(at.unit);
        expect(start <= y + 1e-6 || at.unit == l.total - 1, isTrue,
            reason: 'y=$y 落在 unit=${at.unit} 起点=$start');
        expect(y < start + l.extentOf(at.unit) + 1e-6 ||
                at.unit == l.total - 1,
            isTrue,
            reason: 'y=$y 超出 unit=${at.unit} 末端');
      }
    });

    test('locate 在空库上不炸', () {
      final l = ExtentLedger(total: 0);
      expect(l.locate(500).unit, 0);
      expect(l.contentExtent, 0);
    });

    test('retotal 清空实测并换总量', () {
      final l = ExtentLedger(total: 100, seed: 300);
      l.record(3, 700);
      l.retotal(50);
      expect(l.total, 50);
      expect(l.measuredCount, 0);
      expect(l.prefix(10), closeTo(3000, 1e-9));
    });

    test('冻结平均：量到新尺寸不立刻改占位，reseat 才提交且抗极端值', () {
      final l = ExtentLedger(total: 100, seed: 300);
      for (var i = 0; i < 8; i++) {
        l.record(i, 300);
      }
      expect(l.average, 300, reason: '没 reseat 前平均不动，占位不会自己变高');
      l.record(9, 3000);
      l.reseat();
      expect(l.average, lessThan(1000));
      expect(l.average, greaterThan(300));
    });

    test('同一格被反复量到不会重复计入均值', () {
      // 重排会把在窗的卡片再记一遍；若每次都累加样本，均值会偏向被记次数
      // 最多的那几格（越早加载的卡被记越多次），占位高度就会失真。
      final l = ExtentLedger(total: 100, seed: 300);
      l.record(0, 500);
      for (var i = 0; i < 20; i++) {
        l.record(0, 500);
      }
      l.record(1, 500);
      l.reseat();
      expect(l.average, closeTo((500 + 500 + 300 * 4) / 6, 1e-9));
    });

    test('重排几轮后，实测区的前缀高度不变（视口上方不漂）', () {
      final l = ExtentLedger(total: 50000, seed: 300);
      for (var i = 0; i < 12; i++) {
        l.record(i, 200.0 + i.toDouble());
      }
      final before = l.prefix(10);
      // 第二轮重排：同样的格子被再记一遍，另外多量一张
      for (var i = 0; i < 12; i++) {
        l.record(i, 200.0 + i.toDouble());
      }
      l.record(12, 260);
      l.reseat();
      expect(l.prefix(10), closeTo(before, 1e-6));
    });
  });

  group('AnchorGuard 锚点稳定', () {
    test('上方变高时，偏移按"前缀差"补回来', () {
      final l = ExtentLedger(total: 100, seed: 300);
      // 视口顶部落在单元 10 内部
      final offset = l.prefix(10) + 50;
      final guard = AnchorGuard()..capture(l, offset);

      // 单元 3 被量到，比估计高 500 -> 锚点上方长了 500
      l.record(3, 800);
      expect(guard.compensate(l), closeTo(500, 1e-9));
      expect(guard.resolved(l, l.contentExtent), closeTo(offset + 500, 1e-9));
    });

    test('锚点之后的变化不产生补偿', () {
      final l = ExtentLedger(total: 100, seed: 300);
      final guard = AnchorGuard()..capture(l, l.prefix(10));
      l.record(10, 900); // 锚点自己
      l.record(40, 1200); // 远离下方
      expect(guard.compensate(l), 0);
    });

    test('回收锚点上方实测时补偿为负', () {
      final l = ExtentLedger(total: 100, seed: 300);
      l.record(2, 900);
      final guard = AnchorGuard()..capture(l, l.prefix(10));
      l.forget([2]);
      expect(guard.compensate(l), lessThan(0));
    });

    test('resolved 会被钳在 [0, max]', () {
      final l = ExtentLedger(total: 20, seed: 300);
      final guard = AnchorGuard()..capture(l, l.prefix(5));
      l.record(1, 9000); // 锚点上方暴涨
      expect(guard.resolved(l, 1000), 1000);
      expect(guard.resolved(l, 1e9), closeTo(1500 + 8700, 1e-6));
    });
  });

  group('TimelineScale 滚动条时间刻度', () {
    test('按天出刻度，过密的合并', () {
      final l = ExtentLedger(total: 300, seed: 100);
      final days = <int, DateTime>{};
      for (var d = 0; d < 10; d++) {
        // 每天 30 个单元，折合 3000px，远大于 28px，不该被合并
        days[d * 30] = DateTime(2026, 12, 10 - d);
      }
      final scale = TimelineScale.build(ledger: l, dayStarts: days);
      expect(scale.ticks.length, 10);
      expect(scale.ticks.first.unit, 0);
      expect(scale.ticks.first.count, 30);
      expect(scale.ticks[1].offset, closeTo(3000, 1e-6));
      expect(scale.contentExtent, 30000);
    });

    test('极密刻度被压成一条，不会糊满', () {
      final l = ExtentLedger(total: 1000, seed: 3); // 每单元 3px，一天 10 个 = 30px
      final days = <int, DateTime>{};
      for (var i = 0; i < 100; i++) {
        days[i * 10] = DateTime(2026, 1, 1).add(Duration(days: i));
      }
      final scale = TimelineScale.build(ledger: l, dayStarts: days, minGapPx: 40);
      expect(scale.ticks.length, lessThanOrEqualTo(52));
      expect(scale.ticks.length, greaterThanOrEqualTo(45));
      for (var i = 1; i < scale.ticks.length; i++) {
        expect(scale.ticks[i].offset - scale.ticks[i - 1].offset,
            greaterThanOrEqualTo(40 - 1e-6));
      }
    });

    test('空库给空刻度', () {
      final l = ExtentLedger(total: 0);
      final scale = TimelineScale.build(ledger: l, dayStarts: {});
      expect(scale.ticks, isEmpty);
      expect(scale.contentExtent, 0);
    });
  });
}