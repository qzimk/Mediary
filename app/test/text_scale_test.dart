// 200% 字号（textScaler 2.0）下不破版。
//
// 拦的是「写死像素高度」这一类毛病：容器高度按 1× 字号量好（28 / 30 / 32 / 23），
// 字号一放大，行盒比容器还高，`RenderParagraph` 就把字的上下沿裁掉——
// 截图里搜索框只剩半个「搜索」、底栏只剩上半截、面板顶上是半个文件名。
//
// 这组用例只量两件事：
//   · 字有没有被压扁（渲染出来的高度必须够一整行行盒）；
//   · 有没有 RenderFlex 溢出（溢出时 Row 不换行，兄弟控件互相压）。
// 尺寸数字全部从 `TextScaler` 与字号常量算出来，不抄截图里的像素。

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/main.dart';
import 'package:mediary/src/library.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/theme.dart';
import 'package:mediary/src/thumbs.dart';
import 'package:mediary/src/ui/common.dart';
import 'package:mediary/src/ui/file_panel.dart';
import 'package:mediary/src/ui/meta_fields.dart';

/// 把整棵树钉到某个字号比例：和 main.dart 里 `textscale=` 那条取证通道
/// 用的是同一个钩子（MaterialApp.builder 覆写 MediaQuery.textScaler）。
Widget _app(Widget home, {double scale = 1}) {
  return MaterialApp(
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
      child: child!,
    ),
    home: Scaffold(body: home),
  );
}

/// 一段文字在给定字号比例下的自然宽度（没被截断时渲染宽度应该等于它）。
double _naturalWidth(String text, TextStyle style, double scale, {int maxLines = 1}) {
  final tp = TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: TextDirection.ltr,
    maxLines: maxLines,
    textScaler: TextScaler.linear(scale),
  )..layout();
  return tp.width;
}

MediaItem _item(String name) => MediaItem(
      sourceId: 'machine',
      rel: 'a/$name',
      name: name,
      dir: 'a',
      kind: MediaKind.image,
      size: 1024,
      modified: DateTime(2026, 12, 24, 16, 1),
    );

void main() {
  group('200% 字号', () {
    testWidgets('顶栏：搜索框里的字有整整一行的高度，没被上下裁', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final lib = Library(ThumbEngine());
      final ctrl = TextEditingController();
      final focus = FocusNode();
      addTearDown(ctrl.dispose);
      addTearDown(focus.dispose);

      await tester.pumpWidget(_app(
        listenableRow(lib, ctrl, focus),
        scale: 2,
      ));
      await tester.pump(const Duration(milliseconds: 50));

      final field = tester.getRect(find.byType(FieldBox));
      final text = tester.getRect(find.byType(EditableText).first);
      final lineBox = kFieldFontSize * kFieldLineHeight * 2;
      // 收紧在 14.4 的框里时，这里量到的是 14.4（等于 1× 的行盒）；
      // 修好后量到的是 2× 的行盒。这一条就是「上下裁字」的判据。
      expect(text.height, greaterThanOrEqualTo(lineBox - 0.5),
          reason: '搜索框的字被压进了一行 1× 高度的盒子，上下沿会被裁掉');
      expect(text.top, greaterThan(field.top), reason: '字顶出了壳的上沿');
      expect(text.bottom, lessThan(field.bottom), reason: '字顶出了壳的下沿');
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 600));
    });

    testWidgets('筛选条：已生效条件的胶囊按行盒长高，字不被裁、Row 不溢出', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final lib = Library(ThumbEngine());
      lib.setQuery('海岸');
      await tester.pumpWidget(_app(
        Padding(
          padding: const EdgeInsets.only(top: 40),
          child: ListenableBuilder(
            listenable: lib,
            builder: (context, _) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [FilterChips(lib: lib)],
            ),
          ),
        ),
        scale: 2,
      ));
      await tester.pump(const Duration(milliseconds: 50));

      final chipText = find.text('搜索：海岸');
      expect(chipText, findsOneWidget);
      final textRect = tester.getRect(chipText);
      // Tx.faint 是 10 / 1.4：2× 字号下行盒 28。被 23 高的胶囊卡住时会量到 23。
      expect(textRect.height, greaterThanOrEqualTo(10 * 1.4 * 2 - 0.5),
          reason: '胶囊高度写死 23，200% 字号把字裁掉了');
      final pill = tester.getRect(
          find.ancestor(of: chipText, matching: find.byType(Container)).first);
      expect(pill.height, greaterThanOrEqualTo(textRect.height),
          reason: '胶囊比里面的字还矮');
      expect(tester.takeException(), isNull);
      // setQuery 会压住导航焦点 400ms（防抖），把那个定时器跑完再收树。
      await tester.pump(const Duration(milliseconds: 600));
    });

    testWidgets('底栏：状态栏按行盒长高，文字上下都不越界', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final lib = Library(ThumbEngine());
      await tester.pumpWidget(_app(
        ListenableBuilder(
          listenable: lib,
          builder: (context, _) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              StatusBar(
                lib: lib,
                thumbs: ThumbEngine(),
                count: 0,
                loading: false,
              ),
            ],
          ),
        ),
        scale: 2,
      ));
      await tester.pump(const Duration(milliseconds: 50));

      final bar = tester.getRect(find.byType(StatusBar));
      final line = tester.getRect(find.textContaining('缩略图已就绪'));
      // 一行 10 号字在 2× 下的行盒（kStatusBarFontSize × kStatusBarLineHeight × 2）。
      expect(line.height, greaterThanOrEqualTo(10 * 1.4 * 2 - 0.5),
          reason: '状态栏高度写死 28，200% 字号把字裁掉了');
      expect(line.top, greaterThanOrEqualTo(bar.top));
      expect(line.bottom, lessThanOrEqualTo(bar.bottom));
      expect(bar.height, greaterThanOrEqualTo(kStatusBarHeight));
      expect(tester.takeException(), isNull);
    });

    testWidgets('面板动作排：窄栏 200% 下收进「更多」，不把标签截成「打…」', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final lib = Library(ThumbEngine());
      // 灯箱右栏默认 268 宽，内容宽 = 268 - 20 - 20。
      const contentW = 228.0;
      await tester.pumpWidget(_app(
        Center(
          child: SizedBox(
            width: contentW,
            child: PanelActionRow(lib: lib, item: _item('photo_01.jpg')),
          ),
        ),
        scale: 2,
      ));
      await tester.pump(const Duration(milliseconds: 50));

      // 三颗按需分槽时「打开位置」要 15 + 6 + 四个 26px 的字 = 125，
      // 三颗一共 331 > 228，装不下就该退到「收藏 + 更多」。
      expect(find.text('更多'), findsOneWidget,
          reason: '装不下三颗还硬排，标签会被截断成「打…」');
      expect(find.text('打开位置'), findsNothing);
      // 留下来的那颗标签必须是完整的：渲染宽度等于自然宽度。
      final style = Tx.body2.copyWith(fontSize: 13, fontWeight: FontWeight.w400);
      expect(tester.getSize(find.text('收藏')).width,
          closeTo(_naturalWidth('收藏', style, 2), 1.0),
          reason: '「收藏」被截断了');
      expect(tester.takeException(), isNull);
    });

    testWidgets('字段行：窄栏 200% 下改成一上一下，标签不截成「修…」', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      const field = MetaField('修改时间', '2026/12/24 16:01');
      const contentW = 228.0;
      await tester.pumpWidget(_app(
        const Center(
          child: SizedBox(
            width: contentW,
            child: MetaFieldView(field),
          ),
        ),
        scale: 2,
      ));
      await tester.pump(const Duration(milliseconds: 50));

      final label = find.text('修改时间');
      expect(label, findsOneWidget);
      final labelStyle = MetaFieldView.labelStyle;
      expect(tester.getSize(label).width,
          closeTo(_naturalWidth('修改时间', labelStyle, 2), 1.0),
          reason: '标签栏宽写死 64，200% 字号把标签截成「修…」');
      // 一上一下：值的顶边在标签的底边之下。
      final value = find.text('2026/12/24 16:01');
      expect(tester.getRect(value).top, greaterThan(tester.getRect(label).bottom));
      expect(tester.takeException(), isNull);
    });

    testWidgets('信息面板：主标题与分组头按行盒长高，不裁字不互压', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final lib = Library(ThumbEngine());
      await tester.pumpWidget(_app(
        Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 268,
            height: 600,
            child: FileInfoPanel(
              lib: lib,
              thumbs: ThumbEngine(),
              // 认不出格式的文件没有「标题」字段可读，面板不会起 exiftool：
              // 这一条量的是排版，不是元数据读取。
              item: _item('photo_01.xyz'),
              onRelatedTap: (_) {},
            ),
          ),
        ),
        scale: 2,
      ));
      await tester.pump(const Duration(milliseconds: 50));

      // 没有元数据标题时文件名自己升格成主标题（18 号、行高 27/18）。
      final title = find.text('photo_01.xyz');
      expect(title, findsWidgets);
      final titleRect = tester.getRect(title.first);
      expect(titleRect.height, greaterThanOrEqualTo(18 * (27 / 18) * 2 - 0.5),
          reason: '标题那一行写死 27 高，200% 字号把字裁成半个文件名');

      // 分组标题（SectionLabel 那一档：12 / 500，行高 1.2）同样要有一整行的高度。
      // 折叠头已经没有摘要了，量的是标题自己：标题栏高度是下限（28）+ 上下 3 的
      // 留白，字号放大后要跟着 28.8 的行盒长高，而不是把字裁掉。
      // 稿里只读字段并成了一组，分组头就是「信息」（20:64）。
      final groupTitle = find.text('信息');
      expect(groupTitle, findsOneWidget);
      final groupRect = tester.getRect(groupTitle);
      expect(groupRect.height, greaterThanOrEqualTo(12 * 1.2 * 2 - 0.5),
          reason: '分组头写死 28 高，200% 字号把标题的上下沿裁掉了');
      // 标题栏本身也得跟着长：字上下各 3 的留白必须还在，否则就是贴边（等于裁）。
      final header = tester.getRect(
          find.ancestor(of: groupTitle, matching: find.byType(Container)).first);
      expect(header.height, greaterThanOrEqualTo(groupRect.height + 5),
          reason: '分组头的高度没跟着字长，上下留白被吃掉了');
      expect(tester.takeException(), isNull);
    });

    testWidgets('字段行：1× 字号仍是左右两栏（几何不回退）', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      const field = MetaField('修改时间', '2026/12/24 16:01');
      await tester.pumpWidget(_app(
        const Center(
          child: SizedBox(width: 228, child: MetaFieldView(field)),
        ),
      ));
      await tester.pump(const Duration(milliseconds: 50));

      final label = tester.getRect(find.text('修改时间'));
      final value = tester.getRect(find.text('2026/12/24 16:01'));
      expect(label.width, MetaFieldView.labelWidth,
          reason: '1× 字号下标签栏仍是 64');
      // 基线对齐后值与标签顶差约 0.75px（字形度量），容差放宽到 1。
      expect(value.top, closeTo(label.top, 1.0),
          reason: '1× 字号下应该还是左右两栏，值从标签同一行起步');
    });
  });
}

/// 顶栏那一行的最小复现：外壳会跟着 Library 的通知重建。
Widget listenableRow(Library lib, TextEditingController ctrl, FocusNode focus) {
  return ListenableBuilder(
    listenable: lib,
    builder: (context, _) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Toolbar(
          lib: lib,
          searchCtrl: ctrl,
          searchFocus: focus,
          showInspector: false,
          onToggleInspector: () {},
          onSearchChanged: (_) {},
          onBack: () {},
        ),
        FilterChips(lib: lib),
      ],
    ),
  );
}
