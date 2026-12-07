/// 文件夹视图、空态与按钮
///
/// part：与宿主同处一个 library，私有成员照旧可见，拆分不改调用点。
part of '../gallery.dart';

/// ------------------------------------------------------------
/// folder: group by directory
/// ------------------------------------------------------------
class FolderView extends StatelessWidget {
  const FolderView({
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
  Widget build(BuildContext context) {
    final groups = <String, List<MediaItem>>{};
    for (final item in items) {
      groups
          .putIfAbsent(item.dir.isEmpty ? '根目录' : item.dir, () => [])
          .add(item);
    }
    final keys = groups.keys.toList()..sort((a, b) => a.compareTo(b));
    return VirtualGrid(
      lib: lib,
      thumbs: thumbs,
      sections: [
        for (final key in keys) GallerySection('folder', key, groups[key]!),
      ],
      items: items,
      onOpen: onOpen,
      mode: GridMode.rows,
      controller: controller,
    );
  }
}

/// ------------------------------------------------------------
/// empty state
/// ------------------------------------------------------------
class EmptyLibrary extends StatelessWidget {
  const EmptyLibrary({super.key, required this.lib, required this.hasLibrary});
  final Library lib;
  final bool hasLibrary;

  @override
  Widget build(BuildContext context) {
    final noFiles = !hasLibrary;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 96,
              height: 96,
              decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(Radii.pill),
                border:
                    Border.all(color: Pal.accentLine.withValues(alpha: 0.35)),
                gradient: const LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  // 冷蓝（0xFF1B2029 → 0xFF101318）改回中性两档：
                  // 空态圆盘是整页最大的面，一带蓝整屏都跟着偏色。
                  colors: [Pal.bg3, Pal.bg1],
                ),
                boxShadow: const [
                  BoxShadow(
                      color: Color(0x66000000),
                      blurRadius: 40,
                      offset: Offset(0, 16))
                ],
              ),
              child: Icon(noFiles ? Icons.layers_outlined : Icons.search,
                  size: 38, color: Pal.accent.withValues(alpha: 0.85)),
            ),
            const SizedBox(height: 22),
            Text(noFiles ? '把任意文件夹变成你的媒体库' : '这里还没有内容', style: Tx.h1),
            const SizedBox(height: 10),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 430),
              child: Text(
                noFiles
                    ? '选一个目录，Mediary 会索引其中的图片、视频、音频、文档、代码与网页，直接以相册的方式铺开。原始文件不动、不复制，随时可以退出。'
                    : '当前「${lib.pageTitle}」下没有可展示的文件。可以换个分类、清空筛选，或者为媒体库添加更多目录。',
                textAlign: TextAlign.center,
                style: Tx.dim.copyWith(height: 1.9, color: Pal.text3),
              ),
            ),
            if (!noFiles && lib.hiddenTypes.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(
                  '已按设置隐藏 .${lib.hiddenTypes.join(' .')} 等类型，可在「设置 → 文件类型」里逐个打开。',
                  textAlign: TextAlign.center,
                  style: Tx.faint.copyWith(color: Pal.text4),
                ),
              ),
            const SizedBox(height: 22),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                _PrimaryButton(
                  icon: Icons.folder_open,
                  label: '添加文件夹',
                  onTap: lib.scanning ? null : () => lib.importFolder(),
                ),
                _GhostButton(
                  icon: Icons.auto_awesome,
                  label: '载入示例库',
                  onTap: lib.scanning ? null : () => lib.loadDemo(),
                ),
                if (!noFiles)
                  _GhostButton(
                    icon: Icons.filter_alt_off,
                    label: '清空筛选',
                    onTap: lib.clearFilters,
                  ),
                if (!noFiles && lib.hiddenTypes.isNotEmpty)
                  _GhostButton(
                    icon: Icons.visibility_outlined,
                    label: '显示被隐藏的类型',
                    onTap: lib.showAllTypes,
                  ),
              ],
            ),
            const SizedBox(height: 30),
            const Wrap(
              spacing: 22,
              children: [
                _Hint(icon: Icons.image, text: '图片 / GIF / SVG'),
                _Hint(icon: Icons.movie, text: '视频 / 音频'),
                _Hint(icon: Icons.picture_as_pdf, text: 'PDF / Markdown / 代码'),
                _Hint(icon: Icons.public, text: '网页可运行'),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _PrimaryButton extends StatelessWidget {
  const _PrimaryButton({required this.icon, required this.label, this.onTap});
  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return HoverBuilder(builder: (context, hover) {
      return GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration: BoxDecoration(
            color: hover ? const Color(0x2EE8B473) : const Color(0x1FE8B473),
            borderRadius: BorderRadius.circular(Radii.control),
            border: Border.all(color: hover ? Pal.accent : Colors.transparent),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 15, color: Pal.accent2),
              const SizedBox(width: 7),
              Text(label,
                  style: const TextStyle(fontSize: 12, color: Pal.accent2)),
            ],
          ),
        ),
      );
    });
  }
}

class _GhostButton extends StatelessWidget {
  const _GhostButton({required this.icon, required this.label, this.onTap});
  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return HoverBuilder(builder: (context, hover) {
      return GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: hover ? Pal.bg3 : Pal.bg2,
            borderRadius: BorderRadius.circular(Radii.control),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 15, color: Pal.text3),
              const SizedBox(width: 7),
              Text(label, style: Tx.dim.copyWith(color: Pal.text2)),
            ],
          ),
        ),
      );
    });
  }
}

class _Hint extends StatelessWidget {
  const _Hint({required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 12, color: Pal.text4),
        const SizedBox(width: 5),
        Text(text, style: Tx.faint),
      ],
    );
  }
}
