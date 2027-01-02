// MED-IARY CONTRACT
// 职责：桌面实现：dart:io。
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 桌面实现：`dart:io`。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'types.dart';

class _IoPickedFile implements PickedFile {
  _IoPickedFile(this._file, {required this.name, required this.relativePath, required this.size, required this.lastModified});

  final File _file;

  @override
  final String name;

  @override
  final String relativePath;

  @override
  final int size;

  @override
  final DateTime lastModified;

  @override
  Future<Uint8List> readBytes() => _file.readAsBytes();
}

String _baseName(String path) {
  final normalized = path.replaceAll('\\', '/');
  final parts = normalized.split('/').where((s) => s.isNotEmpty).toList();
  return parts.isEmpty ? path : parts.last;
}

/// 启动参数里那个「要打开的文件」。
///
/// 资源管理器「打开方式 / 双击」传进来的只有一个路径，形状不固定：可能带引号、
/// 可能是相对路径、也可能 8.3 短名。这里只做一件事：挑出第一个**真实存在的
/// 文件**并转成绝对路径；其余参数（`--xxx` 开关、空串）一律跳过。挑不出来就
/// 返回 null，走普通启动。
String? startupFileFromArgs(List<String> args) {
  for (final raw in args) {
    var path = raw.trim();
    if (path.length >= 2 && path.startsWith('"') && path.endsWith('"')) {
      path = path.substring(1, path.length - 1);
    }
    if (path.isEmpty || path.startsWith('-')) continue;
    try {
      if (!File(path).existsSync()) continue;
      return File(path).absolute.path;
    } catch (_) {
      continue;
    }
  }
  return null;
}

/// 把一个磁盘路径包成 [PickedFile]，让预览能直接读字节。
///
/// 用途只有一个：从系统「打开方式」进来、但这个文件还没进索引（刚下载完 /
/// 在没扫过的盘上）。预览的字节读取本来就有两条来源，`file` 是其中不依赖
/// 索引服务的那条；视频 / PDF 走 `absPath` 直接交给解码器，也不需要索引。
Future<PickedFile?> localFileAt(String path) async {
  try {
    final f = File(path);
    final stat = await f.stat();
    if (stat.type != FileSystemEntityType.file) return null;
    return _IoPickedFile(
      f,
      name: _baseName(path),
      relativePath: path.replaceAll('\\', '/'),
      size: stat.size,
      lastModified: stat.modified,
    );
  } catch (_) {
    return null;
  }
}

/// 路径上的原文件还在不在（异步 stat，不占主线程）。队列/影幕打开前用：
/// 索引里有记录不等于文件还在，删了/移动了必须走丢失异常态。
Future<bool> localFileExists(String path) async {
  try { return await File(path).exists(); } catch (_) { return false; }
}

/// 按偏移读一段文件字节（探容器头/尾用，不整份读进内存）。
/// 失败/越界返回 null 或截短的一段，调用方按「探不出」处理。
Future<Uint8List?> readFileRange(String path, int offset, int length) async {
  RandomAccessFile? raf;
  try {
    raf = await File(path).open();
    final size = await raf.length();
    if (offset < 0 || offset >= size || length <= 0) return null;
    await raf.setPosition(offset);
    final want = length > size - offset ? size - offset : length;
    return await raf.read(want);
  } catch (_) {
    return null;
  } finally {
    await raf?.close();
  }
}

/// 桌面直读本地文件字节（缩略图冷解码用）：文件就在本机，绕开索引
/// 服务的 HTTP 整文件搬运——服务单进程不该是缩略图吞吐上限。
/// [maxBytes] 只读前缀；失败返回 null，调用方退回索引服务。
/// 逻辑核数：并发档位按核数定，不写死。
int get cpuCount => Platform.numberOfProcessors;

Future<Uint8List?> readLocalBytes(String path, {int? maxBytes}) async {
  try {
    final file = File(path);
    if (maxBytes == null) return await file.readAsBytes();
    final builder = BytesBuilder(copy: false);
    await for (final chunk in file.openRead(0, maxBytes)) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  } catch (_) {
    return null;
  }
}

/// 桌面播放直读原文件路径交给 libmpv，不绕索引服务 HTTP：
/// 服务没起/没缓存时，顺路径照样播得到原文件。
String? directMediaSource(String absPath) => absPath;

String? objectUrlFor(Uint8List bytes, String mime) => null;

void revokeObjectUrl(String url) {}

/// 读「主文件的同目录资源」：OBJ 的 `.mtl`、`.mtl` 里 `map_Kd` 指的贴图。
///
/// 为什么不走本地索引服务：`/api/file` 只服务**索引里登记过**的路径（安全边界），
/// 而 `.mtl` 这类副产品本来就不入库，问它永远是 403。桌面端这里直接按路径读，
/// 并且只允许同目录下的相对文件名（不含 `..`、不以分隔符开头），避免把「预览
/// 一个模型」变成「任意文件读取」。
Future<Uint8List?> readSiblingBytes(String absPath, String ref,
    {int maxBytes = 8 * 1024 * 1024}) async {
  final clean = ref.replaceAll('\\', '/');
  if (clean.isEmpty || clean.contains('..') || clean.startsWith('/')) return null;
  final cut = math.max(absPath.lastIndexOf('\\'), absPath.lastIndexOf('/'));
  if (cut <= 0) return null;
  try {
    final f = File('${absPath.substring(0, cut + 1)}'
        '${clean.replaceAll('/', Platform.pathSeparator)}');
    if (!f.existsSync()) return null;
    final len = f.lengthSync();
    if (len > maxBytes) return null;
    return await f.readAsBytes();
  } catch (_) {
    return null;
  }
}

Future<Uint8List?> inflateRaw(Uint8List compressed) async {
  try {
    final raw = ZLibDecoder(raw: true).convert(compressed);
    return Uint8List.fromList(raw);
  } catch (_) {
    return null;
  }
}

/// 桌面端给"把这条路走不通"的诊断留一个可读的字符串。
String describePlatform() => '${Platform.operatingSystem} ${Platform.operatingSystemVersion}';

/// 供外部（预览层）判断字节来源是否可以直接交给 `Image.file`。
String? localPathOf(PickedFile file) => file.relativePath;

/// 只是为了让 `dart:convert` 的 utf8 在本文件里有稳定引用（历史实现的痕迹）。
String decodeUtf8(List<int> bytes) => utf8.decode(bytes, allowMalformed: true);