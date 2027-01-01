// MED-IARY CONTRACT
// 职责：维护 models.dart 已声明的公开接口及其现有单一职责。
// 边界：保持纯数据/纯逻辑，不引入 dart:io、网络、平台通道或 Flutter UI。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

import 'dart:typed_data';

import 'package:flutter/material.dart';

/// ------------------------------------------------------------
/// Media kinds: drive both grouping and the preview provider.
/// ------------------------------------------------------------
import 'core/errors/mediary_error.dart';
import 'kinds.dart';
import 'centers.dart';
import 'imps/local_service.dart';
import 'plat/types.dart';
export 'kinds.dart';
export 'centers.dart';

/// Icon mapping stays here: it is the only Flutter-dependent part of a kind.
extension MediaKindIcon on MediaKind {
  IconData get icon => switch (this) {
        MediaKind.image => Icons.image,
        MediaKind.svg => Icons.polyline,
        MediaKind.video => Icons.movie,
        MediaKind.audio => Icons.music_note,
        MediaKind.pdf => Icons.picture_as_pdf,
        MediaKind.markdown => Icons.article,
        MediaKind.text => Icons.notes,
        MediaKind.json => Icons.data_object,
        MediaKind.csv => Icons.table_chart,
        MediaKind.code => Icons.code,
        MediaKind.html => Icons.public,
        MediaKind.office => Icons.description,
        MediaKind.archive => Icons.folder_zip,
        MediaKind.model => Icons.view_in_ar,
        MediaKind.design => Icons.brush,
        MediaKind.project => Icons.architecture,
        MediaKind.font => Icons.font_download,
        MediaKind.binary => Icons.memory,
        MediaKind.other => Icons.insert_drive_file,
      };
}

// ── item-level views over the pure classification rules ──

MediaCenter centerOf(MediaItem item) => centerOfKind(
      item.kind,
      item.ext,
      htmlDisplayable: item.htmlDisplayable,
    );

/// 带音频的视频双归属：视觉中心照常，听觉中心也收（作为视频类型）。
/// 解析不出音频（无音频元数据）的视频不进听觉。
bool hasAudibleAudio(MediaItem item) =>
    item.kind == MediaKind.video &&
    item.audio != null &&
    (item.audio!.hasTrack || item.audio!.sampleRate != null);

bool inCenter(MediaItem item, MediaCenter center) =>
    centerOf(item) == center ||
    (center == MediaCenter.audio && hasAudibleAudio(item));

bool isVisual(MediaItem item) => centerOf(item) == MediaCenter.visual;
bool isAudio(MediaItem item) => centerOf(item) == MediaCenter.audio;
bool isOther(MediaItem item) => centerOf(item) == MediaCenter.other;
bool nameAlwaysVisible(MediaItem item) => nameAlwaysVisibleIn(centerOf(item));

/// 中心内部的类型分组：同一中心里，图片 / 视频 / 展示文档 / 网页 / 模型
/// 仍各自成组，不合并成一面墙。
/// 双归属视频按中心分组：听觉里 videoAudio，视觉里仍 video，否则视觉吞视频。
MediaGroup groupOfIn(MediaItem item, MediaCenter center) =>
    center == MediaCenter.audio && hasAudibleAudio(item)
        ? MediaGroup.videoAudio
        : groupOfKind(item.kind, item.ext,
            htmlDisplayable: item.htmlDisplayable);

MediaGroup groupOf(MediaItem item) => hasAudibleAudio(item)
    ? MediaGroup.videoAudio
    : groupOfKind(
      item.kind,
      item.ext,
      htmlDisplayable: item.htmlDisplayable,
    );

String describeItem(MediaItem item) => describeKind(
      item.kind,
      item.ext,
      language: item.language,
      lineCount: item.lineCount,
    );

String baseOf(String name) {
  final dot = name.lastIndexOf('.');
  return dot <= 0 ? name : name.substring(0, dot);
}

const Map<String, String> _extMime = {
  'jpg': 'image/jpeg', 'jpeg': 'image/jpeg', 'png': 'image/png',
  'gif': 'image/gif', 'webp': 'image/webp', 'bmp': 'image/bmp',
  'svg': 'image/svg+xml', 'ico': 'image/x-icon', 'jpe': 'image/jpeg',
  'heic': 'image/heic', 'tif': 'image/tiff',
  'tiff': 'image/tiff', 'avif': 'image/avif', 'apng': 'image/apng',
  'mp4': 'video/mp4', 'webm': 'video/webm',
  'mov': 'video/quicktime', 'mp3': 'audio/mpeg', 'wav': 'audio/wav',
  'm4a': 'audio/mp4', 'aac': 'audio/aac', 'aiff': 'audio/aiff',
  'aif': 'audio/aiff', 'oga': 'audio/ogg', 'wma': 'audio/x-ms-wma', 'm4v': 'video/x-m4v',
  'avi': 'video/x-msvideo', 'ogv': 'video/ogg', 'mkv': 'video/x-matroska',
  'wmv': 'video/x-ms-wmv', 'flv': 'video/x-flv', 'asf': 'video/x-ms-asf',
  'mpg': 'video/mpeg', 'mpeg': 'video/mpeg', 'mpe': 'video/mpeg',
  'm2ts': 'video/mp2t', 'mts': 'video/mp2t', '3gp': 'video/3gpp',
  '3g2': 'video/3gpp2', 'f4v': 'video/x-f4v',
  'rm': 'application/vnd.rn-realmedia', 'rmvb': 'application/vnd.rn-realmedia-vbr',
  'vob': 'video/x-ms-vob', 'qt': 'video/quicktime',
    '264': 'video/h264', '265': 'video/h265', '360': 'video/mp4',
  '3gp2': 'video/3gpp2', '3gpp': 'video/3gpp', '3gpp2': 'video/3gpp2',
  'amv': 'video/x-amv', 'av1': 'video/av1', 'avc': 'video/h264',
  'axv': 'video/ogg', 'bik': 'video/x-bik', 'bk2': 'video/x-bk2',
  'cine': 'video/x-cine', 'cpk': 'video/x-cpk', 'dif': 'video/x-dif',
  'divx': 'video/divx', 'dpg': 'video/x-dpg', 'dv': 'video/x-dv',
  'dvr': 'video/x-dvr', 'dvr-ms': 'video/x-ms-dvr', 'dxa': 'video/x-dxa',
  'evo': 'video/x-ms-vob', 'f4p': 'video/x-f4p', 'film': 'video/x-film',
  'flc': 'video/x-flc', 'fli': 'video/x-fli', 'gifv': 'video/mp4',
  'gxf': 'video/x-gxf', 'h261': 'video/x-h261', 'h263': 'video/x-h263',
  'h264': 'video/h264', 'h265': 'video/h265', 'hevc': 'video/h265',
  'insv': 'video/mp4', 'ivf': 'video/x-ivf', 'lrf': 'video/x-lrf',
  'lrv': 'video/mp4', 'm1v': 'video/mpeg', 'm2p': 'video/mp2t',
  'm2t': 'video/mp2t', 'm2v': 'video/mpeg', 'm4s': 'video/iso.segment',
  'mj2': 'video/mj2', 'mk3d': 'video/x-matroska', 'mjpg': 'video/x-mjpg',
  'mod': 'video/mpeg', 'mods': 'video/x-mods', 'moflex': 'video/x-moflex',
  'mp4v': 'video/mp4', 'mpeg4': 'video/mp4', 'mpg4': 'video/mp4',
  'mpv': 'video/mpeg', 'mtv': 'video/x-mtv', 'mve': 'video/x-mve',
  'mxf': 'application/mxf', 'nut': 'video/x-nut', 'ogx': 'application/ogg',
  'pva': 'video/x-pva', 'rec': 'video/x-rec', 'roq': 'video/x-roq',
  'smk': 'video/x-smk', 'swf': 'application/x-shockwave-flash',
  'tod': 'video/mp2t', 'tp': 'video/mp2t', 'trp': 'video/mp2t',
  'viv': 'video/x-viv', 'vivo': 'video/x-vivo', 'vmd': 'video/x-vmd',
  'vp8': 'video/vp8', 'vp9': 'video/vp9', 'vro': 'video/x-ms-vob',
  'wm': 'video/x-ms-wmv', 'wtv': 'video/x-ms-wtv', 'xvid': 'video/x-xvid',
  'y4m': 'video/y4m',
  '669': 'audio/x-669', '8svx': 'audio/x-8svx', 'aa': 'audio/audible',
  'aax': 'audio/audible', 'ac3': 'audio/ac3', 'ac4': 'audio/x-ac4',
  'adx': 'audio/x-adx', 'aifc': 'audio/aiff', 'amb': 'audio/wav',
  'amr': 'audio/amr', 'amf': 'audio/x-amf', 'ape': 'audio/x-ape',
  'ast': 'audio/x-ast', 'at3': 'audio/x-at3', 'at9': 'audio/x-at9',
  'au': 'audio/basic', 'awb': 'audio/amr-wb', 'bfstm': 'audio/x-bfstm',
  'bonk': 'audio/x-bonk', 'brstm': 'audio/x-brstm', 'bwf': 'audio/wav',
  'c2': 'audio/x-c2', 'caf': 'audio/x-caf', 'dff': 'audio/x-dff',
  'dsf': 'audio/x-dsf', 'dsm': 'audio/x-dsm', 'dss': 'audio/x-dss',
  'dts': 'audio/vnd.dts', 'dtshd': 'audio/vnd.dts.hd',
  'dtsma': 'audio/x-dtsma', 'dvf': 'audio/x-dvf', 'eac3': 'audio/eac3',
  'ec3': 'audio/eac3', 'f4a': 'audio/mp4', 'f4b': 'audio/mp4',
  'far': 'audio/x-far', 'gdm': 'audio/x-gdm', 'gsm': 'audio/x-gsm',
  'gym': 'audio/x-gym', 'hca': 'audio/x-hca', 'hes': 'audio/x-hes',
  'ilbc': 'audio/x-ilbc', 'it': 'audio/x-it', 'kar': 'audio/midi',
  'kss': 'audio/x-kss', 'm4b': 'audio/mp4', 'm4p': 'audio/mp4',
  'm4r': 'audio/mp4', 'med': 'audio/x-med', 'mid': 'audio/midi',
  'midi': 'audio/midi', 'mka': 'audio/x-matroska', 'mlp': 'audio/x-mlp',
  'mmf': 'audio/x-mmf', 'mp+': 'audio/x-mp+', 'mp1': 'audio/mpeg',
  'mp2': 'audio/mpeg', 'mpa': 'audio/mpeg', 'mpc': 'audio/x-musepack',
  'mpp': 'audio/x-mpp', 'msv': 'audio/x-msv', 'mtm': 'audio/x-mtm',
  'nmf': 'audio/x-nmf', 'nsf': 'audio/x-nsf', 'nsfe': 'audio/x-nsfe',
  'ofr': 'audio/x-ofr', 'ofs': 'audio/x-ofs', 'okt': 'audio/x-okt',
  'oma': 'audio/x-oma', 'omg': 'audio/x-omg', 'psm': 'audio/x-psm',
  'ptm': 'audio/x-ptm', 'ra': 'audio/x-realaudio',
  'ram': 'audio/x-pn-realaudio', 'rf64': 'audio/wav', 'rmi': 'audio/midi',
  's3m': 'audio/x-s3m', 'sap': 'audio/x-sap', 'sd2': 'audio/x-sd2',
  'shn': 'audio/x-shn', 'sid': 'audio/x-sid', 'snd': 'audio/basic',
  'son': 'audio/x-son', 'spc': 'audio/x-spc', 'spx': 'audio/ogg',
  'stm': 'audio/x-stm', 'tak': 'audio/x-tak', 'thd': 'audio/x-thd',
  'tta': 'audio/x-tta', 'ult': 'audio/x-ult', 'uni': 'audio/x-uni',
  'vgm': 'audio/x-vgm', 'vgz': 'audio/x-vgz', 'voc': 'audio/x-voc',
  'vox': 'audio/x-vox', 'w64': 'audio/x-w64', 'weba': 'audio/webm',
  'wv': 'audio/x-wavpack', 'xi': 'audio/x-xi', 'xm': 'audio/x-xm',
  'crf': 'video/x-crf',
  'drc': 'video/x-drc',
  'gvi': 'video/x-gvi',
  'mp2v': 'video/mpeg',
  'mpeg1': 'video/mpeg',
  'mpeg2': 'video/mpeg',
  'mpv2': 'video/mpeg',
  'mxg': 'video/x-mxg',
  'nsv': 'video/x-nsv',
  'nuv': 'video/x-nuv',
  'ogm': 'video/ogg',
  'ps': 'video/mp2t',
  'rpl': 'video/x-rpl',
  'thp': 'video/x-thp',
  'tts': 'video/mp2t',
  'txd': 'video/x-txd',
  'xesc': 'video/x-xesc',
  'r3d': 'video/x-red',
  'braw': 'video/x-braw',
  'ari': 'video/x-arriraw',
  'arx': 'video/x-arriraw',
  'crm': 'video/x-canon-raw',
  'nev': 'video/x-nikon-raw',
  'h266': 'video/h266',
  'vvc': 'video/vvc',
  'jxs': 'video/jxs',
  '3ga': 'audio/3gpp',
  'a52': 'audio/ac3',
  'adt': 'audio/aac',
  'adts': 'audio/aac',
  'aob': 'audio/x-aob',
  'm5p': 'audio/x-m5p',
  'mpga': 'audio/mpeg',
  'mus': 'audio/x-mus',
  'qcp': 'audio/qcelp',
  'vqf': 'audio/x-vqf',
  'xa': 'audio/x-xa',
  'iamf': 'audio/iamf',
  'mha1': 'audio/mpeg-h',
  'mhm1': 'audio/mpeg-h',
  'alac': 'audio/alac',
  'ogg': 'audio/ogg', 'opus': 'audio/opus', 'flac': 'audio/flac',   'pdf': 'application/pdf',
  'jfif': 'image/jpeg', 'pjpeg': 'image/jpeg', 'pjp': 'image/jpeg',
  'jfi': 'image/jpeg', 'cur': 'image/x-icon',
  'ani': 'image/x-icon', 'dib': 'image/bmp', 'heif': 'image/heif',
  'heics': 'image/heif', 'heifs': 'image/heif', 'hif': 'image/heif',
  'avifs': 'image/avif', 'jxl': 'image/jxl', 'jp2': 'image/jp2',
  'j2k': 'image/jp2', 'jpf': 'image/jpx', 'jpx': 'image/jpx',
  'jpm': 'image/jpm', 'j2c': 'image/jp2', 'jpc': 'image/jp2',
  'tga': 'image/x-tga', 'icb': 'image/x-tga', 'vda': 'image/x-tga',
  'pcx': 'image/x-pcx', 'pnm': 'image/x-portable-anymap', 'pbm': 'image/x-portable-bitmap',
  'pgm': 'image/x-portable-graymap', 'ppm': 'image/x-portable-pixmap', 'pam': 'image/x-portable-arbitrarymap',
  'pfm': 'image/x-portable-floatmap', 'exr': 'image/x-exr', 'hdr': 'image/vnd.radiance',
  'rgbe': 'image/vnd.radiance', 'qoi': 'image/qoi', 'dds': 'image/vnd-ms.dds',
  'ktx': 'image/ktx', 'ktx2': 'image/ktx2', 'xbm': 'image/x-xbitmap',
  'xpm': 'image/x-xpixmap', 'mpo': 'image/jpeg', 'wbmp': 'image/vnd.wap.wbmp',
  'jxr': 'image/jxr', 'hdp': 'image/jxr', 'wdp': 'image/jxr',
  'jng': 'image/x-jng', 'mng': 'video/x-mng', 'fpx': 'image/vnd.fpx',
  'pcd': 'image/x-photo-cd', 'pict': 'image/x-pict', 'pct': 'image/x-pict',
  'ras': 'image/x-cmu-raster', 'sun': 'image/x-cmu-raster', 'sgi': 'image/sgi',
  'rgb': 'image/sgi', 'rgba': 'image/sgi', 'bw': 'image/sgi',
  'int': 'image/sgi', 'inta': 'image/sgi', 'xwd': 'image/x-xwindowdump',
  'cin': 'image/x-cineon', 'dpx': 'image/x-dpx', 'fits': 'image/fits',
  'fit': 'image/fits', 'fts': 'image/fits', 'flif': 'image/flif',
  'bpg': 'image/bpg', 'miff': 'image/x-miff', 'otb': 'image/x-otb',
  'sct': 'image/x-sct', 'vtf': 'image/x-vtf', 'astc': 'image/x-astc',
  'pvr': 'image/x-pvr', 'basis': 'image/x-basis', 'iff': 'image/x-iff',
  'ilbm': 'image/x-ilbm', 'lbm': 'image/x-ilbm', 'koa': 'image/x-koa',
  'ora': 'image/openraster', 'icns': 'image/x-icns', 'ecw': 'image/x-ecw',
  'jls': 'image/jls', 'cr2': 'image/x-dcraw', 'cr3': 'image/x-dcraw',
  'crw': 'image/x-dcraw', 'nef': 'image/x-dcraw', 'nrw': 'image/x-dcraw',
  'arw': 'image/x-dcraw', 'srf': 'image/x-dcraw', 'sr2': 'image/x-dcraw',
  'dng': 'image/x-dcraw', 'orf': 'image/x-dcraw', 'rw2': 'image/x-dcraw',
  'raf': 'image/x-dcraw', 'srw': 'image/x-dcraw', 'pef': 'image/x-dcraw',
  'erf': 'image/x-dcraw', 'kdc': 'image/x-dcraw', 'dcr': 'image/x-dcraw',
  'mos': 'image/x-dcraw', 'mrw': 'image/x-dcraw', 'x3f': 'image/x-dcraw',
  'iiq': 'image/x-dcraw', '3fr': 'image/x-dcraw', 'fff': 'image/x-dcraw',
  'gpr': 'image/x-dcraw', 'rwl': 'image/x-dcraw', 'mef': 'image/x-dcraw',
  'svgz': 'image/svg+xml', 'emf': 'image/emf', 'wmf': 'image/wmf',
  'emz': 'image/emf', 'wmz': 'image/wmf', 'vsd': 'application/vnd.visio',
  'vsdx': 'application/vnd.ms-visio.drawing', 'vss': 'application/vnd.visio', 'vssx': 'application/vnd.ms-visio.stencil',
  'vst': 'application/vnd.visio', 'vstx': 'application/vnd.ms-visio.template', 'vdx': 'application/vnd.ms-visio.viewer',
  'vsdm': 'application/vnd.ms-visio.drawing.macroEnabled.12', 'vssm': 'application/vnd.ms-visio.stencil.macroEnabled.12', 'vstm': 'application/vnd.ms-visio.template.macroEnabled.12',
  'drawio': 'application/vnd.jgraph.mxfile', 'dio': 'application/vnd.jgraph.mxfile', 'mmd': 'text/vnd.mermaid',
  'mermaid': 'text/vnd.mermaid', 'puml': 'text/x-plantuml', 'plantuml': 'text/x-plantuml',
  'pu': 'text/x-plantuml', 'iuml': 'text/x-plantuml', 'wsd': 'text/x-plantuml',
  'dot': 'text/vnd.graphviz', 'gv': 'text/vnd.graphviz', 'xmind': 'application/vnd.xmind.workbook',
  'mm': 'application/x-freemind', 'mindnode': 'application/x-mindnode', 'mind': 'application/x-mindmap',
  'mmap': 'application/vnd.mindjet.mindmanager', 'opml': 'text/x-opml', 'excalidraw': 'application/vnd.excalidraw+json',
  'excalidrawlib': 'application/vnd.excalidrawlib+json', 'tldraw': 'application/vnd.tldraw+json', 'tldr': 'application/vnd.tldraw+json',
  'dia': 'application/x-dia-diagram', 'odg': 'application/vnd.oasis.opendocument.graphics', 'otg': 'application/vnd.oasis.opendocument.graphics-template',
  'fodg': 'application/vnd.oasis.opendocument.graphics-flat-xml', 'sxd': 'application/vnd.sun.xml.draw', 'graffle': 'application/x-graffle',
  'cgm': 'image/cgm', 'hpgl': 'application/vnd.hp-hpgl', 'plt': 'application/vnd.hp-hpgl',
  'hgl': 'application/vnd.hp-hpgl', 'ipe': 'application/x-ipe', 'gml': 'text/x-gml',
  'graphml': 'application/graphml+xml', 'gexf': 'application/gexf+xml', 'drw': 'image/x-drw',
  'wpg': 'image/x-wpg', 'cmx': 'image/x-cmx',

  'html': 'text/html', 'htm': 'text/html', 'md': 'text/markdown',
  'markdown': 'text/markdown', 'txt': 'text/plain', 'log': 'text/plain',
  'json': 'application/json', 'csv': 'text/csv', 'tsv': 'text/tab-separated-values',
  'xml': 'application/xml', 'css': 'text/css', 'js': 'text/javascript',
  'mjs': 'text/javascript', 'yaml': 'text/yaml', 'yml': 'text/yaml',
};

String mimeFor(String name) => _extMime[extOf(name)] ?? 'application/octet-stream';

/// ------------------------------------------------------------
/// Capability model (PRD 2.0 §6.3). One boolean "supported" is not enough:
/// a file can be indexable without being previewable, playable or runnable.
/// ------------------------------------------------------------
enum Capability {
  indexed('已索引', Icons.inventory_2_outlined),
  metadata('元数据', Icons.data_object),
  thumbnail('缩略图', Icons.photo_size_select_actual_outlined),
  preview('可打开', Icons.visibility_outlined),
  play('可播放', Icons.play_circle_outline),
  run('可运行', Icons.play_circle_filled_rounded),
  edit('可编辑', Icons.edit_outlined);

  const Capability(this.label, this.icon);
  final String label;
  final IconData icon;
}

/// ------------------------------------------------------------
/// A single indexed file.
///
/// 内容本身只读：不移动、不重命名、不裁切。元数据（拍摄时间、标签、音频
/// 标签）可以写，走 `meta/edit.dart` 那条路；写完用 [applyMetaPatch] 把
/// 磁盘事实同步回来，身份与缩略图不重算。
/// ------------------------------------------------------------
class MediaItem {
  MediaItem({
    required this.sourceId,
    required this.rel,
    required this.name,
    required this.dir,
    required MediaKind kind,
    required this.size,
    required this.modified,
    this.createdAt,
    this.file,
    this.demoBytes,
    this.absPath,
    this.cloudPlaceholder = false,
    this.cloudEntryId,
    this.shotAt,
    this.camera,
    this.pixelWidth,
    this.pixelHeight,
    this.dhash,
    this.avgRgb,
    this.luma,
    this.audio,
    // kind 按当前分类表归一（2027-01-01 业主报 WMV/FLV 还在其它）：
    // 旧索引/旧会话带来的 kind 是分类表改之前的结论，扩展名在表里
    // 就以表为准，不许旧结论冻结新分类；表里没有才用传入值。
  }) : kind = extKindMap[extOf(name)] ?? kind,
        indexedAt = DateTime.now() {
    // 索引里已经有真实像素尺寸，卡片就该一上屏就是对的比例。
    // 以前要等缩略图解码完才知道宽高，瀑布流会因此整列回流一次——
    // 这正是「首屏过后再算」方案躲不掉的那一下跳动。
    final w = pixelWidth, h = pixelHeight;
    if (w != null && h != null && h > 0 && w > 0) aspect = w / h;
    // 时长同理：索引里已经算好了，卡片不必等 `<audio>` 去 load 一遍才知道。
    final d = audio?.durationMs;
    if (d != null && d > 0) duration = d / 1000;
  }

  final String sourceId;
  final String rel;
  final String name;
  final String dir;

  /// 类型结论。非 final：分类表更新后旧条目要能重分类
  /// （见 [reclassify]），否则 WMV/FLV 这类补进视频表的格式
  /// 会被旧会话的「其它」结论一直冻结（2027-01-01 业主报）。
  MediaKind kind;
  int size;
  DateTime modified;
  final DateTime? createdAt;
  final DateTime indexedAt;
  /// 用户手动挑进来的本地文件句柄。Web 是浏览器 `File`，桌面是磁盘路径；
  /// 两者只在「能被异步读成字节」这一点上一致，所以类型就是 [PickedFile]。
  PickedFile? file;
  /// 内存字节：demo 资产，或云端占位打开时取回的内容（取回后填入，
  /// 故非 final）。取回字节只活本次会话，不落盘冒充本地文件。
  Uint8List? demoBytes;

  /// 云端占位（0.4）：只有元数据、内容在远端，absPath 为空。
  /// 索引/缩略图只记账不探针，打开先明示取回（进度+取消）。
  final bool cloudPlaceholder;

  /// provider 内条目 id（WebDAV 为相对根的路径），取回时用。
  final String? cloudEntryId;

  /// Absolute path on this machine when the item came from the local index
  /// service (`File Access Layer`, desktop backend). Null for the browser
  /// picker and for demo assets.
  final String? absPath;
  int revision = 0;

  // metadata discovered during thumbnails / sniffing
  int? width;
  int? height;
  /// 宽高比 = 宽/高（w/h），全系统统一口径（2026-12-31）。
  double? aspect;
  double? duration;
  int? pages;
  String? dominant;
  int? lineCount;
  String? language;
  String? textPeek;
  String? signature;
  String? mismatch;
  bool thumbFailed = false;
  /// 原文件已确认不在路径上（删除/移动/盘未挂载）。打开/播放时查实后置位，
  /// 卡片/影幕/队列据此显示丢失异常态；查实还在时清掉。不是索引删除标记。
  bool missing = false;

  /// 音频解码失败状态（2027-01-01 业主定）：探针（波形解析定论失败
  /// 且索引无音频元数据）或播放（文件在、解码后端开不出）失败时置位，
  /// 结构化错误 decode_failed 一份，卡片/影幕/信息栏共读。不装无波形
  /// 正常、不自动无限重试（ensureWave 见此位即停）；播放或探针成功
  /// 即清。文件内容换了（rebind）也清——旧结论不许冻结新文件。
  MediaryError? decodeError;
  bool get decodeFailed => decodeError != null;
  int viewCount = 0;

  /// 音频探针结果（索引 v7 起）：时长 / 码率 / 采样率 / 标签 / 响度 / 包络。
  /// 图片为 null。这些字段全部由索引侧解码得出，界面不再为「读一下时长」
  /// 而去加载音频文件。
  final AudioInfo? audio;

  /// Subject focal point chosen by the cover algorithm, in `Alignment`
  /// coordinates (-1..1). Null until the image has been analysed.
  double? focalX;
  double? focalY;

  /// EXIF 拍摄时间。照片导出/解压后 mtime 会被改写成"拷贝那一刻"，
  /// 时间轴必须按拍摄时间排，否则同一批照片会全部堆在导出当天。
  DateTime? shotAt;

  /// EXIF 相机标识（厂商 + 机型），如 "Apple iPhone 15 Pro"。
  String? camera;

  /// 解码得到的真实像素尺寸。命名带 `pixel` 前缀，避免和界面上的 `width`
  /// （卡片逻辑宽度）撞名——这两个完全不是一回事。
  int? pixelWidth;
  int? pixelHeight;

  /// 64 位 dHash（16 位十六进制串）。判断「同一张图」用。
  String? dhash;

  /// 平均色 0xRRGGBB 与明度 0..100，用于「偏暖 / 偏冷 / 偏暗」这类检索。
  int? avgRgb;
  int? luma;

  /// 横 / 竖 / 方。没有像素信息时返回 null，调用方据此跳过几何筛选。
  String? get orientation {
    final w = pixelWidth, h = pixelHeight;
    if (w == null || h == null || h == 0) return null;
    final a = w / h;
    if (a > 1.05) return 'landscape';
    if (a < 0.95) return 'portrait';
    return 'square';
  }

  /// 冷暖：红通道明显高于蓝通道算暖，反之算冷，差值小于 12 视为中性。
  /// 阈值取 12 是因为平均色本身被压缩过，再小就分不清白墙和天空了。
  String? get temperature {
    final v = avgRgb;
    if (v == null) return null;
    final r = (v >> 16) & 0xFF, b = v & 0xFF;
    final d = r - b;
    if (d > 12) return 'warm';
    if (d < -12) return 'cool';
    return 'neutral';
  }

  /// 「这张东西属于哪一刻」的唯一口径：有 EXIF 用拍摄时间，没有就用 mtime。
  /// 时间轴、日期分组、卡片上的日期统一读它，别在调用点各写一遍 `??`。
  DateTime get when => shotAt ?? modified;

  /// Debug note describing why this cover was picked (e.g. "3.2s · sharp,
  /// well-lit"). Internal only, not surfaced in the UI.
  String? coverNote;

  /// 音频内嵌封面（专辑图）。索引里没有图——封面是二进制，塞进索引会把
  /// 20 万条的缓存撑成几百 MB；这里由缩略图管线按需向本机服务取一次。
  Uint8List? coverBytes;

  /// 已经问过服务端「有没有封面」。没有也是结论，不能每次滚动都再问一遍。
  bool coverTried = false;

  /// 有没有值都能直接画：波形卡（无封面）/ 封面卡（有封面）。
  bool get hasCover => coverBytes != null && coverBytes!.isNotEmpty;

  /// Real amplitude envelope (0..1) decoded from the audio itself. Replaces
  /// the old name-hash pseudo-waveform.
  List<double>? peaks;

  /// Triangle count of the rendered 3D thumbnail, when one was produced.
  int? meshTriangles;

  /// True when a deck's embedded first-slide preview was extracted.
  bool deckPreview = false;

  /// True once a representative audition window has been measured.
  bool get hasAudition =>
      auditionStart != null && auditionEnd != null && auditionEnd! > auditionStart!;

  /// The most recognisable segment, chosen by the audition algorithm.
  double? auditionStart;
  double? auditionEnd;
  String? auditionNote;

  /// Whether an HTML file can be presented directly. Null = not yet judged,
  /// which the centre rules treat as "other".
  bool? htmlDisplayable;

  /// Full markup kept for rendering a displayable page inside its card.
  /// Only filled when the page is judged presentable.
  String? htmlPreview;

  /// 扩展名只由文件名决定，而文件名不会变。以前每次访问都 `substring` +
/// `toLowerCase` 造一个新字符串——全量 18 万条时，筛选 / 计数 / 排序一轮
/// 就要调用几十万次，这条 getter 就变成了实打实的 CPU 与 GC 开销。
late final String ext = extOf(name);
  String get id => '$sourceId|$rel';

  /// Thumbnail cache key. A content revision invalidates cached previews
  /// without changing the stable identity used by selections and collections.
  String get cacheKey => '$id#$revision';

  /// 内容签名 → 真实格式（小写扩展名）。签名说「这真是 GIF」时就返回 `gif`，
  /// 不管文件名叫什么。
  ///
  /// 为什么要这一层：`.png` 里装着 GIF 很常见（表情包改名、导出工具、下载站
  /// 改名）。以前缩略图把原字节交给 `Image.memory`，解码器自己认出 GIF 就动
  /// 起来了；而预览按 **文件名** 判断要不要放动画，于是同一个文件在网格里会
  /// 动、点开却是一张静图——两边各认各的，这就是「僭越」。现在统一以签名为
  /// 准：卡片、预览、信息面板读的都是这一个 getter。
  String get formatExt => switch (signature) {
        'PNG' => 'png',
        'JPEG' => 'jpg',
        'GIF' => 'gif',
        'WEBP' => 'webp',
        'BMP' => 'bmp',
        'TIFF' => 'tiff',
        'PSD' => 'psd',
        'PDF' => 'pdf',
        'MP4' => 'mp4',
        'M4V' => 'm4v',
        'MOV' => 'mov',
        'M4A' => 'm4a',
        'HEIC' => 'heic',
        'HEIF' => 'heif',
        'AVIF' => 'avif',
        '3GP' => '3gp',
        '3G2' => '3g2',
        'MKV' => 'mkv',
        'WEBM' => 'webm',
        'MKV/WebM' => 'webm',
        'ASF/WMV' => 'wmv',
        'FLV' => 'flv',
        'AVI' => 'avi',
        'RM' => 'rm',
        'MPEG' => 'mpg',
        'TS' => 'ts',
        'FLAC' => 'flac',
        'OGG' => 'ogg',
        'OPUS' => 'opus',
        'AAC' => 'aac',
        'MP3' => 'mp3',
        'WAV' => 'wav',
        'AIFF' => 'aiff',
        _ => ext,
      };

  /// 格式结论是不是内容判出来的（签名/brand），而不是落后缀。
  /// ISO-BMFF（brand 不认识）/ZIP/HTML/JSON 这类只知容器不知格式的
  /// 签名不算——那种 formatExt 仍是后缀，必须明示「按后缀」。
  bool get formatFromContent => switch (signature) {
        null ||
        'ISO-BMFF' ||
        'ZIP/OOXML' ||
        'HTML/XML' ||
        'JSON' ||
        'MKV/WebM' =>
          false,
        _ => true,
      };

  /// 给用户看的格式名：真格式优先（.mp4 里是 M4V 就写 M4V），
  /// 判不出才写后缀。所有只读类型/格式显示点共读这一份，
  /// 不许各处再写 ext.toUpperCase()（2027-01-01 真格式业主定）。
  String get formatLabel {
    const pretty = {
      'jpg': 'JPEG', 'jpeg': 'JPEG', 'webm': 'WebM', 'mkv': 'MKV',
      'mov': 'MOV', 'tiff': 'TIFF', 'tif': 'TIFF',
    };
    final f = formatExt;
    return pretty[f] ?? f.toUpperCase();
  }

  /// 只读「类型」行：种类维持元数据/分类结论不改，格式读真格式；
  /// 真格式与后缀不一致时把后缀也明示（用户对得上磁盘文件名），
  /// 判不出真格式时明示「按后缀」，不冒充解码结论。
  String get typeLabel {
    final base = '${kind.label} · $formatLabel';
    if (!formatFromContent) return '$base（按后缀）';
    if (formatExt != ext && ext.isNotEmpty) {
      return '$base（后缀 .${ext.toUpperCase()}）';
    }
    return base;
  }

  /// 这份**内容**是不是动图。只有它说了算，不看扩展名。
  bool get isAnimatedImage {
    final f = formatExt;
    return f == 'gif' || f == 'apng' || (f == 'webp' && _webpAnimated);
  }

  /// webp 动图只能在字节里看出来（VP8X + ANIM 位），索引侧没解出来，
  /// 这里保守地当静图——真要判断时由调用方拿字节调 [sniffAnimated]。
  bool get _webpAnimated => false;

  /// 给用户看的「真实格式」，例如 `.png` 里其实是 GIF；格式与文件名一致时为 null。
  String? get trueFormatLabel {
    if (!formatFromContent || formatExt == ext) return null;
    return formatLabel;
  }

  /// 写元数据之后只改"磁盘事实"，不动内容身份。
  ///
  /// 为什么不用 [rebindRemote]：那条路会 `revision++`，`cacheKey` 跟着变，
  /// 这张卡的缩略图会被当成一张新图重新解码、重新排队——改一个标题导致整墙
  /// 回流一次，代价完全不成比例。而写元数据**确实**改了文件字节（体积变了），
  /// 所以体积与修改时间要更新，只是像素没变，缩略图仍然有效。
  ///
  /// [clearShotAt] 单独给出来：`shotAt` 传 null 既可能是"没改"，也可能是
  /// "清空了"，用一个可空参数表达不了两件事。
  void applyMetaPatch(MetaPatch p) {
    if (p.size != null) size = p.size!;
    if (p.modified != null) modified = p.modified!;
    if (p.clearShotAt) {
      shotAt = null;
    } else if (p.shotAt != null) {
      shotAt = p.shotAt;
    }
    if (p.camera != null) camera = p.camera;
  }

  /// Rebind a changed source file. Stable identity and user data stay put;
  /// only source facts and derived metadata are refreshed.
  void rebind(PickedFile next, {required int size, required DateTime modified}) {
    file = next;
    this.size = size;
    this.modified = modified;
    revision++;
    _resetDerived();
  }

  /// Same contract as [rebind], for items served by the local index service:
  /// the path never changes, only size / mtime move.
  /// 按当前分类表重算 kind。分类表补了新格式（WMV/FLV 进视频）
  /// 后，内存里旧条目的 kind 还是旧结论、索引指纹又没变，合并
  /// 时若不重算就会一直留在「其它」。变了才动：revision++ 让
  /// 缩略图按新类型重取（视频帧而不是应用图标），失败标记清掉。
  bool reclassify() {
    final next = extKindMap[ext];
    if (next == null || next == kind) return false;
    kind = next;
    revision++;
    thumbFailed = false;
    return true;
  }

  void rebindRemote({required int size, required DateTime modified}) {
    this.size = size;
    this.modified = modified;
    revision++;
    _resetDerived();
  }

  /// Forget everything learned from the previous content. The next thumbnail
  /// request sees a new [cacheKey], so stale previews cannot be reused.
  void _resetDerived() {
    width = null;
    height = null;
    aspect = null;
    duration = null;
    focalX = null;
    focalY = null;
    coverNote = null;
    peaks = null;
    auditionStart = null;
    auditionEnd = null;
    auditionNote = null;
    htmlDisplayable = null;
    htmlPreview = null;
    meshTriangles = null;
    deckPreview = false;
    pages = null;
    dominant = null;
    lineCount = null;
    language = null;
    textPeek = null;
    signature = null;
    mismatch = null;
    thumbFailed = false;
    decodeError = null;
  }

  String get mime => mimeFor(name);
  /// 3D 只有 stl / obj / glb 有内置解析器（ADR-0003），其余模型扩展名仍不可预览。
  /// PDF 单源判断（2027-01-01 PDF 收入文档）：kind 已归 office，
  /// 阅读器/首页图/mustThumb 等行为只认扩展名，不认旧 kind。
  bool get isPdf => ext == 'pdf';

  bool get previewable => isPdf
      ? true
      : kind == MediaKind.model
          ? kMeshExts.contains(ext)
          : kind.previewable;
  bool get isImage => kind == MediaKind.image || kind == MediaKind.svg;
  /// Formats we can turn into a real picture: photos, SVG, a video frame, a
  /// rasterised 3D mesh, or a deck's embedded first-slide preview.
  /// 分页文档（doc/docx/odt/rtf）有第一页排版图，与演示稿同列；
  /// 表格/电子书没有页面图，不在此列。
  bool get hasFrameThumb =>
      kind == MediaKind.image ||
      kind == MediaKind.svg ||
      kind == MediaKind.video ||
      kind == MediaKind.model ||
      (kind == MediaKind.office && kShowcaseExts.contains(ext));

  /// 必出缩略图格式（2026-12-31 业主定）：图片/矢量图/视频帧/
  /// 三维模型/展示文档首页/PDF 首页——这些格式的画面就是内容本身，
  /// 可见期间取图失败必须退避重复发起，直到用户不再看（滑出
  /// 视口组件销毁、退出呈现），不许终态落应用图标收场；真损坏
  /// 多次失败后标注「无法解码」但仍慢速重试。音频波形/封面与
  /// 文本透视同地位但走 ContentThumb 自有链，不在此列。
  // 文本矢量走文本透视自有链，不进必出重试（同文本口径）。
  bool get mustThumb => hasFrameThumb && !kTextVectorExts.contains(ext);
  bool get hasLocalBytes => file != null || demoBytes != null || absPath != null;

  /// True when the bytes live behind the local index service instead of a
  /// browser `File` handle.
  bool get isRemote => absPath != null;
  bool get isTextLike => kind == MediaKind.markdown ||
      kind == MediaKind.text ||
      kind == MediaKind.code ||
      kind == MediaKind.json ||
      kind == MediaKind.csv ||
      kind == MediaKind.html;

  String get displayPath => '$dir/$name'.replaceAll(RegExp(r'^/+'), '');

  /// Files that a browser can actually decode / execute on this platform.
  bool get playableInBrowser {
    if (kind == MediaKind.video) {
      return const {'mp4', 'm4v', 'webm', 'ogv'}.contains(ext);
    }
    if (kind == MediaKind.audio) {
      return const {'mp3', 'm4a', 'aac', 'wav', 'ogg', 'oga', 'opus', 'flac', 'aiff', 'aif'}.contains(ext);
    }
    return false;
  }

  bool get runnable => kind == MediaKind.html;

  List<Capability> get capabilities {
    final caps = <Capability>[Capability.indexed, Capability.metadata];
    if (hasFrameThumb || isTextLike || kind == MediaKind.audio) {
      caps.add(Capability.thumbnail);
    }
    if (previewable) caps.add(Capability.preview);
    if (playableInBrowser) caps.add(Capability.play);
    if (runnable) caps.add(Capability.run);
    return caps;
  }
}

/// 一次元数据写入对"磁盘事实"的影响。
class MetaPatch {
  const MetaPatch({
    this.size,
    this.modified,
    this.shotAt,
    this.clearShotAt = false,
    this.camera,
  });

  final int? size;
  final DateTime? modified;
  final DateTime? shotAt;
  final bool clearShotAt;
  final String? camera;
}

class LibrarySource {
  LibrarySource({
    required this.id,
    required this.name,
    required this.addedAt,
    this.isDemo = false,
    this.isMachine = false,
    this.ephemeral = false,
  });
  final String id;
  final String name;
  final DateTime addedAt;
  final bool isDemo;

  /// True for the desktop "本机" source backed by the local index service.
  final bool isMachine;
  final bool ephemeral;
  int count = 0;
}

/// ------------------------------------------------------------
/// formatting helpers
/// ------------------------------------------------------------
String humanSize(int bytes) {
  if (bytes <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  double v = bytes.toDouble();
  int i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  final s = v >= 100 ? v.toStringAsFixed(0) : v >= 10 ? v.toStringAsFixed(1) : v.toStringAsFixed(2);
  return '${s.replaceAll(RegExp(r'\.0+$'), '')} ${units[i]}';
}

String two(int n) => n.toString().padLeft(2, '0');

String fmtDate(DateTime d) => '${d.year}/${two(d.month)}/${two(d.day)}';

String fmtDateTime(DateTime d) => '${fmtDate(d)} ${two(d.hour)}:${two(d.minute)}';

String fmtDur(double seconds) {
  if (seconds.isNaN || seconds.isInfinite || seconds <= 0) return '';
  final s = seconds.floor();
  final h = s ~/ 3600;
  final m = (s % 3600) ~/ 60;
  final sec = s % 60;
  return h > 0 ? '$h:${two(m)}:${two(sec)}' : '${m}:${two(sec)}';
}

String relTime(DateTime d) {
  final diff = DateTime.now().difference(d);
  if (diff.inSeconds < 60) return '刚刚';
  if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
  if (diff.inHours < 24) return '${diff.inHours} 小时前';
  if (diff.inDays < 7) return '${diff.inDays} 天前';
  return fmtDate(d);
}

String dayKey(DateTime d) => '${d.year}-${two(d.month)}-${two(d.day)}';

String dayLabel(DateTime d) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(d.year, d.month, d.day);
  final diff = today.difference(day).inDays;
  if (diff == 0) return '今天';
  if (diff == 1) return '昨天';
  if (diff == 2) return '前天';
  if (diff < 7) return '$diff 天前';
  if (d.year == now.year) return '${d.month} 月 ${d.day} 日';
  return '${d.year} 年 ${d.month} 月 ${d.day} 日';
}

String weekdayOf(DateTime d) => ['星期日', '星期一', '星期二', '星期三', '星期四', '星期五', '星期六'][d.weekday % 7];

/// Best-effort language label for code / structured text (PRD 2.0 §5).
String languageOf(String ext) {
  const map = {
    'md': 'Markdown',
    'markdown': 'Markdown',
    'json': 'JSON',
    'csv': 'CSV',
    'tsv': 'TSV',
    'py': 'Python',
    'dart': 'Dart',
    'js': 'JavaScript',
    'ts': 'TypeScript',
    'html': 'HTML',
    'css': 'CSS',
    'sh': 'Shell',
    'yaml': 'YAML',
    'yml': 'YAML',
    'toml': 'TOML',
    'xml': 'XML',
    'ini': 'INI',
    'log': 'Log',
    'txt': '纯文本',
  };
  return map[ext] ?? ext.toUpperCase();
}

/// deterministic hue for placeholder art
double hueOf(String seed) {
  var h = 0;
  for (final c in seed.codeUnits) {
    h = (h * 31 + c) % 360;
  }
  return h.toDouble();
}
