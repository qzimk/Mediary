// MED-IARY CONTRACT
// 职责：可拖宽面板的把手与虚拟边：拖动期间只报候选宽度，松手才落位。
// 边界：构建层只装配与呈现；重活进调度器/isolate，监听与控制器随生命周期释放。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 可拖宽面板的把手与虚拟边：拖动期间只报候选宽度，松手才落位。
///
/// 左右栏共用同一套交互：拖动时一个字节的布局都不改，只画一根高亮线；
/// 松手才由 onCommit 一次改宽。理由是重排的代价：面板每宽一像素，里面
/// 所有元素都要重新折行，文件板块还要跟着重排列数。把这份代价从「拖动
/// 的每一帧」挪到「松手那一刻」，拖动就跟手了。
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// 把手在哪一侧：[left] 是右栏（把手在面板左缘，往左拖变宽），
/// [right] 是左栏（把手在面板右缘，往右拖变宽）。
enum PaneHandleSide { left, right }

class ResizablePane extends StatelessWidget {
  const ResizablePane({
    super.key,
    required this.width,
    required this.minW,
    required this.maxW,
    required this.onGhost,
    required this.onCommit,
    required this.onRestore,
    required this.child,
  });

  /// 把手命中区宽度。宿主画虚拟边时要用它换算落点。
  static const double kHandleW = 8;

  final double width;
  final double minW;
  final double maxW;

  /// 拖动中的候选宽度；null 表示拖动结束（松手或取消）。
  final ValueChanged<double?> onGhost;

  /// 松手落位。
  final ValueChanged<double> onCommit;
  final VoidCallback onRestore;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PaneDragHandle(
          width: width,
          minW: minW,
          maxW: maxW,
          side: PaneHandleSide.left,
          onGhost: onGhost,
          onCommit: onCommit,
          onRestore: onRestore,
        ),
        SizedBox(width: width, child: child),
      ],
    );
  }
}

/// 拖宽把手本体。宿主自己排版时（左栏要保留折叠动画）可单独用它，
/// 交互与 [ResizablePane] 完全一致：只报候选、松手落位、双击复位。
class PaneDragHandle extends StatefulWidget {
  const PaneDragHandle({
    super.key,
    required this.width,
    required this.minW,
    required this.maxW,
    required this.side,
    required this.onGhost,
    required this.onCommit,
    required this.onRestore,
    this.handleW = ResizablePane.kHandleW,
  });

  final double width;
  final double minW;
  final double maxW;
  final PaneHandleSide side;
  final ValueChanged<double?> onGhost;
  final ValueChanged<double> onCommit;
  final VoidCallback onRestore;
  final double handleW;

  @override
  State<PaneDragHandle> createState() => _PaneDragHandleState();
}

class _PaneDragHandleState extends State<PaneDragHandle> {
  bool _hot = false;
  bool _dragging = false;

  double _startW = 0;
  double _startX = 0;
  double _pending = 0;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    // 右栏把手在左缘：往左拖变宽，位移取负；左栏把手在右缘：往右拖变宽。
    final sign = widget.side == PaneHandleSide.left ? -1.0 : 1.0;
    return MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      onEnter: (_) => setState(() => _hot = true),
      onExit: (_) => setState(() => _hot = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        // 宽度取自「指针离开始位置多远」，不累加 delta：累加会跟着丢帧
        // 漂移，拖久了线和手就分家了。起点必须取按下的那一点，不能取
        // onHorizontalDragStart 报的位置：后者要等指针越过 slop 才触发，
        // slop 那段位移被吞掉，虚拟边会比指针落后十来个像素。
        onHorizontalDragDown: (d) => _startX = d.globalPosition.dx,
        onHorizontalDragStart: (d) {
          _startW = widget.width;
          _pending = widget.width;
          setState(() => _dragging = true);
          widget.onGhost(_pending);
        },
        onHorizontalDragUpdate: (d) {
          final next = (_startW + sign * (d.globalPosition.dx - _startX))
              .clamp(widget.minW, widget.maxW);
          if (next == _pending) return;
          _pending = next;
          widget.onGhost(next);
        },
        onHorizontalDragEnd: (_) {
          setState(() => _dragging = false);
          widget.onGhost(null);
          widget.onCommit(_pending);
        },
        onHorizontalDragCancel: () {
          setState(() => _dragging = false);
          widget.onGhost(null);
        },
        onDoubleTap: widget.onRestore,
        child: SizedBox(
          width: widget.handleW,
          height: double.infinity,
          // 边界线即把手：线贴面板边缘画（左栏贴把手区左缘、右栏贴右缘），
          // 与面板底色边缘重合，不再边界一条、把手一条并排。命中区仍是
          // 整个 handleW，悬停高亮的也是这同一条线。
          child: Align(
            alignment: widget.side == PaneHandleSide.right
                ? Alignment.centerLeft
                : Alignment.centerRight,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 90),
              // 拖动时把手自己退成普通分隔线：此刻「现在在哪」由虚拟边说，
              // 「原本在哪」不该再抢眼。
              width: (_hot || _dragging) ? 2 : 1,
              color: (_hot && !_dragging)
                  ? accent.withValues(alpha: 0.55)
                  : Theme.of(context).dividerColor,
            ),
          ),
        ),
      ),
    );
  }
}

/// 拖动面板时的虚拟边：一根贯穿全高的强调色条，带一点外发光。
class PaneGhostBar extends StatelessWidget {
  const PaneGhostBar({super.key});

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return Container(
      width: 3,
      height: double.infinity,
      decoration: BoxDecoration(
        color: accent,
        boxShadow: [
          BoxShadow(
            color: accent.withValues(alpha: 0.35),
            blurRadius: 8,
            spreadRadius: 1,
          ),
        ],
      ),
    );
  }
}

/// 虚拟边浮层：盖在整个视口上只画线，不拦指针、不改任何布局。
///
/// 落点算在把手那条线的中心上，所以松手后面板边缘正好接上这根条。
/// [fromLeft] 为左栏（线离左缘候选宽），否则为右栏（线离右缘候选宽）。
class PaneGhostOverlay extends StatelessWidget {
  const PaneGhostOverlay({
    super.key,
    required this.ghost,
    this.fromLeft = false,
  });

  final ValueListenable<double?> ghost;
  final bool fromLeft;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: ValueListenableBuilder<double?>(
        valueListenable: ghost,
        builder: (context, w, _) {
          if (w == null) return const SizedBox.shrink();
          // 线贴面板落位边缘：右栏条子右缘=面板左缘，左栏条子左缘=
          // 面板右缘，松手时线与面板边缘严丝合缝，不留小缝。
          final inset = w;
          return Align(
            alignment: fromLeft ? Alignment.centerLeft : Alignment.centerRight,
            child: Padding(
              padding: fromLeft
                  ? EdgeInsets.only(left: inset)
                  : EdgeInsets.only(right: inset),
              child: const PaneGhostBar(),
            ),
          );
        },
      ),
    );
  }
}
