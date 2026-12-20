/// 时间轴 · 单日：一天之内按小时分段
///
/// part：与宿主同处一个 library，私有成员照旧可见，拆分不改调用点。
///
/// 取数是「这一天的全部」，范围固定，与滚动无关——因此这里不挂分页，
/// 也不触发 loadMoreItems。
part of '../gallery.dart';

class TimelineDayPane extends StatefulWidget {
  const TimelineDayPane({
    super.key,
    required this.day,
    required this.buckets,
    required this.thumbs,
    required this.onOpen,
  });

  final DateTime day;
  final Map<DateTime, List<MediaItem>> buckets;
  final ThumbEngine thumbs;
  final void Function(MediaItem) onOpen;

  @override
  State<TimelineDayPane> createState() => _TimelineDayPaneState();
}

class _TimelineDayPaneState extends State<TimelineDayPane> {
  final Set<int> _openHours = {};

  @override
  void didUpdateWidget(covariant TimelineDayPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 换了一天，之前展开的小时全部作废——否则第二天一进来就有一小时是撑开的。
    if (oldWidget.day != widget.day) _openHours.clear();
  }

  @override
  Widget build(BuildContext context) {
    final day = widget.day;
    final list = List<MediaItem>.from(
        widget.buckets[day] ?? const <MediaItem>[])
      ..sort((a, b) => b.when.compareTo(a.when));
    if (list.isEmpty) {
      return Center(child: Text('这一天没有文件', style: Tx.dim));
    }
    final byHour = <int, List<MediaItem>>{};
    for (final item in list) {
      byHour.putIfAbsent(item.when.hour, () => <MediaItem>[]).add(item);
    }
    final hours = byHour.keys.toList()..sort((a, b) => b.compareTo(a));

    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(
          Insets.xl, Insets.sm, Insets.xl + ScrollGutter.visual, Insets.x6l),
      // 日期标题由工具条承担（「2026 年 12 月 8 日 · 周二 · 55 个文件」），
      // 这里不再重复一行——同一句话上下各写一遍，用户会以为进了两个视图。
      itemCount: hours.length,
      itemBuilder: (context, index) {
        final hour = hours[index];
        final group = byHour[hour]!;
        final last = index == hours.length - 1;
        const cap = 12;
        final expanded = _openHours.contains(hour);
        final shown =
            (!expanded && group.length > cap) ? group.sublist(0, cap) : group;
        final hidden = group.length - shown.length;
        return IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: 46,
                child: Padding(
                  padding: const EdgeInsets.only(top: 1, right: 2),
                  child: Text('${two(hour)}:00',
                      style: Tx.faint, textAlign: TextAlign.right),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 10,
                child: Column(
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      margin: const EdgeInsets.only(top: 4),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Pal.accent,
                        boxShadow: const [
                          BoxShadow(
                              color: Pal.accentSoft,
                              blurRadius: 6,
                              spreadRadius: 1)
                        ],
                      ),
                    ),
                    if (!last)
                      Expanded(child: Container(width: 1, color: Pal.line)),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      for (final item in shown)
                        DayThumb(
                            item: item,
                            thumbs: widget.thumbs,
                            onOpen: widget.onOpen),
                      GestureDetector(
                        onTap: () => setState(() {
                          if (!_openHours.remove(hour)) _openHours.add(hour);
                        }),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: const Color(0x0AFFFFFF),
                            borderRadius: BorderRadius.circular(Radii.card),
                          ),
                          child: Text(
                            hidden > 0
                                ? '还有 $hidden 个 · 展开'
                                : (expanded
                                    ? '收起 · ${group.length} 个'
                                    : '${group.length} 个'),
                            style: Tx.faint.copyWith(fontSize: 10),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

String weekdayName(int weekday) {
  const names = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
  return names[(weekday - 1).clamp(0, 6)];
}