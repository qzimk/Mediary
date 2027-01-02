// MED-IARY CONTRACT
// 职责：网页截图（缩略图生成规则第一档，网页文件）。
// 边界：保持服务接口向后兼容；重 I/O 与解码通过 isolate/批处理隔离。
// 红线：不得阻塞服务事件循环，不得因单个坏文件中断全库索引，不得改动用户原文件。
// 回归：dart analyze；dart test；改动接口时补对应协议/探针回归用例。
// END CONTRACT

/// 网页截图（缩略图生成规则第一档，网页文件）。
///
/// 不内置浏览器：借本机已装浏览器的无头模式截图（Edge / Chrome / Chromium /
/// Brave / Vivaldi / Opera 的 `--headless --screenshot`，Firefox 的
/// `--screenshot`）。没装可用浏览器、页面打不开、超时，一律返回 null，
/// 前端落第二档——本机默认浏览器图标。
///
/// 只截 http/https 与本地 html 文件；.url / .webloc 先解析出目标 URL。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// 解析网页快捷方式的目标 URL。解析不出返回 null。
String? parseWebShortcut(String ext, Uint8List bytes) {
  final text = utf8.decode(bytes, allowMalformed: true);
  String? url;
  switch (ext.toLowerCase()) {
    case 'url':
      // Windows InternetShortcut：INI 格式，[InternetShortcut] 下 URL=...
      for (final line in const LineSplitter().convert(text)) {
        final t = line.trim();
        if (t.toLowerCase().startsWith('url=')) {
          url = t.substring(4).trim();
          break;
        }
      }
    case 'webloc':
      // macOS plist XML：<key>URL</key><string>...</string>
      final m = RegExp(r'<key>\s*URL\s*</key>\s*<string>([^<]+)</string>')
          .firstMatch(text);
      url = m?.group(1)?.trim();
    default:
      return null;
  }
  if (url == null || url.isEmpty) return null;
  final uri = Uri.tryParse(url);
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
    return null;
  }
  return url;
}

/// macOS 浏览器可执行文件候选（.app 内 MacOS 目录）。
/// Safari 没有无头截图 CLI（safaridriver 是 WebDriver，不做截图回退），
/// 只有 Safari 时返回 null，落第二档 Safari 图标。
const List<String> kMacBrowserExes = [
  '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
  '/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge',
  '/Applications/Brave Browser.app/Contents/MacOS/Brave Browser',
  '/Applications/Arc.app/Contents/MacOS/Arc',
  '/Applications/Vivaldi.app/Contents/MacOS/Vivaldi',
  '/Applications/Opera.app/Contents/MacOS/Opera',
  '/Applications/Chromium.app/Contents/MacOS/Chromium',
  '/Applications/Firefox.app/Contents/MacOS/firefox',
];

/// Linux 浏览器命令名候选（按无头截图可靠性排序）。
const List<String> kLinuxBrowserNames = [
  'microsoft-edge',
  'google-chrome',
  'google-chrome-stable',
  'chromium',
  'chromium-browser',
  'brave-browser',
  'brave',
  'vivaldi',
  'opera',
  'firefox',
];

/// 本机可用浏览器可执行文件，按无头截图可靠性排序。
/// Windows 查 Program Files 固定路径；macOS 查 /Applications；
/// Linux 先认 xdg-settings 默认浏览器，再查 PATH 常见位。
/// 找不到返回 null。
String? findBrowserExe() {
  if (Platform.isWindows) {
    final pf = Platform.environment['ProgramFiles'] ?? r'C:\Program Files';
    final pf86 =
        Platform.environment['ProgramFiles(x86)'] ?? r'C:\Program Files (x86)';
    final local = Platform.environment['LOCALAPPDATA'] ?? '';
    final candidates = [
      '$pf86\\Microsoft\\Edge\\Application\\msedge.exe',
      '$pf\\Microsoft\\Edge\\Application\\msedge.exe',
      '$pf\\Google\\Chrome\\Application\\chrome.exe',
      '$pf86\\Google\\Chrome\\Application\\chrome.exe',
      '$local\\Google\\Chrome\\Application\\chrome.exe',
      '$pf\\BraveSoftware\\Brave-Browser\\Application\\brave.exe',
      '$local\\BraveSoftware\\Brave-Browser\\Application\\brave.exe',
      '$local\\Vivaldi\\Application\\vivaldi.exe',
      '$pf\\Mozilla Firefox\\firefox.exe',
      '$pf86\\Mozilla Firefox\\firefox.exe',
    ];
    for (final c in candidates) {
      if (c.isNotEmpty && File(c).existsSync()) return c;
    }
    return null;
  }
  if (Platform.isMacOS) {
    final home = Platform.environment['HOME'] ?? '';
    for (final p in kMacBrowserExes) {
      if (File(p).existsSync()) return p;
      final userApp = '$home$p';
      if (File(userApp).existsSync()) return userApp;
    }
    return null;
  }
  if (Platform.isLinux) {
    const dirs = [
      '/usr/bin',
      '/usr/local/bin',
      '/snap/bin',
      '/opt/google/chrome',
      '/opt/microsoft/msedge',
      '/usr/lib/chromium',
    ];
    String? byName(String name) {
      for (final dir in dirs) {
        final p = '$dir/$name';
        if (File(p).existsSync()) return p;
      }
      return null;
    }

    // 默认浏览器能无头截图就优先用它（与第二档图标口径一致）。
    try {
      final r = Process.runSync('xdg-settings', ['get', 'default-web-browser']);
      final desktopId = (r.stdout as String).trim().toLowerCase();
      if (r.exitCode == 0 && desktopId.isNotEmpty) {
        for (final name in kLinuxBrowserNames) {
          if (desktopId.contains(name.replaceAll('-stable', ''))) {
            final p = byName(name);
            if (p != null) return p;
          }
        }
      }
    } catch (_) {}
    for (final name in kLinuxBrowserNames) {
      final p = byName(name);
      if (p != null) return p;
    }
    // PATH 兜底（flatpak 导出位等不在固定目录的）。
    final pathDirs = (Platform.environment['PATH'] ?? '')
        .split(':')
        .where((d) => d.isNotEmpty);
    for (final name in kLinuxBrowserNames) {
      for (final dir in pathDirs) {
        final p = '$dir/$name';
        if (File(p).existsSync()) return p;
      }
    }
  }
  return null;
}

bool _isFirefox(String exe) => exe.toLowerCase().contains('firefox');

/// 截一张网页图（PNG）。[target] 是 http(s) URL 或本地 html 路径。
/// 超时 / 失败 / 产物不是 PNG 都返回 null，不抛。
Future<Uint8List?> snapWebPage(String target,
    {required bool isLocalFile}) async {
  final exe = findBrowserExe();
  if (exe == null) return null;
  final url = isLocalFile ? Uri.file(target).toString() : target;
  final uri = Uri.tryParse(url);
  if (uri == null ||
      !(uri.scheme == 'http' ||
          uri.scheme == 'https' ||
          uri.scheme == 'file')) {
    return null;
  }
  final tmp = await Directory.systemTemp.createTemp('mediary-websnap-');
  try {
    final out = '${tmp.path}${Platform.pathSeparator}snap.png';
    // 必须用临时 user-data-dir：共用用户日常 profile 会和正在用的
    // Edge/Chrome 抢锁，无头进程挂住不退（卡死事故嫌疑之一）。
    final profile = '${tmp.path}${Platform.pathSeparator}profile';
    final args = _isFirefox(exe)
        ? [
            '--headless',
            '--profile',
            profile,
            '--screenshot=$out',
            '--window-size=1024,768',
            url
          ]
        : [
            '--headless=new',
            '--disable-gpu',
            '--disable-extensions',
            '--mute-audio',
            '--no-first-run',
            '--no-default-browser-check',
            '--user-data-dir=$profile',
            '--hide-scrollbars',
            '--window-size=1024,768',
            '--virtual-time-budget=8000',
            '--screenshot=$out',
            url,
          ];
    final proc = await Process.start(exe, args);
    // 浏览器无头模式的 stdout/stderr 不消费会堵管道；排空即可。
    unawaited(proc.stdout.drain<void>());
    unawaited(proc.stderr.drain<void>());
    final code =
        await proc.exitCode.timeout(const Duration(seconds: 15), onTimeout: () {
      proc.kill(ProcessSignal.sigkill);
      return -1;
    });
    if (code != 0) return null;
    final f = File(out);
    if (!f.existsSync()) return null;
    final bytes = f.readAsBytesSync();
    if (bytes.length < 8 ||
        bytes[0] != 0x89 ||
        bytes[1] != 0x50 ||
        bytes[2] != 0x4E ||
        bytes[3] != 0x47) {
      return null;
    }
    return bytes;
  } catch (_) {
    return null;
  } finally {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  }
}
