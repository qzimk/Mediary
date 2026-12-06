/// 桌面实现：Flutter 原生部件 + `dart:io`。
///
/// 没有任何内嵌浏览器，所以所有 `host*` 一律返回 null。调用方拿到 null 后
/// 改走 Flutter 自绘（图片）/ 提示卡片（视频、PDF、HTML）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import 'types.dart';

/// 桌面端没有可嵌入的 Web 视图。
bool get supportsEmbeddedViews => false;

/// 图片内嵌视图：桌面用 `Image.memory` 自己画，不走这里。
String? hostImage({required String url, String fit = 'contain', String maxWidth = '88%', String maxHeight = '88%'}) => null;

/// 视频内嵌视图：需要解码后端，首版没有。
String? hostVideo({required String url, required double width, required double height}) => null;

/// PDF 内嵌视图：需要 pdfium / pdf.js，首版没有。
String? hostPdf({required String url, required Uint8List bytes}) => null;

/// HTML 文档内嵌视图：需要 WebView。
String? hostHtmlDocument(String html, {String sandbox = ''}) => null;

/// 渲染并验证一张 HTML 卡片：桌面端不渲染，直接让调用方退回普通缩略图。
String? hostHtmlProbing(String html, {required void Function(bool painted) onPainted}) => null;

/// 音频句柄：桌面端走 libmpv（与视频同一个内核）。
///
/// 2026-12-06：以前这里直接返回 null，桌面端根本没有音频播放，预览里只有
/// 波形和「用系统播放器打开」。更早的 Web 构建用 `HTMLAudioElement`，
/// 播放速率来自浏览器/系统的 rate，于是出现「大于 1 的倍速」。
/// 现在每个句柄打开时显式把 rate 钉在 1.0，这是唯一可信的口径：
/// 播放速率由应用决定，不由宿主环境继承。
Player? _audioPlayer;

Player get _ap => _audioPlayer ??= Player(configuration: const PlayerConfiguration(title: 'Mediary'));

AudioClip? openAudioClip(String url, {double volume = 1}) {
  try {
    final player = _ap;
    // 显式 1.0：mpv 的 speed 是实例级的，上一个文件留下的 2× 会跟到下一个。
    unawaited(player.open(Media(url), play: false));
    unawaited(player.setRate(1.0));
    unawaited(player.setVolume((volume * 100).clamp(0, 100)));
    return AudioClip(
      play: () async {
        await player.setRate(1.0);
        await player.play();
      },
      pause: () => player.pause(),
      seek: (seconds) => player.seek(Duration(milliseconds: (seconds * 1000).round())),
      setVolume: (v) => player.setVolume((v * 100).clamp(0, 100)),
      position: () => player.state.position.inMilliseconds / 1000.0,
      duration: () => player.state.duration.inMilliseconds / 1000.0,
      paused: () => !player.state.playing,
      dispose: () {
        // 不停其它实例：只把当前声音收住，句柄销毁后定时器也就停了。
        player.pause();
      },
    );
  } catch (_) {
    return null;
  }
}

/* ---------------- 本地键值存储 ---------------- */
///
/// 浏览器是 localStorage，桌面就落成 `%APPDATA%\Mediary\prefs.json`
/// （macOS 走 `~/Library/Application Support`，Linux 走 `~/.config`）。
/// 值全是字符串——调用方本来就只在存 JSON 串。
///
/// 写盘做了 200ms 合并：滚动偏移这类数据会在拖动时被连续改写，不合并的话
/// 每帧一次同步写文件会直接卡住交互。

Map<String, String>? _cache;
Timer? _flushTimer;

String _prefsFilePath() {
  final env = Platform.environment;
  String dir;
  if (Platform.isWindows) {
    final appData = env['APPDATA'];
    dir = (appData != null && appData.isNotEmpty) ? '$appData\\Mediary' : '${env['USERPROFILE'] ?? '.'}\\Mediary';
  } else if (Platform.isMacOS) {
    dir = '${env['HOME'] ?? '.'}/Library/Application Support/Mediary';
  } else {
    final xdg = env['XDG_CONFIG_HOME'];
    dir = (xdg != null && xdg.isNotEmpty) ? '$xdg/Mediary' : '${env['HOME'] ?? '.'}/.config/Mediary';
  }
  final sep = Platform.pathSeparator;
  return '$dir${sep}prefs.json';
}

Map<String, String> get _store {
  final cached = _cache;
  if (cached != null) return cached;
  final map = <String, String>{};
  try {
    final file = File(_prefsFilePath());
    if (file.existsSync()) {
      final raw = file.readAsStringSync();
      if (raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          decoded.forEach((key, value) {
            if (key is String && value is String) map[key] = value;
          });
        }
      }
    }
  } catch (_) {
    // 读不出来就从空表开始：偏好丢了可以重建，不该拦住启动。
  }
  _cache = map;
  return map;
}

String? lsGet(String key) => _store[key];

void lsSet(String key, String value) {
  final store = _store;
  if (store[key] == value) return;
  store[key] = value;
  _flushTimer?.cancel();
  _flushTimer = Timer(const Duration(milliseconds: 200), _flush);
}

void _flush() {
  final store = _cache;
  if (store == null) return;
  try {
    final file = File(_prefsFilePath());
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(jsonEncode(store));
  } catch (_) {}
}

/// 进程退出前把还没落盘的那一次写掉。
void flushPrefs() {
  _flushTimer?.cancel();
  _flushTimer = null;
  _flush();
}

void copyToClipboard(String text) {
  try {
    unawaited(Clipboard.setData(ClipboardData(text: text)));
  } catch (_) {}
}

/* ---------------- 外部打开 ---------------- */
///
/// 桌面端很多格式（视频、PDF、网页）首版不做内嵌渲染，但"用系统默认程序
/// 打开"是必须给的出口——否则用户点开一个 mp4 只会看到一句"不支持"。

Future<bool> openWithSystem(String target) async {
  try {
    if (Platform.isWindows) {
      await Process.run('cmd', ['/c', 'start', '', target], runInShell: false);
    } else if (Platform.isMacOS) {
      await Process.run('open', [target]);
    } else if (Platform.isLinux) {
      await Process.run('xdg-open', [target]);
    } else {
      return false;
    }
    return true;
  } catch (_) {
    return false;
  }
}

/// 把一段 HTML 落地成临时文件，再用默认浏览器打开。
Future<void> openHtmlInNewWindow(String html) async {
  try {
    final sep = Platform.pathSeparator;
    final dir = Directory('${Directory.systemTemp.path}${sep}mediary-preview');
    dir.createSync(recursive: true);
    final file = File('${dir.path}${sep}page-${DateTime.now().microsecondsSinceEpoch}.html');
    await file.writeAsString(html);
    await openWithSystem(file.path);
  } catch (_) {}
}

/// 供预览层直接用：图片 / 视频 / PDF 在桌面端的统一出口。
Future<bool> openItemExternally(String? absPath) async {
  if (absPath == null || absPath.isEmpty) return false;
  return openWithSystem(absPath);
}