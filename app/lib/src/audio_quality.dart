import 'dart:convert';
import 'package:flutter/foundation.dart';

import 'plat/dom.dart';

/// 音质/输出模式（2026-12-28 业主定：解析硬件、发挥硬件最高水平）。
///
/// - [auto] 自动：共享输出 + 高质量重采样对齐设备格式，不抢设备；
/// - [exclusive] 独占：WASAPI 独占直通，绕过系统混音与系统重采样，
///   设备采样率跟随源文件（bit-perfect 路径）；代价是其它应用无声；
/// - [shared] 共享：明确走系统混音（兼容优先）。
enum AudioOutputMode { auto, exclusive, shared }

class AudioQuality {
  const AudioQuality({this.mode = AudioOutputMode.auto, this.normalize = false});

  final AudioOutputMode mode;

  /// 音量归一化（ReplayGain track）：按文件内嵌增益标签拉平响度。
  /// 无标签的文件不受影响；开启即非 bit-perfect。
  final bool normalize;

  static const _key = 'mediary.audio.quality.v1';

  static AudioQuality load() {
    try {
      final raw = jsonDecode(lsGet(_key) ?? '');
      if (raw is Map) {
        return AudioQuality(
          mode: AudioOutputMode.values.firstWhere(
            (m) => m.name == raw['mode'],
            orElse: () => AudioOutputMode.auto,
          ),
          normalize: raw['normalize'] == true,
        );
      }
    } catch (_) {}
    return const AudioQuality();
  }

  void save() => lsSet(
        _key,
        jsonEncode({'mode': mode.name, 'normalize': normalize}),
      );

  AudioQuality copyWith({AudioOutputMode? mode, bool? normalize}) =>
      AudioQuality(
        mode: mode ?? this.mode,
        normalize: normalize ?? this.normalize,
      );
}

/// 给 libmpv 的音频属性表。纯函数，可测。
///
/// 原则：能不转换就不转换。
/// - `audio-samplerate=0`：不钉死采样率，独占时设备跟随源，共享时跟随系统；
/// - 不设 `audio-format`：位深由源与设备协商，不强制浮点/整数转换；
/// - `audio-channels=auto-safe`：只用设备真支持的声道布局，不乱升/降混；
/// - 不设 `audio-swresample-o`：曾设 soxr 28bit，但 media_kit 的 libmpv
///   是否编入 libsoxr 未验证；未编入时重采样滤镜初始化失败会整条音频链
///   无声（2026-12-28 桌面实测默认档视频无音频）。默认档必须安全出声，
///   先恢复 mpv 默认重采样；soxr 待验证编入后再启用。
/// - EQ 非零、归一化开启、数字音量 <100 都会离开 bit-perfect，
///   这是用户显式选择，设置页文案已说明。
Map<String, String> mpvAudioProperties(
  AudioQuality q, {
  required bool isWindows,
  required bool isMacOS,
}) {
  // 默认档（auto/shared）只关独占+归一化，其余全走 mpv 默认——
  // 那是音质改动前能出声的配置，不拿未验证属性赌默认播放。
  final props = <String, String>{
    'replaygain': q.normalize ? 'track' : 'no',
    'replaygain-clip': 'no',
  };
  switch (q.mode) {
    case AudioOutputMode.exclusive:
      if (isWindows) props['ao'] = 'wasapi';
      if (isMacOS) props['ao'] = 'coreaudio';
      // Linux 无独占概念（PipeWire/ALSA 由系统调度），只保留高质量重采样。
      if (isWindows || isMacOS) {
        props['audio-exclusive'] = 'yes';
        props['audio-samplerate'] = '0'; // 设备跟随源，不钉死
        props['audio-channels'] = 'auto-safe';
      }
    case AudioOutputMode.shared:
    case AudioOutputMode.auto:
      if (isWindows || isMacOS) props['audio-exclusive'] = 'no';
  }
  return props;
}

Map<String, String> currentMpvAudioProperties() => mpvAudioProperties(
      AudioQuality.load(),
      isWindows: !kIsWeb && defaultTargetPlatform == TargetPlatform.windows,
      isMacOS: !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS,
    );
