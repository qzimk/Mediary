// MED-IARY CONTRACT
// 职责：筛选浮层与已生效条件 chips
// 边界：仅维护当前 part 分片，不改成独立 library，不新增跨层或循环依赖。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 筛选浮层与已生效条件 chips
///
/// part：与宿主同处一个 library，私有成员照旧可见，拆分不改调用点。
part of '../../main.dart';

/// 筛选面板（2026-12-31 重构）：左边类型已定大类，筛选里不再给
/// 文件类型（功能冗余）；格式精细筛选并进左边类型按钮的二级菜单
/// （同日业主纠正，不放筛选面板顶部），这里只留大小/时间/快捷
/// 与高级条件（联动索引元数据做准确筛选）。
class FilterPanel extends StatelessWidget {
  const FilterPanel({required this.lib});
  final Library lib;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 364,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 600),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              _Group(label: '大小', children: [
                _FilterChip(label: '< 1 MB', active: lib.filterSize == 'small', onTap: () => lib.toggleFilter('size', 'small')),
                _FilterChip(label: '1–20 MB', active: lib.filterSize == 'mid', onTap: () => lib.toggleFilter('size', 'mid')),
                _FilterChip(label: '20–100 MB', active: lib.filterSize == 'big', onTap: () => lib.toggleFilter('size', 'big')),
                _FilterChip(label: '> 100 MB', active: lib.filterSize == 'huge', onTap: () => lib.toggleFilter('size', 'huge')),
              ]),
              _Group(label: '修改时间', children: [
                _FilterChip(label: '今天', active: lib.filterTime == 'today', onTap: () => lib.toggleFilter('time', 'today')),
                _FilterChip(label: '近 7 天', active: lib.filterTime == 'week', onTap: () => lib.toggleFilter('time', 'week')),
                _FilterChip(label: '近 30 天', active: lib.filterTime == 'month', onTap: () => lib.toggleFilter('time', 'month')),
                _FilterChip(label: '近一年', active: lib.filterTime == 'year', onTap: () => lib.toggleFilter('time', 'year')),
              ]),
              _Group(label: '快捷', children: [
                _FilterChip(label: '只看收藏', active: lib.filterFav, onTap: () => lib.toggleFilter('fav')),
                for (final e in kQuickFilters.entries)
                  _FilterChip(
                    label: e.value,
                    active: lib.filterQuick.contains(e.key),
                    onTap: () => lib.toggleQuickFilter(e.key),
                  ),
              ]),
              _AdvSection(lib: lib),
              // 清除筛选小占位靠右（2026-12-31 业主定）：整行大块
              // 太容易误触把条件全清掉；小字小热区、悬停才浮起。
              Align(
                alignment: Alignment.centerRight,
                child: _HoverTap(
                  onTap: lib.clearFilters,
                  radius: Radii.control,
                  builder: (hover) => Container(
                    key: const ValueKey('clear-filters'),
                    height: 24,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    decoration: BoxDecoration(
                      color: hover ? Pal.veilHover : Colors.transparent,
                      borderRadius: BorderRadius.circular(Radii.control),
                    ),
                    child: Center(
                      widthFactor: 1,
                      child: Text('清除筛选',
                          style: Tx.faint.copyWith(
                              color: hover ? Pal.text2 : Pal.text4)),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 高级条件：字段 × 运算符 × 值，行式组合；全部满足（与）/
/// 任一满足（或）可切换。字段全集见 kAdvFields（索引真有的元数据）。
///
/// UI 按设计系统逐项守（2026-12-31 业主批评后重做）：
/// - 层级间距不倒置：组标题到首行净距（标题下 8）大于行与行
///   净距（6），标题不贴行、行不散架；
/// - 提示收 i 图标：口径说明不常驻占行；
/// - 下拉不用原生 DropdownButton（弹窗内二级 UI 规则）：字段/
///   运算符走 MenuAnchor + appMenuItem（标题栏菜单美化档：26px
///   图标底块、13px 文字、选中勾选、圆角悬停），触发器 bg3
///   描边胶囊；
/// - 字号只用 Tx 档（12 正文 / 10 分组标签下限），数字 tabular；
/// - 行高统一 32，字段/运算符/值/删除同高对齐；间距只用
///   Insets 档，相邻元素间隔只算一次（边界退让）。
class _AdvSection extends StatelessWidget {
  const _AdvSection({required this.lib});
  final Library lib;

  @override
  Widget build(BuildContext context) {
    return Padding(
      // 与下一组（清除筛选）的间隔只算一次：本组下担 10，
      // 下一组不再叠自己的上边距。
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            // 左缘与 _Group 标题同线（2）；下距 8 > 行距 6，层级不倒置。
            padding: const EdgeInsets.fromLTRB(2, 4, 2, Insets.sm),
            child: Row(
              children: [
                Text('高级条件', style: Tx.faint.copyWith(letterSpacing: 1.2)),
                const SizedBox(width: Insets.inline),
                const InfoDot(
                    text: '条件联动索引元数据准确筛选。全部满足 = 每条都要成立；'
                        '任一满足 = 成立一条即可。值没填或填错的条件不参与判定，'
                        '不会把整页筛空。'),
                const Spacer(),
                _AdvModeSwitch(lib: lib),
              ],
            ),
          ),
          if (lib.advConds.isEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: Insets.sm),
              child: Text('暂无条件，添加一条按元数据准确筛选',
                  style: Tx.faint.copyWith(color: Pal.text4)),
            ),
          for (var idx = 0; idx < lib.advConds.length; idx++)
            Padding(
              padding: EdgeInsets.only(
                  bottom: idx == lib.advConds.length - 1 ? Insets.sm : 6),
              child: _AdvRow(lib: lib, index: idx),
            ),
          _AdvAddButton(onTap: lib.addAdvCond),
        ],
      ),
    );
  }
}

/// 与/或切换：两段胶囊，选中段 accentSoft + accentLine 描边
/// （与筛选 chip 同口径），未选段纯填充；悬停圆角 pill。
class _AdvModeSwitch extends StatelessWidget {
  const _AdvModeSwitch({required this.lib});
  final Library lib;

  @override
  Widget build(BuildContext context) {
    Widget seg(String mode, String label) {
      final active = lib.advMode == mode;
      return _HoverTap(
        onTap: () => lib.setAdvMode(mode),
        radius: Radii.pill,
        builder: (hover) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
          decoration: BoxDecoration(
            color: active
                ? Pal.accentSoft
                : (hover ? Pal.veilHover : Colors.transparent),
            borderRadius: BorderRadius.circular(Radii.pill),
            border: Border.all(
              color: active ? Pal.accentLine : Colors.transparent,
              width: Strokes.hairline,
            ),
          ),
          child: Text(label,
              style: Tx.faint
                  .copyWith(color: active ? Pal.accent2 : Pal.text2)),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: Pal.veil,
        borderRadius: BorderRadius.circular(Radii.pill),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        seg('all', '全部满足'),
        seg('any', '任一满足'),
      ]),
    );
  }
}

/// 添加条件：整行按钮，悬停浮起（veil → veilHover），圆角 control，
/// 图标+文字同 Tx 档，不用裸文字链接。
class _AdvAddButton extends StatelessWidget {
  const _AdvAddButton({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return _HoverTap(
      onTap: onTap,
      radius: Radii.control,
      builder: (hover) => AnimatedContainer(
        key: const ValueKey('adv-add'),
        duration: const Duration(milliseconds: 100),
        height: 32,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: hover ? Pal.veilHover : Pal.veil,
          borderRadius: BorderRadius.circular(Radii.control),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.add, size: 14, color: Pal.text3),
          const SizedBox(width: Insets.xs),
          Text('添加条件', style: Tx.body2.copyWith(color: Pal.text2)),
        ]),
      ),
    );
  }
}

/// 悬停+点击的统一小件：圆角悬停面、指针手型、键盘可达
/// （FocusRingBox）。高级条件区所有可点元素走这一件，不各写各的。
class _HoverTap extends StatefulWidget {
  const _HoverTap(
      {required this.onTap, required this.radius, required this.builder});
  final VoidCallback onTap;
  final double radius;
  final Widget Function(bool hover) builder;

  @override
  State<_HoverTap> createState() => _HoverTapState();
}

class _HoverTapState extends State<_HoverTap> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return FocusRingBox(
      onActivate: widget.onTap,
      radius: widget.radius,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) {
          if (mounted && !_hover) setState(() => _hover = true);
        },
        onExit: (_) {
          if (mounted && _hover) setState(() => _hover = false);
        },
        child: GestureDetector(
          onTap: widget.onTap,
          child: widget.builder(_hover),
        ),
      ),
    );
  }
}

class _AdvRow extends StatelessWidget {
  const _AdvRow({required this.lib, required this.index});
  final Library lib;
  final int index;

  @override
  Widget build(BuildContext context) {
    final cond = lib.advConds[index];
    final def = kAdvFields.firstWhere((f) => f.id == cond.field,
        orElse: () => kAdvFields.first);
    // 行高统一 32（2026-12-31 业主截图纠正）：四件各自锁高，
    // 不靠 Row stretch——值输入框内边距+行高在 Windows 字体
    // 度量下会撑过 32，下拉/删除却被压住，一行高低不齐。
    return SizedBox(
      height: 32,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          SizedBox(
            key: ValueKey('adv-field-$index'),
            height: 32,
            child: _AdvDropdown(
            label: def.label,
            items: [for (final f in kAdvFields) (f.id, f.label)],
            selected: cond.field,
              onChanged: (v) => lib.updateAdvCond(index, field: v),
            ),
          ),
          const SizedBox(width: Insets.xs + 1),
          SizedBox(
            key: ValueKey('adv-op-$index'),
            height: 32,
            child: _AdvDropdown(
            label: advOpLabel(cond.op),
            items: [for (final op in def.ops) (op, advOpLabel(op))],
            selected: cond.op,
              onChanged: (v) => lib.updateAdvCond(index, op: v),
            ),
          ),
          const SizedBox(width: Insets.xs + 1),
          Expanded(
            child: SizedBox(
              key: ValueKey('adv-value-$index'),
              height: 32,
              child: _AdvValueField(
                key: ValueKey('adv-$index-${cond.field}'),
                initialValue: cond.value,
                hint: def.numeric ? '数值' : '关键词',
                onChanged: (v) => lib.updateAdvCond(index, value: v),
              ),
            ),
          ),
          if (def.unit.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: Insets.xs),
              child: Align(
                alignment: Alignment.center,
                child: Text(def.unit.trim(),
                    style: Tx.faint.copyWith(color: Pal.text4)),
              ),
            ),
          const SizedBox(width: Insets.xs),
          SizedBox(
            key: ValueKey('adv-delete-$index'),
            width: 28,
            height: 32,
            child: _HoverTap(
            onTap: () => lib.removeAdvCond(index),
            radius: Radii.control,
            builder: (hover) => Tooltip(
              message: '删除这条条件',
              child: Container(
                width: 28,
                height: 32,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: hover ? Pal.veilHover : Colors.transparent,
                  borderRadius: BorderRadius.circular(Radii.control),
                ),
                child: Icon(Icons.close,
                    size: 14, color: hover ? Pal.text2 : Pal.text4),
              ),
            ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 值输入框：底色由外层容器自绘满 32 高，不靠 InputDecorator
/// 撑高——Windows 字体度量下装饰器实际绘制高会缩水，值框比
/// 下拉矮一截（2026-12-31 业主实机截图，云端断言量的是
/// SizedBox 外框、量不到绘制缩水）。文字垂直居中，聚焦描边
/// accentLine 由容器画，与下拉触发器同形同高。
class _AdvValueField extends StatefulWidget {
  const _AdvValueField({
    super.key,
    required this.initialValue,
    required this.hint,
    required this.onChanged,
  });
  final String initialValue;
  final String hint;
  final ValueChanged<String> onChanged;

  @override
  State<_AdvValueField> createState() => _AdvValueFieldState();
}

class _AdvValueFieldState extends State<_AdvValueField> {
  final _focus = FocusNode();
  late final _controller =
      TextEditingController(text: widget.initialValue);

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 32,
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: Insets.sm),
      decoration: BoxDecoration(
        color: Pal.veilHover,
        borderRadius: BorderRadius.circular(Radii.field),
        border: Border.all(
          color: _focus.hasFocus ? Pal.accentLine : Colors.transparent,
          width: Strokes.hairline,
        ),
      ),
      // 文字走 FieldInput 同一口径：行盒钉 1.2em、even 分布、
      // 墨迹上移校正 kFieldInkShift。旧版自写 TextFormField
      // height:1.0 几何居中，中文字形墨迹重心偏下、实机贴下
      // （2026-12-31 业主纠正：是贴下不是贴上）。
      child: FieldInput(
        controller: _controller,
        focusNode: _focus,
        hint: widget.hint,
        style: Tx.body2.copyWith(
          color: Pal.text,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
        onChanged: widget.onChanged,
      ),
    );
  }
}

/// 字段/运算符下拉：MenuAnchor + appMenuItem（标题栏菜单美化档），
/// 不用原生 DropdownButton。触发器 bg3 描边胶囊、悬停浮起，
/// 当前项勾选 + accent，未选项 text2。
class _AdvDropdown extends StatelessWidget {
  const _AdvDropdown(
      {required this.label,
      required this.items,
      required this.selected,
      required this.onChanged});
  final String label;
  final List<(String, String)> items;
  final String selected;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return MenuAnchor(
      style: appMenuStyle(),
      menuChildren: [
        for (final e in items)
          appMenuItem(
            icon: Icons.tune_outlined,
            label: e.$2,
            checked: e.$1 == selected,
            width: 168,
            onPressed: () => onChanged(e.$1),
          ),
      ],
      builder: (context, controller, child) => _HoverTap(
        onTap: () => controller.isOpen ? controller.close() : controller.open(),
        radius: Radii.control,
        builder: (hover) => AnimatedContainer(
          duration: const Duration(milliseconds: 100),
          height: 32,
          padding: const EdgeInsets.symmetric(horizontal: Insets.sm),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: hover ? Pal.bg3 : Pal.veilHover,
            borderRadius: BorderRadius.circular(Radii.control),
            border: Border.all(
                color: hover ? Pal.lineStrong : Pal.line,
                width: Strokes.hairline),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            // 下拉文字不套值框的墨迹上移：校正量按控件逐个量、
            // 不许一刀切（2026-12-31 业主截图纠正「捡了芝麻丢了
            // 西瓜」）。下拉是纯 Text + body2 的 1.5 行高，比例
            // 行距已把墨迹托到居中，实机原本不贴下；上一批改
            // 1.2em even 再叠 kFieldInkShift=-4，整行偏上。
            // kFieldInkShift 只属于 FieldInput 的 1.2em 行盒。
            Text(label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Tx.body2.copyWith(color: Pal.text)),
            const SizedBox(width: Insets.xs),
            Icon(Icons.expand_more_rounded, size: 14, color: Pal.text3),
          ]),
        ),
      ),
    );
  }
}

class _Group extends StatelessWidget {
  const _Group({required this.label, required this.children});
  final String label;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(2, 4, 2, 6),
            child: Text(label, style: Tx.faint.copyWith(letterSpacing: 1.2)),
          ),
          Wrap(spacing: 5, runSpacing: 5, children: children),
        ],
      ),
    );
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({required this.label, required this.active, required this.onTap});
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return FocusRingBox(
      onActivate: onTap,
      radius: Radii.pill,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
          // 胶囊 + 纯填充，不描边：一屏十来个 chip 各画一圈线，就是「AI 面板」的典型长相。
          // 未选中用 4% 白做「比底纸亮一点」，选中用强调浅填充。
          //
          // 无相之后「选中的底色比未选中的深一点」在灰度里只差一档，不足以单独
          // 承担状态：选中态补一圈 accentLine（3:1 以上的描边）。未选中留透明边
          // 占位，尺寸不跳。
          decoration: BoxDecoration(
            color: active ? Pal.accentSoft : Pal.veil,
            borderRadius: BorderRadius.circular(Radii.pill),
            border: Border.all(
              color: active ? Pal.accentLine : Colors.transparent,
              width: Strokes.hairline,
            ),
          ),
          child: Text(label, style: Tx.faint.copyWith(color: active ? Pal.accent2 : Pal.text2)),
        ),
      ),
    );
  }
}

/* ------------------------------------------------------------
   chips + status
------------------------------------------------------------ */
class FilterChips extends StatelessWidget {
  const FilterChips({super.key, required this.lib});
  final Library lib;

  @override
  Widget build(BuildContext context) {
    final chips = <String, VoidCallback>{};
    if (lib.query.isNotEmpty) chips['搜索：${lib.query}'] = () => lib.setQuery('');
    for (final ext in lib.filterExts) {
      chips['格式：.$ext'] = () => lib.toggleFilterExt(ext);
    }
    for (final q in lib.filterQuick) {
      chips[kQuickFilters[q] ?? q] = () => lib.toggleQuickFilter(q);
    }
    for (var idx = 0; idx < lib.advConds.length; idx++) {
      final c = lib.advConds[idx];
      if (c.valid) chips[c.label] = () => lib.removeAdvCond(idx);
    }
    if (lib.filterFav) chips['只看收藏'] = () => lib.toggleFilter('fav');
    if (lib.filterSize != null) chips['大小：${_sizeLabel(lib.filterSize!)}'] = () => lib.toggleFilter('size', lib.filterSize);
    if (lib.filterTime != null) chips['时间：${_timeLabel(lib.filterTime!)}'] = () => lib.toggleFilter('time', lib.filterTime);
    if (lib.filterTag != null) chips['标签：#${lib.filterTag}'] = () => lib.toggleFilter('tag', lib.filterTag);
    // 文件类型显隐也是“过滤”的一种：点 × = 恢复展示全部类型。
    if (lib.hiddenTypes.isNotEmpty) {
      chips['已隐藏类型：.${lib.hiddenTypes.join(' .')}'] = lib.showAllTypes;
    }

    if (chips.isEmpty) return const SizedBox.shrink();
    return Container(
      // 上下净距一致（2026-12-31 业主定）：上边工具栏底边距 sm(8)
      // + 本行顶 4 = 12；下边贴内容边界退让 boundaryRetreat(12)，
      // 不许只有隐藏类型胶囊时离视图边界比卡片间距（8）还近。
      // 左右与工具栏/网格同 gutter xl，胶囊左缘与卡片左缘对齐。
      padding: const EdgeInsets.fromLTRB(
          Insets.xl, Insets.barGap / 2, Insets.xl, Insets.boundaryRetreat),
      alignment: Alignment.centerLeft,
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final entry in chips.entries)
            Container(
              // 高度是下限：字号放大后胶囊跟着字长高，不把字裁掉。
              constraints: const BoxConstraints(minHeight: 23),
              padding: const EdgeInsets.fromLTRB(9, 3, 5, 3),
              decoration: BoxDecoration(
                color: Pal.bg3,
                borderRadius: BorderRadius.circular(Radii.pill),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // 条件名可能很长（「已隐藏类型：.ass .log .markdown …」十几项），
                  // 长到一整行都放不下时省略并补 tooltip 看全文，不让 Row 溢出。
                  Flexible(
                    child: Tooltip(
                      message: entry.key,
                      child: Text(entry.key,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Tx.faint.copyWith(color: Pal.text2)),
                    ),
                  ),
                  const SizedBox(width: 4),
                  GestureDetector(
                    onTap: entry.value,
                    child: Icon(Icons.close, size: 11, color: Pal.text4),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  String _sizeLabel(String v) => switch (v) {
        'small' => '< 1 MB',
        'mid' => '1–20 MB',
        'big' => '20–100 MB',
        _ => '> 100 MB',
      };
  String _timeLabel(String v) => switch (v) {
        'today' => '今天',
        'week' => '近 7 天',
        'month' => '近 30 天',
        _ => '近一年',
      };
}
