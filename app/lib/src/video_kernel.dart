// MED-IARY CONTRACT
// 职责：应用级共享视频内核，影幕与卡片试放共用一路解码
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 应用级视频内核：一个 [Player] + 一个 [VideoController]，进程只建一次。
///
/// 影幕与卡片内试放共用这一路：同时只能一路解码（绿色约束），
/// 输出纹理只建一次（每开一次付 264–330ms 光栅，见原 preview 注释）。
/// 谁在用由 [activePath] 记账，旧使用者 dispose 时只停自己的那份。
///
/// 所有权与串行（2027-01-01 播 mp4 掉连接）：影幕翻页时新 State 的
/// initState 先于旧 State 的 dispose，预热/试放的异步 open 也可能与
/// 影幕 open 交错。旧写法各处 `unawaited(player.stop())` 后立刻
/// `player.open(...)`、且在旧视频还播着时改 hwdec 档位，stop/open/
/// 改档三件事在同一 mpv 句柄上竞态，原生层崩了就是 Lost connection
/// （日志：纹理建→释放→1920 重建→720 再建后掉线）。现统一走
/// [claim] 代次 + [serialized] 队列：过期代次的 open 直接跳过，
/// stop 永远排在下一个 open 前面，改档只发生在 stop 之后。
library;

import 'dart:async';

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

  /// 当前所有者代次。每次 [claim]/[release] 递增，旧代次的排队操作
  /// 执行时自检过期就跳过，不碰播放器。
  static int _generation = 0;
  static Future<void> _tail = Future<void>.value();

  /// 认领内核（影幕/试放等用户显式动作）。返回代次，后续所有
  /// open/stop 都带它；被后来者认领后本代次自动过期。
  static int claim(String path) {
    activePath = path;
    return ++_generation;
  }

  /// 仅空闲时认领（后台预热）：有人在用就不抢，返回 null。
  static int? claimIfIdle(String path) {
    if (activePath != null) return null;
    return claim(path);
  }

  static bool isCurrent(int generation) => generation == _generation;

  /// 把操作排进内核串行队列。轮到执行时若代次已过期，跳过并返回
  /// null——过期者的 open/stop/改档一律不许落到播放器上。
  static Future<T> _enqueue<T>(Future<T> Function() op) {
    final run = _tail.then((_) => op());
    // 队列尾巴吞掉异常，后一个操作不被前一个的失败堵死；
    // 调用方拿到的 run 仍带原异常。
    _tail = run.then<void>((_) {}, onError: (_) {});
    return run;
  }

  static Future<T?> serialized<T>(int generation, Future<T> Function() op) {
    return _enqueue(() async {
      if (!isCurrent(generation)) return null;
      return op();
    });
  }

  /// 释放所有权：代次作废，stop 排进队列（排在后来者的 open 前）。
  /// 不是当前所有者（已被翻页接管）则什么都不做——新所有者的 open
  /// 本身会替换旧媒体，旧者补一刀 stop 反而会停掉新视频。
  static void release(int generation, String path,
      {Future<void> Function()? stop}) {
    if (!isCurrent(generation) || activePath != path) return;
    _generation++;
    activePath = null;
    // stop 不带代次检查：它必须真执行且排在后来者的 open 前，
    // 不能因为后来者先 claim 就被当过期跳过。
    unawaited(_enqueue(() async {
      try {
        await (stop?.call() ?? player.stop());
      } catch (_) {}
    }));
  }

  /// 所有者打开媒体的唯一入口：队列内先 stop 旧一路，再 [prepare]
  /// （改解码档/装属性/落哨兵），最后 open。改 hwdec 档位绝不在
  /// 旧视频还播着时做——那会逼 mpv 在活纹理上重建 VO。
  /// 返回 false = 代次过期，本次打开被跳过。
  static Future<bool> openOwned(
    int generation,
    String path, {
    required bool play,
    Future<void> Function()? prepare,
    Future<void> Function(Player player)? afterOpen,
  }) async {
    final done = await serialized(generation, () async {
      try {
        await player.stop();
      } catch (_) {}
      await prepare?.call();
      if (!isCurrent(generation)) return false;
      await player.open(Media(path), play: play);
      await afterOpen?.call(player);
      return true;
    });
    return done ?? false;
  }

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
