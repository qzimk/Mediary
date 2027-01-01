// MED-IARY CONTRACT
// 职责：维护 placeholder.dart 已声明的公开接口及其现有单一职责。
// 边界：只放设计令牌与通用视觉原语，不承载业务状态或文件访问。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

import 'package:flutter/material.dart';

import '../models.dart';
import '../theme.dart';
import 'package:flutter_svg/flutter_svg.dart';

import 'app_icon_assets.dart';
import 'tokens.dart';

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
  const MediaPlaceholder({super.key, this.item, this.topLabel});

  /// 取明度用的条目。为空时退化成中间那档中性面。
  final MediaItem? item;

  /// 图标上方的小读数（如文本「128 行」，2026-12-31 业主定）：
  /// 与图标、扩展名同轴纵向排（读数上 / 图标中 / 扩展名下），
  /// 不再右上角悬浮胶囊——小卡里胶囊必压住中心扩展名。
  final String? topLabel;

  @override
  Widget build(BuildContext context) {
    // 三态之一（缩略图/软件图标/占位图，2026-12-28 业主定）：没加载出
    // 缩略图的图片、视频等所有类型都上占位图，给预期、增信息量——
    // 中心类型图标 + 扩展名。标签不放左下角：卡片信息层（文件名/大小）
    // 就压在底部，左下标签必重合；中心偏上排，底部整段让给信息层。
    return IgnorePointer(
      child: ColoredBox(
        color: placeholderTone(item),
        child: item == null
            ? null
            : LayoutBuilder(builder: (context, c) {
                final small = c.maxWidth < 64 || c.maxHeight < 64;
                return Align(
                  alignment: const Alignment(0, -0.18),
                  // 矮槽/大字号整轴等比缩（2026-12-31 实测 90×40 底
                  // 溢出 3px）：读数+图标+扩展名固有高超槽高时
                  // scaleDown 缩小不爆 RenderFlex，版式同轴不变。
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (topLabel != null) ...[
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 5, vertical: 2),
                            decoration: BoxDecoration(
                                color: Pal.mediaWellFaint,
                                borderRadius:
                                    BorderRadius.circular(Radii.chip)),
                            child: Text(topLabel!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: small ? 8.5 : 9.5,
                                    height: 1,
                                    color: Pal.text3, shadows: const [])),
                          ),
                          SizedBox(height: small ? 4 : 7),
                        ],
                        // 骨架不带投影（2026-12-31 业主实测 PNG 骨架图标
                        // 下一团黑影压扩展名）：图标字形投影会从祖先
                        // IconTheme 继承进来，组件层显式切断，任何容器
                        // 都不许给骨架加影——骨架是单色中性面，投影
                        // 不携带信息，只糊住扩展名。
                        Icon(item!.kind.icon,
                            size: small ? 14 : 34,
                            color: Pal.text4,
                            shadows: const []),
                        // 类型文字大卡小卡都有（2026-12-31 业主定）：小卡
                        // 字号与 AppIconFace 小卡条带同档 9，不再只画图标。
                        if (item!.ext.isNotEmpty) ...[
                          SizedBox(height: small ? 3 : 6),
                          Text(item!.formatLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: small ? 9 : 10,
                                  height: 1,
                                  color: Pal.text3,
                                  letterSpacing: small ? 0.8 : 1.2, shadows: const [])),
                        ],
                      ],
                    ),
                  ),
                );
              }),
      ),
    );
  }
}

/// 内置真应用图标（2026-12-28 业主纠正）：自备图标不许自绘假图，
/// 必须是网上搜到的真应用图标（官方产品图标/App Store artwork/官方
/// 站点图标，来源见 assets/app_icons/SOURCES.md）。
///
/// 只在缩略图**定论出不来**时才出现：能出缩略图的先等缩略图替掉
/// 骨架占位，不能出的才落图标。本机已装软件的真图标（服务端抽取）
/// 优先于这里的业内标准软件真图。
class BundledAppIcon extends StatelessWidget {
  const BundledAppIcon({super.key, required this.item});
  final MediaItem item;

  @override
  Widget build(BuildContext context) {
    // 图标与条带文字读真格式：.mp4 里是 M4V 就按 M4V 找图标/写字。
    final ext = item.formatExt;
    // 音视频定论出不来帧/波形时的应用回退（2027-01-01 全系统审计）：
    // 此前 kExtStandardApp 无一音视频条目，vlc.png 打包了却永远用不上，
    // 工程 RAW 等无解码格式只能停骨架。默认仍帧/波形优先（业主定），
    // 这里只在调用方已定论无图时出现。
    final app = kExtStandardApp[ext] ??
        (item.kind == MediaKind.video || item.kind == MediaKind.audio
            ? 'vlc'
            : item.kind == MediaKind.image
                ? 'photos'
                : null);
    final asset = app == null ? null : kBundledAppIconAsset[app];
    if (asset == null) return MediaPlaceholder(item: item);
    return AppIconFace(
      ext: ext,
      icon: asset.endsWith('.svg')
          ? SvgPicture.asset(asset, fit: BoxFit.contain)
          : Image.asset(asset, fit: BoxFit.contain, cacheWidth: 256),
    );
  }
}

/// 三档中性面，对齐底色层级 bg1 / bg2 / bg3：占位永远比卡片底纸亮一档，
/// 用户才看得出「这里将来会有一张图」，而不是「这里少了一块」。
Color get _toneDark => Pal.bg1;
Color get _toneMid => Pal.bg2;
Color get _toneLight => Pal.bg3;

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

/// 应用图标面：顶部扩展名条带 + 分界线 + 下方居中图标。小卡统一走
/// 这里（内置图标与本机抽取图标同版式），改一次处处跟随。
///
/// 文字与图标硬分界（2026-12-31 业主定）：旧版同层叠放靠缩放避让，
/// 58px 方格净距只剩 2.6px、矮槽直接重合、大图标视觉上压字。现文字
/// 独占顶部条带、图标只在分界线以下的剩余区居中缩放，布局上不可能
/// 侵入文字区，与图标大小、界面比例无关。
class AppIconFace extends StatelessWidget {
  const AppIconFace({super.key, required this.ext, required this.icon});
  final String ext;
  final Widget icon;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(color: Pal.bg2),
      child: LayoutBuilder(builder: (context, c) {
        // 三档（2026-12-31 业主回调）：旧 16/20 条带+7.5/8.5 字压得
        // 太小，低于设计系统最小字号 faint=10 还多。大卡条带 28、
        // 字 11.5；宽矮槽 20/10；58 小卡 18/9（再大图标区没了）。
        final large = c.maxWidth >= 96 && c.maxHeight >= 96;
        final small = c.maxWidth < 72;
        final headerH = large ? 28.0 : (small ? 18.0 : 20.0);
        final fontSize = large ? 11.5 : (small ? 9.0 : 10.0);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (ext.isNotEmpty) ...[
              SizedBox(
                height: headerH,
                child: Padding(
                  // 格式文字居中（2026-12-31 业主定）：与下方居中图标
                  // 同轴，版面更平衡。左内距多 1 抵 letterSpacing
                  // 尾随间距，否则视觉中心偏左半个字距。
                  padding: const EdgeInsets.only(left: 5, right: 4),
                  child: Align(
                    alignment: Alignment.center,
                    child: Text(ext.toUpperCase(),
                        maxLines: 1,
                        textAlign: TextAlign.center,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: fontSize,
                            height: 1,
                            color: Pal.text4,
                            letterSpacing: 1, shadows: const [])),
                  ),
                ),
              ),
              Container(height: 1, color: Pal.line),
            ],
            Expanded(
              child: LayoutBuilder(builder: (context, ic) {
                // 图标上方间距（2027-01-01 业主定）：稍小宽高容器
                // 图标不许太靠上，图标顶到分界线的间距至少等于
                // 分界线到上方文字底端的间距（条带内文字居中，
                // 即 (headerH-fontSize)/2）；装不下就缩图标，
                // 不许吃掉这段呼吸。
                final minTopGap = ext.isEmpty ? 0.0 : (headerH - fontSize) / 2;
                final availH = ic.maxHeight - (large ? 56 : 0);
                var side =
                    (ic.maxWidth < ic.maxHeight ? ic.maxWidth : ic.maxHeight) *
                        (large ? 0.52 : 0.58);
                final maxSide = availH - minTopGap * 2;
                if (side > maxSide) side = maxSide < 0 ? 0 : maxSide;
                // 大卡图标上移（2027-01-01 业主定）：大卡底部压着
                // 文件名/大小信息层，图标按全高居中视觉偏下、挤向
                // 信息层；大卡在信息层以上的上方区域居中（与占位图
                // 中心偏上同口径），小卡无底部信息层保持正中。
                return Padding(
                  // 底部预留信息层高度（文件名+大小两行约 56）再居中，
                  // 图标中心落在上方区域正中，不靠对齐系数凑偏移。
                  padding: EdgeInsets.only(
                      top: minTopGap, bottom: (large ? 56 : 0) + minTopGap),
                  child: Center(
                    child: SizedBox.square(
                      dimension: side < 0 ? 0 : side,
                      child: icon,
                    ),
                  ),
                );
              }),
            ),
          ],
        );
      }),
    );
  }
}
