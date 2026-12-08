/// 「不关注目录」规则。
///
/// 为什么不是「扫描时排除」：文件在本机就一定要被检出来。装在盘上的东西
/// 不会因为我们不想看就消失，扫描层把它剔掉，等于「假装没看到」——数字
/// 变小了、搜索搜不到、用户也没法核对。所以收纳口径一条不改，规则只作用
/// 在展示层：
///
///   * 命中规则 → 默认沉到列表末尾（仍然可见、仍然可搜索、仍然计数）；
///   * 每条规则命中多少项，设置页里逐条列出来，可关、可删；
///   * 把「沉底」关掉，这批文件立刻回到正常排序里。
///
/// 判定是一次性的：规则本身是唯一输入，同一路径永远得到同一结果，不随
/// 时间、访问频次、阈值漂移。要撤销就删规则，删掉即恢复。
class MuteRule {
  MuteRule({
    required this.id,
    required this.label,
    required this.needles,
    this.enabled = true,
  });

  /// 稳定 id，写进偏好存档；不要因为改文案而改它。
  final String id;
  final String label;

  /// 路径片段，全部命中才算这条规则成立（AND）。统一小写、正斜杠。
  final List<String> needles;
  bool enabled;

  String get summary => needles.join('  +  ');

  Map<String, dynamic> toJson() => {
        'id': id,
        'label': label,
        'needles': needles,
        'enabled': enabled,
      };

  static MuteRule? fromJson(Map<String, dynamic> m) {
    final id = m['id'];
    if (id is! String || id.isEmpty) return null;
    final raw = (m['needles'] as List?) ?? const [];
    final needles = <String>[];
    for (final e in raw) {
      final s = '$e'.trim().toLowerCase().replaceAll('\\', '/');
      if (s.isNotEmpty) needles.add(s);
    }
    if (needles.isEmpty) return null;
    return MuteRule(
      id: id,
      label: (m['label'] as String?) ?? id,
      needles: needles,
      enabled: (m['enabled'] as bool?) ?? true,
    );
  }
}

/// 默认规则：本机实测的「软件本体」大户（2026-12-08，18.9 万条索引里
/// 约 11.7 万条落在这几类目录）。全部是发行包/安装目录，不是用户作品。
List<MuteRule> defaultMuteRules() => [
      MuteRule(
        id: 'unity-install',
        label: 'Unity 安装目录',
        needles: ['/unity/installation/'],
      ),
      MuteRule(
        id: 'texlive',
        label: 'TeX Live 发行包',
        needles: ['/texlive/'],
      ),
      MuteRule(
        id: 'softwares',
        label: 'Softwares 软件本体',
        needles: ['/softwares/'],
      ),
      MuteRule(
        id: 'vs-shared',
        label: 'Visual Studio 共享资源',
        needles: ['/visual studio/sharedcomponents'],
      ),
      MuteRule(
        id: 'maya-wi',
        label: 'Maya 安装镜像',
        needles: ['/autodesk/wi/'],
      ),
      MuteRule(
        id: 'py-site-packages',
        label: 'Python 运行库',
        needles: ['/site-packages/'],
      ),
      MuteRule(
        id: 'middlewares',
        label: '中间件发行包',
        needles: ['/middlewares/'],
      ),
      MuteRule(
        id: 'pyinstaller',
        label: '打包运行时 _internal',
        needles: ['/_internal/'],
      ),
    ];

/// 归一化路径：小写 + 正斜杠。规则与路径都走这一个函数，避免两套写法。
String normalizeMutePath(String p) => p.toLowerCase().replaceAll('\\', '/');

/// 命中哪条规则；都不命中返回 null。按规则顺序取第一条。
String? matchMuteRule(List<MuteRule> rules, String path) {
  if (rules.isEmpty) return null;
  final p = normalizeMutePath(path);
  for (final r in rules) {
    if (!r.enabled) continue;
    var all = true;
    for (final n in r.needles) {
      if (!p.contains(n)) {
        all = false;
        break;
      }
    }
    if (all) return r.id;
  }
  return null;
}