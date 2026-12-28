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
  other('其它可打开', '看名与描述');

  const MediaCenter(this.label, this.hint);
  final String label;
  final String hint;
}

/// Presentation / slide formats. These are shown as a page, so they belong to
/// the visual centre even though the file itself is a container.
const Set<String> kPresentationExts = {
  'ppt', 'pptx', 'pps', 'ppsx', 'key', 'odp',
};

/// Reading / editing documents. No page-faithful renderer, so they stay in the
/// "other" centre where the description leads.
const Set<String> kReadingExts = {
  'doc', 'docx', 'rtf', 'odt', 'epub', 'xls', 'xlsx', 'ods',
};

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
    case MediaKind.pdf:
    case MediaKind.model:
      return MediaCenter.visual;
    case MediaKind.audio:
      return MediaCenter.audio;
    case MediaKind.office:
      return kPresentationExts.contains(ext)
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
          : (kReadingExts.contains(ext) ? '文稿' : '文档'));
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
  // 其它可打开（2026-12-28 业主定：文本从文稿里分出来独立栏位，
  // 设计稿、工程文件各有栏位，不用「其它文件」笼统概括）
  prose('prose', '文稿', MediaCenter.other),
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
    case MediaKind.pdf:
      return MediaGroup.showcase;
    case MediaKind.model:
      return MediaGroup.model;
    case MediaKind.audio:
      return MediaGroup.audio;
    case MediaKind.office:
      if (kPresentationExts.contains(ext)) return MediaGroup.showcase;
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
