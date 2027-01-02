// MED-IARY CONTRACT
// 职责：执行索引查询、过滤与排序的纯查询逻辑。
// 边界：保持服务接口向后兼容；重 I/O 与解码通过 isolate/批处理隔离。
// 红线：不得阻塞服务事件循环，不得因单个坏文件中断全库索引，不得改动用户原文件。
// 回归：dart analyze；dart test；改动接口时补对应协议/探针回归用例。
// END CONTRACT

// Mediary · 索引查询语言
//
// 为什么要有这一层：只按文件名做 `contains` 是检索，不是「找东西」。
// 用户真正会问的是「三千万像素那张」「竖着的、偏暖的」「2019 年拍的」
// 「和谁重复的」——这些问题在文件名里根本没有答案，只能靠索引侧的
// 像素与 EXIF 元数据回答。
//
// 语法（空格分词，全部 AND；任何词前加 `-` 表示取反）：
//
//   风景 2023                自由词：名称 / 路径 包含，全部命中才算
//   w>2560 h<1080            像素宽高，支持 > >= < <= = 与 w1920 裸写
//   3840x2160                精确尺寸，`*` 可作通配（3840x*）
//   横 / 竖 / 方              构图，5% 容差；也认 landscape/portrait/square
//   暖 / 冷 / 灰              平均色偏（R-B 差 > 12 为暖，< -12 为冷）
//   亮 / 暗                   明度 ≥ 62 / ≤ 34；也可写 lu>70
//   cam:sony                 相机标识包含
//   year:2019                拍摄年（没有拍摄时间时退回修改年）
//   size>10mb                文件体积，支持 kb / mb / gb
//   dup                      只留「有重复副本」的那些
//
// 解析失败（比如 `w>`）不会报错，那个词退化成自由词，用户仍能看到结果，
// 只是结果不对——比弹一个「语法错误」更接近桌面搜索的手感。

/// 查询只需要这些字段。`Entry` 实现它即可，不必让 query.dart 认识整个索引。
abstract class QueryEntry {
  String get name;
  String get path;
  int get size;
  int get modifiedMs;
  int? get shotMs;
  int? get width;
  int? get height;
  int? get rgb;
  int? get luma;
  String? get camera;

  // ---- 音频（没有音频元数据时全为 null，谓词自然不命中）----
  int? get durationMs;
  int? get sampleRate;
  int? get bitrateKbps;
  String? get title;
  String? get artist;
  String? get album;
}

class IndexQuery {
  IndexQuery._(this.tokens, this.text);

  /// 原始分词，用于界面上回显「你搜了什么」。
  final List<String> tokens;

  /// 只保留自由词，服务端仍能把它当 `contains` 用。
  final List<String> text;

  /// 谓词，全部为真才算命中。
  final List<bool Function(QueryEntry, Set<String>? dupPaths)> _tests = [];

  bool get isEmpty => _tests.isEmpty && text.isEmpty;
  bool get hasPredicate => _tests.isNotEmpty;

  static final RegExp _cmp = RegExp(
    r'^(w|width|h|height|lu|luma|size|s|year)\s*(>=|<=|>|<|=|:)\s*([0-9.]+)\s*(kb|mb|gb|k|m|g)?$',
  );
  static final RegExp _dims = RegExp(r'^([0-9]+|\*)\s*[x×]\s*([0-9]+|\*)$');

  /// 时长单独一套单位：秒 / 分 / 时，和文件体积的 kb/mb/gb 不能混。
  static final RegExp _dur = RegExp(r'^(dur|时长)\s*(>=|<=|>|<|=|:)\s*([0-9.]+)\s*(s|sec|m|min|h)?$');

  static IndexQuery parse(String raw) {
    final tokens = raw
        .trim()
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList(growable: false);
    final words = <String>[];
    final tests = <bool Function(QueryEntry, Set<String>?)>[];
    for (final token in tokens) {
      final negate = token.length > 1 && token.startsWith('-');
      final body = (negate ? token.substring(1) : token).toLowerCase();
      final test = _parseToken(body);
      if (test == null) {
        // 自由词也要支持取反：`-截图` 不能变成「必须包含截图」。
        // （之前这里无条件 words.add，取反词一律被当成正向词，是静默错误。）
        if (negate) {
          tests.add((e, _) =>
              !'${e.name}\n${e.path}\n${e.title ?? ''}\n${e.artist ?? ''}\n${e.album ?? ''}'
                  .toLowerCase()
                  .contains(body));
        } else {
          words.add(body);
        }
        continue;
      }
      tests.add(negate ? (e, d) => !test(e, d) : test);
    }
    final q = IndexQuery._(tokens, words);
    q._tests.addAll(tests);
    return q;
  }

  static bool Function(QueryEntry, Set<String>?)? _parseToken(String t) {
    switch (t) {
      case '横':
      case '横向':
      case 'landscape':
        return (e, _) => _orientation(e) == 1;
      case '竖':
      case '竖向':
      case 'portrait':
        return (e, _) => _orientation(e) == -1;
      case '方':
      case '方形':
      case 'square':
        return (e, _) => _orientation(e) == 0;
      case '暖':
      case '暖色':
      case 'warm':
        return (e, _) => _temp(e) == 1;
      case '冷':
      case '冷色':
      case 'cool':
        return (e, _) => _temp(e) == -1;
      case '灰':
      case '中性':
      case 'neutral':
        return (e, _) => _temp(e) == 0;
      case '亮':
      case '明亮':
        return (e, _) => (e.luma ?? -1) >= 62;
      case '暗':
        return (e, _) => e.luma != null && e.luma! <= 34;
      case 'dup':
      case '重复':
      case '重复图片':
        return (e, d) => d != null && d.contains(e.path);
    }

    final dims = _dims.firstMatch(t);
    if (dims != null) {
      final w = dims.group(1) == '*' ? null : int.parse(dims.group(1)!);
      final h = dims.group(2) == '*' ? null : int.parse(dims.group(2)!);
      return (e, _) {
        if (e.width == null || e.height == null) return false;
        if (w != null && e.width != w) return false;
        if (h != null && e.height != h) return false;
        return true;
      };
    }

    final durM = _dur.firstMatch(t);
    if (durM != null) {
      final op = durM.group(2)!;
      var v = double.parse(durM.group(3)!);
      final unit = durM.group(4);
      if (unit == 'm' || unit == 'min') v *= 60;
      if (unit == 'h') v *= 3600;
      final ms = (v * 1000).round();
      return (e, _) {
        final d = e.durationMs;
        if (d == null) return false;
        return switch (op) {
          '>' => d > ms,
          '>=' => d >= ms,
          '<' => d < ms,
          '<=' => d <= ms,
          _ => d == ms,
        };
      };
    }

    if (t.startsWith('artist:') || t.startsWith('艺人:')) {
      final needle = _afterPrefix(t, 'artist:', '艺人:').toLowerCase();
      if (needle.isEmpty) return null;
      return (e, _) => (e.artist ?? '').toLowerCase().contains(needle);
    }
    if (t.startsWith('album:') || t.startsWith('专辑:')) {
      final needle = _afterPrefix(t, 'album:', '专辑:').toLowerCase();
      if (needle.isEmpty) return null;
      return (e, _) => (e.album ?? '').toLowerCase().contains(needle);
    }

    final camAt = t.startsWith('cam:') || t.startsWith('相机:');
    if (camAt) {
      final needle = _afterPrefix(t, 'cam:', '相机:');
      if (needle.isEmpty) return null;
      return (e, _) => (e.camera ?? '').toLowerCase().contains(needle);
    }

    final bare = RegExp(r'^(w|width|h|height)([0-9]+)$').firstMatch(t);
    if (bare != null) {
      final v = int.parse(bare.group(2)!);
      final isW = bare.group(1)!.startsWith('w');
      return isW ? (e, _) => e.width == v : (e, _) => e.height == v;
    }

    final srM = RegExp(r'^(sr|采样率)\s*(>=|<=|>|<|=|:)\s*([0-9]+)$').firstMatch(t);
    if (srM != null) {
      final op = srM.group(2)!;
      final v = int.parse(srM.group(3)!);
      return (e, _) {
        final r = e.sampleRate;
        if (r == null) return false;
        return switch (op) {
          '>' => r > v,
          '>=' => r >= v,
          '<' => r < v,
          '<=' => r <= v,
          _ => r == v,
        };
      };
    }
    final brM = RegExp(r'^(br|码率)\s*(>=|<=|>|<|=|:)\s*([0-9]+)$').firstMatch(t);
    if (brM != null) {
      final op = brM.group(2)!;
      final v = int.parse(brM.group(3)!);
      return (e, _) {
        final r = e.bitrateKbps;
        if (r == null) return false;
        return switch (op) {
          '>' => r > v,
          '>=' => r >= v,
          '<' => r < v,
          '<=' => r <= v,
          _ => r == v,
        };
      };
    }

    final m = _cmp.firstMatch(t);
    if (m == null) return null;
    final field = m.group(1)!;
    final op = m.group(2)!;
    var value = double.parse(m.group(3)!);
    final unit = m.group(4);
    if (unit != null && (field == 'size' || field == 's')) {
      final mult = switch (unit) {
        'kb' || 'k' => 1024.0,
        'mb' || 'm' => 1024.0 * 1024,
        'gb' || 'g' => 1024.0 * 1024 * 1024,
        _ => 1.0,
      };
      value *= mult;
    }
    bool cmp(num? actual) {
      if (actual == null) return false;
      return switch (op) {
        '>' => actual > value,
        '>=' => actual >= value,
        '<' => actual < value,
        '<=' => actual <= value,
        _ => actual == value,
      };
    }

    return switch (field) {
      'w' || 'width' => (e, _) => cmp(e.width),
      'h' || 'height' => (e, _) => cmp(e.height),
      'lu' || 'luma' => (e, _) => cmp(e.luma),
      'size' || 's' => (e, _) => cmp(e.size),
      'year' => (e, _) {
        final ms = e.shotMs ?? e.modifiedMs;
        return DateTime.fromMillisecondsSinceEpoch(ms).year == value.round();
      },
      _ => (e, _) => false,
    };
  }

  /// 取「前缀之后」的关键词。
  ///
  /// 中文别名比英文短（`专辑:` 3 个字符、`album:` 6 个），不能一律按英文长度切：
  /// 以前 `专辑:范特西` 走 `substring(6)`，切出来是空串，于是整条中文别名支路
  /// 静默失效——不报错，只是搜不到。
  static String _afterPrefix(String token, String ascii, String cjk) =>
      token.substring(token.startsWith(ascii) ? ascii.length : cjk.length);

  /// 1 = 横，-1 = 竖，0 = 方，null = 没有像素信息。
  static int? _orientation(QueryEntry e) {
    final w = e.width, h = e.height;
    if (w == null || h == null || h == 0) return null;
    final a = w / h;
    if (a > 1.05) return 1;
    if (a < 0.95) return -1;
    return 0;
  }

  static int? _temp(QueryEntry e) {
    final v = e.rgb;
    if (v == null) return null;
    final d = ((v >> 16) & 0xFF) - (v & 0xFF);
    if (d > 12) return 1;
    if (d < -12) return -1;
    return 0;
  }

  bool matches(QueryEntry e, {Set<String>? dupPaths}) {
    for (final t in text) {
      // 音频的标题 / 艺人 / 专辑也算「内容」：搜「周杰伦」不该要求
      // 文件名里带这三个字——文件叫 01.mp3 才是最正常的情况。
      final hay =
          '${e.name}\n${e.path}\n${e.title ?? ''}\n${e.artist ?? ''}\n${e.album ?? ''}'.toLowerCase();
      if (!hay.contains(t)) return false;
    }
    for (final test in _tests) {
      if (!test(e, dupPaths)) return false;
    }
    return true;
  }
}