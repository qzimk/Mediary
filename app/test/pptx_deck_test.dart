import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/imps/pptx_deck.dart';

void main() {
  test('pptx 解析：顺序、尺寸、文本样式、图片、背景', () async {
    final entries = <String, String>{
      'ppt/presentation.xml': '''
<p:presentation xmlns:p="x" xmlns:r="y">
<p:sldSz cx="12192000" cy="6858000"/>
<p:sldIdLst><p:sldId id="256" r:id="rId2"/><p:sldId id="257" r:id="rId1"/></p:sldIdLst>
</p:presentation>''',
      'ppt/_rels/presentation.xml.rels': '''
<Relationships>
<Relationship Id="rId1" Target="slides/slide1.xml"/>
<Relationship Id="rId2" Target="slides/slide2.xml"/>
</Relationships>''',
      'ppt/slides/slide1.xml': '''
<p:sld xmlns:p="x" xmlns:a="y" xmlns:r="z"><p:cSld><p:spTree>
<p:sp><p:spPr><a:xfrm><a:off x="914400" y="457200"/><a:ext cx="9144000" cy="914400"/></a:xfrm></p:spPr>
<p:txBody><a:p><a:pPr algn="ctr"/><a:r><a:rPr sz="4400" b="1"><a:solidFill><a:srgbClr val="FF0000"/></a:solidFill></a:rPr><a:t>标题 &amp; 正文</a:t></a:r></a:p></p:txBody></p:sp>
<p:pic><p:blipFill><a:blip r:embed="rId9"/></p:blipFill><p:spPr><a:xfrm><a:off x="0" y="1371600"/><a:ext cx="1828800" cy="1828800"/></a:xfrm></p:spPr></p:pic>
</p:spTree></p:cSld></p:sld>''',
      'ppt/slides/_rels/slide1.xml.rels':
          '<Relationships><Relationship Id="rId9" Target="../media/image1.png"/></Relationships>',
      'ppt/slides/slide2.xml': '''
<p:sld xmlns:p="x" xmlns:a="y"><p:cSld><p:bg><p:bgPr><a:solidFill><a:srgbClr val="112233"/></a:solidFill></p:bgPr></p:bg>
<p:spTree><p:sp><p:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="914400" cy="914400"/></a:xfrm>
<a:solidFill><a:srgbClr val="00FF00"/></a:solidFill></p:spPr>
<p:txBody><a:p><a:r><a:t>第二页</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld></p:sld>''',
    };
    final png = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47]);
    Future<Uint8List?> read(String name) async {
      if (name == 'ppt/media/image1.png') return png;
      final s = entries[name];
      return s == null ? null : Uint8List.fromList(utf8.encode(s));
    }

    final deck = await parsePptxDeck(read);
    expect(deck, isNotNull);
    expect(deck!.widthEmu, 12192000);
    expect(deck.slides.length, 2);
    // 顺序表把 slide2 排第一。
    expect(deck.slides.first.backgroundArgb, 0xFF112233);
    expect(deck.slides.first.shapes.single.fillArgb, 0xFF00FF00);
    final first = deck.slides[1];
    final text = first.shapes.first.paragraphs.single;
    expect(text.align, 'ctr');
    expect(text.runs.single.text, '标题 & 正文');
    expect(text.runs.single.sizePt, 44);
    expect(text.runs.single.bold, isTrue);
    expect(text.runs.single.colorArgb, 0xFFFF0000);
    expect(first.shapes.last.isImage, isTrue);
    expect(first.shapes.last.imageBytes, png);
  });

  test('不是演示包返回 null', () async {
    expect(await parsePptxDeck((_) async => null), isNull);
  });
}

void _inheritanceTests() {
  test('占位符继承版式几何/主题色/母版背景，组合与表格', () async {
    final entries = <String, String>{
      'ppt/presentation.xml':
          '<p:presentation><p:sldSz cx="12192000" cy="6858000"/>'
              '<p:sldIdLst><p:sldId r:id="rId1"/></p:sldIdLst></p:presentation>',
      'ppt/_rels/presentation.xml.rels':
          '<Relationships><Relationship Id="rId1" Target="slides/slide1.xml"/></Relationships>',
      'ppt/slides/slide1.xml': """
<p:sld><p:cSld><p:spTree>
<p:sp><p:nvSpPr><p:nvPr><p:ph type="title"/></p:nvPr></p:nvSpPr>
<p:txBody><a:bodyPr/><a:p><a:r><a:t>继承标题</a:t></a:r></a:p></p:txBody></p:sp>
<p:grpSp><p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="6096000" cy="3429000"/><a:chOff x="0" y="0"/><a:chExt cx="12192000" cy="6858000"/></a:xfrm></p:grpSpPr>
<p:sp><p:spPr><a:xfrm><a:off x="1219200" y="685800"/><a:ext cx="2438400" cy="685800"/></a:xfrm>
<a:solidFill><a:schemeClr val="accent1"/></a:solidFill></p:spPr></p:sp></p:grpSp>
<p:graphicFrame><p:xfrm><a:off x="0" y="5486400"/><a:ext cx="6096000" cy="1371600"/></p:xfrm>
<a:graphic><a:graphicData><a:tbl><a:tblGrid><a:gridCol w="3048000"/><a:gridCol w="3048000"/></a:tblGrid>
<a:tr h="685800"><a:tc><a:txBody><a:p><a:r><a:t>A1</a:t></a:r></a:p></a:txBody></a:tc>
<a:tc><a:txBody><a:p><a:r><a:t>B1</a:t></a:r></a:p></a:txBody></a:tc></a:tr></a:tbl></a:graphicData></a:graphic></p:graphicFrame>
</p:spTree></p:cSld></p:sld>""",
      'ppt/slides/_rels/slide1.xml.rels':
          '<Relationships><Relationship Id="rIdL" Target="../slideLayouts/slideLayout1.xml"/></Relationships>',
      'ppt/slideLayouts/slideLayout1.xml': """
<p:sldLayout><p:cSld><p:spTree>
<p:sp><p:nvSpPr><p:nvPr><p:ph type="title"/></p:nvPr></p:nvSpPr>
<p:spPr><a:xfrm><a:off x="731520" y="365760"/><a:ext cx="10668000" cy="1097280"/></a:xfrm></p:spPr>
<p:txBody><a:bodyPr anchor="b"/><a:lstStyle><a:lvl1pPr algn="ctr"><a:defRPr sz="4000" b="1"><a:solidFill><a:schemeClr val="tx1"/></a:solidFill></a:defRPr></a:lvl1pPr></a:lstStyle></p:txBody></p:sp>
</p:spTree></p:cSld></p:sldLayout>""",
      'ppt/slideLayouts/_rels/slideLayout1.xml.rels':
          '<Relationships><Relationship Id="rIdM" Target="../slideMasters/slideMaster1.xml"/></Relationships>',
      'ppt/slideMasters/slideMaster1.xml': """
<p:sldMaster><p:cSld><p:bg><p:bgPr><a:solidFill><a:schemeClr val="bg1"/></a:solidFill></p:bgPr></p:bg>
<p:spTree></p:spTree></p:cSld>
<p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1"/></p:sldMaster>""",
      'ppt/slideMasters/_rels/slideMaster1.xml.rels':
          '<Relationships><Relationship Id="rIdT" Target="../theme/theme1.xml"/></Relationships>',
      'ppt/theme/theme1.xml': """
<a:theme><a:themeElements><a:clrScheme>
<a:dk1><a:srgbClr val="111111"/></a:dk1><a:lt1><a:srgbClr val="FAFAFA"/></a:lt1>
<a:accent1><a:srgbClr val="3366CC"/></a:accent1>
</a:clrScheme></a:themeElements></a:theme>""",
    };
    Future<Uint8List?> read(String name) async {
      final v = entries[name];
      return v == null ? null : Uint8List.fromList(utf8.encode(v));
    }

    final deck = await parsePptxDeck(read);
    expect(deck, isNotNull);
    final slide = deck!.slides.single;
    expect(slide.backgroundArgb, 0xFFFAFAFA);
    final title = slide.shapes.firstWhere(
        (s) => s.paragraphs.any((p) => p.text == '继承标题'));
    expect(title.x, 731520);
    expect(title.anchor, 'b');
    final run = title.paragraphs.single.runs.single;
    expect(run.sizePt, 40);
    expect(run.bold, isTrue);
    expect(run.colorArgb, 0xFF111111);
    expect(title.paragraphs.single.align, 'ctr');
    final grouped = slide.shapes.firstWhere((s) => s.fillArgb == 0xFF3366CC);
    expect(grouped.x, 609600);
    expect(grouped.cx, 1219200);
    final table = slide.shapes.firstWhere((s) => s.isTable);
    expect(table.tableRows!.single.length, 2);
    expect(table.tableRows!.single.first.paragraphs.single.text, 'A1');
  });
}
