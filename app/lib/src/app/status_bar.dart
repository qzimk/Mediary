// MED-IARY CONTRACT
// 职责：底栏：显示/匹配/扫描进度
// 边界：仅维护当前 part 分片，不改成独立 library，不新增跨层或循环依赖。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 底栏：显示/匹配/扫描进度
///
/// part：与宿主同处一个 library，私有成员照旧可见，拆分不改调用点。
part of '../../main.dart';

class StatusBar extends StatelessWidget {
  const StatusBar({
    super.key,
    required this.lib,
    required this.thumbs,
    required this.count,
    required this.loading,
  });
  final Library lib;
  final ThumbEngine thumbs;
  final int count;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    return buildSpan('statusbar', () => _build(context));
  }

  Widget _build(BuildContext context) {
    // 计数每秒都在变，等宽数字避免匹配数和本机总数把底栏文字推来推去。
    final numStyle = Tx.faint.copyWith(
        fontSize: kStatusBarFontSize,
        height: kStatusBarLineHeight,
        fontFeatures: const [FontFeature.tabularFigures()]);
    return Container(
      height: statusBarHeightOf(context),
      // 左右 20 与页面 gutter 同宽：底栏第一行字和上面一列的卡片左缘对齐。
      padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: Pal.line)),
        color: Pal.veilFaint,
      ),
      child: Row(
        children: [
          if (lib.scanning) ...[
            Container(
              width: 5,
              height: 5,
              decoration:
                  BoxDecoration(color: Pal.accent, shape: BoxShape.circle),
            ),
            const SizedBox(width: 6),
            Text(lib.scanNote.isEmpty ? '正在索引…' : lib.scanNote,
                style: Tx.faint.copyWith(color: Pal.accent2)),
            const SizedBox(width: 14),
          ],
          if (lib.isFileStream) ...[
            Text(
              // 全量本地索引只按视口实体化，不再把前缀条数伪装成「显示」。
              // 整理中且还没有任何结果时数字写 `—`，避免把未知说成 0。
              // 时间轴仍按年月限定范围，不显示「视口加载」这个额外口径。
              lib.view == LibraryView.timeline
                  ? '${loading ? '整理中 · ' : ''}已匹配 ${loading && count == 0 ? '—' : '$count'}'
                  : '${loading ? '整理中 · ' : ''}已匹配 ${loading && count == 0 ? '—' : '$count'}',
              style: numStyle,
            ),
            // 不关注目录的条数：不减少任何数字，只把「其中多少项排在末尾」
            // 说破。用户随时能确认自己没有在看一个被裁剪过的库。
            if (lib.mutedInView > 0) ...[
              const SizedBox(width: 8),
              GestureDetector(
                onTap: lib.toggleMuteSink,
                child: Text(
                  '· 其中 ${lib.mutedInView} 项在不关注目录',
                  style: numStyle.copyWith(color: Pal.text4),
                ),
              ),
            ],
            const SizedBox(width: 14),
          ],
          if (lib.localOnline) ...[
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                // 「已连接」实心 / 「扫描中」空心加环：无相下光靠灰阶换色，
                // 两种状态在小圆点上分不出来，形状必须一起变。
                color: lib.localScanning ? Colors.transparent : Pal.ok,
                shape: BoxShape.circle,
                border: lib.localScanning
                    ? Border.all(color: Pal.ok, width: Strokes.hairline)
                    : null,
              ),
            ),
            const SizedBox(width: 5),
            Text('本机 ${lib.localTotal}', style: numStyle),
            const SizedBox(width: 14),
          ],
          if (lib.resourceTight) ...[
            Text('当前系统资源占用紧张', style: numStyle.copyWith(color: Pal.accent2)),
            const SizedBox(width: 14),
          ],
          Text(
              '缩略图已就绪 ${lib.thumbnailReadyCount} · 暂不可用 ${lib.unavailableCount}',
              style: numStyle),
          // 拖滚动条大跨度跳位：卡片此刻退成轻量块，用户看到的是「空」。
          // 说一句「正在取」，把「空」和「没有内容」分开。
          if (ThumbEngine.scrubbing) ...[
            const SizedBox(width: 14),
            Text('正在取这个位置的内容', style: numStyle.copyWith(color: Pal.text4)),
          ],
          const Spacer(),
          const InfoDot(text: '空格 打开 · ← → 切换 · / 搜索 · F 收藏'),
        ],
      ),
    );
  }
}
