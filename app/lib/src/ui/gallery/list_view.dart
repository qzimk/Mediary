/// 列表视图
///
/// part：与宿主同处一个 library，私有成员照旧可见，拆分不改调用点。
part of '../gallery.dart';


/// ------------------------------------------------------------
/// list view
/// ------------------------------------------------------------
class _ListView extends StatelessWidget {
  const _ListView({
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
  Widget build(BuildContext context) {
    // 列表行没有自己的 State，选中高亮靠这条轻量通道刷新（不再是整壳重建）。
    return ValueListenableBuilder<int>(
      valueListenable: lib.selectionRev,
      builder: (context, _, __) => ListView.builder(
        controller: controller,
        padding: const EdgeInsets.fromLTRB(22, 8, 22, 40),
        itemCount: items.length,
        itemBuilder: (context, index) {
          final item = items[index];
          final selected = lib.selected.contains(item.id);
          return HoverBuilder(
            builder: (context, hover) {
              return GestureDetector(
                onTap: () {
                  final double = _rowDbl.register(item.id);
                  lib.select(item,
                      list: items,
                      toggle: HardwareKeyboard.instance.isControlPressed);
                  if (double) onOpen(item);
                },
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                  decoration: BoxDecoration(
                    color: selected
                        ? Pal.accentSoft
                        : (hover
                            ? const Color(0x0AFFFFFF)
                            : Colors.transparent),
                    borderRadius: BorderRadius.circular(Radii.control),
                    border: Border.all(
                        color: selected ? Pal.accentLine : Colors.transparent),
                  ),
                  child: Row(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(Radii.chip),
                        child: SizedBox(
                          width: 42,
                          height: 42,
                          child: item.hasFrameThumb ||
                                  item.isTextLike ||
                                  item.kind == MediaKind.pdf
                              ? ContentThumb(
                                  item: item, thumbs: thumbs, dense: true)
                              : KindArtwork(item: item, compact: true),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        flex: 4,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(item.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Tx.body2.copyWith(color: Pal.text)),
                            Text(item.dir.isEmpty ? '根目录' : item.dir,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Tx.faint),
                          ],
                        ),
                      ),
                      SizedBox(
                        width: 120,
                        child: item.language != null
                            ? Text(item.language!, style: Tx.faint)
                            : Text(item.ext.toUpperCase(),
                                style: Tx.faint.copyWith(letterSpacing: 0.6)),
                      ),
                      SizedBox(
                          width: 92,
                          child: Text(humanSize(item.size), style: Tx.dim)),
                      SizedBox(
                          width: 96,
                          child: Text(fmtDate(item.when), style: Tx.dim)),
                      const SizedBox(width: 8),
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

