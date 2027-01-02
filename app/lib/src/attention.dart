// MED-IARY CONTRACT
// 职责：维护 attention.dart 已声明的公开接口及其现有单一职责。
// 边界：只修改本文件职责内逻辑；跨文件行为变化须同步调用方、实现与测试。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

import 'models.dart';

/// 关注度：一个 0..100 的可解释分数，回答「这条文件是不是用户真的在意的东西」。
///
/// 设计约束（见《智能内容识别与智能搜索-筹划案.md》）：
/// * 不起模型、不联网、不做黑箱打分——每条结论都能落到一句人话理由上；
/// * 只用于本机展示层的排序与隐藏，不改索引、不改文件；
/// * 用户的手动「关注 / 不关注」永远优先于自动打分。
const int kAttentionLow = 30;

class Attention {
  const Attention(this.score, this.reasons);

  final int score;

  /// 影响分数的主要理由，按权重从大到小。用于信息面板与菜单解释。
  final List<String> reasons;

  bool get low => score < kAttentionLow;
}

/// 目录噪声特征：应用缓存、构建产物、依赖目录、系统目录。命中越多扣得越狠。
const List<String> kNoiseSegments = [
  r'\appdata\',
  r'\windows\',
  r'\program files',
  r'\programdata\',
  r'\node_modules\',
  r'\.git\',
  r'\.dart_tool\',
  r'\build\',
  r'\dist\',
  r'\.cache\',
  r'\cache\',
  r'\tmp\',
  r'\temp\',
  '__macosx',
  r'\vendor\',
  r'\site-packages\',
  r'\pub-cache\',
  r'\.gradle\',
  r'\.vscode\',
];

/// 用户真正放东西的地方。
const List<String> kContentSegments = [
  r'\desktop\',
  r'\documents\',
  r'\pictures\',
  r'\dcim\',
  r'\videos\',
  r'\music\',
  r'\downloads\',
  r'\onedrive\',
  r'\wechat files\',
];

/// 名字里带这些词，通常是界面素材而不是内容。
const List<String> kAssetTokens = [
  'icon',
  'logo',
  'sprite',
  'favicon',
  'placeholder',
  'avatar',
  'thumb',
  '@2x',
  '_2x',
  'bg_',
  'ui_',
  'splash',
  'skeleton',
];

/// 文件名是否为「哈希名」（连续 ≥16 位小写十六进制）。
///
/// 以前用 `RegExp(r'[0-9a-f]{16,}')`：每次判定都要起一次正则引擎，全量
/// 14.7 万条扫一遍仅这一项就要几百毫秒。字符扫描是同一个判据、没有正则开销。
bool _looksHashed(String s) {
  var run = 0;
  for (var i = 0; i < s.length; i++) {
    final c = s.codeUnitAt(i);
    final hex = (c >= 0x30 && c <= 0x39) || (c >= 0x61 && c <= 0x66);
    if (hex) {
      if (++run >= 16) return true;
    } else {
      run = 0;
    }
  }
  return false;
}

/// 目录级路径事实：命中多少条噪声特征、是否落在常用目录里。
///
/// 这两项只由**目录**决定，与文件名无关。以前每条文件都拼一遍
/// `dir/name` 全路径、再跑 19 次 `contains` + 9 次 `contains`：一个 14.7 万
/// 条的视图算下来是一整块 2.7 秒的同步工作（trace：`VJOB sink 2719ms`），
/// 而目录只有几万个。按目录缓存一次，逐条只剩文件名那几项判定。
class _DirFacts {
  const _DirFacts(this.noise, this.content);
  final int noise;
  final bool content;
}

final Map<String, _DirFacts> _dirFactsCache = <String, _DirFacts>{};

/// 缓存上界：超过就整体丢掉重来，不让路径表无限长（索引换了目录也会走到）。
const int _dirFactsCap = 60000;

_DirFacts _dirFactsOf(String dir) {
  final hit = _dirFactsCache[dir];
  if (hit != null) return hit;
  if (_dirFactsCache.length >= _dirFactsCap) _dirFactsCache.clear();
  // 目录 + 分隔符：噪声片段都以 `\` 开头且以 `\` 结尾（只有 `__macosx`
  // 例外），出现在目录里的才可能命中，不会跨到文件名里去。
  final path = '${dir.replaceAll('/', r'\')}\\'.toLowerCase();
  var noise = 0;
  for (final seg in kNoiseSegments) {
    if (path.contains(seg)) noise++;
  }
  var content = false;
  for (final seg in kContentSegments) {
    if (path.contains(seg)) {
      content = true;
      break;
    }
  }
  return _dirFactsCache[dir] = _DirFacts(noise, content);
}

/// 打分器。`dirFanout` 由调用方预先统计（同一目录里有多少文件），
/// 用来识别「素材包」——一个目录里塞了几百张小图，基本不可能是用户
/// 逐张关心的内容。
class AttentionScorer {
  const AttentionScorer({
    required this.viewCounts,
    required this.detailSeen,
    required this.recent,
    required this.favorites,
  });

  final Map<String, int> viewCounts;
  final Map<String, int> detailSeen;
  final Map<String, int> recent;
  final Set<String> favorites;

  Attention score(MediaItem item, int dirFanout) {
    // 基线 55 而不是 50：一个普通文件不该天生被判成「低关注」。只有真的
    // 落在缓存/构建目录、或者体量小得像素材，才会掉到 30 以下。
    var s = 55;
    final reasons = <String>[];

    final facts = _dirFactsOf(item.dir);
    if (facts.noise > 0) {
      final d = (facts.noise * 15).clamp(0, 30);
      s -= d;
      reasons.add('在应用缓存/构建目录里');
    }

    if (facts.content) {
      s += 14;
      reasons.add('位于桌面、文档或图片等常用目录');
    }

    final name = item.name.toLowerCase();
    for (final token in kAssetTokens) {
      if (name.contains(token)) {
        s -= 10;
        reasons.add('文件名像界面素材');
        break;
      }
    }
    if (_looksHashed(name)) {
      s -= 8;
      reasons.add('文件名是哈希');
    }

    final kind = item.kind;
    final smallish = item.size < 80 * 1024;
    if (kind == MediaKind.image || kind == MediaKind.svg) {
      if (item.size < 6 * 1024) {
        s -= 14;
        reasons.add('不足 6KB 的小图');
      } else if (item.size < 20 * 1024) {
        s -= 8;
        reasons.add('不足 20KB 的小图');
      }
      final w = item.width, h = item.height;
      if (smallish && w != null && h != null && w <= 256 && h <= 256) {
        s -= 6;
        reasons.add('尺寸像图标（${w}×$h）');
      }
      // 一张足够大的图，无论放在哪个盘，都更像是内容而不是界面元素。
      if (item.size >= 200 * 1024 || (w != null && w >= 800)) {
        s += 8;
        reasons.add('是一张完整尺寸的图');
      }
    }

    if (kind == MediaKind.video || kind == MediaKind.audio) {
      final d = item.duration ?? 0;
      if (d >= 20) {
        s += 8;
        reasons.add('时长 ${d.round()} 秒的完整片段');
      }
    }

    // 素材包只惩罚「本来就是素材」的类型；照片、视频堆在一个目录里是正常的。
    if (smallish && ('image svg font binary other'.contains(kind.name))) {
      if (dirFanout >= 100) {
        s -= 8;
        reasons.add('同目录有 $dirFanout 个文件，像素材包');
      } else if (dirFanout >= 30) {
        s -= 4;
        reasons.add('同目录有 $dirFanout 个文件');
      }
    }

    final opens = viewCounts[item.rel] ?? 0;
    if (opens > 0) {
      s += (opens * 6).clamp(0, 16);
      reasons.add('你打开过 $opens 次');
    }
    if (detailSeen.containsKey(item.rel) || recent.containsKey(item.rel)) {
      s += 8;
      reasons.add('你最近看过它');
    }
    if (favorites.contains(item.rel)) {
      s += 25;
      reasons.add('已收藏');
    }

    // 理由只给信息面板看，最多三条。没有理由时复用同一个空列表，别为
    // 14.7 万条各分一个空 List（那是纯 GC 压力）。
    if (reasons.isEmpty) return Attention(s.clamp(0, 100), const <String>[]);
    return Attention(
        s.clamp(0, 100), reasons.length <= 3 ? reasons : reasons.take(3).toList());
  }

  /// 单词级别的快速判定，给「低关注度排到最后」用：返回是否低关注。
  bool isLow(MediaItem item, int dirFanout) => score(item, dirFanout).score < kAttentionLow;
}