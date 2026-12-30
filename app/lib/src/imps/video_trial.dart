/// 视频卡片内试放：点卡内小播放，在卡片里放一段，不入播放队列、不开影幕。
///
/// 绿色约束（为什么可取）：
/// - 与影幕共用 VideoKernel 一路解码，同时只一路，纹理只建一次；
/// - 只在用户显式点击时启动，滚动/滚出视口/再点/开影幕立即停；
/// - 段长封顶 10 秒，解码开销有界；硬解优先，mov 冷门编码走软解档；
/// - 隔离名单（上次打开崩过）不试放。
/// 代价：mpv 按原分辨率解码，4K 软解仍吃 CPU——靠段长封顶与单路兜底，
/// 不做悬停自动播放。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';

import '../models.dart';
import '../playback_engine.dart';
import '../thumbs.dart';
import '../video_guard.dart';
import '../video_kernel.dart';

/// 试放段长：够判断内容，又把解码开销封在 10 秒内。
const double kVideoTrialSeconds = 10;

/// 试放起点：有试听窗口（音频包络选段）用它；否则跳过片头取 10% 处，
/// 封顶保证整段放得完。纯函数，可测。
double videoTrialStart(MediaItem item) {
  final dur = item.duration ?? 0;
  if (dur <= kVideoTrialSeconds + 2) return 0;
  final a = item.auditionStart;
  if (a != null && a > 0 && a + kVideoTrialSeconds <= dur) return a;
  final tenth = dur * 0.1;
  final start = tenth < 5 ? 5.0 : tenth;
  return start + kVideoTrialSeconds > dur ? dur - kVideoTrialSeconds : start;
}

class VideoTrial extends ChangeNotifier {
  VideoTrial._() {
    PlaybackEngine.i.addListener(_onEngineChanged);
  }
  static final VideoTrial instance = VideoTrial._();

  String? _playingId;
  String? _playingPath;
  Timer? _ticker;
  double _end = 0;
  DateTime? _startedAt;
  String? _suspendedItemId;
  bool _suspending = false;
  int _generation = 0;

  String? get playingId => _playingId;
  bool isPlaying(MediaItem item) => _playingId == item.id;

  /// 试放进度 0..1（卡片底部细进度条用）。
  double get progress {
    if (_playingId == null || _startedAt == null) return 0;
    final wall =
        DateTime.now().difference(_startedAt!).inMilliseconds / 1000.0;
    return (wall / kVideoTrialSeconds).clamp(0.0, 1.0);
  }

  void _onEngineChanged() {
    if (_playingId == null || _suspending) return;
    // 影幕接管或队列开始响：试放让位，不恢复。
    if (PlaybackEngine.i.stageActive || PlaybackEngine.i.playing) {
      stop(restore: false);
    }
  }

  /// 开始/停止试放。返回 false 表示不能试放（无路径/隔离/影幕占用），
  /// 调用方据此提示，不静默无反应。
  Future<bool> toggle(MediaItem item) async {
    if (isPlaying(item)) {
      stop();
      return true;
    }
    final path = item.absPath;
    if (path == null || path.isEmpty) return false;
    if (videoQuarantined(path)) return false;
    if (PlaybackEngine.i.stageActive) return false;

    final carriedSuspended = _suspendedItemId;
    stop(restore: false);
    _suspendedItemId = carriedSuspended;
    final gen = ++_generation;

    await VideoKernel.applyGuard(path, item.ext);
    if (gen != _generation) return true;
    final player = VideoKernel.player;
    final start = videoTrialStart(item);
    _end = start + kVideoTrialSeconds;

    _suspending = true;
    if (PlaybackEngine.i.suspendForSnippet()) {
      _suspendedItemId = PlaybackEngine.i.current?.id;
    }
    _suspending = false;

    _playingId = item.id;
    _playingPath = path;
    VideoKernel.activePath = path;
    notifyListeners();
    try {
      markVideoOpening(path);
      await player.open(Media(path), play: false);
      if (gen != _generation) return true;
      if (start > 0) {
        await player.seek(Duration(milliseconds: (start * 1000).round()));
      }
      await player.setVolume(PlaybackEngine.i.volume * 100);
      _startedAt = DateTime.now();
      await player.play();
    } catch (_) {
      clearVideoOpening(path);
      stop();
      return false;
    }
    if (gen != _generation) return true;
    // 首帧活过原生层，清崩溃哨兵。
    clearVideoOpening(path);

    _ticker?.cancel();
    _ticker = Timer.periodic(const Duration(milliseconds: 100), (_) {
      // 滚动中立即停：试放不许跟滚动抢帧。
      if (ThumbEngine.scrubbing) {
        stop();
        return;
      }
      final pos = player.state.position.inMilliseconds / 1000.0;
      final wall = _startedAt == null
          ? 0.0
          : DateTime.now().difference(_startedAt!).inMilliseconds / 1000.0;
      if (pos >= _end || wall > kVideoTrialSeconds + 2) {
        stop();
        return;
      }
      notifyListeners(); // 进度条
    });
    return true;
  }

  void stop({bool restore = true}) {
    _generation++;
    _ticker?.cancel();
    _ticker = null;
    final wasPlaying = _playingId != null;
    final path = _playingPath;
    _playingId = null;
    _playingPath = null;
    _startedAt = null;
    if (path != null && VideoKernel.activePath == path) {
      VideoKernel.activePath = null;
      unawaited(VideoKernel.player.stop().catchError((_) {}));
    }
    final suspended = _suspendedItemId;
    _suspendedItemId = null;
    if (restore && suspended != null) {
      PlaybackEngine.i.resumeAfterSnippet(suspended);
    }
    if (wasPlaying) notifyListeners();
  }

  /// 卡片滚出/被回收时调用：只停自己那条。
  void stopIfPlaying(MediaItem item) {
    if (isPlaying(item)) stop();
  }
}
