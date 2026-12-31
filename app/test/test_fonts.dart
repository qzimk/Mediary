import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// 云端合成渲染字体装载（2026-12-31 业主定：用自己的字体）。
///
/// flutter test 默认用 Ahem 测试字体，中文与图标全是豆腐块，
/// 截图只能看版式看不了字。装载应用自带 NotoSansSC（pubspec
/// fonts 声明的同一份）+ MaterialIcons 后，合成截图与实机
/// 同字体；再把同一份字注册到 Roboto/monospace/Consolas 名下，
/// 没写 fontFamily 的样式也不落豆腐块（字形取 Noto，度量
/// 近似——实机观感仍以 Windows 为准）。
bool _loaded = false;

Future<void> loadTestFonts() async {
  if (_loaded) return;
  _loaded = true;
  TestWidgetsFlutterBinding.ensureInitialized();
  final regular = await rootBundle.load('assets/fonts/NotoSansSC-Regular.otf');
  final bold = await rootBundle.load('assets/fonts/NotoSansSC-Bold.otf');
  for (final family in ['NotoSansSC', 'Roboto', 'monospace', 'Consolas']) {
    final loader = FontLoader(family)
      ..addFont(Future.value(regular))
      ..addFont(Future.value(bold));
    await loader.load();
  }
  final icons = FontLoader('MaterialIcons')
    ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
  await icons.load();
}
