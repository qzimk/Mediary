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
import 'scroll_memory.dart';

/// 存储源按载体类型取图标。
IconData _storageIcon(StorageSourceKind kind) => switch (kind) {
      StorageSourceKind.localDisk => Icons.storage_rounded,
      StorageSourceKind.removable => Icons.usb,
      StorageSourceKind.networkShare => Icons.cloud_queue,
      StorageSourceKind.nas => Icons.dns_outlined,
      StorageSourceKind.iCloud ||
      StorageSourceKind.cloudDrive ||
      StorageSourceKind.objectBucket ||
      StorageSourceKind.s3 ||
      StorageSourceKind.ftp =>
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
        _Group(
          title: '外观',
          info: '四套配色 = 深/浅 × 常规/高对比，全部黑白灰（不带色相），语义靠明度、'
              '图标形状和文字区分。高对比档的正文对比度 ≥4.5:1、非文本 ≥3:1。'
              '「跟随系统」不是第五套：系统是浅色就用浅色；系统开了高对比，就优先用高对比。',
          children: const [_ThemeRow()],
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
          title: '本机扫描',
          info: '桌面端由后台索引服务静默读取磁盘，同一套服务可在 Windows、macOS 和 Linux 运行；索引只存在本机。',
          children: [
            _Row(
              icon: lib.localOnline ? Icons.bolt : Icons.bolt_outlined,
              title: lib.localOnline ? '本机索引已连接' : '本机索引未连接',
              subtitle: lib.localOnline
                  ? '${lib.localNote.isEmpty ? '等待索引…' : lib.localNote}${lib.localTotal > 0 ? ' · 已载入 ${lib.localLoaded} 个' : ''}'
                      '${lib.localTotal > lib.localLoaded ? '（搜索可覆盖全部）' : ''}'
                  : '启动 Mediary 时若扫描服务未运行，可点右侧按钮重试；也可以继续用下方的「添加存储源」。',
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (lib.localOnline) ...[
                    _Button(
                      label: lib.localScanning
                          ? '扫描中…'
                          : '重新扫描 ${lib.rescanTargetLetter} 盘',
                      onTap: lib.localScanning ? null : () => lib.rescanLocal(),
                    ),
                    const SizedBox(width: 8),
                    if (lib.localTotal > lib.localLoaded)
                      _Button(label: '载入更多', onTap: () => lib.loadLocalAll()),
                    if (lib.localTotal > lib.localLoaded)
                      const SizedBox(width: 8),
                    _Button(label: '断开', onTap: () => lib.detachLocal()),
                  ] else
                    _Button(
                        label: '连接',
                        onTap: () => lib.connectLocal(announce: true)),
                ],
              ),
            ),
          ],
        ),
        _PermGroup(lib: lib),
        _Group(
          title: '存储源',
          info: '存储源 = 存储空间的逻辑分隔单位。本机磁盘、U 盘、映射网络盘各自是一个；'
              '同一台机器可以同时接多个。移出存储源只影响显示，不删除磁盘上的文件。',
          children: [
            for (final s in lib.storageSources)
              _Row(
                icon: _storageIcon(s.kind),
                title: s.name,
                subtitle: s.isLocal
                    ? '${lib.driveCounts[s.letter] ?? 0} 个文件 · '
                        '${humanSize(lib.items.where((i) => Library.driveOf(i) == s.letter).fold(0, (sum, i) => sum + i.size))}'
                        '${lib.isSourceOnline(s) ? '' : ' · 离线'}'
                    : '${s.kind.label} · 当前版本未接入',
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(s.isLocal ? s.kind.label : '未接入', style: Tx.faint),
                    if (s.isLocal) ...[
                      const SizedBox(width: 8),
                      _Button(
                        label: lib.heavyRunning ? '扫描中…' : '只扫此盘',
                        onTap: lib.heavyRunning
                            ? null
                            : () => lib.rescanStorageSource(s),
                      ),
                    ],
                    const SizedBox(width: 8),
                    _Button(
                      label: '移除',
                      onTap: () => lib.removeStorageSource(s.id),
                    ),
                  ],
                ),
              ),
            if (lib.storageSources.isEmpty)
              Text('还没有存储源', style: Tx.faint.copyWith(height: 1.6)),
            const SizedBox(height: 8),
            Row(
              children: [
                _Button(
                    label: '添加存储源',
                    onTap: () => lib.requestAddStorageSource()),
                const SizedBox(width: 8),
                _Button(label: '载入示例库', onTap: () => lib.loadDemo()),
                const SizedBox(width: 8),
                _Button(
                  label: '清空索引',
                  danger: true,
                  onTap: () => _confirmClear(context),
                ),
              ],
            ),
            const SizedBox(height: 10),
            _Row(
              icon: Icons.straighten,
              title: '总占用',
              subtitle:
                  '${lib.items.length} 个文件 · ${humanSize(lib.totalBytes)}',
              trailing:
                  Text('${lib.thumbnailReadyCount} 个缩略图已就绪', style: Tx.faint),
            ),
          ],
        ),
        const _AutoExcludeGroup(),
        _Group(
          title: '展示',
          children: [
            _ChoiceRow<double>(
              title: '界面比例',
              info: '整界面倍率，叠在系统显示缩放之上：系统缩放决定基准，'
                  '这里只微调一档。视图密度（工具栏）只管一屏铺多少，不改界面大小。',
              value: lib.uiScale,
              options: {0.9: '90%', 1.0: '100%', 1.1: '110%'},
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
        _Group(
          title: '自动化',
          info: '自动判断会随文件变化更新；你手动修正过的结果会优先保留，随时可以关掉。',
          children: [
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
        ),
        const MetaWriteGroup(),
        _Group(
          title: '首页模块',
          children: [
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
        ),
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
              trailing:
                  Icon(Icons.lock_outline, size: 13, color: Pal.text4),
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

  Future<void> _confirmClear(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: Pal.bg2,
        title: Text('清空媒体库索引？',
            style: TextStyle(fontSize: 15, color: Pal.text)),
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
class _AutoExcludeGroup extends StatefulWidget {
  const _AutoExcludeGroup();
  @override
  State<_AutoExcludeGroup> createState() => _AutoExcludeGroupState();
}

class _AutoExcludeGroupState extends State<_AutoExcludeGroup> {
  late Future<List<String>> _future = LocalService.fetchAutoExcludes();

  @override
  Widget build(BuildContext context) {
    return _Group(
      title: '自动排除的目录',
      info: '索引时单目录文件数超过 5 万会自动排除，避免拖垮系统资源。取消排除后下次扫描会重新索引该目录。',
      children: [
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
    return RepaintBoundary(child: Container(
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

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 2),
      decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: Pal.line))),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          // 没有图标的行不再留那 23px（= 图标 14 + 间隙 9）的空位。
          //
          // 原来留空位是为了「行首都对齐」：有图标 / 无图标的行，标题都落在
          // 同一个 x 上。代价是「自动化」这类整组都没有图标的行左边挂着一格
          // 空白，标题读起来就是「没靠到左边」——业主 2026-12-24 指出这一处。
          // 现在行的内容一律从卡片内容左缘起，和分组标题同一条线。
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
          if (trailing != null) ...[const SizedBox(width: 12), trailing!],
        ],
      ),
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
              child: Row(
                children: [
                  Icon(Icons.add_circle_outline, size: 14, color: Pal.text4),
                  const SizedBox(width: 9),
                  SizedBox(
                    width: 300,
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
                  const InfoDot(
                      text: '支持 * 和 ?，大小写不敏感；只加规则，不动文件。'),
                ],
              ),
            ),
            for (final r in lib.muteRules)
              _Row(
                icon:
                    r.byName ? Icons.label_outline : Icons.folder_off_outlined,
                title: r.label,
                subtitle:
                    '${r.scopeLabel} · ${r.summary} · 命中 ${byRule[r.id] ?? 0} 项',
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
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
        MediaKind.pdf => Icons.picture_as_pdf_outlined,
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
              style: Tx.faint.copyWith(color: active ? Pal.accent2 : Pal.text3)),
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
                style: Tx.faint.copyWith(color: danger ? Pal.danger : Pal.text2)),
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
      decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: Pal.line))),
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

  Color? _feedbackColor(String? error) =>
      error != null ? Pal.danger : Pal.ok;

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
          info: '超过这个时间没回来就判为超时；允许 ${MetaWriteConfig.minTimeoutSeconds}–${MetaWriteConfig.maxTimeoutSeconds} 秒。',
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
class _PermGroup extends StatefulWidget {
  const _PermGroup({required this.lib});
  final Library lib;

  @override
  State<_PermGroup> createState() => _PermGroupState();
}

class _PermGroupState extends State<_PermGroup> {
  PermReport? _report;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    if (!mounted) return;
    setState(() => _busy = true);
    final report = await LocalService.fetchPerms();
    if (!mounted) return;
    setState(() {
      _report = report;
      _busy = false;
    });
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

  Future<void> _restartService() async {
    final restarted = await ServiceHost.restart();
    if (!restarted) {
      widget.lib.toast('没找到随包的索引服务，用启动器重开一次 Mediary 即可');
      return;
    }
    widget.lib.toast('索引服务已按 Mediary 身份重启，正在重新探测…');
    await Future<void>.delayed(const Duration(milliseconds: 900));
    final ok = await LocalService.probe(force: true);
    if (ok) await widget.lib.connectLocal();
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final r = _report;
    final helper = findHelper();
    final actions = <Widget>[
      if (r != null && r.platform == 'macos')
        _Button(label: '打开「完全磁盘访问权限」', onTap: _grant),
      if (r != null && r.platform == 'linux')
        _Button(label: '复制授权命令', onTap: _grant),
      if (r != null && r.platform == 'windows')
        _Button(label: '查看说明', onTap: _grant),
      if (helper != null) ...[
        const SizedBox(width: 6),
        _Button(label: '重启索引服务', onTap: _busy ? null : _restartService),
      ],
      const SizedBox(width: 6),
      _Button(label: _busy ? '检查中…' : '重新检查', onTap: _busy ? null : _refresh),
    ];

    return _Group(
      title: '磁盘权限',
      caption: r == null
          ? '本机索引服务没连上，暂时看不到权限面。'
          : (r.clean
              ? '扫描范围里每个位置都能读到，无需再做授权。'
              : '有 ${r.denied} 个位置被系统挡住。${grantDeniedHint()}'),
      children: [
        if (r != null && r.boxed)
          _Row(
            icon: Icons.inventory_2_outlined,
            title: '当前是沙盒化运行',
            subtitle: r.flatpak
                ? 'Flatpak 默认只给家目录。授权：flatpak override --user --filesystem=home com.nocc.mediary'
                : r.snap
                    ? 'Snap 需要在接口里连 :home 与 :removable-media。'
                    : 'App Sandbox 是开着的，全盘索引读不到任意路径；桌面版发布包应显式关掉它。',
            trailing: const SizedBox.shrink(),
          ),
        if (r != null)
          for (final item in r.items)
            _Row(
              // 可读的行首不再挂圆形打勾：右边那颗状态胶囊已经写着「可读」，
              // 同一个结论画两遍。只有「被拒绝 / 无法判断」才需要行首的警示图标。
              icon: item.read
                  ? null
                  : item.denied
                      ? Icons.lock_outline
                      : Icons.help_outline,
              title: '${item.label}  ·  ${item.path}',
              subtitle: item.explain,
              trailing: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: item.read
                      ? Pal.okSurface
                      : item.denied
                          ? Pal.dangerSurface
                          : Pal.veilHover,
                  borderRadius: BorderRadius.circular(Radii.pill),
                ),
                child: Text(
                  item.statusLabel,
                  style: Tx.faint.copyWith(
                    color: item.read
                        ? Pal.ok
                        : item.denied
                            ? Pal.danger
                            : Pal.text3,
                  ),
                ),
              ),
            ),
        const SizedBox(height: 10),
        Row(children: actions),
      ],
    );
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
