// MED-IARY CONTRACT
// 职责：维护 playback_engine.dart 已声明的公开接口及其现有单一职责。
// 边界：只修改本文件职责内逻辑；跨文件行为变化须同步调用方、实现与测试。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'core/errors/mediary_error.dart';
import 'core/playback_rate.dart';
import 'imps/local_service.dart';
import 'models.dart';
import 'plat/dom.dart';
import 'plat/files.dart';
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
class PlaybackEngine extends ChangeNotifier with SafeNotify {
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
  /// 播放失败的异常态文案（文件丢失等），null=无异常。UI 显示+清出队列。
  String? error;
  double pos = 0;
  double dur = 0;
  double volume = 0.85;
  double rate = 1.0;
  bool repeat = false;
  List<double> eq = List<double>.filled(audioEqualizerFrequencies.length, 0);
  bool _eqLoaded = false;

  // 影幕接管期间：进度由影幕同步进来，seek/toggle 路由回影幕播放器，
  // 小块与影幕绑同一份状态，不再各播各的。
  bool stageActive = false;
  String? _stageItemId;
  void Function(double seconds)? onStageSeek;
  void Function()? onStageToggle;

  /// 影幕打开新条目时同步认领：当前播放立刻切到这一条（单一真相源），
  /// 旧条目的 dispose 不许再把 current 写回去。
  void claimStage(MediaItem item) {
    _stageItemId = item.id;
    stageActive = true;
    onStageSeek = null;
    onStageToggle = null;
    if (current?.id != item.id) {
      // 打开/切换影幕不改变播放状态：之前在播就继续播，暂停就保持暂停。
      final wasPlaying = playing;
      _generation++;
      _timer?.cancel();
      _clip?.dispose();
      _clip = null;
      current = item;
      pos = 0;
      dur = item.duration ?? 0;
      playing = wasPlaying;
      boot = false;
    }
    notifyListeners();
  }

  void attachStage(MediaItem item, {required void Function(double) seek, required void Function() toggle}) {
    if (_stageItemId != item.id) return;
    stageActive = true;
    onStageSeek = seek;
    onStageToggle = toggle;
  }

  /// 返回 true 表示调用方仍是当前影幕（关影幕由它停播）；
  /// 已被新条目认领时返回 false，旧条目什么都不许做。
  bool detachStage(MediaItem item) {
    if (_stageItemId != item.id) return false;
    _stageItemId = null;
    stageActive = false;
    onStageSeek = null;
    onStageToggle = null;
    return true;
  }

  void syncFromStage(MediaItem item, double p, double d, bool isPlaying) {
    if (!stageActive || _stageItemId != item.id) return;
    current = item;
    pos = p;
    if (d.isFinite && d > 0) dur = d;
    playing = isPlaying;
    notifyListeners();
  }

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
    if (item.absPath != null) {
      // 顺路径直读原文件，不依赖索引服务/缓存；文件不在=丢失异常。
      if (!await localFileExists(item.absPath!)) return null;
      return directMediaSource(item.absPath!) ?? LocalService.fileUrl(item.absPath!);
    }
    if (item.file != null) {
      return objectUrlFor(await item.file!.readBytes(), item.mime);
    }
    if (item.demoBytes != null) return objectUrlFor(item.demoBytes!, item.mime);
    return null;
  }

  /// 播这一条。已经在播同一条时不重开（预览打开正在播的歌不打断进度）。
  /// [autoplay] 为 false 时只载入到 [startAt] 并保持暂停，
  /// 不许先播一声再停。
  Future<void> playItem(MediaItem item,
      {bool autoplay = true, double startAt = 0}) async {
    _loadEq();
    // 影幕正接管这条时不另开后台 clip（双声/独占抢占）：路由影幕播放。
    if (stageActive && _stageItemId == item.id && onStageToggle != null) {
      if (autoplay != playing) onStageToggle!();
      return;
    }
    if (current?.id == item.id && _clip != null) {
      // 已播到末尾再点播：回开头，否则 play 在末尾无声无进展。
      if (autoplay && dur > 0 && pos >= dur - 0.25) {
        _clip!.seek(0);
        pos = 0;
      }
      if (startAt > 0) {
        _clip!.seek(startAt);
        pos = startAt;
      }
      if (autoplay && !playing) {
        toggle();
      } else if (!autoplay && playing) {
        toggle();
      } else {
        notifyListeners();
      }
      return;
    }
    final gen = ++_generation;
    if (_stageItemId != item.id) {
      _stageItemId = null;
      stageActive = false;
      onStageSeek = null;
      onStageToggle = null;
    }
    current = item;
    error = null;
    boot = true;
    pos = startAt;
    dur = item.duration ?? 0;
    playing = autoplay;
    notifyListeners();
    final url = await _urlFor(item);
    if (gen != _generation) return;
    if (_url != null) revokeObjectUrl(_url!);
    _url = url;
    _clip?.dispose();
    _clip = url == null
        ? null
        : openAudioClip(url, volume: volume, equalizer: eq, onError: () {
            // 异步解码失败（2027-01-01）：文件在、后端开不出。
            // 只认当前条目，旧 clip 的迟到错误不许污染新条目。
            if (gen != _generation || current?.id != item.id) return;
            item.decodeError = const MediaryError(
              code: MediaryErrorCode.decodeFailed,
              message: '音频解码失败：播放后端打不开这个文件',
            );
            error = '解码失败：${item.name}';
            playing = false;
            notifyListeners();
          });
    boot = false;
    if (_clip == null) {
      playing = false;
      // url 为空且有本地路径 = 查实文件不在（_urlFor 已验存在）；
      // url 有、clip 开不出 = 解码失败，不许再冒充文件丢失。
      if (url == null && item.absPath != null) {
        item.missing = true;
        error = '文件已丢失：${item.name}（${item.absPath} 不在了，可能已删除或移动）';
      } else {
        item.missing = false;
        item.decodeError = const MediaryError(
          code: MediaryErrorCode.decodeFailed,
          message: '音频解码失败：播放后端打不开这个文件',
        );
        error = '解码失败：${item.name}';
      }
      notifyListeners();
      return;
    }
    item.missing = false;
    // 播放成功恢复：清解码失败状态（2027-01-01）。
    item.decodeError = null;
    _clip!.setRate?.call(rate);
    if (startAt > 0) _clip!.seek(startAt);
    if (autoplay) _clip!.play();
    playing = autoplay;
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

  /// 视频关影幕停播（2026-12-29 业主定，推翻此前关影幕转后台续播）：
  /// 点右上角关闭影幕就是停，不许转后台以音频形式继续自动播放。
  /// 当前条目与进度保留在播放条上呈暂停态，用户再点播放才续。
  void stopStageVideo(MediaItem item, double atSeconds) {
    if (current?.id != item.id) return;
    _generation++;
    _timer?.cancel();
    _clip?.dispose();
    _clip = null;
    if (_url != null) revokeObjectUrl(_url!);
    _url = null;
    boot = false;
    playing = false;
    pos = atSeconds;
    notifyListeners();
  }

  /// 开影幕接管：返回应继承的进度与播放状态，引擎 clip 暂停让位，
  /// 但 [playing] 意图不翻转——打开影幕不改变播放状态。
  ({double at, bool playing})? handoffToStage(MediaItem item) {
    if (current?.id != item.id) return null;
    final at = pos;
    final wasPlaying = playing;
    if (wasPlaying) _clip?.pause();
    return (at: at, playing: wasPlaying);
  }

  void toggle() {
    if (stageActive && onStageToggle != null) { onStageToggle!(); return; }
    final c = _clip;
    if (c == null) {
      final cur = current;
      // 关影幕停播后进度还留着，再点播放从停处续，不回开头。
      if (cur != null) playItem(cur, startAt: pos);
      return;
    }
    if (c.paused()) {
      if (dur > 0 && pos >= dur - 0.25) { c.seek(0); pos = 0; }
      c.play();
      playing = true;
    } else {
      c.pause();
      playing = false;
    }
    notifyListeners();
  }

  /// 试听/试放让位：卡片小播放不入队、不改队列当前项，只把正在响的
  /// 队列播放临时暂停。返回 true 表示确实暂停了，片段结束时调用方
  /// 须 [resumeAfterSnippet] 恢复；本来就暂停则什么都不动。
  bool suspendForSnippet() {
    if (!playing) return false;
    if (stageActive && onStageToggle != null) {
      onStageToggle!();
      return true;
    }
    final c = _clip;
    if (c == null) return false;
    c.pause();
    playing = false;
    notifyListeners();
    return true;
  }

  /// 片段结束恢复被 [suspendForSnippet] 暂停的队列播放。当前项已换
  /// （用户中途点了别的）时不恢复，免得把用户的新意图顶掉。
  void resumeAfterSnippet(String? itemId) {
    if (current?.id != itemId || playing) return;
    if (stageActive && onStageToggle != null) {
      onStageToggle!();
      return;
    }
    final c = _clip;
    if (c == null) return;
    c.play();
    playing = true;
    notifyListeners();
  }

  void seek(double seconds) {
    if (dur <= 0) return;
    final target = seconds.clamp(0.0, dur);
    if (stageActive && onStageSeek != null) { onStageSeek!(target); pos = target; notifyListeners(); return; }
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
    // 引擎层兜底吸附（2027-01-02 自由倍速）：调用方传什么都先落到
    // core/playback_rate.dart 的范围/步进网格再下发，越界值与浮点
    // 毛边不进解码器，也不进 rate 的相等判定。
    rate = snapPlaybackRate(r);
    _clip?.setRate?.call(rate);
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
    final nextIndex = q.nextIndex(delta);
    final item = q.items[nextIndex];
    q.jumpTo(nextIndex);
    if (!isPlayable(item)) return false;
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
    error = null;
    playing = false;
    pos = 0;
    dur = 0;
    notifyListeners();
  }
}
