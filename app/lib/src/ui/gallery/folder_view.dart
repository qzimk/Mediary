// MED-IARY CONTRACT
// 职责：文件板块空态与按钮。
// 边界：仅维护当前 part 分片，不改成独立 library，不新增跨层或循环依赖。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 文件板块空态与按钮。
///
/// 原来的「文件夹视图」（按目录分段的手风琴）已经移除：左栏的存储源目录树
/// 能逐层展开到任意深度，还能右键决定某个文件夹是否进入文件板块，再在文件
/// 板块里重复一份目录分段，只会让人两处找同一个东西。
///
/// part：与宿主同处一个 library，私有成员照旧可见，拆分不改调用点。
part of '../gallery.dart';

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
    // 当前这一页正好是被右键隐藏的文件夹：这不是「没有内容」，是用户的
    // 显式选择。空态要如实说明，并给一条恢复路径。
    final hiddenHere = lib.scopeFolderHidden;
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
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  // 冷蓝（0xFF1B2029 → 0xFF101318）改回中性两档：
                  // 空态圆盘是整页最大的面，一带蓝整屏都跟着偏色。
                  colors: [Pal.bg3, Pal.bg1],
                ),
                boxShadow: [
                  BoxShadow(
                      color: Pal.shadow,
                      blurRadius: 40,
                      offset: Offset(0, 16))
                ],
              ),
              child: Icon(
                  hiddenHere
                      ? Icons.visibility_off_outlined
                      : (noFiles ? Icons.layers_outlined : Icons.search),
                  size: 38, color: Pal.accent.withValues(alpha: 0.85)),
            ),
            const SizedBox(height: 22),
            // 空态只留一句状态（标题本身就是那句话）。原来下面还跟着
            // 「当前「X」下没有可展示的文件」，和标题是同一件事说两遍；
            // 删掉之后那 10 + 22 的间距就成了一条空带，这里收成一档 24。
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                    hiddenHere
                        ? '此文件夹已从文件板块隐藏'
                        : (noFiles ? '还没有接入任何存储源' : '这里还没有内容'),
                    style: Tx.h1),
                if (!noFiles && !hiddenHere && lib.hiddenTypes.isNotEmpty) ...[
                  const SizedBox(width: Insets.inline),
                  // 被隐藏的类型：直出那句和这颗 i 标说的是同一件事，只留 i 标，
                  // 并且跟着标题走，不再单独占一行。
                  const InfoDot(
                      text: '已按设置隐藏这些类型，可在「设置 → 文件类型」里逐个打开'),
                ],
              ],
            ),
            const SizedBox(height: Insets.x2l),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                _PrimaryButton(
                  icon: hiddenHere
                      ? Icons.visibility_outlined
                      : Icons.storage_rounded,
                  label: hiddenHere ? '恢复显示' : '添加存储源',
                  onTap: lib.scanning
                      ? null
                      : hiddenHere
                          ? () => lib.toggleFolderHidden(lib.page.substring(5))
                          : () => lib.requestAddStorageSource(),
                ),
                if (!hiddenHere)
                  _GhostButton(
                    icon: Icons.auto_awesome,
                    label: '载入示例库',
                    onTap: lib.scanning ? null : () => lib.loadDemo(),
                  ),
                if (!noFiles && !hiddenHere)
                  _GhostButton(
                    icon: Icons.filter_alt_off,
                    label: '清空筛选',
                    onTap: lib.clearFilters,
                  ),
                if (!noFiles && !hiddenHere && lib.hiddenTypes.isNotEmpty)
                  _GhostButton(
                    icon: Icons.visibility_outlined,
                    label: '显示被隐藏的类型',
                    onTap: lib.showAllTypes,
                  ),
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
            // 原来是琥珀底，hover 再叠一层更亮的琥珀再加一圈白描边：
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
                  style: TextStyle(fontSize: 12, color: Pal.bg)),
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
