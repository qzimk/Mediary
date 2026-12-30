import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/app/title_bar.dart';
import 'package:mediary/src/ui/common.dart';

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

  group('titleBarTitleXForScale 多显示器不同缩放', () {
    test('150% 屏左探出：物理像素算完换回逻辑，标题贴左界内 12 逻辑像素', () {
      // 窗口物理左 -1200、宽 1800（逻辑 1200），工作区物理 0..2880。
      final x = titleBarTitleXForScale(
        windowLeftPhysical: -1200,
        windowWidthPhysical: 1800,
        visibleLeftPhysical: 0,
        visibleRightPhysical: 2880,
        windowScale: 1.5,
      );
      expect(x, 812);
      // 标题左缘物理坐标 = -1200 + 812*1.5 = 18，即 12 逻辑像素。
      expect(-1200 + x * 1.5, 18);
    });

    test('同一物理几何拖到 100% 屏：逻辑结果随比例变', () {
      final x = titleBarTitleXForScale(
        windowLeftPhysical: -1200,
        windowWidthPhysical: 1800,
        visibleLeftPhysical: 0,
        visibleRightPhysical: 2880,
        windowScale: 1.0,
      );
      // 标题宽按 80 物理像素算：贴左界 x = 1200 + 12。
      expect(x, 1212);
    });

    test('200% 屏右探出：标题右缘贴工作区右界内 12 逻辑像素', () {
      // 窗口物理左 3000、宽 2400（逻辑 1200），工作区物理 0..3840。
      final x = titleBarTitleXForScale(
        windowLeftPhysical: 3000,
        windowWidthPhysical: 2400,
        visibleLeftPhysical: 0,
        visibleRightPhysical: 3840,
        windowScale: 2.0,
      );
      // 右缘物理 = 3000 + x*2 + 80*2 = 3840 - 24。
      expect(3000 + x * 2 + TitleBar.titleWidth * 2, 3840 - 24);
    });

    test('全在屏内：任何缩放都居中', () {
      for (final scale in [1.0, 1.25, 1.5, 2.0]) {
        final x = titleBarTitleXForScale(
          windowLeftPhysical: 100 * scale,
          windowWidthPhysical: 1200 * scale,
          visibleLeftPhysical: 0,
          visibleRightPhysical: 1920 * scale,
          windowScale: scale,
        );
        expect(x, (1200 - TitleBar.titleWidth) / 2);
      }
    });
  });

  group('clampMenuX 菜单落点钳制', () {
    test('标题贴左界时菜单不探出左界', () {
      // 标题中心在 52，菜单居中左缘 -56，钳到可见左界+8。
      expect(clampMenuX(desiredX: -56, menuWidth: 216, visibleLeft: 0, visibleRight: 1200), 8);
    });
    test('标题贴右界时菜单右缘贴可见右界', () {
      expect(clampMenuX(desiredX: 1100, menuWidth: 216, visibleLeft: 0, visibleRight: 1200), 976);
    });
    test('窗口探出屏幕：可见范围比窗口窄，按可见钳', () {
      // 窗口左半出屏，可见 600..1200。
      expect(clampMenuX(desiredX: 500, menuWidth: 216, visibleLeft: 600, visibleRight: 1200), 608);
    });
    test('可见范围比菜单窄贴左界', () {
      expect(clampMenuX(desiredX: 0, menuWidth: 216, visibleLeft: 100, visibleRight: 250), 108);
    });
  });
  group('macOS 交通灯让位', () {
    test('左探出时标题左缘不进交通灯区', () {
      final x = titleBarTitleXForScale(
        windowLeftPhysical: -900, windowWidthPhysical: 2000,
        visibleLeftPhysical: 0, visibleRightPhysical: 1920,
        windowScale: 1, margin: 84);
      expect(x, 984); // 屏幕坐标 84，居中 960 会压交通灯
    });
  });
}
