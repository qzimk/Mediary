// 四套主题的对比度实测 + 阈值断言。
//
// 口径（不随实现改）：
// * 正文 / 次要 / 辅助 / 最弱文字：≥ 4.5:1（WCAG 2.2 AA 正文）。
// * 非文本（描边、图标、进度条、滚动条抓手）：≥ 3:1（1.4.11）。
// * 高对比档：文字 ≥ 7:1（AAA），非文本 ≥ 4.5:1。
//
// 「最差底色」取 canvas / surface1..4 五层里对比度最低的那一层——同一支
// 文字会在卡片、悬停面、选中面上各出现一次，只按卡片算会漏掉选中行。
//
// 分隔线 [Slot.line] 不参与断言：它不承担「组件边界」的识别，只是行与行之间的
// 装饰（WCAG 1.4.11 不适用于纯装饰）。需要边界的场景用 lineStrong / outline /
// accentLine，它们都在断言里。

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mediary/src/design/palette.dart';
import 'package:mediary/src/theme.dart';

double _lin(double c) =>
    c <= 0.03928 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();

double _lum(Color c) =>
    0.2126 * _lin(c.r) + 0.7152 * _lin(c.g) + 0.0722 * _lin(c.b);

/// fg 叠到 bg 上（处理 alpha），返回合成后的颜色。
Color _over(Color fg, Color bg) {
  final a = fg.a;
  if (a >= 1) return fg;
  return Color.from(
    alpha: 1,
    red: fg.r * a + bg.r * (1 - a),
    green: fg.g * a + bg.g * (1 - a),
    blue: fg.b * a + bg.b * (1 - a),
  );
}

double _ratio(Color fg, Color bg) {
  final f = _over(fg, bg);
  final l1 = _lum(f);
  final l2 = _lum(bg);
  final hi = math.max(l1, l2);
  final lo = math.min(l1, l2);
  return (hi + 0.05) / (lo + 0.05);
}

const List<Slot> _surfaces = <Slot>[
  Slot.canvas,
  Slot.surface1,
  Slot.surface2,
  Slot.surface3,
  Slot.surface4,
];

const List<String> _surfaceNames = <String>[
  'canvas',
  'surface1',
  'surface2',
  'surface3',
  'surface4',
];

/// 一组「文字 → 五层底」的最差比值。
double _worstText(Palette p, Slot fg) {
  var worst = double.infinity;
  for (final bg in _surfaces) {
    final r = _ratio(p[fg], p[bg]);
    if (r < worst) worst = r;
  }
  return worst;
}

String _row(Palette p, String label, Slot fg) {
  var worst = double.infinity;
  var where = '';
  for (var i = 0; i < _surfaces.length; i++) {
    final r = _ratio(p[fg], p[_surfaces[i]]);
    if (r < worst) {
      worst = r;
      where = _surfaceNames[i];
    }
  }
  return '| ${p.name} | $label | ${worst.toStringAsFixed(2)}:1 | $where |';
}

void main() {
  final palettes = <Palette>[
    neutralDark,
    neutralLight,
    highContrastDark,
    highContrastLight,
  ];

  test('四套色板都覆盖全部标记，且每一处都是 R=G=B（无相）', () {
    for (final p in palettes) {
      expect(p.colors.length, Slot.values.length,
          reason: '${p.name} 少了标记');
      for (final s in Slot.values) {
        final c = p[s];
        expect((c.r * 255).round(), (c.g * 255).round(),
            reason: '${p.name}.$s 带色相（R≠G）');
        expect((c.g * 255).round(), (c.b * 255).round(),
            reason: '${p.name}.$s 带色相（G≠B）');
      }
    }
  });

  test('正文 / 次要文字：最差底上 ≥4.5:1；高对比档 ≥7:1', () {
    final lines = <String>[
      '| 色板 | 用途 | 实测（最差底） | 位置 |',
      '| --- | --- | --- | --- |',
    ];
    for (final p in palettes) {
      final hc = p.name.startsWith('hc-');
      final textFloor = hc ? 7.0 : 4.5;
      for (final e in <(String, Slot)>[
        ('正文 text1', Slot.text1),
        ('次要 text2', Slot.text2),
        ('辅助 text3', Slot.text3),
        ('最弱 text4', Slot.text4),
        ('禁用 disabledText', Slot.disabledText),
      ]) {
        lines.add(_row(p, e.$1, e.$2));
        final worst = _worstText(p, e.$2);
        expect(worst, greaterThanOrEqualTo(textFloor),
            reason: '${p.name}.${e.$2} 最差 ${worst.toStringAsFixed(2)}:1 '
                '低于 ${textFloor.toStringAsFixed(1)}:1');
      }
    }
    // 表格进测试输出，验收报告直接抄这段，不手抄数字。
    // ignore: avoid_print
    print(lines.join('\n'));
  });

  test('非文本（描边 / 图标 / 进度条 / 滚动条）：最差底上 ≥3:1，高对比 ≥4.5:1', () {
    final lines = <String>[
      '| 色板 | 非文本 | 实测（最差底） | 位置 |',
      '| --- | --- | --- | --- |',
    ];
    for (final p in palettes) {
      final hc = p.name.startsWith('hc-');
      final floor = hc ? 4.5 : 3.0;
      for (final e in <(String, Slot)>[
        // 组件边界：输入框、选中行、菜单外框
        ('描边 lineStrong', Slot.lineStrong),
        ('外框 outline', Slot.outline),
        ('选中线 accentLine', Slot.accentLine),
        // 键盘焦点环
        ('焦点环 focusRing', Slot.focusRing),
        // 进度条 / 选中填充 / 主按钮
        ('进度条 accent', Slot.accent),
        // 图标：text3 承担了绝大多数小图标
        ('图标 text3', Slot.text3),
        // 滚动条静止档
        ('滚动条 scrollGrabIdle', Slot.scrollGrabIdle),
      ]) {
        lines.add(_row(p, e.$1, e.$2));
        var worst = double.infinity;
        for (final bg in _surfaces) {
          final r = _ratio(p[e.$2], p[bg]);
          if (r < worst) worst = r;
        }
        expect(worst, greaterThanOrEqualTo(floor),
            reason: '${p.name}.${e.$2} 最差 ${worst.toStringAsFixed(2)}:1 '
                '低于 ${floor.toStringAsFixed(1)}:1');
      }
    }
    // ignore: avoid_print
    print(lines.join('\n'));
  });

  test('装饰分隔线单独记录（不进阈值，但要可追溯）', () {
    for (final p in palettes) {
      final values = <String>[];
      for (final bg in _surfaces) {
        values.add(_ratio(p[Slot.line], p[bg]).toStringAsFixed(2));
      }
      // ignore: avoid_print
      print('${p.name} line(装饰) vs ${_surfaceNames.join('/')}: ${values.join(' ')}');
    }
  });

  test('「跟随系统」先看高对比，再看明暗', () {
    expect(
      resolvePalette(ThemeChoice.system,
              systemBrightness: Brightness.dark, systemHighContrast: false)
          .name,
      'neutral-dark',
    );
    expect(
      resolvePalette(ThemeChoice.system,
              systemBrightness: Brightness.light, systemHighContrast: false)
          .name,
      'neutral-light',
    );
    // 高对比优先于明暗：系统开了高对比，就落到高对比档。
    expect(
      resolvePalette(ThemeChoice.system,
              systemBrightness: Brightness.dark, systemHighContrast: true)
          .name,
      'hc-dark',
    );
    expect(
      resolvePalette(ThemeChoice.system,
              systemBrightness: Brightness.light, systemHighContrast: true)
          .name,
      'hc-light',
    );
    // 显式选择不受系统影响。
    expect(
      resolvePalette(ThemeChoice.light,
              systemBrightness: Brightness.dark, systemHighContrast: true)
          .name,
      'neutral-light',
    );
  });

  test('换主题后 Pal 立刻读到新表', () {
    final before = activePalette;
    try {
      activePalette = neutralLight;
      expect(Pal.bg, neutralLight[Slot.canvas]);
      expect(Pal.text, neutralLight[Slot.text1]);
      activePalette = highContrastDark;
      expect(Pal.bg, highContrastDark[Slot.canvas]);
    } finally {
      activePalette = before;
    }
  });
}
