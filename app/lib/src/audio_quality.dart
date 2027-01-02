// MED-IARY CONTRACT
// 职责：维护 audio_quality.dart 已声明的公开接口及其现有单一职责。
// 边界：只修改本文件职责内逻辑；跨文件行为变化须同步调用方、实现与测试。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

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
/// - 必须重采样时用 soxr 28bit 精度 + 高通三角抖动（FFmpeg resampler
///   文档：precision 28 = SoX Very High Quality）。libmpv 若未编入 soxr，
///   该项会被忽略/回退默认重采样，不影响播放（桌面待实测确认）。
/// - EQ 非零、归一化开启、数字音量 <100 都会离开 bit-perfect，
///   这是用户显式选择，设置页文案已说明。
Map<String, String> mpvAudioProperties(
  AudioQuality q, {
  required bool isWindows,
  required bool isMacOS,
}) {
  // 默认档（auto/shared）只关独占+归一化，其余全走 mpv 默认——
  // 那是音质改动前能出声的配置，不拿未验证属性赌默认播放。
  // soxr 未验证 media_kit libmpv 是否编入，未编入时音频链整条无声。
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
        props['audio-samplerate'] = '0';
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
