// MED-IARY CONTRACT
// 职责：演示数据：kDemoFiles
// 边界：仅维护当前 part 分片，不改成独立 library，不新增跨层或循环依赖。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 演示数据：kDemoFiles
///
/// part：与宿主同处一个 library，私有成员照旧可见，拆分不改调用点。
part of '../../library.dart';

class DemoEntry {
  const DemoEntry(this.path, this.rel, this.name, this.dir, this.hoursAgo);
  final String path;
  final String rel;
  final String name;
  final String dir;
  final int hoursAgo;
}

/// Sample library shipped with the app so the gallery can be explored
/// before pointing it at a real folder.
const List<DemoEntry> kDemoFiles = [
  DemoEntry('assets/demo/photo-01.jpg', '示例/旅行/photo-01.jpg', 'photo-01.jpg', '示例/旅行', 2),
  DemoEntry('assets/demo/photo-02.jpg', '示例/旅行/photo-02.jpg', 'photo-02.jpg', '示例/旅行', 6),
  DemoEntry('assets/demo/photo-03.jpg', '示例/旅行/photo-03.jpg', 'photo-03.jpg', '示例/旅行', 26),
  DemoEntry('assets/demo/photo-04.jpg', '示例/创作/photo-04.jpg', 'photo-04.jpg', '示例/创作', 30),
  DemoEntry('assets/demo/photo-05.jpg', '示例/创作/photo-05.jpg', 'photo-05.jpg', '示例/创作', 50),
  DemoEntry('assets/demo/photo-06.jpg', '示例/日常/photo-06.jpg', 'photo-06.jpg', '示例/日常', 75),
  DemoEntry('assets/demo/notes.md', '示例/文档/notes.md', 'notes.md', '示例/文档', 100),
  DemoEntry('assets/demo/library-guide.pdf', '示例/文档/library-guide.pdf', 'library-guide.pdf', '示例/文档', 64),
  DemoEntry('assets/demo/palette.json', '示例/代码/palette.json', 'palette.json', '示例/代码', 120),
  DemoEntry('assets/demo/expenses.csv', '示例/文档/expenses.csv', 'expenses.csv', '示例/文档', 140),
  DemoEntry('assets/demo/sketch.py', '示例/代码/sketch.py', 'sketch.py', '示例/代码', 160),
  DemoEntry('assets/demo/hello.html', '示例/网页/hello.html', 'hello.html', '示例/网页', 180),
  DemoEntry('assets/demo/README.txt', '示例/README.txt', 'README.txt', '', 200),
  DemoEntry('assets/demo/demo-reel.mp4', '示例/影像/demo-reel.mp4', 'demo-reel.mp4', '示例/影像', 12),
  DemoEntry('assets/demo/ambient-loop.m4a', '示例/声音/ambient-loop.m4a', 'ambient-loop.m4a', '示例/声音', 18),
];
