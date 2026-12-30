/// 应用级视频内核：一个 [Player] + 一个 [VideoController]，进程只建一次。
///
/// 影幕与卡片内试放共用这一路：同时只能一路解码（绿色约束），
/// 输出纹理只建一次（每开一次付 264–330ms 光栅，见原 preview 注释）。
/// 谁在用由 [activePath] 记账，旧使用者 dispose 时只停自己的那份。
library;

import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'plat/trace.dart';
import 'video_guard.dart';

class VideoKernel {
  VideoKernel._();

  static Player? _player;
  static VideoController? _controller;

  /// 共享内核当前装的是软解档还是硬解档（null = 还没装过）。
  static bool? softwareDecode;

  /// 内核当前打开的是哪个文件（影幕翻页/试放接管时防误停）。
  static String? activePath;

  static Player get player => _player ??=
      Player(configuration: const PlayerConfiguration(title: 'Mediary'));

  static VideoController get controller =>
      _controller ??= VideoController(player);

  /// 按防护决策装解码档（mov 冷门编码软解、其余硬解）。
  /// 档位没变不重设属性，重复设只是多几次 IPC。
  static Future<void> applyGuard(String path, String ext,
      {bool forceSoftware = false}) async {
    final guard = forceSoftware
        ? const VideoGuardDecision(softwareDecode: true)
        : await guardVideoOpen(path, ext);
    if (softwareDecode == guard.softwareDecode) return;
    final platform = player.platform;
    if (platform is! NativePlayer) return;
    softwareDecode = guard.softwareDecode;
    final properties = guard.softwareDecode
        ? const <String, String>{
            'hwdec': 'no',
            'scale': 'bilinear',
            'cscale': 'bilinear',
            'dscale': 'bilinear',
            'correct-downscaling': 'no',
            'sigmoid-upscaling': 'no',
            'deband': 'no',
            'hr-seek': 'yes',
          }
        : const <String, String>{
            'hwdec': 'auto',
            'scale': 'ewa_lanczos',
            'cscale': 'ewa_lanczos',
            'dscale': 'mitchell',
            'correct-downscaling': 'yes',
            'sigmoid-upscaling': 'yes',
            'deband': 'yes',
            'hr-seek': 'yes',
          };
    for (final entry in properties.entries) {
      try {
        await platform.setProperty(entry.key, entry.value);
      } catch (_) {}
    }
    traceLog('VGUARD ext=$ext fourcc=${guard.fourcc ?? '-'} '
        'soft=${guard.softwareDecode ? 1 : 0}');
  }
}
