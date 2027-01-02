// MED-IARY CONTRACT
// 职责：媒体探测边界：图片探针 / 矢量栅格化 / 视频取帧 / 音频解码 / PDF 首页。
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 媒体探测边界：图片探针 / 矢量栅格化 / 视频取帧 / 音频解码 / PDF 首页。
///
/// 这几件事在浏览器里全都是"借平台能力"：`<img>` 认 svg 和 ico、`<video>`
/// 抽帧、`AudioContext` 解码、pdf.js 渲染。桌面端没有这些，于是各有各的
/// 降级：矢量图与视频、音频包络、PDF 首页在首版直接返回 null，缩略图管线
/// 见到 null 就给占位——卡片不会卡在转圈上。
library;

export 'types.dart';
export 'thumbs_io.dart' if (dart.library.js_interop) 'thumbs_web.dart';