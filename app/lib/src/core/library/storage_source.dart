// MED-IARY CONTRACT
// 职责：存储源：存储空间的逻辑分隔单位。
// 边界：保持纯数据/纯逻辑，不引入 dart:io、网络、平台通道或 Flutter UI。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 存储源：存储空间的逻辑分隔单位。
///
/// 一个存储源就是「一次加载 / 一次索引」的单位：本机的一块磁盘、一个 U 盘、
/// 一个映射网络盘各是一个存储源；将来的 iCloud、云盘、存储桶、NAS、S3、FTP
/// 也各是一个。它不是文件夹——用户登记的是「哪块存储接进来」，而不是「挑哪个
/// 目录」。同一台机器可以同时接多块存储，拔掉的存储源保留在列表里标成离线。
library;

/// 存储源的载体类型。
///
/// 前三种是本轮已经能真正读取 / 索引的本地载体；后几种是已登记的远程载体，
/// 当前版本只提供入口，不会发起任何连接（[StorageSource.connected] 为 false）。
enum StorageSourceKind {
  localDisk('本地磁盘'),
  removable('可移动磁盘'),
  networkShare('网络位置'),

  /// 云盘客户端挂成本地盘符的虚拟盘（Google Drive 等）：文件已落本地、
  /// 读写行为与本地盘一致，只标注载体，不区别对待。
  virtualDisk('虚拟盘'),
  iCloud('iCloud'),
  cloudDrive('云盘'),
  objectBucket('存储桶'),
  s3('S3'),
  nas('NAS'),
  ftp('FTP'),

  /// WebDAV（0.4 首个接通）：不复用 nas/cloudDrive——那两个是
  /// 「登记未接通」的载体占位，WebDAV 是已接通的协议型源，
  /// connected 语义与枚举方式都不同，混用会让 UI 分不清
  /// 「未接通登记项」和「真能枚举的源」。
  webdav('WebDAV');

  const StorageSourceKind(this.label);

  /// 展示用中文名。
  final String label;

  /// 已经能真正读取 / 索引的载体：本机盘、U 盘、映射网络盘。
  bool get isLocal =>
      this == localDisk ||
      this == removable ||
      this == networkShare ||
      this == virtualDisk;

  /// 固定盘：首次运行会自动成为存储源；U 盘与网络位置只出现在候选里，
  /// 由用户明确添加后才进入侧栏。
  bool get isFixedDisk => this == localDisk;

  /// 从索引服务报的卷类型映射。
  ///
  /// Windows 的 `GetDriveTypeW`：2 = 可移动、3 = 固定、4 = 网络、5 = 光驱、
  /// 6 = 内存盘。服务没报类型（老版本服务）时按固定盘处理，宁可多收一个
  /// 候选，也不要让已经存在的盘凭空消失。
  /// 已知云盘客户端的卷标特征。虚拟盘的卷类型不可靠（DriveFS 可能报
  /// fixed、也可能报 remote），卷标是唯一能认出「这是云盘挂的盘」的信号；
  /// 认不出就按卷类型走，行为不受影响，只是少个标注。
  static const _virtualLabelHints = [
    'google drive',
    'onedrive',
    'dropbox',
    'icloud',
    'pcloud',
    'box drive',
    'mega',
    '百度网盘',
    '阿里云盘',
    '夸克网盘',
    '天翼云盘',
    'pikpak',
  ];

  /// 卷类型 + 卷标 → 载体类型。虚拟盘优先按卷标认，其余按卷类型。
  static StorageSourceKind kindForVolume(String? type, String? label) {
    final l = (label ?? '').trim().toLowerCase();
    if (l.isNotEmpty && _virtualLabelHints.any(l.contains)) {
      return virtualDisk;
    }
    return fromVolumeType(type);
  }

  static StorageSourceKind fromVolumeType(String? type) {
    switch ((type ?? '').toLowerCase()) {
      case 'removable':
        return removable;
      case 'remote':
      case 'network':
        return networkShare;
      default:
        return localDisk;
    }
  }
}

class StorageSource {
  const StorageSource({
    required this.id,
    required this.kind,
    required this.name,
    this.root = '',
    this.letter = '',
    this.connected = true,
    this.config = const {},
  });

  /// 稳定标识。本地载体是 `local:<盘符>`，远程载体是 `remote:<类型>:<标识>`。
  final String id;
  final StorageSourceKind kind;

  /// 侧栏显示名（如「C 盘 · 数据」「我的 S3 桶」）。
  final String name;

  /// 本地载体的根路径（`C:/`）；远程载体为空，连接参数放在 [config]。
  final String root;

  /// 本地载体的盘符（大写字母）。
  final String letter;

  /// 远程载体是否已接通。本轮本地载体恒为 true，远程登记项恒为 false。
  final bool connected;

  /// 远程载体的连接参数（主机、端口、桶名…）。本轮只做占位，不参与连接。
  final Map<String, String> config;

  bool get isLocal => kind.isLocal;

  /// 点进这个存储源时用的页面 id。
  ///
  /// 本地载体沿用既有的 `drive:<盘符>`（视图引擎、目录树、计数都按它取数）；
  /// 远程载体用 `source:<id>`，等接通后由各自的 provider 提供条目。
  String get pageId =>
      isLocal && letter.isNotEmpty ? 'drive:$letter' : 'source:$id';

  StorageSource copyWith({
    StorageSourceKind? kind,
    String? name,
    bool? connected,
  }) =>
      StorageSource(
        id: id,
        kind: kind ?? this.kind,
        name: name ?? this.name,
        root: root,
        letter: letter,
        connected: connected ?? this.connected,
        config: config,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'kind': kind.name,
        'name': name,
        if (root.isNotEmpty) 'root': root,
        if (letter.isNotEmpty) 'letter': letter,
        'connected': connected,
        if (config.isNotEmpty) 'config': config,
      };

  static StorageSource? fromJson(Map map) {
    final id = '${map['id'] ?? ''}'.trim();
    if (id.isEmpty) return null;
    final rawKind = '${map['kind'] ?? ''}'.trim();
    final kind = StorageSourceKind.values.firstWhere(
      (k) => k.name == rawKind,
      orElse: () => StorageSourceKind.localDisk,
    );
    final rawLetter = '${map['letter'] ?? ''}'.trim().toUpperCase();
    final letter = rawLetter.length == 1 ? rawLetter : '';
    final rawName = '${map['name'] ?? ''}'.trim();
    final configRaw = map['config'];
    final config = <String, String>{};
    if (configRaw is Map) {
      configRaw.forEach((k, v) {
        config['$k'] = '$v';
      });
    }
    return StorageSource(
      id: id,
      kind: kind,
      name: rawName.isEmpty ? id : rawName,
      root: '${map['root'] ?? ''}',
      letter: letter,
      connected: map['connected'] != false,
      config: config,
    );
  }

  /// 造一个本地载体的存储源。卷标只用来补显示名，不参与去重。
  static StorageSource local({
    required String letter,
    required StorageSourceKind kind,
    String? label,
  }) {
    final l = letter.trim().toUpperCase();
    final clean = (label ?? '').trim();
    return StorageSource(
      id: 'local:$l',
      kind: kind,
      name: clean.isEmpty ? '$l 盘' : '$l 盘 · $clean',
      root: '$l:/',
      letter: l,
    );
  }
}

/// 服务报回来的一块盘的现状（对齐存储源清单的输入）。
class DrivePresence {
  const DrivePresence({
    required this.letter,
    this.volumeType = '',
    this.label = '',
    this.online = true,
  });

  final String letter;
  final String volumeType;
  final String label;
  final bool online;
}

/// 把存储源清单与「服务报回来的盘」对齐成一份注册表（2026-12-31 统一）。
///
/// 旧逻辑两套并存：服务 roots 含所有存在的盘符，应用 storageSources 只在
/// 首次运行时登记固定盘；没登记的盘（后出现的 Google Drive 虚拟盘等）
/// 在设置页以「扫描范围 · G:/」旧残余行露出，无文件数、无只扫/移除。
/// 现在单一注册表：在线的盘一律收编为正式存储源（一盘一行、同等对待，
/// 虚拟盘只标注类型），收编只登记、不触发扫描；用户明确移除过的盘符
/// 进 [removedLetters] 墓碑，不自动复活（设置页仍以统一行给「添加为
/// 存储源」入口）。离线且未登记的盘不收编，留在添加候选里。
List<StorageSource> reconcileStorageSources({
  required List<StorageSource> existing,
  required List<DrivePresence> drives,
  required Set<String> removedLetters,
}) {
  final byLetter = <String, DrivePresence>{};
  for (final d in drives) {
    final l = d.letter.trim().toUpperCase();
    if (l.length == 1) byLetter[l] = d;
  }
  final out = <StorageSource>[];
  final registered = <String>{};
  for (final s in existing) {
    if (s.isLocal && s.letter.isNotEmpty) {
      registered.add(s.letter);
      final d = byLetter[s.letter];
      if (d != null) {
        final want =
            StorageSourceKind.kindForVolume(d.volumeType, d.label);
        // 卷标一时取不到时别把已认出的虚拟盘降回网络位置/本地磁盘。
        final stickyVirtual = s.kind == StorageSourceKind.virtualDisk &&
            d.label.trim().isEmpty;
        if (want != s.kind && !stickyVirtual) {
          out.add(s.copyWith(kind: want));
          continue;
        }
      }
    }
    out.add(s);
  }
  for (final d in drives) {
    final l = d.letter.trim().toUpperCase();
    if (l.length != 1 || !d.online) continue;
    if (registered.contains(l) || removedLetters.contains(l)) continue;
    out.add(StorageSource.local(
      letter: l,
      kind: StorageSourceKind.kindForVolume(d.volumeType, d.label),
      label: d.label,
    ));
    registered.add(l);
  }
  out.sort((a, b) {
    if (a.isLocal != b.isLocal) return a.isLocal ? -1 : 1;
    if (a.isLocal) return a.letter.compareTo(b.letter);
    final k = a.kind.index.compareTo(b.kind.index);
    return k != 0 ? k : a.name.compareTo(b.name);
  });
  return out;
}
