import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/design/placeholder.dart';
import 'package:mediary/src/imps/office_peek.dart';
import 'package:mediary/src/models.dart';
import 'package:flutter/material.dart';

void main() {
  test('xlsx 首表解析 sharedStrings + 数字', () {
    final peek = xlsxPeek(
      '<sst><si><t>名称</t></si><si><t>数量</t></si><si><t>苹果</t></si></sst>',
      '<worksheet><sheetData>'
      '<row><c t="s"><v>0</v></c><c t="s"><v>1</v></c></row>'
      '<row><c t="s"><v>2</v></c><c><v>42</v></c></row>'
      '</sheetData></worksheet>',
    );
    expect(peek, '名称\t数量\n苹果\t42');
  });
  test('docx 首段 / ods 首表', () {
    expect(
        docxPeek('<w:document><w:p><w:r><w:t>标题</w:t></w:r></w:p>'
            '<w:p><w:r><w:t>正文</w:t></w:r></w:p></w:document>'),
        '标题\n正文');
    expect(
        odfPeek(
            '<table:table-row><table:table-cell><text:p>A</text:p>'
            '</table:table-cell></table:table-row>',
            table: true),
        'A');
  });
  testWidgets('BundledAppIcon 显示内置真 Excel 图标', (t) async {
    final item = MediaItem(
      sourceId: 's', rel: 'a.xlsx', name: 'a.xlsx', dir: 'd', size: 1,
      modified: DateTime(2026), kind: MediaKind.office,
    );
    await t.pumpWidget(MaterialApp(
        home: SizedBox(width: 200, height: 200, child: BundledAppIcon(item: item))));
    expect(find.byType(Image), findsOneWidget);
    expect(find.text('XLSX'), findsOneWidget);
  });
}
