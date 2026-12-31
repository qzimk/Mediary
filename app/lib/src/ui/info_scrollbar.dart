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
///    相似文件/文件能力/关注度）打刻点，点刻点跳到该分区；拖动/悬停
///    滑轨时左侧浮出当前分区名。
/// 2. 悬停才显形：平时只有一条细位置线贴右缘；鼠标进信息栏
///    （[expanded] 由父级 MouseRegion 给）展开成可拖滑轨。
class InfoScrollbar extends StatefulWidget {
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

  void _seek(double y, double trackH) {
    final c = widget.controller;
    if (!c.hasClients || trackH <= 0) return;
    final max = c.position.maxScrollExtent;
    final frac = (y / trackH).clamp(0.0, 1.0);
    c.jumpTo(frac * max);
  }

  void _jumpToSection(double offset) {
    final c = widget.controller;
    if (!c.hasClients) return;
    c.animateTo(
      offset.clamp(0.0, c.position.maxScrollExtent),
      duration: Motion.layout,
      curve: Motion.enter,
    );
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

        // 当前分区：最后一个起始偏移已越过视口上三分之一的分区；
        // 悬停/拖动时按指针落点对应的内容位置定。
        String? currentTitle;
        final probe = _pointerY != null && (_dragging || _trackHover)
            ? (_pointerY! / trackH).clamp(0.0, 1.0) * max + viewportH / 3
            : c.offset + viewportH / 3;
        for (final (title, off) in sections) {
          if (off <= probe) currentTitle = title;
        }
        currentTitle ??= sections.isEmpty ? null : sections.first.$1;
        final showLabel = active && currentTitle != null;
        final labelY =
            (_pointerY ?? (thumbTop + thumbH / 2)).clamp(10.0, trackH - 10.0);

        return Stack(
          clipBehavior: Clip.none,
          children: [
            // 滑轨本体：展开 18 宽可拖，收起只剩细位置线贴右缘。
            Positioned(
              right: 0,
              top: 0,
              bottom: 0,
              width: 18,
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
                  onPointerDown: (e) => setState(() {
                    _dragging = true;
                    _pointerY = e.localPosition.dy;
                    // 落点贴着刻点（±8px）就跳该分区，否则按比例 seek。
                    var jumped = false;
                    for (final (_, off) in sections) {
                      final tickY = off / totalH * trackH;
                      if ((e.localPosition.dy - tickY).abs() <= 8) {
                        _jumpToSection(off);
                        jumped = true;
                        break;
                      }
                    }
                    if (!jumped) _seek(e.localPosition.dy, trackH);
                  }),
                  onPointerMove: (e) {
                    if (!_dragging) return;
                    setState(() {
                      _pointerY = e.localPosition.dy;
                      _seek(e.localPosition.dy, trackH);
                    });
                  },
                  onPointerUp: (_) => setState(() {
                    _dragging = false;
                    if (!_trackHover) _pointerY = null;
                  }),
                  onPointerCancel: (_) => setState(() {
                    _dragging = false;
                    if (!_trackHover) _pointerY = null;
                  }),
                  child: AnimatedContainer(
                    width: 18,
                    height: trackH,
                    duration: Motion.hoverIn,
                    curve: Motion.enter,
                    alignment: Alignment.centerRight,
                    padding: const EdgeInsets.only(right: 2),
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        // 轨道线：展开才显，收起透明（只剩位置线）。
                        Positioned(
                          right: 2,
                          top: 0,
                          bottom: 0,
                          width: 2,
                          child: AnimatedContainer(
                            duration: Motion.hoverIn,
                            decoration: BoxDecoration(
                              color:
                                  active ? Pal.scrollTrack : Colors.transparent,
                              borderRadius: BorderRadius.circular(Radii.dot),
                            ),
                          ),
                        ),
                        // 章节刻点：展开才显，点跳分区。
                        if (active)
                          for (final (title, off) in sections)
                            Positioned(
                              right: 0,
                              top: (off / totalH * trackH)
                                  .clamp(0.0, trackH - 6),
                              child: Tooltip(
                                  message: title,
                                  child: Container(
                                    key: ValueKey('info-tick-$title'),
                                    width: 6,
                                    height: 6,
                                    decoration: BoxDecoration(
                                      color: title == currentTitle
                                          ? Pal.accent
                                          : Pal.text4,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                              ),
                            ),
                        // 位置线（滑块）：收起细线 2，展开 4，拖动 6，
                        // 与大滚动条同一粗细语言。
                        Positioned(
                          right: active ? 1 : 2,
                          top: thumbTop,
                          width: _dragging ? 6 : (active ? 4 : 2),
                          height: thumbH,
                          child: Container(
                            key: const ValueKey('info-thumb'),
                            decoration: BoxDecoration(
                              color: _dragging || _trackHover
                                  ? Pal.accent
                                  : Pal.text3,
                              borderRadius: BorderRadius.circular(Radii.dot),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            // 当前分区浮名：拖动/悬停时在滑轨左侧浮出。
            if (showLabel)
              Positioned(
                right: 22,
                top: labelY - 10,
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
