// MED-IARY CONTRACT
// 职责：索引条目模型。
// 边界：只定义条目字段与序列化形状；扫描填充留在 scanner。
// 红线：字段只增不改名，旧缓存必须能读。
// 回归：dart analyze；dart test。
// END CONTRACT

// Mediary · 索引条目模型
//
// 2027-01-01 爬坡拆分第二块：自 bin/mediary_service.dart 机械搬移，
// 注释原样跟随、行为不变，无改名（Entry 本就是公开类，依赖
// QueryEntry / ImageMeta / AudioMeta 均已在 lib 内）。
// 回归：dart analyze bin lib test；dart test（service）对照拆分基线。

import 'audio_probe.dart';
import 'image_probe.dart';
import 'query.dart';

/* ------------------------------------------------------------------ */
/* 索引条目                                                            */
/* ------------------------------------------------------------------ */

class Entry implements QueryEntry {
  Entry({
    required this.path,
    required this.name,
    required this.dir,
    required this.size,
    required this.modifiedMs,
    this.shotMs,
    this.camera,
    this.width,
    this.height,
    this.dhash,
    this.dhash2,
    this.rgb,
    this.luma,
    this.audio,
    this.audioProbed = false,
  });

  final String path; // 绝对路径，统一使用正斜杠
  final String name;
  final String dir;
  final int size;
  final int modifiedMs;

  /// EXIF 拍摄时间（毫秒）。照片从手机/相机导出后 mtime 会被改写，
  /// 时间轴要按「什么时候拍的」排，而不是「什么时候拷进这台机器」。
  final int? shotMs;

  /// EXIF 里的相机标识，形如 "Apple iPhone 15 Pro"。
  final String? camera;

  /// 解码后的真实像素尺寸（已按 EXIF 方向摆正）。读不出图时为 null。
  final int? width;
  final int? height;

  /// 64 位差异哈希，存成 16 位十六进制串：**故意不存整数**。
  /// 前端是 dart2js，int 落到 JS number（53 位有效），64 位哈希会被悄悄截断，
  /// 于是「同一张图」在 Web 端算出另一个值。字符串在两端都无损。
  final String? dhash;

  /// 中央裁切后算的第二个 64 位 dHash，用来把「同一种界面的两张截图」分开。
  final String? dhash2;

  /// 平均色 0xRRGGBB。
  final int? rgb;

  /// 感知明度 0..100。
  final int? luma;

  /// 音频探针结果（时长 / 码率 / 采样率 / 响度 / 包络 / 标签）。
  /// 一次性挂上来，省得给每个字段都开一个参数位。
  final AudioMeta? audio;

  /// 视频音轨探过没有（探过仍无音频也要记，防每次扫描反复探）。
  final bool audioProbed;

  // ---- QueryEntry 的音频部分：全部从 [audio] 转出去 ----
  @override
  int? get durationMs => audio?.durationMs;
  @override
  int? get sampleRate => audio?.sampleRate;
  @override
  int? get bitrateKbps => audio?.bitrateKbps;
  @override
  String? get title => audio?.title;
  @override
  String? get artist => audio?.artist;
  @override
  String? get album => audio?.album;

  /// 补上像素元数据，返回新条目。扫描先记路径与 EXIF，解码结果稍后到，
  /// 所以必须有这一步——否则「先记账、后补算」的流水线收不回来。
  Entry withPixel(ImageMeta? m) => Entry(
        path: path,
        name: name,
        dir: dir,
        size: size,
        modifiedMs: modifiedMs,
        shotMs: shotMs,
        camera: camera,
        width: m?.width ?? width,
        height: m?.height ?? height,
        dhash: m?.dHashHex ?? dhash,
        dhash2: m?.centerHashHex ?? dhash2,
        rgb: m?.rgb24 ?? rgb,
        luma: m?.luma100 ?? luma,
        audio: audio,
        audioProbed: audioProbed,
      );

  /// 音频元数据补挂，返回新条目（与 [withPixel] 同理：先记账、后补算）。
  Entry withAudio(AudioMeta? m) => m == null
      ? this
      : Entry(
          path: path,
          name: name,
          dir: dir,
          size: size,
          modifiedMs: modifiedMs,
          shotMs: shotMs,
          camera: camera,
          width: width,
          height: height,
          dhash: dhash,
          dhash2: dhash2,
          rgb: rgb,
          luma: luma,
          audio: m,
          audioProbed: audioProbed,
        );

  Map<String, Object?> toJson() => {
        'p': path,
        'n': name,
        'd': dir,
        's': size,
        'm': modifiedMs,
        if (shotMs != null) 't': shotMs,
        if (camera != null && camera!.isNotEmpty) 'c': camera,
        if (width != null) 'W': width,
        if (height != null) 'H': height,
        if (dhash != null) 'x': dhash,
        if (dhash2 != null) 'x2': dhash2,
        if (rgb != null) 'g': rgb,
        if (luma != null) 'lu': luma,
        if (audio != null) 'au': audio!.toJson(),
        if (audioProbed) 'ap': 1,
      };

  static Entry? fromJson(Map<String, dynamic> m) {
    final p = m['p'];
    if (p is! String || p.isEmpty) return null;
    return Entry(
      path: p,
      name: (m['n'] as String?) ?? p.split('/').last,
      dir: (m['d'] as String?) ?? '',
      size: (m['s'] as num?)?.toInt() ?? 0,
      modifiedMs: (m['m'] as num?)?.toInt() ?? 0,
      shotMs: (m['t'] as num?)?.toInt(),
      camera: m['c'] as String?,
      width: (m['W'] as num?)?.toInt(),
      height: (m['H'] as num?)?.toInt(),
      dhash: m['x'] as String?,
      dhash2: m['x2'] as String?,
      rgb: (m['g'] as num?)?.toInt(),
      luma: (m['lu'] as num?)?.toInt(),
      audio: (m['au'] is Map)
          ? AudioMeta.fromJson((m['au'] as Map).cast<String, Object?>())
          : null,
      audioProbed: m['ap'] == 1,
    );
  }
}
