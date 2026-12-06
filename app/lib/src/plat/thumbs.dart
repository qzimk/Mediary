/// 媒体探测边界：图片探针 / 矢量栅格化 / 视频取帧 / 音频解码 / PDF 首页。
///
/// 这几件事在浏览器里全都是"借平台能力"：`<img>` 认 svg 和 ico、`<video>`
/// 抽帧、`AudioContext` 解码、pdf.js 渲染。桌面端没有这些，于是各有各的
/// 降级：矢量图与视频、音频包络、PDF 首页在首版直接返回 null，缩略图管线
/// 见到 null 就给占位——卡片不会卡在转圈上。
library;

export 'types.dart';
export 'thumbs_io.dart' if (dart.library.js_interop) 'thumbs_web.dart';