import 'package:flutter/material.dart';

import '../design/tokens.dart';
import '../models.dart';
import '../play_queue.dart';
import '../theme.dart';
import '../ui/common.dart';

/// 底部常驻播放条：应用级队列的入口。
///
/// 只在队列非空时出现，横跨内容区底部、压在状态栏之上。所有页面都有它，
/// 关掉灯箱也不会消失——这就是「应用级」的意思。
///
/// 这一条不做第二套播放器：真正出声的还是预览里的解码器，所以播按键的语义是
/// 「打开当前这一条并开始播」，上一首 / 下一首也是「换一条再打开」。等播放器
/// 搬到常驻层，这条栏的按钮不用改，只是不再需要先开预览。
class PlayBar extends StatelessWidget {
  const PlayBar({super.key, required this.onOpen});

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
      animation: PlayQueue.i,
      builder: (context, _) {
        final q = PlayQueue.i;
        final cur = q.current;
        if (cur == null) return const SizedBox.shrink();
        return Container(
          height: 56,
          padding: const EdgeInsets.symmetric(horizontal: Insets.lg),
          decoration: BoxDecoration(
            color: Pal.bg1,
            border: Border(top: BorderSide(color: Pal.line)),
          ),
          child: Row(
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
              const SizedBox(width: 12),
              _BarIcon(
                icon: Icons.skip_previous_rounded,
                tooltip: '上一首',
                onTap: () {
                  q.prev();
                  final it = q.current;
                  if (it != null) onOpen(it);
                },
              ),
              const SizedBox(width: 6),
              _BarIcon(
                icon: Icons.play_arrow_rounded,
                tooltip: '打开并播放',
                primary: true,
                onTap: () => onOpen(cur),
              ),
              const SizedBox(width: 6),
              _BarIcon(
                icon: Icons.skip_next_rounded,
                tooltip: '下一首',
                onTap: () {
                  q.next();
                  final it = q.current;
                  if (it != null) onOpen(it);
                },
              ),
              const SizedBox(width: 12),
              _queueMenu(context, q),
              const SizedBox(width: 4),
              _BarIcon(
                icon: Icons.close,
                tooltip: '清空队列',
                onTap: q.clear,
              ),
            ],
          ),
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
            onPressed: () {
              q.jumpTo(i);
              onOpen(q.items[i]);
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
