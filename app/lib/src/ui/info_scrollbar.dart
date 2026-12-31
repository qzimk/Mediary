import 'package:flutter/material.dart';

import '../design/tokens.dart';
import '../theme.dart';

/// 信息栏小滚动条的一个章节刻点：分区标题 + 分区在滚动内容里的锚点。
class InfoSectionMark {
  const InfoSectionMark(this.title, this.anchor);
  final String title;
  final GlobalKey anchor;
}

/// 信息栏专用小滚动条（2026-12-31 业主定方案 1+2）。
///
/// 与文件视图的大滚动条（SlimScrollbar）不共用组件：那条带时间刻度与
/// 悬停读数，信息量为文件视图设计；信息栏是窄长属性区，坐标系换成
/// 自己的分区。语言统一：滑轨 + 位置线、token 配色。
///
/// 1. 章节位置线：滑轨按分区（本机位置/信息/标签/所在集合/同目录文件/
///    相似文件/文件能力/关注度）打矩形刻度——刻度向左超出滑轨宽度，
///    是提示刻度不是按钮（矩形潜规则：可读不可操控，业主定），
///    不做大圆点、不单独接点击；拖动/悬停时左侧浮出当前分区名。
/// 2. 悬停才显形：平时只有一条细位置线贴右缘；鼠标进信息栏
///    （[expanded] 由父级 MouseRegion 给）展开成可拖滑轨。
/// 形态（业主定）：窄矩形滑轨、半透明三档（常态/悬停/拖动），
/// 无圆角胶囊；拖动抓取偏移 1:1 跟手、无动画无缓动。
class InfoScrollbar extends StatefulWidget {
  /// 滑轨热区宽度：右侧塞入的这个元素占多少，信息栏内容就向左推多少
  /// （2026-12-31 业主定）。内容右 padding = 原边距 + [hotWidth]，
  /// 原边距改量到热区左缘；刻度向左伸到距右界 [tickReach]，
  /// 与内容净距 = 原边距 + hotWidth - tickReach，不遮挡不贴边。
  static const double hotWidth = 14;

  /// 刻度左缘距信息栏右界：右内距 2 + 刻度宽 8。
  static const double tickReach = 10;

  const InfoScrollbar({
    super.key,
    required this.controller,
    required this.viewportKey,
    required this.sections,
    required this.expanded,
  });

  final ScrollController controller;

  /// 滚动视口的 key：量分区锚点相对视口的位置用。
  final GlobalKey viewportKey;
  final List<InfoSectionMark> sections;

  /// 鼠标在信息栏内（父级感知）：展开滑轨；离开收回细位置线。
  final bool expanded;

  @override
  State<InfoScrollbar> createState() => _InfoScrollbarState();
}

class _InfoScrollbarState extends State<InfoScrollbar> {
  bool _dragging = false;
  bool _trackHover = false;

  /// 拖动抓取点距位置线顶的偏移：拖动全程指针与位置线 1:1，
  /// 不按比例换算（旧 seek 指针与滑块中心不对位，手感不跟手）。
  double _grabDy = 0;

  /// 悬停/拖动指针在滑轨上的纵坐标（相对滑轨顶），浮名按它定分区。
  double? _pointerY;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onScroll);
  }

  @override
  void didUpdateWidget(covariant InfoScrollbar old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_onScroll);
      widget.controller.addListener(_onScroll);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onScroll);
    super.dispose();
  }

  void _onScroll() {
    if (mounted) setState(() {});
  }

  /// 各分区在滚动内容里的起始偏移（锚点相对视口 + 当前偏移）。
  /// 锚点不在树里（同目录为空被整组撤下等）的分区跳过。
  List<(String, double)> _sectionOffsets() {
    final c = widget.controller;
    if (!c.hasClients) return const [];
    final viewport =
        widget.viewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (viewport == null || !viewport.attached) return const [];
    final out = <(String, double)>[];
    for (final s in widget.sections) {
      final box = s.anchor.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.attached) continue;
      final dy = box.localToGlobal(Offset.zero, ancestor: viewport).dy;
      out.add((s.title, c.offset + dy));
    }
    return out;
  }

  /// 按位置线顶位置定偏移：拖动 1:1 的换算只走这一条。
  void _seekThumbTop(double thumbTop, double trackH, double thumbH) {
    final c = widget.controller;
    if (!c.hasClients) return;
    final travel = trackH - thumbH;
    if (travel <= 0) return;
    final frac = (thumbTop / travel).clamp(0.0, 1.0);
    c.jumpTo(frac * c.position.maxScrollExtent);
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    if (!c.hasClients || !c.position.hasContentDimensions) {
      // 首帧滚动位置还没量好：下一帧重画，不读未就绪的 extent。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
      return const SizedBox.shrink();
    }
    final pos = c.position;
    final max = pos.maxScrollExtent;
    if (max <= 0) return const SizedBox.shrink();
    final viewportH = pos.viewportDimension;
    final totalH = max + viewportH;
    final sections = _sectionOffsets();
    final active = widget.expanded || _dragging || _trackHover;

    return LayoutBuilder(
      builder: (context, constraints) {
        final trackH = constraints.maxHeight;
        final thumbH = (trackH * viewportH / totalH).clamp(24.0, trackH);
        final thumbTop = (trackH - thumbH) * (c.offset / max).clamp(0.0, 1.0);

        // 当前分区：最后一个起始偏移已越过探针的分区。
        // 悬停/拖动时探针 = 指针落点对应的内容位置（比例 × 内容总高），
        // 不再加视口三分之一——旧探针在顶部就越过第二个分区，
        // 「本机位置」永远显示不出来；无指针时探针 = 偏移 + 视口三分之一。
        // 首尾钉死：滚到顶/指针到顶必是首分区，滚到底/指针到底必是
        // 末分区（末分区起始偏移可能大于 maxScrollExtent，探针够不着，
        // 「关注度」同样显示不出来）。
        String? currentTitle;
        final pointerFrac = _pointerY != null && (_dragging || _trackHover)
            ? (_pointerY! / trackH).clamp(0.0, 1.0)
            : null;
        final probe = pointerFrac != null
            ? pointerFrac * totalH
            : c.offset + viewportH / 3;
        for (final (title, off) in sections) {
          if (off <= probe) currentTitle = title;
        }
        if (sections.isNotEmpty &&
            (c.offset <= 0.5 && pointerFrac == null ||
                pointerFrac != null && pointerFrac <= 0.001)) {
          currentTitle = sections.first.$1;
        }
        if (sections.isNotEmpty &&
            (pointerFrac == null && c.offset >= max - 0.5 ||
                pointerFrac != null && pointerFrac >= 0.999)) {
          currentTitle = sections.last.$1;
        }
        currentTitle ??= sections.isEmpty ? null : sections.first.$1;
        final showLabel = active && currentTitle != null;
        // 浮名高 18（10 号字行高 1.4 + 上下内距 4），中心钳在
        // [9, trackH-9]，首尾不溢出可视区、不贴边裁切。
        final labelY =
            (_pointerY ?? (thumbTop + thumbH / 2)).clamp(9.0, trackH - 9.0);

        return Stack(
          clipBehavior: Clip.none,
          children: [
            // 滑轨本体：热区 14 宽（好抓），视觉窄矩形贴右缘——
            // 轨道 3 宽、位置线常态 2 / 悬停 3 / 拖动 4，半透明三档，
            // 无圆角、无展开动画（动画是拖滞来源，业主报不跟手）。
            Positioned(
              right: 0,
              top: 0,
              bottom: 0,
              width: InfoScrollbar.hotWidth,
              child: MouseRegion(
                onEnter: (e) => setState(() {
                  _trackHover = true;
                  _pointerY = e.localPosition.dy;
                }),
                onHover: (e) => setState(() => _pointerY = e.localPosition.dy),
                onExit: (_) => setState(() {
                  _trackHover = false;
                  if (!_dragging) _pointerY = null;
                }),
                child: Listener(
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: (e) {
                    final y = e.localPosition.dy;
                    setState(() {
                      _dragging = true;
                      _pointerY = y;
                      if (y >= thumbTop && y <= thumbTop + thumbH) {
                        // 抓在位置线上：记抓取偏移，拖动 1:1 不跳。
                        _grabDy = y - thumbTop;
                      } else {
                        // 点轨道空白：位置线中心立刻到指针处，随后 1:1。
                        _grabDy = thumbH / 2;
                        _seekThumbTop(y - _grabDy, trackH, thumbH);
                      }
                    });
                  },
                  onPointerMove: (e) {
                    if (!_dragging) return;
                    // 毫秒级直达：jumpTo 同步换算，无缓动无队列。
                    _pointerY = e.localPosition.dy;
                    _seekThumbTop(
                        e.localPosition.dy - _grabDy, trackH, thumbH);
                    if (mounted) setState(() {});
                  },
                  onPointerUp: (_) => setState(() {
                    _dragging = false;
                    if (!_trackHover) _pointerY = null;
                  }),
                  onPointerCancel: (_) => setState(() {
                    _dragging = false;
                    if (!_trackHover) _pointerY = null;
                  }),
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      // 轨道：展开才显的半透明矩形，收起透明。
                      Positioned(
                        right: 2,
                        top: 0,
                        bottom: 0,
                        width: 3,
                        child: Container(
                          key: const ValueKey('info-track'),
                          color: active
                              ? Pal.scrollTrack.withValues(
                                  alpha: _dragging ? 0.55 : 0.38)
                              : Colors.transparent,
                        ),
                      ),
                      // 章节刻度：向左超出滑轨宽度的矩形小刻度
                      // （8×2），提示语义不接点击；当前分区 accent。
                      if (active)
                        for (final (title, off) in sections)
                          Positioned(
                            right: 2,
                            top: (off / totalH * trackH - 1)
                                .clamp(0.0, trackH - 2),
                            child: Container(
                              key: ValueKey('info-tick-$title'),
                              width: 8,
                              height: 2,
                              color: (title == currentTitle
                                      ? Pal.accent
                                      : Pal.text4)
                                  .withValues(
                                      alpha: title == currentTitle
                                          ? 0.9
                                          : 0.55),
                            ),
                          ),
                      // 位置线：矩形半透明，常态/悬停/拖动三档。
                      Positioned(
                        right: 2,
                        top: thumbTop,
                        width: _dragging ? 4 : (active ? 3 : 2),
                        height: thumbH,
                        child: Container(
                          key: const ValueKey('info-thumb'),
                          color: (_dragging || _trackHover
                                  ? Pal.accent
                                  : Pal.text3)
                              .withValues(
                                  alpha: _dragging
                                      ? 0.92
                                      : (_trackHover
                                          ? 0.75
                                          : (active ? 0.55 : 0.45))),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            // 当前分区浮名：拖动/悬停时在滑轨左侧浮出。右距 20 =
            // 热区 14 + 与刻度左缘（距右界 10）净距 10，不贴右缘、
            // 不压刻度（2026-12-31 最小宽度实机浮名贴边）。
            if (showLabel)
              Positioned(
                right: 20,
                top: labelY - 9,
                child: IgnorePointer(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: Insets.sm, vertical: Insets.xxs),
                    decoration: BoxDecoration(
                      color: Pal.bg3,
                      borderRadius: BorderRadius.circular(Radii.control),
                      boxShadow: [
                        BoxShadow(
                            color: Pal.shadow,
                            blurRadius: 12,
                            offset: const Offset(0, 4)),
                      ],
                    ),
                    child: Text(
                      currentTitle,
                      key: const ValueKey('info-section-label'),
                      style: Tx.faint.copyWith(color: Pal.text2),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
