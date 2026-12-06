import '../plat/files.dart';

/// A file discovered by the File Access Layer, before any IMPS processing.
class SourceFile {
  const SourceFile({
    required this.rel,
    required this.name,
    required this.dir,
    required this.size,
    required this.modified,
    required this.file,
  });

  final String rel;
  final String name;
  final String dir;
  final int size;
  final DateTime modified;
  final PickedFile file;
}

/// Result of one directory discovery. This is the boundary between the
/// File Access Layer and the IMPS pipeline: the pipeline never touches the
/// browser file picker directly.
class FolderSnapshot {
  const FolderSnapshot({
    required this.rootName,
    required this.files,
    this.skipped = 0,
  });

  final String rootName;
  final List<SourceFile> files;
  final int skipped;

  Map<String, SourceFile> get byRel => {for (final f in files) f.rel: f};
}

const Set<String> _skipNames = {
  'thumbs.db',
  'desktop.ini',
  '.ds_store',
};

const Set<String> _skipDirs = {
  'node_modules',
  '.git',
  '__pycache__',
  '.cache',
  'venv',
  '.venv',
  'build',
  'dist',
};

/// PRD 2.1 §5.1: hidden/derived/junk files never enter the processing queue.
bool shouldSkipRel(String rel) {
  final name = rel.split('/').last.toLowerCase();
  if (name.startsWith('.')) return true;
  if (_skipNames.contains(name)) return true;
  if (name.startsWith('~') || name.endsWith('.tmp') || name.endsWith('.crdownload')) return true;
  final parts = rel.toLowerCase().split('/');
  if (parts.length > 1) {
    final dirs = parts.sublist(0, parts.length - 1);
    if (dirs.any(_skipDirs.contains)) return true;
  }
  return false;
}

/// Discovery step. Returns null when the user cancels the picker.
///
/// Web 侧返回的是浏览器挑中的整批文件（`webkitRelativePath` 自带根目录名）；
/// 桌面侧返回的是对一个真实目录的完整枚举，两边的 [PickedFile.relativePath]
/// 形状一致，所以下面的逻辑一份就够。
Future<FolderSnapshot?> discoverFolder() async {
  final picked = await pickFolder();
  if (picked == null) return null;

  final files = <SourceFile>[];
  var skipped = 0;
  var rootName = '本地文件夹';
  for (final file in picked) {
    final rel = file.relativePath;
    if (rel.isEmpty) continue;
    if (files.isEmpty && skipped == 0) {
      rootName = rel.contains('/') ? rel.split('/').first : '本地文件夹';
    }
    if (shouldSkipRel(rel)) {
      skipped++;
      continue;
    }
    files.add(SourceFile(
      rel: rel,
      name: file.name,
      dir: rel.contains('/') ? rel.substring(0, rel.lastIndexOf('/')) : '',
      size: file.size,
      modified: file.lastModified,
      file: file,
    ));
  }
  return FolderSnapshot(rootName: rootName, files: files, skipped: skipped);
}