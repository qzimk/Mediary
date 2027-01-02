import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

// 弹窗/UI 表面不许写死颜色：颜色只许引用 Pal token（palette/theme 除外）。
// 弹窗面板是 UI 表面必须走 text 系列；ink 系列是压图白字，误用到浅色弹窗底上会看不见。
void main() {
  test('UI 代码无写死颜色（token 扫描）', () {
    final bad = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart')) continue;
      // Windows 下 listSync 给的是反斜杠路径，统一成正斜杠再比，否则
      // 'design/palette.dart' 永远匹配不上，本机跑必红、Linux CI 反而绿。
      final path = f.path.replaceAll(r'\', '/');
      if (path.contains('design/palette.dart') || path.endsWith('theme.dart')) {
        continue;
      }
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
