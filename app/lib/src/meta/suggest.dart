// MED-IARY CONTRACT
// 职责：元数据智能推荐：**纯计算内核**。
// 边界：只修改本文件职责内逻辑；跨文件行为变化须同步调用方、实现与测试。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 元数据智能推荐：**纯计算内核**。
///
/// 这一层只做一件事——拿给定的数据算出建议列表。不扫全库、不读文件内容、
/// 不写盘、不持有全局状态，也不依赖编辑控制器（写盘侧另走 edit.dart）。
///
/// 证据分四级，每条建议都必须能说清自己凭什么来：
///   a) [SuggestEvidence.filenameTimestamp] 文件名里的时间戳；
///   b) [SuggestEvidence.batchInfer] 同目录同前缀的同批条目顺延；
///   c) [SuggestEvidence.systemTagMapping] 系统标签 → 关键词的固定映射；
///   d) [SuggestEvidence.fileSystemTime] 文件系统时间，只能当拍摄时间候选，
///      依据里必须注明「这是文件时间，不是拍摄时间」。
///
/// 两条硬纪律：
///   · 「空→填」和「有值→疑似错」严格分属不同条目；疑似错只给证据，绝不附带
///     任何可直接套用的动作（本类型上也不存在 apply / 写入一类的方法）；
///   · 没有证据就返回空列表，不凑数；全类型里不设任何数值化强弱标记。
library;

import '../models.dart';
import 'spec.dart';

/// 证据来自哪一级。
enum SuggestEvidence {
  /// a) 文件名时间戳。
  filenameTimestamp,

  /// b) 同批推断（同目录、同前缀编号连续）。
  batchInfer,

  /// c) 系统标签 → 关键词映射。
  systemTagMapping,

  /// d) 文件系统时间（modified / createdAt）。
  fileSystemTime;

  String get label => switch (this) {
        SuggestEvidence.filenameTimestamp => '文件名时间戳',
        SuggestEvidence.batchInfer => '同批推断',
        SuggestEvidence.systemTagMapping => '标签映射',
        SuggestEvidence.fileSystemTime => '文件时间',
      };
}

/// 建议类别：当前没值可填，还是已有值疑似不一致。
enum SuggestKind {
  /// 当前字段没有值，建议填入。
  fillEmpty,

  /// 当前已有值，证据指向疑似不一致；只提示，不自动替换。
  likelyWrong;

  String get label => switch (this) {
        SuggestKind.fillEmpty => '空→填',
        SuggestKind.likelyWrong => '有值→疑似错',
      };
}

/// 同批上下文条目的最小信息。
///
/// 只带推断需要的几个字段，避免把整条 MediaItem（连同缩略图、音频探针结果）
/// 拖进纯函数；调用方在批量页里从选中条目里摘出这些值即可。
class SuggestSibling {
  const SuggestSibling({
    required this.name,
    this.dir,
    this.shotAt,
  });

  final String name;

  /// 所在目录；不传时按与目标条目同目录处理。
  final String? dir;

  /// 该条目已知的拍摄时间；未知传 null。
  final DateTime? shotAt;
}

/// 单条建议。
///
/// [candidate] 的类型由字段规格决定：拍摄时间是 [DateTime]，关键词是
/// `List<String>`，文本是 [String]。它只是「候选值」，不是待执行的写入动作。
class MetaSuggestion {
  const MetaSuggestion({
    required this.field,
    required this.candidate,
    required this.kind,
    required this.evidence,
    required this.reasons,
  });

  final MetaField field;
  final Object? candidate;
  final SuggestKind kind;
  final SuggestEvidence evidence;

  /// 原话式依据列表，每条都能单独站住脚；不带任何数值化强弱标记。
  final List<String> reasons;

  @override
  String toString() =>
      'MetaSuggestion(${specOf(field).label}, ${kind.label}, ${evidence.label}: '
      '${reasons.join('；')})';
}

/// 系统标签 → 关键词的固定映射表。
///
/// 只有表里列出的标签才会产生关键词建议；表里没有对应关系的标签一律不出建议，
/// 也不在调用点临时发挥。映射目标是 [MetaField.keywords]。
const Map<String, List<String>> _labelToKeywords = {
  '截图记录': ['截图'],
  '暖色': ['暖色'],
  '冷色': ['冷色'],
  '自然绿': ['绿色'],
  '生活记录': ['日常'],
};

/// 给一个条目算建议。
///
/// [current] 是该条目当前已有的元数据：字段没值时对应条目不存在或值为 null。
/// [systemLabels] 是上层已经算好的系统标签（本内核不重新分类、不读文件）；
/// [siblings] 是同批条目的最小信息，只用于 b 级同批推断。
List<MetaSuggestion> suggestMetadata(
  MediaItem item, {
  List<SuggestSibling> siblings = const [],
  Map<MetaField, Object?> current = const {},
  List<String> systemLabels = const [],
}) {
  final out = <MetaSuggestion>[];

  final filenameTime = _timeFromFilename(item.name);
  final batchTime = _batchShotAt(item, siblings);
  final currentShotAt = _asDateTime(current[MetaField.shotAt]);

  // 拍摄时间：a 文件名 → b 同批 → d 文件时间，逐级兜底；同一字段同时有
  // 文件名与同批证据时只出一条，保留更强的文件名那条，同批的原话依据附在
  // reasons 里，不另起一条重复建议。
  if (filenameTime != null) {
    final reasons = <String>['文件名里有 ${filenameTime.rawText}'];
    if (batchTime != null) reasons.add(batchTime.reason);
    if (currentShotAt == null) {
      out.add(MetaSuggestion(
        field: MetaField.shotAt,
        candidate: filenameTime.date,
        kind: SuggestKind.fillEmpty,
        evidence: SuggestEvidence.filenameTimestamp,
        reasons: reasons,
      ));
    } else if (!_sameMinute(currentShotAt, filenameTime.date)) {
      reasons.add('当前拍摄时间是 ${_fmt(currentShotAt)}，与文件名时间疑似不一致');
      out.add(MetaSuggestion(
        field: MetaField.shotAt,
        candidate: filenameTime.date,
        kind: SuggestKind.likelyWrong,
        evidence: SuggestEvidence.filenameTimestamp,
        reasons: reasons,
      ));
    }
  } else if (batchTime != null) {
    if (currentShotAt == null) {
      out.add(MetaSuggestion(
        field: MetaField.shotAt,
        candidate: batchTime.date,
        kind: SuggestKind.fillEmpty,
        evidence: SuggestEvidence.batchInfer,
        reasons: [batchTime.reason],
      ));
    } else if (!_sameMonth(currentShotAt, batchTime.date)) {
      out.add(MetaSuggestion(
        field: MetaField.shotAt,
        candidate: batchTime.date,
        kind: SuggestKind.likelyWrong,
        evidence: SuggestEvidence.batchInfer,
        reasons: [
          batchTime.reason,
          '当前拍摄时间是 ${_fmt(currentShotAt)}，与同批条目疑似不在同一月份',
        ],
      ));
    }
  } else if (currentShotAt == null) {
    // d 级：文件时间只能当候选，且只在没其它更硬证据、字段又确实空着时兜底；
    // 文件时间不参与「疑似错」判断——拷贝、导出都会改写它，拿它挑错站不住。
    final modified = item.modified;
    out.add(MetaSuggestion(
      field: MetaField.shotAt,
      candidate: modified,
      kind: SuggestKind.fillEmpty,
      evidence: SuggestEvidence.fileSystemTime,
      reasons: [
        '文件修改时间 ${_fmt(modified)}；这是文件时间，不是拍摄时间',
      ],
    ));
    final createdAt = item.createdAt;
    if (createdAt != null && !createdAt.isAtSameMomentAs(modified)) {
      out.add(MetaSuggestion(
        field: MetaField.shotAt,
        candidate: createdAt,
        kind: SuggestKind.fillEmpty,
        evidence: SuggestEvidence.fileSystemTime,
        reasons: [
          '文件创建时间 ${_fmt(createdAt)}；这是文件时间，不是拍摄时间',
        ],
      ));
    }
  }

  out.addAll(_keywordSuggestions(current, systemLabels));

  return out;
}

// ── 关键词：c 级 系统标签 → 映射表 ──────────────────────────────────────

List<MetaSuggestion> _keywordSuggestions(
  Map<MetaField, Object?> current,
  List<String> labels,
) {
  final existing = _asStringList(current[MetaField.keywords]);
  final mapped = <String>{};
  final reasons = <String>[];

  for (final label in labels) {
    final keywords = _labelToKeywords[label];
    // 没有对应关系就跳过，不在此表之外临时编映射。
    if (keywords == null) continue;
    for (final kw in keywords) {
      if (existing.contains(kw)) continue;
      mapped.add(kw);
      reasons.add('系统标签「$label」对应关键词「$kw」');
    }
  }

  if (mapped.isEmpty) return const [];

  final candidate = mapped.toList();
  final kind = existing.isEmpty ? SuggestKind.fillEmpty : SuggestKind.likelyWrong;
  return [
    MetaSuggestion(
      field: MetaField.keywords,
      candidate: candidate,
      kind: kind,
      evidence: SuggestEvidence.systemTagMapping,
      reasons: reasons,
    ),
  ];
}

// ── 文件名时间戳解析（自校验，不交给 DateTime.parse 进位） ─────────────

class _ParsedTime {
  const _ParsedTime(this.date, this.rawText);
  final DateTime date;
  final String rawText;
}

_ParsedTime? _timeFromFilename(String name) {
  final base = baseOf(name);

  // 形态一：14 位连续 YYYYMMDDHHmmss（如 20190815142233）。
  final full = RegExp(
    r'(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})',
  ).firstMatch(base);
  if (full != null && _atBoundary(base, full)) {
    final time = _validDate(
      int.parse(full.group(1)!),
      int.parse(full.group(2)!),
      int.parse(full.group(3)!),
      int.parse(full.group(4)!),
      int.parse(full.group(5)!),
      int.parse(full.group(6)!),
    );
    if (time != null) return _ParsedTime(time, full.group(0)!);
  }

  // 形态二：8 位日期，分隔符后接 6 位时间（可再带 3 位毫秒，如
  // PXL_20230504_103000123）；日期后也可能直接跟 WA 序号这类后缀
  // （IMG-20190815-WA0001），序号部分不参与时间构造。
  final compact = RegExp(
    r'(\d{4})(\d{2})(\d{2})(?:[_\s-](\d{2})(\d{2})(\d{2})(\d{3})?)?',
  ).firstMatch(base);
  if (compact != null && _atBoundary(base, compact)) {
    final time = _validDate(
      int.parse(compact.group(1)!),
      int.parse(compact.group(2)!),
      int.parse(compact.group(3)!),
      compact.group(4) == null ? 0 : int.parse(compact.group(4)!),
      compact.group(5) == null ? 0 : int.parse(compact.group(5)!),
      compact.group(6) == null ? 0 : int.parse(compact.group(6)!),
    );
    if (time != null) return _ParsedTime(time, compact.group(0)!);
  }

  // 形态三：Screenshot 2023-05-04 at 10.30.00。
  final shot = RegExp(
    r'(\d{4})-(\d{2})-(\d{2})\s+at\s+(\d{2})[.:](\d{2})[.:](\d{2})',
  ).firstMatch(base);
  if (shot != null && _atBoundary(base, shot)) {
    final time = _validDate(
      int.parse(shot.group(1)!),
      int.parse(shot.group(2)!),
      int.parse(shot.group(3)!),
      int.parse(shot.group(4)!),
      int.parse(shot.group(5)!),
      int.parse(shot.group(6)!),
    );
    if (time != null) return _ParsedTime(time, shot.group(0)!);
  }

  // 形态四：分段日期 2019_08_15 / 2019-08-15，可接 6 位紧邻时间
  // （2019_08_15_142233）或点分/冒分时间（2019-08-15 14.22.33）。
  final seg = RegExp(
    r'(\d{4})[_\s-](\d{2})[_\s-](\d{2})(?:[_\s](\d{2})(\d{2})(\d{2})'
    r'|[T\s](\d{2})[.:](\d{2})[.:](\d{2}))?',
  ).firstMatch(base);
  if (seg != null && _atBoundary(base, seg)) {
    final h = seg.group(4) ?? seg.group(7);
    final min = seg.group(5) ?? seg.group(8);
    final sec = seg.group(6) ?? seg.group(9);
    final time = _validDate(
      int.parse(seg.group(1)!),
      int.parse(seg.group(2)!),
      int.parse(seg.group(3)!),
      h == null ? 0 : int.parse(h),
      min == null ? 0 : int.parse(min),
      sec == null ? 0 : int.parse(sec),
    );
    if (time != null) return _ParsedTime(time, seg.group(0)!);
  }

  return null;
}

/// 命中片段前后都不能紧邻数字（编号/订单号里截一段不算日期形态）。
bool _atBoundary(String text, RegExpMatch m) {
  final before = m.start == 0 ? '' : text[m.start - 1];
  final after = m.end == text.length ? '' : text[m.end];
  return !RegExp(r'\d').hasMatch(before) && !RegExp(r'\d').hasMatch(after);
}

/// 逐段校验月、日、时、分、秒范围；越界直接返回 null。
///
/// DateTime.parse 会把 2023-13-01 静默进位成次年一月、把 2 月 30 日顺到 3 月，
/// 这类「看起来像日期」的错误文件名必须在构造前挡掉。
DateTime? _validDate(int y, int m, int d, int h, int min, int s) {
  if (y < 1000 || y > 9999) return null;
  if (m < 1 || m > 12) return null;
  if (d < 1 || d > _daysInMonth(y, m)) return null;
  if (h < 0 || h > 23) return null;
  if (min < 0 || min > 59) return null;
  if (s < 0 || s > 59) return null;
  return DateTime(y, m, d, h, min, s);
}

int _daysInMonth(int y, int m) {
  const dim = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
  final leap = (y % 4 == 0 && y % 100 != 0) || y % 400 == 0;
  return m == 2 && leap ? 29 : dim[m - 1];
}

// ── b 级：同批顺延 ─────────────────────────────────────────────────────

class _BatchTime {
  const _BatchTime(this.date, this.reason);
  final DateTime date;
  final String reason;
}

_BatchTime? _batchShotAt(MediaItem item, List<SuggestSibling> siblings) {
  final targetBase = baseOf(item.name);
  final prefix = _numberedPrefix(targetBase);
  final targetNum = _trailingNumber(targetBase);

  final group = siblings.where((s) {
    final sameDir = (s.dir ?? item.dir) == item.dir;
    return sameDir && _numberedPrefix(baseOf(s.name)) == prefix;
  }).toList();

  final known = group.where((s) => s.shotAt != null).toList();
  // 至少两条已知值才谈得上「同批一致」；只有一条时证据太单薄，不出建议。
  if (known.length < 2) return null;

  final byMonth = <String, List<SuggestSibling>>{};
  for (final s in known) {
    final d = s.shotAt!;
    byMonth.putIfAbsent('${d.year}-${_twoDigits(d.month)}', () => []).add(s);
  }

  // 已知条目必须全部落在同一个月份；出现月份分歧就不顺延。
  if (byMonth.length != 1) return null;

  final entry = byMonth.entries.first;
  final d = entry.value.first.shotAt!;
  final month = '${d.year}-${_twoDigits(d.month)}';
  final names = entry.value.map((s) => s.name).join('、');
  // 同批总数含目标条目自己；缺的那一条就是当前这个条目。
  final total = group.length + 1;

  final siblingNums = <int>[];
  for (final s in group) {
    final n = _trailingNumber(baseOf(s.name));
    if (n != null) siblingNums.add(n);
  }
  final missingClause = StringBuffer();
  if (targetNum != null && siblingNums.isNotEmpty) {
    final lo = siblingNums.reduce((a, b) => a < b ? a : b);
    final hi = siblingNums.reduce((a, b) => a > b ? a : b);
    if (targetNum >= lo && targetNum <= hi) {
      missingClause.write('；编号 $lo–$hi 同组内，${item.name} 缺拍摄时间');
    } else {
      missingClause.write('；${item.name} 缺拍摄时间');
    }
  } else {
    missingClause.write('；${item.name} 缺拍摄时间');
  }

  return _BatchTime(
    DateTime(d.year, d.month),
    '同目录 $total 张同前缀里 ${known.length} 张拍摄时间都在 $month：'
    '$names$missingClause',
  );
}

/// 去掉文件名末尾的编号，得到可比对的前缀：IMG_0031 → IMG_。
String _numberedPrefix(String base) {
  final m = RegExp(r'^(.*?)(\d+)\s*$').firstMatch(base);
  return m?.group(1) ?? base;
}

/// 取文件名末尾那段编号；取不到返回 null，不参与编号连续性判断。
int? _trailingNumber(String base) {
  final m = RegExp(r'(\d+)\s*$').firstMatch(base);
  return m == null ? null : int.tryParse(m.group(1)!);
}

// ── 值工具 ─────────────────────────────────────────────────────────────

DateTime? _asDateTime(Object? v) => v is DateTime ? v : null;

List<String> _asStringList(Object? v) =>
    v is List ? v.whereType<String>().toList() : const [];

bool _sameMinute(DateTime a, DateTime b) =>
    a.year == b.year &&
    a.month == b.month &&
    a.day == b.day &&
    a.hour == b.hour &&
    a.minute == b.minute;

bool _sameMonth(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month;

String _fmt(DateTime d) =>
    '${d.year}-${_twoDigits(d.month)}-${_twoDigits(d.day)} '
    '${_twoDigits(d.hour)}:${_twoDigits(d.minute)}:${_twoDigits(d.second)}';

String _twoDigits(int n) => n.toString().padLeft(2, '0');
