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

/// 一次最多收这么多文件，避免误选 `C:\` 之后把整块磁盘拖进内存。
const int _kMaxFiles = 200000;

Future<List<PickedFile>?> pickFolder() async {
  final root = await _chooseDirectory();
  if (root == null) return null;
  final cleaned = _trimSeparators(root);
  if (cleaned.isEmpty) return null;
  final dir = Directory(cleaned);
  if (!await dir.exists()) return null;

  final rootName = _baseName(cleaned);
  final prefix = cleaned.endsWith(Platform.pathSeparator) ? cleaned : '$cleaned${Platform.pathSeparator}';
  final out = <PickedFile>[];
  try {
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (out.length >= _kMaxFiles) break;
      if (entity is! File) continue;
      final stat = await entity.stat();
      if (stat.type == FileSystemEntityType.notFound) continue;
      final tail = entity.path.length > prefix.length ? entity.path.substring(prefix.length) : _baseName(entity.path);
      out.add(_IoPickedFile(
        entity,
        name: _baseName(entity.path),
        relativePath: '$rootName/${tail.replaceAll(Platform.pathSeparator, '/')}',
        size: stat.size,
        lastModified: stat.modified,
      ));
    }
  } catch (_) {
    // 权限不足 / 目录在扫描途中被删：已经收到的部分仍然可用。
  }
  return out;
}

String _trimSeparators(String path) {
  var out = path;
  while (out.length > 3 && (out.endsWith('\\') || out.endsWith('/'))) {
    out = out.substring(0, out.length - 1);
  }
  return out;
}

String _baseName(String path) {
  final normalized = path.replaceAll('\\', '/');
  final parts = normalized.split('/').where((s) => s.isNotEmpty).toList();
  return parts.isEmpty ? path : parts.last;
}

/// 调用系统目录选择器。
///
/// 不引入第三方包，所以按平台各借一次系统自带的对话框：Windows 用
/// `System.Windows.Forms.FolderBrowserDialog`（必须 STA），macOS 用
/// `osascript`，Linux 用 `zenity`。任何一步失败都返回 null，上层按"用户取消"
/// 处理——桌面端的主路径是本机索引服务，这条只是补充入口。
Future<String?> _chooseDirectory() async {
  try {
    if (Platform.isWindows) {
      final script = File('${Directory.systemTemp.path}\\mediary_pick_folder.ps1');
      await script.writeAsString(r'''
Add-Type -AssemblyName System.Windows.Forms
$owner = New-Object System.Windows.Forms.Form
$owner.TopMost = $true
$owner.ShowInTaskbar = $false
$owner.FormBorderStyle = 'None'
$owner.StartPosition = 'Manual'
$owner.Left = -2000
$owner.Top = -2000
$owner.Width = 1
$owner.Height = 1
$owner.Opacity = 0
$owner.Show()
$dlg = New-Object System.Windows.Forms.FolderBrowserDialog
$dlg.Description = '选择要加入 Mediary 的文件夹'
$dlg.ShowNewFolderButton = $true
$result = $dlg.ShowDialog($owner)
$owner.Close()
if ($result -eq [System.Windows.Forms.DialogResult]::OK) { [Console]::Out.Write($dlg.SelectedPath) }
''');
      final run = await Process.run(
        'powershell.exe',
        ['-NoProfile', '-STA', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', script.path],
        runInShell: false,
      );
      final out = (run.stdout as String? ?? '').trim();
      return out.isEmpty ? null : out;
    }
    if (Platform.isMacOS) {
      final run = await Process.run('osascript', ['-e', 'POSIX path of (choose folder with prompt "选择要加入 Mediary 的文件夹")']);
      final out = (run.stdout as String? ?? '').trim();
      return out.isEmpty ? null : out;
    }
    final run = await Process.run('zenity', ['--file-selection', '--directory', '--title=选择要加入 Mediary 的文件夹']);
    final out = (run.stdout as String? ?? '').trim();
    return out.isEmpty ? null : out;
  } catch (_) {
    return null;
  }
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