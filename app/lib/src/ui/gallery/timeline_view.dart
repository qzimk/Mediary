/// 时间轴：月历 + 单日小时轴
///
/// part：与宿主同处一个 library，私有成员照旧可见，拆分不改调用点。
part of '../gallery.dart';

/// ------------------------------------------------------------
/// timeline: 月历 + 单日时间轴（参照 Notion 的 Calendar / Timeline）
/// 旧版只是「按月分组的方形网格」，和网格视图几乎没有区别；
/// 现在改成真正的日历：整月格子 + 每天数量，点某天进当天的小时轴。
/// ------------------------------------------------------------
class TimelineView extends StatefulWidget {
  const TimelineView({
    super.key,
    required this.lib,
    required this.thumbs,
    required this.items,
    required this.onOpen,
    this.controller,
  });
  final Library lib;
  final ThumbEngine thumbs;
  final List<MediaItem> items;
  final void Function(MediaItem) onOpen;
  final ScrollController? controller;

  @override
  State<TimelineView> createState() => _TimelineViewState();
}

class _TimelineViewState extends State<TimelineView> {
  bool _monthMode = true;
  DateTime? _day;
  final Set<int> _openHours = {};

  // 月历和单日时间轴共用一条滚动条，但两者内容长度差一个数量级，
  // 各记一份偏移，切回来时不会从顶上重新开始。
  double _monthOffset = 0;
  double _dayOffset = 0;

  void _switchMode(bool month) {
    final c = widget.controller;
    if (c != null && c.hasClients) {
      if (_monthMode) {
        _monthOffset = c.offset;
      } else {
        _dayOffset = c.offset;
      }
    }
    setState(() => _monthMode = month);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctrl = widget.controller;
      if (!mounted || ctrl == null || !ctrl.hasClients) return;
      final target = (month ? _monthOffset : _dayOffset)
          .clamp(0.0, ctrl.position.maxScrollExtent);
      if ((ctrl.offset - target).abs() > 2) ctrl.jumpTo(target);
    });
  }

  @override
  Widget build(BuildContext context) {
    final buckets = widget.lib.daysByDate;
    if (buckets.isEmpty) {
      if (widget.lib.viewLoading) return const SizedBox.shrink();
      return Center(child: Text('这段时间里还没有文件', style: Tx.dim));
    }
    final sortedDays = buckets.keys.toList()..sort((a, b) => b.compareTo(a));
    _day ??= sortedDays.first;

    final months = <DateTime>{};
    for (final d in sortedDays) {
      months.add(DateTime(d.year, d.month, 1));
    }
    final monthList = months.toList()..sort((a, b) => b.compareTo(a));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _toolbar(buckets, monthList),
        Expanded(
          child:
              _monthMode ? _monthList(monthList, buckets) : _dayPane(buckets),
        ),
      ],
    );
  }

  Widget _toolbar(
      Map<DateTime, List<MediaItem>> buckets, List<DateTime> months) {
    final total = buckets.values.fold<int>(0, (a, b) => a + b.length);
    final span = months.isEmpty
        ? ''
        : '${months.last.year}/${months.last.month} — ${months.first.year}/${months.first.month} · 共 $total 个';
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 2, 22, 10),
      child: Row(
        children: [
          _seg('月历', _monthMode, () => _switchMode(true)),
          const SizedBox(width: 6),
          _seg('时间轴', !_monthMode, () => _switchMode(false)),
          const SizedBox(width: 12),
          if (!_monthMode && _day != null)
            GestureDetector(
              onTap: () => _switchMode(true),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                child:
                    Text('‹ 回到月历', style: Tx.faint.copyWith(color: Pal.text3)),
              ),
            ),
          const Spacer(),
          Text(span, style: Tx.faint),
        ],
      ),
    );
  }

  Widget _seg(String label, bool active, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        decoration: BoxDecoration(
          color: active ? Pal.accentSoft : const Color(0x0AFFFFFF),
          borderRadius: BorderRadius.circular(Radii.pill),
          border: Border.all(color: active ? Pal.accentLine : Colors.transparent),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontFamily: Tx.family,
            fontSize: 11.5,
            color: active ? Pal.accent2 : Pal.text3,
            fontWeight: active ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    );
  }

  Widget _monthList(
      List<DateTime> months, Map<DateTime, List<MediaItem>> buckets) {
    return ListView.builder(
      controller: widget.controller,
      padding: const EdgeInsets.fromLTRB(22, 0, 22, 40),
      itemCount: months.length,
      itemBuilder: (context, index) {
        final month = months[index];
        return _MonthBlock(
          month: month,
          buckets: buckets,
          thumbs: widget.thumbs,
          onPick: (day) => setState(() {
            _day = day;
            _dayOffset = 0;
            _monthMode = false;
            _openHours.clear();
          }),
        );
      },
    );
  }

  Widget _dayPane(Map<DateTime, List<MediaItem>> buckets) {
    final day = _day ?? DateTime.now();
    final list = List<MediaItem>.from(buckets[day] ?? const <MediaItem>[])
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
      controller: widget.controller,
      padding: const EdgeInsets.fromLTRB(22, 0, 22, 40),
      itemCount: hours.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text('${day.year} 年 ${day.month} 月 ${day.day} 日', style: Tx.h2),
                const SizedBox(width: 10),
                Text('${_weekdayName(day.weekday)} · ${list.length} 个文件',
                    style: Tx.faint.copyWith(fontSize: 11)),
              ],
            ),
          );
        }
        final hour = hours[index - 1];
        final group = byHour[hour]!;
        final last = index == hours.length;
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
                        _DayThumb(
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

String _weekdayName(int weekday) {
  const names = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
  return names[(weekday - 1).clamp(0, 6)];
}
