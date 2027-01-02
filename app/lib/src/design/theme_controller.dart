// MED-IARY CONTRACT
// 职责：维护 theme_controller.dart 已声明的公开接口及其现有单一职责。
// 边界：只放设计令牌与通用视觉原语，不承载业务状态或文件访问。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

import 'package:flutter/material.dart';

import '../plat/dom.dart';
import 'palette.dart';

/// 主题控制器：五档选择 + 系统跟随 + 持久化。
///
/// 为什么不是 `ThemeMode`：Flutter 的 ThemeMode 只有 light/dark/system，
/// 表达不了「高对比」这一维。这里自己存一个 [ThemeChoice]，再按
/// 「选择器 × 系统明暗 × 系统高对比」解成具体的一张 [Palette]。
///
/// 换肤不改任何 State 的 key：控制器只改 [activePalette] 并通知根组件重建，
/// 整棵树按现有 Element 重跑 build——滚动位置、展开折叠、当前选中都在 State
/// 里，不会因为换主题被重建掉。
class ThemeController extends ChangeNotifier {
  static const String _key = 'mediary.theme.v1';

  ThemeChoice _choice = ThemeChoice.system;
  Brightness _systemBrightness = Brightness.dark;
  bool _systemHighContrast = false;
  Palette _palette = neutralDark;

  ThemeChoice get choice => _choice;
  Palette get palette => _palette;
  bool get isLight => _palette.isLight;

  /// 跟随系统时，当前系统给的是什么（设置页用来解释「为什么现在是浅色」）。
  Brightness get systemBrightness => _systemBrightness;
  bool get systemHighContrast => _systemHighContrast;

  /// 启动时调用一次：先读存档，再用系统状态落值。
  ///
  /// 必须在 runApp 之前调用，否则首帧会先按默认深色画一遍再换——那一下
  /// 就是用户能看到的闪。
  void load({
    required Brightness systemBrightness,
    required bool systemHighContrast,
  }) {
    _systemBrightness = systemBrightness;
    _systemHighContrast = systemHighContrast;
    _choice = ThemeChoice.fromId(lsGet(_key));
    _apply(notify: false);
  }

  /// 用户在设置里选了一档。
  void set(ThemeChoice choice) {
    if (_choice == choice) return;
    _choice = choice;
    lsSet(_key, choice.id);
    _apply();
  }

  /// 系统明暗 / 高对比开关变了。只在「跟随系统」时才会改到实际配色，
  /// 但值本身总是记下来——用户切回「跟随系统」时不用等下一次系统事件。
  void syncSystem({
    required Brightness systemBrightness,
    required bool systemHighContrast,
  }) {
    final changed = _systemBrightness != systemBrightness ||
        _systemHighContrast != systemHighContrast;
    _systemBrightness = systemBrightness;
    _systemHighContrast = systemHighContrast;
    if (!changed) return;
    if (_choice == ThemeChoice.system) {
      _apply();
    } else {
      // 选择器不变，但设置页里那句「系统当前：…」要更新。
      notifyListeners();
    }
  }

  void _apply({bool notify = true}) {
    _palette = resolvePalette(
      _choice,
      systemBrightness: _systemBrightness,
      systemHighContrast: _systemHighContrast,
    );
    // 业务代码读的是这个全局；先落值再通知，重建时拿到的就是新配色。
    activePalette = _palette;
    if (notify) notifyListeners();
  }
}

/// 全局唯一实例。
final ThemeController themeController = ThemeController();
