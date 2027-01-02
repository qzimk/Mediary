// MED-IARY CONTRACT
// 职责：时间轴：月历一屏 + 单日小时轴，中间用年月选择器导航
// 边界：仅维护当前 part 分片，不改成独立 library，不新增跨层或循环依赖。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 时间轴：月历一屏 + 单日小时轴，中间用年月选择器导航
///
/// part：与宿主同处一个 library，私有成员照旧可见，拆分不改调用点。
///
/// 为什么不做「所有月份连排 + 滚到底加载下一批」：
/// 时间轴的取数范围是**由选择器决定的一个月 / 一天**，跟滚动位置无关。
/// 挂在分页上会有两个后果——一是滚动到底会白算一批 items（时间轴根本不看
/// 那批数据），二是「这个月有多少个」在加载前后对不上。所以这里不进
/// ViewDataMode.paged 那条线，也不挂 ScrollMemory。
part of '../gallery.dart';

enum _TimelineMode { month, day }

/// 调试通道：门禁拿不到鼠标，"点开选择器""切到单日"这两个动作没法用
/// 命令行的鼠标注入复现（系统级滚轮/点击注入在本机早验过做不通）。
/// 0 = 无，1 = 打开年月选择器，2 = 切到单日模式。
final ValueNotifier<int> timelineCmd = ValueNotifier<int>(0);

class TimelineView extends StatefulWidget {
  const TimelineView({
    super.key,
    required this.lib,
    required this.thumbs,
    required this.onOpen,
  });

  final Library lib;
  final ThumbEngine thumbs;
  final void Function(MediaItem) onOpen;

  @override
  State<TimelineView> createState() => _TimelineViewState();
}

class _TimelineViewState extends State<TimelineView> {
  _TimelineMode _mode = _TimelineMode.month;

  /// 当前展示的月份（月初）。首次进入落在最近有内容的那个月。
  DateTime? _month;

  /// 单日模式看的日期。
  DateTime? _day;

  bool _pickerOpen = false;
  int _pickerYear = DateTime.now().year;

  @override
  void initState() {
    super.initState();
    timelineCmd.addListener(_onDebugCmd);
  }

  @override
  void dispose() {
    timelineCmd.removeListener(_onDebugCmd);
    super.dispose();
  }

  void _onDebugCmd() {
    final c = timelineCmd.value;
    if (c == 0 || !mounted) return;
    timelineCmd.value = 0;
    if (c == 1) {
      setState(() {
        _pickerOpen = true;
        _pickerYear = (_month ?? DateTime.now()).year;
      });
    } else if (c == 2) {
      final buckets = widget.lib.daysByDate;
      final m = _month ?? DateTime.now();
      setState(() {
        _mode = _TimelineMode.day;
        _pickerOpen = false;
        _day ??= _latestDayOf(m, buckets);
      });
    }
  }

  /// 每月条数。buckets 只在数据版本变化时换引用，跟着它缓存。
  Map<DateTime, List<MediaItem>>? _countSource;
  Map<DateTime, int> _counts = const {};

  Map<DateTime, int> _countsOf(Map<DateTime, List<MediaItem>> buckets) {
    if (identical(_countSource, buckets) && _counts.isNotEmpty) return _counts;
    final m = <DateTime, int>{};
    // 同 library.daysByDate：本地 DateTime 构造很贵（≈80µs/次），
    // 每月只构造一次，别按天建。
    final byKey = <int, DateTime>{};
    for (final e in buckets.entries) {
      final k = e.key.year * 100 + e.key.month;
      final mk = byKey[k] ??= DateTime(e.key.year, e.key.month, 1);
      m[mk] = (m[mk] ?? 0) + e.value.length;
    }
    _countSource = buckets;
    _counts = m;
    return m;
  }

  List<DateTime> _sortedMonths() {
    final keys = _counts.keys.toList()..sort((a, b) => b.compareTo(a));
    return keys;
  }

  List<DateTime> _sortedDays(Map<DateTime, List<MediaItem>> b) {
    final keys = b.keys.toList()..sort((a, b) => b.compareTo(a));
    return keys;
  }

  /// 跳到前 / 后一个有内容的月。首尾到头就不动——但箭头本身不隐藏，
  /// 位置留着（隐藏会让整行文字左右跳）。
  void _stepMonth(int dir) {
    final months = _sortedMonths();
    if (months.isEmpty) return;
    final cur = _month ?? months.first;
    final i = months.indexWhere((m) => m.year == cur.year && m.month == cur.month);
    if (i < 0) {
      setState(() => _month = months.first);
      return;
    }
    final j = i + dir;
    if (j < 0 || j >= months.length) return;
    setState(() {
      _month = months[j];
      _mode = _TimelineMode.month;
    });
  }

  void _stepDay(int dir, Map<DateTime, List<MediaItem>> b) {
    final days = _sortedDays(b);
    if (days.isEmpty) return;
    final cur = _day ?? days.first;
    final i = days.indexWhere((d) => d == cur);
    if (i < 0) {
      setState(() => _day = days.first);
      return;
    }
    final j = i + dir;
    if (j < 0 || j >= days.length) return;
    setState(() => _day = days[j]);
  }

  void _goToday(Map<DateTime, List<MediaItem>> buckets) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    setState(() {
      if (buckets.containsKey(today)) {
        _month = DateTime(today.year, today.month, 1);
        _day = today;
        _mode = _TimelineMode.day;
        return;
      }
      final months = _sortedMonths();
      if (months.isNotEmpty) _month = months.first;
      _mode = _TimelineMode.month;
    });
  }

  void _openPicker() {
    final cur = _month ?? DateTime.now();
    setState(() {
      _pickerOpen = !_pickerOpen;
      if (_pickerOpen) _pickerYear = cur.year;
    });
  }

  void _pickMonth(DateTime m) {
    setState(() {
      _month = m;
      _mode = _TimelineMode.month;
      _pickerOpen = false;
    });
  }

  /// 上一次打过耗时日志的 buckets 引用。聚合结果换一份才记一次，
  /// 滚动 / 悬停引起的重复 build 不写盘（traceLog 是同步追加）。
  Object? _tracedSource;

  @override
  Widget build(BuildContext context) {
    final sw = Stopwatch()..start();
    final buckets = widget.lib.daysByDate;
    final firstBuild = !identical(_tracedSource, buckets);
    if (firstBuild) _tracedSource = buckets;
    if (buckets.isEmpty) {
      if (widget.lib.viewLoading) return const SizedBox.shrink();
      return Center(child: Text('这段时间里还没有文件', style: Tx.dim));
    }
    final counts = _countsOf(buckets);
    if (_month == null || !counts.containsKey(_month)) {
      final months = _sortedMonths();
      if (months.isNotEmpty) _month = months.first;
    }
    final month = _month ?? DateTime.now();
    final monthCount = counts[month] ?? 0;
    if (firstBuild) {
      traceLog('TVIEW build days=${sw.elapsedMilliseconds}ms days=${buckets.length} '
          'months=${counts.length}');
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _bar(month, monthCount, buckets, counts),
        if (_pickerOpen)
          MonthPicker(
            year: _pickerYear,
            selected: month,
            counts: counts,
            onYear: (d) => setState(() => _pickerYear += d),
            onPick: _pickMonth,
          ),
        Expanded(
          child: _mode == _TimelineMode.month
              ? MonthGrid(
                  key: ValueKey('m-${month.year}-${month.month}'),
                  month: month,
                  buckets: buckets,
                  thumbs: widget.thumbs,
                  onPick: (d) => setState(() {
                    _day = d;
                    _mode = _TimelineMode.day;
                    _pickerOpen = false;
                  }),
                )
              : TimelineDayPane(
                  key: ValueKey('d-${(_day ?? month).toIso8601String()}'),
                  day: _day ?? month,
                  buckets: buckets,
                  thumbs: widget.thumbs,
                  onOpen: widget.onOpen,
                ),
        ),
      ],
    );
  }

  Widget _bar(
    DateTime month,
    int monthCount,
    Map<DateTime, List<MediaItem>> buckets,
    Map<DateTime, int> counts,
  ) {
    final dayMode = _mode == _TimelineMode.day;
    final day = _day ?? month;
    final label = dayMode
        ? '${day.year} 年 ${day.month} 月 ${day.day} 日'
        : '${month.year} 年 ${month.month} 月';
    final sub = dayMode
        ? '${weekdayName(day.weekday)} · ${(buckets[day] ?? const []).length} 个文件'
        : '$monthCount 个';

    final months = _sortedMonths();
    final ci = months
        .indexWhere((m) => m.year == month.year && m.month == month.month);
    final canPrev = dayMode
        ? _sortedDays(buckets).any((d) => d.isBefore(day))
        : ci >= 0 && ci < months.length - 1;
    final canNext = dayMode
        ? _sortedDays(buckets).any((d) => d.isAfter(day))
        : ci > 0;

    return Padding(
      padding: const EdgeInsets.fromLTRB(Insets.xl, Insets.xs, Insets.xl, 10),
      child: Row(
        children: [
          _seg('月历', !dayMode, () {
            setState(() {
              _mode = _TimelineMode.month;
              if (_day != null) _month = DateTime(_day!.year, _day!.month, 1);
            });
          }),
          const SizedBox(width: 6),
          _seg('时间轴', dayMode, () {
            setState(() {
              _mode = _TimelineMode.day;
              _pickerOpen = false;
              _day ??= _latestDayOf(month, buckets);
            });
          }),
          const SizedBox(width: 14),
          SizedBox(
            width: 22,
            child: canPrev
                ? _arrow(Icons.chevron_left, dayMode ? '前一天' : '上一个月',
                    () => dayMode ? _stepDay(-1, buckets) : _stepMonth(-1))
                : const SizedBox.shrink(),
          ),
          InkWell(
            onTap: _openPicker,
            borderRadius: BorderRadius.circular(Radii.control),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(label, style: Tx.h2.copyWith(fontSize: 13)),
                  const SizedBox(width: 4),
                  Icon(
                    _pickerOpen ? Icons.expand_less : Icons.expand_more,
                    size: 15,
                    color: Pal.text3,
                  ),
                ],
              ),
            ),
          ),
          SizedBox(
            width: 22,
            child: canNext
                ? _arrow(Icons.chevron_right, dayMode ? '后一天' : '下一个月',
                    () => dayMode ? _stepDay(1, buckets) : _stepMonth(1))
                : const SizedBox.shrink(),
          ),
          const SizedBox(width: 6),
          Text('· $sub', style: Tx.faint.copyWith(fontSize: 11)),
          const Spacer(),
          if (!_isCurrent(month, dayMode, day))
            TextButton(
              onPressed: () => _goToday(buckets),
              style: TextButton.styleFrom(
                minimumSize: Size.zero,
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text('今天', style: Tx.faint.copyWith(fontSize: 11)),
            ),
        ],
      ),
    );
  }

  bool _isCurrent(DateTime month, bool dayMode, DateTime day) {
    final now = DateTime.now();
    if (dayMode) {
      return day.year == now.year && day.month == now.month && day.day == now.day;
    }
    return month.year == now.year && month.month == now.month;
  }

  DateTime _latestDayOf(DateTime month, Map<DateTime, List<MediaItem>> buckets) {
    final inMonth = buckets.keys
        .where((d) => d.year == month.year && d.month == month.month)
        .toList()
      ..sort((a, b) => b.compareTo(a));
    return inMonth.isEmpty ? month : inMonth.first;
  }

  Widget _arrow(IconData icon, String tip, VoidCallback onTap) => Tooltip(
        message: tip,
        waitDuration: const Duration(milliseconds: 400),
        child: InkResponse(
          onTap: onTap,
          radius: 15,
          child: Icon(icon, size: 17, color: Pal.text3),
        ),
      );

  Widget _seg(String label, bool active, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        decoration: BoxDecoration(
          color: active ? Pal.accentSoft : Pal.veil,
          borderRadius: BorderRadius.circular(Radii.pill),
          border: Border.all(color: active ? Pal.accentLine : Colors.transparent),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontFamily: Tx.family,
            fontSize: 12,
            color: active ? Pal.accent2 : Pal.text3,
            fontWeight: active ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    );
  }
}
