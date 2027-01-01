// ignore_for_file: invalid_use_of_protected_member

part of '../gallery.dart';

extension on _TableViewState {
  /// 横向滚动的当前位移。列没溢出时固定为 0。
  double _hOffset(double viewport) {
    if (!_h.hasClients) return 0;
    final maxHx = (_kMetaW - viewport).clamp(0.0, double.infinity);
    return _h.offset.clamp(0.0, maxHx);
  }

  /// 表的骨架：外框 → 分组条 / 表头 / 表体 / 横滚条，外框右侧那条窄槽装竖向
  /// 滚动条。操作区固定在 Shell 外部。
  Widget _frame(List<MediaItem> rows, double viewport, double hx) {
    return Focus(
      focusNode: _focus,
      onKeyEvent: _onKey,
      child: Container(
        decoration: BoxDecoration(
          color: _cBody,
          borderRadius: BorderRadius.circular(Radii.panel),
          border: Border.all(color: _cFrame),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(Radii.panel),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _groupBar(hx),
                    _header(rows, viewport),
                    Expanded(child: _body(rows, viewport, hx)),
                    _scrollStrip(),
                  ],
                ),
              ),
              // 滑轨：外框右侧 24px 槽，位置线内缩 6px 居中（线宽 12px），
              // 指针命中仍是整槽。不画高亮底轨——外面已有分界线，再加一条
              // 底色只会显脏（2026-12-27 业主定）。
              // 2027-01-01 圆角避让（见 _kBarW）：槽 28px、中轴线距右缘
              // 14px，位置线内缩 8px 居中（线宽仍 12px）；上下各内缩
              // 一个圆角半径，圆角区判不算——滑块/位置线行程只在直段，
              // 滚到最顶/最底不进圆角、不被遮住，指针命中同样只算直段。
              Container(
                width: _kBarW,
                decoration: BoxDecoration(
                  border: Border(left: BorderSide(color: _cFrame)),
                ),
                child: widget.controller == null
                    ? const SizedBox.shrink()
                    : Padding(
                        padding: const EdgeInsets.symmetric(
                            vertical: _kBarCornerInset),
                        child: Stack(children: [
                          Positioned.fill(
                            left: 8,
                            right: 8,
                            child: IgnorePointer(
                              child: ScrollLineIndicator(
                                controller: widget.controller!,
                                hot: _sbHot,
                                drag: _sbDrag,
                              ),
                            ),
                          ),
                          Positioned.fill(
                            child: SlimScrollbar(
                              controller: widget.controller!,
                              hot: _sbHot,
                              drag: _sbDrag,
                            ),
                          ),
                        ]),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 分组条：宽度 = 组内列宽合计，跟着横滚一起平移。
  Widget _groupBar(double hx) {
    Widget cell(_TGroup g) => Container(
          width: g.width,
          height: _kGroupH,
          color: _cGroupBar,
          padding: const EdgeInsets.symmetric(horizontal: TableGeom.cellPad),
          alignment: Alignment.centerLeft,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (g.lock) ...[
                Icon(Icons.lock_outline, size: 12, color: Pal.text3),
                const SizedBox(width: Insets.inline),
              ],
              Text(
                g.name,
                maxLines: 1,
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w500,
                  color: Pal.text2,
                  height: 16 / 10.5,
                ),
              ),
            ],
          ),
        );

    return SizedBox(
      height: _kGroupH,
      child: Row(
        children: [
          for (final g in _kFrozenGroups) cell(g),
          Expanded(
            child: ClipRect(
              child: Transform.translate(
                offset: Offset(-hx, 0),
                child: OverflowBox(
                  alignment: Alignment.centerLeft,
                  minWidth: 0,
                  maxWidth: _kMetaW,
                  child: SizedBox(
                    width: _kMetaW,
                    child:
                        Row(children: [for (final g in _kMetaGroups) cell(g)]),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 表头：36 高，与表体同一份列宽；可排序的列点一下改排序，箭头只出现在
  /// 当前排序列上（8×8）。
  Widget _header(List<MediaItem> rows, double viewport) {
    final sel = _sel;
    Widget cell(int i) {
      final col = _kCols[i];
      final inSel = sel != null && i >= sel.c0 && i <= sel.c1;
      final active = col.sort != null && _sortCol == col.sort;
      final color = active ? Pal.text : (col.tint ? Pal.text3 : Pal.text2);
      Widget label = Text(
        col.label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w500,
          color: color,
          height: 17 / 11.5,
        ),
      );
      if (active) {
        // 排序方向只画在当前列上，8×8；其余列不出现箭头。
        label = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(child: label),
            const SizedBox(width: Insets.xxs),
            Icon(
              _asc ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded,
              size: 8,
              color: Pal.text2,
            ),
          ],
        );
      }
      final first = i == 0;
      final box = Container(
        width: col.width,
        height: _kHeadH,
        color: inSel ? _cPick : _cHead,
        padding: first ? EdgeInsets.zero : const EdgeInsets.symmetric(horizontal: TableGeom.cellPad),
        alignment: first
            ? Alignment.center
            : (col.right ? Alignment.centerRight : Alignment.centerLeft),
        child: first
            ? _TriCheck(state: _allState(rows), onTap: () => _toggleAll(rows))
            : label,
      );
      if (col.sort == null) return box;
      return MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _sortBy(col.sort!),
          child: box,
        ),
      );
    }

    return SizedBox(
      height: _kHeadH,
      child: Row(
        children: [
          cell(0),
          cell(1),
          Expanded(
            child: viewport <= 0
                ? const SizedBox.shrink()
                // 表头这一半就是真正的滚动体：横向滚动由它驱动（滚动条也只认它），
                // 表体那半边按同一个位移平移，两边因此不会错列。
                : SizedBox(
                    width: viewport,
                    child: SingleChildScrollView(
                      controller: _h,
                      scrollDirection: Axis.horizontal,
                      // 只让滚动条和代码驱动它：在表头上横向拖动既不像文件
                      // 管理器，也会跟「点表头排序」抢手势。
                      physics: const NeverScrollableScrollPhysics(),
                      child: SizedBox(
                        width: _kMetaW,
                        child: Row(
                          children: [
                            for (var i = 2; i < _kCols.length; i++) cell(i),
                          ],
                        ),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  /// 表体：虚拟化行 + 选区浮层。浮层要用指针坐标，所以整块只有一个 MouseRegion
  /// 与一个 Listener，不给每一格各挂一层手势（一屏十几个状态对象就是纯浪费）。
  Widget _body(List<MediaItem> rows, double viewport, double hx) {
    return LayoutBuilder(
      builder: (context, bc) {
        _bodyH = bc.maxHeight;
        return MouseRegion(
          cursor: _cursor(rows),
          onHover: (e) {
            final r = _rowAt(e.localPosition.dy, rows.length);
            final c = _colAt(e.localPosition.dx, hx);
            if (r == _hoverRow && c == _hoverCol) return;
            setState(() {
              _hoverRow = r;
              _hoverCol = c;
            });
          },
          onExit: (_) => setState(() {
            _hoverRow = null;
            _hoverCol = null;
          }),
          child: Listener(
            onPointerDown: (e) {
              if ((e.buttons & kSecondaryMouseButton) != 0) {
                final r = _rowAt(e.localPosition.dy, rows.length);
                final c = _colAt(e.localPosition.dx, hx);
                if (r != null && c != null) {
                  setState(() => _sel = _CellSel(r, c));
                  _syncBar(reset: true);
                  final item = rows[r];
                  showFileMenu(context, widget.lib, item, e.position,
                      onOpen: () => widget.onOpen(item));
                }
                return;
              }
              _pressAt(e.localPosition, rows, hx);
            },
            onPointerMove: (e) => _dragAt(e.localPosition, rows, hx),
            onPointerUp: (_) => _releaseAt(),
            child: ClipRect(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  NotificationListener<ScrollNotification>(
                    onNotification: (n) {
                      if (n.metrics.axis == Axis.vertical) {
                        _vOff.value = n.metrics.pixels;
                        _queueDockPublish();
                      }
                      return false;
                    },
                    child: ListView.builder(
                      controller: widget.controller,
                      itemExtent: _kRowH,
                      itemCount: rows.length,
                      itemBuilder: (context, index) =>
                          _row(rows[index], index, viewport, hx),
                    ),
                  ),
                  // 选区边框与填充柄压在最上层：它要跨过冻结列的边界连续画。
                  Positioned.fill(
                    child: IgnorePointer(
                      child: ValueListenableBuilder<double>(
                        valueListenable: _vOff,
                        builder: (context, off, __) =>
                            CustomPaint(painter: _selPainter(off, hx)),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  MouseCursor _cursor(List<MediaItem> rows) {
    final r = _hoverRow;
    final c = _hoverCol;
    if (r == null || c == null || r >= rows.length)
      return SystemMouseCursors.basic;
    return _editSpec(rows[r], _kCols[c]) != null
        ? SystemMouseCursors.text
        : SystemMouseCursors.basic;
  }

  /// 选区浮层：四条边分开画（选区可能横跨冻结列与滚动列，整框会在分界处
  /// 画出一条假竖线），填充柄跟手。
  _SelPainter _selPainter(double vOff, double hx) {
    final s = _sel;
    if (s == null) return const _SelPainter();
    // 选择框不覆盖文件名及其左边的锁定列（行号+文件名，冻结列）：
    // 左缘钳到冻结列之后；选区全在冻结列内时不画框，活动格自有亮边。
    if (s.c1 < 2) return const _SelPainter();
    final raw = TableGeom.selRect(s.r0, s.c0, s.r1, s.c1, hx, vOff);
    if (raw.right <= raw.left) return const _SelPainter();
    // 1px 内缩：2px 的边压在格子内缘，不压到隔壁那一列的第一个字。
    final rect = raw.deflate(Strokes.hairline);
    // 拖拽时填充柄贴着指针所在的那个角（反向拖也跟手）；松手后回到右下角。
    final hxEdge =
        _dragging ? (_dragCol == s.c1 ? rect.right : rect.left) : rect.right;
    final hyEdge =
        _dragging ? (_dragRow == s.r1 ? rect.bottom : rect.top) : rect.bottom;
    return _SelPainter(rect: rect, handle: Offset(hxEdge, hyEdge));
  }

  Widget _row(MediaItem item, int index, double viewport, double hx) {
    // 每一行只在这里请求一次读取：以前是每个元数据格各叫一次。
    _wantMeta(item);
    final s = _sel;
    final hoverRow = _hoverRow == index;
    final inSelRows = s != null && index >= s.r0 && index <= s.r1;
    // 活动格落在冻结列上（行号 / 文件名）时也要有自己那一圈亮边：冻结列能选中、
    // 却不能编辑，用户更要看得清「现在按 Del 作用在哪一格」。
    final activeCol = (s != null && s.ar == index) ? s.ac : -1;

    // 横滚出去的列只留占位宽度：二十多列 × 每屏十几行全建，单帧 build 会到
    // 150ms 以上（压测 S5 抓到的尖峰）。右侧预渲染多留几列（600px）：
    // 横滚时最右边格子提前建好，不滚到才冒出来（2026-12-27 业主定）。
    final visL = hx - 120;
    final visR = hx + viewport + 600;

    return SizedBox(
      height: _kRowH,
      child: Row(
        children: [
          _rowNoCell(item, index, inSelRows,
              hot: hoverRow, active: activeCol == 0),
          _nameCell(item, inSelRows, active: activeCol == 1),
          Expanded(
            child: viewport <= 0
                ? const SizedBox.shrink()
                : ClipRect(
                    child: Transform.translate(
                      offset: Offset(-hx, 0),
                      child: OverflowBox(
                        alignment: Alignment.centerLeft,
                        minWidth: 0,
                        maxWidth: _kMetaW,
                        child: SizedBox(
                          width: _kMetaW,
                          child: Row(
                            children: [
                              for (var i = 2; i < _kCols.length; i++)
                                (_kColX[i] + _kCols[i].width < visL ||
                                        _kColX[i] > visR)
                                    ? SizedBox(
                                        width: _kCols[i].width, height: _kRowH)
                                    : _dataCell(item, index, i, hoverRow),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  /// 行号格：平时是序号，悬停或已勾选时换成勾选框——「勾选行 = 选中整个文件」。
  Widget _rowNoCell(
    MediaItem item,
    int index,
    bool inSel, {
    required bool hot,
    bool active = false,
  }) {
    final checked = widget.lib.selected.contains(item.id);
    final showCheck = hot || checked;
    return Container(
      width: _kRowNoW,
      height: _kRowH,
      decoration: BoxDecoration(
        color: active ? Pal.veilStrong : (inSel ? _cPick : _cBody),
        border: active ? Border.all(color: Pal.accentLine) : null,
      ),
      alignment: Alignment.center,
      child: showCheck
          ? _TriCheck(
              state: checked ? _Tri.on : _Tri.off,
              onTap: () {
                traceLog(
                    'DBG tcheck id=${item.id} sel=${widget.lib.selected.length}');
                widget.lib.select(item, list: _visibleRows, toggle: true);
              },
            )
          : Padding(
              // 六位数序号左边留间距、不换行（2027-01-01 业主定）。
              padding: const EdgeInsets.only(left: TableGeom.rowNoPad),
              child: Text(
                '${index + 1}',
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w500,
                  height: 16 / 10.5,
                  color: inSel ? Pal.text : Pal.text3,
                ),
              ),
            ),
    );
  }

  Widget _nameCell(MediaItem item, bool inSel, {bool active = false}) {
    return Container(
      width: _kNameW,
      height: _kRowH,
      decoration: BoxDecoration(
        color: active
            ? Pal.veilStrong
            : (inSel ? Pal.veilSoft : Colors.transparent),
        border: active ? Border.all(color: Pal.accentLine) : null,
      ),
      padding: const EdgeInsets.symmetric(horizontal: TableGeom.cellPad),
      child: Row(
        children: [
          // 小方：图片给缩略图，其余给类型图标垫一块托板——深色的图
          // 直接贴在深色行底上，会读成「这一列是空的」。
          // 文本类上面有行数标签不能再小，保持 28；其余 24（2026-12-31）。
          // 骨架/小卡宽高统一（2026-12-31 业主定）：相同位置相同组件
          // 不按类型变尺寸，全类型同槽 28×28（取文本下限），骨架、
          // 图标、缩略图三态同宽高，行内左缘与图名间距恒定。
          MediaSmallCard(
            item: item,
            thumbs: widget.thumbs,
            width: TableGeom.thumb,
            height: TableGeom.thumb,
            radius: Radii.chip,
            tiny: true,
          ),
          const SizedBox(width: TableGeom.thumbGap),
          Expanded(
            child: Text(
              item.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
                height: 19 / 12.5,
                color: Pal.text,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 一个元数据格子。四种底：只读底 / 选区底 / 活动格（更亮 + 1px 亮边）/
  /// 悬停底；正在编辑的那一格换成撑满格子的输入框。
  Widget _dataCell(MediaItem item, int index, int colIdx, bool hoverRow) {
    final col = _kCols[colIdx];
    final s = _sel;
    final inSel = s != null && s.has(index, colIdx);
    final active = s != null && s.ar == index && s.ac == colIdx;
    final hover = hoverRow && _hoverCol == colIdx;
    final editing = _isEditing(item, colIdx);

    // 不能改 vs 只是为空，按这一行这一格的可写性分，不按列一刀切：
    // 只读格沉底（背景板），可编辑格透明底，空格另给可填占位（见下）。
    final editable = _editSpec(item, col) != null;
    var bg = editable ? Colors.transparent : _cReadonly;
    if (inSel) bg = active ? Pal.veilStrong : Pal.veilSoft;
    if (hover && editable && !inSel && !editing) bg = Pal.veilFaint;

    if (editing) {
      final e = _edit!;
      return Container(
        width: col.width,
        height: _kRowH,
        decoration: BoxDecoration(
          color: Pal.bg2,
          border: Border.all(color: e.saving ? Pal.line : Pal.accentLine),
        ),
        padding: const EdgeInsets.symmetric(horizontal: TableGeom.editPad),
        alignment: Alignment.centerLeft,
        child: Focus(
          onKeyEvent: (node, event) {
            if (event is! KeyDownEvent) return KeyEventResult.ignored;
            if (event.logicalKey == LogicalKeyboardKey.escape) {
              _cancelEdit();
              return KeyEventResult.handled;
            }
            if (event.logicalKey == LogicalKeyboardKey.tab) {
              final back = HardwareKeyboard.instance.isShiftPressed;
              unawaited(_commitAndMove(0, back ? -1 : 1));
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: Row(children: [
            Expanded(
                child: TextField(
              controller: e.controller,
              focusNode: e.focus,
              autofocus: true,
              readOnly: e.saving,
              style:
                  TextStyle(fontSize: 11.5, height: 17 / 11.5, color: Pal.text),
              cursorColor: Pal.accent,
              textAlignVertical: TextAlignVertical.center,
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                contentPadding: EdgeInsets.zero,
                hintText: e.saving ? '写入中…' : '填写${e.spec.label}',
                hintStyle: TextStyle(fontSize: 11, color: Pal.text4),
              ),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => unawaited(_commitAndMove(1, 0)),
              onTapOutside: (_) => _commitEdit(),
            )),
            if (e.spec.type == MetaFieldType.dateTime)
              DateTimePickButton(
                  controller: e.controller,
                  title: '选择${e.spec.label}',
                  onPicked: () => _commitEdit()),
          ]),
        ),
      );
    }

    final text = _valueOf(item, col);
    // 空格一律一条横杠，不在格子里面加格子；可填/只读靠颜色区分。
    final fillable = editable && text == '—';
    return Container(
      width: col.width,
      height: _kRowH,
      padding: const EdgeInsets.symmetric(horizontal: TableGeom.cellPad),
      alignment: col.right ? Alignment.centerRight : Alignment.centerLeft,
      decoration: BoxDecoration(
        color: bg,
        border: active ? Border.all(color: Pal.accentLine) : null,
      ),
      child: fillable
          ? Text(
              '—',
              maxLines: 1,
              textAlign: col.right ? TextAlign.right : TextAlign.left,
              style: TextStyle(
                fontSize: 11.5,
                height: 17 / 11.5,
                color: (hover || active) ? Pal.accent : Pal.text2,
              ),
            )
          : Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: col.right ? TextAlign.right : TextAlign.left,
              style: TextStyle(
                fontSize: 11.5,
                height: 17 / 11.5,
                color: editable ? _toneOf(text, col) : Pal.text3,
              ),
            ),
    );
  }

  /// 横滚条那一行：滑块 + 列数。滑块单独挂 [_h]，表头是它的滚动体。
  Widget _scrollStrip() {
    return SizedBox(
      height: _kStripH,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Insets.lg),
        child: Row(
          children: [
            Expanded(
              child: SizedBox(
                height: 6,
                child: SlimScrollbar(controller: _h, axis: Axis.horizontal),
              ),
            ),
            const SizedBox(width: Insets.md),
            Text(
              '共 ${_kCols.length} 列',
              style: TextStyle(fontSize: 11, height: 17 / 11, color: Pal.text3),
            ),
          ],
        ),
      ),
    );
  }

  // ─────────────────────────── 批量修改栏 ───────────────────────────

  /// Shell Dock 的单元格动作行；选区摘要与页签由 SelectionBar 统一画。
  Widget _cellDockActions(BuildContext context) {
    if (_sel == null) return const SizedBox.shrink();
    final items = _selItems();
    final cols = _selCols();
    final n = items.length;
    return Row(
      children: [
        Flexible(
          flex: 3,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final c in cols) ...[
                  Text(
                    _kCols[c].label,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      height: 18 / 12,
                      color: Pal.text2,
                    ),
                  ),
                  const SizedBox(width: Insets.sm),
                  _BarField(
                    key: ValueKey<int>(c),
                    controller: _barCtrl[c]!,
                    hint: _barMixed[c] == true ? '多个值' : '',
                    enabled: _barEnabled(c, items),
                    error: _barError[c],
                    onChanged: (_) => setState(() {
                      _barDirty.add(c);
                      _barError.remove(c);
                    }),
                  ),
                  const SizedBox(width: 14),
                ],
              ],
            ),
          ),
        ),
        Flexible(
          flex: 2,
          child: Text(
            '修改会写入选中的 $n 行 · Delete 清空单元格',
            textAlign: TextAlign.right,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 11, height: 17 / 11, color: Pal.text3),
          ),
        ),
        const SizedBox(width: 14),
        _BarButton(label: '取消', onTap: _dropCellSel),
        const SizedBox(width: Insets.sm),
        _BarButton(
          label: '应用到 $n 行',
          primary: true,
          onTap: (_applying || _barDirty.isEmpty) ? null : _applyBar,
        ),
      ],
    );
  }
}
