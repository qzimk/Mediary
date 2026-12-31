// 页内缩放准确性：锚点下内容点缩放前后不漂移（误差 <1px，
// 实测应接近浮点零），滚轮步进灵敏度钉数字，平移不飞出。
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/ui/page_zoom.dart';

void main() {
  test('锚点缩放：光标下内容点误差 <1px（多锚点多倍率）', () {
    const viewport = Size(1000, 700);
    const fit = Size(800, 450);
    var worst = 0.0;
    for (final anchor in [
      const Offset(500, 350),
      const Offset(200, 150),
      const Offset(850, 600),
      const Offset(120, 640),
    ]) {
      for (final k in [1.21, 2.0, 0.83, 3.7]) {
        // 起点：适配居中。
        final offset = Offset((viewport.width - fit.width) / 2,
            (viewport.height - fit.height) / 2);
        // 锚点下的内容坐标（适配尺寸空间）。
        final contentBefore = anchor - offset;
        final newOffset =
            zoomAnchorOffset(offset: offset, anchor: anchor, k: k);
        // 缩放后同一内容点回到视口的位置。
        final back = newOffset + contentBefore * k;
        final err = (back - anchor).distance;
        if (err > worst) worst = err;
        expect(err, lessThan(1.0), reason: 'anchor=$anchor k=$k err=$err');
      }
    }
    // 往返缩放回原位不漂移。
    const offset = Offset(100, 125);
    const anchor = Offset(430, 300);
    final zoomed = zoomAnchorOffset(offset: offset, anchor: anchor, k: 2.4);
    final back = zoomAnchorOffset(offset: zoomed, anchor: anchor, k: 1 / 2.4);
    expect((back - offset).distance, lessThan(1.0));
    // ignore: avoid_print
    print('anchor worst err px: $worst');
  });

  test('滚轮步进：一格 120 约 1.21 倍、53 约 1.09 倍（旧 1.30 太跳）', () {
    expect(wheelZoomFactor(-120), closeTo(1.212, 0.01));
    expect(wheelZoomFactor(120), closeTo(0.825, 0.01));
    expect(wheelZoomFactor(-53), closeTo(1.089, 0.01));
    // 触控板小步进近线性跟手。
    expect(wheelZoomFactor(-10), closeTo(1.016, 0.005));
    // 往返互逆。
    expect(wheelZoomFactor(-120) * wheelZoomFactor(120), closeTo(1, 1e-9));
  });

  test('平移夹取：放大后边缘不越界，适配时居中', () {
    const viewport = Size(1000, 700);
    const scaled = Size(1600, 900);
    final clamped = clampPageOffset(
        offset: const Offset(300, -500), viewport: viewport, scaled: scaled);
    expect(clamped, const Offset(0, -200));
    final centered = clampPageOffset(
        offset: const Offset(0, 0),
        viewport: viewport,
        scaled: const Size(800, 450));
    expect(centered, const Offset(100, 125));
  });

  test('整页适配：16:9 与 A4 都完整塞进窗口', () {
    const viewport = Size(1000, 652);
    final slide = fitPageSize(viewport: viewport, ratio: 9 / 16);
    expect(slide.width, lessThanOrEqualTo(viewport.width - 64));
    expect(slide.height, lessThanOrEqualTo(viewport.height - 32));
    final a4 = fitPageSize(viewport: viewport, ratio: 1.414);
    expect(a4.height, closeTo(viewport.height - 32, 0.01));
    expect(a4.width, lessThan(viewport.width));
  });
}
