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
