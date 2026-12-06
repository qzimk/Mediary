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

final RegExp _hashName = RegExp(r'[0-9a-f]{16,}');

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

    final path = '${item.dir}/${item.name}'.toLowerCase().replaceAll('/', r'\');
    var noise = 0;
    for (final seg in kNoiseSegments) {
      if (path.contains(seg)) noise++;
    }
    if (noise > 0) {
      final d = (noise * 15).clamp(0, 30);
      s -= d;
      reasons.add('在应用缓存/构建目录里');
    }

    final content = kContentSegments.any(path.contains);
    if (content) {
      s += 14;
      reasons.add('位于桌面、文档或图片等常用目录');
    }

    final name = item.name.toLowerCase();
    if (kAssetTokens.any(name.contains)) {
      s -= 10;
      reasons.add('文件名像界面素材');
    }
    if (_hashName.hasMatch(name)) {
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

    return Attention(s.clamp(0, 100), reasons.take(3).toList());
  }

  /// 单词级别的快速判定，给「低关注度排到最后」用：返回是否低关注。
  bool isLow(MediaItem item, int dirFanout) => score(item, dirFanout).score < kAttentionLow;
}