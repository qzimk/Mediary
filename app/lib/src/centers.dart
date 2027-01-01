// MED-IARY CONTRACT
// 职责：Three presentation centres (目标书 v3.3).
// 边界：只修改本文件职责内逻辑；跨文件行为变化须同步调用方、实现与测试。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// Three presentation centres (目标书 v3.3).
///
/// The split is not "by file format family" but by *how a person consumes it*:
///   visual — look at a thumbnail
///   audio  — click and hear the most recognisable segment
///   other  — read the name and the description, content peek is secondary
///
/// Pure Dart so the rules are unit-testable without a browser.
library;

import 'kinds.dart';

enum MediaCenter {
  visual('视觉', '看缩略图'),
  audio('听觉', '试听片段'),
  other('其它', '看名与描述');

  const MediaCenter(this.label, this.hint);
  final String label;
  final String hint;
}

/// Presentation / slide formats. These are shown as a page, so they belong to
/// the visual centre even though the file itself is a container.
const Set<String> kPresentationExts = {
  'ppt', 'pptx', 'pps', 'ppsx', 'key', 'odp',
};

/// 分页文档（2026-12-31 业主定）：doc/docx 能出第一页排版图（内嵌首页
/// 或 LibreOffice 转 PDF 首页），按「能不能一眼看到版面」归视觉展示文档，
/// 不再留在文稿里看文字透视。odt/rtf 同为分页文档、同一条转换链，一并归入；
/// 分类按能力上限，不按本机装没装 LibreOffice（没装回退应用图标）。
const Set<String> kPageDocExts = {'doc', 'docx', 'odt', 'rtf'};

/// 展示文档全集：演示稿 + 分页文档 + PDF（2027-01-01 业主定
/// PDF 全部收入文档：kind 归 office，靠本表进视觉展示文档，
/// 首页缩略图/mustThumb/分类相关性只认视觉一侧）。
const Set<String> kShowcaseExts = {...kPresentationExts, ...kPageDocExts, 'pdf'};

/// 电子书（2026-12-31 业主定）：需单独打开阅读，另归类，不进文稿。
const Set<String> kEbookExts = {
  'epub', // 开放电子书
  'mobi', 'azw', 'azw3', 'kfx', // Kindle 系（kfx 多为 DRM 容器）
  'fb2', // FictionBook
  'cbz', 'cbr', 'cb7', // 漫画书（图片压缩包）
  'chm', // 帮助文档书
  'djvu', // 扫描书
  'xps', 'oxps', // 微软分页文档书
  'lit', 'pdb', // 老格式（Microsoft Reader / Palm）
};

/// Reading / editing documents without a page-faithful renderer.
const Set<String> kReadingExts = {'xls', 'xlsx', 'ods'};

/// Spreadsheets, described as tables rather than prose.
const Set<String> kTableExts = {'xls', 'xlsx', 'ods'};

/// Classify by kind + extension. Exhaustive and mutually exclusive by
/// construction: anything not explicitly visual or audio falls through to
/// `other`. Kept free of MediaItem so it runs in plain Dart tests.
MediaCenter centerOfKind(MediaKind kind, String ext, {bool? htmlDisplayable}) {
  switch (kind) {
    case MediaKind.image:
    case MediaKind.svg:
    case MediaKind.video:
    case MediaKind.model:
      return MediaCenter.visual;
    case MediaKind.audio:
      return MediaCenter.audio;
    case MediaKind.office:
      return kShowcaseExts.contains(ext)
          ? MediaCenter.visual
          : MediaCenter.other;
    case MediaKind.html:
      // Only a page we can actually render counts as visual. Unknown stays
      // in "other" — 宁可少算一个媒体文件，也不污染欣赏流.
      return htmlDisplayable == true
          ? MediaCenter.visual
          : MediaCenter.other;
    default:
      return MediaCenter.other;
  }
}

/// 类型与分类（中心）是否相关（2027-01-01 业主定：分类选定后，
/// 上面「类型」里无关类型禁用不可选，勾了也没用、混淆视听）。
/// 跨中心的类型两边都相关：视频双归属（视觉照常、听觉收带音轨的），
/// 文档按扩展名分视觉展示文档 / 其它，网页按能不能呈现分视觉 / 其它，
/// 类型这一层没法一刀切，两边都留给用户勾。
bool kindRelevantToCenter(MediaKind kind, MediaCenter center) =>
    switch (kind) {
      MediaKind.image ||
      MediaKind.svg ||
      MediaKind.model =>
        center == MediaCenter.visual,
      MediaKind.video =>
        center == MediaCenter.visual || center == MediaCenter.audio,
      MediaKind.audio => center == MediaCenter.audio,
      MediaKind.office ||
      MediaKind.html =>
        center == MediaCenter.visual || center == MediaCenter.other,
      _ => center == MediaCenter.other,
    };

/// 格式与分类是否相关：比类型更细一层，文档按扩展名精确判定
/// （pptx 只在视觉、xlsx 只在其它）；视频双归属、网页呈现与否
/// 光看扩展名判不了，两边都算相关，不误清用户的勾选。
bool extRelevantToCenter(String ext, MediaCenter center) {
  final kind = extKindMap[ext];
  if (kind == null) return false;
  if (kind == MediaKind.video || kind == MediaKind.html) {
    return kindRelevantToCenter(kind, center);
  }
  return centerOfKind(kind, ext) == center;
}

/// Whether the filename must always be visible on the card.
/// Visual items are recognised by their picture, so hover is enough there.
bool nameAlwaysVisibleIn(MediaCenter center) => center != MediaCenter.visual;

/// Decide whether an HTML file can be presented directly.
///
/// Conservative on purpose: an app shell that only mounts JavaScript, or a
/// page whose body depends on external bundles, cannot be shown as content.
/// Returns null when the peek is too short to judge.
bool? htmlLooksDisplayable(String? peek) {
  if (peek == null) return null;
  final text = peek.trim();
  if (text.length < 24) return null;
  final lower = text.toLowerCase();

  final hasDoc = lower.contains('<!doctype html') || lower.contains('<html');
  if (!hasDoc) return null;

  // App shells: a mount node plus script tags, no real markup to look at.
  final mountOnly = RegExp(r'<div\s+id="(root|app|__next)"\s*>\s*</div>')
      .hasMatch(lower);
  if (mountOnly) return false;

  // External bundles mean the visible page is produced at runtime.
  final externalScript =
      RegExp(r'<script[^>]+src=').hasMatch(lower);
  final hasBody = lower.contains('<body');
  if (!hasBody) return null;

  final bodyStart = lower.indexOf('<body');
  final body = lower.substring(bodyStart);
  // Strip tags to see whether any presentable text/graphics remain.
  final stripped = body
      .replaceAll(RegExp(r'<script[\s\S]*?</script>'), ' ')
      .replaceAll(RegExp(r'<style[\s\S]*?</style>'), ' ')
      .replaceAll(RegExp(r'<[^>]*>'), ' ')
      .trim();
  final hasMedia = RegExp(r'<(img|svg|canvas|video|picture)').hasMatch(body);
  if (externalScript && stripped.length < 40 && !hasMedia) return false;
  return stripped.length >= 24 || hasMedia;
}

/// Short human description used as the *primary* line on "other" cards.
String describeKind(MediaKind kind, String ext, {String? language, int? lineCount}) {
  final parts = <String>[];
  switch (kind) {
    case MediaKind.code:
      parts.add(language ?? '代码');
      if (lineCount != null) parts.add('$lineCount 行');
    case MediaKind.markdown:
      parts.add('文档');
      if (lineCount != null) parts.add('$lineCount 行');
    case MediaKind.json:
      parts.add('数据');
    case MediaKind.csv:
      parts.add('表格');
      if (lineCount != null) parts.add('$lineCount 行');
    case MediaKind.html:
      parts.add('网页源码');
    case MediaKind.font:
      parts.add('字体');
    case MediaKind.archive:
      parts.add('压缩包');
    case MediaKind.design:
      parts.add('设计稿');
    case MediaKind.office:
      parts.add(kTableExts.contains(ext)
          ? '表格'
          : kEbookExts.contains(ext)
              ? '电子书'
              : kShowcaseExts.contains(ext)
                  ? '展示文档'
                  : '文稿');
    default:
      parts.add(kind.label);
  }
  return parts.join(' · ');
}

/// ── 中心内部的类型分组 ──
///
/// 三中心是主线，但**不是把同一中心里的东西糊成一面墙**。图片、视频、展示文档、
/// 可展示网页、三维模型各有各的浏览节奏，必须各自成组、各自可单独查看。
/// 分组只在中心内部生效，绝不跨中心混排。
enum MediaGroup {
  // 视觉中心
  image('image', '图片', MediaCenter.visual),
  video('video', '视频', MediaCenter.visual),
  showcase('showcase', '展示文档', MediaCenter.visual),
  web('web', '可展示网页', MediaCenter.visual),
  model('model', '三维模型', MediaCenter.visual),
  // 听觉中心
  audio('audio', '音频', MediaCenter.audio),
  videoAudio('videoAudio', '视频', MediaCenter.audio),
  // 其它（2026-12-28 业主定：文本从文稿里分出来独立栏位，
  // 设计稿、工程文件各有栏位，不用「其它文件」笼统概括）
  prose('prose', '文稿', MediaCenter.other),
  ebook('ebook', '电子书', MediaCenter.other),
  text('text', '文本', MediaCenter.other),
  design('design', '设计稿', MediaCenter.other),
  project('project', '工程文件', MediaCenter.other),
  code('code', '代码', MediaCenter.other),
  data('data', '数据与表格', MediaCenter.other),
  webSource('webSource', '网页源码', MediaCenter.other),
  font('font', '字体', MediaCenter.other),
  archive('archive', '压缩包', MediaCenter.other),
  misc('misc', '其它文件', MediaCenter.other);

  const MediaGroup(this.id, this.label, this.center);
  final String id;
  final String label;
  final MediaCenter center;
}

/// Ordered groups of one centre, used for section order and the chip row.
List<MediaGroup> groupsOfCenter(MediaCenter center) =>
    MediaGroup.values.where((g) => g.center == center).toList();

/// Classify into a group. Always consistent with [centerOfKind]: a group's
/// declared centre is the centre the item lands in.
MediaGroup groupOfKind(MediaKind kind, String ext, {bool? htmlDisplayable}) {
  switch (kind) {
    case MediaKind.image:
    case MediaKind.svg:
      return MediaGroup.image;
    case MediaKind.video:
      return MediaGroup.video;
    case MediaKind.model:
      return MediaGroup.model;
    case MediaKind.audio:
      return MediaGroup.audio;
    case MediaKind.office:
      if (kShowcaseExts.contains(ext)) return MediaGroup.showcase;
      if (kEbookExts.contains(ext)) return MediaGroup.ebook;
      return kTableExts.contains(ext) ? MediaGroup.data : MediaGroup.prose;
    case MediaKind.html:
      return htmlDisplayable == true ? MediaGroup.web : MediaGroup.webSource;
    case MediaKind.code:
      return MediaGroup.code;
    case MediaKind.markdown:
    case MediaKind.text:
      // 文本独立栏位，不再藏在「文稿」里（2026-12-28 业主定）。
      return MediaGroup.text;
    case MediaKind.design:
      return MediaGroup.design;
    case MediaKind.project:
      return MediaGroup.project;
    case MediaKind.json:
    case MediaKind.csv:
      return MediaGroup.data;
    case MediaKind.font:
      return MediaGroup.font;
    case MediaKind.archive:
      return MediaGroup.archive;
    default:
      return MediaGroup.misc;
  }
}
