// MED-IARY CONTRACT
// 职责：全盘扫描与探针调度。
// 边界：只管枚举、探针与回填；API 路由留在 api_server。
// 红线：索引只读源文件；占位文件不得触发下载。
// 回归：dart analyze；dart test。
// END CONTRACT

// Mediary · 扫描器（扩展名表 / 解码池 / 回填任务；Scanner 本体待下一小步并入）
//
// 2027-01-01 爬坡拆分第八块（scanner 上半）：自 bin/mediary_service.dart
// 机械搬移，注释原样跟随、行为不变。Scanner 本体约 1000 行，一次搬完
// 违反一小步，故先搬其前置的收纳扩展名表、跳过名单、解码池与回填任务；
// 这些符号仍被 bin 内的 Scanner 引用，跨文件须改公开名（_mediaExts 等
// 去下划线，_ProbePool -> ProbePool，_BackfillJob -> BackfillJob），
// bin 内调用点同步改名，与 config / duplicates / stats 轮同一口径。
// _probeChunk 只被解码池内部用，保持私有随块搬移。
// 回归：dart analyze bin lib test；dart test（service）对照拆分基线。

//
// 2027-01-01 爬坡拆分第九块（scanner 本体）：Scanner 类（约 980 行，
// 一个完整类，硬劈成 extension 就不是机械搬移，故整类一次搬）与它
// 唯一依赖的 bin 内符号 kMaxEntries（含其上限注释）一并并入本文件，
// 注释原样跟随、行为不变（Scanner / kMaxEntries 本就是公开名，
// 唯一改名 _saveCache -> saveCache：bin 的 /api/shutdown 路径有一处
// 块外调用，跨文件须公开，与 config / duplicates / stats 轮同一口径；
// 其余依赖 ServiceConfig / IndexStore / Entry / readExif / driveOnline /
// log / kDirtyStats 等均已在 lib 内，见 imports）。bin 内的 ApiServer /
// main 经 import 用原名。

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'audio_probe.dart';
import 'config.dart';
import 'dir_enum.dart';
import 'drives.dart';
import 'entry.dart';
import 'exif.dart';
import 'image_probe.dart';
import 'index_store.dart';
import 'stats.dart';

/* ------------------------------------------------------------------ */
/* 扫描器                                                              */
/* ------------------------------------------------------------------ */

/// 收纳范围内的扩展名（目标书 v3.6）：媒体、可展示网页、有阅读意义的文档。
/// 源码、配置、结构化/表格数据、归档、字体、程序文件一律不收。
const Set<String> mediaExts = {
  // images
  'jpg', 'jpeg', 'jpe', 'png', 'gif', 'webp', 'bmp', 'tif', 'tiff', 'avif',
  'heic', 'ico', 'svg',
  // 位图/矢量全格式（2027-01-01，与 app extKindMap 同步，矩阵测试守）
  'jfif', 'pjpeg', 'pjp', 'jfi', 'apng', 'cur', 'ani', 'dib',
  'heif', 'heics', 'heifs', 'hif', 'avifs', 'jxl', 'jp2', 'j2k',
  'jpf', 'jpx', 'jpm', 'j2c', 'jpc', 'tga', 'icb', 'vda',
  'pcx', 'pnm', 'pbm', 'pgm', 'ppm', 'pam', 'pfm', 'exr',
  'hdr', 'rgbe', 'qoi', 'dds', 'ktx', 'ktx2', 'xbm', 'xpm',
  'mpo', 'wbmp', 'jxr', 'hdp', 'wdp', 'jng', 'mng', 'fpx',
  'pcd', 'pict', 'pct', 'ras', 'sun', 'sgi', 'rgb', 'rgba',
  'bw', 'int', 'inta', 'xwd', 'cin', 'dpx', 'fits', 'fit',
  'fts', 'flif', 'bpg', 'miff', 'otb', 'sct', 'vtf', 'astc',
  'pvr', 'basis', 'iff', 'ilbm', 'lbm', 'koa', 'ora', 'icns',
  'ecw', 'jls', 'cr2', 'cr3', 'crw', 'nef', 'nrw', 'arw',
  'srf', 'sr2', 'dng', 'orf', 'rw2', 'raf', 'srw', 'pef',
  'erf', 'kdc', 'dcr', 'mos', 'mrw', 'x3f', 'iiq', '3fr',
  'fff', 'gpr', 'rwl', 'mef', 'svgz', 'emf', 'wmf', 'emz',
  'wmz', 'vsd', 'vsdx', 'vss', 'vssx', 'vst', 'vstx', 'vdx',
  'vsdm', 'vssm', 'vstm', 'drawio', 'dio', 'mmd', 'mermaid', 'puml',
  'plantuml', 'pu', 'iuml', 'wsd', 'dot', 'gv', 'xmind', 'mm',
  'mindnode', 'mind', 'mmap', 'opml', 'excalidraw', 'excalidrawlib', 'tldraw', 'tldr',
  'dia', 'odg', 'otg', 'fodg', 'sxd', 'graffle', 'cgm', 'hpgl',
  'plt', 'hgl', 'ipe', 'gml', 'graphml', 'gexf', 'drw', 'wpg',
  'cmx',
  // video
  'mp4', 'm4v', 'mov', 'webm', 'mkv', 'avi', 'ogv', 'wmv', 'flv', 'asf',
  'mpg', 'mpeg', 'mpe', 'm2ts', 'mts', '3gp', '3g2', 'f4v',
  'rm', 'rmvb', 'vob', 'qt',
  '264', '265', '360', '3gp2', '3gpp', '3gpp2', 'amv', 'av1', 'avc', 'axv',
  'bik', 'bk2', 'cine', 'cpk', 'dif', 'divx', 'dpg', 'dv', 'dvr', 'dvr-ms',
  'dxa', 'evo', 'f4p', 'film', 'flc', 'fli', 'gifv', 'gxf', 'h261', 'h263',
  'h264', 'h265', 'hevc', 'insv', 'ivf', 'lrf', 'lrv', 'm1v', 'm2p', 'm2t',
  'm2v', 'm4s', 'mj2', 'mk3d', 'mjpg', 'mod', 'mods', 'moflex', 'mp4v',
  'mpeg4', 'mpg4', 'mpv', 'mtv', 'mve', 'mxf', 'nut', 'ogx', 'pva', 'rec',
  'roq', 'smk', 'swf', 'tod', 'tp', 'trp', 'viv', 'vivo', 'vmd', 'vp8',
  'vp9', 'vro', 'wm', 'wtv', 'xvid', 'y4m',
  'crf', 'drc', 'gvi', 'mp2v', 'mpeg1', 'mpeg2', 'mpv2', 'mxg', 'nsv', 'nuv', 'ogm', 'ps', 'rpl', 'thp', 'tts', 'txd', 'xesc', 'r3d', 'braw', 'ari', 'arx', 'crm', 'nev', 'h266', 'vvc', 'jxs',
  // audio
  'mp3', 'wav', 'aac', 'm4a', 'flac', 'ogg', 'oga', 'opus', 'wma', 'aiff', 'aif',
  '669', '8svx', 'aa', 'aax', 'ac3', 'ac4', 'adx', 'aifc', 'amb', 'amr',
  'amf', 'ape', 'ast', 'at3', 'at9', 'au', 'awb', 'bfstm', 'bonk', 'brstm',
  'bwf', 'c2', 'caf', 'dff', 'dsf', 'dsm', 'dss', 'dts', 'dtshd', 'dtsma',
  'dvf', 'eac3', 'ec3', 'f4a', 'f4b', 'far', 'gdm', 'gsm', 'gym', 'hca',
  'hes', 'ilbc', 'it', 'kar', 'kss', 'm4b', 'm4p', 'm4r', 'med', 'mid',
  'midi', 'mka', 'mlp', 'mmf', 'mp+', 'mp1', 'mp2', 'mpa', 'mpc', 'mpp',
  'msv', 'mtm', 'nmf', 'nsf', 'nsfe', 'ofr', 'ofs', 'okt', 'oma', 'omg',
  'psm', 'ptm', 'ra', 'ram', 'rf64', 'rmi', 's3m', 'sap', 'sd2', 'shn',
  'sid', 'snd', 'son', 'spc', 'spx', 'stm', 'tak', 'thd', 'tta', 'ult',
  'uni', 'vgm', 'vgz', 'voc', 'vox', 'w64', 'weba', 'wv', 'xi', 'xm',
  '3ga', 'a52', 'adt', 'adts', 'aob', 'm5p', 'mpga', 'mus', 'qcp', 'vqf', 'xa', 'iamf', 'mha1', 'mhm1', 'alac',
  // documents
  'pdf', 'md', 'markdown', 'txt', 'log', 'epub',
  'docx', 'doc', 'rtf', 'xlsx', 'xls', 'pptx', 'ppt', 'pps', 'ppsx', 'key',
  'odt', 'ods', 'odp',
  // web pages (kept: renderable page stays in the visual centre)
  // 网页快捷方式同规则收纳：能截图作缩略图，截不到显示浏览器图标。
  'html', 'htm', 'url', 'webloc',
  // design / model
  'psd', 'ai', 'fig', 'sketch', 'glb', 'gltf', 'obj', 'fbx', 'stl',
  // 工程源文件（v3.10 起收纳）。只收「打开的工程」，不收编译/导入中间产物
  // —— `.asset` `.meta` `.pak` `.manifest` `.dat` `.pdb` 这些仍一律不收。
  // 3D：建模 / 场景 / 雕刻 / CAD 实体
  'skp', 'blend', 'blend1', 'max', 'c4d', 'ma', 'mb', '3dm', '3ds', 'dae',
  'ply',
  'lwo', 'lws', 'x3d', 'wrl', 'usd', 'usda', 'usdc', 'usdz', 'abc', 'vrm',
  'ztl', 'zpr', 'hip', 'hipnc', 'f3d', 'sldprt', 'sldasm', 'prt', 'stp', 'step',
  'iges', 'igs',
  // 2D：插画 / 排版 / 矢量设计稿
  'psb', 'kra', 'clip', 'afdesign', 'afphoto', 'afpub', 'indd', 'idml', 'cdr',
  'xcf', 'sai', 'sai2', 'eps', 'xd', 'fh', 'procreate',
  // 建筑 / 工程图
  'dwg', 'dxf', 'dgn', 'rvt', 'rfa', 'ifc',
  // 剪辑 / 合成 / 音频工程
  'prproj', 'aep', 'aepx', 'veg', 'kdenlive', 'drp', 'fcpxml', 'mogrt',
  'flp', 'als', 'rpp', 'cpr', 'sesx', 'ptx', 'band',
  // 引擎工程包：一个文件就代表一份可打开的工程
  'unitypackage', 'uasset', 'umap',
};

const Set<String> archiveExts = {'zip', 'rar', '7z', 'tar', 'gz'};
const Set<String> binaryExts = {
  'exe',
  'dll',
  'so',
  'bin',
  'dmg',
  'iso',
  'msi',
  'sys',
  'pak'
};

/// 值得读 EXIF 的格式。HEIC 的 EXIF 在 ISO-BMFF 的 box 里，不走 APP1，
/// 需要另一套解析；先不给它开，等真有 HEIC 图库再补。
/// PNG 走 `eXIf` 块（v1 元数据写入会写它，不读就会出现「改完时间轴不动」）。
const Set<String> exifExts = {'jpg', 'jpeg', 'jpe', 'tif', 'tiff', 'png'};

/// 小于这个体积不读 EXIF。
///
/// 原先是 2048，用来跳过图标与缩略图；但一张 887 字节的测试图带上 EXIF 之后
/// 就被这条挡在门外——用户改完拍摄时间，索引里永远是空的，看起来就是没生效。
/// 读一次只是开文件读 96KB，对这种文件等于读整个文件，成本可以忽略，所以降到
/// 512。**扫描与单条重探必须用同一个值**，否则同一个文件换个入口就有两种结果。
const int exifMinBytes = 512;

const Set<String> skipFileNames = {
  'desktop.ini',
  'thumbs.db',
  'ehthumbs.db',
  '.ds_store',
  'iconcache.db',
  'iconcache',
};

const Set<String> skipDirNames = {
  // 系统
  'windows', 'program files', 'program files (x86)', 'programdata',
  'windowsapps',
  r'$recycle.bin', 'system volume information', 'recovery', r'$windows.~bt',
  r'$windows.~ws',
  'perflogs', 'config.msi', 'msocache',
  // 用户缓存 / 应用数据
  'appdata', 'application data', 'local settings',
  // 开发产物与依赖
  'node_modules', '.git', '.svn', '.hg', '__pycache__', '.cache', '.gradle',
  '.dart_tool', '.pub-cache', '.nuget', '.npm', '.m2', '.cargo', '.rustup',
  'target', 'build', 'dist', 'obj', '.next', '.nuxt', '.terraform',
  '.venv', 'venv', '.idea', '.vscode',
  // macOS
  'library', 'deriveddata', '.trash', '.trashes', '.spotlight-v100',
  '.fseventsd',
  // 其它
  'temp', 'tmp',
};

/// 判断一条路径是不是 Mediary 自己的产物（索引/封面/波形/网页快照缓存、
/// 回归报告、服务自身目录），位置无关版。
///
/// 2027-01-02 索引坡长跑定位：旧口径只有写死旧桌面位置的
/// [Scanner._selfPathPrefixes]，且 `%USERPROFILE%` 字面量与真实事件路径
/// 对不上、盘符门槛又把 `%USERPROFILE%` 形态挡在门外，等于从未生效；
/// 项目搬到 E:\Workspace 后 worktree 的 test/reports、service/.waves、
/// service/.websnaps 全在监听内被当用户文档/图片收纳，写一份报告就
/// dirty rescan 一次、rev 涨一次，30 秒节流下仍每约 30 秒重写 10 MB
/// 级索引缓存（实机 12:46 基线 dirty rescan 784 次、cache saved
/// 273 次）。本函数按「产物段名 + mediary 祖先下的产物子树 + 展开后的
/// USERPROFILE 前缀」三路判定，不依赖项目放在哪块盘哪个目录；代价是
/// 用户自建 `mediary/test/reports`、`mediary/service` 里放的照片也会被
/// 排除——范围窄且与自家产物同名同构，接受并在此明说。
bool isSelfArtifactPath(String norm, {String? userProfile}) {
  final lower = norm.replaceAll('\\', '/').toLowerCase();
  final parts = lower.split('/');
  for (final name in parts) {
    if (Scanner._selfSegmentNames.contains(name)) return true;
  }
  // USERPROFILE 前缀模板：真实路径与 %USERPROFILE% 字面形态都认。
  final home = userProfile?.replaceAll('\\', '/').toLowerCase();
  for (final rawTemplate in Scanner._selfPathPrefixes) {
    // 模板原文是 %USERPROFILE% 大写形态，比对与展开都先转小写。
    final template = rawTemplate.toLowerCase();
    if (lower.startsWith(template)) return true;
    if (home != null && home.isNotEmpty) {
      final expanded = template.replaceFirst('%userprofile%', home);
      if (lower.startsWith(expanded)) return true;
    }
  }
  // mediary 祖先下的产物子树：test/reports、test/artifacts，以及紧邻
  // 其下（至多隔一层 worktree 名）的 service 整棵。
  for (var i = 0; i < parts.length; i++) {
    final seg = parts[i];
    if (seg != 'mediary' && !seg.startsWith('mediary-')) continue;
    for (var j = i + 1; j + 1 < parts.length; j++) {
      if (parts[j] == 'test' &&
          (parts[j + 1] == 'reports' || parts[j + 1] == 'artifacts')) {
        return true;
      }
    }
    for (var j = i + 1; j < parts.length && j <= i + 2; j++) {
      if (parts[j] == 'service') return true;
    }
  }
  return false;
}

/// 解码池。`package:image` 是纯 Dart，一个核跑几十万次解码是浪费，
/// 而扫描的主干（列目录、stat）几乎不吃 CPU——正好可以把解码甩到别的核上。
///
/// 每个 isolate 一次处理一小批，避免「每个文件 spawn 一个 isolate」的调度开销；
/// 一批 16 个：太少则 spawn 开销占比升高，太多则一个大图会拖住整批。
///
/// 并发口径（2026-12 改）：以前是「核数 - 2」，16 线程机器上就是 14 个 worker，
/// 实测扫描期这台机器被吃掉 6.76 个核，界面线程排不上队——「明明是后台扫描，
/// 为什么前台跟着卡」就是这么来的。扫描的主干是列目录 + stat（等 I/O，不吃核），
/// 真正吃核的只有解码，所以并发收到「逻辑核的一半、最多 6」：吞吐几乎不掉
/// （瓶颈本来就在 I/O），但剩下的核永远留给界面、缩略图和系统。
class ProbePool {
  static int defaultWorkers() => (Platform.numberOfProcessors ~/ 2).clamp(2, 6);

  ProbePool({int? workers})
      : workers = (workers ?? defaultWorkers()).clamp(1, 32);

  final int workers;

  Future<Map<String, ImageMeta?>> probeAll(Map<String, int> pending) async {
    if (pending.isEmpty) return const {};
    final entries = pending.entries.toList(growable: false);
    final out = <String, ImageMeta?>{};
    var next = 0;
    Future<void> work() async {
      while (true) {
        final start = next;
        if (start >= entries.length) return;
        final end = math.min(start + 16, entries.length);
        next = end;
        final paths = [for (var i = start; i < end; i++) entries[i].key];
        final sizes = [for (var i = start; i < end; i++) entries[i].value];
        final part = await Isolate.run(() => _probeChunk(paths, sizes));
        out.addAll(part);
      }
    }

    await Future.wait([for (var i = 0; i < workers; i++) work()]);
    return out;
  }
}

Map<String, ImageMeta?> _probeChunk(List<String> paths, List<int> sizes) {
  final result = <String, ImageMeta?>{};
  for (var i = 0; i < paths.length; i++) {
    try {
      result[paths[i]] = probeImage(paths[i], size: sizes[i]);
    } catch (_) {
      // 一张坏图不能带走整次扫描：`package:image` 在截断的 JPEG、非标准
      // ICO/BMP 上会抛 RangeError（实测一次把 52 分钟的扫描全部作废）。
      // 解不出来的就记 null，条目仍在索引里，只是没有像素字段。
      result[paths[i]] = null;
    }
  }
  return result;
}

class BackfillJob {
  const BackfillJob(this.path, this.size, this.mtimeMs, this.ext,
      {required this.needExif,
      required this.needAudio,
      required this.needPixel});
  final String path;
  final int size;
  final int mtimeMs;
  final String ext;
  final bool needExif;
  final bool needAudio;
  final bool needPixel;
}

/// 索引条目上限。原先 20 万，实测本机索引已到 203068 条——上限先于
/// 盘扫完就把后面的目录截断了。抬到 100 万：缓存文件与内存随条数线性涨
/// （20 万时缓存约 6 MB），真正的约束是界面侧的视图计算与门禁的内存口径，
/// 不是这个数本身；再往上抬之前先看门禁读数。
const int kMaxEntries = 1000000;

class Scanner {
  Scanner(this.config, this.store, {int? workers})
      : _pool = ProbePool(workers: workers);

  final ProbePool _pool;
  final DirEnumPool _enumPool =
      DirEnumPool((Platform.numberOfProcessors ~/ 2).clamp(2, 6));

  final ServiceConfig config;
  final IndexStore store;
  bool _running = false;

  /// 暂停：只挡「下一层目录」，不打断正在解码的那批——硬中断会让这批
  /// 像素元数据白算一遍。tray 的「暂停索引 / 恢复」改的就是它。
  bool paused = false;

  bool _cancelRequested = false;
  List<String>? _onlyDrives;
  String _kind = 'manual';

  /// 排队中的后续盘：扫 C 时点 D 不再静默丢弃，C 完自动接 D。
  final List<({List<String>? drives, String kind, Completer<void> done})>
      _queue = [];

  /// 脏目录增量与主扫描互斥：两者都写 found/replaceAll，并发会让
  /// 横幅计数在两份口径间跳、且互相覆盖条目。
  bool _dirtyRunning = false;
  int _baseCount = 0;

  /// 这一轮有多少条目是从缓存原样沿用的（没重新解码）。
  int _reused = 0;
  Completer<void>? _done;

  bool get running => _running;

  /// 本进程实际用的解码并发（日志与横幅都读这个）。
  int get poolWorkers => _pool.workers;

  Timer? _saveTimer;

  /// 上次真正写盘时的内容版本：`(rev, total)` 没变就不再写（见 [saveCache]）。
  int _savedRev = -1;
  int _savedTotal = -1;

  /// 上次真正落盘的时刻：两次之间至少隔 30 秒（见 [saveCacheSoon]）。
  DateTime? _lastSaveAt;

  /// 正在落盘的那一次（见 [saveCache] 防重入）：并发调用排队等它完成
  /// 再重新判断内容版本，不许两次同时写同一个 .tmp 互相覆盖。
  Future<void>? _saveFuture;

  /// 单条改写不立刻落盘。
  ///
  /// 20 万条目压缩一次要几百毫秒；批量改 300 个文件就会连着压 300 次，
  /// 期间磁盘和 CPU 全被这个吃掉。这里攒 3 秒合并成一次，最后一次改动
  /// 一定会在 3 秒后落到磁盘上（进程被强杀最多丢最后 3 秒的索引更新，
  /// 而元数据本身早就写进文件了，重启扫描能重新校准）。
  void saveCacheSoon() {
    _saveTimer?.cancel();
    var delay = const Duration(seconds: 3);
    final last = _lastSaveAt;
    if (last != null) {
      // 两次落盘之间至少隔 30 秒：缓存只是「重启免扫」的加速副本，晚 30 秒
      // 没有任何风险；但每 3 秒重写一次 6 MB，就等于给自己造了一条持续的
      // 事件源（用户看到的「cache saved 反复刷」）。期间又改了就顺延。
      const minGap = Duration(seconds: 30);
      final since = DateTime.now().difference(last);
      if (since < minGap) {
        delay = minGap - since + const Duration(milliseconds: 200);
      }
    }
    _saveTimer = Timer(delay, () {
      _saveTimer = null;
      unawaited(saveCache());
    });
  }

  /// 单文件重探：写元数据之后，把这一条按磁盘现状重新读一遍。
  ///
  /// 规则必须和 [_walkRoot] 一致，否则同一个文件会因入口不同得到两种结果。
  ///
  /// [reusePixel] 默认 true：写元数据不会改变像素，尺寸、dHash、平均色、
  /// 明度沿用旧条目即可。重新解码一张几千万像素的原图要一两秒，批量写
  /// 一批照片时这是唯一真正重的成本，而它算出来的值必然和之前一样。
  /// 只有在文件**内容**可能被外部换掉时才需要 false。
  Future<Entry?> reprobe(String path, {bool reusePixel = true}) async {
    final norm = path.replaceAll('\\', '/');
    FileStat stat;
    try {
      stat = await File(norm).stat();
    } on FileSystemException {
      return null;
    }
    if (stat.type != FileSystemEntityType.file) return null;
    final size = stat.size;
    final mtime = stat.modified.millisecondsSinceEpoch;
    final name = norm.split('/').last;
    final ext = _extOf(name);

    // 云占位不读内容（见 _walkRoot）：只回记账条目。
    final cloudOnly = isCloudPlaceholderAttrs(fileAttrsSync(norm));
    ExifInfo? exif;
    if (!cloudOnly && exifExts.contains(ext) && size > exifMinBytes) {
      exif = await readExif(norm);
    }
    AudioMeta? audio;
    if (!cloudOnly &&
        (kAudioExts.contains(ext) || kVideoAudioExts.contains(ext)) &&
        size > 512) {
      audio = await probeAudio(norm, size: size);
    }
    final base = reusePixel ? store.entries[norm] : null;
    final needPixel = !cloudOnly &&
        base == null &&
        kProbeExts.contains(ext) &&
        size > 512 &&
        size <= kProbeMaxBytes;
    ImageMeta? pixel;
    if (needPixel) {
      final metas = await _pool.probeAll({norm: size});
      pixel = metas[norm];
    }

    return Entry(
      path: norm,
      name: name,
      dir: norm.contains('/') ? norm.substring(0, norm.lastIndexOf('/')) : '',
      size: size,
      modifiedMs: mtime,
      shotMs: exif?.shotMs,
      camera: exif?.camera,
      width: pixel?.width ?? base?.width,
      height: pixel?.height ?? base?.height,
      dhash: pixel?.dHashHex ?? base?.dhash,
      dhash2: pixel?.centerHashHex ?? base?.dhash2,
      rgb: pixel?.rgb24 ?? base?.rgb,
      luma: pixel?.luma100 ?? base?.luma,
      audio: audio,
      audioProbed: kVideoAudioExts.contains(ext),
    );
  }

  /// 请求扫描；正在扫则排队。返回是否排队（界面据此说清状态）。
  bool requestScan({List<String>? drives, String kind = 'manual'}) {
    if (_running) {
      final dup = _queue.any(
          (j) => j.drives?.join(',') == drives?.join(',') && j.kind == kind);
      if (!dup) {
        _queue.add((drives: drives, kind: kind, done: Completer<void>()));
        _syncQueued();
      }
      return true;
    }
    _running = true;
    _cancelRequested = false;
    _onlyDrives = drives;
    _kind = kind;
    _done = Completer<void>();
    unawaited(_run());
    return false;
  }

  Future<void> start({List<String>? drives, String kind = 'manual'}) {
    if (_running) {
      final c = Completer<void>();
      _queue.add((drives: drives, kind: kind, done: c));
      _syncQueued();
      return c.future;
    }
    requestScan(drives: drives, kind: kind);
    return _done!.future;
  }

  void _syncQueued() {
    store.state.queuedDrives
      ..clear()
      ..addAll([
        for (final j in _queue)
          ...(j.drives ?? const ['全部']).map((d) => d.toUpperCase()),
      ]);
  }

  /// 用户点「取消」：**不立刻抛异常**，让正在走的那一层把结果落盘后安静收尾。
  /// 丢掉已经扫完的目录等于让下一次重扫重付一遍代价。
  void cancel() {
    if (!_running) return;
    _cancelRequested = true;
    store.state.cancelled = true;
    // 取消连排队的一起取消，否则用户以为停了、下一盘又自己开扫。
    for (final j in _queue) {
      if (!j.done.isCompleted) j.done.complete();
    }
    _queue.clear();
    _syncQueued();
    _backfillQueue.clear();
    _backfillQueued.clear();
    store.state.backfillPending = 0;
    log('scan cancel requested');
  }

  void pause() {
    if (paused) return;
    paused = true;
    store.state.paused = true;
    log('scan paused');
  }

  void resume() {
    if (!paused) return;
    paused = false;
    store.state.paused = false;
    log('scan resumed');
  }

  Future<void> _run() async {
    while (true) {
      await _runJob();
      if (_cancelRequested || _queue.isEmpty) break;
      final next = _queue.removeAt(0);
      _syncQueued();
      _onlyDrives = next.drives;
      _kind = next.kind;
      _done = next.done;
      _cancelRequested = false;
    }
    _running = false;
    _onlyDrives = null;
  }

  Future<void> _runJob() async {
    final started = DateTime.now();
    final roots = _rootsFor(_onlyDrives);
    // 等脏目录增量收尾再开扫，见 _dirtyRunning。
    if (_dirtyRunning) {
      store.state
        ..scanning = true
        ..phase = 'queued';
      while (_dirtyRunning && !_cancelRequested) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
    store.state
      ..scanning = true
      ..phase = 'scanning'
      ..runId += 1
      ..found = 0
      ..files = 0
      ..error = ''
      ..dirs = 0
      ..skippedDirs = 0
      ..enumMs = 0
      ..bookMs = 0
      ..backfillMs = 0
      ..backfillTotal = 0
      ..backfillDone = 0
      ..backfillPending = 0
      ..cloudPlaceholders = 0
      ..current = ''
      ..drive = ''
      ..kind = _kind
      ..cancelled = false
      ..paused = paused
      ..startedAt = started
      ..doneDrives.clear();
    log(
        'scan start · roots=${roots.join(', ')} · kind=$_kind · workers=${_pool.workers}');

    // 只重扫指定盘时，其它盘的条目必须原样留下——否则「索引 C 盘」会把
    // D 盘的内容一起抹掉，用户看到的就是「点了一下，别的盘空了」。
    final found = <String, Entry>{};
    final rootPrefixes = roots.toList();
    for (final e in store.entries.values) {
      var inside = false;
      for (final r in rootPrefixes) {
        if (e.path.startsWith(r)) {
          inside = true;
          break;
        }
      }
      if (!inside) found[e.path] = e;
    }
    _reused = 0;
    _baseCount = found.length;
    store.state.files = _baseCount;
    final snapshot = Map<String, Entry>.from(store.entries);
    final startedRoots = <String>{};
    // 取消（或被暂停拖到超时）时还没轮到扫的盘：把它们原来的条目补回去。
    // 少了这一步，「扫全部盘」被中途取消就等于把后面那些盘的条目全抹掉
    // ——实测 S4 取消一次扫描，E 盘 8 万条从索引里凭空消失，界面显示空盘。
    void backfillUnstarted() {
      for (final root in roots) {
        if (startedRoots.contains(root)) continue;
        for (final e in snapshot.values) {
          if (e.path.startsWith(root)) found[e.path] = e;
        }
      }
    }

    try {
      for (final root in roots) {
        if (_cancelRequested) break;
        startedRoots.add(root);
        store.state.drive = driveKeyOf(root);
        await _walkRoot(root, found);
        // 取消是半程，不能标成扫完——否则界面以为这盘已索引完。
        if (!_cancelRequested) {
          store.driveScanAt[driveKeyOf(root)] = DateTime.now();
        }
        store.state.doneDrives.add(driveKeyOf(root));
        store.replaceAll(found);
        saveCacheSoon();
      }
      // 取消（或被暂停拖到超时）时还没轮到扫的盘：把它们原来的条目补回去。
      // 少了这一步，「扫全部盘」被中途取消就等于把后面那些盘的条目全抹掉
      // ——实测 S4 取消一次扫描，E 盘 8 万条从索引里凭空消失，界面显示空盘。
      backfillUnstarted();
      store.state.phase = 'finalizing';
      store.state.reportFound(_baseCount, found.length);
      store.replaceAll(found);
      await saveCache();
      store.state.phase =
          _cancelRequested ? 'cancelled' : (roots.isEmpty ? 'failed' : 'done');
      // 文件名层已落账可用；内容补算后台跑，不挡扫描终态与横幅收尾。
      if (!_cancelRequested) _startBackfill();
      if (roots.isEmpty) store.state.error = '目标盘不在线';
      final ms = DateTime.now().difference(started).inMilliseconds;
      // 分段打点（2027-01-01 索引坡）：总时长拆 enum（枚举目录）/ book（落账解码）
      // 两段随 scan done 一起落日志，定位首次索引等待到底等在哪一段；
      // 两段之外的差额是 finalizing 落盘与调度让出，cache saved 行另有耗时。
      log(
          'scan done · ${found.length} files · reused $_reused · ${(ms / 1000).toStringAsFixed(1)}s'
          ' · enum ${(store.state.enumMs / 1000).toStringAsFixed(1)}s'
          ' · book ${(store.state.bookMs / 1000).toStringAsFixed(1)}s'
          '${_cancelRequested ? ' · cancelled' : ''}');
    } catch (e) {
      // 已经走完的目录是有价值的结果，不能因为最后一步抛异常就全丢：
      // 落一次盘，至少让这一轮的解码成果留在索引里。
      log('scan failed · $e');
      store.state
        ..phase = 'failed'
        ..error = '$e';
      backfillUnstarted();
      if (found.isNotEmpty) {
        store.replaceAll(found);
        await saveCache();
        log('partial saved · ${found.length} files');
      }
    } finally {
      if (!store.state.terminal) {
        store.state.phase = _cancelRequested ? 'cancelled' : 'done';
      }
      store.state
        ..scanning = _queue.isNotEmpty
        ..current = ''
        ..finishedAt = DateTime.now();
      if (_queue.isEmpty) store.state.drive = '';
      _done?.complete();
    }
  }

  /// 盘符 → 扫描根。用户给的是 `C` 这样的字母；配置里是 `C:/`。
  List<String> _rootsFor(List<String>? drives) {
    if (drives == null || drives.isEmpty) return config.roots;
    final want = drives.map((d) => d.toUpperCase()).toSet();
    final out = <String>[];
    for (final r in config.roots) {
      if (want.contains(driveKeyOf(r))) out.add(r);
    }
    // 配置里没有的盘（用户后来插上的移动盘）按 `X:/` 现算，不用重启服务。
    for (final d in want) {
      if (d == '/') continue;
      if (out.any((r) => driveKeyOf(r) == d)) continue;
      final p = '$d:/';
      if (ServiceConfig.safeIsDir(p)) out.add(p);
    }
    return out;
  }

  /// 文件名层扫描：只记账（路径/大小/mtime），内容元数据进补算队列。
  ///
  /// 旧主干逐文件串行 await stat+EXIF+音频，图片探针攒批阻塞遍历——
  /// 2 万文件合成树实测 67.7s。现在：目录枚举走 isolate 池并行
  /// （Windows FindFirstFileExW 批量带回大小/时间，非 Windows 同步
  /// list+stat 在 worker 里），记账在主 isolate，EXIF/音频/像素全部
  /// 排进 [_backfill] 后台补算，扫描终态不再等内容层。
  Future<void> _walkRoot(String root, Map<String, Entry> found,
      {bool report = true}) async {
    final queue = <String>[root];
    var active = 0;
    final done = Completer<void>();
    // 分段计时口径（2027-01-01 索引坡修正）：多 worker 并发时共用单个
    // Stopwatch 的 start/stop 记的是并集墙钟而非累计（合成探针实测
    // 3×300ms 并行只记约 304ms），与 index_store「本轮累计」注释对不上，
    // 会把并行枚举的真实开销低估数倍。改为每目录本地 Stopwatch 计时、
    // 完成后累加到下面两个总量：口径是 worker-毫秒累计，可超过扫描
    // 墙钟；解读时 enum/book 与总时长比的是开销占比，不是墙钟拆分。
    var enumTotalMs = 0;
    var bookTotalMs = 0;

    void maybeDone() {
      if (queue.isEmpty && active == 0 && !done.isCompleted) {
        done.complete();
      }
    }

    Future<void> worker() async {
      while (true) {
        if (_cancelRequested || found.length >= kMaxEntries) {
          queue.clear();
          maybeDone();
          return;
        }
        while (paused && !_cancelRequested) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
        if (queue.isEmpty) {
          if (active == 0) {
            maybeDone();
            return;
          }
          await Future<void>.delayed(const Duration(milliseconds: 2));
          continue;
        }
        final dirPath = queue.removeLast();
        active++;
        try {
          if (report) store.state.current = dirPath;
          final enumWatch = Stopwatch()..start();
          var children = await _enumPool.enumDir(dirPath);
          if (children == null) {
            // 枚举池/FFI 失败降级：旧异步列目录+逐文件 stat，扫描不挂。
            children = await _enumFallback(dirPath);
          }
          enumWatch.stop();
          enumTotalMs += enumWatch.elapsedMilliseconds;
          if (children == null) {
            store.state.skippedDirs++;
            continue;
          }
          store.state.dirs++;
          final normDir = dirPath.replaceAll('\\', '/');
          if (children.length > 50000 &&
              normDir.split('/').where((s) => s.isNotEmpty).length > 1) {
            if (config.autoExcludes.add(normDir.toLowerCase())) {
              config.saveAutoExcludes();
            }
            store.state.skippedDirs++;
            continue;
          }
          final bookWatch = Stopwatch()..start();
          final base = normDir.endsWith('/')
              ? normDir.substring(0, normDir.length - 1)
              : normDir;
          for (final child in children) {
            final name = child.name;
            if (name.startsWith('.')) continue;
            final path = '$base/$name';
            if (child.isDir) {
              if (_skipDir(name, path)) {
                store.state.skippedDirs++;
                continue;
              }
              queue.add(path);
              continue;
            }
            final lowerName = name.toLowerCase();
            if (skipFileNames.contains(lowerName)) continue;
            if (lowerName.startsWith(r'~$') ||
                lowerName.endsWith('.tmp') ||
                lowerName.endsWith('.crdownload')) continue;
            final ext = _extOf(name);
            if (!_keepExt(ext)) continue;
            final size = child.size;
            final mtime = child.mtimeMs;
            if (size <= 0) continue;
            // 增量复用：path+size+mtime 没动就沿用旧条目（含已补算的
            // 内容元数据），不进补算队列。
            final prev = store.entries[path];
            final needAudioReprobe = kVideoAudioExts.contains(ext) &&
                prev != null &&
                !prev.audioProbed &&
                (prev.audio == null ||
                    (prev.audio!.sampleRate == null &&
                        !prev.audio!.hasTrack));
            if (prev != null &&
                prev.size == size &&
                prev.modifiedMs == mtime &&
                !needAudioReprobe) {
              found[path] = prev;
              _reused++;
              if (report) store.state.reportFound(_baseCount, found.length);
              continue;
            }
            // 只记账：内容字段先空，补算队列随后填。消费方对空字段
            // 本就有占位（宽高比默认、排序回退 mtime、dHash 缺席不聚类），
            // 补到后 rev++ 渐进修正。
            found[path] = Entry(
              path: path,
              name: name,
              dir: base,
              size: size,
              modifiedMs: mtime,
              shotMs: prev?.shotMs,
              camera: prev?.camera,
              width: prev?.width,
              height: prev?.height,
              dhash: prev?.dhash,
              dhash2: prev?.dhash2,
              rgb: prev?.rgb,
              luma: prev?.luma,
              audio: prev?.audio,
              audioProbed: prev?.audioProbed ?? false,
            );
            if (report) store.state.reportFound(_baseCount, found.length);
            // 云占位只记账：EXIF 读头/音频标签/像素整读都会触发云端
            // 下载，G 盘几分钟走不完就是逐个拉文件。用户真打开时
            // 呈现器直读自然拉取，索引不替他预下载整个云盘。
            if (child.isCloudPlaceholder) {
              store.state.cloudPlaceholders++;
            } else {
              _enqueueBackfill(path, size, mtime, ext,
                  needAudioReprobe: needAudioReprobe);
            }
          }
          bookWatch.stop();
          bookTotalMs += bookWatch.elapsedMilliseconds;
        } finally {
          active--;
          maybeDone();
        }
      }
    }

    final workers = (Platform.numberOfProcessors ~/ 2).clamp(2, 6);
    await Future.wait([for (var i = 0; i < workers; i++) worker()]);
    store.state.enumMs += enumTotalMs;
    store.state.bookMs += bookTotalMs;
  }

  /// 枚举降级路径：旧 Directory.list + 逐文件 stat。
  Future<List<DirEntry>?> _enumFallback(String dirPath) async {
    try {
      final out = <DirEntry>[];
      await for (final e in Directory(dirPath).list(followLinks: false)) {
        final name = e.path.replaceAll('\\', '/').split('/').last;
        if (e is Directory) {
          out.add(DirEntry(name, true, 0, 0));
        } else if (e is File) {
          try {
            final st = await e.stat();
            out.add(DirEntry(
                name, false, st.size, st.modified.millisecondsSinceEpoch));
          } on FileSystemException {
            continue;
          }
        }
      }
      return out;
    } on FileSystemException {
      return null;
    }
  }

  /* ---------------- 内容补算队列 ---------------- */

  final List<BackfillJob> _backfillQueue = [];
  final Set<String> _backfillQueued = {};
  bool _backfillRunning = false;

  void _enqueueBackfill(String path, int size, int mtime, String ext,
      {bool needAudioReprobe = false}) {
    final needExif = exifExts.contains(ext) && size > exifMinBytes;
    final needAudio = (kAudioExts.contains(ext) ||
            kVideoAudioExts.contains(ext)) &&
        size > 512;
    final needPixel =
        kProbeExts.contains(ext) && size > 512 && size <= kProbeMaxBytes;
    if (!needExif && !needAudio && !needPixel) return;
    if (!_backfillQueued.add(path)) return;
    _backfillQueue.add(BackfillJob(path, size, mtime, ext,
        needExif: needExif, needAudio: needAudio, needPixel: needPixel));
    store.state.backfillTotal++;
    store.state.backfillPending = _backfillQueue.length;
  }

  /// 可见区优先接口：界面报当前可见路径，队列里这些条目提到最前。
  /// 与缩略图同一口径——用户正看的先补，上下邻域随后。
  void prioritizeBackfill(List<String> paths) {
    if (_backfillQueue.isEmpty || paths.isEmpty) return;
    final want = paths.map((p) => p.replaceAll('\\', '/')).toSet();
    final front = <BackfillJob>[];
    _backfillQueue.removeWhere((j) {
      if (want.contains(j.path)) {
        front.add(j);
        return true;
      }
      return false;
    });
    _backfillQueue.insertAll(0, front);
  }

  /// 补算 runner：扫描落账（replaceAll）后启动，逐批探 EXIF/音频/像素
  /// 并写回 store（校验 size+mtime 未变才写，防覆盖更新的条目）。
  /// 暂停时停、取消时清队列；进度在 ScanState 可查。
  void _startBackfill() {
    if (_backfillRunning || _backfillQueue.isEmpty) return;
    _backfillRunning = true;
    unawaited(() async {
      final watch = Stopwatch()..start();
      try {
        // 最近修改优先：新文件更可能是用户正要看的。
        _backfillQueue.sort((a, b) => b.mtimeMs.compareTo(a.mtimeMs));
        while (_backfillQueue.isNotEmpty) {
          if (_cancelRequested) {
            _backfillQueue.clear();
            _backfillQueued.clear();
            break;
          }
          while (paused && !_cancelRequested) {
            await Future<void>.delayed(const Duration(milliseconds: 200));
          }
          // 一批 64：EXIF/音频在 isolate 里并行探，像素走既有探针池。
          final batch = _backfillQueue.take(64).toList();
          _backfillQueue.removeRange(0, batch.length);
          for (final j in batch) {
            _backfillQueued.remove(j.path);
          }
          final metaJobs = [
            for (final j in batch)
              if (j.needExif || j.needAudio) j,
          ];
          final metas = metaJobs.isEmpty
              ? const <String, (ExifInfo?, AudioMeta?)>{}
              : await _probeMetaBatch(metaJobs);
          final pixelJobs = {
            for (final j in batch)
              if (j.needPixel) j.path: j.size,
          };
          final pixels = pixelJobs.isEmpty
              ? const <String, ImageMeta?>{}
              : await _pool.probeAll(pixelJobs);
          var changed = false;
          for (final j in batch) {
            final cur = store.entries[j.path];
            if (cur == null ||
                cur.size != j.size ||
                cur.modifiedMs != j.mtimeMs) {
              continue;
            }
            final meta = metas[j.path];
            var next = Entry(
              path: cur.path,
              name: cur.name,
              dir: cur.dir,
              size: cur.size,
              modifiedMs: cur.modifiedMs,
              shotMs: meta?.$1?.shotMs ?? cur.shotMs,
              camera: meta?.$1?.camera ?? cur.camera,
              width: cur.width,
              height: cur.height,
              dhash: cur.dhash,
              dhash2: cur.dhash2,
              rgb: cur.rgb,
              luma: cur.luma,
              audio: meta?.$2 ?? cur.audio,
              audioProbed:
                  kVideoAudioExts.contains(j.ext) || cur.audioProbed,
            );
            if (j.needPixel) next = next.withPixel(pixels[j.path]);
            store.putBackfill(next);
            changed = true;
            store.state.backfillDone++;
          }
          store.state.backfillPending = _backfillQueue.length;
          if (changed) {
            store.rev++;
            saveCacheSoon();
          }
          await Future<void>.delayed(Duration.zero);
        }
      } catch (e) {
        log('backfill failed · $e');
      } finally {
        watch.stop();
        store.state.backfillMs += watch.elapsedMilliseconds;
        store.state.backfillPending = _backfillQueue.length;
        _backfillRunning = false;
        log('backfill done · ${store.state.backfillDone}/'
            '${store.state.backfillTotal} · '
            '${(watch.elapsedMilliseconds / 1000).toStringAsFixed(1)}s');
        if (_backfillQueue.isNotEmpty && !_cancelRequested) {
          _startBackfill();
        }
      }
    }());
  }

  /// EXIF+音频批量探：分片进 isolate 并行（旧版主干串行 await 是
  /// 扫描慢的主因之一）。readExif/probeAudio 本身是文件读+解析，
  /// 同步段不小，必须离开主 isolate。
  Future<Map<String, (ExifInfo?, AudioMeta?)>> _probeMetaBatch(
      List<BackfillJob> jobs) async {
    final workers = (Platform.numberOfProcessors ~/ 2).clamp(2, 6);
    final out = <String, (ExifInfo?, AudioMeta?)>{};
    var next = 0;
    Future<void> work() async {
      while (true) {
        final start = next;
        if (start >= jobs.length) return;
        final end = math.min(start + 16, jobs.length);
        next = end;
        final slice = jobs.sublist(start, end);
        final part = await Isolate.run(() async {
          final r = <String, (ExifInfo?, AudioMeta?)>{};
          for (final j in slice) {
            ExifInfo? exif;
            AudioMeta? audio;
            try {
              if (j.needExif) exif = await readExif(j.path);
            } catch (_) {}
            try {
              if (j.needAudio) audio = await probeAudio(j.path, size: j.size);
            } catch (_) {}
            r[j.path] = (exif, audio);
          }
          return r;
        });
        out.addAll(part);
      }
    }

    await Future.wait([for (var i = 0; i < workers; i++) work()]);
    return out;
  }

  /// 文件系统变更后的「脏目录增量」：只重列发生变化的目录本身，不动全盘。
  ///
  /// 为什么不做「一有变化就重扫这个盘」：一次按盘重扫是 76–214 秒的活，
  /// 用户只是往桌面拖了一张图，付这个代价完全不成比例。变更事件已经把
  /// 「哪个目录变了」告诉我们了，这里只补那一层。
  ///
  /// 盘离线时直接跳过：条目原样留着，等盘回来再对账。
  Future<int> rescanDirs(Iterable<String> dirs) async {
    if (_running || _dirtyRunning) return 0; // 主扫描会看到新文件
    _dirtyRunning = true;
    try {
      return await _rescanDirsInner(dirs);
    } finally {
      _dirtyRunning = false;
    }
  }

  Future<int> _rescanDirsInner(Iterable<String> dirs) async {
    kDirtyStats['entered'] = (kDirtyStats['entered'] as int) + 1;
    var changed = 0;
    final seen = <String>{};
    final newDirs = <String>[];
    // 进这一趟时就取一份「父目录 → 条目」的快照：下面的 `put/remove` 会不停
    // 抬 rev，若每问一次都让 getter 重建，二十万条 × 子项数又是一场灾难。
    final parentIdx = store.byParent;
    for (final raw in dirs) {
      final norm = raw.replaceAll('\\', '/');
      if (!seen.add(norm)) continue;
      final dirKey = norm.length > 1 && norm.endsWith('/')
          ? norm.substring(0, norm.length - 1)
          : norm;
      final key = driveKeyOf(norm);
      if (!driveOnline(key)) continue;
      if (_skipPath(dirKey)) continue;
      if (paused) return changed;
      // 批量枚举带回大小/时间，不再逐文件 stat；失败降级旧路径。
      var children = await _enumPool.enumDir(norm);
      children ??= await _enumFallback(norm);
      if (children == null) continue;
      kDirtyStats['listed'] = (kDirtyStats['listed'] as int) + 1;
      final live = <String>{};
      for (final child in children) {
        final name = child.name;
        final path = '$dirKey/$name';
        if (name.startsWith('.')) continue;
        if (child.isDir) {
          if (_skipDir(name, path)) continue;
          // 新目录整棵补进来；老目录不重复走（它的子目录有自己的事件）。
          if (!parentIdx.containsKey(path)) newDirs.add(path);
          continue;
        }
        final lowerName = name.toLowerCase();
        if (skipFileNames.contains(lowerName)) continue;
        if (lowerName.startsWith(r'~$') ||
            lowerName.endsWith('.tmp') ||
            lowerName.endsWith('.crdownload')) {
          continue;
        }
        final ext = _extOf(name);
        if (!_keepExt(ext)) continue;
        final size = child.size;
        final mtime = child.mtimeMs;
        if (size <= 0) continue;
        live.add(path);
        final prev = store.entries[path];
        if (prev != null && prev.size == size && prev.modifiedMs == mtime)
          continue;
        final next = await reprobe(path, reusePixel: prev != null);
        if (next != null) {
          store.put(next);
          changed++;
        }
      }
      // 本层已经消失的文件：从索引里摘掉。只处理「直接在这一层」的条目，
      // 更深层的删除由它们自己那一层的目录事件负责。
      final kids = parentIdx[dirKey];
      if (kids != null) {
        for (final path in kids) {
          if (live.contains(path)) continue;
          store.remove(path);
          changed++;
        }
      }
    }
    if (newDirs.isNotEmpty) {
      // 一份工作副本走完所有新目录：每个新目录各复制一遍二十万条同样是白烧 CPU。
      final found = Map<String, Entry>.from(store.entries);
      for (final d in newDirs) {
        await _walkRoot(d, found, report: false);
        changed++;
      }
      store.replaceAll(found);
      _startBackfill();
    }
    if (changed > 0) {
      log('dirty rescan · dirs=${seen.length} · changed=$changed');
      store.rev++;
      saveCacheSoon();
    }
    return changed;
  }

  /// 清掉「排除目录」里的历史条目。
  ///
  /// 增量重算早期没挡事件点名进来的 `node_modules` / `%TEMP%`，于是一次构建
  /// 就把一千多条垃圾塞进了索引（实测 203068 → 204253）。全量扫描本来从不会
  /// 收这些路径，索引里也不该留。启动后异步跑一次，不挡「只读落盘索引」。
  Future<int> pruneExcluded() async {
    final gone = <String>[];
    var seen = 0;
    for (final path in store.entries.keys) {
      // 自家产物历史条目一并清（2027-01-02）：test/reports 报告、
      // .waves/.websnaps 缓存此前被当用户文件收纳过，启动清一次，
      // 之后由 isSelfArtifactPath 在入口挡住，不再回来。
      if (isSelfArtifactPath(path,
          userProfile: Platform.environment['USERPROFILE'])) {
        gone.add(path);
        if (++seen % 20000 == 0) await Future<void>.delayed(Duration.zero);
        continue;
      }
      final segs = path.split('/');
      // 最后一段是文件名，只看中间那些目录名。
      for (var i = 1; i < segs.length - 1; i++) {
        final name = segs[i].toLowerCase();
        if (name.isEmpty) continue;
        if (skipDirNames.contains(name) ||
            config.extraExcludes.contains(name)) {
          gone.add(path);
          break;
        }
      }
      if (++seen % 20000 == 0) await Future<void>.delayed(Duration.zero);
    }
    if (gone.isEmpty) return 0;
    for (final p in gone) {
      store.remove(p);
    }
    log('startup · 清掉排除目录里的历史条目 ${gone.length} 条');
    saveCacheSoon();
    return gone.length;
  }

  /// 我们自己的产物目录：索引缓存、封面缓存、构建输出、回归报告。
  ///
  /// 这些都在监听范围内（盘＝scope，C:/ 是根），而它们**每写一次就产生事件**：
  /// 落缓存 → `.cache` 变脏 → 重算 → 再落缓存，用户看到的就是
  /// 「dirty rescan / cache saved」来回刷。自身产物不该被自己当成用户文件。
  // 2027-01-02 补 .waves（波形缓存）与 .websnaps（网页快照）：两者与
  // .thumbs 同为服务自产缓存，此前不在名单内，写入即触发脏目录重算。
  static const Set<String> _selfSegmentNames = {
    '.cache',
    '.covers',
    '.thumbs',
    '.waves',
    '.websnaps',
  };

  /// 本进程服务目录与仓库根（与 [cachePath] 同一推导口径）：无论装到
  /// 哪里、目录叫什么，自身 service 整棵与仓库 test 产物都不收纳。
  static final String _ownServiceDir =
      File(Platform.script.toFilePath()).parent.parent.path
          .replaceAll('\\', '/')
          .toLowerCase();
  static final String _ownRepoRoot = File(Platform.script.toFilePath())
      .parent
      .parent
      .parent
      .path
      .replaceAll('\\', '/')
      .toLowerCase();

  static const List<String> _selfPathPrefixes = [
    '%USERPROFILE%/appdata/local/mediary/',
    '%USERPROFILE%/appdata/roaming/mediary/',
    '%USERPROFILE%/desktop/mediary/build/',
    '%USERPROFILE%/desktop/mediary/app/build/',
    '%USERPROFILE%/desktop/mediary/service/build/',
    '%USERPROFILE%/desktop/mediary/test/reports/',
    '%USERPROFILE%/desktop/mediary/test/artifacts/',
  ];

  /// 这个「已经被事件点名」的目录是不是整条都在排除范围里。
  ///
  /// [_skipDir] 只在「列父目录、遇到子项」时生效，事件直接送进来的
  /// `%TEMP%/xxx`、`node_modules/xxx`、`build/xxx` 根本不会经过那道关，
  /// 于是它们每次写入都会被当成脏目录重新列一遍。实测桌面上的
  /// `node_modules` 与 Tencent 的临时日志目录在 90 秒里制造了 9000 多条
  /// 变更、并把两个盘的事件量顶到一万五——服务吃满一个核，界面的请求排队。
  bool _skipPath(String norm) {
    final lower = norm.toLowerCase();
    for (final p in config.autoExcludes) {
      if (lower == p || lower.startsWith('$p/')) return true;
    }
    // 自家产物位置无关判定（见 isSelfArtifactPath）：旧的盘符门槛 +
    // %USERPROFILE% 字面量前缀从未命中真实事件路径，2027-01-02 改此。
    if (isSelfArtifactPath(norm,
        userProfile: Platform.environment['USERPROFILE'])) {
      return true;
    }
    if (lower == _ownServiceDir || lower.startsWith('$_ownServiceDir/')) {
      return true;
    }
    if (lower.startsWith('$_ownRepoRoot/test/reports/') ||
        lower == '$_ownRepoRoot/test/reports' ||
        lower.startsWith('$_ownRepoRoot/test/artifacts/') ||
        lower == '$_ownRepoRoot/test/artifacts') {
      return true;
    }
    final parts = norm.split('/');
    // parts[0] 是盘符（C:），从 1 开始看目录名。
    for (var i = 1; i < parts.length; i++) {
      final name = parts[i].toLowerCase();
      if (name.isEmpty) continue;
      if (_selfSegmentNames.contains(name)) return true;
      if (skipDirNames.contains(name)) return true;
      if (config.extraExcludes.contains(name)) return true;
    }
    return false;
  }

  bool _skipDir(String name, String path) {
    final lower = name.toLowerCase();
    if (skipDirNames.contains(lower)) return true;
    // 全量扫描与脏目录同一口径挡自家产物（2027-01-02）：只挡事件入口
    // 不挡枚举入口，下一次全量扫描又会把报告/缓存收回来。
    if (isSelfArtifactPath(path,
        userProfile: Platform.environment['USERPROFILE'])) {
      return true;
    }
    if (config.extraExcludes.contains(lower)) return true;
    if (config.autoExcludes
        .contains(path.replaceAll('\\', '/').toLowerCase())) {
      return true;
    }
    // OneDrive / Dropbox 之类的云占位目录照常扫描，但跳过回收站式的隐藏目录
    if (lower == r'$recycle.bin') return true;
    return false;
  }

  bool _keepExt(String ext) {
    if (ext.isEmpty) return false;
    // v3.6：归档 / 字体 / 程序文件不再收纳；下列集合保留以备将来重新开放。
    if (archiveExts.contains(ext) || binaryExts.contains(ext)) return false;
    return mediaExts.contains(ext);
  }

  static String _extOf(String name) {
    final dot = name.lastIndexOf('.');
    if (dot < 0 || dot == name.length - 1) return '';
    return name.substring(dot + 1).toLowerCase();
  }

  static String get cachePath {
    final dir = File(Platform.script.toFilePath()).parent.parent.path;
    return '$dir${Platform.pathSeparator}.cache${Platform.pathSeparator}index.json.gz';
  }

  Future<void> saveCache() {
    // 防重入（2027-01-02 索引坡长跑观察）：定时落盘、扫描收尾与关机
    // 路径都可能同时调进来，两次并发会写同一个 .tmp 互相覆盖。已在
    // 落盘时排队等它完成再重走一遍：内容版本没变就早退，期间又有
    // 新改动就补写一次；关机路径 await 本方法，语义不变、不被吞。
    final inFlight = _saveFuture;
    if (inFlight != null) return inFlight.then((_) => saveCache());
    final future = _saveCacheOnce();
    _saveFuture = future;
    return future.whenComplete(() {
      if (identical(_saveFuture, future)) _saveFuture = null;
    });
  }

  Future<void> _saveCacheOnce() async {
    // 分段打点（2027-01-01 索引坡）：落盘耗时随 cache saved 行一起报，
    // finalizing 阶段等多久不再靠猜；内容未变早退不打点、不改变原行为。
    final saveWatch = Stopwatch()..start();
    try {
      // 内容没变就不写。「重算 → 落缓存 → 缓存文件自己触发事件 → 重算」这条
      // 回路里，最省事的一刀是别写：写一次就是一次事件源。
      if (_savedRev == store.rev && _savedTotal == store.total) return;
      // 快照（2027-01-02 索引坡长跑观察）：编码按批 await 让出调度，
      // 期间脏目录增量会增删 store.entries，直接迭代原 Map 会抛
      // Concurrent modification（实机日志 13 次 cache save failed）。
      // 先同步拷一份条目列表并捕获当时的 (rev, total)，之后只编码
      // 快照；落盘期间的新改动 rev 不同，下一次落盘自然补写，
      // 不会被误记为已保存。
      final snapshotRev = store.rev;
      final snapshotTotal = store.total;
      final snapshotEntries = store.entries.values.toList(growable: false);
      final file = File(cachePath);
      await file.parent.create(recursive: true);
      // 20 万条目一次性 jsonEncode + gzip 会把事件循环占死一两秒。
      // 编码按批让出调度，压缩放到独立 isolate，落盘期间接口照常响应。
      final sb = StringBuffer();
      sb.write('{"tag":${jsonEncode(kTag)},"version":$kIndexVersion,'
          '"generatedAt":${jsonEncode((store.generatedAt ?? DateTime.now()).toIso8601String())},'
          '"roots":${jsonEncode(config.roots)},"stats":{"total":$snapshotTotal},"files":[');
      var i = 0;
      for (final e in snapshotEntries) {
        if (i > 0) sb.write(',');
        sb.write(jsonEncode(e.toJson()));
        if (++i % 5000 == 0) await Future<void>.delayed(Duration.zero);
      }
      sb.write(']}');
      final text = sb.toString();
      final gz = await Isolate.run(() => gzip.encode(utf8.encode(text)));
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsBytes(gz, flush: true);
      await tmp.rename(file.path);
      _savedRev = snapshotRev;
      _savedTotal = snapshotTotal;
      _lastSaveAt = DateTime.now();
      log('cache saved · ${(gz.length / 1024 / 1024).toStringAsFixed(1)} MB'
          ' · ${(saveWatch.elapsedMilliseconds / 1000).toStringAsFixed(1)}s');
    } catch (e) {
      log('cache save failed · $e');
    }
  }

  static Future<bool> loadCache(IndexStore store) async {
    // 分段打点（2027-01-01 索引坡）：冷启动读缓存耗时随 cache loaded 行一起报，
    // 与注释里 ~580ms 的旧实测对照，端口绑定前的等待有据可查。
    final loadWatch = Stopwatch()..start();
    try {
      final file = File(cachePath);
      if (!file.existsSync()) return false;
      final bytes = await file.readAsBytes();
      // 冷启动：24 万条 gzip+JSON 同步解码实测 ~580ms 占死主 isolate，
      // 服务端口迟迟不绑、应用探活重试。搬进 isolate，主线程只收结果。
      final map = await Isolate.run(
          () => jsonDecode(utf8.decode(gzip.decode(bytes)))
              as Map<String, dynamic>);
      if (map['tag'] != kTag) return false;
      store.loadFrom(map);
      log('cache loaded · ${store.total} files · ${map['generatedAt']}'
          ' · ${(loadWatch.elapsedMilliseconds / 1000).toStringAsFixed(1)}s');
      return store.total > 0;
    } catch (e) {
      log('cache load failed · $e');
      return false;
    }
  }
}
