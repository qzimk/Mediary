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

/// 通用前瞻规格（0.4→0.5 三件共用，云存储 0.4 先行同口径）：
/// 徽标生命周期、收益先行、进度诚实、数据去向讲清、提醒真持久化、
/// 可关闭记住、兴趣本地计数不假装上报。
class FeaturePreviewSpec {
  const FeaturePreviewSpec({
    required this.id,
    required this.title,
    required this.badge,
    required this.benefit,
    required this.progress,
    required this.dataNote,
    required this.remindVersion,
  });
  final String id;
  final String title;
  final String badge;
  final String benefit;
  final String progress;
  final String dataNote;
  final String remindVersion;

  bool get remind => lsGet('mediary.preview.$id.remind') == '1';
  bool get dismissed => lsGet('mediary.preview.$id.dismissed') == '1';
  int get clicks =>
      int.tryParse(lsGet('mediary.preview.$id.clicks') ?? '') ?? 0;
}

const aiLinkPreview = FeaturePreviewSpec(
  id: 'ai-link',
  title: 'AI 快捷输入',
  badge: '0.5 即将接入',
  benefit: '在「关联」里一句话让 AI 帮你整理这个文件：生成标签、'
      '找相似、写备注，快捷输入不用跳出影幕。',
  progress: '进度：关联分析（相似依据/推荐标签）已就位，AI 联动'
      '计划在 0.4→0.5 接入。现阶段只有本地服务：AI 由你自己接'
      '（自备 key，本地保存），请求从你的机器直达模型服务；'
      '之后也可能提供中转免接，届时数据去向会先讲清、由你选。',
  dataNote: '本地优先不变：接入时先讲清哪些内容会发给模型、哪些只留本机，'
      '不确认不发送；索引仍只存在本机，key 不嵌安装包。启用前有一道阻挡层：默认关，你看清数据去向与后果、同意协议后才启用，可随时关。',
  remindVersion: '0.5',
);

const recommendPreview = FeaturePreviewSpec(
  id: 'recommend',
  title: '推荐',
  badge: '0.5 即将接入',
  benefit: '联网推荐少数几个与当前文件强相关的公开资源——看一张照片，'
      '顺手发现同题材的好图、好音乐、好书，不刷信息流。',
  progress: '进度：公开资源库协议已逐源查清。首版源组合：图片 '
      'Wikimedia Commons + Openverse（免 key）、音乐 ccMixter、'
      '书 Project Gutenberg + Open Library，首版只用免 key 源。'
      '现阶段只有本地服务：需要 key 的源由你自己接（自备 key，'
      '本地保存），key 不嵌安装包；之后也可能走中转免接，'
      '让大众开箱可用，届时数据去向会先讲清、由你选。',
  dataNote: '每张推荐卡带作者署名与许可链接回链原站；只收自由许可'
      '（CC0/BY/BY-SA 与公有领域）。点赞/点踩只记在本机，'
      '用来学你的喜好、筛掉低质资源，不上报。联网推荐启用前有一道阻挡层：默认关，你看清数据去向与后果、同意协议后才启用，可随时关。',
  remindVersion: '0.5',
);

const aiSearchPreview = FeaturePreviewSpec(
  id: 'ai-search',
  title: 'AI 搜索',
  badge: '0.5 即将接入',
  benefit: '用一句话搜你的库：「去年海边拍的竖图」「慢节奏的钢琴曲」，'
      '不用记文件名和筛选语法。',
  progress: '进度：现有搜索（名字/尺寸/时长/艺人等语法）照常可用，'
      'AI 搜索计划随 AI 接入在 0.4→0.5 上线。现阶段只有本地'
      '服务：AI 由你自己接（自备 key，本地保存）；之后也可能'
      '提供中转免接，届时数据去向会先讲清、由你选。',
  dataNote: '本地优先不变：接入时先讲清查询与索引摘要的去向，'
      '不确认不联网；key 不嵌安装包，普通搜索永远离线可用。启用前有一道阻挡层：默认关，你看清数据去向与后果、同意协议后才启用，可随时关。',
  remindVersion: '0.5',
);

Future<void> showFeaturePreviewDialog(
    BuildContext context, FeaturePreviewSpec spec) {
  lsSet('mediary.preview.${spec.id}.clicks', '${spec.clicks + 1}');
  return showDialog<void>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        backgroundColor: Pal.bg2,
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(spec.title,
                style: TextStyle(fontSize: 15, color: Pal.text)),
            const SizedBox(width: Insets.inline),
            PreviewBadge(label: spec.badge),
          ],
        ),
        content: SizedBox(
          width: (MediaQuery.sizeOf(context).width - 96).clamp(280.0, 440.0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(spec.benefit, style: Tx.body),
              const SizedBox(height: 10),
              Text(spec.progress, style: Tx.body2),
              const SizedBox(height: 10),
              Text(spec.dataNote, style: Tx.body2),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(child: Text('上线时提醒我', style: Tx.body2)),
                  GestureDetector(
                    onTap: () {
                      lsSet('mediary.preview.${spec.id}.remind',
                          spec.remind ? '0' : '1');
                      setState(() {});
                    },
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      width: 38,
                      height: 21,
                      padding: const EdgeInsets.all(2),
                      decoration: BoxDecoration(
                        color: spec.remind ? Pal.accent : Pal.line,
                        borderRadius: BorderRadius.circular(Radii.pill),
                      ),
                      child: Align(
                        alignment: spec.remind
                            ? Alignment.centerRight
                            : Alignment.centerLeft,
                        child: Container(
                          width: 16,
                          height: 16,
                          decoration: BoxDecoration(
                            color: spec.remind ? Pal.onAccent : Pal.text4,
                            shape: BoxShape.circle,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                  '提醒只记在这台机器上：${spec.remindVersion} 打开应用时提示一次，不联网上报。',
                  style: Tx.faint),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              lsSet('mediary.preview.${spec.id}.dismissed', '1');
              Navigator.pop(context);
            },
            child: const Text('不再提示'),
          ),
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('知道了')),
        ],
      ),
    ),
  );
}

/// 前瞻行：相关位置显式入口，可点详情、可关闭且记住。
class FeaturePreviewRow extends StatefulWidget {
  const FeaturePreviewRow({
    super.key,
    required this.spec,
    required this.icon,
    required this.label,
  });
  final FeaturePreviewSpec spec;
  final IconData icon;
  final String label;

  @override
  State<FeaturePreviewRow> createState() => _FeaturePreviewRowState();
}

class _FeaturePreviewRowState extends State<FeaturePreviewRow> {
  @override
  Widget build(BuildContext context) {
    if (widget.spec.dismissed) return const SizedBox.shrink();
    return InkWell(
      onTap: () async {
        await showFeaturePreviewDialog(context, widget.spec);
        if (mounted) setState(() {});
      },
      borderRadius: BorderRadius.circular(Radii.control),
      hoverColor: Pal.veilHover,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        child: Row(
          children: [
            Icon(widget.icon, size: 15, color: Pal.text3),
            const SizedBox(width: 8),
            Expanded(
              child: Text(widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: Pal.text2)),
            ),
            const SizedBox(width: 8),
            PreviewBadge(label: widget.spec.badge),
            const SizedBox(width: 4),
            IconButton(
              icon: Icon(Icons.close, size: 14, color: Pal.text4),
              tooltip: '不再提示',
              visualDensity: VisualDensity.compact,
              onPressed: () {
                lsSet('mediary.preview.${widget.spec.id}.dismissed', '1');
                setState(() {});
              },
            ),
          ],
        ),
      ),
    );
  }
}

