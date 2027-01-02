import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

// 弹窗/UI 表面不许写死颜色：颜色只许引用 Pal token（palette/theme 除外）。
// 压图语义的 Colors.white/black 在 preview/media_card/home 保留，白名单按文件+行内容放行。
void main() {
  test('UI 代码无写死颜色（token 扫描）', () {
    final bad = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart')) continue;
      // 2027-01-02：Windows 路径分隔符为反斜杠，先归一再比对白名单，
      // 否则 palette 误报写死颜色。
      final path = f.path.replaceAll('\\', '/');
      if (path.contains('design/palette.dart') || path.endsWith('theme.dart')) continue;
      for (final (i, line) in f.readAsLinesSync().indexed) {
        // ui.Color 是 dart:ui 内容画布色（幻灯片白底/深字），不是 UI 表面色。
        if (line.contains('Color(0x') && !line.contains('ui.Color(0x')) {
          bad.add('${f.path}:${i + 1} $line');
        }
      }
    }
    expect(bad, isEmpty, reason: bad.join('\n'));
  });
}
