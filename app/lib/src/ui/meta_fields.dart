// MED-IARY CONTRACT
// 职责：维护 meta_fields.dart 已声明的公开接口及其现有单一职责。
// 边界：构建层只装配与呈现；重活进调度器/isolate，监听与控制器随生命周期释放。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

import 'package:flutter/material.dart';

import '../models.dart';
import '../theme.dart';

/// 一行只读字段。
///
/// 信息面板和灯箱右栏都只读这一份：同一个文件在两处必须给出同样的标签、
/// 同样的值与同样的单位。以前两边各写一列 if，结果「尺寸 / 分辨率」
/// 「Hz / kHz」「相机 / 拍摄设备」各说各的——同一个事实四种写法。
class MetaField {
  const MetaField(
    this.label,
    this.value, {
    this.unit,
    this.mono = false,
    this.oneLine = false,
    this.priority = 0,
  });

  final String label;
  final String value;

  /// 和值分开渲染的单位（kHz / kbps / 页…）。值本身就带单位时留空，
  /// 免得出现「2.49 MB MB」。
  final String? unit;

  /// 等宽：MIME、内容签名这类要逐字核对的串。
  final bool mono;

  /// 单行省略（长路径、长签名）。false 表示允许折行。
  final bool oneLine;

  /// 取值优先级：同一标签有多个候选时只留最大的一条。
  ///
  /// 「分辨率」就是这个机制：索引里的像素尺寸（`pixelWidth`）优先，
  /// 缩略图解码出的逻辑尺寸（`width`）只做兜底。以前两边各挑一个，
  /// 于是同一张图在信息面板叫「尺寸」、在灯箱右栏叫「分辨率」。
  final int priority;
}

/// 一组字段 + 它的分组标题。分组没有相关字段时整组不出现。
class MetaGroup {
  const MetaGroup(this.id, this.title, this.fields);

  /// 稳定标识：折叠状态按它记偏好，切文件、切视图都不变。
  final String id;
  final String title;
  final List<MetaField> fields;
}

/// 输入一个文件，输出「分组 → 字段行」。
///
/// 两处 UI 都只负责排版，不再各自决定「哪些字段该出现、叫什么名字」。
/// 字段取两边的并集；某个分组只在它的字段真的存在时才生成：
/// 音频文件没有「拍摄信息」，纯文本没有「分辨率」，照片没有「音频」。
///
/// 位置（盘名 / 文件夹）不在这里：设计稿把路径放进了「本机位置」卡
/// （20:47），面板不再重复一行「所在文件夹」。
List<MetaGroup> metaGroupsOf(MediaItem item) {
  final file = <MetaField>[
    // 类型只读维持元数据/分类结论，格式读真格式（brand/签名），
    // 判不出明示按后缀（2027-01-01 业主定，见 MediaItem.typeLabel）。
    MetaField('类型', item.typeLabel),
    MetaField('MIME', item.mime, mono: true),
    MetaField('大小', humanSize(item.size)),
    if (item.shotAt != null) MetaField('拍摄时间', fmtDateTime(item.shotAt!)),
    MetaField('修改时间', fmtDateTime(item.modified)),
    if (item.duration != null && item.duration! > 0)
      MetaField('时长', fmtDur(item.duration!)),
  ];
  // 分辨率：像素尺寸优先，解码出的逻辑尺寸兜底（去重在 [_dedupe] 里做）。
  if (item.pixelWidth != null && item.pixelHeight != null) {
    file.add(MetaField('分辨率', '${item.pixelWidth} × ${item.pixelHeight}',
        priority: 2));
  }
  if (item.width != null && item.height != null) {
    file.add(MetaField('分辨率', '${item.width} × ${item.height}', priority: 1));
  }
  // 内容签名是所有文件都有的身份串，放在基本信息里；它不属于「文档」，
  // 否则每张图片都会多出一个只有一行的分组。
  if (item.signature != null) {
    file.add(MetaField('内容签名', item.signature!, mono: true, oneLine: true));
  }

  final shot = <MetaField>[
    if (item.camera != null && item.camera!.trim().isNotEmpty)
      MetaField('拍摄设备', item.camera!),
    if (item.orientation != null)
      MetaField('朝向', _orientation(item.orientation!)),
    if (item.temperature != null)
      MetaField('冷暖', _temperature(item.temperature!)),
    if (item.luma != null) MetaField('明度', '${item.luma}'),
  ];

  final audio = item.audio;
  final sound = <MetaField>[
    // 解码失败明示（2027-01-01）：结构化错误码直出，不装无波形正常。
    if (item.decodeError != null)
      MetaField('解码状态', '失败 · ${item.decodeError!.code.wire}'),
    if (audio?.artist != null) MetaField('艺人', audio!.artist!),
    if (audio?.album != null) MetaField('专辑', audio!.album!),
    if (audio?.bitrateKbps != null)
      MetaField('码率', '${audio!.bitrateKbps}', unit: 'kbps'),
    // 采样率统一成 kHz（44.1 kHz），不再一处 Hz、一处 kHz。
    if (audio?.sampleRate != null)
      MetaField('采样率', (audio!.sampleRate! / 1000).toStringAsFixed(1),
          unit: 'kHz'),
    if (audio?.channels != null)
      MetaField('声道', '${audio!.channels}', unit: '声道'),
    if (audio?.loudness != null)
      MetaField('响度', '${audio!.loudness}', unit: '/ 100'),
  ];

  final doc = <MetaField>[
    if (item.pages != null) MetaField('页数', '${item.pages}', unit: '页'),
    if (item.lineCount != null) MetaField('行数', '${item.lineCount}', unit: '行'),
    if (item.language != null) MetaField('语言', item.language!),
  ];

  final groups = <MetaGroup>[];
  void add(String id, String title, List<MetaField> rows) {
    final kept = _dedupe(rows);
    if (kept.isNotEmpty) groups.add(MetaGroup(id, title, kept));
  }

  add('basic', '基本信息', file);
  add('shot', '拍摄信息', shot);
  add('audio', '音频', sound);
  add('doc', '文档', doc);
  return groups;
}

/// 同名标签只留优先级最高的一条；顺序按第一次出现的位置。
List<MetaField> _dedupe(List<MetaField> rows) {
  final byLabel = <String, MetaField>{};
  for (final row in rows) {
    final kept = byLabel[row.label];
    if (kept == null || row.priority > kept.priority) byLabel[row.label] = row;
  }
  return byLabel.values.toList(growable: false);
}

String _orientation(String v) =>
    v == 'landscape' ? '横' : (v == 'portrait' ? '竖' : '方');

String _temperature(String v) =>
    v == 'warm' ? '偏暖' : (v == 'cool' ? '偏冷' : '中性');

/// 字段排版（信息面板与灯箱右栏共用的一套，照 Figma「只读元数据」那一行）：
///
/// * 标签：固定 64 宽、11 / 400，`Pal.text2`；
/// * 标签与值：**左右两栏**，间距 10；
/// * 字段值：12 / 400，`Pal.text`，行高 1.5；单位 10px `Pal.text3`，跟在值后；
/// * 行距：每行上下 5——行高由内容撑开，长值折行时标签仍对齐第一行。
///
/// 以前这里是「标签在上、值在下」的两行式：一行占两份行高，同样一屏能看到的
/// 字段少一半，标签还各自换行对不齐。改成左右两栏后标签右缘是一条直线，
/// 值从同一个 x 起步，扫读只剩纵向一条动线。
class MetaFieldView extends StatelessWidget {
  const MetaFieldView(this.field, {super.key, this.inset = 12});
  final MetaField field;

  /// 行内左右缩进。默认 12：字段行自己带缩进（面板里的内容顶格，缩进是行的）。
  ///
  /// 放进卡片时传 0——卡片的 padding 已经给了 12，行再缩一次就会和卡里
  /// 别的行（可编辑那一组）差出一档，同一张卡里的两栏对不齐。
  final double inset;

  /// 标签栏宽。行与行靠它对齐，不要在调用点再写别的宽度。
  static const double labelWidth = 64;

  /// 标签与值之间的间距。
  static const double labelGap = 10;

  /// 标签字号。标签栏宽按它缩放，两个常量必须一起读。
  static const double labelFontSize = 11;

  /// 两栏并排时，值那一栏至少要有这么宽。
  ///
  /// 比这更窄就说明「标签 + 值」挤不进当前宽度：灯箱右栏 268 宽、字号 200%
  /// 时标签要 128、值只剩 90（两三个字），标签还会被截成「修…」「分…」。
  /// 这时改成「标签在上、值在下」，标签和值都读得全。
  static const double minValueWidth = 120;

  /// 标签字：11 / 400。设计稿是 `#8A8A93`（介于 `Pal.text2` 与 `Pal.text3` 之间，
  /// 主题里没有正好这一档），取 `Pal.text3`：值那一栏取 `Pal.text2`，两级差保持住。
  static TextStyle get labelStyle =>
      Tx.faint.copyWith(fontSize: labelFontSize, fontWeight: FontWeight.w400, height: 17 / labelFontSize, color: Pal.text3);

  @override
  Widget build(BuildContext context) {
    final span = TextSpan(
      text: field.value,
      // 只读字段的值是 `#A1A1AA`（= `Pal.text2`），比标签亮一级；可编辑那一组的
      // 值是 `#F4F4F5`（= `Pal.text`），在 meta_editor 里。
      style: field.mono
          ? Tx.mono.copyWith(color: Pal.text2)
          : Tx.body2.copyWith(color: Pal.text2),
      children: field.unit == null
          ? null
          : <InlineSpan>[
              TextSpan(
                text: ' ${field.unit}',
                style: Tx.faint.copyWith(color: Pal.text3),
              ),
            ],
    );
    final value = field.oneLine
        ? Tooltip(
            message: field.value,
            child: Text.rich(span, maxLines: 1, overflow: TextOverflow.ellipsis),
          )
        : Text.rich(span);
    // 标签栏宽跟着字号放大：它回答的是「给这一列标签留多宽」，正比于字的大小。
    final labelW = labelWidth *
        (MediaQuery.textScalerOf(context).scale(labelFontSize) / labelFontSize);
    return LayoutBuilder(builder: (context, box) {
      if (box.maxWidth - labelW - labelGap < minValueWidth) {
        return Padding(
          padding: EdgeInsets.symmetric(vertical: 5, horizontal: inset),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(field.label,
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: labelStyle),
              const SizedBox(height: 2),
              value,
            ],
          ),
        );
      }
      return Padding(
        padding: EdgeInsets.symmetric(vertical: 5, horizontal: inset),
        child: Row(
          // 与可编辑行同口径：基线对齐，标签与值的字落在同一条线上。
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            SizedBox(
              width: labelW,
              child: Text(
                field.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: labelStyle,
              ),
            ),
            const SizedBox(width: labelGap),
            Expanded(child: value),
          ],
        ),
      );
    });
  }
}
