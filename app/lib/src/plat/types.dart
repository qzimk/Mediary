// MED-IARY CONTRACT
// 职责：平台层的共享类型。
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 平台层的共享类型。
///
/// 这里只放**纯 Dart** 的数据结构：Web 实现和桌面实现都将它们填满，调用方
/// 只认这里的签名。之所以集中在一个文件，是因为 `x_io.dart` / `x_web.dart`
/// 是条件导出的两份实现，一旦各自的类型声明有了偏差，编译期就会以
/// "两份实现导出同名不同类型" 的形式炸掉，而且报错位置离成因很远。
library;

import 'dart:typed_data';

/// 用户挑进来的一个本地文件。
///
/// Web 侧包着一个 `web.File`（只读句柄，字节要异步读）；桌面侧包着一个
/// `dart:io` 的路径。两者的共同点只有这五个成员，业务代码只该用这五个。
abstract class PickedFile {
  String get name;

  /// 相对所在根目录的路径，永远用 `/` 分隔，首段是根目录名
  /// （与浏览器 `webkitRelativePath` 同形）。
  String get relativePath;

  int get size;

  DateTime get lastModified;

  Future<Uint8List> readBytes();
}

/// 一次 HTTP 请求的文本结果。
class HttpText {
  const HttpText(this.status, this.body);
  final int status;
  final String body;
}

/// 一次 HTTP 请求的二进制结果。
class HttpBytes {
  const HttpBytes(this.status, this.bytes);
  final int status;
  final Uint8List bytes;
}

/// 平台「在系统里打开」类操作的结果。
///
/// 比 bool 多两态：界面要能区分「文件没了」「这个平台做不到」「调起了但失败」，
/// 否则只能给一句含糊的“打开失败”，用户不知道该去修路径还是换平台。
enum ExternalOpenResult { ok, missing, unsupported, failed }

/// 图片的固有尺寸，外加一张很小的采样图。
///
/// 采样图给「主色 / 构图重心 / 画面评分」用。Web 侧来自 canvas，桌面侧来自
/// 一次 32px 宽的解码——两边都是 RGBA，尺寸由 [sampleW] / [sampleH] 给出，
/// 调用方**不要**假设它一定是 32×32。
class ImageProbe {
  const ImageProbe({
    required this.width,
    required this.height,
    this.sample,
    this.sampleW = 0,
    this.sampleH = 0,
  });

  final int width;
  final int height;
  final Uint8List? sample;
  final int sampleW;
  final int sampleH;
}

/// 把「Flutter 编解码器不认识、浏览器却认识」的图（svg / ico）栅格化的结果。
class RasterImage {
  const RasterImage({
    required this.png,
    required this.width,
    required this.height,
    this.sample,
    this.sampleW = 0,
    this.sampleH = 0,
  });

  /// 一张普通 PNG。
  final Uint8List png;

  /// 栅格化前的固有尺寸（svg 取 viewBox，ico 取第一帧）。用于卡片比例。
  final int width;
  final int height;

  final Uint8List? sample;
  final int sampleW;
  final int sampleH;
}

/// 视频取帧器。
///
/// Web 侧是 `<video>` + canvas；桌面侧是 ffmpeg 子进程（见 `thumbs_io.dart`），
/// 每次取帧是一次进程调用，所以桌面只抽少量候选。
abstract class VideoSampler {
  int get width;
  int get height;

  /// 秒。未知时为 0。
  double get duration;

  /// 挑封面时最多试几个时刻。桌面每次取帧都要起一次进程，给 3 个就够。
  int get analysisSamples => 6;

  /// 取帧器自己会挑"代表帧"（ffmpeg `thumbnail` 滤镜）。
  ///
  /// 为真时管线不再逐个时刻取帧打分 —— 那样每个视频要起 4 次进程、1.2 秒，
  /// 一屏十个视频就是十几秒的"迟迟给不出"。让 ffmpeg 在内部一次解出候选并挑
  /// 最不雷同/最不空白的那帧，只用起 1 次进程。
  bool get picksOwnCover => false;

  /// 跳到 [seconds] 并把当前帧画成 [size]×[size] 的 RGBA（分析用）。
  /// 拿不到这一帧时返回 null。
  Future<Uint8List?> frameRgba(double seconds, int size);

  /// 跳到 [seconds] 并导出 [width]×[height] 的 JPEG 字节（封面用）。
  Future<Uint8List?> coverJpeg(
    double seconds,
    int width,
    int height, {
    double quality,
  });

  Future<void> dispose();
}

/// 文档首页渲染结果（PDF 预览用）。
class PageRender {
  const PageRender({
    required this.png,
    required this.width,
    required this.height,
  });
  final Uint8List png;
  final double width;
  final double height;
}

/// 十段均衡器的中心频率（Hz）。界面、预设与原生滤镜共用同一份顺序。
const audioEqualizerFrequencies = <int>[
  31,
  62,
  125,
  250,
  500,
  1000,
  2000,
  4000,
  8000,
  16000,
];

/// 增益单位是 dB；0 表示这一段不改变声音。
const audioEqualizerPresets = <String, List<double>>{
  '原声': <double>[0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
  '低音增强': <double>[6, 5, 3, 1, 0, -1, 0, 1, 2, 2],
  '人声': <double>[-2, -1, 0, 1, 3, 4, 3, 1, 0, -1],
  '摇滚': <double>[4, 3, 1, 0, -1, 1, 3, 4, 4, 3],
  '明亮': <double>[-1, -1, 0, 0, 1, 2, 3, 4, 5, 5],
};

String audioEqualizerPresetFor(List<double> gains) {
  for (final entry in audioEqualizerPresets.entries) {
    var matches = gains.length == entry.value.length;
    for (var i = 0; matches && i < gains.length; i++) {
      if ((gains[i] - entry.value[i]).abs() > 0.01) matches = false;
    }
    if (matches) return entry.key;
  }
  return '自定义';
}

/// 生成 libmpv 的 FFmpeg 音频滤镜。全零或空列表表示完全旁路均衡器。
String buildAudioEqualizerFilter(List<double> gains) {
  if (gains.isEmpty || gains.every((gain) => gain.abs() < 0.01)) return '';
  assert(gains.length == audioEqualizerFrequencies.length);
  final filters = <String>[];
  for (var i = 0; i < audioEqualizerFrequencies.length; i++) {
    final gain = gains[i].clamp(-12.0, 12.0).toDouble();
    filters.add(
      'equalizer=f=${audioEqualizerFrequencies[i]}:width_type=o:w=1:g=${gain.toStringAsFixed(2)}',
    );
  }
  return 'lavfi=[${filters.join(',')}]';
}

/// 一个隐藏的音频播放句柄。
///
/// 做成函数字段而不是抽象类：Web 侧要包住 `HTMLAudioElement` 的十几个成员，
/// 桌面侧则包住 libmpv，一个朴素的记录类比继承链更省事，也更容易在两边
/// 保持完全一致的形状。
class AudioClip {
  const AudioClip({
    required this.play,
    required this.pause,
    required this.seek,
    required this.setVolume,
    this.setEqualizer,
    required this.position,
    required this.duration,
    required this.paused,
    required this.dispose,
    this.setRate,
  });

  final Future<void> Function() play;
  final void Function() pause;
  final void Function(double seconds) seek;
  final void Function(double volume) setVolume;

  /// 十段增益（dB），顺序见 [audioEqualizerFrequencies]。null 表示平台不支持。
  final Future<void> Function(List<double> gains)? setEqualizer;

  /// 播放速率（1.0 = 原速）。后端不支持时为空，界面上的速率菜单就不出现。
  final void Function(double rate)? setRate;

  /// 播放头位置（秒）。
  final double Function() position;

  /// 总时长（秒）。未知时返回 0。
  final double Function() duration;

  final bool Function() paused;
  final void Function() dispose;
}
