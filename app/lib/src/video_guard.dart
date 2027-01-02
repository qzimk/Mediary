// MED-IARY CONTRACT
// 职责：原生视频解码防护（2026-12-28 mov 解析闪退）。
// 边界：只修改本文件职责内逻辑；跨文件行为变化须同步调用方、实现与测试。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 原生视频解码防护（2026-12-28 mov 解析闪退）。
///
/// 背景：影幕视频走 media_kit/libmpv 原生解码 + ANGLE/D3D 表面。原生层
/// 崩溃 Dart 侧 catch 不住，进程直接没（日志停在
/// `media_kit: ANGLESurfaceManager: Direct3D Feature Level: 11_0` 后
/// Lost connection）。mov 是 QuickTime 容器，里面可能是 HEVC、ProRes、
/// DNxHD、Animation 等一堆编码，`hwdec=auto` 在 Windows 上走 d3d11va，
/// 冷门编码/驱动组合有把整个进程带走的风险。缩略图（ffmpeg 子进程）与
/// 索引探针（独立服务进程）崩了不连累应用，唯独影幕这一条在进程内。
///
/// 三道防线：
/// 1. 打开前探容器 fourcc：mov 里非 avc1/mp4v、或探不出编码，一律软解
///    （`hwdec=no`）+ 关 GPU 缩放着色器；mp4/m4v 探到冷门编码同样软解。
///    软解慢一点，但 libmpv 软解的崩溃面远小于硬解驱动链。
/// 2. 崩溃哨兵：原生 open 前把路径同步落盘（lsSet + flushPrefs），首帧
///    到达后清除。下次启动发现哨兵还在，说明上次打开它时进程异常退出，
///    把该路径进隔离名单——影幕直接落降级卡（系统播放器打开 / 软解重试），
///    不再自动重演闪退。误报（断电、强杀）也只是多一次手动重试。
/// 3. 后台预热不许拿 mov 赌：预热只挑 mp4/m4v 且不在隔离名单的，
///    用户没点开的文件不该有机会把应用带走（见 shell 预热选择）。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'plat/dom.dart';
import 'plat/files.dart';

/// 探针读的头/尾窗口。moov 可能在文件头（faststart）也可能在尾，
/// stsd 在 moov 里；两头各读 2MB 覆盖绝大多数，读不到按「探不出」处理。
const int _kProbeWindow = 2 * 1024 * 1024;

/// 已知走硬解稳妥的 fourcc（H.264 / MPEG-4 Part 2）。其余一律软解，
/// 包括 hevc（hvc1/hev1）：d3d11va 对 10bit/Dolby Vision 变体的
/// 驱动兼容性参差，mov 里的 HEVC 尤其常见（iPhone 拍摄）。
const Set<String> kHwdecSafeFourccs = {'avc1', 'mp4v', 'avc3'};

/// 音轨 stsd 的 fourcc，探针要跳过它们找视频轨。
const Set<String> _kAudioFourccs = {
  'mp4a', 'sowt', 'twos', 'in24', 'in32', 'fl32', 'fl64', 'alac',
  'ac-3', 'ec-3', 'Opus', 'fLaC', 'samr', 'sawb', '.mp3', 'lpcm',
};

/// 从一段容器字节里找第一个视频轨 stsd 的 fourcc。纯函数，可测。
///
/// stsd 结构：size(4) 'stsd' version/flags(4) entry_count(4)
/// 然后每个 entry：size(4) format(4)。只认第一个 entry 的 format，
/// 音轨的跳过继续找下一个 stsd。找不到返回 null（探不出）。
String? videoFourccFromBytes(Uint8List bytes) {
  // 'stsd' = 0x73 0x74 0x73 0x64
  for (var i = 4; i + 20 <= bytes.length; i++) {
    if (bytes[i] != 0x73 || bytes[i + 1] != 0x74 ||
        bytes[i + 2] != 0x73 || bytes[i + 3] != 0x64) {
      continue;
    }
    // entry_count 在 stsd 后 8 字节处；entry format 在其后 8 字节处。
    final countAt = i + 8;
    final entryCount = (bytes[countAt] << 24) |
        (bytes[countAt + 1] << 16) |
        (bytes[countAt + 2] << 8) |
        bytes[countAt + 3];
    if (entryCount <= 0 || entryCount > 64) continue;
    final formatAt = i + 16;
    if (formatAt + 4 > bytes.length) continue;
    final fourcc = String.fromCharCodes(bytes.sublist(formatAt, formatAt + 4));
    // format 必须是可打印 ASCII（或已知的带空格/点号变体），
    // 否则这处 'stsd' 只是数据里碰巧出现的四个字节。
    var printable = true;
    for (final c in fourcc.codeUnits) {
      if (c < 0x20 || c > 0x7e) printable = false;
    }
    if (!printable) continue;
    if (_kAudioFourccs.contains(fourcc)) continue;
    return fourcc;
  }
  return null;
}

/// 这个 fourcc 是否该软解。探不出（null）由调用方按容器决定。
bool isRiskyVideoFourcc(String? fourcc) =>
    fourcc == null || !kHwdecSafeFourccs.contains(fourcc);

class VideoGuardDecision {
  const VideoGuardDecision({required this.softwareDecode, this.fourcc});

  /// true 时 open 前设 `hwdec=no` 并关 GPU 缩放着色器。
  final bool softwareDecode;

  /// 探到的视频 fourcc；探不出为 null。
  final String? fourcc;
}

/// 打开原生播放器前的防护决策。只探 mp4 家族容器（mov/mp4/m4v/qt），
/// 其余容器（mkv/webm/avi…）维持原行为（hwdec auto），不扩大改动面。
Future<VideoGuardDecision> guardVideoOpen(String path, String ext) async {
  final e = ext.toLowerCase();
  if (e != 'mov' && e != 'qt' && e != 'mp4' && e != 'm4v') {
    return const VideoGuardDecision(softwareDecode: false);
  }
  String? fourcc;
  try {
    final head = await readFileRange(path, 0, _kProbeWindow);
    if (head != null) fourcc = videoFourccFromBytes(head);
    if (fourcc == null) {
      final size = (await localFileAt(path))?.size ?? 0;
      if (size > _kProbeWindow) {
        final tail = await readFileRange(
            path, size - _kProbeWindow, _kProbeWindow);
        if (tail != null) fourcc = videoFourccFromBytes(tail);
      }
    }
  } catch (_) {
    fourcc = null;
  }
  if (fourcc != null) {
    return VideoGuardDecision(
        softwareDecode: isRiskyVideoFourcc(fourcc), fourcc: fourcc);
  }
  // 探不出：mov 编码最杂，宁可软解；mp4/m4v 绝大多数是 H.264，
  // 维持硬解不牺牲 4K 播放的 CPU。
  return VideoGuardDecision(softwareDecode: e == 'mov' || e == 'qt');
}

/* ---------------- 崩溃哨兵 / 隔离名单 ---------------- */

const String _kSentinelKey = 'mediary.video.opening.v1';
const String _kQuarantineKey = 'mediary.video.quarantine.v1';

String _norm(String path) => path.replaceAll('\\', '/');

List<String> _quarantine() {
  try {
    final raw = jsonDecode(lsGet(_kQuarantineKey) ?? '[]');
    if (raw is List) return [for (final v in raw) if (v is String) v];
  } catch (_) {}
  return <String>[];
}

void _saveQuarantine(List<String> list) {
  // 封顶 50 条，旧的先出：隔离是防闪退循环，不是永久黑名单档案。
  final capped = list.length > 50 ? list.sublist(list.length - 50) : list;
  lsSet(_kQuarantineKey, jsonEncode(capped));
}

bool _recovered = false;

/// 启动后第一次查隔离时回收哨兵：哨兵还在 = 上次打开它时进程没活到
/// 首帧（原生崩溃/强杀/断电），该路径进隔离名单，哨兵清除。
void recoverVideoCrashSentinel() {
  if (_recovered) return;
  _recovered = true;
  final pending = lsGet(_kSentinelKey);
  if (pending == null || pending.isEmpty) return;
  final list = _quarantine();
  if (!list.contains(pending)) {
    list.add(pending);
    _saveQuarantine(list);
  }
  lsSet(_kSentinelKey, '');
  flushPrefs();
}

/// 这个路径是否在隔离名单（上次打开时应用异常退出）。
bool videoQuarantined(String path) {
  recoverVideoCrashSentinel();
  return _quarantine().contains(_norm(path));
}

/// 原生 open 前同步落盘哨兵。必须 flush：lsSet 默认 200ms 合并写，
/// 崩在合并窗口里哨兵就丢了，防线等于没有。
void markVideoOpening(String path) {
  lsSet(_kSentinelKey, _norm(path));
  flushPrefs();
}

/// 首帧到达 / 打开失败 / 正常关闭时清除自己的哨兵。
void clearVideoOpening(String path) {
  if (lsGet(_kSentinelKey) == _norm(path)) {
    lsSet(_kSentinelKey, '');
    flushPrefs();
  }
}

/// 用户显式软解重试：移出隔离名单。
void unquarantineVideo(String path) {
  final list = _quarantine()..remove(_norm(path));
  _saveQuarantine(list);
  flushPrefs();
}
