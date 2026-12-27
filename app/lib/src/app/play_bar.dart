import 'package:flutter/material.dart';

import '../design/tokens.dart';
import '../library.dart';
import '../models.dart';
import '../playback_engine.dart';
import '../play_queue.dart';
import '../theme.dart';
import '../ui/common.dart';

/// 左栏底部常驻播放模块：独立模块，替掉原「添加存储源」按钮的位置。
///
/// 播放归常驻引擎（PlaybackEngine）后台进行，不进预览也能播、切歌、
/// 看进度；预览与这里绑同一引擎，进度天然同步。视频/动图需要画面，
/// 点到时才开预览。
class PlayBar extends StatelessWidget {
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
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([PlayQueue.i, PlaybackEngine.i]),
      builder: (context, _) {
        final q = PlayQueue.i;
        final engine = PlaybackEngine.i;
        final cur = engine.current ?? q.current;
        if (cur == null) {
          return Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(color: Pal.veil, borderRadius: BorderRadius.circular(Radii.control)),
            child: Row(children: [
              Icon(Icons.queue_music, size: 14, color: Pal.text3),
              const SizedBox(width: 7),
              Expanded(child: Text('播放队列', style: TextStyle(fontSize: 12, color: Pal.text3))),
              _queueMenu(context, q),
            ]),
          );
        }
        return Container(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
          decoration: BoxDecoration(color: Pal.veil, borderRadius: BorderRadius.circular(Radii.control)),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
          Row(
            children: [
              _Thumb(item: cur),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      _titleOf(cur),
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
                      '${_kindOf(cur)} · ${cur.name}',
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
          if (engine.current?.id == cur.id && engine.dur > 0)
            SliderTheme(
              data: SliderTheme.of(context).copyWith(trackHeight: 2, activeTrackColor: Pal.accent2, inactiveTrackColor: Pal.veilStrong, thumbColor: Pal.text2, overlayShape: SliderComponentShape.noOverlay, thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 4)),
              child: Slider(value: engine.pos.clamp(0.0, engine.dur), max: engine.dur, onChanged: engine.seek),
            ),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            _BarIcon(icon: Icons.skip_previous_rounded, tooltip: '上一首', onTap: () { if (!engine.step(-1)) { final it = q.current; if (it != null) onOpen(it); } }),
            const SizedBox(width: 6),
            _BarIcon(
              icon: engine.playing && engine.current?.id == cur.id ? Icons.pause_rounded : Icons.play_arrow_rounded,
              tooltip: engine.playing ? '暂停' : '播放',
              primary: true,
              onTap: () {
                if (cur.kind == MediaKind.audio) {
                  if (engine.current?.id == cur.id) { engine.toggle(); } else { engine.playItem(cur); }
                } else { onOpen(cur); }
              },
            ),
            const SizedBox(width: 6),
            _BarIcon(icon: Icons.skip_next_rounded, tooltip: '下一首', onTap: () { if (!engine.step(1)) { final it = q.current; if (it != null) onOpen(it); } }),
            const SizedBox(width: 12),
            _queueMenu(context, q),
            const SizedBox(width: 4),
            _BarIcon(icon: Icons.close, tooltip: '停止并清空队列', onTap: () { engine.stop(); q.clear(); }),
          ]),
          ]),
        );
      },
    );
  }

  Widget _queueMenu(BuildContext context, PlayQueue q) {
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
        for (var i = 0; i < shown; i++)
          MenuItemButton(
            style: menuItemStyle(),
            onPressed: () {
              q.jumpTo(i);
              final item = q.items[i];
              if (item.kind == MediaKind.audio) { PlaybackEngine.i.playItem(item); } else { onOpen(item); }
            },
            child: SizedBox(
              width: 320,
              child: Row(
                children: [
                  Icon(
                    q.index == i ? Icons.graphic_eq : Icons.play_arrow_rounded,
                    size: 13,
                    color: q.index == i ? Pal.accent : Pal.text3,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _titleOf(q.items[i]),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Tx.body2.copyWith(
                          color: q.index == i ? Pal.text : Pal.text2),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(_kindOf(q.items[i]), style: Tx.faint),
                ],
              ),
            ),
          ),
        if (q.length > shown)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
            child: Text('还有 ${q.length - shown} 项', style: Tx.faint),
          ),
        const Divider(height: 9),
        MenuItemButton(
          style: menuItemStyle(),
          onPressed: () => _createQueueDialog(context, q),
          leadingIcon: Icon(Icons.playlist_add, size: 13, color: Pal.text3),
          child: Text('新建队列（用当前队列）', style: Tx.body2),
        ),
        MenuItemButton(
          style: menuItemStyle(),
          onPressed: () => _manageQueuesDialog(context),
          leadingIcon: Icon(Icons.queue_music, size: 13, color: Pal.text3),
          child: Text('管理队列', style: Tx.body2),
        ),
        MenuItemButton(
          style: menuItemStyle(),
          onPressed: q.clear,
          leadingIcon: Icon(Icons.delete_outline, size: 13, color: Pal.text3),
          child: Text('清空队列', style: Tx.body2),
        ),
      ],
      builder: (context, controller, child) => HoverBuilder(
        builder: (context, hover) => Tooltip(
          message: '播放队列',
          child: GestureDetector(
            onTap: () => controller.isOpen ? controller.close() : controller.open(),
            child: Container(
              height: 28,
              padding: const EdgeInsets.symmetric(horizontal: 9),
              decoration: BoxDecoration(
                color: hover ? Pal.veilStrong : Pal.veil,
                borderRadius: BorderRadius.circular(Radii.control),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.queue_music, size: 14, color: Pal.text2),
                  const SizedBox(width: 6),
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

/// 新建队列：以当前队列为种子，先问推荐组要不要一起加入。
Future<void> _createQueueDialog(BuildContext context, PlayQueue q) async {
  final bar = context.findAncestorWidgetOfExactType<PlayBar>();
  if (bar == null) return;
  final lib = bar.lib;
  final seed = q.items;
  final recs = recommendForQueue(seed: seed, library: lib.items, viewCounts: lib.viewCounts, favorites: lib.favorites);
  final nameCtrl = TextEditingController(text: '队列 ${PlayQueueStore.i.queues.length + 1}');
  final chosen = <int>{};
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => StatefulBuilder(builder: (context, setState) => AlertDialog(
      backgroundColor: Pal.bg2,
      title: Text('新建播放队列', style: TextStyle(fontSize: 15, color: Pal.text)),
      content: SizedBox(width: 440, child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        TextField(controller: nameCtrl, style: TextStyle(fontSize: 13, color: Pal.text), decoration: const InputDecoration(labelText: '队列名')),
        const SizedBox(height: 10),
        Text('种子 ${seed.length} 项（只有音频、视频、动图能进队列）', style: Tx.faint.copyWith(fontSize: 11)),
        if (recs.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text('这些相关的文件要不要一起加入？', style: Tx.body2),
          for (var i = 0; i < recs.length; i++)
            CheckboxListTile(
              dense: true, contentPadding: EdgeInsets.zero,
              value: chosen.contains(i),
              onChanged: (v) => setState(() => v == true ? chosen.add(i) : chosen.remove(i)),
              title: Text('${recs[i].title} · ${recs[i].items.length} 项', style: Tx.body2),
              subtitle: Text(recs[i].reason, style: Tx.faint.copyWith(fontSize: 10)),
            ),
        ],
      ]))),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
        TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('创建')),
      ],
    )),
  );
  if (ok != true) return;
  final extra = [for (final i in chosen) ...recs[i].items];
  final result = PlayQueueStore.i.create(nameCtrl.text, [...seed, ...extra]);
  lib.toast('已创建队列「${result.queue.name}」，${result.accepted} 项${result.rejected > 0 ? '，拦下 ${result.rejected} 项不可播文件' : ''}');
}

/// 管理队列：切换装载、看推荐一键加入、删除。
Future<void> _manageQueuesDialog(BuildContext context) async {
  final bar = context.findAncestorWidgetOfExactType<PlayBar>();
  if (bar == null) return;
  final lib = bar.lib;
  PlayQueueStore.i.load();
  await showDialog<void>(
    context: context,
    builder: (context) => AnimatedBuilder(animation: PlayQueueStore.i, builder: (context, _) {
      final queues = PlayQueueStore.i.queues;
      return AlertDialog(
        backgroundColor: Pal.bg2,
        title: Text('播放队列', style: TextStyle(fontSize: 15, color: Pal.text)),
        content: SizedBox(width: 460, child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (queues.isEmpty) Text('还没有保存的队列。用底栏队列菜单「新建队列」从当前队列创建。', style: Tx.faint.copyWith(fontSize: 11)),
          for (final queue in queues) ...[
            Row(children: [
              Expanded(child: Text('${queue.name} · ${queue.itemIds.length} 项', style: Tx.body2)),
              TextButton(onPressed: () {
                final byId = {for (final e in lib.items) e.id: e};
                final items = [for (final id in queue.itemIds) if (byId[id] != null) byId[id]!];
                if (items.isEmpty) { lib.toast('队列「${queue.name}」里的文件在当前索引中找不到'); return; }
                PlayQueue.i.seed(items, items.first);
                Navigator.pop(context);
                if (items.first.kind == MediaKind.audio) { PlaybackEngine.i.playItem(items.first); } else { bar.onOpen(items.first); }
              }, child: const Text('播放')),
              IconButton(icon: Icon(Icons.delete_outline, size: 15, color: Pal.text3), tooltip: '删除队列', onPressed: () => PlayQueueStore.i.delete(queue.id)),
            ]),
            ..._recommendationRows(lib, queue),
            const Divider(height: 16),
          ],
        ]))),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('关闭'))],
      );
    }),
  );
}

List<Widget> _recommendationRows(Library lib, NamedQueue queue) {
  final byId = {for (final e in lib.items) e.id: e};
  final seed = [for (final id in queue.itemIds) if (byId[id] != null) byId[id]!];
  final recs = recommendForQueue(seed: seed, library: lib.items, viewCounts: lib.viewCounts, favorites: lib.favorites);
  return [
    for (final rec in recs)
      Padding(padding: const EdgeInsets.only(left: 12, top: 2), child: Row(children: [
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${rec.title} · ${rec.items.length} 项', style: Tx.body2.copyWith(fontSize: 11)),
          Text(rec.reason, style: Tx.faint.copyWith(fontSize: 10)),
        ])),
        TextButton(onPressed: () {
          final added = PlayQueueStore.i.addItems(queue.id, rec.items);
          lib.toast('已加入 $added 项到「${queue.name}」');
        }, child: const Text('一键加入')),
      ])),
  ];
}

/// 左端那一格封面色：有封面贴封面，没有就是一个按类型区分的图标。
class _Thumb extends StatelessWidget {
  const _Thumb({required this.item});
  final MediaItem item;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 32,
      height: 32,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: Pal.bg2,
        borderRadius: BorderRadius.circular(Radii.chip),
        border: Border.all(color: Pal.bg3),
      ),
      child: item.hasCover
          ? Image.memory(item.coverBytes!,
              fit: BoxFit.cover, cacheWidth: 96, gaplessPlayback: true)
          : Icon(
              item.kind == MediaKind.audio
                  ? Icons.graphic_eq
                  : Icons.movie_outlined,
              size: 15,
              color: Pal.text3,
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
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool primary;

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
              width: 30,
              height: 30,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: primary
                    ? (hover ? Pal.veilPress : Pal.veilStrong)
                    : (hover ? Pal.veil : Colors.transparent),
                borderRadius: BorderRadius.circular(Radii.control),
              ),
              child: Icon(icon, size: primary ? 18 : 15, color: Pal.text2),
            ),
          ),
        ),
      );
    });
  }
}
