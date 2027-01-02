// MED-IARY CONTRACT
// 职责：右上角任务面板：顶栏右侧的小药丸 + 下拉浮层。
// 边界：构建层只装配与呈现；重活进调度器/isolate，监听与控制器随生命周期释放。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

// 右上角任务面板：顶栏右侧的小药丸 + 下拉浮层。
//
// 只订阅 [MetaTaskSource] 的快照，不另起一套忙 / 锁状态：排队、并发、终态全部以
// 调度器为唯一事实源。没有任务时什么都不渲染（[SizedBox.shrink]），不出现空面板
// 或「0 个任务」。已结束的条目不自动消失，供回看失败原因；可单条关闭、可整体
// 清空。没有真实进度，只有确定状态。

import 'package:flutter/material.dart';

import '../design/tokens.dart';
import '../meta/task_source.dart';
import '../perf/tasks.dart';
import '../theme.dart';
import 'common.dart';
import 'scroll_memory.dart';

class TaskPanel extends StatefulWidget {
  const TaskPanel({super.key, MetaTaskSource? source}) : _source = source;

  final MetaTaskSource? _source;

  @override
  State<TaskPanel> createState() => _TaskPanelState();
}

class _TaskPanelState extends State<TaskPanel> {
  late final MetaTaskSource _source = widget._source ?? MetaTaskSource();

  /// 折叠中的父任务 id。默认展开。
  final Set<String> _collapsed = <String>{};

  void _toggleCollapse(String id) {
    setState(() {
      if (_collapsed.contains(id)) {
        _collapsed.remove(id);
      } else {
        _collapsed.add(id);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _source.listenable,
      builder: (context, _) {
        final snapshots = _source.snapshots;
        if (snapshots.isEmpty) return const SizedBox.shrink();

        final inFlight = snapshots.where((s) => s.inFlight).toList();
        final latest = snapshots.last;
        final pillLabel = inFlight.isNotEmpty
            ? '${inFlight.length} 进行中'
            : latest.stepText;

        return Padding(
          // 与左边那颗面板开关之间的 8px 由这里出：空态整块不渲染时，
          // 顶栏右侧就不会留下一条没有内容的间距。
          padding: const EdgeInsets.only(left: Insets.sm),
          child: MenuAnchor(
          style: appMenuStyle(),
          menuChildren: [
            _PanelBody(
              source: _source,
              snapshots: snapshots,
              collapsed: _collapsed,
              onToggleCollapse: _toggleCollapse,
            ),
          ],
          builder: (context, controller, child) {
            return GestureDetector(
              onTap: () => controller.isOpen ? controller.close() : controller.open(),
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: Container(
                  // 高度跟着字走：1× 字号下是 32，字号放大后按行盒长高。
                  height: textBoxHeight(context,
                      designHeight: 32, fontSize: 12, lineHeight: 1.5),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    color: inFlight.isNotEmpty ? Pal.accentSoft : Pal.veilHover,
                    borderRadius: BorderRadius.circular(Radii.pill),
                    border: Border.all(
                      color: inFlight.isNotEmpty ? Pal.accentLine : Colors.transparent,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        inFlight.isNotEmpty ? Icons.sync : Icons.task_alt_outlined,
                        size: 13,
                        color: Pal.text3,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        pillLabel,
                        style: Tx.body2.copyWith(color: Pal.text2, fontSize: 12),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
          ),
        );
      },
    );
  }
}

class _PanelBody extends StatefulWidget {
  const _PanelBody({
    required this.source,
    required this.snapshots,
    required this.collapsed,
    required this.onToggleCollapse,
  });

  final MetaTaskSource source;
  final List<MetaTaskSnapshot> snapshots;
  final Set<String> collapsed;
  final void Function(String id) onToggleCollapse;

  @override
  State<_PanelBody> createState() => _PanelBodyState();
}

class _PanelBodyState extends State<_PanelBody> {
  final _scroll = ScrollController();
  final _hot = ValueNotifier<bool>(false);
  final _drag = ValueNotifier<bool>(false);

  @override
  void dispose() {
    _scroll.dispose();
    _hot.dispose();
    _drag.dispose();
    super.dispose();
  }

  /// 浮层宽度 320（= 40 × 8，8 的整数倍；间距标尺以 4 起步、以 4 递增，见
  /// tokens.dart `Insets`）。宽度预算逐项落账：
  /// * 面板左右内边距：2 × [Insets.sm]（8）= 16；
  /// * 条目左右内边距：2 × [Insets.sm]（8）= 16；
  /// * 行内固定列：前导图标 13 + 间隙 [Insets.xs]（4）+ 状态文案（最长 4 个
  ///   10px 字 ≈ 40）+ 间隙 [Insets.sm]（8）+ 耗时（制表数字 7 字形 ≈ 42）
  ///   + 间隙 [Insets.xs]（4）+ 关闭钮 4 + 图标 13 = 128；
  /// * 留给文件名 + 路径尾段的主列：320 − 16 − 16 − 128 = 160，放不下时
  ///   文件名单行省略（[TextOverflow.ellipsis]）。
  static const double _panelWidth = 320;

  /// 列表先显示的紧凑行数；超出后在浮层内部滚动。单行基准是 [Rows.compact]（48），
  /// 失败条目的错误原文允许第二行、由内容撑开，不在这里写死条目高度。
  static const int _visibleRows = 6;

  /// 列表区最大高度：[_visibleRows] × [Rows.compact]（48）= 288。
  /// 整幅浮层的高度 = 列表 288 + 顶栏 [Rows.section]（28）+ 顶栏与列表间距
  /// [Insets.sm]（8）+ 上下内边距 2 × [Insets.sm]（8）= 340；少于这些条目时
  /// 按内容收窄（[MainAxisSize.min]），不出现空白面板。
  static double get _listMaxHeight => _visibleRows * Rows.compact;

  @override
  Widget build(BuildContext context) {
    final roots = widget.snapshots.where((s) => s.parentId == null).toList();
    return SizedBox(
      width: _panelWidth,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(width:26,height:26,decoration:BoxDecoration(color:Pal.bg2,borderRadius:BorderRadius.circular(7)),child:Icon(Icons.task_alt_outlined,size:14,color:Pal.text3)),
              const SizedBox(width: Insets.sm),
              Text('任务', style: Tx.section),
              const Spacer(),
              Text('${widget.snapshots.where((s) => s.inFlight).length} 进行中 · '
                  '${widget.snapshots.where((s) => !s.inFlight).length} 已结束',
                  style: Tx.faint),
              const SizedBox(width: Insets.sm),
              _PanelButton(
                label: '清空',
                onTap: widget.source.clear,
              ),
            ],
          ),
          const SizedBox(height: Insets.sm),
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: _listMaxHeight),
            // 滚动条在视口外（2026-12-28 业主定）：滑轨占独立轨道与
            // 列表并排，不用原生 Scrollbar 浮层压内容。
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  // 不能用 ListView(shrinkWrap: true)：MenuAnchor 打开时要量
                  // 菜单的内在宽度，RenderShrinkWrappingViewport 拒绝给内在
                  // 尺寸并抛异常，面板打不开、每帧重试还卡主线程（2026-12-29
                  // 实测复现）。条目本来就全量构建，换普通滚动+Column。
                  child: SingleChildScrollView(
                    controller: _scroll,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final root in roots)
                          _TaskRow(
                            snapshot: root,
                            source: widget.source,
                            depth: 0,
                            collapsed: widget.collapsed,
                            onToggleCollapse: widget.onToggleCollapse,
                          ),
                      ],
                    ),
                  ),
                ),
                SizedBox(
                  width: 24,
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: IgnorePointer(
                          child: ScrollLineIndicator(
                              controller: _scroll, hot: _hot, drag: _drag),
                        ),
                      ),
                      Positioned.fill(
                        child: SlimScrollbar(
                            controller: _scroll, hot: _hot, drag: _drag),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _TaskRow extends StatelessWidget {
  const _TaskRow({
    required this.snapshot,
    required this.source,
    required this.depth,
    required this.collapsed,
    required this.onToggleCollapse,
  });

  final MetaTaskSnapshot snapshot;
  final MetaTaskSource source;
  final int depth;
  final Set<String> collapsed;
  final void Function(String id) onToggleCollapse;

  bool get _isParent => snapshot.children.isNotEmpty;

  Color get _stateColor {
    switch (snapshot.state) {
      case TaskState.failed:
      case TaskState.timeout:
      case TaskState.partial:
        return Pal.danger;
      case TaskState.ok:
      case TaskState.skipped:
        return Pal.text3;
      case TaskState.retrying:
        return Pal.accent2;
      case TaskState.running:
      case TaskState.queued:
        return Pal.text2;
    }
  }

  @override
  Widget build(BuildContext context) {
    final isCollapsed = collapsed.contains(snapshot.id);
    final elapsed = snapshot.elapsedNow();
    final children = isCollapsed ? const <MetaTaskSnapshot>[] : snapshot.children;

    return Padding(
      // 父子层级缩进取一档 [Insets.md]（12）；不用 14 这类标尺外的手写值。
      padding: EdgeInsets.only(left: depth * Insets.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            // 单行条目不写死高度：给 [Rows.compact]（44）作为最小行高，失败条目
            // 多出的错误原文第二行由内容自然撑开；内边距走 [Insets.sm] / [Insets.xs]。
            constraints: const BoxConstraints(minHeight: Rows.compact),
            padding: const EdgeInsets.symmetric(
              vertical: Insets.sm,
              horizontal: Insets.sm,
            ),
            margin: const EdgeInsets.only(bottom: 2),
            decoration: BoxDecoration(
              color: snapshot.state == TaskState.failed || snapshot.state == TaskState.timeout
                  ? Pal.dangerSurface : Pal.veilFaint,
              borderRadius: BorderRadius.circular(Radii.control),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (_isParent)
                  GestureDetector(
                    onTap: () => onToggleCollapse(snapshot.id),
                    child: Icon(
                      isCollapsed ? Icons.chevron_right : Icons.keyboard_arrow_down,
                      size: 15,
                      color: Pal.text4,
                    ),
                  )
                else
                  Icon(Icons.insert_drive_file_outlined, size: 13, color: Pal.text4),
                const SizedBox(width: Insets.xs),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              snapshot.fileName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Tx.body2.copyWith(color: Pal.text),
                            ),
                          ),
                          if (snapshot.pathTail != null) ...[
                            const SizedBox(width: Insets.xs),
                            Text(snapshot.pathTail!, style: Tx.faint),
                          ],
                        ],
                      ),
                      if (_isParent)
                        Text(
                          '成功 ${snapshot.okCount} · 失败 ${snapshot.failedCount} · '
                          '跳过 ${snapshot.skippedCount}',
                          style: Tx.faint,
                        )
                      else if (snapshot.error != null)
                        Text(
                          snapshot.error!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Tx.faint.copyWith(color: Pal.danger),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: Insets.sm),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(color: Pal.bg2, borderRadius: BorderRadius.circular(Radii.pill)),
                  child: Text(snapshot.stepText, style: Tx.faint.copyWith(color: _stateColor)),
                ),
                if (elapsed != null) ...[
                  const SizedBox(width: Insets.xs),
                  Text(_fmt(elapsed), style: Tx.faint),
                ],
                if (!snapshot.inFlight)
                  GestureDetector(
                    onTap: () => source.dismiss(snapshot.id),
                    child: Padding(
                      padding: EdgeInsets.only(left: Insets.xs),
                      child: Icon(Icons.close, size: 13, color: Pal.text4),
                    ),
                  ),
              ],
            ),
          ),
          for (final child in children)
            _TaskRow(
              snapshot: child,
              source: source,
              depth: depth + 1,
              collapsed: collapsed,
              onToggleCollapse: onToggleCollapse,
            ),
        ],
      ),
    );
  }
}

class _PanelButton extends StatelessWidget {
  const _PanelButton({required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: Insets.sm,
          vertical: Insets.xs,
        ),
        decoration: BoxDecoration(
          color: Pal.veilHover,
          borderRadius: BorderRadius.circular(Radii.control),
        ),
        child: Text(label, style: Tx.faint.copyWith(color: Pal.text2)),
      ),
    );
  }
}

String _fmt(Duration d) {
  if (d.inSeconds < 60) return '${d.inSeconds}s';
  return '${d.inMinutes}m ${d.inSeconds % 60}s';
}
