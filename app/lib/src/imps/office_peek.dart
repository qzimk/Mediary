// MED-IARY CONTRACT
// 职责：Office/ODF 内容图解析（缩略图第一档补充，2026-12-28 业主定）：
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// Office/ODF 内容图解析（缩略图第一档补充，2026-12-28 业主定）：
/// 包内 preview 没有时，能截到表格/文档内图就截——xlsx/ods 解析首表
/// 前几行、docx/odt 解析首段文字，卡面画成内容图；解析不出才落
/// 软件图标（xlsx→Excel）。纯逻辑，XML 字符串进、peek 文本出。
library;

String _unescape(String s) => s
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAllMapped(RegExp(r'&#(\d+);'),
        (m) => String.fromCharCode(int.tryParse(m.group(1)!) ?? 32))
    .replaceAll('&amp;', '&');

List<String> _allText(String xml, String tag) => [
      for (final m
          in RegExp('<$tag(?:\\s[^>]*)?>([^<]*)</$tag>').allMatches(xml))
        _unescape(m.group(1)!),
    ];

/// xlsx 首表：sharedStrings + sheet XML → TSV（行 \\n、列 \\t）。
String? xlsxPeek(String? sharedStringsXml, String sheetXml) {
  final shared = <String>[];
  if (sharedStringsXml != null) {
    for (final si
        in RegExp(r'<si>(.*?)</si>', dotAll: true).allMatches(sharedStringsXml)) {
      shared.add(_allText(si.group(1)!, 't').join());
    }
  }
  final rows = <String>[];
  for (final row
      in RegExp(r'<row[^>]*>(.*?)</row>', dotAll: true).allMatches(sheetXml)) {
    final cells = <String>[];
    for (final c in RegExp(r'<c\b([^>]*)>(.*?)</c>', dotAll: true)
        .allMatches(row.group(1)!)) {
      final attrs = c.group(1)!;
      final body = c.group(2)!;
      if (attrs.contains('t="s"')) {
        final v = RegExp(r'<v>([^<]*)</v>').firstMatch(body)?.group(1);
        final idx = int.tryParse(v ?? '');
        cells.add(idx != null && idx >= 0 && idx < shared.length
            ? shared[idx]
            : '');
      } else if (attrs.contains('t="inlineStr"') ||
          attrs.contains('t="str"')) {
        cells.add(_allText(body, 't').join());
      } else {
        cells.add(RegExp(r'<v>([^<]*)</v>').firstMatch(body)?.group(1) ?? '');
      }
      if (cells.length >= 6) break;
    }
    if (cells.any((e) => e.trim().isNotEmpty)) {
      rows.add(cells.join('\t'));
    }
    if (rows.length >= 8) break;
  }
  return rows.isEmpty ? null : rows.join('\n');
}

/// docx 首段：word/document.xml 的 w:p 段落。
String? docxPeek(String documentXml) {
  final paras = <String>[];
  for (final p in RegExp(r'<w:p\b[^>]*>(.*?)</w:p>', dotAll: true)
      .allMatches(documentXml)) {
    final text = _allText(p.group(1)!, 'w:t').join().trim();
    if (text.isNotEmpty) paras.add(text);
    if (paras.length >= 12) break;
  }
  return paras.isEmpty ? null : paras.join('\n');
}

/// ODF（odt 首段 / ods 首表）：content.xml。
String? odfPeek(String contentXml, {required bool table}) {
  if (!table) {
    final paras = <String>[];
    for (final p in RegExp(r'<text:p\b[^>]*>(.*?)</text:p>', dotAll: true)
        .allMatches(contentXml)) {
      final text =
          _unescape(p.group(1)!.replaceAll(RegExp(r'<[^>]+>'), '')).trim();
      if (text.isNotEmpty) paras.add(text);
      if (paras.length >= 12) break;
    }
    return paras.isEmpty ? null : paras.join('\n');
  }
  final rows = <String>[];
  for (final row in RegExp(r'<table:table-row\b[^>]*>(.*?)</table:table-row>',
          dotAll: true)
      .allMatches(contentXml)) {
    final cells = <String>[];
    for (final cell
        in RegExp(r'<table:table-cell\b[^>]*>(.*?)</table:table-cell>',
                dotAll: true)
            .allMatches(row.group(1)!)) {
      final text = _allText(cell.group(1)!, 'text:p').join(' ').trim();
      cells.add(text);
      if (cells.length >= 6) break;
    }
    if (cells.any((e) => e.isNotEmpty)) rows.add(cells.join('\t'));
    if (rows.length >= 8) break;
  }
  return rows.isEmpty ? null : rows.join('\n');
}
