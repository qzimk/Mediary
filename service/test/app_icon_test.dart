import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:mediary_service/app_icon.dart';
import 'package:mediary_service/web_snap.dart';
import 'package:test/test.dart';

void main() {
  group('候选软件选择', () {
    final candidates = kAppCandidates['psd']!;

    test('装了 PS 就显示 PS，哪怕默认关联是看图器', () {
      final chosen = chooseCandidate(
          candidates, {'photoshop', 'gimp'}, 'PhotoViewer.FileAssoc.Tiff');
      expect(chosen?.id, 'photoshop');
    });

    test('默认打开方式是候选软件时尊重用户选择', () {
      final chosen =
          chooseCandidate(candidates, {'photoshop', 'gimp'}, 'GIMP2.PNG');
      expect(chosen?.id, 'gimp');
    });

    test('都没装返回 null，落系统关联/通用图标', () {
      expect(chooseCandidate(candidates, {}, 'Photoshop.Image.90'), isNull);
    });

    test('pdf 候选是 Acrobat，工程文件都有候选软件', () {
      expect(kAppCandidates['pdf']!.first.id, 'acrobat');
      for (final ext in [
        'prproj', 'blend', 'psd', 'aep', 'veg', 'kdenlive', 'als', 'cpr',
        'uasset', 'dgn', 'ifc', '3dm', 'stp', 'procreate', 'pps',
      ]) {
        final c = kAppCandidates[ext];
        expect(c, isNotNull, reason: ext);
      }
    });

    test('图标档类型有候选，音视频文本不进候选表', () {
      for (final ext in [
        'xlsx', 'docx', 'pptx', 'pdf', 'jpg', 'svg', 'zip', 'ttf'
      ]) {
        expect(kAppCandidates[ext], isNotNull, reason: ext);
      }
      // 波形/帧缩略图/文本透视同地位，不许落应用图标（2026-12-29）。
      for (final ext in ['mp4', 'mp3', 'log', 'txt', 'md', 'ass', 'json', 'csv']) {
        expect(kAppCandidates[ext], isNull, reason: ext);
      }
      expect(kAppCandidates['xlsx']!.first.id, 'excel');
      // 服务端不自绘假图标：未知扩展名只许回系统通用真图标或 null。
      final unknown = appIconPng('unknownzz');
      expect(unknown == null || unknown.length > 100, isTrue);
    });

    test('网页文件候选是浏览器', () {
      final chosen = chooseCandidate(
          kAppCandidates['url']!, {'edge', 'chrome'}, 'ChromeHTML');
      expect(chosen?.id, 'chrome');
    });
  });

  group('DefaultIcon 解析', () {
    test('路径加索引', () {
      final p = parseIconSpec(r'C:\Program Files\Adobe\Photoshop.exe,0');
      expect(p?.path, r'C:\Program Files\Adobe\Photoshop.exe');
      expect(p?.index, 0);
    });
    test('带引号负资源号', () {
      final p = parseIconSpec(r'"C:\Windows\System32\imageres.dll",-2');
      expect(p?.path, r'C:\Windows\System32\imageres.dll');
      expect(p?.index, -2);
    });
    test('纯路径', () {
      expect(parseIconSpec(r'C:\a\b.ico')?.index, 0);
    });
  });

  test('ICO 里的 PNG 条目原样取出', () {
    final png = encodePngRgba(Uint8List.fromList([255, 0, 0, 255]), 1, 1);
    final ico = BytesBuilder()
      ..add([0, 0, 1, 0, 1, 0])
      ..add([1, 1, 0, 0, 1, 0, 32, 0])
      ..add((ByteData(4)..setUint32(0, png.length, Endian.little))
          .buffer
          .asUint8List())
      ..add((ByteData(4)..setUint32(0, 22, Endian.little)).buffer.asUint8List())
      ..add(png);
    expect(icoToPng(ico.toBytes()), png);
  });

  test('PNG 编码签名正确', () {
    final png = encodePngRgba(Uint8List(4 * 4), 2, 2);
    expect(png.sublist(0, 8), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  });

  group('网页快捷方式解析', () {
    test('.url', () {
      final bytes =
          utf8.encode('[InternetShortcut]\nURL=https://example.com/page\n');
      expect(parseWebShortcut('url', Uint8List.fromList(bytes)),
          'https://example.com/page');
    });
    test('.webloc', () {
      final bytes =
          utf8.encode('<?xml version="1.0"?><plist><dict><key>URL</key>'
              '<string>https://example.org/</string></dict></plist>');
      expect(parseWebShortcut('webloc', Uint8List.fromList(bytes)),
          'https://example.org/');
    });
    test('非 http 拒绝', () {
      final bytes = utf8.encode('[InternetShortcut]\nURL=file:///etc/passwd\n');
      expect(parseWebShortcut('url', Uint8List.fromList(bytes)), isNull);
    });
  });

  group('macOS', () {
    test('icns 取最大 PNG 条目，跳过非 PNG', () {
      Uint8List entry(String type, List<int> data) {
        final b = BytesBuilder()
          ..add(type.codeUnits)
          ..add((ByteData(4)..setUint32(0, data.length + 8, Endian.big))
              .buffer
              .asUint8List())
          ..add(data);
        return b.toBytes();
      }

      final small = encodePngRgba(Uint8List(4), 1, 1);
      final big = encodePngRgba(Uint8List(16 * 4), 4, 4);
      final body = BytesBuilder()
        ..add(entry('icp4', [0, 0, 0, 0, 1, 2, 3, 4])) // 非 PNG
        ..add(entry('ic07', small))
        ..add(entry('ic10', big));
      final icns = BytesBuilder()
        ..add('icns'.codeUnits)
        ..add((ByteData(4)..setUint32(0, body.length + 8, Endian.big))
            .buffer
            .asUint8List())
        ..add(body.toBytes());
      expect(icnsToPng(icns.toBytes()), big);
      expect(icnsToPng(Uint8List.fromList('nope'.codeUnits)), isNull);
    });

    test('LaunchServices 默认打开方式：UTType 与 http scheme', () {
      final prefs = {
        'LSHandlers': [
          {
            'LSHandlerContentType': 'com.adobe.photoshop-image',
            'LSHandlerRoleAll': 'com.adobe.Photoshop',
          },
          {
            'LSHandlerURLScheme': 'http',
            'LSHandlerRoleAll': 'com.apple.Safari',
          },
        ],
      };
      expect(macDefaultHandlerBundleId(prefs, uti: 'com.adobe.photoshop-image'),
          'com.adobe.Photoshop');
      expect(
          macDefaultHandlerBundleId(prefs, scheme: 'http'), 'com.apple.Safari');
      expect(macDefaultHandlerBundleId(prefs, uti: 'public.html'), isNull);
      expect(macDefaultHandlerBundleId(null, scheme: 'http'), isNull);
    });

    test('默认浏览器是 Safari 时尊重选择（bundle id 命中）', () {
      final chosen = chooseCandidate(
          kAppCandidates['url']!, {'safari', 'chrome'}, 'com.apple.Safari');
      expect(chosen?.id, 'safari');
    });
  });

  group('Linux', () {
    test('.desktop 解析只取 Desktop Entry 段', () {
      final fields = parseDesktopEntry('''
[Desktop Entry]
Name=GIMP
Icon=gimp
Exec=gimp %U
[Desktop Action new]
Icon=wrong
''');
      expect(fields['Icon'], 'gimp');
      expect(fields['Exec'], 'gimp %U');
    });

    test('mimeapps 默认优先于 Added', () {
      final map = parseMimeApps('''
[Added Associations]
image/x-xcf=org.kde.krita.desktop;
[Default Applications]
image/x-xcf=org.gimp.GIMP.desktop;
''');
      expect(map['image/x-xcf'], 'org.gimp.GIMP.desktop');
    });

    test('主题图标查找：继承链与两种布局', () async {
      final tmp = await Directory.systemTemp.createTemp('mediary-icon-test-');
      try {
        // 自定义主题只有 index.theme 继承 hicolor，图标在 hicolor。
        final themeDir = Directory('${tmp.path}/icons/MyTheme')
          ..createSync(recursive: true);
        File('${themeDir.path}/index.theme')
            .writeAsStringSync('[Icon Theme]\nInherits=hicolor\n');
        final iconDir = Directory('${tmp.path}/icons/hicolor/256x256/apps')
          ..createSync(recursive: true);
        File('${iconDir.path}/gimp.png').writeAsBytesSync([1, 2, 3]);
        final themes = linuxIconThemes(home: tmp.path, dataDirs: [tmp.path]);
        expect(themes, contains('hicolor'));
        final found = findLinuxThemeIcon('gimp',
            themes: ['MyTheme', ...themes], dataDirs: [tmp.path]);
        expect(found?.path, '${iconDir.path}/gimp.png');
        expect(
            findLinuxThemeIcon('no-such-icon',
                themes: themes, dataDirs: [tmp.path]),
            isNull);
      } finally {
        tmp.deleteSync(recursive: true);
      }
    });

    test('默认应用 desktop id 命中候选（org.gimp.GIMP）', () {
      final chosen = chooseCandidate(
          kAppCandidates['xcf']!, {'gimp', 'krita'}, 'org.gimp.GIMP.desktop');
      expect(chosen?.id, 'gimp');
    });
  });
}
