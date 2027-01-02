// MED-IARY CONTRACT
// 职责：维护 play_bar.dart 已声明的公开接口及其现有单一职责。
// 边界：构建层只装配与呈现；重活进调度器/isolate，监听与控制器随生命周期释放。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

import 'package:flutter/material.dart';

import '../design/tokens.dart';
import '../library.dart';
import '../models.dart';
import '../playback_engine.dart';
import '../play_queue.dart';
import '../theme.dart';
import '../thumbs.dart';
import '../ui/common.dart';
import '../ui/content_thumb.dart';

/// 左栏底部常驻播放模块：独立模块，替掉原「添加存储源」按钮的位置。
///
/// 播放归常驻引擎（PlaybackEngine）后台进行，不进预览也能播、切歌、
/// 看进度；预览与这里绑同一引擎，进度天然同步。视频/动图需要画面，
/// 点到时才开预览。
class PlayBar extends StatefulWidget {
  const PlayBar({super.key, required this.lib, required this.onOpen});

  final Library lib;
  final void Function(MediaItem item) onOpen;

  static String _titleOf(MediaItem item) {
    final tag = item.audio?.title?.trim();
    if (tag != null && tag.isNotEmpty) return tag;
    return baseOf(item.name);
  }

  static String _kindOf(MediaItem item) =>
      item.kind == MediaKind.audio ? '音频' : '视频';

  @override
  State<PlayBar> createState() => _PlayBarState();
}

class _PlayBarState extends State<PlayBar> {
  final _anim = Listenable.merge([PlayQueue.i, PlaybackEngine.i]);

  @override
  void initState() {
    super.initState();
    // 重启恢复当前队列清单（不自动出声）；索引后到时 items 可能还空，
    // 下一帧再试一次由 restore 内部 _restored 守卫防重复——空表时不标记。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.lib.items.isNotEmpty) {
        PlayQueue.i.restore(widget.lib.items);
      }
    });
  }
  bool _collapsed = false;
  Library get lib => widget.lib;
  void Function(MediaItem) get onOpen => widget.onOpen;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _anim,
      builder: (context, _) {
        final q = PlayQueue.i;
        final engine = PlaybackEngine.i;
        // 单一真相源：当前播放只认引擎，队列只管清单与当前位。
        final cur = engine.current;
        if (cur == null) {
          return Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
                color: Pal.veil,
                borderRadius: BorderRadius.circular(Radii.control)),
            child: Row(children: [
              Icon(Icons.queue_music, size: 14, color: Pal.text3),
              const SizedBox(width: 7),
              Expanded(
                  child: Text('播放队列',
                      style: TextStyle(fontSize: 12, color: Pal.text3))),
              _queueMenu(context, q),
            ]),
          );
        }
        if (_collapsed) {
          return Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
                color: Pal.veil,
                borderRadius: BorderRadius.circular(Radii.control)),
            child: Row(children: [
              _Thumb(item: cur, thumbs: lib.thumbs),
              const SizedBox(width: 8),
              Expanded(
                  child: Text(PlayBar._titleOf(cur),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: Pal.text))),
              _BarIcon(
                  icon: Icons.keyboard_arrow_up_rounded,
                  tooltip: '展开',
                  onTap: () => setState(() => _collapsed = false)),
            ]),
          );
        }
        return Container(
          padding: const EdgeInsets.fromLTRB(10, 12, 10, 12),
          decoration: BoxDecoration(
              color: Pal.veil,
              borderRadius: BorderRadius.circular(Radii.control)),
          child: Column(mainAxisSize: MainAxisSize.min, spacing: 6, children: [
            Row(
              children: [
                _Thumb(item: cur, thumbs: lib.thumbs),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        PlayBar._titleOf(cur),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          height: 18 / 12,
                          fontWeight: FontWeight.w500,
                          color: Pal.text,
                        ),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        '${PlayBar._kindOf(cur)} · ${cur.name}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 10, height: 15 / 10, color: Pal.text4),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (engine.error != null)
              Container(
                padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
                decoration: BoxDecoration(
                    color: Pal.veilStrong,
                    borderRadius: BorderRadius.circular(Radii.control)),
                child: Row(children: [
                  Icon(Icons.error_outline, size: 13, color: Pal.text2),
                  const SizedBox(width: 6),
                  Expanded(
                      child: Text(engine.error!,
                          style: TextStyle(fontSize: 11, color: Pal.text2))),
                  TextButton(
                      onPressed: () {
                        PlayQueue.i.removeById(cur.id);
                        PlayQueueStore.i.removeItemEverywhere(cur.id);
                        engine.stop();
                      },
                      child: const Text('清出队列')),
                ]),
              ),
            if (engine.current?.id == cur.id && engine.dur > 0)
              SliderTheme(
                data: SliderTheme.of(context).copyWith(
                    trackHeight: 2,
                    activeTrackColor: Pal.accent2,
                    inactiveTrackColor: Pal.veilStrong,
                    thumbColor: Pal.text2,
                    overlayShape: SliderComponentShape.noOverlay,
                    thumbShape:
                        const RoundSliderThumbShape(enabledThumbRadius: 4)),
                child: Slider(
                    value: engine.pos.clamp(0.0, engine.dur),
                    max: engine.dur,
                    onChanged: engine.seek),
              ),
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              _BarIcon(
                  icon: Icons.skip_previous_rounded,
                  tooltip: '上一首',
                  onTap: () => engine.step(-1)),
              const SizedBox(width: 2),
              _BarIcon(
                icon: engine.playing && engine.current?.id == cur.id
                    ? Icons.pause_rounded
                    : Icons.play_arrow_rounded,
                tooltip: engine.playing ? '暂停' : '播放',
                primary: true,
                onTap: () {
                  if (engine.current?.id == cur.id) {
                    engine.toggle();
                  } else {
                    engine.playItem(cur);
                  }
                },
              ),
              const SizedBox(width: 2),
              _BarIcon(
                  icon: Icons.skip_next_rounded,
                  tooltip: '下一首',
                  onTap: () => engine.step(1)),
              const SizedBox(width: 2),
              _BarIcon(
                  icon: Icons.shuffle_rounded,
                  tooltip: q.shuffle ? '随机播放已开启' : '随机播放',
                  active: q.shuffle,
                  onTap: () => q.setShuffle(!q.shuffle)),
              const SizedBox(width: 2),
              _BarIcon(
                  icon: Icons.open_in_full_rounded,
                  tooltip: '打开影幕',
                  onTap: () => onOpen(cur)),
              const SizedBox(width: 2),
              _queueMenu(context, q),
              const SizedBox(width: 2),
              _trackMenu(context, q),
              const SizedBox(width: 2),
              _BarIcon(
                  icon: Icons.keyboard_arrow_down_rounded,
                  tooltip: '收起',
                  onTap: () => setState(() => _collapsed = true)),
            ]),
          ]),
        );
      },
    );
  }

  /// 清空当前播放队列并停播。旧语义只清清单、引擎继续播当前曲，
  /// 播放条还挂着「队列已空但在播」的怪状态；清空就是全停。
  /// 不弹确认：与原底部「清空队列」同口径，队列可从命名队列/重新点选恢复。
  void _clearQueue(PlayQueue q) {
    if (q.length == 0 && PlaybackEngine.i.current == null) return;
    PlaybackEngine.i.stop();
    q.clear();
    lib.toast('播放队列已清空');
  }

  /// 移除单个条目。移除的正是正在播放项：队列还有就接播同位置的
  /// 下一项（没有下一项接最后一项），队列空了就停播——不留
  /// 「队列里没它、声音还在」的怪状态。移除其它项不打断播放。
  void _removeQueueItem(PlayQueue q, int i) {
    if (i < 0 || i >= q.length) return;
    final item = q.items[i];
    final wasCurrent = PlaybackEngine.i.current?.id == item.id;
    q.removeAt(i);
    if (!wasCurrent) return;
    if (q.length == 0) {
      PlaybackEngine.i.stop();
    } else {
      final next = q.items[i.clamp(0, q.length - 1)];
      q.jumpTo(i.clamp(0, q.length - 1));
      PlaybackEngine.i.playItem(next);
    }
  }

  /// 队列菜单头：标题 + 项数 + 快捷清除。清除原来埋在菜单底部
  /// （曲目菜单要滚过 30 行才够得着），快捷按钮必须在打开即见处。
  /// [width] 是菜单内容区全宽（行宽 + 行内边距）：头部比行窄时
  /// Expanded 撑不满，清空钮贴不到右缘（2026-12-31 业主报）。
  /// 菜单内边距 8 + 这里左右各 4，按钮右缘净退让 12。
  /// [showClear] 只给曲目菜单：队列管理菜单再放一份清空容易点错，
  /// 清空只留一个入口（2026-12-31 业主定）。
  Widget _queueHeader(PlayQueue q, String title, double width,
      {bool showClear = true}) {
    final empty = q.length == 0;
    return SizedBox(
      width: width,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 6, 4, 6),
        child: Row(children: [
          Expanded(
            child: Text('$title · ${q.length} 项',
                style: Tx.faint.copyWith(letterSpacing: 1.2)),
          ),
          if (showClear)
            Tooltip(
              message: empty ? '队列已空' : '清空队列并停播',
              child: InkWell(
                onTap: empty ? null : () => _clearQueue(q),
                borderRadius: BorderRadius.circular(Radii.control),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                  decoration: BoxDecoration(
                    color: empty ? Pal.veil : Pal.dangerSurface,
                    borderRadius: BorderRadius.circular(Radii.control),
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.delete_outline,
                        size: 13, color: empty ? Pal.text4 : Pal.danger),
                    const SizedBox(width: 4),
                    Text('清空',
                        style: TextStyle(
                            fontSize: 11,
                            color: empty ? Pal.text4 : Pal.danger)),
                  ]),
                ),
              ),
            ),
        ]),
      ),
    );
  }

  Widget _queueMenu(BuildContext context, PlayQueue q) {
    PlayQueueStore.i.load();
    final queues = PlayQueueStore.i.queues;
    return MenuAnchor(
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(Pal.bg3),
        elevation: const WidgetStatePropertyAll(24),
        shape: WidgetStatePropertyAll(RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(Radii.sheet)))),
        padding: const WidgetStatePropertyAll(EdgeInsets.all(8)),
      ),
      menuChildren: [
        _queueHeader(q, '播放队列', 216, showClear: false),
        appMenuDivider(),
        if (queues.isEmpty)
          Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
              child: Text('还没有保存的队列', style: Tx.faint)),
        for (final queue in queues)
          appMenuItem(
            icon: Icons.queue_music,
            label: queue.name,
            hint: '${queue.itemIds.length} 项',
            width: 216,
            onPressed: () => _loadNamedQueue(lib, queue),
          ),
        appMenuDivider(),
        appMenuItem(
            icon: Icons.playlist_add,
            label: '新建队列',
            hint: '用当前队列',
            width: 216,
            onPressed: () => _createQueueDialog(context, q)),
        appMenuItem(
            icon: Icons.tune,
            label: '管理队列',
            width: 216,
            onPressed: () => _manageQueuesDialog(context)),
      ],
      builder: (context, controller, child) => HoverBuilder(
        builder: (context, hover) => Tooltip(
          message: '队列',
          child: GestureDetector(
            onTap: () =>
                controller.isOpen ? controller.close() : controller.open(),
            child: Container(
              height: 28,
              padding: const EdgeInsets.symmetric(horizontal: 5),
              decoration: BoxDecoration(
                  color: hover ? Pal.veilStrong : Pal.veil,
                  borderRadius: BorderRadius.circular(Radii.control)),
              child: Icon(Icons.queue_music, size: 14, color: Pal.text2),
            ),
          ),
        ),
      ),
    );
  }

  Widget _trackMenu(BuildContext context, PlayQueue q) {
    // 队列可能有几百条：菜单只铺前 30 条，剩下的用一句「还有 N 项」交代，
    // 不把浮层拉成一列几百行。
    const cap = 30;
    final shown = q.length < cap ? q.length : cap;
    return MenuAnchor(
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(Pal.bg3),
        elevation: const WidgetStatePropertyAll(24),
        shape: WidgetStatePropertyAll(RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(Radii.sheet)))),
        padding: const WidgetStatePropertyAll(EdgeInsets.all(8)),
      ),
      menuChildren: [
        // 行是 SizedBox(w) + MenuItemButton 左右内边距各 8，
        // 头部须同宽 w+16，清空钮才真正靠右。
        _queueHeader(q, '播放队列',
            (MediaQuery.sizeOf(context).width - 64).clamp(200.0, 320.0) + 16),
        appMenuDivider(),
        for (var i = 0; i < shown; i++)
          MenuItemButton(
            style: menuItemStyle().copyWith(
              padding: const WidgetStatePropertyAll(
                  EdgeInsets.symmetric(horizontal: 8, vertical: 5)),
              minimumSize: const WidgetStatePropertyAll(Size(0, 38)),
            ),
            onPressed: () {
              q.jumpTo(i);
              PlaybackEngine.i.playItem(q.items[i]);
            },
            child: SizedBox(
              width:
                  (MediaQuery.sizeOf(context).width - 64).clamp(200.0, 320.0),
              child: Row(
                children: [
                  Container(
                    width: 26,
                    height: 26,
                    decoration: BoxDecoration(
                      color: q.index == i ? Pal.accentSoft : Pal.bg2,
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: Icon(
                      q.index == i
                          ? Icons.graphic_eq
                          : Icons.play_arrow_rounded,
                      size: 15,
                      color: q.index == i ? Pal.accent : Pal.text3,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      PlayBar._titleOf(q.items[i]),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Tx.body2
                          .copyWith(color: q.index == i ? Pal.text : Pal.text2),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(q.items[i].missing ? '已丢失' : PlayBar._kindOf(q.items[i]),
                      style: Tx.faint),
                  const SizedBox(width: 8),
                  // 不用 IconButton：默认 48px 触控层在选单行里浮动层过大、
                  // 贴着左边文字。紧凑 24px 热区，与文字拉开 8px。
                  Tooltip(
                    message: '打开影幕',
                    child: GestureDetector(
                      onTap: () => onOpen(q.items[i]),
                      child: MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: SizedBox(
                          width: 24,
                          height: 24,
                          child: Icon(Icons.open_in_full_rounded,
                              size: 13, color: Pal.text3),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 2),
                  // 单项移除：24px 热区与打开影幕钮同规格。点它只移除
                  // 这一项（正在播放则接播下一项），不触发整行播放。
                  Tooltip(
                    message: '移除此项',
                    child: GestureDetector(
                      onTap: () => _removeQueueItem(q, i),
                      child: MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: SizedBox(
                          width: 24,
                          height: 24,
                          child: Icon(Icons.close_rounded,
                              size: 14, color: Pal.text3),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        if (q.length > shown)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
            child: Text('还有 ${q.length - shown} 项', style: Tx.faint),
          ),
      ],
      builder: (context, controller, child) => HoverBuilder(
        builder: (context, hover) => Tooltip(
          message: '曲目',
          child: GestureDetector(
            onTap: () =>
                controller.isOpen ? controller.close() : controller.open(),
            child: Container(
              height: 28,
              padding: const EdgeInsets.symmetric(horizontal: 5),
              decoration: BoxDecoration(
                color: hover ? Pal.veilStrong : Pal.veil,
                borderRadius: BorderRadius.circular(Radii.control),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.music_note, size: 14, color: Pal.text2),
                  const SizedBox(width: 2),
                  Text('${q.length}',
                      style: TextStyle(
                          fontSize: 11, height: 15 / 11, color: Pal.text2)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 装载命名队列：索引没有就顺路径找原文件；丢失的明确报数，不静默吞。
Future<void> _loadNamedQueue(Library lib, NamedQueue queue) async {
  final r = await resolveNamedQueue(queue, lib.items);
  if (r.missing.isNotEmpty) {
    lib.toast(
        '队列「${queue.name}」有 ${r.missing.length} 个文件已丢失：${r.missing.map((e) => e.name).take(3).join('、')}');
  }
  if (r.items.isEmpty) return;
  PlayQueue.i.seed(r.items, r.items.first);
  PlaybackEngine.i.playItem(r.items.first);
}

/// 新建队列：以当前队列为种子，先问推荐组要不要一起加入。
Future<void> _createQueueDialog(BuildContext context, PlayQueue q) async {
  final bar = context.findAncestorWidgetOfExactType<PlayBar>();
  if (bar == null) return;
  final lib = bar.lib;
  final seed = q.items;
  final recs = recommendForQueue(
      seed: seed,
      library: lib.items,
      viewCounts: lib.viewCounts,
      favorites: lib.favorites);
  final nameCtrl =
      TextEditingController(text: '队列 ${PlayQueueStore.i.queues.length + 1}');
  final chosen = <int>{};
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
              backgroundColor: Pal.bg2,
              title: Text('新建播放队列',
                  style: TextStyle(fontSize: 15, color: Pal.text)),
              content: SizedBox(
                  width: (MediaQuery.sizeOf(context).width - 96)
                      .clamp(280.0, 440.0),
                  child: SingleChildScrollView(
                      child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                        TextField(
                            controller: nameCtrl,
                            style: TextStyle(fontSize: 13, color: Pal.text),
                            decoration:
                                const InputDecoration(labelText: '队列名')),
                        const SizedBox(height: 10),
                        Text('种子 ${seed.length} 项（只有音频、视频、动图能进队列）',
                            style: Tx.faint.copyWith(fontSize: 11)),
                        if (recs.isNotEmpty) ...[
                          const SizedBox(height: 12),
                          Text('这些相关的文件要不要一起加入？', style: Tx.body2),
                          for (var i = 0; i < recs.length; i++)
                            CheckboxListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              value: chosen.contains(i),
                              onChanged: (v) => setState(() =>
                                  v == true ? chosen.add(i) : chosen.remove(i)),
                              title: Text(
                                  '${recs[i].title} · ${recs[i].items.length} 项',
                                  style: Tx.body2),
                              subtitle: Text(recs[i].reason,
                                  style: Tx.faint.copyWith(fontSize: 10)),
                            ),
                        ],
                      ]))),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: const Text('取消')),
                TextButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: const Text('创建')),
              ],
            )),
  );
  if (ok != true) return;
  final extra = [for (final i in chosen) ...recs[i].items];
  final result = PlayQueueStore.i.create(nameCtrl.text, [...seed, ...extra]);
  lib.toast(
      '已创建队列「${result.queue.name}」，${result.accepted} 项${result.rejected > 0 ? '，拦下 ${result.rejected} 项不可播文件' : ''}');
}

/// 管理队列：切换装载、看推荐一键加入、删除。
Future<void> _manageQueuesDialog(BuildContext context) async {
  final bar = context.findAncestorWidgetOfExactType<PlayBar>();
  if (bar == null) return;
  final lib = bar.lib;
  PlayQueueStore.i.load();
  await showDialog<void>(
    context: context,
    builder: (context) => AnimatedBuilder(
        animation: PlayQueueStore.i,
        builder: (context, _) {
          final queues = PlayQueueStore.i.queues;
          return AlertDialog(
            backgroundColor: Pal.bg2,
            title:
                Text('播放队列', style: TextStyle(fontSize: 15, color: Pal.text)),
            content: SizedBox(
                width:
                    (MediaQuery.sizeOf(context).width - 96).clamp(280.0, 460.0),
                child: SingleChildScrollView(
                    child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      if (queues.isEmpty)
                        Text('还没有保存的队列。用底栏队列菜单「新建队列」从当前队列创建。',
                            style: Tx.faint.copyWith(fontSize: 11)),
                      for (final queue in queues) ...[
                        Row(children: [
                          Expanded(
                              child: Text(
                                  '${queue.name} · ${queue.itemIds.length} 项',
                                  style: Tx.body2)),
                          TextButton(
                              onPressed: () {
                                Navigator.pop(context);
                                _loadNamedQueue(lib, queue);
                              },
                              child: const Text('播放')),
                          IconButton(
                              icon: Icon(Icons.delete_outline,
                                  size: 15, color: Pal.text3),
                              tooltip: '删除队列',
                              onPressed: () =>
                                  PlayQueueStore.i.delete(queue.id)),
                        ]),
                        ..._recommendationRows(lib, queue),
                        const Divider(height: 16),
                      ],
                    ]))),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('关闭'))
            ],
          );
        }),
  );
}

List<Widget> _recommendationRows(Library lib, NamedQueue queue) {
  final byId = {for (final e in lib.items) e.id: e};
  final seed = [
    for (final id in queue.itemIds)
      if (byId[id] != null) byId[id]!
  ];
  final recs = recommendForQueue(
      seed: seed,
      library: lib.items,
      viewCounts: lib.viewCounts,
      favorites: lib.favorites);
  return [
    for (final rec in recs)
      Padding(
          padding: const EdgeInsets.only(left: 12, top: 2),
          child: Row(children: [
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text('${rec.title} · ${rec.items.length} 项',
                      style: Tx.body2.copyWith(fontSize: 11)),
                  Text(rec.reason, style: Tx.faint.copyWith(fontSize: 10)),
                ])),
            TextButton(
                onPressed: () {
                  final added = PlayQueueStore.i.addItems(queue.id, rec.items);
                  lib.toast('已加入 $added 项到「${queue.name}」');
                },
                child: const Text('一键加入')),
          ])),
  ];
}

/// 左端那一格小卡：与其它小卡同一组件（2026-12-29）——音频封面/
/// 波形、视频帧缩略图，不再用类型图标顶替。
class _Thumb extends StatelessWidget {
  const _Thumb({required this.item, required this.thumbs});
  final MediaItem item;
  final ThumbEngine thumbs;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(Radii.chip),
        border: Border.all(color: Pal.bg3),
      ),
      child: MediaSmallCard(
        item: item,
        thumbs: thumbs,
        width: 32,
        height: 32,
        radius: Radii.chip,
        tiny: true,
      ),
    );
  }
}

/// 播放条上的方钮。`primary` 那颗是「播放」，给一档实心面。
class _BarIcon extends StatelessWidget {
  const _BarIcon({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.primary = false,
    this.active = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool primary;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return HoverBuilder(builder: (context, hover) {
      return Tooltip(
        message: tooltip,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            onTap: onTap,
            child: Container(
              width: 26,
              height: 26,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: primary
                    ? (hover ? Pal.veilPress : Pal.veilStrong)
                    : (hover ? Pal.veil : Colors.transparent),
                borderRadius: BorderRadius.circular(Radii.control),
              ),
              child: Icon(icon,
                  size: primary ? 18 : 15,
                  color: active ? Pal.accent : Pal.text2),
            ),
          ),
        ),
      );
    });
  }
}
