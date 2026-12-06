/// Inline audition playback: click a sound card and hear its most
/// recognisable segment, without opening the full preview.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models.dart';
import '../plat/dom.dart';
import '../plat/files.dart';
import 'local_service.dart';

class AuditionPlayer extends ChangeNotifier {
  AuditionPlayer._();
  static final AuditionPlayer instance = AuditionPlayer._();

  AudioClip? _clip;
  Timer? _ticker;
  String? _playingId;
  double _end = 0;

  String? get playingId => _playingId;
  bool isPlaying(MediaItem item) => _playingId == item.id;

  /// Play [item]'s chosen segment. Clicking the same card again stops it.
  Future<void> toggle(MediaItem item) async {
    if (isPlaying(item)) {
      stop();
      return;
    }
    stop();
    final url = await _urlOf(item);
    if (url == null) return;

    final clip = openAudioClip(url);
    // 桌面端没有解码后端：不播、不报错、不留定时器。
    if (clip == null) return;
    _clip = clip;
    _playingId = item.id;

    final start = item.auditionStart ?? 0;
    final end = item.auditionEnd ??
        ((item.duration ?? 0) > 0
            ? (start + 8).clamp(0, item.duration!).toDouble()
            : start + 8);
    _end = end;

    try {
      clip.seek(start);
      await clip.play();
    } catch (_) {
      stop();
      return;
    }
    notifyListeners();

    _ticker = Timer.periodic(const Duration(milliseconds: 120), (_) {
      final c = _clip;
      if (c == null) return;
      if (c.position() >= _end) stop();
    });
  }

  void stop() {
    _ticker?.cancel();
    _ticker = null;
    final clip = _clip;
    _clip = null;
    final wasPlaying = _playingId != null;
    _playingId = null;
    clip?.dispose();
    if (wasPlaying) notifyListeners();
  }

  Future<String?> _urlOf(MediaItem item) async {
    if (item.absPath != null) return LocalService.fileUrl(item.absPath!);
    if (item.file != null) {
      final bytes = await item.file!.readBytes();
      return objectUrlFor(bytes, item.mime);
    }
    return null;
  }
}
