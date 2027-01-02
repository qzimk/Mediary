// 高级筛选与快捷筛选的纯判定规则。
//
// 与构视图同处纯函数层：后台 isolate 与 UI 路径共用同一实现，
// 条件只用裸数据（field/op/value 三元组）传递，不带闭包。
// 元数据缺失口径：数值条件缺失即不命中；文本「不包含」缺失即命中
// （没有相机信息的文件确实不包含某台相机）。值解析不了的条件
// 视为未填写、不参与判定，避免打错一个字整页变空。
import '../models.dart';

/// 一条高级条件。field/op 取值见 [kAdvFields]。
class AdvCond {
  AdvCond(this.field, this.op, this.value);
  String field;
  String op;
  String value;

  List<Object?> encode() => <Object?>[field, op, value];
  static AdvCond decode(List<Object?> raw) =>
      AdvCond(raw[0] as String, raw[1] as String, raw[2] as String);

  bool get valid {
    if (value.trim().isEmpty) return false;
    final def = advFieldDef(field);
    if (def == null) return false;
    if (def.numeric && double.tryParse(value.trim()) == null) return false;
    return true;
  }

  String get label {
    final def = advFieldDef(field);
    if (def == null) return value;
    return '${def.label} ${advOpLabel(op)} $value${def.unit}';
  }
}

class AdvFieldDef {
  const AdvFieldDef(this.id, this.label, this.ops,
      {this.numeric = false, this.unit = ''});
  final String id;
  final String label;
  final List<String> ops;
  final bool numeric;
  final String unit;
}

const List<String> _textOps = ['contains', 'notContains'];
const List<String> _numOps = ['gte', 'lte'];

/// 可联动的索引元数据全集。只列索引里真有的字段，不做假条件：
/// 名称/目录/相机（EXIF）/艺人/专辑（音频标签）/标签/大小/年份
/// （拍摄或修改）/时长/像素宽/页数/码率/采样率/关注度/盘符。
const List<AdvFieldDef> kAdvFields = [
  AdvFieldDef('name', '文件名', _textOps),
  AdvFieldDef('dir', '所在目录', _textOps),
  AdvFieldDef('camera', '相机', _textOps),
  AdvFieldDef('artist', '艺人', _textOps),
  AdvFieldDef('album', '专辑', _textOps),
  AdvFieldDef('tag', '标签', ['is', 'isNot']),
  AdvFieldDef('sizeMB', '大小', _numOps, numeric: true, unit: ' MB'),
  AdvFieldDef('year', '年份', ['eq', 'gte', 'lte'], numeric: true),
  AdvFieldDef('durationMin', '时长', _numOps, numeric: true, unit: ' 分钟'),
  AdvFieldDef('width', '像素宽', _numOps, numeric: true, unit: ' px'),
  AdvFieldDef('pages', '页数', _numOps, numeric: true, unit: ' 页'),
  AdvFieldDef('bitrate', '码率', _numOps, numeric: true, unit: ' kbps'),
  AdvFieldDef('sampleRate', '采样率', _numOps, numeric: true, unit: ' Hz'),
  AdvFieldDef('attention', '关注度', _numOps, numeric: true),
  AdvFieldDef('drive', '盘符', ['is', 'isNot']),
];

AdvFieldDef? advFieldDef(String id) {
  for (final f in kAdvFields) {
    if (f.id == id) return f;
  }
  return null;
}

String advOpLabel(String op) => switch (op) {
      'contains' => '包含',
      'notContains' => '不包含',
      'is' => '是',
      'isNot' => '不是',
      'gte' => '≥',
      'lte' => '≤',
      'eq' => '=',
      _ => op,
    };

bool _textMatch(String? hay, String op, String needle) {
  final hit = hay != null &&
      hay.toLowerCase().contains(needle.trim().toLowerCase());
  return op == 'notContains' ? !hit : hit;
}

bool _numMatch(num? v, String op, double target) {
  if (v == null) return false;
  return switch (op) {
    'gte' => v >= target,
    'lte' => v <= target,
    'eq' => v == target,
    _ => false,
  };
}

/// 单条高级条件判定。[attentionScore] 由调用方现算（打分缓存不在纯层）。
bool matchAdvCond(
  MediaItem i,
  AdvCond c, {
  required List<String> ownTags,
  required int attentionScore,
}) {
  if (!c.valid) return true;
  final v = c.value.trim();
  final num = double.tryParse(v) ?? 0;
  return switch (c.field) {
    'name' => _textMatch(i.name, c.op, v),
    'dir' => _textMatch(i.dir, c.op, v),
    'camera' => _textMatch(i.camera, c.op, v),
    'artist' => _textMatch(i.audio?.artist, c.op, v),
    'album' => _textMatch(i.audio?.album, c.op, v),
    'tag' => () {
        final hit = ownTags.contains(v) || autoTagsOf(i).contains(v);
        return c.op == 'isNot' ? !hit : hit;
      }(),
    'sizeMB' => _numMatch(i.size / (1024 * 1024), c.op, num),
    'year' => _numMatch(i.when.year, c.op, num),
    'durationMin' => _numMatch(
        i.duration == null ? null : i.duration! / 60, c.op, num),
    'width' => _numMatch(i.pixelWidth ?? i.width, c.op, num),
    'pages' => _numMatch(i.pages, c.op, num),
    'bitrate' => _numMatch(i.audio?.bitrateKbps, c.op, num),
    'sampleRate' => _numMatch(i.audio?.sampleRate, c.op, num),
    'attention' => _numMatch(attentionScore, c.op, num),
    'drive' => () {
        final d = driveLetterOf(i);
        final hit = d != null && d == v.toUpperCase().replaceAll(':', '');
        return c.op == 'isNot' ? !hit : hit;
      }(),
    _ => true,
  };
}

/// 条件组判定：mode='all' 全部满足（与），'any' 任一满足（或）。
/// 无有效条件时恒真。
bool matchAdvConds(
  MediaItem i,
  List<AdvCond> conds,
  String mode, {
  required List<String> ownTags,
  required int Function() attentionScore,
}) {
  final valid = conds.where((c) => c.valid).toList();
  if (valid.isEmpty) return true;
  // 关注度只在真有该条件时才算分，避免每条都打分。
  int? score;
  int scoreOf() => score ??= attentionScore();
  bool one(AdvCond c) => matchAdvCond(i, c,
      ownTags: ownTags,
      attentionScore: c.field == 'attention' ? scoreOf() : 0);
  return mode == 'any' ? valid.any(one) : valid.every(one);
}

/// 盘符（大写字母），取不到返回 null。口径与构视图 driveOfItem 一致（看 dir）。
String? driveLetterOf(MediaItem i) {
  final d = i.dir;
  if (d.length < 2 || d.codeUnitAt(1) != 0x3A) return null;
  var c = d.codeUnitAt(0);
  if (c >= 0x61 && c <= 0x7A) c -= 0x20;
  if (c < 0x41 || c > 0x5A) return null;
  return String.fromCharCode(c);
}

/// 自动标签，与 Library.autoTags 同一口径（后台 isolate 拿不到那个实例）。
List<String> autoTagsOf(MediaItem i) {
  final out = <String>[];
  if (i.ext == 'gif') out.add('动图');
  if (i.kind == MediaKind.video && (i.duration ?? 999) < 30) out.add('短片');
  if (i.size > 100 * 1024 * 1024) out.add('大文件');
  if (i.kind == MediaKind.image && (i.width ?? 0) >= 3000) out.add('高分辨率');
  if (_screenshotRe.hasMatch(i.name.toLowerCase())) out.add('截图');
  if (i.kind == MediaKind.design) out.add('设计素材');
  if (i.kind == MediaKind.html) out.add('可运行');
  return out;
}

final RegExp _screenshotRe = RegExp(r'screenshot|screen shot|截屏|屏幕快照');

/// 快捷筛选目录：id → 中文名。只收索引字段能真判定的，不做假快捷
/// （重复文件要等重复报告算完，不放这里冒充）。
const Map<String, String> kQuickFilters = {
  'untagged': '无标签',
  'hires': '高分辨率',
  'portrait': '竖图',
  'landscape': '横图',
  'animated': '动图',
  'warm': '暖色调',
  'dark': '暗调',
  'lossless': '无损音频',
  'longform': '长时 ≥10 分钟',
  // 可用性维度（0.4 设计 §筛选/批量，2027-01-01 功能坡落地）：
  // 只看本地 / 只看云端占位。两者互斥，切换口径在
  // Library.toggleQuickFilter；判定只看 cloudPlaceholder 身份，
  // 本次会话已取回（demoBytes 已填）仍算占位——与信息栏
  // 「云端占位 · 本次会话已取回」同一口径，不冒充本地文件。
  'localOnly': '只看本地',
  'placeholderOnly': '只看云端占位',
};

// 无损音频全集（2027-01-01 全系统审计扩）：此前只有 6 个，新格式
// shn/tta/wv/tak/dsf 等无损不在快捷筛选里，等于没一席之地。
const Set<String> _losslessExts = {
  'flac', 'wav', 'aiff', 'aif', 'aifc', 'alac', 'ape', 'shn', 'tta',
  'wv', 'tak', 'ofr', 'ofs', 'dsf', 'dff', 'bwf', 'rf64', 'w64', 'amb',
  'sd2', 'au', 'snd', 'mlp', 'thd', 'dtshd', 'dtsma',
};

bool matchQuick(MediaItem i, String id, {required List<String> ownTags}) {
  return switch (id) {
    'untagged' => ownTags.isEmpty,
    'hires' => ((i.pixelWidth ?? i.width ?? 0) >= 3000) ||
        ((i.pixelHeight ?? i.height ?? 0) >= 3000),
    'portrait' => i.orientation == 'portrait',
    'landscape' => i.orientation == 'landscape',
    'animated' => i.isAnimatedImage,
    'warm' => i.temperature == 'warm',
    'dark' => (i.luma ?? 100) < 35,
    'lossless' => _losslessExts.contains(i.ext),
    'longform' => (i.duration ?? 0) >= 600,
    // 可用性判定（2027-01-01）：只认 cloudPlaceholder 身份，
    // 已取回字节不改判本地，理由见 kQuickFilters 处注释。
    'localOnly' => !i.cloudPlaceholder,
    'placeholderOnly' => i.cloudPlaceholder,
    _ => true,
  };
}
