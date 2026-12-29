import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/app/title_bar.dart';

void main() {
  group('titleBarButtonX 操作按钮始终在屏幕内', () {
    test('窗口全在屏内：默认左缘 12', () {
      expect(
        titleBarButtonX(
            windowLeft: 100,
            windowWidth: 1200,
            visibleLeft: 0,
            visibleRight: 1920),
        12,
      );
    });

    test('窗口左探出 300：按钮右移贴回工作区左界', () {
      final x = titleBarButtonX(
          windowLeft: -300,
          windowWidth: 1200,
          visibleLeft: 0,
          visibleRight: 1920);
      expect(x, 312);
      // 屏幕坐标 = -300 + 312 = 12，在屏内。
      expect(-300 + x, 12);
    });

    test('窗口右探出但按钮在左端仍在屏内：不挪', () {
      final x = titleBarButtonX(
          windowLeft: 1500,
          windowWidth: 1200,
          visibleLeft: 0,
          visibleRight: 1920);
      expect(x, 12);
      expect(1500 + x + TitleBar.buttonWidth, lessThan(1920));
    });

    test('第二块屏（工作区左界 1920）左探出同样贴回', () {
      final x = titleBarButtonX(
          windowLeft: 1700,
          windowWidth: 1200,
          visibleLeft: 1920,
          visibleRight: 3840);
      expect(1700 + x, 1920 + 12);
    });

    test('窗口比工作区宽：以左界为准不挪出标题栏', () {
      final x = titleBarButtonX(
          windowLeft: -100,
          windowWidth: 2400,
          visibleLeft: 0,
          visibleRight: 1920);
      expect(x, 112);
    });
  });
}
