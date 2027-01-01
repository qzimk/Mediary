/// Flutter-free media kinds, so classification rules can be unit-tested
/// with plain dart run (no browser, no CanvasKit).
library;

enum MediaKind {
  image('图片', 'photo', true),
  svg('矢量图', 'code', true),
  video('视频', 'video', true),
  audio('音频', 'audio', true),
  pdf('PDF', 'document', true),
  /// 历史档位，v4.7 起不再产生：`.md / .markdown` 与其它字符流文件
  /// 一起归入 [text]。保留枚举值只为兼容旧设置里的 `viewKinds`。
  markdown('Markdown', 'document', true),
  text('文本', 'document', true),
  json('JSON', 'code', true),
  csv('CSV', 'document', true),
  code('代码', 'code', true),
  html('网页', 'code', true),
  office('文档', 'document', false),
  archive('压缩包', 'other', false),
  model('3D 模型', 'other', false),
  design('设计稿', 'other', false),
  project('工程文件', 'other', false),
  font('字体', 'other', false),
  binary('二进制', 'other', false),
  other('文件', 'other', false);

  const MediaKind(this.label, this.category, this.previewable);
  final String label;
  final String category;
  final bool previewable;
}

/// 有内置网格解析器的 3D 扩展名（ADR-0003：静态网格 stl / obj / glb）。
///
/// 其余三十来个模型扩展名照旧「只入库不出图」：能记录格式与体积，预览落在
/// 占位卡上。判断「能不能预览」按扩展名细化，不按 kind 一刀切——否则点开
/// 一个 .blend 也会弹进 3D 舞台然后立刻报读不出来。
const Set<String> kMeshExts = {'stl', 'obj', 'glb'};

/// 字符流文件（纯字符、逐行可读的文本）统一归「文本」。
///
/// 这是一条**分类规则**，不是白名单：以后要收新的字符流类型（字幕、日志、
/// 配置转写……），加进这个集合、并在 [extKindMap] 里指到 [MediaKind.text]
/// 即可，界面上不会再冒出第二种「文本类」。
///
/// 注意与 [kExcludedExts] 的分工：不进索引的类型（源码、结构化数据）即使
/// 是字符流也不在这里；这里只列「收了、且属于文本」的扩展名。
const Set<String> kTextStreamExts = {
  'md', 'markdown', // Markdown
  'txt', 'log', 'text', 'nfo', // 纯文本 / 日志 / 说明
  'srt', 'vtt', 'ass', 'ssa', // 字幕
};

const Map<String, MediaKind> extKindMap = {
  'jpg': MediaKind.image, 'jpeg': MediaKind.image, 'jpe': MediaKind.image,
  'png': MediaKind.image, 'gif': MediaKind.image, 'webp': MediaKind.image,
  'bmp': MediaKind.image, 'tif': MediaKind.image, 'tiff': MediaKind.image,
  'avif': MediaKind.image, 'heic': MediaKind.image, 'ico': MediaKind.image,
  'svg': MediaKind.svg,
  'mp4': MediaKind.video, 'm4v': MediaKind.video, 'mov': MediaKind.video,
  'webm': MediaKind.video, 'mkv': MediaKind.video, 'avi': MediaKind.video,
  'ogv': MediaKind.video,
  // 旧容器同为视频（2027-01-01 业主定）：服务扫描一直收 wmv/flv，
  // 分类表漏了才落「其它」；播放走 mpv、取帧/时长走 ffmpeg/ffprobe，
  // 与 mp4 同链，不许只入库不解码。.ts 与 TypeScript 撞名不收。
  'wmv': MediaKind.video, 'flv': MediaKind.video, 'asf': MediaKind.video,
  'mpg': MediaKind.video, 'mpeg': MediaKind.video, 'mpe': MediaKind.video,
  'm2ts': MediaKind.video, 'mts': MediaKind.video,
  '3gp': MediaKind.video, '3g2': MediaKind.video, 'f4v': MediaKind.video,
  'rm': MediaKind.video, 'rmvb': MediaKind.video, 'vob': MediaKind.video,
  'qt': MediaKind.video,
  // FFmpeg/mpv 全格式包揽（2027-01-01 业主定）：现实音视频扩展名
  // 差集一次补齐，归类/扫描/探针/取帧/波形/播放同链。撞名处理：
  // .ts 与 TypeScript 撞名不收（代码优先）；.mod 摄像机 MPEG-PS 与
  // tracker 撞名归视频（音轨探针仍认）；.imf 是 IMF 视频不归 tracker；
  // 播放列表（m3u/pls/cue/asx）、字幕、裸流（.pcm/.raw/.sbc）与
  // 歧义扩展名（.dat/.bin/.str）不收，不是媒体文件本身。
  '264': MediaKind.video, '265': MediaKind.video, '360': MediaKind.video,
  '3gp2': MediaKind.video, '3gpp': MediaKind.video, '3gpp2': MediaKind.video,
  'amv': MediaKind.video, 'av1': MediaKind.video, 'avc': MediaKind.video,
  'axv': MediaKind.video, 'bik': MediaKind.video, 'bk2': MediaKind.video,
  'cine': MediaKind.video, 'cpk': MediaKind.video, 'dif': MediaKind.video,
  'divx': MediaKind.video, 'dpg': MediaKind.video, 'dv': MediaKind.video,
  'dvr': MediaKind.video, 'dvr-ms': MediaKind.video, 'dxa': MediaKind.video,
  'evo': MediaKind.video, 'f4p': MediaKind.video, 'film': MediaKind.video,
  'flc': MediaKind.video, 'fli': MediaKind.video, 'gifv': MediaKind.video,
  'gxf': MediaKind.video, 'h261': MediaKind.video, 'h263': MediaKind.video,
  'h264': MediaKind.video, 'h265': MediaKind.video, 'hevc': MediaKind.video,
  'insv': MediaKind.video, 'ivf': MediaKind.video, 'lrf': MediaKind.video,
  'lrv': MediaKind.video, 'm1v': MediaKind.video, 'm2p': MediaKind.video,
  'm2t': MediaKind.video, 'm2v': MediaKind.video, 'm4s': MediaKind.video,
  'mj2': MediaKind.video, 'mk3d': MediaKind.video, 'mjpg': MediaKind.video,
  'mod': MediaKind.video, 'mods': MediaKind.video, 'moflex': MediaKind.video,
  'mp4v': MediaKind.video, 'mpeg4': MediaKind.video, 'mpg4': MediaKind.video,
  'mpv': MediaKind.video, 'mtv': MediaKind.video, 'mve': MediaKind.video,
  'mxf': MediaKind.video, 'nut': MediaKind.video, 'ogx': MediaKind.video,
  'pva': MediaKind.video, 'rec': MediaKind.video, 'roq': MediaKind.video,
  'smk': MediaKind.video, 'swf': MediaKind.video, 'tod': MediaKind.video,
  'tp': MediaKind.video, 'trp': MediaKind.video, 'viv': MediaKind.video,
  'vivo': MediaKind.video, 'vmd': MediaKind.video, 'vp8': MediaKind.video,
  'vp9': MediaKind.video, 'vro': MediaKind.video, 'wm': MediaKind.video,
  'wtv': MediaKind.video, 'xvid': MediaKind.video, 'y4m': MediaKind.video,
  'mp3': MediaKind.audio, 'wav': MediaKind.audio, 'aac': MediaKind.audio,
  'm4a': MediaKind.audio, 'flac': MediaKind.audio, 'ogg': MediaKind.audio,
  'opus': MediaKind.audio, 'aiff': MediaKind.audio,
  'aif': MediaKind.audio, 'oga': MediaKind.audio, 'wma': MediaKind.audio,
  '669': MediaKind.audio, '8svx': MediaKind.audio, 'aa': MediaKind.audio,
  'aax': MediaKind.audio, 'ac3': MediaKind.audio, 'ac4': MediaKind.audio,
  'adx': MediaKind.audio, 'aifc': MediaKind.audio, 'amb': MediaKind.audio,
  'amr': MediaKind.audio, 'amf': MediaKind.audio, 'ape': MediaKind.audio,
  'ast': MediaKind.audio, 'at3': MediaKind.audio, 'at9': MediaKind.audio,
  'au': MediaKind.audio, 'awb': MediaKind.audio, 'bfstm': MediaKind.audio,
  'bonk': MediaKind.audio, 'brstm': MediaKind.audio, 'bwf': MediaKind.audio,
  'c2': MediaKind.audio, 'caf': MediaKind.audio, 'dff': MediaKind.audio,
  'dsf': MediaKind.audio, 'dsm': MediaKind.audio, 'dss': MediaKind.audio,
  'dts': MediaKind.audio, 'dtshd': MediaKind.audio, 'dtsma': MediaKind.audio,
  'dvf': MediaKind.audio, 'eac3': MediaKind.audio, 'ec3': MediaKind.audio,
  'f4a': MediaKind.audio, 'f4b': MediaKind.audio, 'far': MediaKind.audio,
  'gdm': MediaKind.audio, 'gsm': MediaKind.audio, 'gym': MediaKind.audio,
  'hca': MediaKind.audio, 'hes': MediaKind.audio, 'ilbc': MediaKind.audio,
  'it': MediaKind.audio, 'kar': MediaKind.audio, 'kss': MediaKind.audio,
  'm4b': MediaKind.audio, 'm4p': MediaKind.audio, 'm4r': MediaKind.audio,
  'med': MediaKind.audio, 'mid': MediaKind.audio, 'midi': MediaKind.audio,
  'mka': MediaKind.audio, 'mlp': MediaKind.audio, 'mmf': MediaKind.audio,
  'mp+': MediaKind.audio, 'mp1': MediaKind.audio, 'mp2': MediaKind.audio,
  'mpa': MediaKind.audio, 'mpc': MediaKind.audio, 'mpp': MediaKind.audio,
  'msv': MediaKind.audio, 'mtm': MediaKind.audio, 'nmf': MediaKind.audio,
  'nsf': MediaKind.audio, 'nsfe': MediaKind.audio, 'ofr': MediaKind.audio,
  'ofs': MediaKind.audio, 'okt': MediaKind.audio, 'oma': MediaKind.audio,
  'omg': MediaKind.audio, 'psm': MediaKind.audio, 'ptm': MediaKind.audio,
  'ra': MediaKind.audio, 'ram': MediaKind.audio, 'rf64': MediaKind.audio,
  'rmi': MediaKind.audio, 's3m': MediaKind.audio, 'sap': MediaKind.audio,
  'sd2': MediaKind.audio, 'shn': MediaKind.audio, 'sid': MediaKind.audio,
  'snd': MediaKind.audio, 'son': MediaKind.audio, 'spc': MediaKind.audio,
  'spx': MediaKind.audio, 'stm': MediaKind.audio, 'tak': MediaKind.audio,
  'thd': MediaKind.audio, 'tta': MediaKind.audio, 'ult': MediaKind.audio,
  'uni': MediaKind.audio, 'vgm': MediaKind.audio, 'vgz': MediaKind.audio,
  'voc': MediaKind.audio, 'vox': MediaKind.audio, 'w64': MediaKind.audio,
  'weba': MediaKind.audio, 'wv': MediaKind.audio, 'xi': MediaKind.audio,
  'xm': MediaKind.audio,
  'pdf': MediaKind.pdf,
  'md': MediaKind.text, 'markdown': MediaKind.text,
  'txt': MediaKind.text, 'log': MediaKind.text, 'text': MediaKind.text,
  'nfo': MediaKind.text,
  'srt': MediaKind.text, 'vtt': MediaKind.text,
  'ass': MediaKind.text, 'ssa': MediaKind.text,
  'ini': MediaKind.text,
  'cfg': MediaKind.text, 'conf': MediaKind.text,
  'json': MediaKind.json, 'jsonc': MediaKind.json, 'json5': MediaKind.json,
  'csv': MediaKind.csv, 'tsv': MediaKind.csv,
  'xml': MediaKind.code, 'yaml': MediaKind.code, 'yml': MediaKind.code,
  'toml': MediaKind.code, 'sql': MediaKind.code, 'glsl': MediaKind.code,
  'css': MediaKind.code, 'scss': MediaKind.code, 'less': MediaKind.code,
  'js': MediaKind.code, 'mjs': MediaKind.code, 'cjs': MediaKind.code,
  'jsx': MediaKind.code, 'ts': MediaKind.code, 'tsx': MediaKind.code,
  'vue': MediaKind.code, 'svelte': MediaKind.code,
  'py': MediaKind.code, 'dart': MediaKind.code, 'go': MediaKind.code,
  'rs': MediaKind.code, 'java': MediaKind.code, 'kt': MediaKind.code,
  'swift': MediaKind.code, 'c': MediaKind.code, 'h': MediaKind.code,
  'cpp': MediaKind.code, 'cc': MediaKind.code, 'hpp': MediaKind.code,
  'cs': MediaKind.code, 'rb': MediaKind.code, 'php': MediaKind.code,
  'lua': MediaKind.code, 'sh': MediaKind.code, 'ps1': MediaKind.code,
  'bat': MediaKind.code, 'r': MediaKind.code, 'proto': MediaKind.code,
  'html': MediaKind.html, 'htm': MediaKind.html,
  'url': MediaKind.html, 'webloc': MediaKind.html,
  'docx': MediaKind.office, 'doc': MediaKind.office, 'rtf': MediaKind.office,
  'xlsx': MediaKind.office, 'xls': MediaKind.office,
  'pptx': MediaKind.office, 'ppt': MediaKind.office, 'epub': MediaKind.office,
  'pps': MediaKind.office, 'ppsx': MediaKind.office,
  'key': MediaKind.office, 'odp': MediaKind.office, 'odt': MediaKind.office,
  'ods': MediaKind.office,
  // 书类（2026-12-31 业主定另归「电子书」栏）：kind 借 office，
  // 分组按扩展名走 kEbookExts；影幕暂无阅读器，降级外部打开。
  'mobi': MediaKind.office, 'azw': MediaKind.office, 'azw3': MediaKind.office,
  'kfx': MediaKind.office, 'fb2': MediaKind.office,
  'cbz': MediaKind.office, 'cbr': MediaKind.office, 'cb7': MediaKind.office,
  'chm': MediaKind.office, 'djvu': MediaKind.office,
  'xps': MediaKind.office, 'oxps': MediaKind.office,
  'lit': MediaKind.office, 'pdb': MediaKind.office,
  'zip': MediaKind.archive, 'rar': MediaKind.archive, '7z': MediaKind.archive,
  'tar': MediaKind.archive, 'gz': MediaKind.archive,
  'glb': MediaKind.model, 'gltf': MediaKind.model, 'obj': MediaKind.model,
  'fbx': MediaKind.model, 'stl': MediaKind.model,
  // 3D 工程源文件（v3.10）：只收能打开的工程，不收中间的 .asset/.meta/.pak
  'skp': MediaKind.model, 'blend': MediaKind.model, 'blend1': MediaKind.model,
  'max': MediaKind.model, 'c4d': MediaKind.model,
  'ma': MediaKind.model, 'mb': MediaKind.model,
  '3dm': MediaKind.model, '3ds': MediaKind.model, 'dae': MediaKind.model,
  'ply': MediaKind.model, 'lwo': MediaKind.model, 'lws': MediaKind.model,
  'x3d': MediaKind.model, 'wrl': MediaKind.model,
  'usd': MediaKind.model, 'usda': MediaKind.model, 'usdc': MediaKind.model,
  'usdz': MediaKind.model, 'abc': MediaKind.model, 'vrm': MediaKind.model,
  'ztl': MediaKind.model, 'zpr': MediaKind.model,
  'hip': MediaKind.model, 'hipnc': MediaKind.model,
  'f3d': MediaKind.model, 'sldprt': MediaKind.model, 'sldasm': MediaKind.model,
  'prt': MediaKind.model, 'stp': MediaKind.model, 'step': MediaKind.model,
  'iges': MediaKind.model, 'igs': MediaKind.model,
  'psd': MediaKind.design, 'ai': MediaKind.design, 'fig': MediaKind.design,
  'sketch': MediaKind.design,
  'psb': MediaKind.design, 'kra': MediaKind.design, 'clip': MediaKind.design,
  'afdesign': MediaKind.design, 'afphoto': MediaKind.design, 'afpub': MediaKind.design,
  'indd': MediaKind.design, 'idml': MediaKind.design, 'cdr': MediaKind.design,
  'xcf': MediaKind.design, 'sai': MediaKind.design, 'sai2': MediaKind.design,
  'eps': MediaKind.design, 'xd': MediaKind.design, 'fh': MediaKind.design,
  'procreate': MediaKind.design,
  'dwg': MediaKind.project, 'dxf': MediaKind.project, 'dgn': MediaKind.project,
  'rvt': MediaKind.project, 'rfa': MediaKind.project, 'ifc': MediaKind.project,
  'prproj': MediaKind.project, 'aep': MediaKind.project, 'aepx': MediaKind.project,
  'veg': MediaKind.project, 'kdenlive': MediaKind.project, 'drp': MediaKind.project,
  'fcpxml': MediaKind.project, 'mogrt': MediaKind.project,
  'flp': MediaKind.project, 'als': MediaKind.project, 'rpp': MediaKind.project,
  'cpr': MediaKind.project, 'sesx': MediaKind.project, 'ptx': MediaKind.project,
  'band': MediaKind.project,
  'unitypackage': MediaKind.project, 'uasset': MediaKind.project, 'umap': MediaKind.project,
  'ttf': MediaKind.font, 'otf': MediaKind.font, 'woff': MediaKind.font,
  'woff2': MediaKind.font,
  'exe': MediaKind.binary, 'dll': MediaKind.binary, 'so': MediaKind.binary,
  'bin': MediaKind.binary, 'dmg': MediaKind.binary, 'iso': MediaKind.binary,
};

MediaKind kindForName(String name) {
  final dot = name.lastIndexOf('.');
  if (dot < 0 || dot == name.length - 1) return MediaKind.other;
  return extKindMap[name.substring(dot + 1).toLowerCase()] ?? MediaKind.other;
}

/// Lower-case extension without the dot; '' when there is none.
String extOf(String name) {
  final dot = name.lastIndexOf('.');
  return dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
}

/// 不纳入收纳的扩展名（目标书 v3.6）。
///
/// 系统只收「能直接看、听、读或打开」的内容：媒体、可展示网页、有阅读意义的
/// 文本文档与其它文档。源码、配置、结构化/表格数据、归档、字体、程序文件
/// 一律不进索引。扫描层先跳过，这里再做一道防御过滤，重扫前的旧索引也不显示。
const Set<String> kExcludedExts = {
  // 源码 / 样式 / 脚本外壳
  'css', 'scss', 'less', 'js', 'mjs', 'cjs', 'jsx', 'ts', 'tsx', 'vue', 'svelte',
  'py', 'dart', 'go', 'rs', 'java', 'kt', 'swift', 'c', 'h', 'cpp', 'cc', 'hpp',
  'cs', 'rb', 'php', 'lua', 'sh', 'ps1', 'bat', 'r', 'proto', 'glsl', 'sql',
  // 配置文件
  'ini', 'cfg', 'conf', 'yaml', 'yml', 'toml', 'xml',
  // 结构化数据 / 表格数据
  'json', 'jsonc', 'json5', 'csv', 'tsv',
  // 归档 / 字体 / 程序文件
  'zip', 'rar', '7z', 'tar', 'gz', 'ttf', 'otf', 'woff', 'woff2',
  'exe', 'dll', 'so', 'bin', 'dmg', 'iso', 'msi', 'sys', 'pak',
};

/// 该扩展名是否属于收纳范围。空扩展名（无后缀）不收。
bool isCollectedExt(String ext) =>
    ext.isNotEmpty && !kExcludedExts.contains(ext.toLowerCase());

/// 「收纳但默认不展示」层（目标书 v3.9）。
///
/// 与 [kExcludedExts]（永不收纳）是两层语义：这些类型进了索引、随时找得到，
/// 但默认不铺开展示——Markdown、纯文本和日志几乎没有展示呈现意义，
/// 网页文件（2026-12-28 业主定）同理默认不铺开。
/// 用户可在 设置 → 文件类型 里逐个打开，所以这里只做默认值，不是黑名单。
const Set<String> kDefaultHiddenDisplayExts = {
  // Markdown、纯文本、日志、字幕都属「字符流」，默认不铺开。
  'md', 'markdown',
  'txt', 'log', 'text', 'nfo',
  'srt', 'vtt', 'ass', 'ssa',
  // 网页类型默认隐藏（2026-12-28 业主定）。
  'html', 'htm', 'url', 'webloc',
};

/// 网页类型扩展名，默认隐藏迁移用（见 library.dart 存档恢复）。
const Set<String> kWebExts = {'html', 'htm', 'url', 'webloc'};

/// 设置页「文件类型」分组：按 MediaKind 归拢真正进入收纳范围的扩展名，
/// 顺序即展示顺序。源码 / 配置 / 归档等 [kExcludedExts] 不在此列。
final List<({MediaKind kind, List<String> exts})> kCollectedKindGroups = () {
  final byKind = <MediaKind, Set<String>>{};
  for (final entry in extKindMap.entries) {
    if (!isCollectedExt(entry.key)) continue;
    byKind.putIfAbsent(entry.value, () => <String>{}).add(entry.key);
  }
  const order = <MediaKind>[
    MediaKind.image, MediaKind.video, MediaKind.audio, MediaKind.svg,
    MediaKind.pdf, MediaKind.text, MediaKind.html,
    MediaKind.office, MediaKind.model, MediaKind.design, MediaKind.project,
  ];
  return [
    for (final k in order)
      if (byKind[k]?.isNotEmpty ?? false)
        (kind: k, exts: (byKind[k]!.toList()..sort())),
  ];
}();
