// MED-IARY CONTRACT
// 职责：时间轴 · 单日：一天之内按小时分段
// 边界：仅维护当前 part 分片，不改成独立 library，不新增跨层或循环依赖。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。小时行不许用 IntrinsicHeight 包含 LayoutBuilder 的 DayThumb 求高（dry layout 抛异常毒化 MouseTracker，2026-12-29 卡死）。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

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
  /// 未展开时每组先露的张数。
  static const _cap = 12;

  /// 展开后每帧上多少张（2026-12-31 业主定）：一小时几千个文件
  /// 同帧全建 Wrap 必卡主线程。60 张约五行，新建小卡+重排一帧
  /// 内可完成；先出加载态占一帧，再逐帧分批上，进度写在芯片上。
  static const _batch = 60;

  /// 已展开到的张数（小时 → 张数）；不在表里 = 未展开。
  final Map<int, int> _revealed = {};

  /// 正在分批上的小时（加载态）。
  final Set<int> _loading = {};

  /// 分批代际：收起/换天/销毁后旧帧回调作废，不许把内容加回来。
  int _gen = 0;

  // 分组缓存：buckets 引用+日期不变就不重排整天。分批展开每帧
  // setState，若每帧重排几千条，排序本身就吃掉帧预算。
  Map<DateTime, List<MediaItem>>? _cacheBuckets;
  DateTime? _cacheDay;
  Map<int, List<MediaItem>> _byHour = const {};
  List<int> _hours = const [];

  @override
  void didUpdateWidget(covariant TimelineDayPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 换了一天，之前展开的小时全部作废——否则第二天一进来就有一小时是撑开的。
    if (oldWidget.day != widget.day) {
      _gen++;
      _revealed.clear();
      _loading.clear();
    }
  }

  @override
  void dispose() {
    _gen++;
    super.dispose();
  }

  void _toggleHour(int hour, int total) {
    if (_revealed.containsKey(hour) || _loading.contains(hour)) {
      // 收起（含加载中取消）：代际作废在途分批帧。
      setState(() {
        _gen++;
        _revealed.remove(hour);
        _loading.remove(hour);
      });
      return;
    }
    // 中间加载态先占一帧：点击当帧只换芯片为「展开中」，内容
    // 仍是 cap 张，下一帧才开始分批——展开动作本身不卡。
    setState(() => _loading.add(hour));
    final gen = _gen;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _revealBatch(hour, total, gen);
    });
  }

  void _revealBatch(int hour, int total, int gen) {
    if (!mounted || gen != _gen || !_loading.contains(hour)) return;
    final next = ((_revealed[hour] ?? _cap) + _batch).clamp(0, total);
    setState(() {
      _revealed[hour] = next;
      if (next >= total) _loading.remove(hour);
    });
    if (next < total) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _revealBatch(hour, total, gen);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final day = widget.day;
    if (!identical(_cacheBuckets, widget.buckets) || _cacheDay != day) {
      final list =
          List<MediaItem>.from(widget.buckets[day] ?? const <MediaItem>[])
            ..sort((a, b) => b.when.compareTo(a.when));
      final byHour = <int, List<MediaItem>>{};
      for (final item in list) {
        byHour.putIfAbsent(item.when.hour, () => <MediaItem>[]).add(item);
      }
      _cacheBuckets = widget.buckets;
      _cacheDay = day;
      _byHour = byHour;
      _hours = byHour.keys.toList()..sort((a, b) => b.compareTo(a));
    }
    final byHour = _byHour;
    final hours = _hours;
    if (hours.isEmpty) {
      return Center(child: Text('这一天没有文件', style: Tx.dim));
    }

    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(
          Insets.xl, Insets.sm, Insets.xl, Insets.x6l),
      // 日期标题由工具条承担（「2026 年 12 月 8 日 · 周二 · 55 个文件」），
      // 这里不再重复一行——同一句话上下各写一遍，用户会以为进了两个视图。
      itemCount: hours.length,
      itemBuilder: (context, index) {
        final hour = hours[index];
        final group = byHour[hour]!;
        final last = index == hours.length - 1;
        final loading = _loading.contains(hour);
        final revealed = _revealed[hour];
        final shownCount = revealed ??
            (group.length > _cap ? _cap : group.length);
        final shown = group.sublist(0, shownCount);
        final hidden = group.length - shown.length;
        final expanded = revealed != null && !loading;
        // 不用 IntrinsicHeight + Row(stretch) 求行高：它会对整行做
        // dry layout，行内 DayThumb 的 MiniThumb 两档（占位图 / 出图）
        // 都是 LayoutBuilder，不支持 dry layout 直接抛，ListView 的
        // sliver 布局中断、geometry 为 null，随后鼠标命中测试撞
        // geometry! 空检查，MouseTracker 毒化全面卡死（2026-12-29
        // 实机，月历点开某一天）。改 Stack：内容定高，小时字与时间
        // 轴线绝对定位贴左，轴线靠 Positioned 的 top/bottom 拉满行高。
        return Stack(
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 76, bottom: 16),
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
                    onTap: group.length > _cap
                        ? () => _toggleHour(hour, group.length)
                        : null,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: Pal.veil,
                        borderRadius: BorderRadius.circular(Radii.card),
                      ),
                      // 加载态芯片：转圈+已上/总数，点它取消展开。
                      child: loading
                          ? Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                SizedBox(
                                  width: 10,
                                  height: 10,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 1.4, color: Pal.text3),
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  '展开中 ${shown.length} / ${group.length} · 点按取消',
                                  style: Tx.faint.copyWith(fontSize: 10),
                                ),
                              ],
                            )
                          : Text(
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
            Positioned(
              left: 0,
              top: 1,
              width: 44,
              child: Text('${two(hour)}:00',
                  style: Tx.faint, textAlign: TextAlign.right),
            ),
            Positioned(
              left: 54,
              top: 0,
              bottom: 0,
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
                      boxShadow: [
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
          ],
        );
      },
    );
  }
}

String weekdayName(int weekday) {
  const names = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
  return names[(weekday - 1).clamp(0, 6)];
}
