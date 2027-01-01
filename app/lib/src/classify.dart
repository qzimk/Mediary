import 'dart:math' as math;
import 'dart:typed_data';

import 'models.dart';

/// ------------------------------------------------------------
/// Classification (PRD 2.0 §8): every automatic result carries a dimension,
/// a confidence and a source, so a wrong guess can be explained and removed.
/// ------------------------------------------------------------
class Classification {
  const Classification({
    required this.dimension,
    required this.value,
    required this.confidence,
    this.source = 'rule',
    this.reason,
  });

  final String dimension; // category | scene | tone | orientation | project
  final String value;
  final double confidence;
  final String source; // rule | user | local_model | cloud_model
  final String? reason;

  String get dimensionLabel => switch (dimension) {
        'category' => '内容类别',
        'scene' => '使用场景',
        'tone' => '主色调',
        'orientation' => '方向',
        'project' => '项目',
        'similar' => '相似关系',
        _ => dimension,
      };

  String get sourceLabel => switch (source) {
        'rule' => '规则',
        'user' => '用户',
        'local_model' => '本地模型',
        'cloud_model' => '云端',
        _ => source,
      };

  String get confidenceLabel => confidence >= 0.8
      ? '高'
      : confidence >= 0.55
          ? '中'
          : '低';

  String get key => '$dimension:$value';
}

/// ------------------------------------------------------------
/// deterministic helpers
/// ------------------------------------------------------------
String orientationOf(MediaItem i) {
  if (i.width == null || i.height == null) return '未知';
  final r = i.width! / i.height!;
  if (r > 1.12) return '横向';
  if (r < 0.89) return '纵向';
  return '方形';
}

/// warm / cool / mono from the dominant color extracted at thumbnail time.
String? toneOf(MediaItem i) {
  final hex = i.dominant;
  if (hex == null || hex.length < 7) return null;
  final r = int.tryParse(hex.substring(1, 3), radix: 16);
  final g = int.tryParse(hex.substring(3, 5), radix: 16);
  final b = int.tryParse(hex.substring(5, 7), radix: 16);
  if (r == null || g == null || b == null) return null;
  final mx = math.max(r, math.max(g, b));
  final mn = math.min(r, math.min(g, b));
  if (mx - mn < 18) return '中性灰';
  if (r >= g && r >= b && (r - b) > 12) return '暖色';
  if (b >= r && (b - r) > 8) return '冷色';
  if (g >= r && g >= b) return '自然绿';
  return '中性灰';
}

/// ------------------------------------------------------------
/// content category: keyword rules over name + directory (PRD §8.3 layer 1)
/// ------------------------------------------------------------
class _KeywordRule {
  const _KeywordRule(this.value, this.keywords, this.confidence);
  final String value;
  final List<String> keywords;
  final double confidence;
}

const List<_KeywordRule> _categoryRules = [
  _KeywordRule('建筑设计', ['建筑', 'architecture', 'arch', 'facade', 'render', '效果图', 'sketchup', 'revit'], 0.72),
  _KeywordRule('室内设计', ['室内', 'interior', 'room', '家具', '户型', '样板间'], 0.7),
  _KeywordRule('UI 界面', ['ui', 'ux', 'mock', 'wireframe', '界面', '弹窗', 'dashboard', '组件', 'design system'], 0.68),
  _KeywordRule('图标与平面', ['icon', 'logo', 'banner', 'poster', '海报', '图标', '字体设计', 'kv'], 0.66),
  _KeywordRule('角色与插画', ['角色', '人设', '立绘', 'character', 'illust', '插画', 'oc', 'portrait'], 0.66),
  _KeywordRule('图表与数据', ['chart', 'graph', '图表', '报表', '数据', 'dashboard_report'], 0.6),
  _KeywordRule('网页 Demo', ['demo', 'landing', 'web', 'html', '网页', '页面'], 0.6),
  _KeywordRule('摄影作品', ['photo', 'dsc', 'img_', '摄影', '旅拍', '合影'], 0.58),
  _KeywordRule('3D 资产', ['model', 'glb', 'gltf', 'fbx', 'obj', 'blend', '3d'], 0.6),
  _KeywordRule('截图记录', ['screenshot', 'screen shot', '截屏', '屏幕快照'], 0.8),
];

/// 只算「内容类别」这一段，不造对象、不算其它维度。
///
/// 集合构建要按 20 万条逐条跑这条规则，而 `classify()` 顺手算的场景 / 构图 /
/// 色调 / 项目一个都用不上，它给每条造的那四五个 `Classification`（含理由串）
/// 全成了 GC 负担——Dart 的 isolate 组共享一个堆，后台猛分配会把 UI 线程一起
/// 拖进长时间停顿（实测 `STALL 10483ms`）。
String? categoryValueOf(MediaItem i) =>
    _firstCategoryRule(_hayOf(i))?.value;

/// 每条的 `文件名 + 目录` 小写串：关键词规则唯一的输入。
///
/// 目录只有几万个而条目二十万，目录那份小写串按值缓存一次就够——`toLowerCase`
/// 实测占这条路径的四成（20 万条光造串 + 转小写就是 400ms）。
final Map<String, String> _dirLowerCache = <String, String>{};

String _hayOf(MediaItem i) {
  final dir = _dirLowerCache[i.dir] ??= i.dir.toLowerCase();
  return '${i.name.toLowerCase()} $dir';
}

/// 第一条命中的规则（顺序与 [classify] 一致：先命中的类别胜出）。
///
/// 不给关键词加正则预筛：irregexp 在这个规模上是**倒退**——60 个词的
/// alternation 要 11.4s/20 万条，而朴素 `contains` 只要 1.0s（AOT 实测）。
_KeywordRule? _firstCategoryRule(String hay) {
  for (final rule in _categoryRules) {
    for (final k in rule.keywords) {
      if (hay.contains(k)) return rule;
    }
  }
  return null;
}

/// 内容类别 + 置信度，零分配。
///
/// 首页的「待整理」模块要对全库 19 万条问一句「有没有可靠类别」。走完整
/// `classify()` 等于每条造四五个 `Classification`、编四次 RegExp——实测一次
/// 同步块就 9.4 秒（`STALL 9415ms phase=home`）。这里只回答这一个问题。
({String value, double confidence})? categoryMatchOf(MediaItem i) {
  final rule = _firstCategoryRule(_hayOf(i));
  if (rule == null) return null;
  return (value: rule.value, confidence: rule.confidence);
}

/// 目录名的「使用场景」判据。原来写在 [classify] 里每调一次编一遍 RegExp，
/// 20 万条就是 80 万次编译——提到顶层只编四次。
final RegExp _sceneRefRe =
    RegExp(r'ref|参考|reference|灵感|moodboard|inspiration');
final RegExp _sceneProjectRe = RegExp(r'project|项目|作品|work|case');
final RegExp _sceneLifeRe = RegExp(r'旅行|trip|travel|日常|生活|家庭');
final RegExp _sceneAssetRe = RegExp(r'创作|素材|asset|design');

/// category + scene + orientation + tone + project, all rule based.
List<Classification> classify(MediaItem i) {
  final out = <Classification>[];
  final hay = _hayOf(i);

  final rule = _firstCategoryRule(hay);
  if (rule != null) {
    out.add(Classification(
      dimension: 'category',
      value: rule.value,
      confidence: rule.confidence,
      reason: '文件名 / 目录命中「${rule.keywords.firstWhere(hay.contains)}」',
    ));
  }

  // directory-based scene
  final dirHay = i.dir.toLowerCase();
  if (_sceneRefRe.hasMatch(dirHay)) {
    out.add(const Classification(dimension: 'scene', value: '参考素材', confidence: 0.62, reason: '目录名表示参考用途'));
  } else if (_sceneProjectRe.hasMatch(dirHay)) {
    out.add(const Classification(dimension: 'scene', value: '项目文件', confidence: 0.62, reason: '位于项目目录'));
  } else if (_sceneLifeRe.hasMatch(dirHay)) {
    out.add(const Classification(dimension: 'scene', value: '生活记录', confidence: 0.58, reason: '目录名表示生活场景'));
  } else if (_sceneAssetRe.hasMatch(dirHay)) {
    out.add(const Classification(dimension: 'scene', value: '创作素材', confidence: 0.58, reason: '目录名表示创作素材'));
  }

  final o = orientationOf(i);
  if (o != '未知') {
    out.add(Classification(dimension: 'orientation', value: o, confidence: 0.95, reason: '${i.width}×${i.height}'));
  }

  final tone = i.kind == MediaKind.image ? toneOf(i) : null;
  if (tone != null) {
    out.add(Classification(dimension: 'tone', value: tone, confidence: 0.7, reason: '从主色 $tone 估算'));
  }

  final project = projectOf(i);
  if (project != null) {
    out.add(Classification(dimension: 'project', value: project, confidence: 0.9, reason: '同一顶层目录'));
  }
  return out;
}

/// Top level segment of the relative path; the demo library uses 示例/<sub>.
///
/// 不用 `split('/')`：这条在 20 万条量级的扫描里被逐条调用，一次 split 就是
/// 一个 List 加 n 个子串。
String? projectOf(MediaItem i) {
  final rel = i.rel;
  final at = rel.indexOf('/');
  if (at < 0) return null;
  if (at == 0) return '';
  return rel.substring(0, at);
}

/// ------------------------------------------------------------
/// similar-image clusters: aspect + orientation + dominant tone (PRD §9.2)
/// ------------------------------------------------------------
class SimilarCluster {
  SimilarCluster(this.key, this.items, this.reason);
  final String key;
  final List<MediaItem> items;
  final String reason;
}

String _aspectBucket(double? aspect) {
  if (aspect == null) return 'x';
  if (aspect < 0.75) return 'p';
  if (aspect < 1.2) return 's';
  return 'l';
}

/// 供 library 的异步相似聚类复用同一套分桶口径。
String aspectBucketOf(double? aspect) => _aspectBucket(aspect);

List<SimilarCluster> similarClusters(List<MediaItem> items) {
  final buckets = <String, List<MediaItem>>{};
  for (final i in items) {
    if (i.kind != MediaKind.image || i.width == null || i.height == null) continue;
    final key = '${_aspectBucket(i.aspect)}|${toneOf(i) ?? 'x'}|${projectOf(i) ?? ''}';
    buckets.putIfAbsent(key, () => []).add(i);
  }
  final out = <SimilarCluster>[];
  for (final entry in buckets.entries) {
    if (entry.value.length < 3) continue;
    final parts = entry.key.split('|');
    final bits = <String>[];
    bits.add(switch (parts[0]) {
      'p' => '纵向构图',
      's' => '近似方形',
      _ => '横向构图',
    });
    if (parts[1] != 'x') bits.add(parts[1]);
    if (parts[2].isNotEmpty) bits.add('同一目录');
    out.add(SimilarCluster(entry.key, entry.value, bits.join(' · ')));
  }
  return out;
}

/// ------------------------------------------------------------
/// content signature sniffing (PRD §6.2): read the first bytes and compare
/// with the extension, so mislabelled files are surfaced instead of trusted.
/// ------------------------------------------------------------
String? sniffSignature(Uint8List? bytes) {
  if (bytes == null || bytes.length < 4) return null;
  final b = bytes;
  bool starts(List<int> sig, [int offset = 0]) {
    if (b.length < offset + sig.length) return false;
    for (var i = 0; i < sig.length; i++) {
      if (b[offset + i] != sig[i]) return false;
    }
    return true;
  }

  if (starts([0x89, 0x50, 0x4E, 0x47])) return 'PNG';
  if (starts([0xFF, 0xD8, 0xFF])) return 'JPEG';
  if (starts([0x47, 0x49, 0x46, 0x38])) return 'GIF';
  if (starts([0x25, 0x50, 0x44, 0x46])) return 'PDF';
  if (starts([0x52, 0x49, 0x46, 0x46]) && b.length > 11) {
    final tag = String.fromCharCodes(b.sublist(8, 12));
    if (tag == 'WEBP') return 'WEBP';
    if (tag == 'WAVE') return 'WAV';
  }
  if (starts([0x46, 0x4F, 0x52, 0x4D]) && b.length > 11) {
    final tag = String.fromCharCodes(b.sublist(8, 12));
    if (tag == 'AIFF' || tag == 'AIFC') return 'AIFF';
  }
  if (b.length > 11) {
    final brand = String.fromCharCodes(b.sublist(4, 8));
    if (brand == 'ftyp') return 'MP4';
  }
  if (starts([0x1A, 0x45, 0xDF, 0xA3])) return 'MKV/WebM';
  // ASF 头 GUID（WMV/ASF 同容器）；FLV 头 'FLV'；RIFF 'AVI '。
  if (starts([0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11])) return 'ASF/WMV';
  if (starts([0x46, 0x4C, 0x56])) return 'FLV';
  if (starts([0x52, 0x49, 0x46, 0x46]) && b.length > 11 &&
      String.fromCharCodes(b.sublist(8, 12)) == 'AVI ') {
    return 'AVI';
  }
  if (starts([0x49, 0x44, 0x33])) return 'MP3';
  if (starts([0x50, 0x4B, 0x03, 0x04])) return 'ZIP/OOXML';
  if (starts([0x3C])) return 'HTML/XML';
  if (starts([0x7B]) || starts([0x5B])) return 'JSON';
  return null;
}

/// 这段字节是不是**动图**（GIF / APNG / 动态 WebP）。
///
/// 只给「要不要放动画」这一个决定用，所以判据取宽松的一侧：
///   * GIF87a/GIF89a → 算动图（单帧 GIF 播起来也只是一张静止画面，无副作用）；
///   * PNG 里有 `acTL` 块 → APNG；
///   * WebP 是 `VP8X` 容器且带 `ANIM` 块 → 动态 WebP。
///
/// 为什么要看字节而不是扩展名：`.png` 里装 GIF 的结果是「网格里在动、点开是
/// 静图」。判断口径必须来自内容，扩展名只配当兜底。
bool sniffAnimated(Uint8List b) {
  if (b.length < 12) return false;
  if (b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46) return true;
  bool has(String tag) {
    final t = tag.codeUnits;
    final end = b.length < 4096 ? b.length : 4096;
    for (var i = 0; i + t.length <= end; i++) {
      var ok = true;
      for (var k = 0; k < t.length; k++) {
        if (b[i + k] != t[k]) {
          ok = false;
          break;
        }
      }
      if (ok) return true;
    }
    return false;
  }

  if (b[0] == 0x89 && b[1] == 0x50) return has('acTL');
  final isRiff = b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46;
  if (isRiff && has('WEBP')) return has('ANIM');
  return false;
}

const Map<String, List<String>> _sigAllows = {
  'PNG': ['png'],
  'JPEG': ['jpg', 'jpeg', 'jpe'],
  'GIF': ['gif'],
  'PDF': ['pdf'],
  'WEBP': ['webp'],
  'WAV': ['wav'],
  'AIFF': ['aiff', 'aif'],
  'MP4': ['mp4', 'm4v', 'mov', 'm4a', 'aac'],
  'MKV/WebM': ['mkv', 'webm'],
  'ASF/WMV': ['wmv', 'asf'],
  'FLV': ['flv', 'f4v'],
  'AVI': ['avi'],
  'MP3': ['mp3'],
  'ZIP/OOXML': ['zip', 'docx', 'xlsx', 'pptx', 'epub', 'jar'],
  'JSON': ['json', 'jsonc', 'json5'],
};

/// Returns a human readable mismatch note, or null when consistent / unknown.
String? mismatchNote(String ext, String? signature) {
  if (signature == null) return null;
  final allowed = _sigAllows[signature];
  if (allowed == null || allowed.isEmpty) return null;
  if (allowed.contains(ext)) return null;
  // text formats are not signature-checked beyond the rough probes
  const texty = {'txt', 'md', 'markdown', 'csv', 'tsv', 'log', 'yml', 'yaml', 'css', 'js', 'py', 'xml'};
  if (texty.contains(ext)) return null;
  return '扩展名 .$ext，实际内容更像 $signature';
}
