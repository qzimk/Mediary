import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'imps/local_service.dart';
import 'models.dart';
import 'plat/dom.dart';
import 'plat/types.dart';
import 'play_queue.dart';

/// 常驻播放引擎：应用级后台播放，语义同音乐软件。
///
/// 播放不属于任何页面：关掉预览、换页，声音继续；底栏播放条和音频预览
/// 绑的是同一个引擎，所以两边的进度、播放/暂停状态天然同步，不需要
/// 互相通知。预览打开一首歌 = 让引擎播它；预览关掉 ≠ 停播。
///
/// 音频走这里（libmpv 单例，见 plat/dom_io.dart 的 openAudioClip）。
/// 视频和动图需要画面，仍走预览打开；队列里点到它们时由调用方开预览。
class PlaybackEngine extends ChangeNotifier {
  PlaybackEngine._();

  static final PlaybackEngine i = PlaybackEngine._();

  static const String _eqPrefsKey = 'mediary.audio.equalizer.v1';

  AudioClip? _clip;
  Timer? _timer;
  String? _url;
  int _generation = 0;

  MediaItem? current;
  bool playing = false;
  bool boot = false;
  double pos = 0;
  double dur = 0;
  double volume = 0.85;
  double rate = 1.0;
  bool repeat = false;
  List<double> eq = List<double>.filled(audioEqualizerFrequencies.length, 0);
  bool _eqLoaded = false;

  bool get hasCurrent => current != null;
  bool get offline => !boot && current != null && _clip == null;

  void _loadEq() {
    if (_eqLoaded) return;
    _eqLoaded = true;
    try {
      final raw = jsonDecode(lsGet(_eqPrefsKey) ?? '');
      if (raw is List && raw.length == audioEqualizerFrequencies.length) {
        eq = [
          for (final v in raw)
            v is num && v.isFinite ? v.toDouble().clamp(-12.0, 12.0).toDouble() : 0.0,
        ];
      }
    } catch (_) {}
  }

  Future<String?> _urlFor(MediaItem item) async {
    if (item.absPath != null) return LocalService.fileUrl(item.absPath!);
    if (item.file != null) {
      return objectUrlFor(await item.file!.readBytes(), item.mime);
    }
    if (item.demoBytes != null) return objectUrlFor(item.demoBytes!, item.mime);
    return null;
  }

  /// 播这一条。已经在播同一条时不重开（预览打开正在播的歌不打断进度），
  /// 只确保处于播放状态。
  Future<void> playItem(MediaItem item) async {
    _loadEq();
    if (current?.id == item.id && _clip != null) {
      if (!playing) toggle();
      return;
    }
    final gen = ++_generation;
    current = item;
    boot = true;
    pos = 0;
    dur = item.duration ?? 0;
    playing = false;
    notifyListeners();
    final url = await _urlFor(item);
    if (gen != _generation) return;
    if (_url != null) revokeObjectUrl(_url!);
    _url = url;
    _clip?.dispose();
    _clip = url == null ? null : openAudioClip(url, volume: volume, equalizer: eq);
    boot = false;
    if (_clip == null) {
      notifyListeners();
      return;
    }
    _clip!.setRate?.call(rate);
    _clip!.play();
    playing = true;
    _startTimer();
    notifyListeners();
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(milliseconds: 200), (_) {
      final c = _clip;
      if (c == null) return;
      pos = c.position();
      final d = c.duration();
      if (d.isFinite && d > 0) dur = d;
      playing = !c.paused();
      // 播完：循环就重播这一首，否则自动下一首（音乐软件口径）。
      // 队列里没有下一首时停在末尾。
      if (dur > 0 && pos >= dur - 0.25 && playing) {
        if (repeat) {
          c.seek(0);
          c.play();
          pos = 0;
        } else if (!step(1)) {
          c.pause();
          playing = false;
        }
      }
      notifyListeners();
    });
  }

  void toggle() {
    final c = _clip;
    if (c == null) {
      final cur = current;
      if (cur != null) playItem(cur);
      return;
    }
    if (c.paused()) {
      c.play();
      playing = true;
    } else {
      c.pause();
      playing = false;
    }
    notifyListeners();
  }

  void seek(double seconds) {
    if (dur <= 0) return;
    final target = seconds.clamp(0.0, dur);
    _clip?.seek(target);
    pos = target;
    notifyListeners();
  }

  void setVolume(double v) {
    volume = v.clamp(0.0, 1.0);
    _clip?.setVolume?.call(volume);
    notifyListeners();
  }

  void setRate(double r) {
    rate = r;
    _clip?.setRate?.call(r);
    notifyListeners();
  }

  void setRepeat(bool v) {
    repeat = v;
    notifyListeners();
  }

  int _eqSeq = 0;

  void setEqualizer(List<double> gains) {
    eq = List<double>.from(gains);
    lsSet(_eqPrefsKey, jsonEncode(eq));
    final setEq = _clip?.setEqualizer;
    if (setEq == null) return;
    // 序号守卫：滤镜链重建异步完成，过期结果不许覆盖新值。
    final seq = ++_eqSeq;
    unawaited(() async {
      await setEq(eq);
      if (seq != _eqSeq) await _clip?.setEqualizer?.call(eq);
    }());
  }

  /// 队列内上一首/下一首（只跳音频；视频/动图返回 false 交给调用方开预览）。
  bool step(int delta) {
    final q = PlayQueue.i;
    if (q.length == 0) return false;
    final nextIndex = q.index < 0 ? 0 : (q.index + delta + q.length) % q.length;
    final item = q.items[nextIndex];
    q.jumpTo(nextIndex);
    if (item.kind != MediaKind.audio) return false;
    playItem(item);
    return true;
  }

  void stop() {
    _generation++;
    _timer?.cancel();
    _clip?.dispose();
    _clip = null;
    if (_url != null) revokeObjectUrl(_url!);
    _url = null;
    current = null;
    playing = false;
    pos = 0;
    dur = 0;
    notifyListeners();
  }
}
