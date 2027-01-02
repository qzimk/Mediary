// MED-IARY CONTRACT
// 职责：EXIF 方向「烘」进像素。
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// EXIF 方向「烘」进像素。
///
/// **当前管线不调用它**：实测 Windows 桌面的解码链（Skia/Impeller）已经按
/// EXIF 0x0112 把照片摆正了（400×300 存像素 + orientation=6 的样张，解出来
/// 就是竖的 300×400）。再转一次会多转 90°，看起来像「转了 180°」。
///
/// 保留它是为了两件事：一是给「引擎不认方向」的平台留退路（Web 端或将来换
/// 解码后端时先跑 `test/orient_test.dart` 确认），二是那份方向矩阵有断言钉着，
/// 免得哪天又要手写一遍。要启用，就在解码后判断当前引擎是否已经摆正。
///
/// 用 `PictureRecorder` 画一张新的，而不是在 UI 上套 `Transform`：方向一旦进到
/// 像素里，尺寸、1:1、拖动边界、卡片长宽比全部自动正确；套 Transform 则要在每个
/// 用到宽高的地方判断「这对宽高是不是被换过」，那才是 bug 温床。
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

/// 方向码 1–8，语义见 EXIF 规范 0x0112。<=1 直接返回原图（不动它）。
Future<ui.Image> orientImage(ui.Image src, int o) async {
  if (o <= 1) return src;
  final w = src.width.toDouble();
  final h = src.height.toDouble();
  // 5–8 是转置类，输出宽高互换。
  final swap = o >= 5;
  final outW = (swap ? h : w).round();
  final outH = (swap ? w : h).round();

  // x' = a·x + c·y + tx ; y' = b·x + d·y + ty
  double a = 1, b = 0, c = 0, d = 1, tx = 0, ty = 0;
  switch (o) {
    case 2: // 水平镜像
      a = -1;
      tx = w;
    case 3: // 180°
      a = -1;
      d = -1;
      tx = w;
      ty = h;
    case 4: // 垂直镜像
      d = -1;
      ty = h;
    case 5: // 转置
      a = 0;
      b = 1;
      c = 1;
      d = 0;
    case 6: // 顺时针 90°（手机竖拍最常见）
      a = 0;
      b = 1;
      c = -1;
      d = 0;
      tx = h;
    case 7: // 反转置
      a = 0;
      b = -1;
      c = -1;
      d = 0;
      tx = h;
      ty = w;
    case 8: // 逆时针 90°
      a = 0;
      b = -1;
      c = 1;
      d = 0;
      ty = w;
  }

  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.transform(Float64List.fromList(<double>[
    a, b, 0, 0, //
    c, d, 0, 0, //
    0, 0, 1, 0, //
    tx, ty, 0, 1, //
  ]));
  canvas.drawImage(src, ui.Offset.zero, ui.Paint());
  final pic = recorder.endRecording();
  final out = await pic.toImage(outW, outH);
  pic.dispose();
  src.dispose();
  return out;
}