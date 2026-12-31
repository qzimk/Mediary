import 'package:flutter_test/flutter_test.dart';

/// 慢出图窗口变体合成模型：N 张整屏唤醒，按时间闸放行，光栅串行
/// 服务每张 svc ms。量完成时间与最大积压等待。云端测不了真光栅，
/// 这是同口径相对对比，实机数字以用户手测为准。
({int done, int maxWait}) sim({
  int n = 40,
  required int svc,
  required int window,
  int slowGap = 96,
  int fastGap = 20,
}) {
  var t = 0, rasterFree = 0, maxWait = 0, done = 0;
  for (var i = 0; i < n; i++) {
    if (i > 0) t += t < window ? slowGap : fastGap;
    final start = t > rasterFree ? t : rasterFree;
    if (start - t > maxWait) maxWait = start - t;
    rasterFree = start + svc;
    done = rasterFree;
  }
  return (done: done, maxWait: maxWait);
}

void main() {
  test('慢窗500 vs 1400：完成更快，积压仍远低于无慢窗', () {
    for (final svc in [8, 12, 20, 40]) {
      final none = sim(svc: svc, window: 0);
      final cur = sim(svc: svc, window: 1400);
      final v = sim(svc: svc, window: 500);
      // ignore: avoid_print
      print('svc=$svc 无窗 done=${none.done} wait=${none.maxWait} | '
          '1400 done=${cur.done} wait=${cur.maxWait} | '
          '500 done=${v.done} wait=${v.maxWait}');
      expect(v.done, lessThan(cur.done));
      if (svc >= 40) expect(v.maxWait, lessThan(none.maxWait));
    }
  });
}
