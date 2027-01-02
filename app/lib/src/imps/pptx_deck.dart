// MED-IARY CONTRACT
// 职责：pptx/ppsx 放映解析（2026-12-28 业主定：pptx 打不开，补放映功能）。
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT
/// pptx/ppsx 放映解析（2026-12-28 业主定：pptx 打不开，补放映功能；
/// 2026-12-30 补强：业主反馈「查看很拉」）。
///
/// 拉的根源（查实）：旧版只读幻灯片自身 XML——占位符形状常无 xfrm
/// （位置/字号/颜色全在版式/母版里）被整块丢弃；主题色 schemeClr
/// 不解析、母版背景与装饰不画、组合形状不进、表格拍平、图片裁切
/// 不认。本版补：版式/母版占位符继承（几何+层级样式）、母版/版式
/// 背景与装饰形状、主题色+clrMap、组合形状坐标映射、表格行列、
/// bodyPr 锚点/内边距、段落行距/段距/项目符号、run 斜体/下划线/
/// 字体、图片 srcRect 裁切、形状旋转/翻转。
/// 仍不还原：动画、图表、SmartArt、渐变/阴影/三维、字体嵌入。
/// 放映是「看内容」，不是冒充 PowerPoint 排版引擎。
library;

import 'dart:convert';
import 'dart:typed_data';

class DeckTextRun {
  const DeckTextRun(this.text,
      {this.sizePt = 18,
      this.bold = false,
      this.italic = false,
      this.underline = false,
      this.colorArgb,
      this.fontFamily});
  final String text;
  final double sizePt;
  final bool bold;
  final bool italic;
  final bool underline;
  final int? colorArgb;
  final String? fontFamily;
}

class DeckParagraph {
  const DeckParagraph(this.runs,
      {this.align = 'l',
      this.level = 0,
      this.bullet,
      this.spaceBeforePt = 0,
      this.spaceAfterPt = 0,
      this.lineSpacing = 1.25,
      this.indentEmu = 0});
  final List<DeckTextRun> runs;
  final String align;
  final int level;

  /// 项目符号字符；null = 无符号（buNone 或未声明且无继承）。
  final String? bullet;
  final double spaceBeforePt;
  final double spaceAfterPt;

  /// 行高倍数（lnSpc spcPct/100000；spcPts 时按字号折算近似）。
  final double lineSpacing;
  final double indentEmu;
  String get text => runs.map((r) => r.text).join();
}

class DeckTableCell {
  const DeckTableCell({this.paragraphs = const [], this.fillArgb, this.span = 1});
  final List<DeckParagraph> paragraphs;
  final int? fillArgb;
  final int span;
}

class DeckShape {
  const DeckShape({
    required this.x,
    required this.y,
    required this.cx,
    required this.cy,
    this.fillArgb,
    this.paragraphs = const [],
    this.imageBytes,
    this.rotationDeg = 0,
    this.flipH = false,
    this.flipV = false,
    this.anchor = 't',
    this.insetL = 91440,
    this.insetT = 45720,
    this.insetR = 91440,
    this.insetB = 45720,
    this.cropL = 0,
    this.cropT = 0,
    this.cropR = 0,
    this.cropB = 0,
    this.tableRows,
    this.colWidthsEmu = const [],
  });
  final double x, y, cx, cy;
  final int? fillArgb;
  final List<DeckParagraph> paragraphs;
  final Uint8List? imageBytes;
  final double rotationDeg;
  final bool flipH, flipV;

  /// bodyPr anchor：t/ctr/b。
  final String anchor;
  final double insetL, insetT, insetR, insetB;

  /// 图片 srcRect 裁切比例 0..1。
  final double cropL, cropT, cropR, cropB;
  final List<List<DeckTableCell>>? tableRows;
  final List<double> colWidthsEmu;
  bool get isImage => imageBytes != null;
  bool get isTable => tableRows != null;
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

typedef DeckEntryReader = Future<Uint8List?> Function(String name);

/* ---------------- 基础工具 ---------------- */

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

/// 取 [xml] 中第一个 `<tag ...>...</tag>` 的内层（同名嵌套按深度配平）。
String? _inner(String xml, String tag) {
  final open = RegExp('<$tag(\\s[^>]*)?>').firstMatch(xml);
  if (open == null) return null;
  if (open.group(0)!.endsWith('/>')) return '';
  var depth = 1;
  final re = RegExp('<(/?)$tag(\\s[^>]*)?(/?)>');
  for (final m in re.allMatches(xml, open.end)) {
    if (m.group(1) == '/') {
      if (--depth == 0) return xml.substring(open.end, m.start);
    } else if (m.group(3) != '/') {
      depth++;
    }
  }
  return null;
}

/// 顶层切分 spTree 子元素（sp/pic/grpSp/graphicFrame/cxnSp），按深度配平，
/// 组合形状的嵌套子元素留在块内递归处理。
List<(String, String)> _shapeBlocks(String xml) {
  final out = <(String, String)>[];
  final re = RegExp(r'<p:(sp|pic|grpSp|graphicFrame|cxnSp)(\s[^>]*)?>');
  var i = 0;
  while (true) {
    final m = re.firstMatch(xml.substring(i));
    if (m == null) break;
    final start = i + m.start;
    final kind = m.group(1)!;
    if (m.group(0)!.endsWith('/>')) {
      i = i + m.end;
      continue;
    }
    var depth = 1;
    final tagRe = RegExp('<(/?)p:$kind(\\s[^>]*)?(/?)>');
    var end = -1;
    for (final t in tagRe.allMatches(xml, i + m.end)) {
      if (t.group(1) == '/') {
        if (--depth == 0) {
          end = t.end;
          break;
        }
      } else if (t.group(3) != '/') {
        depth++;
      }
    }
    if (end < 0) break;
    out.add((kind, xml.substring(start, end)));
    i = end;
  }
  return out;
}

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

/* ---------------- 主题色 ---------------- */

class _Theme {
  _Theme(this.scheme, this.clrMap);
  final Map<String, int> scheme; // dk1/lt1/dk2/lt2/accent1..6/hlink/folHlink
  final Map<String, String> clrMap; // bg1->lt1 等
}

int _applyColorMods(int argb, String xml) {
  var r = (argb >> 16) & 0xFF, g = (argb >> 8) & 0xFF, b = argb & 0xFF;
  var a = (argb >> 24) & 0xFF;
  double? pct(String tag) {
    final m = RegExp('<a:$tag val="(\\d+)"').firstMatch(xml);
    return m == null ? null : int.parse(m.group(1)!) / 100000.0;
  }

  final tint = pct('tint');
  if (tint != null) {
    r = (r + (255 - r) * tint).round();
    g = (g + (255 - g) * tint).round();
    b = (b + (255 - b) * tint).round();
  }
  final shade = pct('shade');
  if (shade != null) {
    r = (r * shade).round();
    g = (g * shade).round();
    b = (b * shade).round();
  }
  // lumMod/lumOff 近似为整体缩放+偏移（够区分深浅层级）。
  final lumMod = pct('lumMod');
  final lumOff = pct('lumOff');
  if (lumMod != null || lumOff != null) {
    int f(int c) =>
        (c * (lumMod ?? 1) + 255 * (lumOff ?? 0)).round().clamp(0, 255);
    r = f(r);
    g = f(g);
    b = f(b);
  }
  final alpha = pct('alpha');
  if (alpha != null) a = (255 * alpha).round().clamp(0, 255);
  return (a << 24) | (r << 16) | (g << 8) | b;
}

/// 在 [xml] 里找第一个颜色声明并解析（srgb/scheme/sys）。
int? _colorIn(String xml, _Theme? theme) {
  final srgb = RegExp(r'<a:srgbClr val="([0-9A-Fa-f]{6})"[^>]*>(.*?)</a:srgbClr>',
          dotAll: true)
      .firstMatch(xml);
  final srgbSelf =
      RegExp(r'<a:srgbClr val="([0-9A-Fa-f]{6})"\s*/>').firstMatch(xml);
  final scheme = RegExp(r'<a:schemeClr val="(\w+)"[^>]*>(.*?)</a:schemeClr>',
          dotAll: true)
      .firstMatch(xml);
  final schemeSelf =
      RegExp(r'<a:schemeClr val="(\w+)"\s*/>').firstMatch(xml);
  final sys = RegExp(r'<a:sysClr[^>]*lastClr="([0-9A-Fa-f]{6})"').firstMatch(xml);
  // 取位置最靠前的一个，避免把后面的字色当填充。
  final cands = <(int, int?)>[
    if (srgb != null)
      (srgb.start,
          _applyColorMods(0xFF000000 | int.parse(srgb.group(1)!, radix: 16), srgb.group(2)!)),
    if (srgbSelf != null)
      (srgbSelf.start, 0xFF000000 | int.parse(srgbSelf.group(1)!, radix: 16)),
    if (sys != null)
      (sys.start, 0xFF000000 | int.parse(sys.group(1)!, radix: 16)),
    if (scheme != null || schemeSelf != null)
      () {
        final m = scheme ?? schemeSelf!;
        final name = m.group(1)!;
        final mapped = theme?.clrMap[name] ?? name;
        final base = theme?.scheme[mapped];
        return (
          m.start,
          base == null
              ? null
              : _applyColorMods(base, scheme?.group(2) ?? '')
        );
      }(),
  ]..sort((a, b) => a.$1.compareTo(b.$1));
  return cands.isEmpty ? null : cands.first.$2;
}

_Theme? _parseTheme(String themeXml, String masterXml) {
  if (themeXml.isEmpty && masterXml.isEmpty) return null;
  final scheme = <String, int>{};
  final schemeXml = _inner(themeXml, 'a:clrScheme') ?? '';
  for (final name in [
    'dk1', 'lt1', 'dk2', 'lt2',
    'accent1', 'accent2', 'accent3', 'accent4', 'accent5', 'accent6',
    'hlink', 'folHlink',
  ]) {
    final inner = _inner(schemeXml, 'a:$name');
    if (inner == null) continue;
    final c = _colorIn(inner, null);
    if (c != null) scheme[name] = c;
  }
  final clrMap = <String, String>{
    'bg1': 'lt1', 'tx1': 'dk1', 'bg2': 'lt2', 'tx2': 'dk2',
  };
  final cm = RegExp(r'<p:clrMap\b[^>]*>').firstMatch(masterXml);
  if (cm != null) clrMap.addAll(_attrs(cm.group(0)!));
  return _Theme(scheme, clrMap);
}

/* ---------------- 占位符继承 ---------------- */

class _LevelStyle {
  double? sizePt;
  bool? bold;
  int? colorArgb;
  String? align;
  String? bullet; // '' = 明确无符号
  String? fontFamily;
}

class _Placeholder {
  double? x, y, cx, cy;
  final Map<int, _LevelStyle> levels = {};
  String? anchor;
}

class _Inherit {
  _Theme? theme;
  int? backgroundArgb;
  final List<DeckShape> decor = [];
  final Map<String, _Placeholder> placeholders = {}; // 'type|idx' 与 'type'
}

_LevelStyle _levelStyleOf(String lvlXml, _Theme? theme) {
  final st = _LevelStyle();
  final pPr = RegExp(r'<a:defPPr\b[^>]*>').firstMatch(lvlXml);
  if (pPr != null) st.align = _attrs(pPr.group(0)!)['algn'];
  if (lvlXml.contains('<a:buNone')) {
    st.bullet = '';
  } else {
    final bu = RegExp(r'<a:buChar char="([^"]*)"').firstMatch(lvlXml);
    if (bu != null) st.bullet = _unescape(bu.group(1)!);
    if (lvlXml.contains('<a:buAutoNum')) st.bullet = '•';
  }
  final defRPr = _inner(lvlXml, 'a:defRPr') ?? '';
  final defTag = RegExp(r'<a:defRPr\b[^>]*>').firstMatch(lvlXml);
  if (defTag != null) {
    final a = _attrs(defTag.group(0)!);
    final sz = double.tryParse(a['sz'] ?? '');
    if (sz != null) st.sizePt = sz / 100;
    if (a['b'] != null) st.bold = a['b'] == '1';
  }
  final fill = _inner(defRPr, 'a:solidFill');
  if (fill != null) st.colorArgb = _colorIn(fill, theme);
  final latin = RegExp(r'<a:latin typeface="([^"]*)"').firstMatch(defRPr);
  if (latin != null && latin.group(1)!.isNotEmpty) {
    st.fontFamily = latin.group(1);
  }
  return st;
}

Map<int, _LevelStyle> _lstStyles(String txBodyOrStyle, _Theme? theme) {
  final out = <int, _LevelStyle>{};
  for (var lvl = 1; lvl <= 9; lvl++) {
    final inner = _inner(txBodyOrStyle, 'a:lvl${lvl}pPr');
    if (inner != null) out[lvl - 1] = _levelStyleOf(inner, theme);
  }
  return out;
}

(String?, String?) _phOf(String block) {
  final ph = RegExp(r'<p:ph\b[^>]*>').firstMatch(block);
  if (ph == null) return (null, null);
  final a = _attrs(ph.group(0)!);
  return (a['type'] ?? 'body', a['idx']);
}

({double x, double y, double cx, double cy, double rot, bool flipH, bool flipV})?
    _xfrmOf(String block) {
  // graphicFrame 用 p:xfrm，其余 a:xfrm；找不到就全块找 off/ext。
  final xfrm = _inner(block, 'a:xfrm') ?? _inner(block, 'p:xfrm') ?? block;
  final off = RegExp(r'<a:off\b[^>]*>').firstMatch(xfrm);
  final ext = RegExp(r'<a:ext\b[^>]*>').firstMatch(xfrm);
  if (off == null || ext == null) return null;
  final oa = _attrs(off.group(0)!);
  final ea = _attrs(ext.group(0)!);
  final cx = double.tryParse(ea['cx'] ?? '') ?? 0;
  final cy = double.tryParse(ea['cy'] ?? '') ?? 0;
  if (cx <= 0 || cy <= 0) return null;
  final tag = RegExp(r'<a:xfrm\b[^>]*>').firstMatch(block);
  final ta = tag == null ? const <String, String>{} : _attrs(tag.group(0)!);
  return (
    x: double.tryParse(oa['x'] ?? '') ?? 0,
    y: double.tryParse(oa['y'] ?? '') ?? 0,
    cx: cx,
    cy: cy,
    rot: (double.tryParse(ta['rot'] ?? '') ?? 0) / 60000.0,
    flipH: ta['flipH'] == '1',
    flipV: ta['flipV'] == '1',
  );
}

/* ---------------- 主解析 ---------------- */

/// 解析整份 pptx。不是 OOXML 演示包返回 null。
/// [maxSlides] 给缩略图首图用：只解析前几页，不为一张卡片读完整份稿。
Future<PptxDeck?> parsePptxDeck(DeckEntryReader read,
    {int? maxSlides}) async {
  final presXml = _xmlText(await read('ppt/presentation.xml'));
  if (presXml.isEmpty) return null;
  var widthEmu = 12192000.0;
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
  final paths =
      maxSlides == null ? slidePaths : slidePaths.take(maxSlides).toList();

  // 母版/主题只读一次（多母版稿取第一份，够看内容）。
  _Inherit? inheritCache;
  Future<_Inherit> inheritFor(Map<String, String> slideRels) async {
    if (inheritCache != null) return inheritCache!;
    final inh = _Inherit();
    String? layoutPath;
    for (final t in slideRels.values) {
      if (t.contains('slideLayouts/')) layoutPath = t;
    }
    var layoutXml = '';
    var masterXml = '';
    Map<String, String> layoutRels = {};
    if (layoutPath != null) {
      layoutXml = _xmlText(await read(layoutPath));
      final dir = layoutPath.substring(0, layoutPath.lastIndexOf('/'));
      final name = layoutPath.substring(layoutPath.lastIndexOf('/') + 1);
      layoutRels =
          _rels(_xmlText(await read('$dir/_rels/$name.rels')), dir);
    }
    String? masterPath;
    for (final t in layoutRels.values) {
      if (t.contains('slideMasters/')) masterPath = t;
    }
    masterPath ??= presRels.values
        .where((t) => t.contains('slideMasters/'))
        .firstOrNull;
    Map<String, String> masterRels = {};
    if (masterPath != null) {
      masterXml = _xmlText(await read(masterPath));
      final dir = masterPath.substring(0, masterPath.lastIndexOf('/'));
      final name = masterPath.substring(masterPath.lastIndexOf('/') + 1);
      masterRels =
          _rels(_xmlText(await read('$dir/_rels/$name.rels')), dir);
    }
    var themeXml = '';
    for (final t in masterRels.values) {
      if (t.contains('theme/')) themeXml = _xmlText(await read(t));
    }
    if (themeXml.isEmpty) {
      themeXml = _xmlText(await read('ppt/theme/theme1.xml'));
    }
    inh.theme = _parseTheme(themeXml, masterXml);

    // 背景：版式优先于母版（幻灯片自身在 _parseSlide 里再覆盖）。
    inh.backgroundArgb = _bgOf(layoutXml, inh.theme) ??
        _bgOf(masterXml, inh.theme);

    // 母版 txStyles 作层级样式底（title/body/other）。
    final txStyles = _inner(masterXml, 'p:txStyles') ?? '';
    void seedStyles(String tag, List<String> types) {
      final inner = _inner(txStyles, tag);
      if (inner == null) return;
      final levels = _lstStyles(inner, inh.theme);
      for (final t in types) {
        inh.placeholders.putIfAbsent(t, _Placeholder.new).levels
            .addAll(levels);
      }
    }

    seedStyles('p:titleStyle', ['title', 'ctrTitle']);
    seedStyles('p:bodyStyle', ['body', 'subTitle']);
    seedStyles('p:otherStyle', ['body']);

    // 母版→版式：占位符几何/样式后者覆盖，装饰形状依次垫底。
    for (final (xml, rels) in [(masterXml, masterRels), (layoutXml, layoutRels)]) {
      if (xml.isEmpty) continue;
      final tree = _inner(xml, 'p:spTree') ?? xml;
      for (final (kind, block) in _shapeBlocks(tree)) {
        final (phType, phIdx) = _phOf(block);
        if (phType != null) {
          for (final key in [
            if (phIdx != null) '$phType|$phIdx',
            phType,
          ]) {
            final ph = inh.placeholders.putIfAbsent(key, _Placeholder.new);
            final xf = _xfrmOf(block);
            if (xf != null) {
              ph.x = xf.x;
              ph.y = xf.y;
              ph.cx = xf.cx;
              ph.cy = xf.cy;
            }
            final txBody = _inner(block, 'p:txBody');
            if (txBody != null) {
              ph.levels.addAll(_lstStyles(txBody, inh.theme));
              final bodyPr = RegExp(r'<a:bodyPr\b[^>]*>').firstMatch(txBody);
              if (bodyPr != null) {
                ph.anchor = _attrs(bodyPr.group(0)!)['anchor'];
              }
            }
          }
          continue; // 占位符提示文字不画
        }
        final shapes = await _parseShapes(
            [(kind, block)], rels, read, inh, widthEmu, heightEmu,
            decor: true);
        inh.decor.addAll(shapes);
      }
    }
    inheritCache = inh;
    return inh;
  }

  final slides = <DeckSlide>[];
  for (final path in paths) {
    final xml = _xmlText(await read(path));
    final dir = path.substring(0, path.lastIndexOf('/'));
    final name = path.substring(path.lastIndexOf('/') + 1);
    final rels = _rels(_xmlText(await read('$dir/_rels/$name.rels')), dir);
    if (xml.isEmpty) {
      slides.add(const DeckSlide());
      continue;
    }
    final inh = await inheritFor(rels);
    slides.add(await _parseSlide(xml, rels, read, inh, widthEmu, heightEmu));
  }
  return PptxDeck(widthEmu: widthEmu, heightEmu: heightEmu, slides: slides);
}

int? _bgOf(String xml, _Theme? theme) {
  final bg = _inner(xml, 'p:bg');
  if (bg == null) return null;
  final fill = _inner(bg, 'a:solidFill');
  return fill == null ? null : _colorIn(fill, theme);
}

Future<DeckSlide> _parseSlide(String xml, Map<String, String> rels,
    DeckEntryReader read, _Inherit inh, double wEmu, double hEmu) async {
  final bg = _bgOf(xml, inh.theme) ?? inh.backgroundArgb;
  final tree = _inner(xml, 'p:spTree') ?? xml;
  final shapes = await _parseShapes(
      _shapeBlocks(tree), rels, read, inh, wEmu, hEmu);
  return DeckSlide(
      backgroundArgb: bg, shapes: [...inh.decor, ...shapes]);
}

/// 占位符无继承几何时的兜底版式（按 16:9 比例折算），宁可位置粗糙
/// 也不能把标题正文整块丢掉——旧版「很拉」的主因就是丢。
({double x, double y, double cx, double cy}) _phFallback(
    String type, double w, double h) {
  return switch (type) {
    'title' => (x: w * 0.06, y: h * 0.05, cx: w * 0.88, cy: h * 0.16),
    'ctrTitle' => (x: w * 0.1, y: h * 0.32, cx: w * 0.8, cy: h * 0.2),
    'subTitle' => (x: w * 0.1, y: h * 0.54, cx: w * 0.8, cy: h * 0.14),
    _ => (x: w * 0.06, y: h * 0.24, cx: w * 0.88, cy: h * 0.68),
  };
}

Future<List<DeckShape>> _parseShapes(
    List<(String, String)> blocks,
    Map<String, String> rels,
    DeckEntryReader read,
    _Inherit inh,
    double wEmu,
    double hEmu,
    {bool decor = false}) async {
  final out = <DeckShape>[];
  for (final (kind, block) in blocks) {
    if (kind == 'grpSp') {
      out.addAll(await _parseGroup(block, rels, read, inh, wEmu, hEmu));
      continue;
    }
    final (phType, phIdx) = _phOf(block);
    final ph = phType == null
        ? null
        : (inh.placeholders['$phType|${phIdx ?? ''}'] ??
            inh.placeholders[phType]);
    var xf = _xfrmOf(block);
    if (xf == null && ph != null && ph.cx != null) {
      xf = (
        x: ph.x ?? 0,
        y: ph.y ?? 0,
        cx: ph.cx!,
        cy: ph.cy!,
        rot: 0.0,
        flipH: false,
        flipV: false
      );
    }
    if (xf == null && phType != null) {
      final f = _phFallback(phType, wEmu, hEmu);
      xf = (x: f.x, y: f.y, cx: f.cx, cy: f.cy, rot: 0.0, flipH: false, flipV: false);
    }
    if (xf == null) continue;

    if (kind == 'pic') {
      final embed =
          RegExp(r'r:embed="([^"]+)"').firstMatch(block)?.group(1);
      final target = embed == null ? null : rels[embed];
      final bytes = target == null ? null : await read(target);
      if (bytes == null || bytes.isEmpty) continue;
      final src = RegExp(r'<a:srcRect\b[^>]*>').firstMatch(block);
      final sa = src == null ? const <String, String>{} : _attrs(src.group(0)!);
      double crop(String k) =>
          ((double.tryParse(sa[k] ?? '') ?? 0) / 100000).clamp(0.0, 0.95);
      out.add(DeckShape(
        x: xf.x, y: xf.y, cx: xf.cx, cy: xf.cy,
        imageBytes: bytes,
        rotationDeg: xf.rot, flipH: xf.flipH, flipV: xf.flipV,
        cropL: crop('l'), cropT: crop('t'),
        cropR: crop('r'), cropB: crop('b'),
      ));
      continue;
    }

    if (kind == 'graphicFrame' && block.contains('<a:tbl>')) {
      final table = _parseTable(block, inh);
      if (table != null) {
        out.add(DeckShape(
          x: xf.x, y: xf.y, cx: xf.cx, cy: xf.cy,
          tableRows: table.$1, colWidthsEmu: table.$2,
          rotationDeg: xf.rot,
        ));
        continue;
      }
    }

    // 填充：spPr 里的 solidFill（txBody 里的字色不算填充）。
    int? fill;
    final spPrEnd = block.indexOf('<p:txBody>');
    final spPr = spPrEnd >= 0 ? block.substring(0, spPrEnd) : block;
    final fillXml = _inner(spPr, 'a:solidFill');
    if (fillXml != null) fill = _colorIn(fillXml, inh.theme);

    final txBody = _inner(block, 'p:txBody') ?? '';
    var anchor = ph?.anchor ?? 't';
    var inL = 91440.0, inT = 45720.0, inR = 91440.0, inB = 45720.0;
    final bodyPr = RegExp(r'<a:bodyPr\b[^>]*>').firstMatch(txBody);
    if (bodyPr != null) {
      final a = _attrs(bodyPr.group(0)!);
      anchor = a['anchor'] ?? anchor;
      inL = double.tryParse(a['lIns'] ?? '') ?? inL;
      inT = double.tryParse(a['tIns'] ?? '') ?? inT;
      inR = double.tryParse(a['rIns'] ?? '') ?? inR;
      inB = double.tryParse(a['bIns'] ?? '') ?? inB;
    }
    // normAutofit 字号缩放（标题塞不下时 PowerPoint 自动缩字）。
    var fontScale = 1.0;
    final autofit = RegExp(r'<a:normAutofit\b[^>]*>').firstMatch(txBody);
    if (autofit != null) {
      final fs = double.tryParse(
          _attrs(autofit.group(0)!)['fontScale'] ?? '');
      if (fs != null && fs > 0) fontScale = fs / 100000;
    }
    final ownLevels = _lstStyles(txBody, inh.theme);
    final paragraphs = _parseParagraphs(txBody, inh.theme,
        inherited: ph?.levels ?? const {},
        own: ownLevels,
        fontScale: fontScale);
    if (fill == null &&
        paragraphs.every((p) => p.text.trim().isEmpty)) {
      continue;
    }
    out.add(DeckShape(
      x: xf.x, y: xf.y, cx: xf.cx, cy: xf.cy,
      fillArgb: fill,
      paragraphs: paragraphs,
      rotationDeg: xf.rot, flipH: xf.flipH, flipV: xf.flipV,
      anchor: anchor,
      insetL: inL, insetT: inT, insetR: inR, insetB: inB,
    ));
  }
  return out;
}

Future<List<DeckShape>> _parseGroup(String block, Map<String, String> rels,
    DeckEntryReader read, _Inherit inh, double wEmu, double hEmu) async {
  final grpPr = _inner(block, 'p:grpSpPr') ?? '';
  final xfrm = _inner(grpPr, 'a:xfrm') ?? '';
  double attrOf(String tag, String key) {
    final m = RegExp('<a:$tag\\b[^>]*>').firstMatch(xfrm);
    return m == null
        ? 0
        : double.tryParse(_attrs(m.group(0)!)[key] ?? '') ?? 0;
  }

  final offX = attrOf('off', 'x'), offY = attrOf('off', 'y');
  final extX = attrOf('ext', 'cx'), extY = attrOf('ext', 'cy');
  final chX = attrOf('chOff', 'x'), chY = attrOf('chOff', 'y');
  final chCx = attrOf('chExt', 'cx'), chCy = attrOf('chExt', 'cy');
  final sx = chCx > 0 ? extX / chCx : 1.0;
  final sy = chCy > 0 ? extY / chCy : 1.0;
  final inner = block.substring(block.indexOf('</p:grpSpPr>') + 12);
  final children =
      await _parseShapes(_shapeBlocks(inner), rels, read, inh, wEmu, hEmu);
  return [
    for (final s in children)
      DeckShape(
        x: offX + (s.x - chX) * sx,
        y: offY + (s.y - chY) * sy,
        cx: s.cx * sx,
        cy: s.cy * sy,
        fillArgb: s.fillArgb,
        paragraphs: s.paragraphs,
        imageBytes: s.imageBytes,
        rotationDeg: s.rotationDeg,
        flipH: s.flipH,
        flipV: s.flipV,
        anchor: s.anchor,
        insetL: s.insetL * sx,
        insetT: s.insetT * sy,
        insetR: s.insetR * sx,
        insetB: s.insetB * sy,
        cropL: s.cropL, cropT: s.cropT, cropR: s.cropR, cropB: s.cropB,
        tableRows: s.tableRows,
        colWidthsEmu: s.colWidthsEmu,
      ),
  ];
}

(List<List<DeckTableCell>>, List<double>)? _parseTable(
    String block, _Inherit inh) {
  final tbl = _inner(block, 'a:tbl');
  if (tbl == null) return null;
  final cols = <double>[];
  for (final m in RegExp(r'<a:gridCol\b[^>]*>').allMatches(tbl)) {
    cols.add(double.tryParse(_attrs(m.group(0)! )['w'] ?? '') ?? 0);
  }
  final rows = <List<DeckTableCell>>[];
  for (final rm in RegExp(r'<a:tr\b[^>]*>(.*?)</a:tr>', dotAll: true)
      .allMatches(tbl)) {
    final cells = <DeckTableCell>[];
    for (final cm in RegExp(r'<a:tc\b([^>]*)>(.*?)</a:tc>', dotAll: true)
        .allMatches(rm.group(1)!)) {
      final a = _attrs(cm.group(1)!);
      if (a['hMerge'] == '1' || a['vMerge'] == '1') continue;
      final body = cm.group(2)!;
      final txBody = _inner(body, 'a:txBody') ?? body;
      int? fill;
      final tcPr = _inner(body, 'a:tcPr');
      if (tcPr != null) {
        final f = _inner(tcPr, 'a:solidFill');
        if (f != null) fill = _colorIn(f, inh.theme);
      }
      cells.add(DeckTableCell(
        paragraphs: _parseParagraphs(txBody, inh.theme),
        fillArgb: fill,
        span: int.tryParse(a['gridSpan'] ?? '') ?? 1,
      ));
    }
    if (cells.isNotEmpty) rows.add(cells);
  }
  return rows.isEmpty ? null : (rows, cols);
}

List<DeckParagraph> _parseParagraphs(String txBody, _Theme? theme,
    {Map<int, _LevelStyle> inherited = const {},
    Map<int, _LevelStyle> own = const {},
    double fontScale = 1.0}) {
  final out = <DeckParagraph>[];
  for (final pm in RegExp(r'<a:p>(.*?)</a:p>', dotAll: true).allMatches(txBody)) {
    final p = pm.group(1)!;
    final pPrTag = RegExp(r'<a:pPr\b[^>]*>').firstMatch(p);
    final pa = pPrTag == null ? const <String, String>{} : _attrs(pPrTag.group(0)!);
    final level = int.tryParse(pa['lvl'] ?? '') ?? 0;
    final inh = inherited[level];
    final ownLvl = own[level];
    final align = pa['algn'] ?? ownLvl?.align ?? inh?.align ?? 'l';

    // 项目符号：段落声明 > 本形状 lstStyle > 继承。
    String? bullet;
    bool bulletSet = false;
    void takeBullet(String? b) {
      if (b != null) {
        bullet = b.isEmpty ? null : b;
        bulletSet = true;
      }
    }

    takeBullet(inh?.bullet);
    takeBullet(ownLvl?.bullet);
    if (p.contains('<a:buNone')) {
      bullet = null;
      bulletSet = true;
    } else {
      final bu = RegExp(r'<a:buChar char="([^"]*)"').firstMatch(p);
      if (bu != null) {
        bullet = _unescape(bu.group(1)!);
        bulletSet = true;
      } else if (p.contains('<a:buAutoNum')) {
        bullet = '•';
        bulletSet = true;
      }
    }
    if (!bulletSet) bullet = null;

    double spacingPt(String tag) {
      final inner = _inner(p, 'a:$tag');
      if (inner == null) return 0;
      final pts = RegExp(r'<a:spcPts val="(\d+)"').firstMatch(inner);
      return pts == null ? 0 : int.parse(pts.group(1)!) / 100;
    }

    var lineSpacing = 1.25;
    final ln = _inner(p, 'a:lnSpc');
    if (ln != null) {
      final pct = RegExp(r'<a:spcPct val="(\d+)"').firstMatch(ln);
      if (pct != null) lineSpacing = int.parse(pct.group(1)!) / 100000 * 1.2;
    }

    final defSz = RegExp(r'<a:defRPr[^>]*\bsz="(\d+)"').firstMatch(p);
    final fallbackPt = defSz != null
        ? int.parse(defSz.group(1)!) / 100.0
        : (ownLvl?.sizePt ?? inh?.sizePt ?? 18.0);
    final runs = <DeckTextRun>[];
    for (final rm in RegExp(r'<a:r>(.*?)</a:r>', dotAll: true).allMatches(p)) {
      final r = rm.group(1)!;
      final t = RegExp(r'<a:t>(.*?)</a:t>', dotAll: true).firstMatch(r);
      if (t == null) continue;
      final text = _unescape(t.group(1)!);
      if (text.isEmpty) continue;
      final rPr = _inner(r, 'a:rPr') ?? '';
      final rPrTag = RegExp(r'<a:rPr\b[^>]*>').firstMatch(r);
      final ra = rPrTag == null ? const <String, String>{} : _attrs(rPrTag.group(0)!);
      final sz = double.tryParse(ra['sz'] ?? '');
      final fill = _inner(rPr, 'a:solidFill');
      final latin = RegExp(r'<a:latin typeface="([^"]*)"').firstMatch(rPr);
      runs.add(DeckTextRun(
        text,
        sizePt: (sz == null ? fallbackPt : sz / 100.0) * fontScale,
        bold: ra['b'] != null ? ra['b'] == '1' : (ownLvl?.bold ?? inh?.bold ?? false),
        italic: ra['i'] == '1',
        underline: (ra['u'] ?? 'none') != 'none',
        colorArgb: fill != null
            ? _colorIn(fill, theme)
            : (ownLvl?.colorArgb ?? inh?.colorArgb),
        fontFamily: (latin != null && latin.group(1)!.isNotEmpty)
            ? latin.group(1)
            : (ownLvl?.fontFamily ?? inh?.fontFamily),
      ));
    }
    // a:fld（页码/日期域）当普通文本收。
    for (final fm in RegExp(r'<a:fld\b[^>]*>(.*?)</a:fld>', dotAll: true)
        .allMatches(p)) {
      final t = RegExp(r'<a:t>(.*?)</a:t>', dotAll: true)
          .firstMatch(fm.group(1)!);
      if (t != null && t.group(1)!.isNotEmpty) {
        runs.add(DeckTextRun(_unescape(t.group(1)!),
            sizePt: fallbackPt * fontScale));
      }
    }
    if (runs.isEmpty && p.contains('<a:br')) {
      out.add(const DeckParagraph([DeckTextRun('')]));
    } else if (runs.isNotEmpty) {
      out.add(DeckParagraph(runs,
          align: align,
          level: level,
          bullet: bullet,
          spaceBeforePt: spacingPt('spcBef'),
          spaceAfterPt: spacingPt('spcAft'),
          lineSpacing: lineSpacing,
          indentEmu: double.tryParse(pa['marL'] ?? '') ?? level * 228600));
    }
  }
  return out;
}
