// MED-IARY CONTRACT
// 职责：维护 settings.dart 已声明的公开接口及其现有单一职责。
// 边界：构建层只装配与呈现；重活进调度器/isolate，监听与控制器随生命周期释放。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

import 'dart:async';

import 'package:flutter/material.dart';

import '../audio_quality.dart';
import '../library.dart';
import '../core/library/storage_source.dart';
import '../design/palette.dart';
import '../design/theme_controller.dart';
import '../design/tokens.dart';
import '../imps/local_service.dart';
import '../meta/task_source.dart';
import '../models.dart';
import '../plat/perms.dart';
import '../theme.dart';
import '../thumbs.dart';
import 'common.dart';
import 'feature_preview.dart';
import 'scroll_memory.dart';

/// 存储源按载体类型取图标。
IconData _storageIcon(StorageSourceKind kind) => switch (kind) {
      StorageSourceKind.localDisk => Icons.storage_rounded,
      StorageSourceKind.removable => Icons.usb,
      StorageSourceKind.networkShare => Icons.cloud_queue,
      StorageSourceKind.virtualDisk => Icons.cloud_done_outlined,
      StorageSourceKind.nas => Icons.dns_outlined,
      StorageSourceKind.iCloud ||
      StorageSourceKind.cloudDrive ||
      StorageSourceKind.objectBucket ||
      StorageSourceKind.s3 ||
      StorageSourceKind.ftp ||
        StorageSourceKind.webdav =>
        Icons.cloud_outlined,
    };

/// Settings (PRD 2.1 §8): indexing, presentation, automation and privacy are
/// separate groups; users control outcomes, not engine internals.
class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.lib, required this.thumbs});
  final Library lib;
  final ThumbEngine thumbs;

  @override
  Widget build(BuildContext context) {
    // 设置页滚动条与其它区域同一套：ScrollMemory 的滑轨+位置线。
    return ScrollMemory(
      lib: lib,
      progressive: false,
      builder: (context, controller) => ListView(
        controller: controller,
        padding: const EdgeInsets.fromLTRB(
            Insets.xl, Insets.lg, Insets.xl, Insets.x6l),
        // 设置页不虚拟化：只有几十组，全部布局后 maxScrollExtent 是真值，
        // 滚动条高度稳定。虚拟化时总高靠估算，滚动中估算抖动会让
        // 滑块高度忽长忽短（2026-12-28 实测），设置页元素偶尔增减，
        // 不值得为省首屏构建换来不稳定的滚动条。
        // 2400 足够覆盖全页总高量级保滑块稳定，又不把整页栅格成一张巨图
        // 拖着滚（100000 时滚轮每帧重栅整页，实测卡）。分组另有 RepaintBoundary。
        scrollCacheExtent: const ScrollCacheExtent.pixels(2400),
        children: [
          // 存储与索引只一块：服务、存储源、读取权限、自动排除是同一条链
          // （接上源→能读→扫描→排除），拆三组只会命名重复、来回找。
          _Group(
            title: '存储与索引',
            info: '桌面端由后台索引服务静默读取磁盘，索引只存在本机。'
                '存储源 = 存储空间的逻辑分隔单位：本机磁盘、U 盘、映射网络盘各自是一个，'
                '同一台机器可以同时接多个；移出存储源只影响显示，不删除磁盘上的文件。',
            children: [
              const _Subhead('索引服务', first: true),
              _Row(
                icon: lib.localOnline ? Icons.bolt : Icons.bolt_outlined,
                title: lib.localOnline ? '本机索引已连接' : '本机索引未连接',
                subtitle: lib.localOnline
                    ? '${lib.driveLoadNote.isNotEmpty ? lib.driveLoadNote : lib.localNote.isEmpty ? '等待索引…' : lib.localNote}${lib.localTotal > 0 ? ' · 已载入 ${lib.localLoaded} 个' : ''}'
                        '${lib.localTotal > lib.localLoaded ? '（搜索可覆盖全部）' : ''}'
                    : '启动 Mediary 时若扫描服务未运行，可点右侧按钮重试；也可以继续用下方的「添加存储源」。',
                trailing: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (lib.localOnline) ...[
                      // 重扫不在连接行：每盘行已有「只扫此盘」，这里再放
                      // 一个写死目标盘的按钮只会让人分不清扫的是哪盘。
                      _Button(
                          label: lib.driveLoadBusy ? '载入中…' : '载入驱动器',
                          onTap: lib.driveLoadBusy
                              ? null
                              : () => _pickDrives(context)),
                      _RestartServiceButton(lib: lib),
                      _Button(label: '断开', onTap: () => lib.detachLocal()),
                    ] else ...[
                      _RestartServiceButton(lib: lib),
                      _Button(
                          label: '连接',
                          onTap: () async {
                            await lib.connectLocal(announce: true);
                            lib.toast(lib.localOnline
                                ? '本机索引已连接'
                                : '连接失败：未检测到索引服务');
                          }),
                    ],
                  ],
                ),
              ),
              const _Subhead('存储源与读取权限'),
              // 五个全局按钮同一行：查看说明/重新检查在 _PermSection 内，
              // 下面三个经 extraActions 并进同一 Wrap，不再各占一行。
              _PermSection(lib: lib, extraActions: [
                _Button(
                    label: '添加存储源',
                    onTap: () => lib.requestAddStorageSource()),
                _Button(label: '载入示例库', onTap: () => lib.loadDemo()),
                _Button(
                  label: '清空索引',
                  danger: true,
                  onTap: () => _confirmClear(context),
                ),
              ]),
              const SizedBox(height: 10),
              _Row(
                icon: Icons.straighten,
                title: '总占用',
                subtitle:
                    '${lib.items.length} 个文件 · ${humanSize(lib.totalBytes)}',
                trailing:
                    Text('${lib.thumbnailReadyCount} 个缩略图已就绪', style: Tx.faint),
              ),
              const CloudPreviewRow(),
              const _Subhead('自动排除的目录'),
              const _AutoExcludeSection(),
            ],
          ),
          // 展示与外观同属「长什么样」：配色、比例、裁剪、布局一块看完，
          // 不再拆两组隔着音质/文件类型来回找。
          _Group(
            title: '外观与展示',
            info: '四套配色 = 深/浅 × 常规/高对比，全部黑白灰（不带色相），语义靠明度、'
                '图标形状和文字区分。高对比档的正文对比度 ≥4.5:1、非文本 ≥3:1。'
                '「跟随系统」不是第五套：系统是浅色就用浅色；系统开了高对比，就优先用高对比。',
            children: [
              const _Subhead('配色', first: true),
              const _ThemeRow(),
              const _Subhead('界面与布局'),
              _ChoiceRow<double>(
                title: '界面比例',
                info: '整界面倍率，叠在系统显示缩放之上：小 100% 是默认，'
                    '中 140% 字和按钮明显变大，大 175% 为老年（视觉）友好；'
                    '大档下窄窗口会收起右栏，先保字和主区可读。'
                    '视图密度（工具栏）只管一屏铺多少，不改界面大小。',
                value: lib.uiScale,
                options: {1.0: '小 100%', 1.4: '中 140%', 1.75: '大 175%'},
                onChanged: lib.setUiScale,
              ),
              _ChoiceRow<CropMode>(
                title: '图片裁剪',
                info: '原图比例会保留完整画面；智能裁剪按主体区域截取；填充会裁掉边缘。',
                value: lib.cropMode,
                options: const {
                  CropMode.original: '原图比例',
                  CropMode.smart: '智能裁剪',
                  CropMode.fill: '填充',
                },
                onChanged: lib.setCropMode,
              ),
              _Row(
                icon: Icons.view_column,
                title: '默认布局',
                trailing: Wrap(
                  spacing: 6,
                  children: [
                    for (final v in LibraryView.values)
                      _TinyChip(
                        label: switch (v) {
                          LibraryView.waterfall => '列宽瀑布流',
                          LibraryView.masonry => '行式瀑布流',
                          LibraryView.grid => '网格',
                          LibraryView.timeline => '时间轴',
                          LibraryView.list => '列表',
                          LibraryView.table => '表格',
                        },
                        active: lib.view == v,
                        onTap: () => lib.setView(v),
                      ),
                  ],
                ),
              ),
            ],
          ),
          const _AudioQualityGroup(),
          _Group(
            title: '文件类型',
            info: '全局设置：这里的开关对所有页面、集合、搜索和计数同时生效，不只是当前这一页。'
                '字符流文件（Markdown、纯文本、日志、字幕）统一归在「文本」一类，与网页类型一起默认隐藏这类几乎没有展示意义的类型；'
                '文件仍在索引里，点扩展名可逐个开关。源码、配置、压缩包、字体等不进入收纳范围。',
            children: [
              for (final g in kCollectedKindGroups)
                _TypeRow(
                  kind: g.kind,
                  exts: g.exts,
                  isShown: lib.isTypeShown,
                  onToggle: lib.toggleTypeVisibility,
                ),
              _Row(
                icon: Icons.tune,
                title: '快捷操作',
                subtitle:
                    '当前展示 ${kCollectedKindGroups.fold<int>(0, (n, g) => n + g.exts.where(lib.isTypeShown).length)} 种扩展名，隐藏 ${lib.hiddenTypes.length} 种。',
                trailing: Wrap(
                  spacing: 6,
                  children: [
                    _Button(label: '全部显示', onTap: lib.showAllTypes),
                    _Button(label: '恢复默认隐藏', onTap: lib.resetTypeVisibility),
                  ],
                ),
              ),
            ],
          ),
          _MuteGroup(lib: lib),
          _Group(
            title: '首页与自动化',
            info: '自动判断会随文件变化更新；你手动修正过的结果会优先保留，随时可以关掉。'
                '首页模块排的是自动生成的结果：关掉偏好学习，「与上次相关」不再生成；'
                '关掉自动分类，「待整理」不再生成——模块开关只管显不显示，不管有没有内容。',
            children: [
              // 左右结构：左「自动生成」是因、右「首页模块」是果，
              // 两小节并排正好把依赖方向画出来，也不再让每行中间空一大段。
              _HomeAutoSection(lib: lib),
            ],
          ),
          const MetaWriteGroup(),
          _Group(
            title: '缓存与隐私',
            info: '缩略图只存在内存，刷新页面即释放；收藏、标签和纠正只存在本机。',
            children: [
              _Row(
                icon: Icons.cached,
                title: '缩略图缓存',
                subtitle:
                    '${thumbs.cachedCount} 项 · ${humanSize(thumbs.cachedBytes)} · 上限 96 MB',
                trailing: _Button(
                    label: '清空缓存',
                    onTap: () {
                      thumbs.clear();
                      lib.toast('缩略图缓存已清空');
                    }),
              ),
              _Row(
                icon: Icons.shield_outlined,
                title: '数据边界',
                info: '不复制原文件、不上传内容、不写回目录；网页呈现在 sandbox iframe 中运行。',
                trailing: Icon(Icons.lock_outline, size: 13, color: Pal.text4),
              ),
              _Row(
                icon: Icons.tune,
                title: '本地偏好',
                subtitle: '自动分类 / 自动集合 / 偏好学习 / 模块顺序 / 裁剪方式 / 文件类型显示',
                trailing: _Button(
                    label: '恢复默认',
                    onTap: () {
                      lib.setAutoClassify(true);
                      lib.setAutoCollections(true);
                      lib.setLearnPreference(true);
                      lib.setCropMode(CropMode.original);
                      lib.moduleOrder = List<String>.from(kHomeModules);
                      lib.moduleHidden = {};
                      lib.setModuleHidden('today', false);
                      lib.resetTypeVisibility();
                      lib.toast('已恢复默认设置');
                    }),
              ),
            ],
          ),
        ],
      ),
    );
  }


  /// 载入驱动器：先选盘再载入，不再一键全量。
  Future<void> _pickDrives(BuildContext context) async {
    unawaited(lib.refreshDriveStates());
    final selected = <String>{};
    final picked = await showDialog<List<String>>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setLocal) => AnimatedBuilder(
          animation: lib,
          builder: (context, _) {
            final letters = <String>{
              ...lib.driveOnline.keys,
              ...lib.driveIndexedLetters,
              ...lib.driveKinds.keys,
            }.where((e) => e.isNotEmpty).toList()
              ..sort();
            return AlertDialog(
              backgroundColor: Pal.bg2,
              title: Text('载入本机驱动器',
                  style: TextStyle(fontSize: 15, color: Pal.text)),
              content: SizedBox(
                width: (MediaQuery.sizeOf(context).width - 96)
                    .clamp(280.0, 420.0),
                child: letters.isEmpty
                    ? Text('索引服务还没报回任何驱动器', style: Tx.faint)
                    : Column(mainAxisSize: MainAxisSize.min, children: [
                        for (final d in letters)
                          CheckboxListTile(
                            dense: true,
                            value: selected.contains(d),
                            onChanged: lib.isDriveOnline(d)
                                ? (v) => setLocal(() =>
                                    v == true ? selected.add(d) : selected.remove(d))
                                : null,
                            title: Text(
                                '$d 盘${lib.driveLabels[d]?.isNotEmpty == true ? ' · ${lib.driveLabels[d]}' : ''}',
                                style: Tx.body2),
                            subtitle: Text(
                                '${lib.isDriveOnline(d) ? '在线' : '离线'} · ${lib.driveCounts[d] ?? 0} 个已索引${lib.driveScannedAt[d] == null ? ' · 未索引，载入时会先扫描' : ''}${lib.storageSourceForLetter(d) != null ? ' · 已是存储源' : ''}',
                                style: Tx.faint),
                          ),
                      ]),
              ),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('取消')),
                TextButton(
                    onPressed: selected.isEmpty
                        ? null
                        : () => Navigator.pop(context, selected.toList()),
                    child: Text(selected.isEmpty
                        ? '载入所选'
                        : '载入所选（${selected.length}）')),
              ],
            );
          },
        ),
      ),
    );
    if (picked == null || picked.isEmpty) return;
    unawaited(lib.loadDrives(picked));
  }

  Future<void> _confirmClear(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: Pal.bg2,
        title:
            Text('清空媒体库索引？', style: TextStyle(fontSize: 15, color: Pal.text)),
        content: Text('只会移除 Mediary 里的索引与缩略图，不会删除或修改任何原始文件。',
            style: Tx.dim.copyWith(color: Pal.text3)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消')),
          TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text('清空', style: TextStyle(color: Pal.danger))),
        ],
      ),
    );
    if (ok == true) {
      lib.clearLibrary();
      lib.toast('索引已清空');
    }
  }
}

/// 自动排除名单：单目录超 5 万项时服务端自动排除，这里可取消。
class _AutoExcludeSection extends StatefulWidget {
  const _AutoExcludeSection();
  @override
  State<_AutoExcludeSection> createState() => _AutoExcludeSectionState();
}

class _AutoExcludeSectionState extends State<_AutoExcludeSection> {
  late Future<List<String>> _future = LocalService.fetchAutoExcludes();

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('单目录文件数超过 5 万会自动排除，避免拖垮系统资源；取消排除后下次扫描会重新索引该目录。',
            style: Tx.faint.copyWith(height: 1.6)),
        FutureBuilder<List<String>>(
          future: _future,
          builder: (context, snap) {
            final list = snap.data ?? const <String>[];
            if (list.isEmpty) {
              return Text('暂无自动排除的目录', style: Tx.faint.copyWith(height: 1.6));
            }
            return Column(children: [
              for (final path in list)
                _Row(
                  icon: Icons.folder_off_outlined,
                  title: path,
                  trailing: _Button(
                    label: '取消排除',
                    onTap: () async {
                      await LocalService.removeAutoExclude(path);
                      if (mounted) {
                        setState(() {
                          _future = LocalService.fetchAutoExcludes();
                        });
                      }
                    },
                  ),
                ),
            ]);
          },
        ),
      ],
    );
  }
}

/// 组内小节标题：同一条链的功能分段靠它，不再拆组重复命名。
/// first 是紧跟大模块主标题的次标题：上方没有内容要隔开，不留段间距，
/// 收紧靠去掉这 14；后续小节才用 14 与上一节内容拉开。
/// 层级间距不许倒置：主标题到首个次标题净距 14（标题下 4 + 组间隔 10），
/// 必须大于次标题到它内容的净距 10（次标题下 2 + 内容行上内距 8）。
class _Subhead extends StatelessWidget {
  const _Subhead(this.text, {this.first = false});
  final String text;
  final bool first;
  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.fromLTRB(2, first ? 0 : 14, 2, 2),
        child: Text(text,
            style: TextStyle(
                fontSize: 12, fontWeight: FontWeight.w600, color: Pal.text3)),
      );
}

class _Group extends StatelessWidget {
  const _Group(
      {required this.title, this.caption, this.info, required this.children});
  final String title;

  /// 常驻说明：显示在标题下方。
  final String? caption;

  /// 解释性文字：收进标题行末尾的 i 图标，不常驻显示。
  final String? info;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    // 每组独立图层：滚轮滚动只移动图层，不重栅整页。
    return RepaintBoundary(
        child: Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      decoration: BoxDecoration(
        color: Pal.bg1,
        borderRadius: BorderRadius.circular(Radii.panel),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(title,
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Pal.text2)),
              if (info != null) ...[
                const SizedBox(width: Insets.inline),
                InfoDot(text: info!),
              ],
              const Spacer(),
            ],
          ),
          const SizedBox(height: 4),
          if (caption != null)
            Text(caption!, style: Tx.faint.copyWith(height: 1.6)),
          // 组间隔不收紧：首个子项是次标题时，主标题到次标题净距
          // 4+10=14，要大于次标题到内容的 10，层级才不倒置；
          // 收紧只靠次标题去掉段间距（原 28 → 14）。
          const SizedBox(height: 10),
          ...children,
        ],
      ),
    ));
  }
}

class _Row extends StatelessWidget {
  const _Row({
    this.icon,
    required this.title,
    this.subtitle,
    this.info,
    this.trailing,
    this.feedback,
    this.feedbackColor,
    this.inlineTrailing = false,
  });

  /// 行首图标。可以为空：开关行右边已经有一个 switch 表示状态，
  /// 左边再画一个随状态翻转的勾就成了同一件事画两遍。
  final IconData? icon;
  final String title;

  /// 第二行说明。为空表示这一行只有标题：说明句收进 InfoDot 之后，
  /// 这里不再留一行位置——那一行会让行高多出 16px，中间什么都没有。
  final String? subtitle;

  /// 解释性文字：收进标题行末尾的 i 图标，不常驻显示。
  final String? info;
  final Widget? trailing;

  /// 行内反馈：校验失败原因或「已生效」。不弹浮层。
  final String? feedback;
  final Color? feedbackColor;

  /// trailing 是开关这类小固定宽控件时恒同行：窄行掉到标题下
  /// 只会让它孤零零占一行。按钮组那种宽 trailing 才走掉行规则。
  final bool inlineTrailing;

  @override
  Widget build(BuildContext context) {
    final head = Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        if (icon != null) ...[
          Icon(icon, size: 14, color: Pal.text4),
          const SizedBox(width: 9),
        ],
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Flexible(
                      child: Text(title,
                          style: Tx.body2.copyWith(color: Pal.text2))),
                  if (info != null) ...[
                    const SizedBox(width: Insets.inline),
                    InfoDot(text: info!),
                  ],
                ],
              ),
              if (subtitle != null) ...[
                const SizedBox(height: 1),
                Text(subtitle!, style: Tx.faint.copyWith(height: 1.5)),
              ],
              if (feedback != null) ...[
                const SizedBox(height: 1),
                Text(feedback!,
                    style: Tx.faint.copyWith(
                        color: feedbackColor ?? Pal.text3, height: 1.5)),
              ],
            ],
          ),
        ),
      ],
    );
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 2),
      decoration:
          BoxDecoration(border: Border(bottom: BorderSide(color: Pal.line))),
      child: LayoutBuilder(builder: (context, box) {
        if (trailing == null) return head;
        // 界面比例放大后主区变窄：控件落到标题下整行换行，
        // 不与标题抢宽、不怼出窗口（140%/175% 同一规则）。
        if (!inlineTrailing && box.maxWidth < 640) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              head,
              const SizedBox(height: 8),
              Padding(
                padding: EdgeInsets.only(left: icon == null ? 0 : 23),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                      maxWidth: box.maxWidth - (icon == null ? 0 : 23)),
                  child: trailing!,
                ),
              ),
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(child: head),
            const SizedBox(width: 12),
            trailing!,
          ],
        );
      }),
    );
  }
}

class _SwitchRow extends StatelessWidget {
  const _SwitchRow(
      {required this.title,
      this.subtitle,
      this.info,
      required this.value,
      required this.onChanged});
  final String title;
  final String? subtitle;
  final String? info;
  final bool value;
  final void Function(bool) onChanged;

  @override
  Widget build(BuildContext context) {
    return _Row(
      // 不给图标：左边的勾和右边的开关读的是同一个 bool、写的也是同一个
      // setter（setAutoClassify 等），留着勾等于同一状态画两遍。
      title: title,
      subtitle: subtitle,
      info: info,
      inlineTrailing: true,
      trailing: _Switch(value: value, onChanged: onChanged),
    );
  }
}

class _ChoiceRow<T> extends StatelessWidget {
  const _ChoiceRow(
      {required this.title,
      this.subtitle,
      this.info,
      required this.value,
      required this.options,
      required this.onChanged});
  final String title;
  final String? subtitle;
  final String? info;
  final T value;
  final Map<T, String> options;
  final void Function(T) onChanged;

  @override
  Widget build(BuildContext context) {
    return _Row(
      icon: Icons.crop,
      title: title,
      subtitle: subtitle,
      info: info,
      trailing: Wrap(
        spacing: 5,
        children: [
          for (final entry in options.entries)
            _TinyChip(
                label: entry.value,
                active: value == entry.key,
                onTap: () => onChanged(entry.key)),
        ],
      ),
    );
  }
}

class _Switch extends StatelessWidget {
  const _Switch({required this.value, required this.onChanged});
  final bool value;
  final void Function(bool) onChanged;

  @override
  Widget build(BuildContext context) {
    return FocusRingBox(
      onActivate: () => onChanged(!value),
      radius: Radii.pill,
      child: GestureDetector(
        onTap: () => onChanged(!value),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          width: 38,
          height: 21,
          padding: const EdgeInsets.all(2),
          decoration: BoxDecoration(
            // 开 / 关靠轨道深浅 + 圆点位置两件事说清，已经够了；
            // 原来开态还套一层琥珀底加一条描边——三套信号说一件事。
            //
            // 「开」= 强调色轨道 + 反色圆点（深底用深点、浅底用白点）：
            // 之前是「中灰轨道 + 强调色圆点」，浅色主题下圆点与轨道只差
            // 2:1，开关看起来像没通电。
            color: value ? Pal.accent : Pal.line,
            borderRadius: BorderRadius.circular(Radii.pill),
          ),
          child: Align(
            alignment: value ? Alignment.centerRight : Alignment.centerLeft,
            child: Container(
              width: 16,
              height: 16,
              decoration: BoxDecoration(
                color: value ? Pal.onAccent : Pal.text4,
                shape: BoxShape.circle,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 文件类型显隐行：类型标题 + 该类型全部收纳扩展名，逐个点按开关。
/// 不关注目录：一次性判定，只改「排到哪儿」，不改「收不收」。
///
/// 这里刻意把「索引 N 项」和「其中 M 项沉底」并排写出来：用户随时能看到
/// 数字是完整的，只是排序被改动过。任何一条规则都可以单独关掉或删掉。
class _MuteGroup extends StatefulWidget {
  const _MuteGroup({required this.lib});
  final Library lib;

  @override
  State<_MuteGroup> createState() => _MuteGroupState();
}

class _MuteGroupState extends State<_MuteGroup> {
  final _ctrl = TextEditingController();

  /// 自定义规则默认按文件名判：用户来这里多半是冲某批文件名来的
  /// （截图、导出文件、素材批量命名）。按路径判留给目录级的老规则。
  bool _byName = true;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _add() {
    final ok = widget.lib.addMuteRule(_ctrl.text, byName: _byName);
    if (ok) _ctrl.clear();
  }

  @override
  Widget build(BuildContext context) {
    final lib = widget.lib;
    return ListenableBuilder(
      listenable: lib,
      builder: (context, _) {
        final byRule = lib.mutedByRule;
        final muted = lib.mutedTotal;
        final total = lib.items.length;
        return _Group(
          title: '不关注目录 / 文件名',
          info: '文件全部检出、全部计数、全部可搜索——这里只决定「默认排到哪儿」。'
              '命中的条目沉到列表末尾，一条也没删；把「沉底」关掉就能看到它们回到原位。'
              '和「文件类型」的区别：那里是一次性判定收不收，这里永远收，只是不优先看。',
          children: [
            _Row(
              icon: Icons.visibility_outlined,
              title: '索引 $total 项 · 其中 $muted 项在不关注',
              // 这行只留状态。原来「这些条目仍在索引里，也会出现在搜索结果中」
              // 是解释句，和分组标题那颗 i 标说的是同一件事，删掉不丢信息。
              subtitle: muted == 0 ? '当前没有条目命中规则。' : null,
              trailing: _Button(label: '恢复默认', onTap: lib.resetMuteRules),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 2),
              child: LayoutBuilder(
                builder: (context, box) => Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Icon(Icons.add_circle_outline, size: 14, color: Pal.text4),
                    SizedBox(
                      // 窄主区先缩输入框，芯片换到下一行，不怼出窗口。
                      width: box.maxWidth < 560 ? box.maxWidth - 22 : 300,
                      height: 30,
                      child: TextField(
                        controller: _ctrl,
                        style: Tx.body2.copyWith(color: Pal.text),
                        onSubmitted: (_) => _add(),
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: '批量规则，例：_h*.png  或  */backup/*',
                          hintStyle: Tx.faint.copyWith(color: Pal.text4),
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 9, vertical: 7),
                          filled: true,
                          fillColor: Pal.veilHover,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(Radii.control),
                            borderSide: BorderSide.none,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    _TinyChip(
                        label: '文件名',
                        active: _byName,
                        onTap: () => setState(() => _byName = true)),
                    const SizedBox(width: 5),
                    _TinyChip(
                        label: '路径',
                        active: !_byName,
                        onTap: () => setState(() => _byName = false)),
                    const SizedBox(width: 8),
                    _Button(label: '添加', onTap: _add),
                    const SizedBox(width: 10),
                    // 规则语法是字段解释（R25 ③）：收进输入行末尾的 i 标，
                    // 原来这句常驻文字占掉的是整行右侧的空白。
                    const InfoDot(text: '支持 * 和 ?，大小写不敏感；只加规则，不动文件。'),
                  ],
                ),
              ),
            ),
            for (final r in lib.muteRules)
              _Row(
                icon:
                    r.byName ? Icons.label_outline : Icons.folder_off_outlined,
                title: r.label,
                subtitle:
                    '${r.scopeLabel} · ${r.summary} · 命中 ${byRule[r.id] ?? 0} 项',
                trailing: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _Button(
                        label: '删除',
                        danger: true,
                        onTap: () => lib.removeMuteRule(r.id)),
                    const SizedBox(width: 6),
                    _Switch(
                        value: r.enabled,
                        onChanged: (_) => lib.toggleMuteRule(r.id)),
                  ],
                ),
              ),
            if (lib.muteRules.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text('规则已清空', style: Tx.faint.copyWith(height: 1.6)),
              ),
            _SwitchRow(
              title: '不关注条目沉到列表末尾',
              // 开的时候本来没有第二句，就别留一个空行位：关才有一句状态。
              subtitle: lib.muteSink ? null : '关闭：命中的文件回到正常排序。',
              value: lib.muteSink,
              onChanged: (_) => lib.toggleMuteSink(),
            ),
          ],
        );
      },
    );
  }
}

class _TypeRow extends StatelessWidget {
  const _TypeRow(
      {required this.kind,
      required this.exts,
      required this.isShown,
      required this.onToggle});
  final MediaKind kind;
  final List<String> exts;
  final bool Function(String) isShown;
  final void Function(String) onToggle;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 9, 14, 9),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(_icon, size: 14, color: Pal.text3),
              const SizedBox(width: 8),
              Text(kind.label,
                  style: TextStyle(
                      fontSize: 12,
                      color: Pal.text2,
                      fontWeight: FontWeight.w600)),
              const Spacer(),
              Text('${exts.where(isShown).length} / ${exts.length} 个扩展名',
                  style: Tx.faint),
            ],
          ),
          const SizedBox(height: 7),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final e in exts)
                _TinyChip(
                    label: '.$e', active: isShown(e), onTap: () => onToggle(e)),
            ],
          ),
        ],
      ),
    );
  }

  IconData get _icon => switch (kind) {
        MediaKind.image => Icons.image_outlined,
        MediaKind.video => Icons.videocam_outlined,
        MediaKind.audio => Icons.audiotrack_outlined,
        MediaKind.svg => Icons.polyline,
        MediaKind.markdown => Icons.notes_outlined,
        MediaKind.text => Icons.subject,
        MediaKind.html => Icons.language,
        MediaKind.office => Icons.description_outlined,
        MediaKind.model => Icons.view_in_ar_outlined,
        MediaKind.design => Icons.brush_outlined,
        MediaKind.project => Icons.architecture_outlined,
        _ => Icons.insert_drive_file_outlined,
      };
}

class _TinyChip extends StatelessWidget {
  const _TinyChip(
      {required this.label, required this.active, required this.onTap});
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return FocusRingBox(
      onActivate: onTap,
      radius: Radii.pill,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: active ? Pal.accentSoft : Pal.veilSoft,
            borderRadius: BorderRadius.circular(Radii.pill),
            // 去掉色相之后，「选中」不能只靠底色深一点：这里给选中态补一圈
            // 描边（形状信号），未选中留透明边占位，点选时不会左右跳 2px。
            border: Border.all(
              color: active ? Pal.accentLine : Colors.transparent,
              width: Strokes.hairline,
            ),
          ),
          child: Text(label,
              style:
                  Tx.faint.copyWith(color: active ? Pal.accent2 : Pal.text3)),
        ),
      ),
    );
  }
}

/// 配色主题选择器：五档，四套配色。
///
/// 单独一行而不是塞进 `_ChoiceRow` 的 trailing：五个中文标签在窄窗口
/// （半边屏）和 200% 字号下都放不进一行，必须让它们整行换行。
class _ThemeRow extends StatelessWidget {
  const _ThemeRow();

  /// 当前实际生效的是哪套：给用户看中文名，也解释「跟随系统」当时跟到了什么。
  static String _paletteLabel(Palette p) => switch (p.name) {
        'neutral-dark' => '深色',
        'neutral-light' => '浅色',
        'hc-dark' => '深色高对比',
        'hc-light' => '浅色高对比',
        _ => p.name,
      };

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: themeController,
      builder: (context, _) {
        final c = themeController;
        final sys = '${c.systemBrightness == Brightness.light ? '浅色' : '深色'}'
            '${c.systemHighContrast ? ' · 高对比开' : ' · 高对比关'}';
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 2),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('配色主题', style: Tx.body2.copyWith(color: Pal.text2)),
              const SizedBox(height: 1),
              Text(
                '当前生效：${_paletteLabel(c.palette)} · 系统：$sys',
                style: Tx.faint.copyWith(height: 1.5),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final t in ThemeChoice.values)
                    _TinyChip(
                      label: t.label,
                      active: c.choice == t,
                      onTap: () => themeController.set(t),
                    ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

class _Button extends StatelessWidget {
  const _Button(
      {required this.label,
      required this.onTap,
      this.danger = false,
      this.disabled = false});
  final String label;
  final VoidCallback? onTap;
  final bool danger;
  final bool disabled;

  @override
  Widget build(BuildContext context) {
    final off = disabled || onTap == null;
    return FocusRingBox(
      onActivate: off ? null : onTap,
      child: GestureDetector(
        onTap: off ? null : onTap,
        child: Opacity(
          opacity: off ? 0.45 : 1,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: danger ? Pal.dangerSurface : Pal.veilHover,
              borderRadius: BorderRadius.circular(Radii.control),
              border: Border.all(
                  color: danger ? Pal.dangerLine : Colors.transparent),
            ),
            child: Text(label,
                style:
                    Tx.faint.copyWith(color: danger ? Pal.danger : Pal.text2)),
          ),
        ),
      ),
    );
  }
}

class _ModuleRow extends StatelessWidget {
  const _ModuleRow({
    required this.id,
    required this.index,
    required this.last,
    required this.hidden,
    required this.onUp,
    required this.onDown,
    required this.onToggle,
  });

  final String id;
  final int index;
  final bool last;
  final bool hidden;
  final VoidCallback onUp;
  final VoidCallback onDown;
  final VoidCallback onToggle;

  static const Map<String, String> _names = {
    'today': '今日',
    'recent': '最近 21 天',
    'madefor': '为你而设',
    'similar': '与上次相关',
    'continue': '继续浏览',
    'unsorted': '待整理',
  };

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 2),
      decoration:
          BoxDecoration(border: Border(bottom: BorderSide(color: Pal.line))),
      child: Row(
        children: [
          Text('${index + 1}', style: Tx.faint.copyWith(color: Pal.text4)),
          const SizedBox(width: 10),
          Expanded(
              child: Text(_names[id] ?? id,
                  style: Tx.body2
                      .copyWith(color: hidden ? Pal.text4 : Pal.text2))),
          if (hidden)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: Text('已隐藏', style: Tx.faint.copyWith(color: Pal.accent2)),
            ),
          SoftIconButton(
              icon: Icons.arrow_upward,
              size: 24,
              onTap: index == 0 ? null : onUp,
              tooltip: '上移'),
          SoftIconButton(
              icon: Icons.arrow_downward,
              size: 24,
              onTap: last ? null : onDown,
              tooltip: '下移'),
          const SizedBox(width: 4),
          _Switch(value: !hidden, onChanged: (_) => onToggle()),
        ],
      ),
    );
  }
}

/// 首页与自动化两小节：宽时左右并排（左生成、右模块，因→果），
/// 窄时（界面比例放大后主区变窄）退回上下单列，顺序不变。
/// 不把行两两配对排网格：模块行带顺序号，横排读序会把 1、2、3、4 搅乱。
class _HomeAutoSection extends StatelessWidget {
  const _HomeAutoSection({required this.lib});
  final Library lib;

  Widget _generate() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _Subhead('自动生成', first: true),
          // 提示文本收 i 图标、行只留标题（规范），不为补齐列高
          // 把说明常驻显示拉高行。左列 3 行矮于右列 6 行就顶对齐
          // 矮一截：摊开行距会散节奏，硬填状态数是凑数，都不如留空。
          _SwitchRow(
            title: '自动分类',
            info: '按文件名、目录和内容特征给出类别建议，全部在本机完成。',
            value: lib.autoClassify,
            onChanged: lib.setAutoClassify,
          ),
          _SwitchRow(
            title: '自动集合',
            info: '按月份、目录、类别、色调、构图和相似度生成集合，至少 2 个文件才成集。',
            value: lib.autoCollections,
            onChanged: lib.setAutoCollections,
          ),
          _SwitchRow(
            title: '偏好学习',
            info: '仅统计打开次数，用于「常看内容」和首页排序；不联网、不上传。',
            value: lib.learnPreference,
            onChanged: lib.setLearnPreference,
          ),
        ],
      );

  Widget _modules({required bool first}) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Subhead('首页模块 · 顺序与显隐', first: first),
          for (var i = 0; i < lib.moduleOrder.length; i++)
            _ModuleRow(
              id: lib.moduleOrder[i],
              index: i,
              last: i == lib.moduleOrder.length - 1,
              hidden: lib.moduleHidden[lib.moduleOrder[i]] == true,
              onUp: () => lib.moveModule(lib.moduleOrder[i], -1),
              onDown: () => lib.moveModule(lib.moduleOrder[i], 1),
              onToggle: () => lib.setModuleHidden(lib.moduleOrder[i],
                  lib.moduleHidden[lib.moduleOrder[i]] != true),
            ),
        ],
      );

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, box) {
          // 760 以下两列各不到 350：模块行控件挤、说明句折成三行，
          // 还不如单列。140%/175% 比例下主区逻辑宽变窄，自动走单列。
          if (box.maxWidth < 760) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [_generate(), _modules(first: false)],
            );
          }
          // 不画竖分隔线：要它撑满列高就得 IntrinsicHeight，
          // 而行内有 LayoutBuilder、两者不兼容（测试实测抛错），
          // 时间轴那次卡死也是 IntrinsicHeight 链。28 的列距够分开。
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: 5, child: _generate()),
              const SizedBox(width: 28),
              Expanded(flex: 6, child: _modules(first: true)),
            ],
          );
        },
      );
}

/// 元数据写入：单文件超时阈值 + 重试次数。改完立即生效，落本机偏好，重启后还在。
class MetaWriteGroup extends StatefulWidget {
  const MetaWriteGroup({super.key});

  @override
  State<MetaWriteGroup> createState() => _MetaWriteGroupState();
}

class _MetaWriteGroupState extends State<MetaWriteGroup> {
  late final TextEditingController _timeout =
      TextEditingController(text: '${MetaWriteConfig.timeoutSeconds()}');
  late final TextEditingController _retries =
      TextEditingController(text: '${MetaWriteConfig.retries()}');
  late final FocusNode _timeoutFocus = FocusNode();
  late final FocusNode _retriesFocus = FocusNode();

  String? _timeoutError;
  String? _retriesError;

  /// 刚保存成功的字段标记；2.5 秒后自然淡出，不弹任何浮层。
  String? _savedFlash;
  Timer? _flashTimer;

  @override
  void initState() {
    super.initState();
    // 失焦与回车走同一个保存入口：焦点落下时也提交一次。
    _timeoutFocus.addListener(() {
      if (!_timeoutFocus.hasFocus) _commitTimeout();
    });
    _retriesFocus.addListener(() {
      if (!_retriesFocus.hasFocus) _commitRetries();
    });
  }

  /// 唯一的校验 + 落库入口：回车、失焦都调它。越界 / 非数字不落库，输入内容
  /// 保留让用户改；合法才持久化并亮「已生效」。不静默夹紧、不静默回退。
  bool _persistNumber({
    required TextEditingController controller,
    required int min,
    required int max,
    required String unit,
    required void Function(int) persist,
    required void Function(String?) setError,
    required String flashKey,
  }) {
    final raw = controller.text.trim();
    final v = int.tryParse(raw);
    if (v == null || v < min || v > max) {
      setError('可用范围 $min–$max $unit');
      return false;
    }
    setError(null);
    persist(v);
    _flash(flashKey);
    return true;
  }

  void _commitTimeout() => _persistNumber(
        controller: _timeout,
        min: MetaWriteConfig.minTimeoutSeconds,
        max: MetaWriteConfig.maxTimeoutSeconds,
        unit: '秒',
        persist: MetaWriteConfig.setTimeoutSeconds,
        setError: (e) => setState(() => _timeoutError = e),
        flashKey: 'timeout',
      );

  void _commitRetries() => _persistNumber(
        controller: _retries,
        min: 0,
        max: MetaWriteConfig.maxRetries,
        unit: '次',
        persist: MetaWriteConfig.setRetries,
        setError: (e) => setState(() => _retriesError = e),
        flashKey: 'retries',
      );

  void _flash(String key) {
    _flashTimer?.cancel();
    setState(() => _savedFlash = key);
    _flashTimer = Timer(const Duration(milliseconds: 2500), () {
      if (mounted) setState(() => _savedFlash = null);
    });
  }

  @override
  void dispose() {
    _flashTimer?.cancel();
    _timeout.dispose();
    _retries.dispose();
    _timeoutFocus.dispose();
    _retriesFocus.dispose();
    super.dispose();
  }

  String? _feedback(String? error, String flashKey) =>
      error ?? (_savedFlash == flashKey ? '已生效' : null);

  Color? _feedbackColor(String? error) => error != null ? Pal.danger : Pal.ok;

  @override
  Widget build(BuildContext context) {
    return _Group(
      title: '元数据写入',
      info: '单文件写盘的等待上限与超时后的重试次数。改动立即生效，保存在本机；'
          '默认超时 10 秒：本机用真实 JPEG 走现有写入路径连跑 15 次，耗时 633–758ms、'
          '中位 709ms，10s 约为实测最大值的 13 倍，给大文件与磁盘抖动留余量；'
          '默认重试 1 次（首次之后再试 1 次，共 2 次尝试）。文件被独占、格式不支持等'
          '确定失败不重试。',
      children: [
        _Row(
          icon: Icons.timer_outlined,
          title: '单文件写入超时阈值',
          info:
              '超过这个时间没回来就判为超时；允许 ${MetaWriteConfig.minTimeoutSeconds}–${MetaWriteConfig.maxTimeoutSeconds} 秒。',
          feedback: _feedback(_timeoutError, 'timeout'),
          feedbackColor: _feedbackColor(_timeoutError),
          trailing: _NumberField(
            controller: _timeout,
            focusNode: _timeoutFocus,
            unit: '秒',
            onSubmitted: _commitTimeout,
          ),
        ),
        _Row(
          icon: Icons.refresh,
          title: '超时后重试次数',
          info: '只重试进程级超时；允许 0–${MetaWriteConfig.maxRetries} 次。非超时失败不重写。',
          feedback: _feedback(_retriesError, 'retries'),
          feedbackColor: _feedbackColor(_retriesError),
          trailing: _NumberField(
            controller: _retries,
            focusNode: _retriesFocus,
            unit: '次',
            onSubmitted: _commitRetries,
          ),
        ),
      ],
    );
  }
}

class _NumberField extends StatelessWidget {
  const _NumberField({
    required this.controller,
    required this.focusNode,
    required this.unit,
    required this.onSubmitted,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final String unit;
  final VoidCallback onSubmitted;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 64,
          height: 30,
          child: TextField(
            controller: controller,
            focusNode: focusNode,
            keyboardType: TextInputType.number,
            style: Tx.body2.copyWith(color: Pal.text),
            onSubmitted: (_) => onSubmitted(),
            decoration: InputDecoration(
              isDense: true,
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
              filled: true,
              fillColor: Pal.veilHover,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(Radii.control),
                borderSide: BorderSide.none,
              ),
            ),
          ),
        ),
        const SizedBox(width: 6),
        Text(unit, style: Tx.faint),
      ],
    );
  }
}

/// 重启服务后通知权限区重新探测（按钮在索引服务小节，权限区在下方）。
final _permRefreshSignal = ValueNotifier<int>(0);

/// 重启索引服务归索引服务小节，不挂在每盘行上重复。
class _RestartServiceButton extends StatefulWidget {
  const _RestartServiceButton({required this.lib});
  final Library lib;
  @override
  State<_RestartServiceButton> createState() => _RestartServiceButtonState();
}

class _RestartServiceButtonState extends State<_RestartServiceButton> {
  bool _busy = false;
  Future<void> _restart() async {
    setState(() => _busy = true);
    final restarted = await ServiceHost.restart();
    if (!restarted) {
      widget.lib.toast('没找到随包的索引服务，用启动器重开一次 Mediary 即可');
    } else {
      widget.lib.toast('索引服务已按 Mediary 身份重启，正在重新探测…');
      await Future<void>.delayed(const Duration(milliseconds: 900));
      if (await LocalService.probe(force: true)) {
        await widget.lib.connectLocal();
      }
      _permRefreshSignal.value++;
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) => findHelper() == null
      ? const SizedBox.shrink()
      : _Button(
          label: _busy ? '重启中…' : '重启索引服务', onTap: _busy ? null : _restart);
}

/// 磁盘权限：一处授权、全盘可读。
///
/// 三个桌面端的闸门完全不同，所以这个面板不假装统一：
/// - Windows：没有「全盘授权」这个开关，能列出的盘就是能读的；
/// - macOS：TCC 的「完全磁盘访问权限」是唯一的全局开关，一次授权覆盖桌面 /
///   文稿 / 下载 / 外接盘；且必须由 Mediary 自己拉起服务，权限才记在它头上；
/// - Linux：没有全局开关，按属主 / ACL 来，这里给一条只加读权限、不动属主、
///   随时可撤销的 `setfacl` 命令。
///
/// 面板只观测和引路，绝不替用户点「允许」。
class _PermSection extends StatefulWidget {
  const _PermSection({required this.lib, this.extraActions = const []});
  final Library lib;

  /// 与查看说明/重新检查同排的全局按钮（添加存储源等），由上层传入。
  final List<Widget> extraActions;

  @override
  State<_PermSection> createState() => _PermSectionState();
}

class _PermSectionState extends State<_PermSection> {
  PermReport? _report;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _permRefreshSignal.addListener(_refresh);
    _refresh();
  }

  @override
  void dispose() {
    _permRefreshSignal.removeListener(_refresh);
    super.dispose();
  }

  Future<void> _refresh({bool announce = false}) async {
    if (!mounted) return;
    setState(() => _busy = true);
    final report = await LocalService.fetchPerms();
    if (!mounted) return;
    setState(() {
      _report = report;
      _busy = false;
    });
    if (announce) {
      widget.lib.toast(report == null
          ? '检查失败：索引服务没连上'
          : report.clean
              ? '检查完成：全部位置可读'
              : '检查完成：${report.denied} 个位置被挡住');
    }
  }

  /// 把用户送到「能授权的地方」，然后把服务换成新进程——权限在进程启动时结算，
  /// 不换进程就等于没授权。
  Future<void> _grant() async {
    final r = _report;
    if (r == null) {
      widget.lib.toast('本机索引服务没连上，先让它跑起来再授权');
      return;
    }
    if (r.platform == 'macos') {
      final opened = await openDiskAccessSettings();
      if (!opened) {
        widget.lib.toast('打不开系统设置，手动去「隐私与安全性 → 完全磁盘访问权限」');
        return;
      }
      widget.lib.toast('把 Mediary 拖进列表并勾上，回来点「重启索引服务」');
      return;
    }
    if (r.platform == 'linux') {
      final target = r.items.firstWhere(
        (i) => i.denied,
        orElse: () => r.roots.isEmpty ? r.items.first : r.roots.first,
      );
      final cmd = grantCommand(target.path);
      if (cmd.isEmpty) {
        widget.lib.toast('这个平台不需要额外授权');
        return;
      }
      await copyText(cmd);
      widget.lib.toast('已复制授权命令，在终端里跑一次即可');
      return;
    }
    widget.lib.toast(
        r.clean ? '全部位置都可读，不需要进一步授权' : 'Windows 上被 ACL 挡住的目录属于系统保护，跳过即可');
  }

  /// 权限项是不是一块盘的根（`G:/`）；是则返回盘符。macOS/Linux 的根
  /// 是目录路径不是盘符，走普通权限行，不冒充盘。
  String? _rootLetter(PermItem item) {
    if (item.role != 'root') return null;
    final path = item.path.replaceAll('\\', '/');
    if (path.length >= 2 && path[1] == ':') {
      final l = path[0].toUpperCase();
      if (l.codeUnitAt(0) >= 65 && l.codeUnitAt(0) <= 90) return l;
    }
    return null;
  }

  PermItem? _permFor(StorageSource src, PermReport? r) {
    if (r == null || src.letter.isEmpty) return null;
    for (final i in r.items) {
      if (i.path.toUpperCase().startsWith('${src.letter.toUpperCase()}:'))
        return i;
    }
    return null;
  }

  Widget _statusCapsule(PermItem? item) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: item == null
              ? Pal.veilHover
              : item.read
                  ? Pal.okSurface
                  : item.denied
                      ? Pal.dangerSurface
                      : Pal.veilHover,
          borderRadius: BorderRadius.circular(Radii.pill),
        ),
        child: Text(item?.statusLabel ?? '权限未知',
            style: Tx.faint.copyWith(
                color: item == null
                    ? Pal.text3
                    : item.read
                        ? Pal.ok
                        : item.denied
                            ? Pal.danger
                            : Pal.text3)),
      );

  @override
  Widget build(BuildContext context) {
    final r = _report;
    final lib = widget.lib;
    // 先算匹配再建行：旧写法在 Builder 里填 matched、过滤却先执行，
    // C/E 权限行必在下方重复出现（每盘两行）。
    final permBySource = <String, PermItem?>{
      for (final src in lib.storageSources) src.id: _permFor(src, r),
    };
    final matched = permBySource.values.whereType<PermItem>().toSet();
    // 每盘操作栏只留本盘的事；查看说明/重新检查是全局的，放小节最后。
    List<Widget> rowButtons(StorageSource src, PermItem? item) => [
          _statusCapsule(item),
          if (src.isLocal)
            _Button(
                label: lib.heavyRunning ? '扫描中…' : '只扫此盘',
                onTap: lib.heavyRunning
                    ? null
                    : () => lib.rescanStorageSource(src)),
          _Button(label: '移除', onTap: () => lib.removeStorageSource(src.id)),
        ];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(
          r == null
              ? '本机索引服务没连上，暂时看不到权限面。'
              : (r.clean
                  ? '每个位置都能读到，无需再做授权。'
                  : '有 ${r.denied} 个位置被系统挡住。${grantDeniedHint()}'),
          style: Tx.faint.copyWith(height: 1.6)),
      if (r != null && r.boxed)
        _Row(
            icon: Icons.inventory_2_outlined,
            title: '当前是沙盒化运行',
            subtitle: r.flatpak
                ? 'Flatpak 默认只给家目录。授权：flatpak override --user --filesystem=home com.nocc.mediary'
                : r.snap
                    ? 'Snap 需要在接口里连 :home 与 :removable-media。'
                    : 'App Sandbox 是开着的，全盘索引读不到任意路径；桌面版发布包应显式关掉它。',
            trailing: const SizedBox.shrink()),
      if (lib.storageSources.isEmpty)
        Text('还没有存储源', style: Tx.faint.copyWith(height: 1.6)),
      for (final src in lib.storageSources)
        _Row(
            icon: _storageIcon(src.kind),
            title: src.name,
            subtitle: src.isLocal
                ? '${lib.driveCounts[src.letter] ?? 0} 个文件 · ${humanSize(lib.driveBytes[src.letter] ?? 0)}'
                    '${lib.isSourceOnline(src) ? '' : ' · 离线'} · ${src.kind.label}'
                    '${permBySource[src.id] == null ? '' : ' · ${permBySource[src.id]!.path} ${permBySource[src.id]!.explain}'}'
                : '${src.kind.label} · 当前版本未接入',
            trailing: Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: rowButtons(src, permBySource[src.id]))),
      // 未登记的盘根（用户移除过、或收编还没轮到）：与已登记盘同一行
      // 口径（文件数/容量/类型/权限），动作是「添加为存储源」；不再露
      // 旧「扫描范围 · G:/」残余行——那是两套注册表并存的遗迹。
      if (r != null)
        for (final item in r.items.where(
            (i) => !matched.contains(i) && _rootLetter(i) != null))
          Builder(builder: (context) {
            final letter = _rootLetter(item)!;
            final kind = StorageSourceKind.kindForVolume(
                lib.driveKinds[letter], lib.driveLabels[letter]);
            final label = (lib.driveLabels[letter] ?? '').trim();
            return _Row(
                icon: _storageIcon(kind),
                title: label.isEmpty ? '$letter 盘' : '$letter 盘 · $label',
                subtitle:
                    '${lib.driveCounts[letter] ?? 0} 个文件 · ${humanSize(lib.driveBytes[letter] ?? 0)}'
                    ' · ${kind.label} · ${item.path} ${item.explain}',
                trailing: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      _statusCapsule(item),
                      _Button(
                          label: '添加为存储源',
                          onTap: () => lib.addStorageSource(
                              StorageSource.local(
                                  letter: letter,
                                  kind: kind,
                                  label: label))),
                    ]));
          }),
      // 非盘根的权限位置（家目录等）保留单独行，不与盘行重复。
      if (r != null)
        for (final item in r.items.where(
            (i) => !matched.contains(i) && _rootLetter(i) == null))
          _Row(
              icon: item.read
                  ? null
                  : item.denied
                      ? Icons.lock_outline
                      : Icons.help_outline,
              title: '${item.label}  ·  ${item.path}',
              subtitle: item.explain,
              trailing: _statusCapsule(item)),
      const SizedBox(height: 8),
      Wrap(spacing: 6, runSpacing: 6, children: [
        _Button(
            label: r?.platform == 'macos'
                ? '打开「完全磁盘访问权限」'
                : r?.platform == 'linux'
                    ? '复制授权命令'
                    : '查看说明',
            onTap: _grant),
        _Button(label: _busy ? '检查中…' : '重新检查', onTap: _busy ? null : () => _refresh(announce: true)),
        ...widget.extraActions,
      ]),
    ]);
  }
}

/// 音质：输出模式 + 音量归一化。改完下一首生效（音频输出在 open 时初始化）。
class _AudioQualityGroup extends StatefulWidget {
  const _AudioQualityGroup();
  @override
  State<_AudioQualityGroup> createState() => _AudioQualityGroupState();
}

class _AudioQualityGroupState extends State<_AudioQualityGroup> {
  AudioQuality _q = AudioQuality.load();

  void _set(AudioQuality q) {
    q.save();
    setState(() => _q = q);
  }

  @override
  Widget build(BuildContext context) {
    return _Group(
      title: '音质',
      info: '自动：共享输出，安全出声优先；要直通选独占。'
          '独占：WASAPI 独占直通，绕过系统混音与系统重采样，设备采样率跟随源文件，'
          '是无损直通（bit-perfect）路径；代价是播放期间其它应用无声。'
          '均衡器非零、音量归一化、数字音量小于 100 都会离开直通，这是显式选择。'
          '改完下一首生效。',
      children: [
        _ChoiceRow<AudioOutputMode>(
          title: '输出模式',
          subtitle: switch (_q.mode) {
            AudioOutputMode.auto => '共享输出，高质量重采样',
            AudioOutputMode.exclusive => '独占直通，其它应用无声',
            AudioOutputMode.shared => '系统混音，兼容优先',
          },
          value: _q.mode,
          options: const {
            AudioOutputMode.auto: '自动',
            AudioOutputMode.exclusive: '独占',
            AudioOutputMode.shared: '共享',
          },
          onChanged: (m) => _set(_q.copyWith(mode: m)),
        ),
        _SwitchRow(
          title: '音量归一化',
          info: '按文件内嵌的 ReplayGain 标签拉平各首响度；无标签的文件不受影响。开启即非直通。',
          value: _q.normalize,
          onChanged: (v) => _set(_q.copyWith(normalize: v)),
        ),
      ],
    );
  }
}
