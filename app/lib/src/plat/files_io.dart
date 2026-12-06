/// 桌面实现：`dart:io`。
library;

import 'dart:convert';
import 'dart:io';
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

String? objectUrlFor(Uint8List bytes, String mime) => null;

void revokeObjectUrl(String url) {}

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