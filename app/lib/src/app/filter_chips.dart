/// 筛选浮层与已生效条件 chips
///
/// part：与宿主同处一个 library，私有成员照旧可见，拆分不改调用点。
part of '../../main.dart';

class _FilterPanel extends StatelessWidget {
  const _FilterPanel({required this.lib});
  final Library lib;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 292,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            _Group(label: '文件类型', children: [
              _FilterChip(
                  label: '照片',
                  active: lib.filterCategory == 'photo',
                  onTap: () => lib.toggleFilter('category', 'photo')),
              _FilterChip(
                  label: '视频',
                  active: lib.filterCategory == 'video',
                  onTap: () => lib.toggleFilter('category', 'video')),
              _FilterChip(
                  label: '音频',
                  active: lib.filterCategory == 'audio',
                  onTap: () => lib.toggleFilter('category', 'audio')),
              _FilterChip(
                  label: '文档',
                  active: lib.filterCategory == 'document',
                  onTap: () => lib.toggleFilter('category', 'document')),
              _FilterChip(
                  label: '代码',
                  active: lib.filterCategory == 'code',
                  onTap: () => lib.toggleFilter('category', 'code')),
              _FilterChip(
                  label: '其他',
                  active: lib.filterCategory == 'other',
                  onTap: () => lib.toggleFilter('category', 'other')),
            ]),
            _Group(label: '大小', children: [
              _FilterChip(
                  label: '< 1 MB',
                  active: lib.filterSize == 'small',
                  onTap: () => lib.toggleFilter('size', 'small')),
              _FilterChip(
                  label: '1–20 MB',
                  active: lib.filterSize == 'mid',
                  onTap: () => lib.toggleFilter('size', 'mid')),
              _FilterChip(
                  label: '20–100 MB',
                  active: lib.filterSize == 'big',
                  onTap: () => lib.toggleFilter('size', 'big')),
              _FilterChip(
                  label: '> 100 MB',
                  active: lib.filterSize == 'huge',
                  onTap: () => lib.toggleFilter('size', 'huge')),
            ]),
            _Group(label: '修改时间', children: [
              _FilterChip(
                  label: '今天',
                  active: lib.filterTime == 'today',
                  onTap: () => lib.toggleFilter('time', 'today')),
              _FilterChip(
                  label: '近 7 天',
                  active: lib.filterTime == 'week',
                  onTap: () => lib.toggleFilter('time', 'week')),
              _FilterChip(
                  label: '近 30 天',
                  active: lib.filterTime == 'month',
                  onTap: () => lib.toggleFilter('time', 'month')),
              _FilterChip(
                  label: '近一年',
                  active: lib.filterTime == 'year',
                  onTap: () => lib.toggleFilter('time', 'year')),
            ]),
            _Group(label: '其它', children: [
              _FilterChip(
                  label: '只看收藏',
                  active: lib.filterFav,
                  onTap: () => lib.toggleFilter('fav')),
            ]),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: GestureDetector(
                    onTap: lib.clearFilters,
                    child: Container(
                      // 高度是下限：字号放大后跟着字长高。
                      constraints: const BoxConstraints(minHeight: 30),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: Pal.bg3,
                        borderRadius: BorderRadius.circular(Radii.control),
                      ),
                      child: Text('清除筛选',
                          style: Tx.faint.copyWith(color: Pal.text2)),
                    ),
                  ),
                ),
              ],
            ),
          ],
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
  const _FilterChip(
      {required this.label, required this.active, required this.onTap});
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
          child: Text(label,
              style:
                  Tx.faint.copyWith(color: active ? Pal.accent2 : Pal.text2)),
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
    if (lib.filterCategory != null)
      chips['类型：${_catLabel(lib.filterCategory!)}'] =
          () => lib.toggleFilter('category', lib.filterCategory);
    if (lib.filterFav) chips['只看收藏'] = () => lib.toggleFilter('fav');
    if (lib.filterSize != null)
      chips['大小：${_sizeLabel(lib.filterSize!)}'] =
          () => lib.toggleFilter('size', lib.filterSize);
    if (lib.filterTime != null)
      chips['时间：${_timeLabel(lib.filterTime!)}'] =
          () => lib.toggleFilter('time', lib.filterTime);
    if (lib.filterTag != null)
      chips['标签：#${lib.filterTag}'] =
          () => lib.toggleFilter('tag', lib.filterTag);
    // 文件类型显隐也是“过滤”的一种：点 × = 恢复展示全部类型。
    if (lib.hiddenTypes.isNotEmpty) {
      chips['已隐藏类型：.${lib.hiddenTypes.join(' .')}'] = lib.showAllTypes;
    }

    if (chips.isEmpty) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.fromLTRB(22, 0, 22, 8),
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

  String _catLabel(String v) => switch (v) {
        'photo' => '照片',
        'video' => '视频',
        'audio' => '音频',
        'document' => '文档',
        'code' => '代码',
        _ => '其他',
      };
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
