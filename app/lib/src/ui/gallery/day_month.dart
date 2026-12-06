/// 月格与日缩略
///
/// part：与宿主同处一个 library，私有成员照旧可见，拆分不改调用点。
part of '../gallery.dart';


class _DayThumb extends StatelessWidget {
  const _DayThumb(
      {required this.item, required this.thumbs, required this.onOpen});
  final MediaItem item;
  final ThumbEngine thumbs;
  final void Function(MediaItem) onOpen;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message:
          '${item.name}\n${two(item.when.hour)}:${two(item.when.minute)}',
      waitDuration: const Duration(milliseconds: 380),
      child: GestureDetector(
        onTap: () => onOpen(item),
        child: Container(
          // 46 → 64：46px 的缩略图在 165Hz 的 2K 屏上只够看出「有个色块」，
          // 认不出是哪张图。日历是拿来「扫一眼定位素材」的，尺寸优先。
          width: 64,
          height: 64,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(Radii.control),
            color: const Color(0x08FFFFFF),
          ),
          clipBehavior: Clip.antiAlias,
          child: MiniThumb(item: item, thumbs: thumbs),
        ),
      ),
    );
  }
}

/// 一个月的日历格：7 列，格子里是日期 + 当天前 3 张缩略图。
class _MonthBlock extends StatelessWidget {
  const _MonthBlock(
      {required this.month,
      required this.buckets,
      required this.thumbs,
      required this.onPick});
  final DateTime month;
  final Map<DateTime, List<MediaItem>> buckets;
  final ThumbEngine thumbs;
  final void Function(DateTime day) onPick;

  @override
  Widget build(BuildContext context) {
    final first = DateTime(month.year, month.month, 1);
    final daysInMonth = DateTime(month.year, month.month + 1, 0).day;
    final leading = (first.weekday + 6) % 7; // 周一为第一列
    final rows = ((leading + daysInMonth) / 7).ceil();
    final monthCount = buckets.entries
        .where((e) => e.key.year == month.year && e.key.month == month.month)
        .fold<int>(0, (a, e) => a + e.value.length);
    final now = DateTime.now();

    return Padding(
      padding: const EdgeInsets.only(bottom: 26),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('${month.year} 年 ${month.month} 月',
                  style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: Pal.text)),
              const SizedBox(width: 10),
              Text('$monthCount 个', style: Tx.faint),
              const SizedBox(width: 12),
              Expanded(child: Container(height: 1, color: Pal.line)),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              for (final label in const ['一', '二', '三', '四', '五', '六', '日'])
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 4, left: 2),
                    child: Text(label, style: Tx.label),
                  ),
                ),
            ],
          ),
          LayoutBuilder(builder: (context, c) {
            const gap = 6.0;
            final cell = (c.maxWidth - gap * 6) / 7;
            return Column(
              children: [
                for (var row = 0; row < rows; row++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: gap),
                    child: Row(
                      children: [
                        for (var col = 0; col < 7; col++)
                          Builder(builder: (context) {
                            final index = row * 7 + col - leading;
                            final inMonth = index >= 0 && index < daysInMonth;
                            final date = inMonth
                                ? DateTime(month.year, month.month, index + 1)
                                : null;
                            final items = date == null ? null : buckets[date];
                            return Padding(
                              padding:
                                  EdgeInsets.only(right: col == 6 ? 0 : gap),
                              child: SizedBox(
                                width: cell,
                                // 84 → 108：格子里要放下 32px 的缩略图行，
                                // 84 高会把日期行和缩略图挤在一起。
                                height: 108,
                                child: inMonth
                                    ? _cell(date!, items, now)
                                    : const SizedBox.shrink(),
                              ),
                            );
                          }),
                      ],
                    ),
                  ),
              ],
            );
          }),
        ],
      ),
    );
  }

  Widget _cell(DateTime date, List<MediaItem>? items, DateTime now) {
    final n = items?.length ?? 0;
    final isToday =
        date.year == now.year && date.month == now.month && date.day == now.day;
    final preview =
        items == null ? const <MediaItem>[] : items.take(3).toList();
    return GestureDetector(
      onTap: n == 0 ? null : () => onPick(date),
      child: MouseRegion(
        cursor: n == 0 ? SystemMouseCursors.basic : SystemMouseCursors.click,
        child: Container(
          padding: const EdgeInsets.fromLTRB(6, 4, 6, 5),
          decoration: BoxDecoration(
            color: isToday
                ? Pal.accentSoft
                : (n > 0 ? Pal.bg1 : const Color(0x06FFFFFF)),
            borderRadius: BorderRadius.circular(Radii.control),
            border: Border.all(color: isToday ? Pal.accentLine : Colors.transparent),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    '${date.day}',
                    style: TextStyle(
                      fontFamily: Tx.family,
                      fontSize: 11.5,
                      fontWeight: isToday ? FontWeight.w700 : FontWeight.w500,
                      color: isToday
                          ? Pal.accent2
                          : (n > 0 ? Pal.text2 : Pal.text4),
                    ),
                  ),
                  const Spacer(),
                  if (n > 0) Text('$n', style: Tx.faint),
                ],
              ),
              const Spacer(),
              if (preview.isNotEmpty)
                Row(
                  children: [
                    for (final item in preview)
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: SizedBox(
                          // 18 → 32：一眼能认出是哪几张图。
                          width: 32,
                          height: 32,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(Radii.chip),
                            child: MiniThumb(item: item, thumbs: thumbs),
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

