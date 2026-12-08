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
    required this.loaded,
    required this.loading,
  });
  final Library lib;
  final ThumbEngine thumbs;
  final int count;
  final int loaded;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    // 计数每秒都在变，等宽数字保证「显示 120 / 已匹配 8000」→「显示 360」时
    // 文字不会左右挪动，眼睛不必重新找位置。
    final numStyle = Tx.faint.copyWith(
        fontSize: 10, fontFeatures: const [FontFeature.tabularFigures()]);
    return Container(
      height: 28,
      padding: const EdgeInsets.symmetric(horizontal: 22),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: Pal.line)),
        color: Color(0x04FFFFFF),
      ),
      child: Row(
        children: [
          if (lib.scanning) ...[
            Container(
              width: 5,
              height: 5,
              decoration: const BoxDecoration(color: Pal.accent, shape: BoxShape.circle),
            ),
            const SizedBox(width: 6),
            Text(lib.scanNote.isEmpty ? '正在索引…' : lib.scanNote, style: Tx.faint.copyWith(color: Pal.accent2)),
            const SizedBox(width: 14),
          ],
          if (lib.isFileStream) ...[
            Text(
              // 始终写清「显示」只是已展开的那部分，别把匹配总数当已渲染数。
              // 整理中且还没有任何结果时，数字写 `—` 而不是 `0`：0 是结论，
              // 「还不知道」是另一回事，用户不该被一个结论骗一次。
              //
              // 时间轴没有「已展开多少」这个概念——它的范围由年月选择器决定，
              // 一次取一个月/一天。这里再写「显示 120」就是在暗示还能往下加载。
              lib.view == LibraryView.timeline
                  ? '${loading ? '整理中 · ' : ''}已匹配 ${loading && count == 0 ? '—' : '$count'}'
                  : '${loading ? '整理中 · ' : ''}显示 $loaded / 已匹配 ${loading && count == 0 ? '—' : '$count'}',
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
              width: 5,
              height: 5,
              decoration: BoxDecoration(
                color: lib.localScanning ? Pal.accent : const Color(0xFF6FD08C),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 5),
            Text('本机 ${lib.localTotal}', style: numStyle),
            const SizedBox(width: 14),
          ],
          Text('预览就绪 ${lib.thumbnailReadyCount} · 暂不可用 ${lib.unavailableCount}', style: numStyle),
          // 拖滚动条大跨度跳位：卡片此刻退成轻量块，用户看到的是「空」。
          // 说一句「正在取」，把「空」和「没有内容」分开。
          if (ThumbEngine.scrubbing) ...[
            const SizedBox(width: 14),
            Text('正在取这个位置的内容', style: numStyle.copyWith(color: Pal.text4)),
          ],
          const Spacer(),
          Text('空格预览 · ←→ 切换 · / 搜索 · F 收藏', style: Tx.faint.copyWith(fontSize: 10, color: Pal.text4)),
        ],
      ),
    );
  }
}
