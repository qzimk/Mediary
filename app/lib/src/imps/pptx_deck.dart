/// pptx/ppsx 放映解析（2026-12-28 业主定：pptx 打不开，补放映功能）。
///
/// 只解析 OOXML 包里放映需要的部分：幻灯片顺序与尺寸、每页形状的
/// 位置/填充/文本（字号、粗细、颜色、对齐）、图片。母版/版式继承、
/// 动画、图表、SmartArt 不还原——放映是「看内容」，不是冒充 PowerPoint
/// 排版引擎；还原不了的元素不编造，整页仍可读。纯逻辑，条目读取由
/// 调用方注入（zip 解包在管线层），可单测。
library;

import 'dart:convert';
import 'dart:typed_data';

/// 一段文字（同一样式的一串 run 合并）。
class DeckTextRun {
  const DeckTextRun(this.text,
      {this.sizePt = 18, this.bold = false, this.colorArgb});
  final String text;
  final double sizePt;
  final bool bold;

  /// 0xAARRGGBB；null = 跟随主题（渲染层给默认字色）。
  final int? colorArgb;
}

class DeckParagraph {
  const DeckParagraph(this.runs, {this.align = 'l'});
  final List<DeckTextRun> runs;

  /// l / ctr / r / just（OOXML algn 原值）。
  final String align;
  String get text => runs.map((r) => r.text).join();
}

/// 一页上的一个元素：文本框/形状或图片。坐标 EMU（914400 = 1 英寸）。
class DeckShape {
  const DeckShape({
    required this.x,
    required this.y,
    required this.cx,
    required this.cy,
    this.fillArgb,
    this.paragraphs = const [],
    this.imageBytes,
  });
  final double x, y, cx, cy;
  final int? fillArgb;
  final List<DeckParagraph> paragraphs;
  final Uint8List? imageBytes;
  bool get isImage => imageBytes != null;
}

class DeckSlide {
  const DeckSlide({this.backgroundArgb, this.shapes = const []});
  final int? backgroundArgb;
  final List<DeckShape> shapes;
}

class PptxDeck {
  const PptxDeck(
      {required this.widthEmu, required this.heightEmu, required this.slides});
  final double widthEmu;
  final double heightEmu;
  final List<DeckSlide> slides;
}

/// 条目读取：包内路径（如 `ppt/slides/slide1.xml`）→ 解压后字节。
typedef DeckEntryReader = Future<Uint8List?> Function(String name);

String _xmlText(Uint8List? b) =>
    b == null ? '' : utf8.decode(b, allowMalformed: true);

String _unescape(String s) => s
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAll('&#xA;', '\n')
    .replaceAll('&#10;', '\n')
    .replaceAll('&amp;', '&');

Map<String, String> _attrs(String tag) {
  final out = <String, String>{};
  for (final m in RegExp(r'([\w:]+)="([^"]*)"').allMatches(tag)) {
    out[m.group(1)!] = m.group(2)!;
  }
  return out;
}

int? _srgbIn(String xml) {
  final m = RegExp(r'<a:srgbClr val="([0-9A-Fa-f]{6})"').firstMatch(xml);
  if (m == null) return null;
  return 0xFF000000 | int.parse(m.group(1)!, radix: 16);
}

/// rels 文件 → Id → Target（已按 [baseDir] 归一成包内路径）。
Map<String, String> _rels(String xml, String baseDir) {
  final out = <String, String>{};
  for (final m in RegExp(r'<Relationship\b[^>]*>').allMatches(xml)) {
    final a = _attrs(m.group(0)!);
    final id = a['Id'];
    var target = a['Target'];
    if (id == null || target == null) continue;
    if (target.startsWith('/')) {
      target = target.substring(1);
    } else if (!target.contains('://')) {
      // 相对 ppt/ 或 ppt/slides/ 解析 ../
      final parts = baseDir.split('/').where((e) => e.isNotEmpty).toList();
      for (final seg in target.split('/')) {
        if (seg == '..') {
          if (parts.isNotEmpty) parts.removeLast();
        } else if (seg.isNotEmpty && seg != '.') {
          parts.add(seg);
        }
      }
      target = parts.join('/');
    }
    out[id] = target;
  }
  return out;
}

/// 解析整份 pptx。不是 OOXML 演示包返回 null（调用方给降级卡）。
Future<PptxDeck?> parsePptxDeck(DeckEntryReader read) async {
  final presXml = _xmlText(await read('ppt/presentation.xml'));
  if (presXml.isEmpty) return null;
  var widthEmu = 12192000.0; // 13.33in，16:9 默认
  var heightEmu = 6858000.0;
  final size = RegExp(r'<p:sldSz\b[^>]*>').firstMatch(presXml);
  if (size != null) {
    final a = _attrs(size.group(0)!);
    widthEmu = double.tryParse(a['cx'] ?? '') ?? widthEmu;
    heightEmu = double.tryParse(a['cy'] ?? '') ?? heightEmu;
  }
  final presRels =
      _rels(_xmlText(await read('ppt/_rels/presentation.xml.rels')), 'ppt');
  final slidePaths = <String>[];
  for (final m in RegExp(r'<p:sldId\b[^>]*>').allMatches(presXml)) {
    final rid = _attrs(m.group(0)!)['r:id'];
    final target = rid == null ? null : presRels[rid];
    if (target != null) slidePaths.add(target);
  }
  if (slidePaths.isEmpty) {
    // 没有顺序表就按 slideN 数字序兜底，宁可放映也不能打不开。
    for (var i = 1; i <= 500; i++) {
      final p = 'ppt/slides/slide$i.xml';
      if (await read(p) == null) {
        if (i > 1) break;
        continue;
      }
      slidePaths.add(p);
    }
  }
  if (slidePaths.isEmpty) return null;

  final slides = <DeckSlide>[];
  for (final path in slidePaths) {
    final xml = _xmlText(await read(path));
    if (xml.isEmpty) {
      slides.add(const DeckSlide());
      continue;
    }
    final dir = path.substring(0, path.lastIndexOf('/'));
    final name = path.substring(path.lastIndexOf('/') + 1);
    final rels =
        _rels(_xmlText(await read('$dir/_rels/$name.rels')), dir);
    slides.add(await _parseSlide(xml, rels, read));
  }
  return PptxDeck(widthEmu: widthEmu, heightEmu: heightEmu, slides: slides);
}

Future<DeckSlide> _parseSlide(
    String xml, Map<String, String> rels, DeckEntryReader read) async {
  int? bg;
  final bgAt = xml.indexOf('<p:bg>');
  if (bgAt >= 0) {
    final end = xml.indexOf('</p:bg>', bgAt);
    if (end > bgAt) bg = _srgbIn(xml.substring(bgAt, end));
  }
  final shapes = <DeckShape>[];
  // 形状与图片按文档顺序出现，逐个切块解析（p:sp / p:pic / p:graphicFrame
  // 只取其中的文本，表格文字也由此进放映）。
  final blockRe = RegExp(
      r'<p:(sp|pic|graphicFrame)\b[^>]*>(.*?)</p:\1>',
      dotAll: true);
  for (final m in blockRe.allMatches(xml)) {
    final kind = m.group(1)!;
    final body = m.group(2)!;
    final off = RegExp(r'<a:off\b[^>]*>').firstMatch(body);
    final ext = RegExp(r'<a:ext\b[^>]*>').firstMatch(body);
    if (off == null || ext == null) continue;
    final oa = _attrs(off.group(0)!);
    final ea = _attrs(ext.group(0)!);
    final x = double.tryParse(oa['x'] ?? '') ?? 0;
    final y = double.tryParse(oa['y'] ?? '') ?? 0;
    final cx = double.tryParse(ea['cx'] ?? '') ?? 0;
    final cy = double.tryParse(ea['cy'] ?? '') ?? 0;
    if (cx <= 0 || cy <= 0) continue;

    if (kind == 'pic') {
      final embed =
          RegExp(r'r:embed="([^"]+)"').firstMatch(body)?.group(1);
      final target = embed == null ? null : rels[embed];
      final bytes = target == null ? null : await read(target);
      if (bytes != null && bytes.isNotEmpty) {
        shapes.add(DeckShape(x: x, y: y, cx: cx, cy: cy, imageBytes: bytes));
      }
      continue;
    }
    // 填充：spPr 里的 solidFill（txBody 里的字色不算填充）。
    int? fill;
    final spPrEnd = body.indexOf('<p:txBody>');
    final spPr = spPrEnd >= 0 ? body.substring(0, spPrEnd) : body;
    final fillAt = spPr.indexOf('<a:solidFill>');
    if (fillAt >= 0) fill = _srgbIn(spPr.substring(fillAt));
    final paragraphs = _parseParagraphs(body);
    if (fill == null && paragraphs.every((p) => p.text.trim().isEmpty)) {
      continue;
    }
    shapes.add(DeckShape(
        x: x, y: y, cx: cx, cy: cy, fillArgb: fill, paragraphs: paragraphs));
  }
  return DeckSlide(backgroundArgb: bg, shapes: shapes);
}

List<DeckParagraph> _parseParagraphs(String body) {
  final out = <DeckParagraph>[];
  for (final pm in RegExp(r'<a:p>(.*?)</a:p>', dotAll: true).allMatches(body)) {
    final p = pm.group(1)!;
    final align =
        RegExp(r'<a:pPr[^>]*\balgn="(\w+)"').firstMatch(p)?.group(1) ?? 'l';
    // 段落默认字号（lstStyle/defRPr）作 run 无 sz 时的兜底。
    final defSz = RegExp(r'<a:defRPr[^>]*\bsz="(\d+)"').firstMatch(p);
    final fallbackPt =
        defSz == null ? 18.0 : (int.parse(defSz.group(1)!) / 100.0);
    final runs = <DeckTextRun>[];
    for (final rm in RegExp(r'<a:r>(.*?)</a:r>', dotAll: true).allMatches(p)) {
      final r = rm.group(1)!;
      final t = RegExp(r'<a:t>(.*?)</a:t>', dotAll: true).firstMatch(r);
      if (t == null) continue;
      final text = _unescape(t.group(1)!);
      if (text.isEmpty) continue;
      final rPr = RegExp(r'<a:rPr\b[^>]*>').firstMatch(r);
      final ra = rPr == null ? const <String, String>{} : _attrs(rPr.group(0)!);
      final sz = double.tryParse(ra['sz'] ?? '');
      runs.add(DeckTextRun(
        text,
        sizePt: sz == null ? fallbackPt : sz / 100.0,
        bold: ra['b'] == '1',
        colorArgb: _srgbIn(r),
      ));
    }
    // 换行符 a:br 当空段保留节奏。
    if (runs.isEmpty && p.contains('<a:br')) {
      out.add(const DeckParagraph([DeckTextRun('')]));
    } else if (runs.isNotEmpty) {
      out.add(DeckParagraph(runs, align: align));
    }
  }
  return out;
}
