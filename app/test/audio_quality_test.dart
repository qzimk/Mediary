import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/audio_quality.dart';

void main() {
  test('独占：wasapi + exclusive + 采样率跟随源', () {
    final p = mpvAudioProperties(
      const AudioQuality(mode: AudioOutputMode.exclusive),
      isWindows: true,
      isMacOS: false,
    );
    expect(p['ao'], 'wasapi');
    expect(p['audio-exclusive'], 'yes');
    expect(p['audio-samplerate'], '0');
    expect(p.containsKey('audio-format'), isFalse); // 位深不强制转换
  });

  test('自动/共享：不独占，不设未验证重采样属性（默认安全出声）', () {
    for (final mode in [AudioOutputMode.auto, AudioOutputMode.shared]) {
      final p = mpvAudioProperties(AudioQuality(mode: mode),
          isWindows: true, isMacOS: false);
      expect(p['audio-exclusive'], 'no');
      expect(p.containsKey('audio-swresample-o'), isFalse);
      expect(p.containsKey('audio-samplerate'), isFalse);
      expect(p.containsKey('audio-channels'), isFalse);
    }
  });

  test('Linux 独占不设 ao/exclusive', () {
    final p = mpvAudioProperties(
      const AudioQuality(mode: AudioOutputMode.exclusive),
      isWindows: false,
      isMacOS: false,
    );
    expect(p.containsKey('ao'), isFalse);
    expect(p.containsKey('audio-exclusive'), isFalse);
    expect(p.containsKey('audio-swresample-o'), isFalse);
  });

  test('归一化开关映射 replaygain', () {
    expect(
        mpvAudioProperties(const AudioQuality(normalize: true),
            isWindows: true, isMacOS: false)['replaygain'],
        'track');
    expect(
        mpvAudioProperties(const AudioQuality(),
            isWindows: true, isMacOS: false)['replaygain'],
        'no');
  });
}
