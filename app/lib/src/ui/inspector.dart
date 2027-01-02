// MED-IARY CONTRACT
// 职责：维护 inspector.dart 已声明的公开接口及其现有单一职责。
// 边界：构建层只装配与呈现；重活进调度器/isolate，监听与控制器随生命周期释放。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

import 'package:flutter/material.dart';

import '../design/tokens.dart';
import '../library.dart';
import '../models.dart';
import '../perf.dart';
import '../theme.dart';
import '../thumbs.dart';
import 'file_panel.dart';

/// 文件板块右侧那一栏。
///
/// 除了返回条，剩下的内容全部交给 [FileInfoPanel]：灯箱右栏挂的是同一个
/// 组件，只是动作与关联内容的去向不同。顶上没有「信 息」标题——这一栏本身
/// 就是信息栏，标题是把同一件事说第二遍。
class InspectorPanel extends StatelessWidget {
  const InspectorPanel({
    super.key,
    required this.lib,
    required this.thumbs,
    required this.onOpen,
    required this.onClose,
    this.floating = false,
  });

  final Library lib;
  final ThumbEngine thumbs;

  /// 打开预览。
  ///
  /// 面板里原来那处唯一挂点（头部 4:3 缩略图 +「打开预览」）是稿外元素，已随
  /// 设计稿对齐删掉，这里暂时没有调用点。参数还留着是因为传它的主壳
  /// （`shell.dart`）不在本轮可改的文件里；等那处能改时把这个参数一并删掉。
  final void Function(MediaItem item) onOpen;
  final VoidCallback onClose;
  /// 覆盖式（浮在画廊之上）：多一层向左的投影，读起来是"面板压在上面"，
  /// 而不是把内容挤到左边。
  final bool floating;

  @override
  Widget build(BuildContext context) {
    // 选中态由 Library.selectionRev 驱动：主壳不再因为「换了选中的文件」
    // 整棵重建，面板自己跟着这条轻量通道刷新。
    return ValueListenableBuilder<int>(
      valueListenable: lib.selectionRev,
      builder: (context, _, __) => _build(context),
    );
  }

  Widget _build(BuildContext context) {
    return perfSpan('inspector', () {
      final item = lib.selectedItem;
      return Container(
        decoration: BoxDecoration(
          // 左缘不描边：分隔线由外面那层 [ResizablePane] 的把手画，位置在
          // 命中区正中、悬停时就是它变亮。两条线并排时高亮落在左边那条上，
          // 读起来像"面板的边在左边、但能拖的是另一条"。
          boxShadow: floating
              ? [BoxShadow(color: Pal.shadow, blurRadius: 26, spreadRadius: 1, offset: Offset(-10, 0))]
              : null,
        ),
        child: Column(
          children: [
            // 顶上不再有「信 息」这一行标题：这一栏本身就是信息栏，标题只是把
            // 同一件事说第二遍，还占掉一行高度。头部只在「从同目录 / 相似跳
            // 过来」时留着——那时这里不是标题位，是一条可以往回走的路径。
            if (lib.inspectorBack.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 16, 10, 8),
                child: Row(
                  children: [
                    // 从「同目录 / 相似」跳过来时，标题位让给返回：这是一条
                    // 可以往回走的路径，不是一个新页面。
                    GestureDetector(
                      onTap: () => lib.inspectorBackPop(),
                      child: MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: Container(
                          padding: const EdgeInsets.fromLTRB(4, 2, 8, 2),
                          decoration: BoxDecoration(
                            color: Pal.bg3,
                            borderRadius: BorderRadius.circular(Radii.control),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.arrow_back, size: 12, color: Pal.text2),
                              const SizedBox(width: 4),
                              ConstrainedBox(
                                constraints: const BoxConstraints(maxWidth: 96),
                                child: Text(
                                  lib.inspectorBack.last.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Tx.faint.copyWith(color: Pal.text2),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const Spacer(),
                    // 面板头部不放叉号：开合只走工具栏那颗常驻开关（形态切换是
                    // 全局状态，不该在栏内再解释一遍）。
                  ],
                ),
              ),
            Expanded(
              child: item == null
                  ? const _EmptyInspector()
                  : FileInfoPanel(
                      lib: lib,
                      thumbs: thumbs,
                      item: item,
                      perfTag: 'inspBody',
                      onRelatedTap: (target) => lib.inspectorJumpTo(target),
                    ),
            ),
          ],
        ),
      );
    });
  }
}

class _EmptyInspector extends StatelessWidget {
  const _EmptyInspector();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.info_outline, size: 34, color: Pal.text4.withValues(alpha: 0.5)),
          ],
        ),
      ),
    );
  }
}
