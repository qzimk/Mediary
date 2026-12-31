/// 筛选浮层与已生效条件 chips
///
/// part：与宿主同处一个 library，私有成员照旧可见，拆分不改调用点。
part of '../../main.dart';

/// 筛选面板（2026-12-31 重构）：左边类型已定大类，筛选里不再给
/// 文件类型（功能冗余）；精细化到当前板块内的格式多选，快捷筛选
/// 保留并扩充，高级条件联动索引元数据做准确筛选。
class FilterPanel extends StatelessWidget {
  const FilterPanel({required this.lib});
  final Library lib;

  @override
  Widget build(BuildContext context) {
    final facets = lib.formatFacets;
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
              _Group(label: '格式（当前板块内）', children: [
                if (facets.isEmpty)
                  Text('本板块暂无格式', style: Tx.faint.copyWith(color: Pal.text4)),
                for (final e in facets.entries.take(24))
                  _FilterChip(
                    label: '.${e.key} ${e.value}',
                    active: lib.filterExts.contains(e.key),
                    onTap: () => lib.toggleFilterExt(e.key),
                  ),
                // 已选但不在本板块候选里的格式也要能撤，不许选了关不掉。
                for (final ext in lib.filterExts)
                  if (!facets.containsKey(ext))
                    _FilterChip(
                      label: '.$ext',
                      active: true,
                      onTap: () => lib.toggleFilterExt(ext),
                    ),
              ]),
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
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: GestureDetector(
                      onTap: lib.clearFilters,
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 30),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: Pal.bg3,
                          borderRadius: BorderRadius.circular(Radii.control),
                        ),
                        child: Text('清除筛选', style: Tx.faint.copyWith(color: Pal.text2)),
                      ),
                    ),
                  ),
                ],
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
class _AdvSection extends StatelessWidget {
  const _AdvSection({required this.lib});
  final Library lib;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(2, 4, 2, 6),
            child: Row(
              children: [
                Text('高级条件', style: Tx.faint.copyWith(letterSpacing: 1.2)),
                const Spacer(),
                _FilterChip(
                  label: '全部满足',
                  active: lib.advMode == 'all',
                  onTap: () => lib.setAdvMode('all'),
                ),
                const SizedBox(width: 5),
                _FilterChip(
                  label: '任一满足',
                  active: lib.advMode == 'any',
                  onTap: () => lib.setAdvMode('any'),
                ),
              ],
            ),
          ),
          for (var idx = 0; idx < lib.advConds.length; idx++)
            _AdvRow(lib: lib, index: idx),
          GestureDetector(
            onTap: lib.addAdvCond,
            child: Container(
              constraints: const BoxConstraints(minHeight: 28),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: Pal.veil,
                borderRadius: BorderRadius.circular(Radii.control),
              ),
              child: Text('＋ 添加条件', style: Tx.faint.copyWith(color: Pal.text2)),
            ),
          ),
        ],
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
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          _AdvDropdown(
            value: cond.field,
            items: [for (final f in kAdvFields) (f.id, f.label)],
            onChanged: (v) => lib.updateAdvCond(index, field: v),
          ),
          const SizedBox(width: 5),
          _AdvDropdown(
            value: cond.op,
            items: [for (final op in def.ops) (op, advOpLabel(op))],
            onChanged: (v) => lib.updateAdvCond(index, op: v),
          ),
          const SizedBox(width: 5),
          Expanded(
            child: SizedBox(
              height: 30,
              child: TextFormField(
                key: ValueKey('adv-$index-${cond.field}'),
                initialValue: cond.value,
                style: Tx.faint.copyWith(color: Pal.text),
                onChanged: (v) => lib.updateAdvCond(index, value: v),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: def.numeric ? '数值' : '关键词',
                  hintStyle: Tx.faint.copyWith(color: Pal.text4),
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
                  filled: true,
                  fillColor: Pal.veilHover,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(Radii.control),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),
          ),
          if (def.unit.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 4),
              child: Text(def.unit.trim(),
                  style: Tx.faint.copyWith(color: Pal.text4)),
            ),
          GestureDetector(
            onTap: () => lib.removeAdvCond(index),
            child: Padding(
              padding: const EdgeInsets.only(left: 6),
              child: Icon(Icons.close, size: 14, color: Pal.text4),
            ),
          ),
        ],
      ),
    );
  }
}

class _AdvDropdown extends StatelessWidget {
  const _AdvDropdown(
      {required this.value, required this.items, required this.onChanged});
  final String value;
  final List<(String, String)> items;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 30,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: Pal.veilHover,
        borderRadius: BorderRadius.circular(Radii.control),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: items.any((e) => e.$1 == value) ? value : items.first.$1,
          isDense: true,
          dropdownColor: Pal.bg3,
          borderRadius: BorderRadius.circular(Radii.control),
          style: Tx.faint.copyWith(color: Pal.text2),
          icon: Icon(Icons.expand_more, size: 14, color: Pal.text4),
          items: [
            for (final e in items)
              DropdownMenuItem(value: e.$1, child: Text(e.$2)),
          ],
          onChanged: (v) {
            if (v != null) onChanged(v);
          },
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
      // 下边只担相邻行间隔的一半（边界退让，设计系统 §3）：与下面类型
      // 胶囊行的上边距合起来 = Insets.barGap，不各自带满叠成双倍。
      padding: const EdgeInsets.fromLTRB(22, 0, 22, Insets.barGap / 2),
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
