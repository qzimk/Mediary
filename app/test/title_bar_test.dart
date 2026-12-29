import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/app/title_bar.dart';

void main() {
  group('titleBarTitleX 标题文字始终在屏幕内', () {
    test('窗口全在屏内：标题居中', () {
      expect(
        titleBarTitleX(
            windowLeft: 100,
            windowWidth: 1200,
            visibleLeft: 0,
            visibleRight: 1920),
        (1200 - TitleBar.titleWidth) / 2,
      );
    });

    test('窗口左探出但居中标题仍在屏内：不挪', () {
      final x = titleBarTitleX(
          windowLeft: -300,
          windowWidth: 1200,
          visibleLeft: 0,
          visibleRight: 1920);
      expect(x, (1200 - TitleBar.titleWidth) / 2);
      expect(-300 + x, greaterThan(0));
    });

    test('窗口左探出到标题要出屏：标题右移贴回工作区左界', () {
      final x = titleBarTitleX(
          windowLeft: -800,
          windowWidth: 1200,
          visibleLeft: 0,
          visibleRight: 1920);
      expect(x, 812);
      // 屏幕坐标 = -800 + 812 = 12，在屏内。
      expect(-800 + x, 12);
    });

    test('窗口右探出到标题要出屏：标题左移贴回工作区右界', () {
      final x = titleBarTitleX(
          windowLeft: 1500,
          windowWidth: 1200,
          visibleLeft: 0,
          visibleRight: 1920);
      expect(1500 + x + TitleBar.titleWidth, 1920 - 12);
    });

    test('第二块屏（工作区左界 1920）标题居中在屏内：不挪', () {
      final x = titleBarTitleX(
          windowLeft: 1700,
          windowWidth: 1200,
          visibleLeft: 1920,
          visibleRight: 3840);
      expect(x, (1200 - TitleBar.titleWidth) / 2);
      expect(1700 + x, greaterThan(1920));
    });

    test('窗口比工作区宽且标题探出左界：以左界为准', () {
      final x = titleBarTitleX(
          windowLeft: -1400,
          windowWidth: 2400,
          visibleLeft: 0,
          visibleRight: 1920);
      expect(-1400 + x, 12);
    });
  });
}
