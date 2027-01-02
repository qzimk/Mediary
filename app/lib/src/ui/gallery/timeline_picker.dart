// MED-IARY CONTRACT
// 职责：时间轴 · 年月选择器
// 边界：仅维护当前 part 分片，不改成独立 library，不新增跨层或循环依赖。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 时间轴 · 年月选择器
///
/// part：与宿主同处一个 library，私有成员照旧可见，拆分不改调用点。
///
/// 时间轴只有 6–8 个月有内容，但跨度可能横跨七八年。靠滚动找月份既慢又
/// 会把「分页加载」拖进来，所以月份改成显式选择：一年 12 格，格子里直接写
/// 这个月有多少个，没内容的月份不可点（不是灰按钮，是不给落点）。
part of '../gallery.dart';

class MonthPicker extends StatelessWidget {
  const MonthPicker({
    super.key,
    required this.year,
    required this.selected,
    required this.counts,
    required this.onYear,
    required this.onPick,
  });

  /// 面板正在看的年份。
  final int year;

  /// 当前选中的月份（月初）。
  final DateTime selected;

  /// key = 月初，value = 该月条数。
  final Map<DateTime, int> counts;

  final void Function(int delta) onYear;
  final void Function(DateTime month) onPick;

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    return Container(
      margin: const EdgeInsets.fromLTRB(Insets.xl, 0, Insets.xl, Insets.md),
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
      decoration: BoxDecoration(
        color: Pal.bg2,
        borderRadius: BorderRadius.circular(Radii.card),
        border: Border.all(color: Pal.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _step(Icons.chevron_left, '上一年', () => onYear(-1)),
              const SizedBox(width: 2),
              Text('$year', style: Tx.h2.copyWith(fontFamily: Tx.family)),
              const SizedBox(width: 2),
              _step(Icons.chevron_right, '下一年', () => onYear(1)),
              const Spacer(),
              if (year != now.year)
                TextButton(
                  onPressed: () => onYear(now.year - year),
                  style: TextButton.styleFrom(
                    minimumSize: Size.zero,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 4),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text('今年', style: Tx.faint.copyWith(fontSize: 11)),
                ),
            ],
          ),
          const SizedBox(height: 6),
          LayoutBuilder(builder: (context, c) {
            // 6 列 × 2 行：4 列时每格 ~340px，一个「12 月 / 2379」的字居中
            // 摆在一片空黑里，看着像按钮坏了。6 列每格 ~220px，两行就铺完。
            const gap = 6.0;
            final w = (c.maxWidth - gap * 5) / 6;
            return Wrap(
              spacing: gap,
              runSpacing: gap,
              children: [
                for (var m = 1; m <= 12; m++)
                  _cell(DateTime(year, m, 1), w, m),
              ],
            );
          }),
        ],
      ),
    );
  }

  Widget _cell(DateTime month, double w, int m) {
    final n = counts[month] ?? 0;
    final on = n > 0;
    final active = month.year == selected.year && month.month == selected.month;
    return GestureDetector(
      onTap: on ? () => onPick(month) : null,
      child: MouseRegion(
        cursor: on ? SystemMouseCursors.click : SystemMouseCursors.basic,
        child: Container(
          width: w,
          padding: const EdgeInsets.symmetric(vertical: 7),
          decoration: BoxDecoration(
            color: active ? Pal.accentSoft : Pal.veilSoft,
            borderRadius: BorderRadius.circular(Radii.control),
            border: Border.all(
                color: active ? Pal.accentLine : Colors.transparent),
          ),
          child: Column(
            children: [
              Text(
                '$m 月',
                style: TextStyle(
                  fontFamily: Tx.family,
                  fontSize: 12,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                  color: active
                      ? Pal.accent2
                      : (on ? Pal.text2 : Pal.text4),
                ),
              ),
              const SizedBox(height: 2),
              Text(
                on ? '$n' : '—',
                style: Tx.faint.copyWith(
                    fontSize: 10, height: 1.0,
                    color: on ? null : Pal.text4),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _step(IconData icon, String tip, VoidCallback onTap) => Tooltip(
        message: tip,
        waitDuration: const Duration(milliseconds: 400),
        child: InkResponse(
          onTap: onTap,
          radius: 16,
          child: Padding(
            padding: const EdgeInsets.all(3),
            child: Icon(icon, size: 16, color: Pal.text3),
          ),
        ),
      );
}
