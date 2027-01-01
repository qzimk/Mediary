// MED-IARY CONTRACT
// 职责：桌面实现：Flutter 原生部件 + dart:io。
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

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

import '../audio_quality.dart';
import 'types.dart';

/// 桌面端没有可嵌入的 Web 视图。
bool get supportsEmbeddedViews => false;

/// 原生 runner 的通道：只有 Windows runner 注册了 `openWith`。
const MethodChannel _shellChannel = MethodChannel('mediary/shell');

/// 图片内嵌视图：桌面用 `Image.memory` 自己画，不走这里。
String? hostImage({
  required String url,
  String fit = 'contain',
  String maxWidth = '88%',
  String maxHeight = '88%',
}) =>
    null;

/// 视频内嵌视图：需要解码后端，首版没有。
String? hostVideo({
  required String url,
  required double width,
  required double height,
}) =>
    null;

/// PDF 内嵌视图：需要 pdfium / pdf.js，首版没有。
String? hostPdf({required String url, required Uint8List bytes}) => null;

/// HTML 文档内嵌视图：需要 WebView。
String? hostHtmlDocument(String html, {String sandbox = ''}) => null;

/// 渲染并验证一张 HTML 卡片：桌面端不渲染，直接让调用方退回普通缩略图。
String? hostHtmlProbing(
  String html, {
  required void Function(bool painted) onPainted,
}) =>
    null;

/// 音频句柄：桌面端走 libmpv（与视频同一个内核）。
///
/// 2026-12-06：以前这里直接返回 null，桌面端根本没有音频播放，预览里只有
/// 波形和「用系统播放器打开」。更早的 Web 构建用 `HTMLAudioElement`，
/// 播放速率来自浏览器/系统的 rate，于是出现「大于 1 的倍速」。
/// 现在每个句柄打开时显式把 rate 钉在 1.0，这是唯一可信的口径：
/// 播放速率由应用决定，不由宿主环境继承。
/// 一路音频内核：播放器实例 + 代次。队列播放与卡片试听各一路，
/// 试听开新句柄不许把队列那路的代次顶掉（顶掉后队列 clip 失效、
/// 进度归零、声音被劫持，试听完也恢复不了）。
class _ClipPool {
  Player? _player;
  int generation = 0;

  Player get player => _player ??= Player(
        configuration: const PlayerConfiguration(title: 'Mediary'),
      );
}

final _queuePool = _ClipPool();
final _snippetPool = _ClipPool();

Player get _ap => _queuePool.player;

/// 预热音频内核：第一次建 [Player] 会同步装载 libmpv / 建音频输出，实测把
/// UI isolate 卡住约 100ms（`hb@..100`，S12 打开音频那一段最大的一帧就是它）。
///
/// 放到启动后空闲时做一次，代价从「点开音频的那一刻」挪到「刚启动、画面还在
/// 铺骨架的时候」。只碰一次：之后所有音频预览都直接用这个已建好的实例。
void prewarmAudioEngine() {
  try {
    _ap;
  } catch (_) {}
}

/// [dedicated] 为卡片试听专用路：独立 Player、强制共享音频输出
/// （不抢队列的 WASAPI 独占），与队列播放互不顶替。
AudioClip? openAudioClip(
  String url, {
  double volume = 1,
  List<double> equalizer = const <double>[],
  bool dedicated = false,
  // 解码失败回传（2027-01-01）：mpv open 异步失败此前被吞，引擎
  // 以为在播、实际无声，卡片/影幕也无失败状态。回退共享仍失败
  // 才报，不把独占被占误报成文件坏。
  void Function()? onError,
}) {
  try {
    final pool = dedicated ? _snippetPool : _queuePool;
    final player = pool.player;
    final generation = ++pool.generation;
    var disposed = false;
    bool active() => !disposed && generation == pool.generation;

    Future<void> applyEqualizer(List<double> gains) async {
      if (!active()) return;
      final platform = player.platform;
      if (platform is! NativePlayer) return;
      try {
        await platform.setProperty('af', buildAudioEqualizerFilter(gains));
      } catch (_) {}
    }

    // 音质属性必须在 open 前装完：与 open 并发时 ao/exclusive 切换会
    // 打断音频输出初始化（无声）。串行链：属性 → open → rate/volume/EQ，
    // play() 等这条链完成再播，不丢播放意图。
    // 后台音频含视频文件：必须 vid=no 只解音频轨。不关视频轨时 mpv 会
    // 试图建视频输出（这台播放器没挂 VideoController），视频文件在
    // 左下角点播就播不了/无声（2026-12-28 桌面实测）。
    var wantPlay = false;
    // 试听路一开始就共享输出：独占被队列占着时不该先失败再回退。
    var fellBack = dedicated;
    Future<void> openOnce({required bool shared}) async {
      final platform = player.platform;
      if (platform is NativePlayer) {
        try { await platform.setProperty('vid', 'no'); } catch (_) {}
        try { await platform.setProperty('audio-display', 'no'); } catch (_) {}
        for (final e in currentMpvAudioProperties().entries) {
          final v = shared && e.key == 'audio-exclusive' ? 'no' : e.value;
          try { await platform.setProperty(e.key, v); } catch (_) {}
        }
        if (shared) {
          try { await platform.setProperty('audio-exclusive', 'no'); } catch (_) {}
        }
      }
      if (!active()) return;
      await player.open(Media(url), play: false);
      await player.setRate(1.0);
      await player.setVolume((volume * 100).clamp(0, 100));
    }

    Future<void> openWithFallback() async {
      try {
        await openOnce(shared: dedicated);
      } catch (_) {
        // 独占残留（影幕视频播放器还占着 WASAPI）等失败：退共享重开一次，
        // 不能把错误吞掉让引擎以为在播、实际无声。
        if (!active() || fellBack) rethrow;
        fellBack = true;
        await openOnce(shared: true);
      }
    }

    final ready = openWithFallback();
    // open 完成前的 seek 必须排队：直接对没打开的 mpv seek 会被吞，
    // 试听就从 0 播到片段终点（整段感的根源）。play 时先落 seek 再出声。
    var readyDone = false;
    double? pendingSeek;
    unawaited(ready.then((_) => readyDone = true, onError: (_) {
      if (active()) onError?.call();
    }));
    // mpv 异步报错（独占被占等）同样回退共享并按播放意图续播。
    final errSub = player.stream.error.listen((_) async {
      if (!active() || fellBack) return;
      if (AudioQuality.load().mode != AudioOutputMode.exclusive) return;
      fellBack = true;
      try {
        final at = player.state.position;
        await openOnce(shared: true);
        if (!active()) return;
        if (at > Duration.zero) await player.seek(at);
        if (wantPlay) await player.play();
      } catch (_) {}
    });
    // 速率记在闭包里：mpv 是实例级的，每个新文件都该从 1.0 起，
    // 但用户在这一首里选过的倍速要能被 play() 重新装上（暂停再播不能回到原速）。
    var rate = 1.0;
    // 新句柄总是明确设置滤镜：普通试听也要清掉上一个预览留下的均衡器。
    unawaited(ready.then((_) => applyEqualizer(equalizer)));
    return AudioClip(
      play: () async {
        if (!active()) return;
        wantPlay = true;
        try {
          await ready;
        } catch (_) {
          if (active()) onError?.call();
          return;
        }
        if (!active() || !wantPlay) return;
        final seekTo = pendingSeek;
        pendingSeek = null;
        if (seekTo != null) {
          await player.seek(
              Duration(milliseconds: (seekTo * 1000).round()));
          if (!active() || !wantPlay) return;
        }
        await player.setRate(rate);
        if (active() && wantPlay) await player.play();
      },
      pause: () {
        wantPlay = false;
        if (active()) unawaited(player.pause());
      },
      seek: (seconds) {
        if (!active()) return;
        if (!readyDone) {
          pendingSeek = seconds;
          return;
        }
        unawaited(
          player.seek(Duration(milliseconds: (seconds * 1000).round())),
        );
      },
      setVolume: (v) {
        if (active()) unawaited(player.setVolume((v * 100).clamp(0, 100)));
      },
      setRate: (r) {
        rate = r;
        if (active()) unawaited(player.setRate(r));
      },
      setEqualizer: applyEqualizer,
      position: () =>
          active() ? player.state.position.inMilliseconds / 1000.0 : 0,
      duration: () =>
          active() ? player.state.duration.inMilliseconds / 1000.0 : 0,
      paused: () => !active() || !player.state.playing,
      dispose: () {
        if (disposed) return;
        final ownsPlayer = generation == pool.generation;
        disposed = true;
        wantPlay = false;
        unawaited(errSub.cancel());
        // 旧预览晚于新预览销毁时，不能把共享播放器里的新声音一起暂停。
        if (ownsPlayer) unawaited(player.pause());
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
    dir = (appData != null && appData.isNotEmpty)
        ? '$appData\\Mediary'
        : '${env['USERPROFILE'] ?? '.'}\\Mediary';
  } else if (Platform.isMacOS) {
    dir = '${env['HOME'] ?? '.'}/Library/Application Support/Mediary';
  } else {
    final xdg = env['XDG_CONFIG_HOME'];
    dir = (xdg != null && xdg.isNotEmpty)
        ? '$xdg/Mediary'
        : '${env['HOME'] ?? '.'}/.config/Mediary';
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
    // 异步落盘，不在 UI isolate 上同步写。
    //
    // 这里原来是一行 `writeAsStringSync(jsonEncode(store))`：整份偏好（含
    // detailSeen 那个几十 KB 的大字符串）在 UI 线程上编码 + 写盘。平时几毫秒，
    // 但压测 soak 里每点开一次预览就 markViewed 一次、200ms 后触发一次整份
    // 重写；磁盘一忙（或杀毒扫文件）就会卡出 100–200ms 的帧，而且它发生在
    // Timer 里、不在任何 buildSpan 内，账本上完全隐身（S13 的 buildMax=201.6
    // 就是这么来的，SLOWFRAME 一条都没记到）。
    // 编码仍是同步的（几十 KB，1–2ms，可接受），写盘改成异步；用 _writing
    // 串起来，避免两次 flush 交错写出半份文件。
    final text = jsonEncode(store);
    _writing = _writing.then((_) async {
      try {
        await file.writeAsString(text);
      } catch (_) {}
    });
  } catch (_) {}
}

/// 串行化异步落盘：上一份还没写完就排队，不并发写同一个文件。
Future<void> _writing = Future<void>.value();

/// 进程退出前把还没落盘的那一次写掉。
///
/// 退出路径必须**同步**写完：上面那条异步队列在进程结束时会被直接掐断，
/// 偏好的最后一次改动就丢了。这里只在退出时付一次同步写盘的钱。
void flushPrefs() {
  _flushTimer?.cancel();
  _flushTimer = null;
  final store = _cache;
  if (store == null) return;
  try {
    final file = File(_prefsFilePath());
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(jsonEncode(store));
  } catch (_) {}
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
    final file = File(
      '${dir.path}${sep}page-${DateTime.now().microsecondsSinceEpoch}.html',
    );
    await file.writeAsString(html);
    await openWithSystem(file.path);
  } catch (_) {}
}

/// 供预览层直接用：图片 / 视频 / PDF 在桌面端的统一出口。
Future<bool> openItemExternally(String? absPath) async {
  if (absPath == null || absPath.isEmpty) return false;
  return openWithSystem(absPath);
}

/// 在系统文件管理器里定位并选中这个文件。
///
/// Windows 用 `explorer /select,<路径>`；`/select,` 必须和路径粘在同一个
/// 参数里，拆成两个会被当成两张要打开的路径。explorer 把命令转交给已有
/// 窗口后会立刻退出，退出码不可靠（成功也可能是 1），所以只以「进程起没起来」
/// 判断成败；路径不存在则在调用前就返回。
Future<ExternalOpenResult> revealInFileManager(String? absPath) async {
  if (absPath == null || absPath.isEmpty) return ExternalOpenResult.missing;
  if (!File(absPath).existsSync()) return ExternalOpenResult.missing;
  try {
    if (Platform.isWindows) {
      final winPath = absPath.replaceAll('/', r'\');
      await Process.start(
          'explorer.exe',
          [
            '/select,$winPath',
          ],
          mode: ProcessStartMode.detached);
      return ExternalOpenResult.ok;
    }
    if (Platform.isMacOS) {
      final r = await Process.run('open', ['-R', absPath]);
      return r.exitCode == 0
          ? ExternalOpenResult.ok
          : ExternalOpenResult.failed;
    }
    if (Platform.isLinux) {
      final r = await Process.run('xdg-open', [File(absPath).parent.path]);
      return r.exitCode == 0
          ? ExternalOpenResult.ok
          : ExternalOpenResult.failed;
    }
    return ExternalOpenResult.unsupported;
  } catch (_) {
    return ExternalOpenResult.failed;
  }
}

/// 弹系统的「打开方式」选择框。
///
/// 首选交给原生 runner：`SHOpenWithDialog` 用主窗口当 owner，弹出的就是资源
/// 管理器右键「打开方式」那一个框，而且压在应用上面。从 Dart 另起 rundll32
/// 拉起的框没有 owner，Windows 会把它排在应用后面——用户看到的是「点了没
/// 反应」，或者只弹一个「请到设置里改默认应用」的气泡。
///
/// 原生通道缺席时（老构建、非 Windows runner）再退回进程方案，其中路径必须
/// 换成反斜杠：索引里存的是 `C:/…/a.jpg`，rundll32 按命令行规则解析参数，
/// `/` 会被当成开关，文件根本递不进去。
Future<ExternalOpenResult> openWithOtherApp(String? absPath) async {
  if (absPath == null || absPath.isEmpty) return ExternalOpenResult.missing;
  if (!File(absPath).existsSync()) return ExternalOpenResult.missing;
  if (Platform.isMacOS) {
    // LaunchServices 无公开「打开方式」选择框 CLI；用 osascript 弹应用选择，
    // 选中的应用以 open -a 打开。取消即 failed，不误开默认应用。
    try {
      final script = 'set f to POSIX file "${absPath.replaceAll('"', '')}"\n'
          'set appName to choose application with prompt "选择打开方式"\n'
          'tell application "Finder" to open f using appName';
      final r = await Process.run('osascript', ['-e', script]);
      return r.exitCode == 0
          ? ExternalOpenResult.ok
          : ExternalOpenResult.failed;
    } catch (_) {
      return ExternalOpenResult.failed;
    }
  }
  if (Platform.isLinux) {
    // mimeopen -a 弹应用选择；缺失退 xdg-open 默认打开。
    try {
      final r = await Process.run('which', ['mimeopen']);
      if (r.exitCode == 0) {
        await Process.start('mimeopen', ['-a', absPath],
            mode: ProcessStartMode.detached);
        return ExternalOpenResult.ok;
      }
      await Process.start('xdg-open', [absPath],
          mode: ProcessStartMode.detached);
      return ExternalOpenResult.ok;
    } catch (_) {
      return ExternalOpenResult.failed;
    }
  }
  if (!Platform.isWindows) return ExternalOpenResult.unsupported;
  final winPath = absPath.replaceAll('/', r'\');
  try {
    final shown = await _shellChannel.invokeMethod<bool>('openWith', winPath);
    return shown == true ? ExternalOpenResult.ok : ExternalOpenResult.failed;
  } on MissingPluginException {
    // 没有原生通道，往下走进程方案。
  } on PlatformException {
    // 原生那边报错，同样往下退。
  }
  final quoted = winPath.contains(' ') ? '"$winPath"' : winPath;
  try {
    await Process.start(
      'rundll32.exe',
      ['shell32.dll,OpenAs_RunDLL', quoted],
      mode: ProcessStartMode.detached,
    );
    return ExternalOpenResult.ok;
  } catch (_) {
    // 继续往下试第二条路，不在这里就判失败。
  }
  try {
    await Process.start(
      'OpenWith.exe',
      [winPath],
      mode: ProcessStartMode.detached,
    );
    return ExternalOpenResult.ok;
  } catch (_) {
    return ExternalOpenResult.failed;
  }
}
