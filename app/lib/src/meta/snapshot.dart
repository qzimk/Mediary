// MED-IARY CONTRACT
// 职责：段级快照：写之前把元数据区抄下来，撤销时把它换回去。
// 边界：只修改本文件职责内逻辑；跨文件行为变化须同步调用方、实现与测试。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 段级快照：写之前把元数据区抄下来，撤销时把它换回去。
///
/// 这里刻意不记「字段原值」，只记**原始字节**。区别在于：记原值只能还原我们
/// 认识的字段，一遇到厂商私有段、内嵌缩略图、别人写的 XMP 就丢了；记字节则
/// 与「谁写的、写了什么」无关，还原之后文件的这一段和写入前逐字节一致。
///
/// 布局：
///   `<root>/<id>/manifest.json`   这一份快照的元信息
///   `<root>/<id>/p0.bin …`        每一段的原始字节
///
/// 撤销是「重建文件」而不是「就地修补」：临时文件拼出完整结果再 rename 覆盖。
/// 中途断电最多留下一个临时文件，原文件始终是完整可读的。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'segments.dart';

class SnapshotPart {
  const SnapshotPart({
    required this.label,
    required this.offset,
    required this.length,
    required this.file,
  });

  final String label;
  final int offset;
  final int length;
  final String file;

  Map<String, Object?> toJson() => {
        'label': label,
        'offset': offset,
        'length': length,
        'file': file,
      };

  static SnapshotPart fromJson(Map<String, Object?> j) => SnapshotPart(
        label: j['label'] as String,
        offset: (j['offset'] as num).toInt(),
        length: (j['length'] as num).toInt(),
        file: j['file'] as String,
      );
}

class MetaSnapshot {
  MetaSnapshot({
    required this.path,
    required this.format,
    required this.kind,
    required this.size,
    required this.modifiedMs,
    required this.storeDir,
    required this.parts,
    required this.absent,
    required this.capturedAt,
  });

  final String path;
  final MetaFormat format;
  final SnapshotKind kind;

  /// 写入前的文件大小与 mtime。撤销后 size 应该能对上，mtime 强制还原。
  final int size;
  final int modifiedMs;
  final String storeDir;
  final List<SnapshotPart> parts;

  /// 原始文件没有这段元数据 —— 撤销时要把它删掉，而不是写回一段空字节。
  final bool absent;
  final DateTime capturedAt;

  int get backupBytes => parts.fold(0, (a, p) => a + p.length);

  Map<String, Object?> toJson() => {
        'path': path,
        'format': format.name,
        'kind': kind.name,
        'size': size,
        'modifiedMs': modifiedMs,
        'absent': absent,
        'capturedAt': capturedAt.toIso8601String(),
        'parts': parts.map((p) => p.toJson()).toList(),
      };

  static MetaSnapshot fromJson(String storeDir, Map<String, Object?> j) =>
      MetaSnapshot(
        path: j['path'] as String,
        format: MetaFormat.values.byName(j['format'] as String),
        kind: SnapshotKind.values.byName(j['kind'] as String),
        size: (j['size'] as num).toInt(),
        modifiedMs: (j['modifiedMs'] as num).toInt(),
        storeDir: storeDir,
        parts: (j['parts'] as List)
            .cast<Map<String, Object?>>()
            .map(SnapshotPart.fromJson)
            .toList(),
        absent: j['absent'] as bool? ?? false,
        capturedAt: DateTime.parse(j['capturedAt'] as String),
      );
}

class RestoreReport {
  const RestoreReport({
    required this.ok,
    required this.path,
    this.message,
    this.sizeRestored = false,
    this.modifiedRestored = false,
  });

  final bool ok;
  final String path;
  final String? message;
  final bool sizeRestored;
  final bool modifiedRestored;

  @override
  String toString() => ok
      ? 'restored ${_base(path)}${sizeRestored ? '' : ' (size 变了)'}'
      : 'restore failed ${_base(path)}: $message';
}

String _base(String p) {
  final i = p.lastIndexOf(Platform.pathSeparator);
  return i < 0 ? p : p.substring(i + 1);
}

/// 全文件备份的上限。超过这个体积就不写 —— 备份一份 3GB 的视频只为了改一个
/// 拍摄时间，用户不会觉得这是功能，只会觉得占空间。
const int kWholeFileBackupMax = 32 << 20;

class MetaSnapshotter {
  /// 抄一份快照落盘。`id` 由调用方保证在 `root` 下唯一。
  static Future<MetaSnapshot> capture(
    String path, {
    required Directory root,
    required String id,
  }) async {
    final file = File(path);
    if (!await file.exists()) {
      throw MetaError('missing', '文件不在了：$path');
    }
    final stat = await file.stat();
    final layout = await scanLayout(path);

    if (layout.format == MetaFormat.unknown) {
      throw MetaError('format', '不认识的格式，没有可备份的元数据段');
    }
    if (layout.format == MetaFormat.tiff) {
      throw MetaError('unsupported', unsupportedReason(MetaFormat.tiff)!);
    }

    final dir = Directory('${root.path}${Platform.pathSeparator}$id');
    await dir.create(recursive: true);

    final parts = <SnapshotPart>[];

    Future<void> save(String label, int offset, Uint8List bytes) async {
      final name = 'p${parts.length}.bin';
      await File('${dir.path}${Platform.pathSeparator}$name').writeAsBytes(bytes, flush: true);
      parts.add(SnapshotPart(
        label: label,
        offset: offset,
        length: bytes.length,
        file: name,
      ));
    }

    switch (layout.kind) {
      case SnapshotKind.contiguous:
        if (layout.metaLength > 0) {
          final bytes = await readRange(path, layout.metaStart, layout.metaEnd);
          await save(
            layout.format == MetaFormat.mp3 ? 'ID3v2' : 'APPn+COM',
            layout.metaStart,
            bytes,
          );
        }
      case SnapshotKind.chunks:
        for (final b in layout.blocks) {
          final bytes = await readRange(path, b.offset, b.end);
          await save(b.label, b.offset, bytes);
        }
      case SnapshotKind.wholeFile:
        if (stat.size > kWholeFileBackupMax) {
          throw MetaError(
            'too-large',
            '${layout.format.label} 只能整文件备份，而这个文件有 '
            '${(stat.size / (1 << 20)).toStringAsFixed(1)}MB，超过 '
            '${kWholeFileBackupMax ~/ (1 << 20)}MB 上限',
          );
        }
        final bytes = await file.readAsBytes();
        await save('whole', 0, bytes);
    }

    final snap = MetaSnapshot(
      path: path,
      format: layout.format,
      kind: layout.kind,
      size: stat.size,
      modifiedMs: stat.modified.millisecondsSinceEpoch,
      storeDir: dir.path,
      parts: parts,
      absent: layout.absent,
      capturedAt: DateTime.now(),
    );
    await File('${dir.path}${Platform.pathSeparator}manifest.json')
        .writeAsString(const JsonEncoder.withIndent('  ').convert(snap.toJson()));
    return snap;
  }

  /// 把快照换回去。
  static Future<RestoreReport> restore(MetaSnapshot snap) async {
    final target = File(snap.path);
    if (!await target.exists()) {
      return RestoreReport(
        ok: false,
        path: snap.path,
        message: '文件不在了，无法还原',
      );
    }
    try {
      final layout = await scanLayout(snap.path);
      if (layout.format != snap.format) {
        return RestoreReport(
          ok: false,
          path: snap.path,
          message: '文件格式变了（${layout.format.label} ≠ ${snap.format.label}）',
        );
      }
      switch (snap.kind) {
        case SnapshotKind.contiguous:
          await _restoreContiguous(snap, layout, target);
        case SnapshotKind.chunks:
          await _restoreChunks(snap, layout, target);
        case SnapshotKind.wholeFile:
          await _restoreWhole(snap, target);
      }
      // mtime 必须还原：时间轴、排序、缓存 key 都吃这个值。
      final wantModified = DateTime.fromMillisecondsSinceEpoch(snap.modifiedMs);
      await target.setLastModified(wantModified);
      final now = await target.stat();
      return RestoreReport(
        ok: true,
        path: snap.path,
        sizeRestored: now.size == snap.size,
        modifiedRestored:
            now.modified.millisecondsSinceEpoch == snap.modifiedMs,
      );
    } on Object catch (e) {
      return RestoreReport(ok: false, path: snap.path, message: '$e');
    }
  }

  static Future<Uint8List> _partBytes(MetaSnapshot s, SnapshotPart p) =>
      File('${s.storeDir}${Platform.pathSeparator}${p.file}').readAsBytes();

  /// JPEG / MP3：`SOI/无 + 备份段 + 当前文件从内容区起`。
  static Future<void> _restoreContiguous(
    MetaSnapshot snap,
    FormatLayout layout,
    File target,
  ) async {
    final tmp = File('${snap.path}.mediary-restore');
    final sink = tmp.openWrite();
    try {
      if (snap.format == MetaFormat.jpeg) {
        sink.add(const [0xFF, 0xD8]);
      }
      for (final p in snap.parts) {
        sink.add(await _partBytes(snap, p));
      }
      // 内容区起点从「现在这个文件」重新扫，不能用快照里的偏移：
      // 写过一次之后段长度变了，偏移已经不是同一个数。
      final from = layout.contentStart;
      final size = await target.length();
      await _copyRange(target, from, size, sink);
    } finally {
      await sink.close();
    }
    await _replace(tmp, snap.path);
  }

  /// PNG / FLAC：删掉当前的同类块，再把备份块插回原位。
  static Future<void> _restoreChunks(
    MetaSnapshot snap,
    FormatLayout layout,
    File target,
  ) async {
    final tmp = File('${snap.path}.mediary-restore');
    final sink = tmp.openWrite();
    try {
      if (snap.format == MetaFormat.png) {
        await _rebuildPng(snap, target, sink);
      } else {
        await _rebuildFlac(snap, target, sink);
      }
    } finally {
      await sink.close();
    }
    await _replace(tmp, snap.path);
  }

  static Future<void> _rebuildPng(
    MetaSnapshot snap,
    File target,
    IOSink sink,
  ) async {
    final bytes = await target.readAsBytes();
    sink.add(bytes.sublist(0, 8)); // 签名
    var i = 8;
    var inserted = false;
    final backup = <Uint8List>[];
    for (final p in snap.parts) {
      backup.add(await _partBytes(snap, p));
    }
    while (i + 12 <= bytes.length) {
      final len = (bytes[i] << 24) | (bytes[i + 1] << 16) | (bytes[i + 2] << 8) | bytes[i + 3];
      final type = String.fromCharCodes(bytes.sublist(i + 4, i + 8));
      final total = 12 + len;
      if (!pngMetaChunks.contains(type)) {
        if (type == 'IDAT' && !inserted) {
          for (final b in backup) {
            sink.add(b);
          }
          inserted = true;
        }
        sink.add(bytes.sublist(i, i + total));
      }
      i += total;
      if (type == 'IEND') break;
    }
    if (!inserted) {
      // 没有 IDAT（损坏或极端文件）：把备份块退回末尾之前，至少不丢数据。
      for (final b in backup) {
        sink.add(b);
      }
    }
  }

  static Future<void> _rebuildFlac(
    MetaSnapshot snap,
    File target,
    IOSink sink,
  ) async {
    final bytes = await target.readAsBytes();
    sink.add(bytes.sublist(0, 4)); // fLaC
    final head = <Uint8List>[];
    final backup = <Uint8List>[];
    for (final p in snap.parts) {
      backup.add(await _partBytes(snap, p));
    }
    var audioStart = 4;
    var i = 4;
    while (i + 4 <= bytes.length) {
      final flagType = bytes[i];
      final type = flagType & 0x7F;
      final len = (bytes[i + 1] << 16) | (bytes[i + 2] << 8) | bytes[i + 3];
      final total = 4 + len;
      if (i + total > bytes.length) break;
      audioStart = i + total;
      if (type != 4 && type != 6) {
        head.add(bytes.sublist(i, i + total));
      }
      i += total;
      if ((flagType & 0x80) != 0) break;
    }
    // STREAMINFO 必须是第一块，备份块紧跟在它后面，其余保持原顺序。
    final blocks = <Uint8List>[];
    if (head.isNotEmpty) {
      blocks.add(head.first);
      for (final b in backup) {
        blocks.add(b);
      }
      blocks.addAll(head.skip(1));
    } else {
      blocks.addAll(backup);
    }
    for (var k = 0; k < blocks.length; k++) {
      final b = Uint8List.fromList(blocks[k]);
      final isLast = k == blocks.length - 1;
      b[0] = (isLast ? 0x80 : 0x00) | (b[0] & 0x7F);
      sink.add(b);
    }
    if (audioStart < bytes.length) {
      sink.add(bytes.sublist(audioStart));
    }
  }

  static Future<void> _restoreWhole(MetaSnapshot snap, File target) async {
    final tmp = File('${snap.path}.mediary-restore');
    if (snap.parts.isEmpty) {
      throw MetaError('corrupt', '整文件备份丢了');
    }
    final bytes = await _partBytes(snap, snap.parts.first);
    await tmp.writeAsBytes(bytes, flush: true);
    await _replace(tmp, snap.path);
  }

  static Future<void> _copyRange(
    File src,
    int start,
    int end,
    IOSink sink,
  ) async {
    if (end <= start) return;
    final raf = await src.open();
    try {
      await raf.setPosition(start);
      var left = end - start;
      while (left > 0) {
        final chunk = await raf.read(left < (1 << 20) ? left : (1 << 20));
        if (chunk.isEmpty) break;
        sink.add(chunk);
        left -= chunk.length;
      }
    } finally {
      await raf.close();
    }
  }

  static Future<void> _replace(File tmp, String path) async {
    try {
      await tmp.rename(path);
    } on FileSystemException {
      // Windows 上目标存在时 rename 可能直接失败，删掉再来一次。
      final target = File(path);
      if (await target.exists()) await target.delete();
      await tmp.rename(path);
    }
  }
}

/// 从备份目录里把 manifest 读回来（崩溃后接续 / 撤销入口用）。
Future<MetaSnapshot?> loadSnapshot(String storeDir) async {
  final f = File('$storeDir${Platform.pathSeparator}manifest.json');
  if (!await f.exists()) return null;
  final j = jsonDecode(await f.readAsString()) as Map<String, Object?>;
  return MetaSnapshot.fromJson(storeDir, j);
}