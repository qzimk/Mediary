/// 文件夹视图、空态与按钮
///
/// part：与宿主同处一个 library，私有成员照旧可见，拆分不改调用点。
part of '../gallery.dart';

/// ------------------------------------------------------------
/// folder: group by directory
/// ------------------------------------------------------------
///
/// 每个文件夹是一段，标题栏可以点开 / 收起（Windows 资源管理器的「手风琴」
/// 那套手感）。收起的段把 items 清空后交给网格：布局里它只占一行标题的高度，
/// 但标题必须留着——不然收起来就再也没有能点开的东西。
class FolderView extends StatefulWidget {
  const FolderView({
    super.key,
    required this.lib,
    required this.thumbs,
    required this.items,
    required this.onOpen,
    this.controller,
  });

  /// 取证通道：按序号折叠 / 展开第 n 个文件夹。
  ///
  /// 「点标题收起」是鼠标事件，注入坐标会随侧栏宽度与 DPI 漂移；这条通道
  /// 让回归脚本能直接验证「收起之后内容真的不在了、标题还在」。
  static void Function(int index)? debugToggleIndex;

  final Library lib;
  final ThumbEngine thumbs;
  final List<MediaItem> items;
  final void Function(MediaItem) onOpen;
  final ScrollController? controller;

  @override
  State<FolderView> createState() => _FolderViewState();
}

class _FolderViewState extends State<FolderView> {
  final Set<String> _collapsed = <String>{};

  List<GallerySection>? _sections;
  List<MediaItem> _flattened = const [];
  List<MediaItem>? _source;
  int _stateRev = 0;
  int _builtRev = -1;

  @override
  void initState() {
    super.initState();
    FolderView.debugToggleIndex = _debugToggleIndex;
  }

  @override
  void dispose() {
    FolderView.debugToggleIndex = null;
    super.dispose();
  }

  void _debugToggleIndex(int index) {
    final sections = _sections;
    if (sections == null || index < 0 || index >= sections.length) return;
    _toggle(sections[index].label);
  }

  void _toggle(String label) {
    setState(() {
      if (!_collapsed.remove(label)) _collapsed.add(label);
      _stateRev++;
    });
  }

  /// 按目录分组。排序口径与之前后台分组（galleryGroupingFolder）一致：
  /// 目录名升序，组内保持传入顺序——换实现不能让用户看到的顺序变一次。
  void _plan() {
    if (identical(_source, widget.items) && _builtRev == _stateRev) return;
    final map = <String, List<MediaItem>>{};
    for (final item in widget.items) {
      final key = item.dir.isEmpty ? '根目录' : item.dir;
      (map[key] ??= <MediaItem>[]).add(item);
    }
    final keys = map.keys.toList()..sort((a, b) => a.compareTo(b));
    final sections = <GallerySection>[];
    final flat = <MediaItem>[];
    for (final k in keys) {
      final group = map[k]!;
      final collapsed = _collapsed.contains(k);
      sections.add(GallerySection(
        'folder',
        k,
        collapsed ? const <MediaItem>[] : group,
        collapsed: collapsed,
        total: group.length,
      ));
      if (!collapsed) flat.addAll(group);
    }
    _sections = sections;
    _flattened = flat;
    _source = widget.items;
    _builtRev = _stateRev;
  }

  @override
  Widget build(BuildContext context) {
    _plan();
    return VirtualGrid(
      lib: widget.lib,
      thumbs: widget.thumbs,
      sections: _sections,
      items: _flattened,
      onOpen: widget.onOpen,
      mode: GridMode.rows,
      controller: widget.controller,
      onToggleSection: _toggle,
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
            Text(noFiles ? '还没有接入任何驱动器' : '这里还没有内容', style: Tx.h1),
            const SizedBox(height: 10),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 430),
              child: Text(
                noFiles
                    ? '接入一个本地盘、网络位置或远程存储桶，Mediary 会索引其中的图片、视频、音频、文档、代码与网页，直接以相册的方式铺开。原始文件不动、不复制，随时可以断开。'
                    : '当前「${lib.pageTitle}」下没有可展示的文件。可以换个分类、清空筛选，或者接入更多驱动器。',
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
                  label: '添加驱动器',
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
          padding: const EdgeInsets.symmetric(horizontal: Insets.lg),
          decoration: BoxDecoration(
            // 主操作用「亮面 + 深色字」表达，这是整套中性色里唯一的重音。
            // 原来是 0x1FE8B473 的琥珀底，hover 再叠 0x2EE8B473 加一圈白描边：
            // 一个按钮同时用色相、明度、描边三种手段说「可以点」，反而最廉价。
            color: hover ? Pal.accent2 : Pal.accent,
            borderRadius: BorderRadius.circular(Radii.control),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 15, color: Pal.bg),
              const SizedBox(width: 7),
              Text(label,
                  style: const TextStyle(fontSize: 12, color: Pal.bg)),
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
