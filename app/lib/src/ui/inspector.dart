import 'package:flutter/material.dart';

import '../attention.dart';
import '../design/tokens.dart';
import '../library.dart';
import '../models.dart';
import '../perf.dart';
import '../plat/dom.dart';
import '../theme.dart';
import '../thumbs.dart';
import 'collections.dart';
import 'common.dart';
import 'content_thumb.dart';
import 'meta_editor.dart';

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
    final count = lib.selected.length;
    return Container(
      decoration: BoxDecoration(
        // 左缘不描边：分隔线由外面那层 [ResizablePane] 的把手画，位置在
        // 命中区正中、悬停时就是它变亮。两条线并排时高亮落在左边那条上，
        // 读起来像"面板的边在左边、但能拖的是另一条"。
        gradient: const LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Pal.bg1, Pal.bg]),
        boxShadow: floating
            ? const [BoxShadow(color: Color(0x73000000), blurRadius: 26, spreadRadius: 1, offset: Offset(-10, 0))]
            : null,
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 16, 10, 8),
            child: Row(
              children: [
                if (lib.inspectorBack.isNotEmpty) ...[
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
                            const Icon(Icons.arrow_back, size: 12, color: Pal.text2),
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
                  const SizedBox(width: 8),
                ] else
                  const Text('信 息', style: TextStyle(fontSize: 10, letterSpacing: 3, color: Pal.text4)),
                const Spacer(),
                // 面板头部不再放叉号：开合只走工具栏那颗常驻开关（形态切换是
                // 全局状态，不该在栏内再解释一遍）。标题位留白即可。
              ],
            ),
          ),
          if (count > 1)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 10, 10),
              child: Container(
                padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
                decoration: BoxDecoration(
                  color: Pal.accentSoft,
                  borderRadius: BorderRadius.circular(Radii.control),
                  border: Border.all(color: Pal.accentLine),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text('已选 $count 个 · 合计 ${humanSize(lib.selectedBytes)}',
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: Tx.dim.copyWith(color: Pal.accent2)),
                    ),
                    const SizedBox(width: 6),
                    GestureDetector(
                      onTap: lib.clearSelection,
                      child: const Text('清除', style: TextStyle(fontSize: 12, color: Pal.accent)),
                    ),
                  ],
                ),
              ),
            ),
          Expanded(
            child: item == null ? const _EmptyInspector() : _InspectorBody(lib: lib, thumbs: thumbs, item: item, onOpen: onOpen),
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
            const SizedBox(height: 12),
            Text(
              '选中任意文件，这里会显示它的格式、尺寸、路径与标签。',
              textAlign: TextAlign.center,
              style: Tx.faint.copyWith(height: 1.8),
            ),
          ],
        ),
      ),
    );
  }
}

class _InspectorBody extends StatelessWidget {
  const _InspectorBody({required this.lib, required this.thumbs, required this.item, required this.onOpen});

  final Library lib;
  final ThumbEngine thumbs;
  final MediaItem item;
  final void Function(MediaItem) onOpen;

  @override
  Widget build(BuildContext context) {
    final fav = lib.isFav(item);
    return perfSpan('inspBody', () => SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          GestureDetector(
            onTap: () => onOpen(item),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(Radii.card),
              child: AspectRatio(
                aspectRatio: 4 / 3,
                child: Stack(
                  key: ValueKey(item.id),
                  fit: StackFit.expand,
                  children: [
                    if (item.hasFrameThumb)
                      MiniThumb(
                        item: item,
                        thumbs: thumbs,
                        // 检视面板比主网格宽一倍多，用自己的面出成品：
                        // 既按自己的宽度拿更多细节，也不再把主网格的 368px
                        // 成品放大解码（见 ThumbEngine.thumbSurfaceInspector）。
                        surface: ThumbEngine.thumbSurfaceInspector,
                      )
                    else if (item.isTextLike || item.kind == MediaKind.pdf)
                      ContentThumb(item: item, thumbs: thumbs, dense: true)
                    else
                      KindArtwork(item: item),
                    Positioned.fill(
                      child: Container(
                        color: Colors.black.withValues(alpha: 0.0),
                        alignment: Alignment.center,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(color: const Color(0xCC0A0C0F), borderRadius: BorderRadius.circular(Radii.control)),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: const [
                              Icon(Icons.fullscreen, size: 13, color: Colors.white),
                              SizedBox(width: 5),
                              Text('打开预览', style: TextStyle(fontSize: 10, color: Colors.white)),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Text(item.name, style: Tx.h2.copyWith(fontSize: 13)),
          const SizedBox(height: 3),
          Text(item.dir.isEmpty ? '根目录' : item.dir, style: Tx.faint, maxLines: 2, overflow: TextOverflow.ellipsis),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _Action(
                  icon: fav ? Icons.star_rounded : Icons.star_border_rounded,
                  label: fav ? '已收藏' : '收藏',
                  active: fav,
                  onTap: () => lib.toggleFav(item),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: _Action(
                  icon: Icons.copy,
                  label: '路径',
                  onTap: () {
                    copyToClipboard(item.displayPath);
                    lib.toast('路径已复制');
                  },
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: MenuAnchor(
                  style: menuStyle(),
                  menuChildren: [
                    for (final m in lib.manualCollections)
                      MenuItemButton(
                        onPressed: () => lib.addToManualCollection(m.id, [item]),
                        child: Text(m.name, style: Tx.body2),
                      ),
                    MenuItemButton(
                      onPressed: () => _createCollection(context),
                      child: Text('新建手动集合…', style: Tx.body2.copyWith(color: Pal.accent2)),
                    ),
                  ],
                  builder: (context, controller, child) => _Action(
                    icon: Icons.playlist_add,
                    label: '集合',
                    onTap: () => controller.isOpen ? controller.close() : controller.open(),
                  ),
                ),
              ),
            ],
          ),

          const SizedBox(height: 10),
          _AttentionBlock(lib: lib, item: item),

          const SectionLabel('基本信息'),
          KvRow(k: '类型', v: '${item.kind.label} (.${item.ext})'),
          KvRow(k: 'MIME', v: item.mime, mono: true),
          KvRow(k: '大小', v: humanSize(item.size)),
          // 有 ExIF 就把"拍的"和"改的"分开写：两者不一致说明中间被导出/编辑过，
          // 这本身就是一条有用信息，而不是只留一个含糊的"时间"。
          if (item.shotAt != null)
            KvRow(k: '拍摄时间', v: fmtDateTime(item.shotAt!)),
          KvRow(k: '修改时间', v: fmtDateTime(item.modified)),
          if (item.camera != null && item.camera!.isNotEmpty)
            KvRow(k: '拍摄设备', v: item.camera!),
          KvRow(k: '所在文件夹', v: lib.sources.any((s) => s.id == item.sourceId)
              ? lib.sources.firstWhere((s) => s.id == item.sourceId).name
              : '—'),

          if (item.width != null)
            KvRow(k: '尺寸', v: '${item.width} × ${item.height}'),
          if (item.duration != null)
            KvRow(k: '时长', v: fmtDur(item.duration!)),
          // 音频的这些字段是索引侧解出来的，不是播放时才算：所以未播放、
          // 甚至文件在别的盘上，面板照样能读到码率与采样率。
          if (item.audio?.artist != null) KvRow(k: '艺人', v: item.audio!.artist!),
          if (item.audio?.album != null) KvRow(k: '专辑', v: item.audio!.album!),
          if (item.audio?.bitrateKbps != null) KvRow(k: '码率', v: '${item.audio!.bitrateKbps} kbps'),
          if (item.audio?.sampleRate != null)
            KvRow(k: '采样率', v: '${(item.audio!.sampleRate! / 1000).toStringAsFixed(1)} kHz'),
          if (item.audio?.channels != null)
            KvRow(k: '声道', v: '${item.audio!.channels} 声道'),
          if (item.audio?.loudness != null) KvRow(k: '响度', v: '${item.audio!.loudness} / 100'),
          if (item.pages != null)
            KvRow(k: '页数', v: '${item.pages} 页'),
          if (item.lineCount != null)
            KvRow(k: '行数', v: '${item.lineCount}'),
          if (item.language != null)
            KvRow(k: '语言', v: item.language!),
          if (item.signature != null)
            KvRow(k: '内容签名', v: item.signature!, mono: true),
          if (item.mismatch != null)
            Container(
              margin: const EdgeInsets.only(top: 6),
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
              decoration: BoxDecoration(
                color: const Color(0x14FFFFFF),
                borderRadius: BorderRadius.circular(Radii.control),
                border: Border.all(color: Pal.accentLine),
              ),
              child: Row(
                children: [
                  const Icon(Icons.report_gmailerrorred, size: 12, color: Pal.accent2),
                  const SizedBox(width: 6),
                  Expanded(child: Text(item.mismatch!, style: Tx.faint.copyWith(color: Pal.accent2, height: 1.5))),
                ],
              ),
            ),

          // 元数据放在基本信息之后：读的人先知道这是什么（类型/大小/时间），
          // 再决定要不要改。放在最上面等于把面板做成一个表单。
          MetaEditorPanel(key: ValueKey('meta:${item.id}'), lib: lib, item: item),

          const SectionLabel('文件能力'),
          Wrap(
            spacing: 5,
            runSpacing: 5,
            children: [
              for (final cap in Capability.values)
                Builder(builder: (context) {
                  final on = item.capabilities.contains(cap);
                  return Tooltip(
                    message: on ? '${cap.label}：已具备' : '${cap.label}：当前格式不支持或本次未生成',
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3.5),
                      decoration: BoxDecoration(
                        // 能力标签：具备 = 淡蓝填充，未具备 = 3% 白。都不描边，
                        // 一眼能数出"这张图有几项能力"，而不是被一圈圈线分散。
                        color: on ? const Color(0x168EC7FF) : const Color(0x08FFFFFF),
                        borderRadius: BorderRadius.circular(Radii.pill),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(cap.icon, size: 10, color: on ? const Color(0xFFBCD9F5) : Pal.text4),
                          const SizedBox(width: 4),
                          Text(cap.label, style: Tx.faint.copyWith(color: on ? const Color(0xFFBCD9F5) : Pal.text4)),
                        ],
                      ),
                    ),
                  );
                }),
            ],
          ),

          const SectionLabel('标签'),
          Builder(builder: (context) {
            final own = lib.tagsOf(item);
            final auto = lib.autoTags(item);
            if (own.isEmpty && auto.isEmpty) {
              return Text('还没有标签', style: Tx.faint);
            }
            return Wrap(
              spacing: 5,
              runSpacing: 5,
              children: [
                for (final tag in own)
                  // 点标签进入对应的标签集合，加标签与看集合是同一条动线。
                  GestureDetector(
                    onTap: () {
                      lib.recordCollectionOpen('tag:$tag');
                      lib.setPage('col:tag:$tag');
                    },
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(8, 3, 4, 3),
                      decoration: BoxDecoration(
                        color: const Color(0x0DFFFFFF),
                        borderRadius: BorderRadius.circular(Radii.pill),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(tag, style: Tx.faint.copyWith(color: Pal.text2)),
                          const SizedBox(width: 4),
                          GestureDetector(
                            onTap: () => lib.removeTag(item, tag),
                            child: const Icon(Icons.close, size: 9, color: Pal.text4),
                          ),
                        ],
                      ),
                    ),
                  ),
                for (final tag in auto)
                  GestureDetector(
                    onTap: () {
                      lib.recordCollectionOpen('tag:$tag');
                      lib.setPage('col:tag:$tag');
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: const Color(0x0D8EC7FF),
                        borderRadius: BorderRadius.circular(Radii.pill),
                      ),
                      child: Text('自动 · $tag', style: Tx.faint.copyWith(color: const Color(0xFFBCD9F5))),
                    ),
                  ),
              ],
            );
          }),
          const SizedBox(height: 8),
          _TagInput(lib: lib, item: item),

          const SectionLabel('归类建议'),
          Builder(builder: (context) {
            final classes = lib.classificationsOf(item);
            if (classes.isEmpty) {
              return Text(
                lib.autoClassify ? '暂时没有可靠结论。可以为它加一个标签，下次就能按标签归类。' : '自动分类已在设置中关闭。',
                style: Tx.faint.copyWith(height: 1.6),
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final c in classes)
                  Container(
                    margin: const EdgeInsets.only(bottom: 4),
                    padding: const EdgeInsets.fromLTRB(8, 5, 4, 5),
                    decoration: BoxDecoration(
                      color: const Color(0x08FFFFFF),
                      borderRadius: BorderRadius.circular(Radii.control),
                      border: Border.all(color: Pal.line),
                    ),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 52,
                          child: Text(c.dimensionLabel, style: Tx.faint.copyWith(color: Pal.text4)),
                        ),
                        Expanded(
                          child: Tooltip(
                            message: c.reason ?? '由规则推断',
                            child: Text(c.value, maxLines: 1, overflow: TextOverflow.ellipsis, style: Tx.faint.copyWith(color: Pal.text2)),
                          ),
                        ),
                        Text(
                          '自动',
                          style: Tx.faint.copyWith(fontSize: 10, color: Pal.text4),
                        ),
                        const SizedBox(width: 2),
                        GestureDetector(
                          onTap: () => lib.dismissClassification(item, c),
                          child: Tooltip(
                            message: '删除这条自动判断',
                            child: Padding(
                              padding: const EdgeInsets.all(2),
                              child: Icon(Icons.close, size: 10, color: Pal.text4, ),
                            ),
                          ),
                        ),
                        GestureDetector(
                          onTap: () => lib.confirmClassification(item, c),
                          child: Tooltip(
                            message: '固定为标签',
                            child: Padding(
                              padding: const EdgeInsets.all(2),
                              child: Icon(
                                lib.isClassificationConfirmed(item, c) ? Icons.push_pin : Icons.push_pin_outlined,
                                size: 10,
                                color: lib.isClassificationConfirmed(item, c) ? Pal.accent : Pal.text4,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                Text('归类由系统自动判断；点 ✕ 删除误判，点图钉把它固化成标签。', style: Tx.faint.copyWith(fontSize: 10, height: 1.5)),
              ],
            );
          }),

          const SectionLabel('关联内容'),
          _RelatedBlock(lib: lib, thumbs: thumbs, item: item, onOpen: onOpen),

          const SectionLabel('原始路径'),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(9),
            decoration: BoxDecoration(
              color: const Color(0x08FFFFFF),
              borderRadius: BorderRadius.circular(Radii.control),
              border: Border.all(color: Pal.line),
            ),
            child: Text(item.displayPath, style: Tx.mono.copyWith(fontSize: 10, color: Pal.text3)),
          ),
          const SizedBox(height: 8),
          Text(
            // 元数据已经可以写了，这句话必须跟着改：说"不会修改"是假话，
            // 而且会让人不敢用上面那一栏。改写的是文件本身，但只改元数据段，
            // 像素与内容不动，并且能撤销。
            'Mediary 不会移动或重命名这个文件。上面「元数据」那一栏会改写文件里的'
            '标签信息（拍摄时间、标题、关键词等），不改动像素内容，写入前会留一份'
            '快照，可以撤销。',
            style: Tx.faint.copyWith(height: 1.6),
          ),
        ],
      ),
    ));
  }

  Future<void> _createCollection(BuildContext context) async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: Pal.bg2,
        title: const Text('新建手动集合并加入', style: TextStyle(fontSize: 15, color: Pal.text)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          cursorColor: Pal.accent,
          style: Tx.body2.copyWith(color: Pal.text),
          decoration: InputDecoration(
            isDense: true,
            hintText: '集合名称',
            hintStyle: Tx.faint,
            filled: true,
            fillColor: Pal.bg1,
            contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(Radii.field),
              // 输入框是唯一保留常态描边的元素，但这里用「填充 + 无框」更像对话式输入。
              borderSide: BorderSide.none,
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('创建', style: TextStyle(color: Pal.accent))),
        ],
      ),
    );
    if (ok == true) {
      final name = ctrl.text.trim();
      final m = lib.createManualCollection(name.isEmpty ? '未命名集合' : name, seed: [item]);
      lib.toast('已加入「${m.name}」');
    }
    ctrl.dispose();
  }
}

class _Action extends StatelessWidget {
  const _Action({required this.icon, required this.label, this.onTap, this.active = false});
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return HoverBuilder(builder: (context, hover) {
      return GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: Motion.hoverOut,
          height: 30,
          decoration: BoxDecoration(
            // 按钮常态只是一个浅底，悬停加深一档；选中是琥珀浅面。全部无描边。
            color: active ? Pal.accentSoft : (hover ? const Color(0x14FFFFFF) : const Color(0x0AFFFFFF)),
            borderRadius: BorderRadius.circular(Radii.control),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 13, color: active ? Pal.accent2 : Pal.text3),
              const SizedBox(width: 5),
              Text(label, style: Tx.faint.copyWith(color: active ? Pal.accent2 : Pal.text2)),
            ],
          ),
        ),
      );
    });
  }
}

class _AttentionBlock extends StatelessWidget {
  const _AttentionBlock({required this.lib, required this.item});
  final Library lib;
  final MediaItem item;

  @override
  Widget build(BuildContext context) {
    final a = lib.attentionOf(item);
    final manual = lib.attentionOverrides[item.rel];
    final score = a.score;
    final barColor = score < kAttentionLow ? const Color(0xFFE8A05A) : Pal.accent;
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 9, 10, 9),
      decoration: BoxDecoration(
        // 信息面板里的分区块：靠比面板亮一档的填充浮起来，不画框。
        color: Pal.bg2,
        borderRadius: BorderRadius.circular(Radii.card),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.auto_awesome, size: 12.5, color: Pal.text4),
              const SizedBox(width: 6),
              Text('关注度', style: Tx.faint.copyWith(fontSize: 10)),
              const SizedBox(width: 6),
              Text('$score', style: Tx.body2.copyWith(color: score < kAttentionLow ? const Color(0xFFE8A05A) : Pal.accent2)),
              if (manual != null) ...[
                const SizedBox(width: 6),
                Text(manual == 'keep' ? '手动关注' : '手动不关注',
                    style: Tx.faint.copyWith(fontSize: 10, color: Pal.accent2)),
              ],
              const Spacer(),
              _AttnChip(
                label: '关注',
                active: manual == 'keep',
                icon: Icons.visibility_outlined,
                onTap: () => lib.setAttentionOverride(item, manual == 'keep' ? null : 'keep'),
              ),
              const SizedBox(width: 5),
              _AttnChip(
                label: '不关注',
                active: manual == 'mute',
                icon: Icons.visibility_off_outlined,
                onTap: () => lib.setAttentionOverride(item, manual == 'mute' ? null : 'mute'),
              ),
            ],
          ),
          const SizedBox(height: 7),
          ClipRRect(
            borderRadius: BorderRadius.circular(Radii.dot),
            child: LinearProgressIndicator(
              value: score / 100,
              minHeight: 3,
              backgroundColor: Pal.bg4,
              valueColor: AlwaysStoppedAnimation(barColor),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            a.reasons.isEmpty ? '没有明显的高低信号，按普通文件处理。' : a.reasons.join(' · '),
            style: Tx.faint.copyWith(fontSize: 10, height: 1.5),
          ),
          if (score < kAttentionLow && lib.attentionCutHere > 0)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text('低于本视图阈值 ${lib.attentionCutHere}，在这里被隐藏（可开「显示隐藏」找回）',
                  style: Tx.faint.copyWith(fontSize: 10, color: const Color(0xFFE8A05A))),
            ),
        ],
      ),
    );
  }
}

class _AttnChip extends StatelessWidget {
  const _AttnChip({required this.label, required this.icon, required this.active, required this.onTap});
  final String label;
  final IconData icon;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 24,
        padding: const EdgeInsets.symmetric(horizontal: 7),
        decoration: BoxDecoration(
          // 未选中不画边：一排关注度按钮各自戴一条 1px，整块面板会读成表格。
          color: active ? Pal.accentSoft : Colors.transparent,
          borderRadius: BorderRadius.circular(Radii.control),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 11, color: active ? Pal.accent2 : Pal.text3),
            const SizedBox(width: 4),
            Text(label, style: Tx.faint.copyWith(fontSize: 10, color: active ? Pal.accent2 : Pal.text3)),
          ],
        ),
      ),
    );
  }
}

class _TagInput extends StatefulWidget {
  const _TagInput({required this.lib, required this.item});
  final Library lib;
  final MediaItem item;

  @override
  State<_TagInput> createState() => _TagInputState();
}

class _TagInputState extends State<_TagInput> {
  final controller = TextEditingController();
  bool _focus = false;

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  void _submit() {
    final value = controller.text.trim();
    if (value.isEmpty) return;
    widget.lib.addTag(widget.item, value);
    // 加标签 = 入标签集合：给用户即时反馈这条整合链路已经生效。
    widget.lib.toast('已打标签「$value」 · 已加入标签集合 #$value');
    controller.clear();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 27,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: Pal.bg2,
        borderRadius: BorderRadius.circular(Radii.control),
        border: Border.all(color: _focus ? Pal.accentLine : Pal.line),
      ),
      child: Row(
        children: [
          Icon(Icons.tag, size: 11, color: Pal.text4),
          const SizedBox(width: 5),
          Expanded(
            child: TextField(
              controller: controller,
              style: Tx.faint.copyWith(color: Pal.text2),
              cursorColor: Pal.accent,
              decoration: const InputDecoration(
                isDense: true,
                border: InputBorder.none,
                hintText: '添加标签，回车确认',
                hintStyle: TextStyle(fontSize: 10, color: Pal.text4),
              ),
              onSubmitted: (_) => _submit(),
              onTap: () => setState(() => _focus = true),
              onTapOutside: (_) => setState(() => _focus = false),
            ),
          ),
          GestureDetector(
            onTap: _submit,
            child: const Icon(Icons.add, size: 13, color: Pal.text3),
          ),
        ],
      ),
    );
  }
}

class _RelatedBlock extends StatelessWidget {
  const _RelatedBlock({required this.lib, required this.thumbs, required this.item, required this.onOpen});
  final Library lib;
  final ThumbEngine thumbs;
  final MediaItem item;
  final void Function(MediaItem) onOpen;

  @override
  Widget build(BuildContext context) {
    final sameDir = lib.items.where((i) => i.id != item.id && i.dir == item.dir).take(3).toList();
    final clusters = lib.similarClustersCached().where((c) => c.items.any((e) => e.rel == item.rel)).toList();
    final similar = <MediaItem>[];
    for (final c in clusters) {
      for (final i in c.items) {
        if (i.rel != item.rel && similar.length < 3) similar.add(i);
      }
    }
    final cols = lib.buildCollections().where((v) => v.items.any((e) => e.rel == item.rel)).take(3).toList();

    if (sameDir.isEmpty && similar.isEmpty && cols.isEmpty) {
      return Text('还没有同目录或相似的内容。', style: Tx.faint);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (cols.isNotEmpty) ...[
          Text('所属集合', style: Tx.faint.copyWith(color: Pal.text4)),
          const SizedBox(height: 4),
          for (final v in cols)
            CollectionChip(
              name: v.collection.name,
              count: v.count,
              onTap: () {
                lib.recordCollectionOpen(v.collection.id);
                lib.setPage('col:${v.collection.id}');
              },
            ),
          const SizedBox(height: 4),
        ],
        if (sameDir.isNotEmpty) ...[
          Text('同目录', style: Tx.faint.copyWith(color: Pal.text4)),
          const SizedBox(height: 3),
          for (final i in sameDir) _RelatedRow(lib: lib, thumbs: thumbs, item: i),
        ],
        if (similar.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            clusters.isEmpty ? '相似内容' : '相似 · ${clusters.first.reason}',
            style: Tx.faint.copyWith(color: Pal.text4),
          ),
          const SizedBox(height: 3),
          for (final i in similar) _RelatedRow(lib: lib, thumbs: thumbs, item: i),
        ],
      ],
    );
  }
}

class _RelatedRow extends StatelessWidget {
  const _RelatedRow({required this.lib, required this.thumbs, required this.item});
  final Library lib;
  final ThumbEngine thumbs;
  final MediaItem item;

  @override
  Widget build(BuildContext context) {
    return HoverBuilder(builder: (context, hover) {
      return GestureDetector(
        // 点关联条目 = 把视线挪到它身上，不是打开预览：面板切成它的详情，
        // 顶部出现返回条可以退回上一个文件。
        onTap: () => lib.inspectorJumpTo(item),
        child: Container(
          margin: const EdgeInsets.only(bottom: 3),
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: hover ? const Color(0x08FFFFFF) : Colors.transparent,
            borderRadius: BorderRadius.circular(Radii.control),
          ),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(Radii.chip),
                child: SizedBox(
                  width: 34,
                  height: 26,
                  child: item.hasFrameThumb || item.isTextLike || item.kind == MediaKind.pdf
                      ? ContentThumb(item: item, thumbs: thumbs, dense: true)
                      : KindArtwork(item: item, compact: true),
                ),
              ),
              const SizedBox(width: 7),
              Expanded(child: Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: Tx.faint.copyWith(color: Pal.text2))),
              const Icon(Icons.chevron_right, size: 11, color: Pal.text4),
            ],
          ),
        ),
      );
    });
  }
}
