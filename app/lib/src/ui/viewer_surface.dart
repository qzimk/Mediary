// MED-IARY CONTRACT
// 职责：维护 viewer_surface.dart 已声明的公开接口及其现有单一职责。
// 边界：构建层只装配与呈现；重活进调度器/isolate，监听与控制器随生命周期释放。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../design/tokens.dart';
import '../theme.dart';
import 'page_zoom.dart';

/// 缩放档位。
enum ViewFit {
  /// 整张图塞进窗口（默认）。
  fit,

  /// 一个图像像素对一个物理像素。修图/查细节时唯一可信的档位。
  actual,

  /// 铺满窗口，超出的部分可以拖着看。
  fill,
}

/// 一个最小的「看片内核」：图像/矢量共用。
///
/// 2026-12-06 重写平移/缩放。
///
/// 之前这一层包着 `InteractiveViewer`，用 `constrained: false` + 初始矩阵
/// 居中。它在第一下拖动时会把矩阵重新夹到「边界矩形」里：内容比视口小时
/// 直接被吸附到左上角，用户看到的就是「一按住往左拖，图片整张跳到左边」，
/// 而且位移不是 1:1 跟手，像被放大过一样灵敏。这个夹取在 InteractiveViewer
/// 里没有开关，所以这里自己接管：
///
/// * 位移严格等于指针位移（1:1 跟手，不放任何系数）。
/// * 缩放只夹比例，不夹位置；图片可以被拖到任意位置，但至少留 96px 在
///   视口里，不会「拖丢」。
/// * 滚轮以光标为锚点缩放（鼠标指着哪就放大哪），指数曲线。
class ViewerSurface extends StatefulWidget {
  const ViewerSurface({
    super.key,
    required this.contentSize,
    required this.content,
    this.minScale = 0.02,
    this.maxScale = 12,
    this.initial = ViewFit.fit,
  });

  /// 内容在 scale=1 时的逻辑尺寸。图像传 `像素 / dpr`，矢量传设计尺寸。
  final Size contentSize;
  final Widget content;
  final double minScale;
  final double maxScale;
  final ViewFit initial;

  @override
  State<ViewerSurface> createState() => _ViewerSurfaceState();
}

class _ViewerSurfaceState extends State<ViewerSurface> {
  /// 当前缩放。
  double _s = 1;

  /// 内容左上角在视口坐标系里的位置。
  Offset _o = Offset.zero;

  /// 当前档位；null = 用户手动缩放过，不再冒充某个档位。
  ViewFit? _fit = ViewFit.fit;

  Size _viewport = Size.zero;
  Size _content = Size.zero;
  bool _placed = false;
  bool _dragging = false;
  double _dragScaleStart = 1;

  /// 缩放后的内容尺寸。
  Size get _scaled => Size(_content.width * _s, _content.height * _s);

  /// 给底部胶囊显示的百分比（相对 1:1）。
  double get _pct => _s;

  @override
  void didUpdateWidget(ViewerSurface old) {
    super.didUpdateWidget(old);
    if (old.contentSize != widget.contentSize) {
      // 换了一张图：回到「适应」，位置重算。
      _content = widget.contentSize;
      _fit = widget.initial;
      _placed = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _apply(widget.initial);
      });
    }
  }

  double _scaleFor(ViewFit f) {
    final v = _viewport, c = _content;
    if (c.width <= 0 || c.height <= 0 || v.width <= 0 || v.height <= 0)
      return 1;
    switch (f) {
      case ViewFit.fit:
        return math.min(v.width / c.width, v.height / c.height);
      case ViewFit.fill:
        return math.max(v.width / c.width, v.height / c.height);
      case ViewFit.actual:
        return 1;
    }
  }

  void _apply(ViewFit f) {
    if (_content.isEmpty || _viewport.isEmpty) return;
    _fit = f;
    _s = _scaleFor(f).clamp(widget.minScale, widget.maxScale);
    // 居中：内容比视口小时居中，比视口大时从左上开始（可拖）。
    final sc = _scaled;
    _o = Offset(
      sc.width <= _viewport.width ? (_viewport.width - sc.width) / 2 : 0,
      sc.height <= _viewport.height ? (_viewport.height - sc.height) / 2 : 0,
    );
    _clampOffset();
    setState(() {});
  }

  /// 至少留 96px 内容在视口里，避免整张图被拖出可见区域。
  void _clampOffset() {
    final sc = _scaled;
    const keep = 96.0;
    final minX = -sc.width + keep;
    final maxX = _viewport.width - keep;
    final minY = -sc.height + keep;
    final maxY = _viewport.height - keep;
    double x = _o.dx, y = _o.dy;
    if (sc.width <= keep * 2) {
      x = ((_viewport.width - sc.width) / 2);
    } else {
      x = x.clamp(minX, maxX);
    }
    if (sc.height <= keep * 2) {
      y = ((_viewport.height - sc.height) / 2);
    } else {
      y = y.clamp(minY, maxY);
    }
    _o = Offset(x, y);
  }

  /// 以 [anchor]（视口坐标）为不动点缩放到 [ns]。
  void _scaleTo(double ns, Offset anchor) {
    final s2 = ns.clamp(widget.minScale, widget.maxScale);
    if ((s2 - _s).abs() < 1e-6) return;
    final k = s2 / _s;
    // 锚点下的内容点缩放前后钉在同一视口坐标（page_zoom 纯函数）。
    _o = zoomAnchorOffset(offset: _o, anchor: anchor, k: k);
    _s = s2;
    _fit = null;
    _clampOffset();
    setState(() {});
  }

  void _onSignal(PointerSignalEvent e) {
    if (e is! PointerScrollEvent) return;
    // 不同鼠标一格滚 53 或 120 单位，线性步进会一格跳太狠，用指数曲线。
    final factor = wheelZoomFactor(e.scrollDelta.dy);
    _scaleTo(_s * factor, e.localPosition);
  }

  void _onDoubleTap() {
    _apply(_fit == ViewFit.actual ? ViewFit.fit : ViewFit.actual);
  }

  /// 手动缩放后档位芯片必须熄灭，否则「适应」亮着、画面却不是适应。

  void _onScaleStart(ScaleStartDetails d) {
    _dragScaleStart = _s;
    if (!_dragging) setState(() => _dragging = true);
  }

  void _onScaleUpdate(ScaleUpdateDetails d) {
    // 捏合（触控板双指 / 触摸屏）才改比例；鼠标拖动 pointerCount 恒为 1，
    // 这里就走纯平移，位移和指针完全一致。
    if (d.pointerCount >= 2 && d.scale != 1.0) {
      _scaleTo(_dragScaleStart * d.scale, d.localFocalPoint);
      return;
    }
    final next = _o + d.focalPointDelta;
    _o = next;
    _clampOffset();
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final v = Size(box.maxWidth, box.maxHeight);
        final sizeChanged = v != _viewport && _viewport != Size.zero;
        _viewport = v;
        if (widget.contentSize != _content) _content = widget.contentSize;
        if (!_placed) {
          // 首帧同步落位：旧版 postFrame 才 apply，第一帧以 scale=1
          // 左上角闪一下再跳到适应，pptx 这种 1280 宽内容最明显。
          _placed = true;
          _fit = widget.initial;
          _s = _scaleFor(_fit!).clamp(widget.minScale, widget.maxScale);
          final sc0 = _scaled;
          _o = Offset(
            sc0.width <= v.width ? (v.width - sc0.width) / 2 : 0,
            sc0.height <= v.height ? (v.height - sc0.height) / 2 : 0,
          );
          _clampOffset();
        } else if (sizeChanged && _fit != null) {
          // 窗口变尺寸：还停在某个档位就按新视口重算该档；手动缩放过
          // （_fit==null）只夹位置，不把用户缩放打回适应。
          _s = _scaleFor(_fit!).clamp(widget.minScale, widget.maxScale);
          final sc0 = _scaled;
          _o = Offset(
            sc0.width <= v.width ? (v.width - sc0.width) / 2 : _o.dx,
            sc0.height <= v.height ? (v.height - sc0.height) / 2 : _o.dy,
          );
          _clampOffset();
        } else if (sizeChanged) {
          _clampOffset();
        }
        final sc = _scaled;
        return Stack(
          children: [
            Positioned.fill(
              child: ClipRect(
                child: MouseRegion(
                  cursor: _dragging
                      ? SystemMouseCursors.grabbing
                      : SystemMouseCursors.grab,
                  child: Listener(
                    onPointerSignal: _onSignal,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onDoubleTap: _onDoubleTap,
                      onScaleStart: _onScaleStart,
                      onScaleUpdate: _onScaleUpdate,
                      onScaleEnd: (_) => setState(() => _dragging = false),
                      child: Stack(
                        children: [
                          // 内容按原始尺寸排版再整体 Transform 缩放。
                          // 旧版只把 Positioned 框放大：位图会填满框所以
                          // 看不出来，pptx 矢量形状坐标不跟缩放，放大时
                          // 白纸变大、形状原地不动——就是「缩放混乱」。
                          Positioned(
                            left: _o.dx,
                            top: _o.dy,
                            width: sc.width,
                            height: sc.height,
                            child: RepaintBoundary(
                              child: Transform.scale(
                                scale: _s,
                                alignment: Alignment.topLeft,
                                child: SizedBox(
                                  width: _content.width,
                                  height: _content.height,
                                  child: widget.content,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(right: 20, bottom: 12, child: _bar()),
          ],
        );
      },
    );
  }

  Widget _bar() {
    final pct = (_pct * 100).round();
    return Row(
      children: [
        _VChip(
            label: '适应',
            active: _fit == ViewFit.fit,
            onTap: () => _apply(ViewFit.fit)),
        const SizedBox(width: 4),
        _VChip(
            label: '1:1',
            active: _fit == ViewFit.actual,
            onTap: () => _apply(ViewFit.actual)),
        const SizedBox(width: 4),
        _VChip(
            label: '填充',
            active: _fit == ViewFit.fill,
            onTap: () => _apply(ViewFit.fill)),
        const SizedBox(width: 8),
        Container(
          height: 30,
          padding: const EdgeInsets.symmetric(horizontal: 9),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: Pal.veilStrong,
            borderRadius: BorderRadius.circular(Radii.control),
            border: Border.all(color: Pal.veilPress),
          ),
          child: Text(
            '$pct%',
            style: TextStyle(
                fontSize: 12,
                color: Pal.text,
                fontFeatures: [FontFeature.tabularFigures()]),
          ),
        ),
      ],
    );
  }
}

class _VChip extends StatelessWidget {
  const _VChip(
      {required this.label, required this.active, required this.onTap});
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 30,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active ? Pal.outline : Pal.veilStrong,
          borderRadius: BorderRadius.circular(Radii.control),
          border: Border.all(color: active ? Pal.accentLine : Pal.veilPress),
        ),
        child: Text(
          label,
          style:
              TextStyle(fontSize: 12, color: active ? Pal.accent2 : Pal.text),
        ),
      ),
    );
  }
}
