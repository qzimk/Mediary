// Pure-Dart acceptance checks for PRD 2.2 v3.3 (three centres) and the audio
// audition algorithm. Runs without a browser:
//   dart run tool/center_check.dart
//
// Classification is exercised through `centerOfKind`, which is exactly what the
// UI's `centerOf(MediaItem)` delegates to, so these assertions cover the real
// routing rule rather than a copy of it.
import '../lib/src/centers.dart';
import '../lib/src/kinds.dart';
import '../lib/src/imps/audition.dart';

int failures = 0;
void check(String name, bool ok) {
  if (!ok) failures++;
  print('${ok ? 'OK  ' : 'FAIL'}  $name');
}

MediaCenter centre(String name, {bool? html}) => centerOfKind(
      kindForName(name),
      extOf(name),
      htmlDisplayable: html,
    );

void main() {
  // ── visual centre ──
  for (final n in ['a.jpg', 'b.png', 'c.webp', 'd.svg', 'e.mp4', 'f.mov',
      'g.pdf', 'h.glb', 'i.obj', 'j.stl', 'k.ppt', 'l.pptx']) {
    check('visual: $n', centre(n) == MediaCenter.visual);
  }
  // 3D models are visual — they must render a thumbnail.
  check('3D model is visual', centre('mesh.fbx') == MediaCenter.visual);
  // Presentation decks count as visual.
  check('keynote deck is visual', centre('talk.key') == MediaCenter.visual);

  // ── audio centre: never in the cover wall ──
  for (final n in ['s.mp3', 's.wav', 's.flac', 's.m4a', 's.aac', 's.ogg']) {
    check('audio: $n', centre(n) == MediaCenter.audio);
  }

  // ── other centre: code and reading docs never sit with media ──
  for (final n in ['m.dart', 'm.py', 'm.js', 'm.json', 'm.md', 'm.txt',
      'm.csv', 'm.xlsx', 'm.zip', 'm.ttf', 'm.epub', 'm.psd']) {
    check('other: $n', centre(n) == MediaCenter.other);
  }

  // ── HTML: displayable only when proven, otherwise "other" ──
  check('html unknown -> other', centre('p.html') == MediaCenter.other);
  check('html app shell -> other', centre('p.html', html: false) == MediaCenter.other);
  check('html displayable -> visual', centre('p.html', html: true) == MediaCenter.visual);

  check('app shell detected',
      htmlLooksDisplayable('<html><body><div id="root"></div>'
          '<script src="assets/main.dart.js"></script></body></html>') == false);
  check('article page detected',
      htmlLooksDisplayable('<html><body><h1>标题</h1>'
          '<p>${'正文内容。' * 60}</p><img src="a.jpg"></body></html>') == true);
  check('truncated peek stays unknown',
      htmlLooksDisplayable('<html><head><meta charset="utf-8">') == null);

  // ── naming visibility: audio + other always show the filename ──
  check('visual name may be hover-only', !nameAlwaysVisibleIn(MediaCenter.visual));
  check('audio name always visible', nameAlwaysVisibleIn(MediaCenter.audio));
  check('other name always visible', nameAlwaysVisibleIn(MediaCenter.other));

  // ── description is the primary line for "other" ──
  check('code description',
      describeKind(MediaKind.code, 'dart', language: 'Dart', lineCount: 120) == 'Dart · 120 行');
  check('page doc description', describeKind(MediaKind.office, 'docx') == '展示文档');
  check('ebook description', describeKind(MediaKind.office, 'epub') == '电子书');
  check('table description', describeKind(MediaKind.office, 'xlsx') == '表格');

  // ── audition: silence must never win ──
  final silenceThenSound = <double>[
    ...List<double>.filled(400, 0.01),
    ...List.generate(300, (i) => 0.4 + 0.5 * (i % 7) / 7),
  ];
  final a = pickAudition(silenceThenSound, 100);
  check('audition skips leading silence', a.startSeconds > 30);
  check('audition lands in the loud part', a.startSeconds >= 35 && a.endSeconds <= 80);

  // Constant hum: loud but uninformative — dynamics should beat raw energy.
  final hum = List<double>.filled(400, 0.85);
  final varied = List.generate(400, (i) => i < 200 ? 0.85 : (i % 9 == 0 ? 0.9 : 0.15));
  final b = pickAudition([...hum.sublist(0, 200), ...varied.sublist(200)], 100);
  check('audition prefers dynamics over steady hum', b.startSeconds >= 40);

  // Short clip: whole thing is the audition.
  final short = pickAudition(List.generate(40, (i) => 0.5), 5);
  check('short clip uses full length', short.startSeconds == 0 && short.endSeconds == 5);

  // Envelope reduction preserves peaks and normalises.
  final env = envelopeFromSamples(List.generate(10000, (i) => i == 5000 ? 1.0 : 0.1), 100);
  check('envelope bucket count', env.length == 100);
  check('envelope normalised to 1', (env.reduce((x, y) => x > y ? x : y) - 1.0).abs() < 1e-9);
  check('envelope keeps the spike', env[50] > 0.9);
  check('quiet buckets stay low', env[10] < 0.3);

  // ── exhaustiveness: every kind maps to exactly one centre ──
  var mapped = 0;
  for (final k in MediaKind.values) {
    final c = centerOfKind(k, '');
    if (c == MediaCenter.visual || c == MediaCenter.audio || c == MediaCenter.other) mapped++;
  }
  check('every kind has exactly one centre', mapped == MediaKind.values.length);

  // ── 中心内部仍按类型分组，绝不糊成一面墙 ──
  check('visual centre keeps separate types',
      groupsOfCenter(MediaCenter.visual).length >= 5);
  check('image group', centre('a.jpg') == MediaCenter.visual &&
      groupOfKind(kindForName('a.jpg'), 'jpg') == MediaGroup.image);
  check('video group', groupOfKind(kindForName('a.mp4'), 'mp4') == MediaGroup.video);
  check('pdf is showcase', groupOfKind(kindForName('a.pdf'), 'pdf') == MediaGroup.showcase);
  check('pptx is showcase', groupOfKind(kindForName('a.pptx'), 'pptx') == MediaGroup.showcase);
  check('displayable html is web',
      groupOfKind(kindForName('a.html'), 'html', htmlDisplayable: true) == MediaGroup.web);
  check('html source is separate from displayable web',
      groupOfKind(kindForName('a.html'), 'html') == MediaGroup.webSource);
  check('model group', groupOfKind(kindForName('a.stl'), 'stl') == MediaGroup.model);
  check('code group', groupOfKind(kindForName('a.dart'), 'dart') == MediaGroup.code);
  // 2026-12-31：分页文档归视觉展示文档，epub 独立电子书栏，设计稿不进视觉。
  check('docx showcase visual',
      centre('a.docx') == MediaCenter.visual &&
          groupOfKind(kindForName('a.docx'), 'docx') == MediaGroup.showcase);
  check('doc/odt/rtf showcase',
      ['doc', 'odt', 'rtf'].every((e) =>
          groupOfKind(kindForName('a.$e'), e) == MediaGroup.showcase));
  check('epub ebook group other',
      centre('a.epub') == MediaCenter.other &&
          groupOfKind(kindForName('a.epub'), 'epub') == MediaGroup.ebook);
  check('book formats ebook group',
      kEbookExts.every((e) =>
          groupOfKind(kindForName('a.$e'), e) == MediaGroup.ebook &&
          centre('a.$e') == MediaCenter.other));
  check('psd design not visual',
      centre('a.psd') == MediaCenter.other &&
          groupOfKind(kindForName('a.psd'), 'psd') == MediaGroup.design);
  check('data group', groupOfKind(kindForName('a.xlsx'), 'xlsx') == MediaGroup.data);
  // 2026-12-28：文本从文稿分出独立栏位，设计稿/工程文件各有栏位。
  check('text group separate from prose',
      groupOfKind(kindForName('a.txt'), 'txt') == MediaGroup.text &&
          groupOfKind(kindForName('a.md'), 'md') == MediaGroup.text);
  check('design group', groupOfKind(kindForName('a.psd'), 'psd') == MediaGroup.design);
  check('project group',
      groupOfKind(kindForName('a.prproj'), 'prproj') == MediaGroup.project);
  check('web types hidden by default',
      kWebExts.every(kDefaultHiddenDisplayExts.contains));

  // 分组不得跨中心：每个分组声明的中心必须与分类结果一致。
  var consistent = true;
  for (final k in MediaKind.values) {
    for (final ext in ['', 'jpg', 'mp4', 'pdf', 'pptx', 'docx', 'xlsx', 'html', 'stl', 'dart']) {
      for (final html in [null, true, false]) {
        final c = centerOfKind(k, ext, htmlDisplayable: html);
        final g = groupOfKind(k, ext, htmlDisplayable: html);
        if (g.center != c) consistent = false;
      }
    }
  }
  check('no group ever crosses its centre', consistent);

  // ── v3.6: 收纳范围只留可直接看 / 听 / 读 / 打开的内容 ──
  final excluded = ['css', 'scss', 'js', 'mjs', 'ts', 'tsx', 'vue', 'dart',
      'py', 'go', 'rs', 'java', 'kt', 'swift', 'c', 'h', 'cpp', 'cs', 'rb',
      'php', 'lua', 'sh', 'ps1', 'bat', 'sql', 'glsl',
      'ini', 'cfg', 'conf', 'yaml', 'yml', 'toml', 'xml',
      'json', 'jsonc', 'json5', 'csv', 'tsv',
      'zip', 'rar', '7z', 'tar', 'gz', 'ttf', 'otf', 'woff', 'woff2',
      'exe', 'dll', 'so', 'bin', 'dmg', 'iso', 'msi', 'sys', 'pak'];
  for (final e in excluded) check('excluded: $e', !isCollectedExt(e));
  final kept = ['jpg', 'png', 'svg', 'mp4', 'mov', 'mp3', 'wav', 'flac',
      'pdf', 'md', 'txt', 'log', 'epub', 'docx', 'doc', 'rtf', 'xlsx', 'xls',
      'pptx', 'ppt', 'odt', 'ods', 'odp', 'html', 'htm', 'psd', 'ai', 'glb',
      'gltf', 'obj', 'fbx', 'stl'];
  for (final e in kept) check('kept: $e', isCollectedExt(e));
  check('empty ext not collected', !isCollectedExt(''));

  print(failures == 0
      ? '\nALL PASS'
      : '\n$failures CHECK(S) FAILED');
}