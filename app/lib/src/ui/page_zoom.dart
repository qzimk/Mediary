import 'dart:math' as math;
import 'dart:ui' show Offset, Size;

/// 页内缩放的纯数学（放映/阅读/图片影幕共用，回归测试钉住）。
///
/// 借鉴成熟做法，不自创公式：
/// * 锚点缩放与 Flutter `InteractiveViewer` / pdfrx
///   `zoomOnLocalPosition` 同一口径：光标下的内容点缩放前后钉在
///   同一视口坐标，`o' = anchor - (anchor - o) * k`
///   （o = 内容左上角视口坐标，k = 新旧倍率比）。
/// * 滚轮倍率走指数曲线（d3-zoom / React Flow 同族）：
///   `exp(-deltaY * 0.0016)`。旧系数 0.0022 一格 120 单位跳
///   1.30 倍太狠（业主报「不灵敏准确」）；0.0016 一格约 1.21 倍，
///   53 单位的鼠标一格约 1.09 倍，触控板小步进连续跟手。
/// * 平移严格夹取：缩放后内容比视口大时边缘不许越过视口边缘
///   （Acrobat/PowerPoint 放映口径），比视口小时居中——不飞出、
///   不留白边失控。

/// 滚轮一格的缩放倍率（[deltaY] 为 PointerScrollEvent.scrollDelta.dy）。
double wheelZoomFactor(double deltaY) =>
    math.exp(-deltaY * 0.0016).clamp(0.5, 2.0);

/// 以视口坐标 [anchor] 为不动点、倍率比 [k] 缩放后的内容左上角。
Offset zoomAnchorOffset({
  required Offset offset,
  required Offset anchor,
  required double k,
}) =>
    Offset(
      anchor.dx - (anchor.dx - offset.dx) * k,
      anchor.dy - (anchor.dy - offset.dy) * k,
    );

/// 把内容左上角 [offset] 夹回合法范围：内容（[scaled]）比视口
/// （[viewport]）大时边缘贴齐不越界，小则居中。
Offset clampPageOffset({
  required Offset offset,
  required Size viewport,
  required Size scaled,
}) {
  double axis(double o, double view, double content) {
    if (content <= view) return (view - content) / 2;
    return o.clamp(view - content, 0.0);
  }

  return Offset(
    axis(offset.dx, viewport.width, scaled.width),
    axis(offset.dy, viewport.height, scaled.height),
  );
}

/// 一页完整适配视口的尺寸：高宽比 [ratio]（高/宽），四周留 [pad]。
Size fitPageSize({
  required Size viewport,
  required double ratio,
  double pad = 32,
}) {
  final availW = math.max(120.0, viewport.width - pad * 2);
  final availH = math.max(120.0, viewport.height - pad);
  final w = math.min(availW, availH / ratio);
  return Size(w, w * ratio);
}
