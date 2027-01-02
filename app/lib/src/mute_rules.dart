// MED-IARY CONTRACT
// 职责：「不关注目录 / 不关注文件名」规则。
// 边界：只修改本文件职责内逻辑；跨文件行为变化须同步调用方、实现与测试。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 「不关注目录 / 不关注文件名」规则。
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
///
/// 支持两种作用域，因为它们的成本差一个量级：
///   * [MuteScope.dir]（默认）看目录 —— 目录数量远少于文件数，判定结果可以
///     按目录缓存，18 万条也只算几万次；
///   * [MuteScope.name] 看文件名（basename）—— 只能逐条判，用「最长字面
///     片段先 contains 预筛」挡住绝大多数，只有极少数才真的跑正则。
///
/// 片段支持 glob：`*` 任意长度、`?` 单字符；不含通配符时按「包含」处理
/// （和旧版规则完全兼容）。
enum MuteScope { dir, name }

class _Needle {
  _Needle(String raw) {
    final p = raw.toLowerCase().replaceAll('\\', '/');
    if (!p.contains('*') && !p.contains('?')) {
      _literal = p;
      return;
    }
    final buf = StringBuffer('^');
    for (final unit in p.runes) {
      final ch = String.fromCharCode(unit);
      if (ch == '*') {
        buf.write('.*');
      } else if (ch == '?') {
        buf.write('.');
      } else {
        buf.write(RegExp.escape(ch));
      }
    }
    buf.write(r'$');
    _re = RegExp(buf.toString());
    for (final seg in p.split(RegExp(r'[*?]'))) {
      if (seg.length > _pre.length) _pre = seg;
    }
  }

  String? _literal;
  RegExp? _re;
  String _pre = '';

  bool matches(String s) {
    if (_literal != null) return s.contains(_literal!);
    if (_pre.isNotEmpty && !s.contains(_pre)) return false;
    return _re!.hasMatch(s);
  }
}

class MuteRule {
  MuteRule({
    required this.id,
    required this.label,
    required this.needles,
    this.scope = MuteScope.dir,
    this.enabled = true,
  }) : _compiled = needles.map(_Needle.new).toList();

  /// 稳定 id，写进偏好存档；不要因为改文案而改它。
  final String id;
  final String label;

  /// 片段列表，全部命中才算这条规则成立（AND）。小写、正斜杠、可含 glob。
  final List<String> needles;
  final MuteScope scope;
  bool enabled;

  final List<_Needle> _compiled;

  bool get byName => scope == MuteScope.name;

  String get summary => needles.join('  +  ');

  String get scopeLabel => byName ? '文件名' : '路径';

  bool matches(String subject) {
    for (final n in _compiled) {
      if (!n.matches(subject)) return false;
    }
    return true;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'label': label,
        'needles': needles,
        'scope': scope.name,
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
      // 老存档没有 scope，一律按路径处理，规则含义不变。
      scope: m['scope'] == 'name' ? MuteScope.name : MuteScope.dir,
      enabled: (m['enabled'] as bool?) ?? true,
    );
  }
}

/// 默认规则：本机实测的「软件本体」大户（2026-12-08，18.9 万条索引里
/// 约 11.2 万条落在这几类目录）。全部是发行包/安装目录，不是用户作品。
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

/// 在 [rules] 里找第一条命中 [subject] 的规则；都不命中返回 null。
///
/// 调用方负责决定 subject：目录规则传目录，文件名规则传 basename。
String? matchMuteRule(List<MuteRule> rules, String subject) {
  if (rules.isEmpty) return null;
  final s = normalizeMutePath(subject);
  for (final r in rules) {
    if (!r.enabled) continue;
    if (r.matches(s)) return r.id;
  }
  return null;
}