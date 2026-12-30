/// 版本前瞻入口（docs/设计系统.md「版本前瞻」节）。
///
/// 前瞻不是死控件：入口可点，点开讲清做什么、到哪一步、预计哪个版本；
/// 提醒开关真持久化，功能上线版本打开应用时提醒一次；兴趣只本地计数，
/// 无遥测不假装上报。
library;

import 'package:flutter/material.dart';

import '../design/palette.dart';
import '../design/tokens.dart';
import '../plat/dom.dart';
import '../theme.dart';

const _remindKey = 'mediary.preview.cloud.remind';
const _dismissKey = 'mediary.preview.cloud.dismissed';
const _clickKey = 'mediary.preview.cloud.clicks';

bool get cloudPreviewRemind => lsGet(_remindKey) == '1';
bool get cloudPreviewDismissed => lsGet(_dismissKey) == '1';
int get cloudPreviewClicks => int.tryParse(lsGet(_clickKey) ?? '') ?? 0;

/// 生命周期徽标：文字+描边双信号，不只靠颜色（无障碍）。
class PreviewBadge extends StatelessWidget {
  const PreviewBadge({super.key, this.label = '0.4 即将接入'});
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: Pal.accentSoft,
        border: Border.all(color: Pal.accentLine),
        borderRadius: BorderRadius.circular(Radii.pill),
      ),
      child: Text(label,
          maxLines: 1,
          style: Tx.faint.copyWith(fontSize: 10, color: Pal.text2)),
    );
  }
}

/// 云存储前瞻详情。收益先行、数据去向讲清、版本锚点诚实（0.4，不给日期）。
Future<void> showCloudPreviewDialog(BuildContext context,
    {String? kindLabel}) {
  lsSet(_clickKey, '${cloudPreviewClicks + 1}');
  return showDialog<void>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        backgroundColor: Pal.bg2,
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(kindLabel == null ? '云存储' : '$kindLabel',
                style: TextStyle(fontSize: 15, color: Pal.text)),
            const SizedBox(width: Insets.inline),
            const PreviewBadge(),
          ],
        ),
        content: SizedBox(
          width: (MediaQuery.sizeOf(context).width - 96).clamp(280.0, 420.0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('网盘、云盘、NAS 里的照片和视频，也能进同一个库——'
                  '不用先下载到本机再整理。', style: Tx.body),
              const SizedBox(height: 10),
              Text('进度：存储源模型已就位（入口就是你现在看到的这一行），'
                  '连接与索引计划在 0.4 接入，首选哪家还没定。', style: Tx.body2),
              const SizedBox(height: 10),
              Text('本地优先不变：索引仍只存在本机，文件留在你的云盘里，'
                  'Mediary 不经手、不上传你的文件。', style: Tx.body2),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: Text('上线时提醒我', style: Tx.body2),
                  ),
                  GestureDetector(
                    onTap: () {
                      lsSet(_remindKey, cloudPreviewRemind ? '0' : '1');
                      setState(() {});
                    },
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      width: 38,
                      height: 21,
                      padding: const EdgeInsets.all(2),
                      decoration: BoxDecoration(
                        color: cloudPreviewRemind ? Pal.accent : Pal.line,
                        borderRadius: BorderRadius.circular(Radii.pill),
                      ),
                      child: Align(
                        alignment: cloudPreviewRemind
                            ? Alignment.centerRight
                            : Alignment.centerLeft,
                        child: Container(
                          width: 16,
                          height: 16,
                          decoration: BoxDecoration(
                            color: cloudPreviewRemind
                                ? Pal.onAccent
                                : Pal.text4,
                            shape: BoxShape.circle,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text('提醒只记在这台机器上：0.4 打开应用时提示一次，不联网上报。',
                  style: Tx.faint),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('知道了')),
        ],
      ),
    ),
  );
}

/// 设置「存储与索引」里的前瞻行：相关位置、可关闭且记住。
/// 关掉后只剩添加存储源弹窗与左栏的被动入口，不再主动出现。
class CloudPreviewRow extends StatefulWidget {
  const CloudPreviewRow({super.key});

  @override
  State<CloudPreviewRow> createState() => _CloudPreviewRowState();
}

class _CloudPreviewRowState extends State<CloudPreviewRow> {
  @override
  Widget build(BuildContext context) {
    if (cloudPreviewDismissed) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: InkWell(
        onTap: () => showCloudPreviewDialog(context),
        borderRadius: BorderRadius.circular(Radii.control),
        hoverColor: Pal.veilHover,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          child: Row(
            children: [
              Icon(Icons.cloud_outlined, size: 15, color: Pal.text3),
              const SizedBox(width: 8),
              Expanded(
                child: Text('网盘里的照片也能进同一个库',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: Pal.text2)),
              ),
              const SizedBox(width: 8),
              const PreviewBadge(),
              const SizedBox(width: 4),
              IconButton(
                icon: Icon(Icons.close, size: 14, color: Pal.text4),
                tooltip: '不再提示',
                visualDensity: VisualDensity.compact,
                onPressed: () {
                  lsSet(_dismissKey, '1');
                  setState(() {});
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}
