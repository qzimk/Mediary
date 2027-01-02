// MED-IARY CONTRACT
// 职责：维护 table_logic.dart 已声明的公开接口及其现有单一职责。
// 边界：仅维护当前 part 分片，不改成独立 library，不新增跨层或循环依赖。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

// ignore_for_file: invalid_use_of_protected_member

part of '../gallery.dart';

/// 可排序的列。标题 / 标签 / 备注不参与排序：它们的值要读完文件才知道，
/// 按「还没读到」排会得到一堆空值堆在顶上的假顺序。
enum _SortCol { name, size, when, shotAt }

extension on _TableViewState {
  /// 横向滚动时表体要跟着横移，这一下只能靠重建：行里的平移量是 build 期读的。
  void _onHScroll() {
    if (mounted) setState(() {});
  }

  // ───────────────────────────── 排序 ─────────────────────────────

  void _sortBy(_SortCol col) {
    setState(() {
      if (_sortCol == col) {
        _asc = !_asc;
      } else {
        _sortCol = col;
        _asc = true;
      }
      _sorted = null;
    });
    // 行顺序变了，行下标对应的文件也变了：选区作废，不把框选平移到别的行上。
    _dropCellSel();
  }

  /// 排过序的行。源 items 与排序状态任一变就重算一次，其余时间复用——
  /// 每次 build 都排 2500 条会把滚动帧拖垮。
  List<MediaItem> get _rows {
    final col = _sortCol;
    if (col == null) return widget.items;
    if (_sorted != null &&
        identical(_sortedSrc, widget.items) &&
        _sortedFor == col &&
        _sortedAsc == _asc) {
      return _sorted!;
    }
    final list = List<MediaItem>.of(widget.items);
    final dir = _asc ? 1 : -1;
    int byName(MediaItem a, MediaItem b) =>
        dir * a.name.toLowerCase().compareTo(b.name.toLowerCase());
    switch (col) {
      case _SortCol.name:
        list.sort(byName);
      case _SortCol.size:
        list.sort((a, b) {
          final c = a.size.compareTo(b.size);
          return c != 0 ? dir * c : byName(a, b);
        });
      case _SortCol.when:
        list.sort((a, b) {
          final c = a.when.compareTo(b.when);
          return c != 0 ? dir * c : byName(a, b);
        });
      case _SortCol.shotAt:
        list.sort((a, b) {
          final x = a.shotAt;
          final y = b.shotAt;
          // 没有拍摄时间的永远沉底，不跟着升降序翻上去：它们是「缺值」，
          // 不是「最早的」。
          if (x == null && y == null) return byName(a, b);
          if (x == null) return 1;
          if (y == null) return -1;
          final c = x.compareTo(y);
          return c != 0 ? dir * c : byName(a, b);
        });
    }
    _sorted = list;
    _sortedSrc = widget.items;
    _sortedFor = col;
    _sortedAsc = _asc;
    return list;
  }

  // ─────────────────────────── 元数据读取 ───────────────────────────

  /// 把「这一行要读」排进队列。合并 220ms 内的重复请求：滚动时一帧会掠过
  /// 十几行，不合并就是十几条 exiftool 一起被拉起来。
  void _wantMeta(MediaItem item) {
    final key = item.cacheKey;
    if (_meta.containsKey(key) ||
        _reading.contains(key) ||
        _queued.contains(key)) {
      return;
    }
    if (specsFor(formatOfName(item.name)).isEmpty) {
      // 这个容器没有可读的字段（未知格式）：结论是确定的，记下来就行，
      // 不必为它起一次 exiftool。
      _meta[key] = null;
      return;
    }
    _queued.add(key);
    _queue.add(item);
    traceLog('METAQ ${item.name}');
    // 快速滚动时一帧换一屏，队列会一直长。只留最近的那几十行。
    while (_queue.length > 30) {
      _queued.remove(_queue.removeAt(0).cacheKey);
    }
    _metaTimer ??=
        Timer(Duration(milliseconds: _meta.isEmpty ? 60 : 220), _pumpMeta);
  }

  Future<void> _pumpMeta() async {
    _metaTimer = null;
    // 同一时刻只允许一条泵在跑，否则两条泵会并发读同一条 exiftool 管道。
    if (_pumpRunning) return;
    _pumpRunning = true;
    try {
      while (_queue.isNotEmpty && mounted) {
        final batch = <MediaItem>[];
        while (_queue.isNotEmpty && batch.length < 24) {
          final item = _queue.removeAt(0);
          _queued.remove(item.cacheKey);
          _reading.add(item.cacheKey);
          batch.add(item);
        }
        final t0 = DateTime.now();
        Map<String, Map<MetaField, Object?>?> got;
        try {
          got = await _ctl.readMany(batch);
        } on Object {
          got = {for (final i in batch) i.cacheKey: null};
        }
        for (final item in batch) {
          _reading.remove(item.cacheKey);
        }
        traceLog('METAREAD n=${batch.length} '
            'ms=${DateTime.now().difference(t0).inMilliseconds} '
            'fallback=${_ctl.lastReadFellBack ? 1 : 0} '
            'names=${batch.map((e) => e.name).join(',')}');
        if (!mounted) return;
        setState(() {
          _meta.addAll(got);
          // 读到值之后批量栏的「原值 / 多个值」才算得出来。
          _syncBar(reset: false);
        });
      }
    } finally {
      _pumpRunning = false;
    }
    if (mounted && _queue.isNotEmpty) {
      _metaTimer ??= Timer(const Duration(milliseconds: 60), _pumpMeta);
    }
  }

  // ─────────────────────────── 字段与取值 ───────────────────────────

  /// 这一列在这个格式上该读哪个字段：按声明顺序取第一个支持的。
  MetaFieldSpec? _specFor(_TCol col, MetaFormat f) {
    for (final field in col.fields) {
      final spec = specOf(field);
      if (spec.supports(f)) return spec;
    }
    return null;
  }

  /// 这一行的这一格能不能双击进编辑。返回 null 表示只读（冻结列、拍摄参数、
  /// 格式、派生列）。
  MetaFieldSpec? _editSpec(MediaItem item, _TCol col) {
    if (col.frozen) return null;
    final fmt = formatOfName(item.name);
    final spec = _specFor(col, fmt);
    // 格式层不可写（TIFF/MP4/未知）就不激活：相机/镜头 spec 可写但容器
    // 写不进去时，格子曾亮成可编辑、双击又被拦，读作激活状态丢失。
    if (spec == null || !spec.writable || !fmt.writable) return null;
    return spec;
  }

  /// 一个格子要显示的字。三态跟仓库口径一致：`…` 还没读到 / `读不出` 读失败 /
  /// `—` 读到但没有值。
  String _valueOf(MediaItem item, _TCol col) {
    if (col.kind == _ColKind.rowNo) return '';
    if (col.kind == _ColKind.name) return item.name;
    final fact = _factOf(item, col.label);
    if (fact != null) return fact;
    // 元数据列：按格式取字段，再按「读没读到」分三态。
    final spec = _specFor(col, formatOfName(item.name));
    if (spec == null) return '—'; // 这个格式没有这个字段
    if (spec.field == MetaField.shotAt && item.shotAt != null) {
      return _ymdHm(item.shotAt!);
    }
    if (!_meta.containsKey(item.cacheKey)) return '…';
    final values = _meta[item.cacheKey];
    if (values == null) return '读不出';
    final v = values[spec.field];
    if (v == null) return '—';
    final s = MetaEditController.displayValue(spec, v);
    return s.isEmpty ? '—' : s;
  }

  /// 不用读文件就能给的几列（索引 / 解码结果）。null = 这一列不在这，
  /// 继续走元数据那条路。
  String? _factOf(MediaItem item, String label) {
    switch (label) {
      case '分辨率':
        final w = item.pixelWidth;
        final h = item.pixelHeight;
        if (w == null || h == null || w <= 0 || h <= 0) return '—';
        return '$w × $h';
      case '时长':
        final d = item.duration ??
            (item.audio?.durationMs == null
                ? null
                : item.audio!.durationMs! / 1000);
        if (d == null || d <= 0) return '—';
        return fmtDur(d);
      case '采样率':
        final r = item.audio?.sampleRate;
        if (r == null || r <= 0) return '—';
        return '${(r / 1000).round()} kHz';
      case '声道':
        final c = item.audio?.channels;
        if (c == null || c <= 0) return '—';
        return switch (c) {
          1 => '单声道',
          2 => '立体声',
          _ => '$c 声道',
        };
      case '页数':
        final p = item.pages;
        return p == null || p <= 0 ? '—' : '$p';
      case '格式':
        // 签名说了算：`.png` 里装 GIF 时这里显示 GIF，跟文件名无关。
        return item.formatLabel;
      case '大小':
        return humanSize(item.size);
      case '修改时间':
        return _ymdHm(item.modified);
      case '来源':
        final seg = item.dir.split('/').where((s) => s.isNotEmpty).toList();
        return seg.isEmpty ? '—' : seg.last;
    }
    return null;
  }

  /// 格子文字的颜色：空值 / 读不出最弱，只读列次之，正常值最亮。
  Color _toneOf(String text, _TCol col) {
    if (text == '—' || text == '…' || text == '读不出') return Pal.text4;
    return col.tint ? Pal.text3 : Pal.text;
  }

  // ─────────────────────────── 选区 ───────────────────────────

  void _dropCellSel() {
    if (_sel == null && _barCtrl.isEmpty) return;
    setState(() {
      _sel = null;
      _dragging = false;
      _clearBar();
    });
  }

  void _clearBar() {
    for (final c in _barCtrl.values) {
      c.dispose();
    }
    _barCtrl.clear();
    _barDirty.clear();
    _barMixed.clear();
    _barError.clear();
  }

  /// 选中的列下标（升序，去掉冻结列）。冻结列能选中、能被高亮，但没有输入框：
  /// 它们是文件的身份，不是可批改的字段。
  List<int> _selCols() {
    final s = _sel;
    if (s == null) return const <int>[];
    return [
      for (var c = s.c0; c <= s.c1; c++)
        if (!_kCols[c].frozen) c,
    ];
  }

  List<MediaItem> _selItems() {
    final s = _sel;
    if (s == null) return const <MediaItem>[];
    final rows = _visibleRows;
    if (rows.isEmpty) return const <MediaItem>[];
    final last = math.min(s.r1, rows.length - 1);
    if (s.r0 > last) return const <MediaItem>[];
    return [for (var r = s.r0; r <= last; r++) rows[r]];
  }

  /// 按当前选区重建 / 刷新批量栏的输入框。
  ///
  /// [reset]=true 用于选区变化（列集合可能变了）；false 用于元数据刚读回来
  /// （只把还没被用户改过的框换成算得出来的原值）。
  void _syncBar({required bool reset}) {
    final cols = _selCols().toSet();
    if (reset) {
      for (final k in _barCtrl.keys.toList()) {
        if (cols.contains(k)) {
          _barCtrl[k]!.text = '';
        } else {
          _barCtrl.remove(k)!.dispose();
          _barDirty.remove(k);
          _barError.remove(k);
        }
      }
      _barMixed.removeWhere((k, _) => !cols.contains(k));
    }
    for (final c in cols) {
      _barCtrl.putIfAbsent(c, TextEditingController.new);
      final values = [for (final i in _selItems()) _valueOf(i, _kCols[c])];
      final known = values.every((v) => v != '…' && v != '读不出' && v != '—');
      final mixed = values.toSet().length > 1;
      _barMixed[c] = mixed;
      if (_barDirty.contains(c)) continue;
      _barCtrl[c]!.text = (known && !mixed) ? values.first : '';
    }
  }

  /// 选中的这一列在 [item] 上对应哪个可写字段（同一列在不同容器里可能不同名）。
  MetaFieldSpec? _barSpec(_TCol col, MediaItem item) {
    final spec = _specFor(col, formatOfName(item.name));
    if (spec == null || !spec.writable) return null;
    return spec;
  }

  void _pressAt(Offset p, List<MediaItem> rows, double hx) {
    final r = _rowAt(p.dy, rows.length);
    final c = _colAt(p.dx, hx);
    if (r == null || c == null) return;
    // 行号格中间的勾选框自己接手势（「勾选行 = 选中整个文件」），这里不要
    // 把它当成「选中这一格」；框外那一圈仍可选中整格。
    // 让开的范围必须与 [_TriCheck] 的命中区一样大（[_TriCheck.hit]）：只让开
    // 方框本身的话，点它外圈会「勾上这一行 + 又选中这一格」，两个动作一起发生。
    if (c == 0 && (p.dx - _kRowNoW / 2).abs() <= _TriCheck.hit / 2) return;
    _focus.requestFocus();
    // 双击进编辑；已经是活动格时单击也进（电子表格手感，省一次点击）。
    final s0 = _sel;
    if (_dbl.register('$r|$c') ||
        (s0 != null &&
            s0.ar == r &&
            s0.ac == c &&
            s0.cells == 1 &&
            _editSpec(rows[r], _kCols[c]) != null)) {
      _beginEdit(r, c, rows);
      return;
    }
    setState(() {
      _sel = _CellSel(r, c);
      _dragging = true;
      _dragRow = r;
      _dragCol = c;
    });
    _syncBar(reset: true);
  }

  void _dragAt(Offset p, List<MediaItem> rows, double hx) {
    if (!_dragging) return;
    final s = _sel;
    if (s == null) return;
    final r = _rowAt(p.dy, rows.length);
    final c = _colAt(p.dx, hx);
    if (r == null || c == null) return;
    if (r == _dragRow && c == _dragCol) return;
    setState(() {
      _dragRow = r;
      _dragCol = c;
      s.extendTo(r, c);
    });
    _syncBar(reset: true);
  }

  void _releaseAt() {
    if (!_dragging) return;
    setState(() => _dragging = false);
  }

  /// 屏幕 y（表体局部坐标）落到第几行。
  int? _rowAt(double y, int rowCount) =>
      TableGeom.rowAt(y, _vOff.value, rowCount);

  /// 屏幕 x 落到第几列。冻结列固定在左边，滚动区的列按横滚位移平移；
  /// 两边都换算到「全表坐标」再查 [_kColX]。
  int? _colAt(double x, double hx) => TableGeom.colAt(x, hx);


  // ─────────────────────────── 编辑 ───────────────────────────

  bool _isEditing(MediaItem item, int col) {
    final e = _edit;
    return e != null && e.col == col && e.item.id == item.id;
  }

  void _beginEdit(int row, int col, List<MediaItem> rows) {
    final item = rows[row];
    final c = _kCols[col];
    if (c.frozen) {
      // 行号与文件名是文件的身份，不可编辑；双击在这里就是「打开这个文件」。
      widget.onOpen(item);
      return;
    }
    final spec = _editSpec(item, c);
    if (spec == null) {
      // 各自改法（2027-01-01 业主定）：文本类（相机/镜头等）双击活性
      // 文本输入、时间类带日历钮、不可改的明示原因——双击没反应读作
      // 坏了，不许静默装死。
      widget.lib.toast(_readonlyReason(item, c));
      return;
    }
    final blocked = _ctl.blockReason(item);
    if (blocked != null) {
      // 写不进去是做不到、不是点错了：原因直出，不藏进 i 标。
      widget.lib.toast(blocked);
      return;
    }
    final initial = _editText(item, spec);
    traceLog('DBG tedit item=${item.name} field=${spec.field.name}');
    final old = _edit;
    if (old != null) {
      old.controller.dispose();
      old.focus.dispose();
    }
    final ctrl = TextEditingController(text: initial)
      ..selection = TextSelection(baseOffset: 0, extentOffset: initial.length);
    setState(() {
      // 双击直达编辑也要落活动格：不落 _sel，编辑结束高亮就没了。
      _sel = _CellSel(row, col);
      _edit = _TableEdit(
        col: col,
        item: item,
        spec: spec,
        controller: ctrl,
        focus: FocusNode(debugLabel: 'table-cell'),
      );
    });
  }

  /// 不可改格的明示原因，按类分：派生事实 / 拍摄参数只读 /
  /// 容器不支持该字段 / 容器只读。
  String _readonlyReason(MediaItem item, _TCol col) {
    final fmt = formatOfName(item.name);
    final spec = _specFor(col, fmt);
    if (col.fields.isEmpty) return '「${col.label}」是读出来的事实，不能改';
    if (spec == null) return '「${col.label}」在这个格式上没有可改的字段';
    if (!spec.writable) return '「${col.label}」是拍摄参数，只读不能改';
    return unsupportedReason(fmt) ?? '「${col.label}」在这个文件上不能改';
  }

  String _editText(MediaItem item, MetaFieldSpec spec) {
    if (spec.field == MetaField.shotAt) {
      final v = item.shotAt;
      return v == null
          ? ''
          : MetaEditController.displayValue(specOf(MetaField.shotAt), v);
    }
    final values = _meta[item.cacheKey];
    final v = values?[spec.field];
    return v == null ? '' : MetaEditController.displayValue(spec, v);
  }

  void _cancelEdit() {
    final e = _edit;
    if (e == null) return;
    setState(() => _edit = null);
    e.controller.dispose();
    e.focus.dispose();
  }

  Future<bool> _commitEdit() async {
    final e = _edit;
    if (e == null || e.saving) return false;
    final raw = e.controller.text;
    final value = MetaEditController.parseValue(e.spec, raw);
    // 空 = 清空这一项；非空但解析不了 = 写法不对，整条不提交，也不悄悄截断。
    if (raw.trim().isNotEmpty && value == null) {
      widget.lib.toast('「${e.spec.label}」写法不对：${_hintFor(e.spec)}');
      return false;
    }
    setState(() => e.saving = true);
    final r = await _ctl.apply(e.item, {e.spec.field: value});
    if (!mounted) return false;
    if (!r.ok) {
      setState(() => e.saving = false);
      widget.lib.toast(r.error ?? '写入失败');
      return false;
    }
    _meta.remove(e.item.cacheKey);
    _cancelEdit();
    widget.lib.refreshSelection();
    widget.lib.notifyItemsChanged();
    widget.lib.toast(r.note ?? '已写入「${e.spec.label}」');
    // 写完再读一遍：写进去的值就是文件里的真值，界面不该靠猜。
    if (e.spec.field != MetaField.shotAt) _wantMeta(e.item);
    if (_sel != null) _syncBar(reset: true);
    return true;
  }

  /// 提交后跳到相邻可编辑格继续填：Tab 右、Shift+Tab 左、回车下。
  /// 跳过只读格；到行尾换下一行第一个可编辑格。提交失败留在原格。
  Future<void> _commitAndMove(int dr, int dc) async {
    final e = _edit;
    final s = _sel;
    if (e == null || s == null) return;
    final r0 = s.ar;
    final c0 = e.col;
    if (!await _commitEdit()) return;
    if (!mounted) return;
    final rows = _visibleRows;
    var r = r0;
    var c = c0;
    for (var step = 0; step < rows.length * _kCols.length; step++) {
      r += dr;
      c += dc;
      if (dc != 0 && c >= _kCols.length) {
        c = 2;
        r++;
      }
      if (dc != 0 && c < 2) {
        c = _kCols.length - 1;
        r--;
      }
      if (r < 0 || r >= rows.length) return;
      if (_editSpec(rows[r], _kCols[c]) == null) continue;
      setState(() => _sel = _CellSel(r, c));
      _syncBar(reset: true);
      _beginEdit(r, c, rows);
      return;
    }
  }

  /// 键盘删除只作用于活动单元格——这与「活动格比选区更亮」是同一件事的两半：
  /// 用户看得见是哪一格，才敢按删除。
  Future<void> _clearActiveCell() async {
    final s = _sel;
    if (s == null) return;
    final rows = _visibleRows;
    if (rows.isEmpty || s.ar >= rows.length) return;
    final item = rows[s.ar];
    final col = _kCols[s.ac];
    final spec = _editSpec(item, col);
    if (spec == null) return; // 只读格：删不掉，也不必弹一句解释
    final blocked = _ctl.blockReason(item);
    if (blocked != null) {
      widget.lib.toast(blocked);
      return;
    }
    final r = await _ctl.apply(item, {spec.field: null});
    if (!mounted) return;
    if (!r.ok) {
      widget.lib.toast(r.error ?? '写入失败');
      return;
    }
    _meta.remove(item.cacheKey);
    widget.lib.refreshSelection();
    widget.lib.notifyItemsChanged();
    widget.lib.toast(r.note ?? '已清空「${col.label}」');
    _wantMeta(item);
    if (_sel != null) _syncBar(reset: true);
  }

  String _hintFor(MetaFieldSpec spec) => switch (spec.type) {
        MetaFieldType.dateTime => '要写成 2023-08-15 14:22:00',
        MetaFieldType.integer => '要填整数',
        MetaFieldType.coordinate => '要写成 23.5N 或 112.4E',
        MetaFieldType.seconds => '要填秒数',
        MetaFieldType.multiText => '多个值用顿号或逗号分开',
        MetaFieldType.text => '这一项里有写不进去的字符',
      };

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    // 单格编辑是实时交互：编辑中键盘全归输入框（退格删字、方向键移光标、
    // 回车提交），表格层不拦截——否则退格会被当成「清空单元格」写盘。
    if (_edit != null) return KeyEventResult.ignored;
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.delete ||
        event.logicalKey == LogicalKeyboardKey.backspace) {
      unawaited(_clearActiveCell());
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _dropCellSel();
      return KeyEventResult.handled;
    }
    final s = _sel;
    final rows = _visibleRows;
    if (s == null || rows.isEmpty) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter ||
        event.logicalKey == LogicalKeyboardKey.f2) {
      if (s.ar < rows.length) _beginEdit(s.ar, s.ac, rows);
      return KeyEventResult.handled;
    }
    final (dr, dc) = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowUp => (-1, 0),
      LogicalKeyboardKey.arrowDown => (1, 0),
      LogicalKeyboardKey.arrowLeft => (0, -1),
      LogicalKeyboardKey.arrowRight => (0, 1),
      _ => (0, 0),
    };
    if (dr == 0 && dc == 0) return KeyEventResult.ignored;
    final r = (s.ar + dr).clamp(0, rows.length - 1);
    final c = (s.ac + dc).clamp(0, _kCols.length - 1);
    setState(() => _sel = _CellSel(r, c));
    _syncBar(reset: true);
    // 活动行滚出视口时跟过去。
    final ctl = widget.controller;
    if (ctl != null && ctl.hasClients) {
      final top = r * _kRowH;
      final off = ctl.offset;
      if (top < off) ctl.jumpTo(top);
      if (top + _kRowH > off + _bodyH) ctl.jumpTo(top + _kRowH - _bodyH);
    }
    return KeyEventResult.handled;
  }

  // ─────────────────────────── 批量写入 ───────────────────────────

  /// 「应用到 N 行」：把用户真改过的那几列写进选中的行。
  ///
  /// 写盘只走 [MetaEditController.apply]（经 [runMetaBatch] 的父子任务包装），
  /// 页面不自己起 exiftool、不自己动文件。
  Future<void> _applyBar() async {
    if (_applying) return;
    _barError.clear();
    final dirty = _barDirty.toList()..sort();
    if (dirty.isEmpty) return;
    final selected = _selItems();
    if (selected.isEmpty) return;
    // 云端占位先分出来（2027-01-02 功能坡，0.4 设计 §筛选/批量）：表格
    // 批量栏此前不查 blockReason，占位行混进写队列后在控制器层被记成
    // 「不在本机索引里」的失败，账讲不清。占位口径与批量页预检一致：
    // 本批不写入、不触发下载，先报占位数与内容总量再写本地行。
    final placeholders = selected.where((i) => i.cloudPlaceholder).toList();
    final items = selected.where((i) => !i.cloudPlaceholder).toList();
    final placeholderNote = placeholders.isEmpty
        ? ''
        : ' · ${placeholders.length} 个云端占位未写入（内容共 '
            '${humanSize(placeholders.fold(0, (s, i) => s + i.size))}，'
            '写入需先下载）';
    if (items.isEmpty) {
      widget.lib.toast('选中的都是云端占位$placeholderNote，本批不写入、不触发下载');
      return;
    }

    // 字段 → 这一批行。同一列在不同容器里对应的 tag 不同（标题：JPG 是
    // XMP:Title、MP3 是 ID3:Title），必须分成两条写命令，不能混成一条。
    final jobs =
        <MetaField, ({String label, Object? value, List<MediaItem> items})>{};
    final skipped = <MetaSkip>[];
    for (final c in dirty) {
      final col = _kCols[c];
      final raw = _barCtrl[c]?.text ?? '';
      final groups = <MetaField, List<MediaItem>>{};
      MetaFieldSpec? any;
      for (final item in items) {
        final spec = _barSpec(col, item);
        if (spec == null) {
          skipped.add(MetaSkip(
            id: item.id,
            name: item.name,
            reason: '「${col.label}」这个格式没有可写的字段',
          ));
          continue;
        }
        any ??= spec;
        groups.putIfAbsent(spec.field, () => <MediaItem>[]).add(item);
      }
      if (any == null) {
        _barError[c] = '「${col.label}」在选中的这些文件上写不进去';
        continue;
      }
      final value = MetaEditController.parseValue(any, raw);
      if (raw.trim().isNotEmpty && value == null) {
        _barError[c] = _hintFor(any);
        continue;
      }
      for (final g in groups.entries) {
        jobs[g.key] = (label: col.label, value: value, items: g.value);
      }
    }
    if (_barError.isNotEmpty) {
      setState(() {});
      return;
    }
    if (jobs.isEmpty) return;

    setState(() => _applying = true);
    var ok = 0;
    var failed = 0;
    for (final job in jobs.entries) {
      final out = await runMetaBatch(
        label: '写入：${job.value.label}',
        items: job.value.items,
        changes: {job.key: job.value.value},
        skipped: skipped,
        controller: _ctl,
      );
      ok += out.ok;
      failed += out.failed;
    }
    if (!mounted) return;
    for (final i in items) {
      _meta.remove(i.cacheKey);
      _wantMeta(i);
    }
    setState(() {
      _applying = false;
      _barDirty.clear();
      _syncBar(reset: true);
    });
    widget.lib.refreshSelection();
    widget.lib.notifyItemsChanged();
    if (failed > 0) {
      // 失败属 R25 的例外：原因要直出，动作是去任务面板看逐项明细。
      widget.lib
          .toast('写入 $ok 项 · 失败 $failed 项（逐项原因见任务面板）$placeholderNote');
    } else {
      widget.lib.toast('已写入 $ok 项$placeholderNote');
    }
  }

  // ─────────────────────────── 取证通道 ───────────────────────────

  void _debugSort(String col) {
    final target = switch (col) {
      'name' => _SortCol.name,
      'size' => _SortCol.size,
      'when' => _SortCol.when,
      'shotAt' => _SortCol.shotAt,
      _ => null,
    };
    if (target == null) return;
    _sortBy(target);
  }

  void _debugHScroll(double px) {
    if (!_h.hasClients) return;
    final max = _h.position.maxScrollExtent;
    _h.jumpTo(px < 0 ? max : px.clamp(0.0, max));
    traceLog('DBG thscroll px=${_h.offset.round()} max=${max.round()} '
        'metaW=${_kMetaW.round()}');
  }

  void _debugCommitEdit(String text) {
    final e = _edit;
    if (e == null) {
      traceLog('DBG tcommit skipped: not editing');
      return;
    }
    e.controller.text = text;
    _barDirty.add(e.col);
    traceLog('DBG tcommit field=${e.spec.field.name} text=$text');
    unawaited(_commitEdit());
  }

  void _debugSelectCell(String range) {
    final parts = range.split(',').map((s) => int.tryParse(s.trim())).toList();
    if (parts.length != 4 || parts.any((p) => p == null)) return;
    final rows = _visibleRows.isEmpty ? widget.items : _visibleRows;
    if (rows.isEmpty) return;
    setState(() {
      _sel = _CellSel(
        parts[0]!.clamp(0, rows.length - 1),
        parts[1]!.clamp(0, _kCols.length - 1),
      )..extendTo(
          parts[2]!.clamp(0, rows.length - 1),
          parts[3]!.clamp(0, _kCols.length - 1),
        );
      _dragging = false;
    });
    _syncBar(reset: true);
    traceLog('DBG tcell r${_sel!.r0}-${_sel!.r1} c${_sel!.c0}-${_sel!.c1}');
  }

  void _debugBeginEdit(String fieldName) {
    final src = _visibleRows.isEmpty ? widget.items : _visibleRows;
    final limit = src.length < 12 ? src.length : 12;
    final want = switch (fieldName) {
      'auto' => const <MetaField>[
          MetaField.shotAt,
          MetaField.title,
          MetaField.keywords
        ],
      'shotAt' => const <MetaField>[MetaField.shotAt],
      'title' => const <MetaField>[MetaField.title],
      'keywords' => const <MetaField>[MetaField.keywords],
      _ => const <MetaField>[],
    };
    if (want.isEmpty) return;
    // 先记下第一个能改的格子，遇到带内容的就立刻用它：有值的格子比空格子更
    // 能证明「真的进了编辑态」。全都没有值时仍用第一个——以前会退到最后一行
    // （第 12 行），那一行在视口外，截图上根本看不到编辑框。
    (int, int)? first;
    for (var i = 0; i < limit; i++) {
      final item = src[i];
      for (var c = 0; c < _kCols.length; c++) {
        final col = _kCols[c];
        if (!want.any(col.fields.contains)) continue;
        final spec = _editSpec(item, col);
        if (spec == null) continue;
        if (_specFor(col, formatOfName(item.name)) == null) continue;
        first ??= (i, c);
        if (_editText(item, spec).isEmpty) continue;
        setState(() => _sel = _CellSel(i, c));
        _syncBar(reset: true);
        _beginEdit(i, c, src);
        return;
      }
    }
    final pick = first;
    if (pick == null) return;
    setState(() => _sel = _CellSel(pick.$1, pick.$2));
    _syncBar(reset: true);
    _beginEdit(pick.$1, pick.$2, src);
  }

  // ─────────────────────────── 渲染 ───────────────────────────

  /// 表头全选框的三态。行数多时每次 build 都要数一遍已选，但 Set 查表是
  /// 常数时间，2500 条约 50µs，够便宜。
  _Tri _allState(List<MediaItem> rows) {
    if (rows.isEmpty) return _Tri.off;
    var n = 0;
    for (final r in rows) {
      if (widget.lib.selected.contains(r.id)) n++;
    }
    if (n == 0) return _Tri.off;
    return n == rows.length ? _Tri.on : _Tri.mixed;
  }

  void _toggleAll(List<MediaItem> rows) {
    if (rows.isEmpty) return;
    if (_allState(rows) == _Tri.on) {
      widget.lib.clearSelection();
    } else {
      widget.lib.selectAll(rows);
    }
    setState(() {});
  }

  /// 这一列在选中的这些行上能不能写：每一行都要有一个可写字段。
  /// 只读列（格式、拍摄参数、索引事实）在批量栏里就是禁用输入框。
  bool _barEnabled(int colIdx, List<MediaItem> items) {
    if (items.isEmpty) return false;
    final col = _kCols[colIdx];
    for (final i in items) {
      if (_barSpec(col, i) == null) return false;
    }
    return true;
  }
}
