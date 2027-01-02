// MED-IARY CONTRACT
// 职责：本机 HTTP API 路由。
// 边界：只服务已索引路径；业务计算留在各模块。
// 红线：未索引路径一律 403；只监听 127.0.0.1。
// 回归：dart analyze；dart test。
// END CONTRACT

// Mediary · HTTP 接口（api_server）
//
// 2027-01-01 爬坡拆分第十一块（api_server 上半）：自
// bin/mediary_service.dart 机械搬移 MIME 表与磁盘权限审计
// （_probePath / permsPayload），注释原样跟随、行为不变。
// 跨文件改公开名：_mimeByExt -> mimeByExt（bin 内 ApiServer
// 一处调用同步改）；_probePath 只在块内自用、保持私有；
// permsPayload 本就是公开名。依赖 ServiceConfig（config）
// 已在 lib 内。_Gate / ApiServer 本体下一块再搬，main 留 bin。
// 回归：dart analyze bin lib test；dart test（service）对照拆分基线。

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'app_icon.dart';
import 'audio_probe.dart';
import 'config.dart';
import 'drives.dart';
import 'duplicates.dart';
import 'entry.dart';
import 'index_store.dart';
import 'mediary_error.dart';
import 'query.dart';
import 'scanner.dart';
import 'singleton.dart';
import 'stats.dart';
import 'thumb_gen.dart';
import 'web_snap.dart';


/* ------------------------------------------------------------------ */
/* HTTP 接口                                                           */
/* ------------------------------------------------------------------ */

const Map<String, String> mimeByExt = {
  'html': 'text/html; charset=utf-8',
  'htm': 'text/html; charset=utf-8',
  'css': 'text/css; charset=utf-8',
  'js': 'text/javascript; charset=utf-8',
  'mjs': 'text/javascript; charset=utf-8',
  'json': 'application/json; charset=utf-8',
  'md': 'text/markdown; charset=utf-8',
  'markdown': 'text/markdown; charset=utf-8',
  'txt': 'text/plain; charset=utf-8',
  'log': 'text/plain; charset=utf-8',
  'csv': 'text/csv; charset=utf-8',
  'tsv': 'text/tab-separated-values; charset=utf-8',
  'svg': 'image/svg+xml',
  'jfif': 'image/jpeg', 'pjpeg': 'image/jpeg', 'pjp': 'image/jpeg',
  'jfi': 'image/jpeg', 'apng': 'image/apng', 'cur': 'image/x-icon',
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
  'png': 'image/png',
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'gif': 'image/gif',
  'webp': 'image/webp',
  'bmp': 'image/bmp',
  'avif': 'image/avif',
  'ico': 'image/x-icon',
  'mp4': 'video/mp4',
  'm4v': 'video/x-m4v',
  'webm': 'video/webm',
  'mov': 'video/quicktime',
  'ogv': 'video/ogg',
  'mkv': 'video/x-matroska',
  'avi': 'video/x-msvideo',
  'wmv': 'video/x-ms-wmv',
  'flv': 'video/x-flv',
  'asf': 'video/x-ms-asf',
  'mpg': 'video/mpeg',
  'mpeg': 'video/mpeg',
  'mpe': 'video/mpeg',
  'm2ts': 'video/mp2t',
  'mts': 'video/mp2t',
  '3gp': 'video/3gpp',
  '3g2': 'video/3gpp2',
  'f4v': 'video/x-f4v',
  'rm': 'application/vnd.rn-realmedia',
  'rmvb': 'application/vnd.rn-realmedia-vbr',
  'vob': 'video/x-ms-vob',
  'qt': 'video/quicktime',
  'mp3': 'audio/mpeg',
  'wav': 'audio/wav',
  'aiff': 'audio/aiff',
  'aif': 'audio/aiff',
  'oga': 'audio/ogg',
  'wma': 'audio/x-ms-wma',
  'm4a': 'audio/mp4',
  'aac': 'audio/aac',
  'flac': 'audio/flac',
  'ogg': 'audio/ogg',
  'opus': 'audio/opus',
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
  'pdf': 'application/pdf',
  'ttf': 'font/ttf',
  'otf': 'font/otf',
  'woff': 'font/woff',
  'woff2': 'font/woff2',
};

/* ------------------------------------------------------------------ */
/* 磁盘权限审计                                                         */
/* ------------------------------------------------------------------ */

/// 一次真实的「能不能读」探测。
///
/// `existsSync` 只说明路径在，说明不了有权进去：macOS 的 TCC 会让桌面 / 文稿 /
/// 下载变成「看得见、打不开」，Linux 上是普通 EACCES，沙盒化的发行包（Flatpak /
/// Snap）又是另一层。这三种在 Dart 里都表现为 `Directory.list` 抛
/// `FileSystemException`，所以拿「列一条」当探针最准，也最便宜。
Future<Map<String, dynamic>> _probePath(
    String path, String label, String role) async {
  final item = <String, dynamic>{'p': path, 'label': label, 'role': role};
  try {
    // 只取第一条就够判断了，绝不为「列个目录」把几万个入口读进来。
    await Directory(path)
        .list(followLinks: false)
        .take(1)
        .toList()
        .timeout(const Duration(seconds: 3));
    item['exists'] = true;
    item['read'] = true;
    item['status'] = 'ok';
  } on FileSystemException catch (e) {
    final code = e.osError?.errorCode ?? 0;
    // 2 = ENOENT、3 = ESRCH、20 = ENOTDIR：都是「没这个东西」。
    // 其余（1 = EPERM、13 = EACCES …）才是「在，但不让你进」。
    final missing = code == 2 || code == 3 || code == 20;
    item['exists'] = !missing;
    item['read'] = false;
    item['status'] = missing ? 'missing' : 'denied';
    item['code'] = code;
    item['reason'] = e.osError?.message ?? e.message;
  } catch (e) {
    item['exists'] = true;
    item['read'] = false;
    item['status'] = 'error';
    item['reason'] = '$e';
  }
  return item;
}

/// 权限面：扫描范围里的每个根 + 各平台额外会拦一道的目录。
///
/// 这个接口是给应用侧「磁盘权限」面板用的，只做观测，不改任何权限——
/// 真要授权必须由用户点在系统设置里，服务替不了他。
Future<Map<String, dynamic>> permsPayload(ServiceConfig config) async {
  final env = Platform.environment;
  final home = env['HOME'] ?? '';
  final items = <Map<String, dynamic>>[];

  for (final root in config.roots) {
    items.add(await _probePath(root, '存储位置', 'root'));
  }

  final extras = <Map<String, String>>[];
  if (Platform.isMacOS && home.isNotEmpty) {
    for (final e in const {
      'Desktop': '桌面',
      'Documents': '文稿',
      'Downloads': '下载',
      'Pictures': '图片',
      'Movies': '影片',
      'Music': '音乐',
    }.entries) {
      extras.add({'p': '$home/${e.key}', 'label': e.value});
    }
  } else if (Platform.isLinux && home.isNotEmpty) {
    extras.add({'p': home, 'label': '主目录'});
    if (ServiceConfig.safeIsDir('/run/media'))
      extras.add({'p': '/run/media', 'label': '可移动介质'});
  }

  for (final e in extras) {
    final path = e['p']!;
    if (items.any((i) => i['p'] == path)) continue;
    items.add(await _probePath(path, e['label']!, 'extra'));
  }

  var denied = 0;
  for (final i in items) {
    if (i['status'] == 'denied') denied++;
  }

  return {
    'platform': Platform.operatingSystem,
    'home': home,
    // 三道闸：App Sandbox（我们自己关了，但第三方打包可能又打开）、Flatpak、Snap。
    'sandboxed': (env['APP_SANDBOX_CONTAINER_ID'] ?? '').isNotEmpty,
    'flatpak': File('/.flatpak-info').existsSync(),
    'snap': (env['SNAP'] ?? '').isNotEmpty,
    'items': items,
    'denied': denied,
  };
}

// 2027-01-01 爬坡拆分第十二块（api_server 下半）：以下 kSingleton /
// kDefaultPort / kPortSpan / _Gate / ApiServer 自 bin/mediary_service.dart
// 机械搬移，注释原样跟随、行为不变、无改名（_Gate 只在块内自用保持私有，
// kSingleton 与端口常量随块走、main 经 import 用原名）。

/// 单例锁句柄：shutdown 时释放，强杀残留由下次启动回收。
final ServiceSingleton kSingleton = ServiceSingleton(tag: kTag);

const int kDefaultPort = 8790;
const int kPortSpan = 10;

/// 并发闸：图标抽取/网页截图这类重活的上限。2026-12-28 卡死事故：
/// 截图无上限时一屏网页卡同时起几十个无头浏览器，整机 CPU 打满。
class _Gate {
  _Gate(this.max);
  final int max;
  int _live = 0;
  final List<Completer<void>> _waiting = <Completer<void>>[];
  int get waiting => _waiting.length;

  Future<T> run<T>(Future<T> Function() body) async {
    if (_live < max) {
      _live++;
    } else {
      final c = Completer<void>();
      _waiting.add(c);
      await c.future;
    }
    try {
      return await body();
    } finally {
      if (_waiting.isNotEmpty) {
        _waiting.removeAt(0).complete();
      } else {
        _live--;
      }
    }
  }
}

class ApiServer {
  ApiServer(this.store, this.scanner);

  final IndexStore store;
  final Scanner scanner;
  HttpServer? _server;
  int port = 0;

  /// 封面内存缓存：key = 路径+大小+mtime 的摘要。null 值表示「这首歌确实没有
  /// 内嵌封面」，也缓存——否则每次滚动到这首都要再读一遍文件才知道没有。
  final Map<String, AudioCover?> _coverMem = {};

  /// 服务端缩略图生成并发闸：纯 Dart 解码吃 CPU，限 4 路防一屏请求
  /// 把服务事件循环与整机一起冲垮；超出的排队等。
  int _thumbRunning = 0;
  final List<Completer<void>> _thumbWaiters = [];

  Future<void> _thumbAcquire() async {
    if (_thumbRunning < 4) {
      _thumbRunning++;
      return;
    }
    final c = Completer<void>();
    _thumbWaiters.add(c);
    await c.future;
  }

  void _thumbRelease() {
    if (_thumbWaiters.isNotEmpty) {
      _thumbWaiters.removeAt(0).complete();
    } else {
      _thumbRunning--;
    }
  }

  /// 软件图标内存缓存：扩展名 → PNG 字节（null = 本机没有可取的图标）。
  /// 图标只取决于本机装了什么软件，与具体文件无关，所以按扩展名缓存，
  /// 服务重启后重新识别（装/卸软件自然生效）。
  final Map<String, Uint8List?> _appIconMem = {};

  /// 图标/截图在飞去重 + 并发闸：同扩展名/同文件只算一次，
  /// 图标最多 2 路 isolate、截图最多 1 个浏览器进程。
  final Map<String, Future<Uint8List?>> _appIconFlight = {};
  final Map<String, Future<Uint8List?>> _webSnapFlight = {};
  final _Gate _iconGate = _Gate(2);
  final _Gate _snapGate = _Gate(1);

  Future<void> bind() async {
    Object? lastError;
    for (var i = 0; i < kPortSpan; i++) {
      final candidate = kDefaultPort + i;
      try {
        final server = await HttpServer.bind(
            InternetAddress.loopbackIPv4, candidate,
            shared: false);
        _server = server;
        port = candidate;
        server.listen(_handle);
        log('listening · http://127.0.0.1:$port');
        return;
      } on SocketException catch (e) {
        lastError = e;
      }
    }
    throw StateError(
        '无法绑定本地端口 $kDefaultPort–${kDefaultPort + kPortSpan - 1}：$lastError');
  }

  Future<void> close() async {
    await _server?.close(force: true);
  }

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    _cors(res);
    if (req.method == 'OPTIONS') {
      res.statusCode = HttpStatus.noContent;
      await res.close();
      return;
    }

    final path = req.uri.path;
    try {
      switch (path) {
        case '/api/health':
          await _json(res, {
            'tag': kTag,
            'version': kIndexVersion,
            'port': port,
            'platform': Platform.operatingSystem,
            'total': store.total,
            'scanning': scanner.running,
            'paused': scanner.paused,
            'rev': store.rev,
            'roots': scanner.config.roots,
            'generatedAt': store.generatedAt?.toIso8601String(),
          });
          return;
        case '/api/scan':
          await _json(res, store.state.toJson());
          return;
        case '/api/watch':
          await _json(res, {
            'tag': kTag,
            'stale': kStaleDrives.toList(),
            'dirty': kDirtyStats,
            'watchers': {
              for (final e in kWatchStats.entries) e.key: e.value.toJson(),
            },
          });
          return;
        case '/api/drives':
          await _json(res, {
            'tag': kTag,
            'version': kIndexVersion,
            'rev': store.rev,
            'scanning': scanner.running,
            'paused': scanner.paused,
            'scan': store.state.toJson(),
            'drives': [
              for (final r in _driveRoots()) _driveJson(r),
            ],
          });
          return;
        case '/api/scan/start':
          if (req.method != 'POST') {
            await _error(res,
                status: HttpStatus.methodNotAllowed,
                code: kErrorMethodNotAllowed,
                message: '该接口只接受 POST',
                legacy: 'POST only');
            return;
          }
          final d = (req.uri.queryParameters['d'] ?? '').trim().toUpperCase();
          // fail-closed（2026-12-29 P1）：必须指定单块盘，空/非法盘符
          // 直接 400，绝不退化成全部盘。
          if (d.length != 1 ||
              d.codeUnitAt(0) < 0x41 ||
              d.codeUnitAt(0) > 0x5A) {
            await _error(res,
                status: HttpStatus.badRequest,
                code: kErrorBadRequest,
                message: '必须指定要索引的盘',
                legacy: 'drive required',
                extra: {'accepted': false});
            return;
          }
          kStaleDrives.remove(d);
          final queued = scanner.requestScan(drives: [d], kind: 'manual');
          await _json(res, {
            'accepted': true,
            'scanning': scanner.running,
            'queued': queued,
            'drive': d,
          });
          return;
        case '/api/backfill/prioritize':
          // 界面报可见区路径，补算队列提到最前（与缩略图同一优先级口径）。
          if (req.method != 'POST') {
            await _error(res,
                status: HttpStatus.methodNotAllowed,
                code: kErrorMethodNotAllowed,
                message: '该接口只接受 POST',
                legacy: 'POST only');
            return;
          }
          try {
            final body = await utf8.decoder.bind(req).join();
            final decoded = jsonDecode(body);
            final paths = decoded is Map && decoded['paths'] is List
                ? [for (final e in decoded['paths'] as List) '$e']
                : <String>[];
            scanner.prioritizeBackfill(paths);
          } catch (_) {}
          await _json(res, {
            'ok': true,
            'backfillPending': store.state.backfillPending,
          });
          return;
        case '/api/scan/cancel':
          scanner.cancel();
          await _json(res, {'ok': true, 'scanning': scanner.running});
          return;
        case '/api/pause':
          scanner.pause();
          await _json(res, {'ok': true, 'paused': scanner.paused});
          return;
        case '/api/resume':
          scanner.resume();
          await _json(res, {'ok': true, 'paused': scanner.paused});
          return;
        case '/api/shutdown':
          // 退出应用顺手关服务（自制标题栏实验）：先回话再退出，
          // 给索引落盘留一拍，不直接 exit 砍在写一半的缓存上。
          if (req.method != 'POST') {
            await _error(res,
                status: HttpStatus.methodNotAllowed,
                code: kErrorMethodNotAllowed,
                message: '该接口只接受 POST',
                legacy: 'POST only');
            return;
          }
          await _json(res, {'ok': true});
          Timer(const Duration(milliseconds: 200), () async {
            await scanner.saveCache();
            kSingleton.release();
            exit(0);
          });
          return;
        case '/api/index':
          await _index(req, res);
          return;
        case '/api/rescan':
          if (req.method != 'POST') {
            await _error(res,
                status: HttpStatus.methodNotAllowed,
                code: kErrorMethodNotAllowed,
                message: '该接口只接受 POST',
                legacy: 'POST only');
            return;
          }
          // 同 scan/start：必须指定单块盘，不许无参全盘。
          final d = (req.uri.queryParameters['d'] ?? '').trim().toUpperCase();
          if (d.length != 1 ||
              d.codeUnitAt(0) < 0x41 ||
              d.codeUnitAt(0) > 0x5A) {
            await _error(res,
                status: HttpStatus.badRequest,
                code: kErrorBadRequest,
                message: '必须指定要索引的盘',
                legacy: 'drive required',
                extra: {'accepted': false});
            return;
          }
          final queued = scanner.requestScan(drives: [d], kind: 'manual');
          await _json(res, {
            'accepted': true,
            'scanning': scanner.running,
            'queued': queued,
            'drive': d,
          });
          return;
        case '/api/dups':
          await _json(res, await duplicatePayloadAsync(store));
          return;
        case '/api/excludes':
          await _json(res, {
            'autoExclude': scanner.config.autoExcludes.toList()..sort(),
          });
          return;
        case '/api/excludes/remove':
          if (req.method != 'POST') {
            await _error(res,
                status: HttpStatus.methodNotAllowed,
                code: kErrorMethodNotAllowed,
                message: '该接口只接受 POST',
                legacy: 'POST only');
            return;
          }
          final p = (req.uri.queryParameters['p'] ?? '')
              .replaceAll('\\', '/')
              .toLowerCase();
          final removed = scanner.config.autoExcludes.remove(p);
          if (removed) scanner.config.saveAutoExcludes();
          await _json(res, {'ok': removed});
          return;
        case '/api/perms':
          await _json(res, await permsPayload(scanner.config));
          return;
        case '/api/file':
          await _file(req, res);
          return;
        case '/api/patch':
          await _patch(req, res);
          return;
        case '/api/cover':
          await _cover(req, res);
          return;
        case '/api/appicon':
          await _appIcon(req, res);
          return;
        case '/api/websnap':
          await _webSnap(req, res);
          return;
        case '/api/wave':
          await _wave(req, res);
          return;
        case '/api/thumb':
          await _thumb(req, res);
          return;
        default:
          await _error(res,
              status: HttpStatus.notFound,
              code: kErrorUnknown,
              message: '接口不存在',
              legacy: 'not found',
              details: {'reason': 'route_not_found'});
          return;
      }
    } catch (e) {
      try {
        await _error(res,
            status: HttpStatus.internalServerError,
            code: kErrorUnknown,
            message: '索引服务内部错误',
            legacy: '$e',
            retryable: true);
      } catch (_) {
        await res.close();
      }
    }
  }

  /// 该报哪些盘：配置里的根 + 此刻在线的盘符 + 索引里出现过的盘。
  ///
  /// 三份都要有：配置只覆盖「服务启动那一刻在线」的盘（后来插上的 U 盘不在
  /// 里面）；索引里的盘可能已经拔了，但界面要把它显示成**离线**而不是让它
  /// 凭空消失。
  List<String> _driveRoots() {
    final out = <String>{...scanner.config.roots};
    if (Platform.isWindows) {
      for (var c = 0x43; c <= 0x5A; c++) {
        final d = String.fromCharCode(c);
        if (driveOnline(d)) out.add('$d:/');
      }
    }
    for (final e in store.entries.values) {
      final d = driveKeyOf(e.path);
      if (d != '/') out.add('$d:/');
    }
    return out.toList()..sort();
  }

  /// 一个盘的现状：在线 / 已索引多少 / 上次索引时间 / 是否还没索引过。
  /// 「没索引过」和「索引了 0 个」是两件事，必须分开报，否则界面无法区分
  /// 「这个盘是空的」和「这个盘还没扫过」。
  Map<String, Object?> _driveJson(String root) {
    final d = driveKeyOf(root);
    final online = driveOnline(d);
    final at = store.driveScanAt[d];
    return {
      'd': d,
      'path': root,
      'online': online,
      'indexed': store.countOfDrive(d),
      'scannedAt': at?.toIso8601String(),
      'stale': kStaleDrives.contains(d),
      'scanning': scanner.running && store.state.drive == d,
      // 卷类型 / 卷标：界面用它把「本机磁盘 / U 盘 / 映射网络盘」分开，
      // 而不是把所有盘符都画成同一个图标。
      //
      // 只对在线盘问：拔掉的盘 / 空光驱去查卷信息会卡在系统调用上，
      // 而 `/api/drives` 是每 12 秒都要回的轻量接口。
      'type': online ? volumeTypeOf(d) : 'unknown',
      'label': online ? volumeLabelOf(d) : '',
    };
  }

  Future<void> _index(HttpRequest req, HttpResponse res) async {
    final limitRaw = req.uri.queryParameters['limit'];
    final offsetRaw = req.uri.queryParameters['offset'];

    final limit = int.tryParse(limitRaw ?? '') ?? 0;
    final offset = int.tryParse(offsetRaw ?? '') ?? 0;

    // 从缓存好的时间倒序列表过滤，不再每次请求对二十万条重新排序。
    // 查询交给 IndexQuery：自由词走 contains，`w>2560` / `竖` / `暖` / `year:2019`
    // / `dup` 这些走索引里的像素与 EXIF 字段——这才是「能搜出来」的部分。
    final query = IndexQuery.parse(req.uri.queryParameters['q'] ?? '');
    final dupPaths =
        query.tokens.any((t) => t == 'dup' || t == '重复' || t == '重复图片')
            ? await dupPathSet(store)
            : null;
    final Iterable<Entry> rows = query.isEmpty
        ? store.sortedByModified
        : store.sortedByModified
            .where((e) => query.matches(e, dupPaths: dupPaths));
    final total = rows.length;
    final slice = limit > 0 ? rows.skip(offset).take(limit) : rows.skip(offset);

    await _json(res, {
      'tag': kTag,
      'version': kIndexVersion,
      'generatedAt': store.generatedAt?.toIso8601String(),
      'total': total,
      'indexTotal': store.total,
      'offset': offset,
      'scanning': scanner.running,
      'scan': store.state.toJson(),
      'files': slice.map((e) => e.toJson()).toList(growable: false),
    });
  }

  /// 内嵌专辑封面：`GET /api/cover?p=<path>`。
  ///
  /// 为什么不做进索引：封面是二进制，塞进 20 万条的索引 JSON 会把缓存撑成几百 MB，
  /// 而且扫描期每首歌都要读整文件。这里按需取、取完落盘（`.covers/<摘要>.bin`），
  /// 之后就是一次文件读取；没有封面的也记一个 `.none` 标记，免得反复解析。
  Future<void> _cover(HttpRequest req, HttpResponse res) async {
    final raw = req.uri.queryParameters['p'];
    if (raw == null || raw.isEmpty) {
      await _error(res,
          status: HttpStatus.badRequest,
          code: kErrorBadRequest,
          message: '缺少文件路径参数',
          legacy: 'missing p');
      return;
    }
    final path = raw.replaceAll('\\', '/');
    if (!store.entries.containsKey(path)) {
      await _error(res,
          status: HttpStatus.forbidden,
          code: kErrorPermissionDenied,
          message: '该文件不在索引中',
          legacy: 'not indexed',
          details: {'reason': 'not_indexed'});
      return;
    }
    final file = File(path);
    if (!file.existsSync()) {
      await _error(res,
          status: HttpStatus.notFound,
          code: kErrorFileMissing,
          message: '文件已不存在',
          legacy: 'file missing');
      return;
    }

    final stat = file.statSync();
    final key =
        _coverKey(path, stat.size, stat.modified.millisecondsSinceEpoch);
    final dir = Directory(_coverDir());
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final sep = Platform.pathSeparator;
    final img = File('${dir.path}$sep$key.bin');
    final typeFile = File('${dir.path}$sep$key.type');
    final none = File('${dir.path}$sep$key.none');

    Uint8List? bytes;
    var mime = 'image/jpeg';
    if (img.existsSync()) {
      bytes = img.readAsBytesSync();
      if (typeFile.existsSync()) {
        final t = typeFile.readAsStringSync().trim();
        if (t.isNotEmpty) mime = t;
      }
    } else if (none.existsSync()) {
      res.statusCode = HttpStatus.noContent;
      await res.close();
      return;
    } else if (_coverMem.containsKey(key)) {
      final c = _coverMem[key];
      if (c == null) {
        res.statusCode = HttpStatus.noContent;
        await res.close();
        return;
      }
      bytes = c.bytes;
      mime = c.mime;
    } else {
      // 读整文件 + 解标签：放到 isolate，别堵住事件循环（索引接口还要回话）。
      final size = stat.size;
      final got = await Isolate.run(() => probeCoverSync(path, size: size));
      if (_coverMem.length > 400) _coverMem.clear();
      _coverMem[key] = got;
      if (got == null) {
        try {
          none.writeAsStringSync('');
        } catch (_) {}
        res.statusCode = HttpStatus.noContent;
        await res.close();
        return;
      }
      try {
        img.writeAsBytesSync(got.bytes, flush: true);
        typeFile.writeAsStringSync(got.mime);
      } catch (_) {}
      bytes = got.bytes;
      mime = got.mime;
    }

    res.headers
      ..set('Content-Type', mime)
      ..set('Cache-Control', 'public, max-age=604800')
      ..set(HttpHeaders.contentLengthHeader, '${bytes.length}');
    res.add(bytes);
    await res.close();
  }

  /// 服务端缩略图：`GET /api/thumb?p=<path>&w=360`。
  ///
  /// 应用直读不到文件（权限受限）或多端共享时用：服务本地读原图、
  /// isolate 里解码缩放、成品落 `.thumbs/` 共享磁盘缓存，应用只收
  /// 几十 KB JPEG，不再整文件搬运。与 /api/file 同一条安全边界：
  /// 只服务索引里登记过的路径。204 = 生成不出，应用退回冷解码。
  Future<void> _thumb(HttpRequest req, HttpResponse res) async {
    final raw = req.uri.queryParameters['p'];
    if (raw == null || raw.isEmpty) {
      await _error(res,
          status: HttpStatus.badRequest,
          code: kErrorBadRequest,
          message: '缺少文件路径参数',
          legacy: 'missing p');
      return;
    }
    final path = raw.replaceAll('\\', '/');
    if (!store.entries.containsKey(path)) {
      await _error(res,
          status: HttpStatus.forbidden,
          code: kErrorPermissionDenied,
          message: '该文件不在索引中',
          legacy: 'not indexed',
          details: {'reason': 'not_indexed'});
      return;
    }
    final file = File(path);
    if (!file.existsSync()) {
      await _error(res,
          status: HttpStatus.notFound,
          code: kErrorFileMissing,
          message: '文件已不存在',
          legacy: 'file missing');
      return;
    }
    final w = (int.tryParse(req.uri.queryParameters['w'] ?? '') ?? 360)
        .clamp(64, 720);
    final stat = file.statSync();
    final key =
        '${_coverKey(path, stat.size, stat.modified.millisecondsSinceEpoch)}-$w';
    final dir = Directory(_thumbDir());
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final sep = Platform.pathSeparator;
    final cached = File('${dir.path}$sep$key.jpg');
    final none = File('${dir.path}$sep$key.none');
    Uint8List? bytes;
    if (cached.existsSync()) {
      bytes = cached.readAsBytesSync();
    } else if (none.existsSync()) {
      res.statusCode = HttpStatus.noContent;
      await res.close();
      return;
    } else {
      await _thumbAcquire();
      try {
        bytes = await Isolate.run(() => makeThumbSync(path, w));
      } finally {
        _thumbRelease();
      }
      if (bytes == null || bytes.isEmpty) {
        try {
          none.writeAsStringSync('');
        } catch (_) {}
        res.statusCode = HttpStatus.noContent;
        await res.close();
        return;
      }
      try {
        cached.writeAsBytesSync(bytes, flush: true);
      } catch (_) {}
    }
    res.headers
      ..set('Content-Type', 'image/jpeg')
      ..set('Cache-Control', 'public, max-age=604800')
      ..set(HttpHeaders.contentLengthHeader, '${bytes.length}');
    res.add(bytes);
    await res.close();
  }

  static String _thumbDir() {
    final dir = File(Platform.script.toFilePath()).parent.parent.path;
    return '$dir${Platform.pathSeparator}.thumbs';
  }

  /// 影幕高密波形：`GET /api/wave?p=<path>&segs=1024`（2026-12-28）。
  ///
  /// 索引期包络只有 32 段，影幕打开时按需高密解析（WAV 解 PCM、其它借
  /// 本机 ffmpeg），结果落 `.waves/` 缓存；解析在 isolate 里跑，不堵事件
  /// 循环。204 = 解析不出（无 ffmpeg/坏文件），影幕退回索引包络，不重试风暴。
  Future<void> _wave(HttpRequest req, HttpResponse res) async {
    final raw = req.uri.queryParameters['p'];
    if (raw == null || raw.isEmpty) {
      await _error(res,
          status: HttpStatus.badRequest,
          code: kErrorBadRequest,
          message: '缺少文件路径参数',
          legacy: 'missing p');
      return;
    }
    final path = raw.replaceAll('\\', '/');
    if (!store.entries.containsKey(path)) {
      await _error(res,
          status: HttpStatus.forbidden,
          code: kErrorPermissionDenied,
          message: '该文件不在索引中',
          legacy: 'not indexed',
          details: {'reason': 'not_indexed'});
      return;
    }
    final file = File(path);
    if (!file.existsSync()) {
      await _error(res,
          status: HttpStatus.notFound,
          code: kErrorFileMissing,
          message: '文件已不存在',
          legacy: 'file missing');
      return;
    }
    final segs = (int.tryParse(req.uri.queryParameters['segs'] ?? '') ?? 1024)
        .clamp(64, 4096);
    final stat = file.statSync();
    // v2：0.02 秒窗细采样。旧缓存是 0.1 秒窗拉伸的假细，必须失效；
    // .none 负缓存只认 24 小时，ffmpeg 后装/服务换新后能自愈。
    final key =
        '${_coverKey(path, stat.size, stat.modified.millisecondsSinceEpoch)}-$segs-v2';
    final sep = Platform.pathSeparator;
    final dir = Directory(
        '${File(Platform.script.toFilePath()).parent.parent.path}$sep.waves');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final cache = File('${dir.path}$sep$key.json');
    final none = File('${dir.path}$sep$key.none');
    if (cache.existsSync()) {
      res.headers.set('Content-Type', 'application/json; charset=utf-8');
      res.add(cache.readAsBytesSync());
      await res.close();
      return;
    }
    if (none.existsSync() &&
        DateTime.now().difference(none.statSync().modified) <
            const Duration(hours: 24)) {
      res.statusCode = HttpStatus.noContent;
      await res.close();
      return;
    }
    final peaks = await Isolate.run(() => probeWavePeaks(path, segs: segs));
    if (peaks == null || peaks.isEmpty) {
      try {
        none.writeAsStringSync('');
      } catch (_) {}
      res.statusCode = HttpStatus.noContent;
      await res.close();
      return;
    }
    final body = jsonEncode({
      'segs': peaks.length,
      'peaks': [for (final v in peaks) double.parse(v.toStringAsFixed(3))],
    });
    try {
      cache.writeAsStringSync(body);
    } catch (_) {}
    res.headers.set('Content-Type', 'application/json; charset=utf-8');
    res.write(body);
    await res.close();
  }

  /// 软件图标：`GET /api/appicon?ext=psd`（缩略图规则第二档）。
  ///
  /// 只收扩展名、不收路径：图标取决于本机装了什么软件，与具体文件无关。
  /// 取不到回 204——「本机没有可取的图标」是结论，前端据此画类型字形，
  /// 不反复重试。识别逻辑见 `lib/app_icon.dart`。
  Future<void> _appIcon(HttpRequest req, HttpResponse res) async {
    final ext = (req.uri.queryParameters['ext'] ?? '').toLowerCase();
    if (!RegExp(r'^[a-z0-9]{1,12}$').hasMatch(ext)) {
      await _error(res,
          status: HttpStatus.badRequest,
          code: kErrorUnsupportedFormat,
          message: '不支持的文件格式',
          legacy: 'bad ext');
      return;
    }
    Uint8List? bytes;
    if (_appIconMem.containsKey(ext)) {
      bytes = _appIconMem[ext];
    } else {
      // 注册表 + 图标抽取是同步 FFI，挪到 isolate，别堵索引接口；
      // 同扩展名在飞只算一次，最多 2 路并发。
      bytes = await _appIconFlight.putIfAbsent(ext, () async {
        try {
          final got =
              await _iconGate.run(() => Isolate.run(() => appIconPng(ext)));
          _appIconMem[ext] = got;
          return got;
        } finally {
          _appIconFlight.remove(ext);
        }
      });
    }
    if (bytes == null || bytes.isEmpty) {
      res.statusCode = HttpStatus.noContent;
      await res.close();
      return;
    }
    res.headers
      ..set('Content-Type', 'image/png')
      ..set('Cache-Control', 'public, max-age=604800')
      ..set(HttpHeaders.contentLengthHeader, '${bytes.length}');
    res.add(bytes);
    await res.close();
  }

  /// 网页截图：`GET /api/websnap?p=<path>`（缩略图规则第一档，网页文件）。
  ///
  /// 不内置浏览器：借本机已装浏览器无头截图。只服务索引内文件；
  /// .url/.webloc 先解析目标 URL，本地 html 直接截文件。
  /// 结果落盘 `.websnaps/`，失败记 `.none` 不反复起浏览器进程。
  Future<void> _webSnap(HttpRequest req, HttpResponse res) async {
    final raw = req.uri.queryParameters['p'];
    if (raw == null || raw.isEmpty) {
      await _error(res,
          status: HttpStatus.badRequest,
          code: kErrorBadRequest,
          message: '缺少文件路径参数',
          legacy: 'missing p');
      return;
    }
    final path = raw.replaceAll('\\', '/');
    if (!store.entries.containsKey(path)) {
      await _error(res,
          status: HttpStatus.forbidden,
          code: kErrorPermissionDenied,
          message: '该文件不在索引中',
          legacy: 'not indexed',
          details: {'reason': 'not_indexed'});
      return;
    }
    final file = File(path);
    if (!file.existsSync()) {
      await _error(res,
          status: HttpStatus.notFound,
          code: kErrorFileMissing,
          message: '文件已不存在',
          legacy: 'file missing');
      return;
    }
    final stat = file.statSync();
    final key =
        _coverKey(path, stat.size, stat.modified.millisecondsSinceEpoch);
    final dir = Directory(
        '${File(Platform.script.toFilePath()).parent.parent.path}${Platform.pathSeparator}.websnaps');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final sep = Platform.pathSeparator;
    final img = File('${dir.path}$sep$key.png');
    final none = File('${dir.path}$sep$key.none');
    Uint8List? bytes;
    if (img.existsSync()) {
      bytes = img.readAsBytesSync();
    } else if (none.existsSync()) {
      res.statusCode = HttpStatus.noContent;
      await res.close();
      return;
    } else {
      final ext = path.split('.').last.toLowerCase();
      String? target;
      var isLocal = false;
      if (ext == 'html' || ext == 'htm') {
        target = path;
        isLocal = true;
      } else if (ext == 'url' || ext == 'webloc') {
        final head = await file
            .openRead(0, 65536)
            .fold<BytesBuilder>(BytesBuilder(), (b, chunk) => b..add(chunk));
        target = parseWebShortcut(ext, head.toBytes());
      }
      if (target == null) {
        bytes = null;
      } else if (!_webSnapFlight.containsKey(key) && _snapGate.waiting >= 4) {
        // 排队已满：回 503 让前端负缓存一阵再试，不写 .none
        // （不是截不到，是现在太忙），更不新起浏览器进程。
        res.statusCode = HttpStatus.serviceUnavailable;
        await res.close();
        return;
      } else {
        // 同文件在飞只截一次；全局最多 1 个无头浏览器。
        bytes = await _webSnapFlight.putIfAbsent(key, () async {
          try {
            return await _snapGate
                .run(() => snapWebPage(target!, isLocalFile: isLocal));
          } finally {
            _webSnapFlight.remove(key);
          }
        });
      }
      try {
        if (bytes != null) {
          img.writeAsBytesSync(bytes, flush: true);
        } else {
          none.writeAsStringSync('');
        }
      } catch (_) {}
    }
    if (bytes == null || bytes.isEmpty) {
      res.statusCode = HttpStatus.noContent;
      await res.close();
      return;
    }
    res.headers
      ..set('Content-Type', 'image/png')
      ..set('Cache-Control', 'public, max-age=604800')
      ..set(HttpHeaders.contentLengthHeader, '${bytes.length}');
    res.add(bytes);
    await res.close();
  }

  /// 封面缓存目录：跟 config.json 放一起（service 目录下的 `.covers`）。
  static String _coverDir() {
    final dir = File(Platform.script.toFilePath()).parent.parent.path;
    return '$dir${Platform.pathSeparator}.covers';
  }

  /// FNV-1a 64 位摘要。Dart 的 `String.hashCode` 不保证跨版本稳定，
  /// 缓存文件名必须自己能复算，所以手算。
  static String _coverKey(String path, int size, int mtimeMs) {
    const int offset = 0xcbf29ce484222325;
    const int prime = 0x100000001b3;
    var h = offset;
    void mix(String s) {
      for (final c in s.codeUnits) {
        h ^= c;
        h = (h * prime) & 0xFFFFFFFFFFFFFFFF;
      }
    }

    mix(path);
    mix('|$size|$mtimeMs');
    // Dart 的 int 是有符号 64 位，混到最后会变成负数；直接 toRadixString(16)
    // 会得到 "-1ab…" 这种带符号的文件名。走 BigInt 取无符号位再转，稳定 16 位小写。
    return BigInt.from(h).toUnsigned(64).toRadixString(16).padLeft(16, '0');
  }

  /// 单条重探 + 索引回写：`POST /api/patch?p=<path>&full=1`。
  ///
  /// 为什么需要这个接口：元数据是 exiftool 直接写进文件的，索引里存的
  /// 拍摄时间、相机、体积、音频标签不会自己跟着变。没有回写这一步，用户
  /// 改完拍摄时间，时间轴还是按旧值排——功能看起来"写了没生效"。
  ///
  /// 为什么不做成"写元数据顺带重扫整个盘"：一次全量重扫 18 万个文件要十几
  /// 分钟，为了改一张照片的标题付这个代价不可接受。这里只重读一个文件。
  ///
  /// `full=1` 会重新解码像素算 dHash。默认不重算：写元数据不动像素，
  /// 重算出来的值必然一样，却是整条链路里唯一真正耗时的一步。
  Future<void> _patch(HttpRequest req, HttpResponse res) async {
    if (req.method != 'POST') {
      await _error(res,
          status: HttpStatus.methodNotAllowed,
          code: kErrorMethodNotAllowed,
          message: '该接口只接受 POST',
          legacy: 'POST only',
          extra: {'ok': false});
      return;
    }
    final raw = req.uri.queryParameters['p'];
    if (raw == null || raw.isEmpty) {
      await _error(res,
          status: HttpStatus.badRequest,
          code: kErrorBadRequest,
          message: '缺少文件路径参数',
          legacy: 'missing p',
          extra: {'ok': false});
      return;
    }
    final path = raw.replaceAll('\\', '/');
    // 与 /api/file 同一条边界：只处理索引里登记过的路径，不接受任意路径。
    if (!store.entries.containsKey(path)) {
      await _error(res,
          status: HttpStatus.forbidden,
          code: kErrorPermissionDenied,
          message: '该文件不在索引中',
          legacy: 'not indexed',
          details: {'reason': 'not_indexed'},
          extra: {'ok': false});
      return;
    }
    final full = (req.uri.queryParameters['full'] ?? '') == '1';
    final next = await scanner.reprobe(path, reusePixel: !full);
    if (next == null) {
      // 文件不在了：从索引里摘掉，别留一条指向空文件的记录。
      store.remove(path);
      scanner.saveCacheSoon();
      await _error(res,
          status: HttpStatus.notFound,
          code: kErrorFileMissing,
          message: '文件已不存在',
          legacy: 'file missing',
          extra: {'ok': false, 'removed': true});
      return;
    }
    store.put(next);
    scanner.saveCacheSoon();
    await _json(res, {
      'ok': true,
      'pixelReused': !full,
      'entry': next.toJson(),
    });
  }

  Future<void> _file(HttpRequest req, HttpResponse res) async {
    final raw = req.uri.queryParameters['p'];
    if (raw == null || raw.isEmpty) {
      await _error(res,
          status: HttpStatus.badRequest,
          code: kErrorBadRequest,
          message: '缺少文件路径参数',
          legacy: 'missing p');
      return;
    }
    final path = raw.replaceAll('\\', '/');
    // 安全边界：只服务索引里登记过的文件，拒绝任意路径读取。
    if (!store.entries.containsKey(path)) {
      await _error(res,
          status: HttpStatus.forbidden,
          code: kErrorPermissionDenied,
          message: '该文件不在索引中',
          legacy: 'not indexed',
          details: {'reason': 'not_indexed'});
      return;
    }
    final file = File(path);
    if (!file.existsSync()) {
      await _error(res,
          status: HttpStatus.notFound,
          code: kErrorFileMissing,
          message: '文件已不存在',
          legacy: 'file missing');
      return;
    }

    final length = file.lengthSync();
    final ext = path.split('.').last.toLowerCase();
    var contentType = mimeByExt[ext] ?? 'application/octet-stream';
    res.headers
      ..set('Content-Type', contentType)
      ..set('Accept-Ranges', 'bytes')
      ..set('Cache-Control', 'no-cache');

    final range = req.headers.value(HttpHeaders.rangeHeader);
    if (range != null && range.startsWith('bytes=')) {
      final spec = range.substring(6).split(',').first.trim();
      final dash = spec.indexOf('-');
      if (dash >= 0) {
        final startRaw = spec.substring(0, dash);
        final endRaw = spec.substring(dash + 1);
        var start = int.tryParse(startRaw);
        var end = int.tryParse(endRaw);
        if (start == null && end != null) {
          // 后缀范围：最后 N 字节
          start = length - end;
          end = length - 1;
        }
        start ??= 0;
        end = (end == null || end >= length) ? length - 1 : end;
        if (start < 0) start = 0;
        if (start > end || start >= length) {
          res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          res.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$length');
          await res.close();
          return;
        }
        res.statusCode = HttpStatus.partialContent;
        res.headers
          ..set(HttpHeaders.contentRangeHeader, 'bytes $start-$end/$length')
          ..set(HttpHeaders.contentLengthHeader, '${end - start + 1}');
        await res.addStream(file.openRead(start, end + 1));
        await res.close();
        return;
      }
    }

    res.headers.set(HttpHeaders.contentLengthHeader, '$length');
    await res.addStream(file.openRead());
    await res.close();
  }

  void _cors(HttpResponse res) {
    res.headers
      ..set('Access-Control-Allow-Origin', '*')
      ..set('Access-Control-Allow-Methods', 'GET, POST, OPTIONS')
      ..set('Access-Control-Allow-Headers', 'Content-Type, Range')
      ..set('Access-Control-Expose-Headers',
          'Content-Range, Content-Length, Accept-Ranges');
  }

  Future<void> _json(HttpResponse res, Object? payload) async {
    final bytes = utf8.encode(jsonEncode(payload));
    res.headers
      ..set('Content-Type', 'application/json; charset=utf-8')
      ..set(HttpHeaders.contentLengthHeader, '${bytes.length}');
    res.add(bytes);
    await res.close();
  }

  /// 结构化错误响应（0.4 迁移，2027-01-01）：形状与客户端
  /// `MediaryError.toJson()` 同构 `{code, message, retryable, details}`，
  /// 另保留旧 `error` 字符串字段兼容旧客户端（信息只加不减）。
  /// [legacy] 是旧口径的英文短串，原样保留；[message] 是给人看的中文。
  Future<void> _error(
    HttpResponse res, {
    required int status,
    required String code,
    required String message,
    required String legacy,
    bool retryable = false,
    Map<String, Object?> details = const {},
    Map<String, Object?> extra = const {},
  }) async {
    res.statusCode = status;
    await _json(res, {
      ...extra,
      'error': legacy,
      'code': code,
      'message': message,
      'retryable': retryable,
      if (details.isNotEmpty) 'details': details,
    });
  }
}
