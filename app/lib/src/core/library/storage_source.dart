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
  iCloud('iCloud'),
  cloudDrive('云盘'),
  objectBucket('存储桶'),
  s3('S3'),
  nas('NAS'),
  ftp('FTP');

  const StorageSourceKind(this.label);

  /// 展示用中文名。
  final String label;

  /// 已经能真正读取 / 索引的载体：本机盘、U 盘、映射网络盘。
  bool get isLocal =>
      this == localDisk || this == removable || this == networkShare;

  /// 固定盘：首次运行会自动成为存储源；U 盘与网络位置只出现在候选里，
  /// 由用户明确添加后才进入侧栏。
  bool get isFixedDisk => this == localDisk;

  /// 从索引服务报的卷类型映射。
  ///
  /// Windows 的 `GetDriveTypeW`：2 = 可移动、3 = 固定、4 = 网络、5 = 光驱、
  /// 6 = 内存盘。服务没报类型（老版本服务）时按固定盘处理，宁可多收一个
  /// 候选，也不要让已经存在的盘凭空消失。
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
