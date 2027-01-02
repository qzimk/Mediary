// MED-IARY CONTRACT
// 职责：维护 context_menu.dart 已声明的公开接口及其现有单一职责。
// 边界：构建层只装配与呈现；重活进调度器/isolate，监听与控制器随生命周期释放。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../design/tokens.dart';
import '../library.dart';
import '../models.dart';
import '../play_queue.dart';
import '../theme.dart';

/// 右键菜单。
///
/// 为什么非做不可：这个界面跑在浏览器内核里（现在是 Edge 的应用窗口，将来就算换成
/// 别的壳也一样），右键默认会被内核接走，弹出「另存为图片 / 查看源代码 / 检查」。
/// 对一个「本机媒体库」来说，那是别人的菜单，不是这个应用的菜单——用户要的是
/// 打开、复制路径、收藏，而不是把界面当成一张网页来保存。
///
/// 所以两头都要动：
///   1. `web/index.html` 里把 `contextmenu` 的默认行为掐掉（输入框除外）；
///   2. 卡片接住 `onSecondaryTapUp`，在指针位置弹出这里的面板。
///
/// 面板形态与全 app 弹出菜单同一档（2026-12-29 菜单美化统一，以标题栏
/// 菜单为标杆）：bg3 面、12 圆角、Pal.line 描边、行高 38、图标放 26px
/// 小圆角底块、右侧可跟小字说明、分组细线，悬停用填充而不是线框。
class ItemMenuItem {
  const ItemMenuItem(this.label, this.icon, this.onTap,
      {this.danger = false, this.hint, this.dividerBefore = false});

  final String label;
  final IconData icon;
  final VoidCallback onTap;
  final bool danger;

  /// 右侧小字说明（去向/数量），同 appMenuItem 的 hint。
  final String? hint;

  /// 这一项之前画一条分组线。
  final bool dividerBefore;
}

/// 只用 [Listener] 认右键，不用 `onSecondaryTapUp`。
///
/// 为什么：在 Flutter Web 上，`GestureDetector.onSecondaryTapUp` 依赖手势竞技场
/// 对「次要按键」的判定，实测在 Edge 内核里根本不解发（左键单击正常选中，右键
/// 连回调都不进）。既然内核已经把 `contextmenu` 让出来了，指针按下/抬起事件是
/// 完整送到上层的，那就自己记：按下时 `buttons` 含次要键 → 记住，抬起时回调。
/// 这条路径不参与竞技场，不会被别的识别器抢走。
class RightClickRegion extends StatefulWidget {
  const RightClickRegion({
    super.key,
    required this.child,
    required this.onRightClick,
  });

  final Widget child;
  final void Function(Offset globalPosition) onRightClick;

  @override
  State<RightClickRegion> createState() => _RightClickRegionState();
}

class _RightClickRegionState extends State<RightClickRegion> {
  bool _right = false;

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (e) {
        _right = e.kind == PointerDeviceKind.mouse &&
            (e.buttons & kSecondaryMouseButton) != 0;
      },
      onPointerCancel: (_) => _right = false,
      onPointerUp: (e) {
        final hit = _right;
        _right = false;
        if (!hit) return;
        widget.onRightClick(e.position);
      },
      child: widget.child,
    );
  }
}

/// 在 [at]（全局坐标）弹出一张菜单。返回时菜单已关闭。
Future<void> showItemMenu(
  BuildContext context,
  List<ItemMenuItem> items,
  Offset at,
) async {
  final overlay = Overlay.of(context, rootOverlay: true);
  late OverlayEntry entry;
  var closed = false;

  void close() {
    if (closed) return;
    closed = true;
    entry.remove();
  }

  entry = OverlayEntry(
    builder: (ctx) => _MenuLayer(items: items, at: at, onClose: close),
  );
  overlay.insert(entry);
  // 菜单是 fire-and-forget：调用方不需要等它关闭。
  await Future<void>.value();
}

/// 文件条目的标准菜单：打开、复制名字、复制所在文件夹、收藏。
Future<void> showFileMenu(
  BuildContext context,
  Library lib,
  MediaItem item,
  Offset at, {
  VoidCallback? onOpen,
}) {
  final fav = lib.isFav(item);
  // 多选时右键其中一首 = 整批加入（按选中顺序去重）；单选只加这一首。
  final batch = lib.selected.length > 1 && lib.selected.contains(item.id)
      ? [for (final e in lib.items) if (lib.selected.contains(e.id)) e]
      : [item];
  final playable = batch.where(isPlayable).toList();
  return showItemMenu(context, [
    ItemMenuItem('打开', Icons.open_in_full, () => onOpen?.call()),
    if (playable.isNotEmpty) ...[
      ItemMenuItem(
        playable.length > 1 ? '加入播放队列（${playable.length} 项）' : '加入播放队列',
        Icons.playlist_add_rounded,
        () {
          final added = PlayQueue.i.addAll(playable);
          lib.toast(added > 0 ? '已加入 $added 项到播放队列' : '已在播放队列里');
        },
      ),
      if (playable.length == 1)
        ItemMenuItem('下一首播放', Icons.skip_next_rounded, () {
          final ok = PlayQueue.i.insertNext(playable.first);
          lib.toast(ok ? '已排到下一首' : '正在播放这一首');
        }),
    ],
    ItemMenuItem('复制文件名', Icons.content_copy, () async {
      await Clipboard.setData(ClipboardData(text: item.name));
      lib.toast('已复制文件名');
    }),
    // 只给文件夹路径、不给完整路径：粘到资源管理器地址栏要的是「这一格在哪」，
    // 带上文件名反而要自己删一截。要和完整路径拼起来时，再叠一条「复制文件名」就够了。
    ItemMenuItem('复制文件夹路径', Icons.folder_open, () async {
      await Clipboard.setData(ClipboardData(text: item.dir));
      lib.toast('已复制文件夹路径');
    }),
    ItemMenuItem(
      fav ? '取消收藏' : '加入收藏',
      fav ? Icons.star : Icons.star_border,
      () => lib.toggleFav(item),
      dividerBefore: true,
    ),
  ], at);
}

class _MenuLayer extends StatefulWidget {
  const _MenuLayer({
    required this.items,
    required this.at,
    required this.onClose,
  });

  final List<ItemMenuItem> items;
  final Offset at;
  final VoidCallback onClose;

  @override
  State<_MenuLayer> createState() => _MenuLayerState();
}

class _MenuLayerState extends State<_MenuLayer> {
  static const double _width = 216;
  static const double _itemH = 38;
  static const double _dividerH = 11;
  static const double _padY = 6;

  @override
  void initState() {
    super.initState();
    // Esc 关菜单：右键菜单是「就地决策」，键盘用户也得能退出来。
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    super.dispose();
  }

  bool _onKey(KeyEvent e) {
    if (e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.escape) {
      widget.onClose();
      return true;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    // 指针全局坐标是窗口逻辑坐标；界面比例缩放后浮层布局坐标除以倍率，
    // 落点要除回来（倍率 = MediaQuery dpr / View dpr）。
    final uiScale =
        MediaQuery.devicePixelRatioOf(context) / View.of(context).devicePixelRatio;
    final at = widget.at / uiScale;
    final h = widget.items.length * _itemH +
        widget.items.where((i) => i.dividerBefore).length * _dividerH +
        _padY * 2;
    // 贴近右/下边缘时翻到指针另一侧，不让菜单跑出窗口——浏览器里没有「窗口外」，
    // 溢出就是直接看不见。
    final left = at.dx + _width + 8 > size.width
        ? (at.dx - _width).clamp(8.0, size.width - _width - 8)
        : at.dx;
    final top = at.dy + h + 8 > size.height
        ? (at.dy - h).clamp(8.0, size.height - h - 8)
        : at.dy;

    return Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onClose,
            onSecondaryTap: widget.onClose,
          ),
        ),
        Positioned(
          left: left,
          top: top,
          width: _width,
          child: Material(
            color: Colors.transparent,
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: _padY, horizontal: 6),
              decoration: BoxDecoration(
                color: Pal.bg3,
                borderRadius: BorderRadius.circular(Radii.panel),
                border: Border.all(color: Pal.line),
                boxShadow: [
                  BoxShadow(
                      color: Pal.shadowStrong,
                      blurRadius: 24,
                      offset: Offset(0, 10)),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final it in widget.items) ...[
                    if (it.dividerBefore)
                      Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 5),
                        child: Divider(height: 1, color: Pal.line),
                      ),
                    _MenuRow(
                      item: it,
                      onTap: () {
                        widget.onClose();
                        it.onTap();
                      },
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _MenuRow extends StatefulWidget {
  const _MenuRow({required this.item, required this.onTap});

  final ItemMenuItem item;
  final VoidCallback onTap;

  @override
  State<_MenuRow> createState() => _MenuRowState();
}

class _MenuRowState extends State<_MenuRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final color =
        widget.item.danger ? Pal.danger : (_hover ? Pal.text : Pal.text2);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: Container(
          height: 38,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          decoration: BoxDecoration(
            color: _hover ? Pal.veilHover : Colors.transparent,
            borderRadius: BorderRadius.circular(Radii.control),
          ),
          child: Row(
            children: [
              Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  color: widget.item.danger ? Pal.dangerSurface : Pal.bg2,
                  borderRadius: BorderRadius.circular(7),
                ),
                child: Icon(widget.item.icon,
                    size: 15,
                    color: widget.item.danger ? Pal.danger : Pal.text3),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  widget.item.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Tx.body2.copyWith(fontSize: 13, color: color),
                ),
              ),
              if (widget.item.hint != null)
                Text(widget.item.hint!,
                    style: TextStyle(fontSize: 11, color: Pal.text4)),
            ],
          ),
        ),
      ),
    );
  }
}
