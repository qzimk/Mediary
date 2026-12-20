import 'package:flutter/material.dart';

import '../models.dart';
import '../theme.dart';

/// 载入占位：一块**单色**中性面，尺寸与真实画面完全一致。
///
/// 这个组件以前叫 `Shimmer`（扫光），先后有两版实现：
/// * 第一版是动画扫光：一段按帧推进的高光，只要它在屏上，引擎就一直在出帧，
///   画面完全静止时也照样满帧；
/// * 第二版改成「按每条自己的主色压暗后做的静态渐变」：不再出帧了，但同一屏
///   几十张卡就是几十套渐变，颜色按文件名/平均色算出来却**不携带任何信息**
///   ——看的不是这张图的内容，只是让空位「好看一点」。这就是「静态扫光」。
///
/// 现在只保留一个真实信息：索引期就解码好的平均明度。它决定这块占位偏深还是
/// 偏浅，于是「这张图很暗」在占位期就能看出来，图到货时不产生明度跳变。
/// 一档一个颜色，不渐变、不取色相、不做动画。
///
/// 几何：无子节点的 [Container] 会撑满调用方给的槽位，与 `BoxFit.cover`
/// 铺满同一槽位的真实图同尺寸，所以图到货不产生位移。
class MediaPlaceholder extends StatelessWidget {
  const MediaPlaceholder({super.key, this.item});

  /// 取明度用的条目。为空时退化成中间那档中性面。
  final MediaItem? item;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: ColoredBox(color: placeholderTone(item)),
    );
  }
}

/// 三档中性面，对齐底色层级 bg1 / bg2 / bg3：占位永远比卡片底纸亮一档，
/// 用户才看得出「这里将来会有一张图」，而不是「这里少了一块」。
const Color _toneDark = Pal.bg1;
const Color _toneMid = Pal.bg2;
const Color _toneLight = Pal.bg3;

/// 暗图给最深的一档，亮图给最浅的一档，其余居中。
///
/// 只用明度、不用平均色：按色相取色正是上一版最重的「AI 味」来源。
Color placeholderTone(MediaItem? item) {
  final luma = item?.luma;
  if (luma == null) return _toneMid;
  if (luma >= 62) return _toneLight;
  if (luma <= 34) return _toneDark;
  return _toneMid;
}
