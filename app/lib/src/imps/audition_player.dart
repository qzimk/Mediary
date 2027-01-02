// MED-IARY CONTRACT
// 职责：卡片试听，只播试听段落，不入播放队列、不开影幕
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 卡片试听：点小播放只播选出的试听段落，不入播放队列、不开影幕。
///
/// 与队列播放是两路独立内核（见 plat/dom_io.dart 的 dedicated 路）：
/// 试听开始时把正在响的队列播放临时暂停，试听结束/停止后恢复；
/// 队列的条目、当前位、进度都不动。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models.dart';
import '../plat/dom.dart';
import '../plat/files.dart';
import '../playback_engine.dart';
import 'audition.dart';
import 'local_service.dart';

class AuditionPlayer extends ChangeNotifier {
  AuditionPlayer._() {
    // 用户中途按下队列播放：试听立即让位且不恢复，避免双声。
    PlaybackEngine.i.addListener(_onEngineChanged);
  }
  static final AuditionPlayer instance = AuditionPlayer._();

  AudioClip? _clip;
  Timer? _ticker;
  String? _playingId;
  double _end = 0;
  DateTime? _startedAt;
  double _segmentSeconds = 0;

  /// 被试听暂停的队列当前项 id；null 表示没暂停过或已恢复。
  String? _suspendedItemId;
  bool _suspending = false;

  String? get playingId => _playingId;
  bool isPlaying(MediaItem item) => _playingId == item.id;

  void _onEngineChanged() {
    if (_playingId == null || _suspending) return;
    if (PlaybackEngine.i.playing) stop(restore: false);
  }

  /// 播 [item] 的试听段落。再点同一张卡停止。
  Future<void> toggle(MediaItem item) async {
    if (isPlaying(item)) {
      stop();
      return;
    }
    // 连点另一张卡：被暂停的队列项要带过去，否则第二段听完没人恢复。
    final carriedSuspended = _suspendedItemId;
    stop(restore: false);
    _suspendedItemId = carriedSuspended;
    final url = await _urlOf(item);
    if (url == null) {
      stop();
      return;
    }

    // 段落：索引/波形选出的窗口优先；只有包络时现场选；都没有就开头 8 秒。
    var start = item.auditionStart;
    var end = item.auditionEnd;
    if ((start == null || end == null || end <= start) &&
        item.peaks != null &&
        item.peaks!.isNotEmpty &&
        (item.duration ?? 0) > 0) {
      final pick = pickAudition(item.peaks!, item.duration!);
      if (pick.endSeconds > pick.startSeconds) {
        start = pick.startSeconds;
        end = pick.endSeconds;
      }
    }
    start ??= 0;
    end ??= (item.duration ?? 0) > 0
        ? (start + kAuditionSeconds).clamp(0, item.duration!).toDouble()
        : start + kAuditionSeconds;
    if (end <= start) return;

    final clip = openAudioClip(url, dedicated: true);
    if (clip == null) {
      stop();
      return;
    }
    _clip = clip;
    _playingId = item.id;
    _end = end;
    _segmentSeconds = end - start;

    // 队列正在响就先暂停，记下当前项，片段完恢复。
    _suspending = true;
    if (PlaybackEngine.i.suspendForSnippet()) {
      _suspendedItemId = PlaybackEngine.i.current?.id;
    }
    _suspending = false;

    try {
      // seek 在 open 完成前会被句柄排队，play 时先落点再出声。
      clip.seek(start);
      _startedAt = DateTime.now();
      await clip.play();
    } catch (_) {
      stop();
      return;
    }
    if (_playingId != item.id) return;
    notifyListeners();

    _ticker = Timer.periodic(const Duration(milliseconds: 100), (_) {
      final c = _clip;
      if (c == null) return;
      final pos = c.position();
      // 双截止：位置到段尾，或墙钟超过段长+2 秒（位置回报坏了也不许整段播）。
      final wall = _startedAt == null
          ? 0.0
          : DateTime.now().difference(_startedAt!).inMilliseconds / 1000.0;
      if (pos >= _end || wall > _segmentSeconds + 2) stop();
    });
  }

  void stop({bool restore = true}) {
    _ticker?.cancel();
    _ticker = null;
    final clip = _clip;
    _clip = null;
    final wasPlaying = _playingId != null;
    _playingId = null;
    _startedAt = null;
    clip?.dispose();
    final suspended = _suspendedItemId;
    _suspendedItemId = null;
    if (restore && suspended != null) {
      PlaybackEngine.i.resumeAfterSnippet(suspended);
    }
    if (wasPlaying) notifyListeners();
  }

  Future<String?> _urlOf(MediaItem item) async {
    if (item.absPath != null) {
      // 直读原文件，不经索引服务，与队列播放同一口径。
      return directMediaSource(item.absPath!) ??
          LocalService.fileUrl(item.absPath!);
    }
    if (item.file != null) {
      final bytes = await item.file!.readBytes();
      return objectUrlFor(bytes, item.mime);
    }
    return null;
  }
}
