// MED-IARY CONTRACT
// 职责：维护 selection_bar.dart 已声明的公开接口及其现有单一职责。
// 边界：构建层只装配与呈现；重活进调度器/isolate，监听与控制器随生命周期释放。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../library.dart';
import '../models.dart';
import '../design/tokens.dart';
import '../theme.dart';
import 'common.dart';

const double kSelectionBarHeight = 40;
const double _kTableDockHeight = 64;

/// 文件选择条的实际高度：字号放大后按内容长高。
double selectionBarHeightOf(BuildContext context) {
  final lineBox = MediaQuery.textScalerOf(context).scale(13) * 1.4;
  final h = lineBox + 2 * Insets.sm;
  return h > kSelectionBarHeight ? h : kSelectionBarHeight;
}

/// 表格 Dock 的高度只读窗口与字号，不读选择状态。
double tableSelectionBarHeightOf(BuildContext context) {
  final lineBox = MediaQuery.textScalerOf(context).scale(12) * 1.5;
  return math.max(
    _kTableDockHeight,
    math.max(24.0, lineBox) + math.max(30.0, lineBox) + 11,
  );
}

/// TableView 发给 Shell 底部 Dock 的只读快照。
class TableDockSnapshot {
  const TableDockSnapshot({
    required this.itemCount,
    required this.firstVisible,
    required this.lastVisible,
    required this.selectedRows,
    required this.selectedCols,
    required this.selectedCells,
    required this.rangeKey,
    required this.contentVersion,
  });

  const TableDockSnapshot.empty()
      : itemCount = 0,
        firstVisible = 0,
        lastVisible = 0,
        selectedRows = 0,
        selectedCols = 0,
        selectedCells = 0,
        rangeKey = null,
        contentVersion = 0;

  final int itemCount;
  final int firstVisible;
  final int lastVisible;
  final int selectedRows;
  final int selectedCols;
  final int selectedCells;

  /// 只在真实选区变化时变化；元数据回读不会抢走用户选中的动作页签。
  final String? rangeKey;
  final int contentVersion;

  bool get hasCellSelection => rangeKey != null;
}

/// Shell 与 TableView 之间的窄桥：传快照和动作入口，不把表格 State 暴露出去。
class TableSelectionController extends ChangeNotifier {
  TableDockSnapshot _snapshot = const TableDockSnapshot.empty();
  WidgetBuilder? _cellActionsBuilder;
  Object? _owner;
  bool _disposed = false;

  TableDockSnapshot get snapshot => _snapshot;
  WidgetBuilder? get cellActionsBuilder => _cellActionsBuilder;

  void attach(Object owner, WidgetBuilder cellActionsBuilder) {
    if (_disposed) return;
    _owner = owner;
    _cellActionsBuilder = cellActionsBuilder;
  }

  void publish(Object owner, TableDockSnapshot next) {
    if (_disposed || !identical(owner, _owner)) return;
    _snapshot = next;
    notifyListeners();
  }

  void detach(Object owner) {
    if (_disposed || !identical(owner, _owner)) return;
    _owner = null;
    _cellActionsBuilder = null;
    _snapshot = const TableDockSnapshot.empty();
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

enum _SelectionMode { files, cells }

/// 普通视图的文件多选栏；表格视图下变成固定在 GalleryView 外部的融合 Dock。
class SelectionBar extends StatefulWidget {
  const SelectionBar({
    super.key,
    required this.lib,
    required this.onOpen,
    required this.tableController,
    required this.tableMode,
  });

  final Library lib;
  final void Function(MediaItem) onOpen;
  final TableSelectionController tableController;
  final bool tableMode;

  @override
  State<SelectionBar> createState() => _SelectionBarState();
}

class _SelectionBarState extends State<SelectionBar> {
  _SelectionMode _mode = _SelectionMode.files;
  int _lastFileCount = -1;
  String? _lastRange;
  bool _rangeInitialized = false;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: widget.lib.selectionRev,
      builder: (context, _, __) {
        if (!widget.tableMode) return _standardBar();
        return AnimatedBuilder(
          animation: widget.tableController,
          builder: (context, _) => _tableDock(context),
        );
      },
    );
  }

  Widget _standardBar() {
    final lib = widget.lib;
    final n = lib.selected.length;
    return AnimatedSize(
      duration: Motion.layout,
      curve: Motion.standard,
      alignment: Alignment.bottomCenter,
      child: n == 0
          ? const SizedBox(width: double.infinity, height: 0)
          : Container(
              constraints:
                  BoxConstraints(minHeight: selectionBarHeightOf(context)),
              padding: const EdgeInsets.fromLTRB(16, 0, 10, 0),
              decoration: BoxDecoration(
                color: Pal.bg1,
                border: Border(
                  top: BorderSide(color: Pal.line, width: Strokes.hairline),
                ),
              ),
              child: Row(
                children: [
                  Text(
                    '已选 $n 项',
                    style: Tx.body2.copyWith(
                      color: Pal.text,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: Insets.sm),
                  Text(
                    '合计 ${humanSize(lib.selectedBytes)}',
                    style: Tx.dim.copyWith(color: Pal.text3),
                  ),
                  const SizedBox(width: 14),
                  ..._fileActions(),
                  const Spacer(),
                  _clearFilesButton(),
                ],
              ),
            ),
    );
  }

  Widget _tableDock(BuildContext context) {
    final lib = widget.lib;
    final snapshot = widget.tableController.snapshot;
    final fileCount = lib.selected.length;
    final hasFiles = fileCount > 0;
    final hasCells = snapshot.hasCellSelection;

    if (fileCount != _lastFileCount) {
      if (hasFiles) _mode = _SelectionMode.files;
      _lastFileCount = fileCount;
    }
    if (!_rangeInitialized || snapshot.rangeKey != _lastRange) {
      if (hasCells) _mode = _SelectionMode.cells;
      _lastRange = snapshot.rangeKey;
      _rangeInitialized = true;
    }
    if (_mode == _SelectionMode.files && !hasFiles && hasCells) {
      _mode = _SelectionMode.cells;
    } else if (_mode == _SelectionMode.cells && !hasCells && hasFiles) {
      _mode = _SelectionMode.files;
    }

    final lineBox = MediaQuery.textScalerOf(context).scale(12) * 1.5;
    final headerH = math.max(24.0, lineBox);
    final actionH = math.max(30.0, lineBox);
    return SizedBox(
      height: tableSelectionBarHeightOf(context),
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 5, 10, 5),
        decoration: BoxDecoration(
          color: Pal.bg1,
          border: Border(
            top: BorderSide(color: Pal.line, width: Strokes.hairline),
          ),
        ),
        child: !hasFiles && !hasCells
            ? _tableSummary(snapshot)
            : Column(
                children: [
                  SizedBox(
                    height: headerH,
                    child:
                        _tableHeader(snapshot, fileCount, hasFiles, hasCells),
                  ),
                  SizedBox(
                    height: actionH,
                    child: _mode == _SelectionMode.files && hasFiles
                        ? _tableFileActions()
                        : _tableCellActions(),
                  ),
                ],
              ),
      ),
    );
  }

  Widget _tableSummary(TableDockSnapshot snapshot) {
    final text = snapshot.itemCount == 0
        ? '共 0 项'
        : '显示 ${snapshot.firstVisible}–${snapshot.lastVisible} 项，共 ${snapshot.itemCount} 项';
    return Align(
      alignment: Alignment.centerLeft,
      child: Text(text, style: Tx.dim.copyWith(color: Pal.text2)),
    );
  }

  Widget _tableHeader(
    TableDockSnapshot snapshot,
    int fileCount,
    bool hasFiles,
    bool hasCells,
  ) {
    if (hasFiles && hasCells) {
      return Row(
        children: [
          _modeTab(
            mode: _SelectionMode.files,
            icon: Icons.check_box_outlined,
            label: '文件 $fileCount',
          ),
          const SizedBox(width: Insets.xs),
          _modeTab(
            mode: _SelectionMode.cells,
            icon: Icons.select_all,
            label: '单元格 ${snapshot.selectedCells}',
          ),
          const Spacer(),
          Text(
            _mode == _SelectionMode.files
                ? '${snapshot.selectedRows} 行 × ${snapshot.selectedCols} 列仍在选区中'
                : '$fileCount 个勾选文件保持不变',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Tx.dim.copyWith(fontSize: 11, color: Pal.text3),
          ),
        ],
      );
    }
    if (hasFiles) {
      return Row(
        children: [
          Icon(Icons.check_box_outlined, size: 14, color: Pal.text2),
          const SizedBox(width: Insets.sm),
          Text(
            '文件选择',
            style:
                Tx.body2.copyWith(color: Pal.text, fontWeight: FontWeight.w600),
          ),
          const SizedBox(width: Insets.sm),
          Expanded(
            child: Text(
              '已选 $fileCount 项 · 合计 ${humanSize(widget.lib.selectedBytes)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Tx.dim.copyWith(fontSize: 11, color: Pal.text3),
            ),
          ),
        ],
      );
    }
    return Row(
      children: [
        Icon(Icons.select_all, size: 14, color: Pal.text2),
        const SizedBox(width: Insets.sm),
        Text(
          '单元格选择',
          style:
              Tx.body2.copyWith(color: Pal.text, fontWeight: FontWeight.w600),
        ),
        const SizedBox(width: Insets.sm),
        Expanded(
          child: Text(
            '${snapshot.selectedRows} 行 × ${snapshot.selectedCols} 列 · ${snapshot.selectedCells} 个单元格',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Tx.dim.copyWith(fontSize: 11, color: Pal.text3),
          ),
        ),
      ],
    );
  }

  Widget _modeTab({
    required _SelectionMode mode,
    required IconData icon,
    required String label,
  }) {
    final active = _mode == mode;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: () => setState(() => _mode = mode),
        child: Container(
          height: 24,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: active ? Pal.veilStrong : Colors.transparent,
            borderRadius: BorderRadius.circular(Radii.control),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 12, color: active ? Pal.text : Pal.text3),
              const SizedBox(width: 5),
              Text(
                label,
                style: Tx.dim.copyWith(
                  fontSize: 11,
                  color: active ? Pal.text : Pal.text3,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _tableFileActions() {
    return Row(
      children: [
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: _fileActions()),
          ),
        ),
        const SizedBox(width: Insets.sm),
        _clearFilesButton(),
      ],
    );
  }

  Widget _tableCellActions() {
    final builder = widget.tableController.cellActionsBuilder;
    if (builder == null) return const SizedBox.shrink();
    return builder(context);
  }

  List<Widget> _fileActions() {
    final lib = widget.lib;
    final all = lib.filteredForSelection();
    return [
      _SelAction(label: '全选', onTap: () => lib.selectAll(all)),
      _SelAction(label: '批量编辑', onTap: lib.openBatchEdit),
      _SelAction(
        label: '收藏',
        onTap: () {
          for (final item in all) {
            if (lib.selected.contains(item.id) && !lib.isFav(item)) {
              lib.toggleFav(item);
            }
          }
        },
      ),
      _SelAction(
        label: '打开',
        onTap: () {
          final picked = all.where((i) => lib.selected.contains(i.id)).toList();
          if (picked.isNotEmpty) widget.onOpen(picked.first);
        },
      ),
    ];
  }

  Widget _clearFilesButton() {
    return SoftIconButton(
      icon: Icons.close,
      size: 24,
      tooltip: '取消选择',
      onTap: widget.lib.clearSelection,
    );
  }
}

class _SelAction extends StatelessWidget {
  const _SelAction({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return HoverBuilder(
      builder: (context, hover) {
        return GestureDetector(
          onTap: onTap,
          child: Container(
            height: math.max(
                24.0, MediaQuery.textScalerOf(context).scale(12) * 1.5),
            margin: const EdgeInsets.only(right: 4),
            padding: const EdgeInsets.symmetric(horizontal: 9),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: hover ? Pal.bg3 : Colors.transparent,
              borderRadius: BorderRadius.circular(Radii.control),
            ),
            child: Text(
              label,
              style: Tx.dim.copyWith(color: hover ? Pal.text : Pal.text2),
            ),
          ),
        );
      },
    );
  }
}
