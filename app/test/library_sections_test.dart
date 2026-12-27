import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/library.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/thumbs.dart';

MediaItem dated(String name, DateTime when) => MediaItem(
      sourceId: 'test',
      rel: name,
      name: name,
      dir: 'fixture',
      kind: MediaKind.image,
      size: 1,
      modified: when,
    );

void main() {
  test('日期分组保持日期倒序与组内原顺序', () {
    final lib = Library(ThumbEngine());
    lib.groupId = 'day';
    final items = [
      dated('a', DateTime(2025, 2, 1, 8)),
      dated('b', DateTime(2026, 1, 2, 9)),
      dated('c', DateTime(2025, 2, 1, 7)),
      dated('d', DateTime(2026, 1, 2, 8)),
    ];
    final sections = lib.sections(items);
    expect(sections.length, 2);
    expect(sections[0].items.map((i) => i.name), ['b', 'd']);
    expect(sections[1].items.map((i) => i.name), ['a', 'c']);
    expect(identical(lib.sections(items), sections), isTrue);
    lib.dispose();
  });

  test('整数月份键与旧标签和排序口径一致', () {
    final lib = Library(ThumbEngine());
    lib.groupId = 'month';
    final items = [
      dated('a', DateTime(2025, 12, 1)),
      dated('b', DateTime(2026, 1, 1)),
      dated('c', DateTime(2025, 12, 2)),
      dated('d', DateTime(2025, 2, 1)),
    ];
    final sections = lib.sections(items);
    expect(sections.map((s) => s.label),
        ['2026 年 1 月', '2025 年 12 月', '2025 年 2 月']);
    expect(sections[1].items.map((i) => i.name), ['a', 'c']);
    lib.dispose();
  });
  test('修改时间升序仍按日期新到旧排段，段内保持升序', () {
    final lib = Library(ThumbEngine());
    lib.groupId = 'day';
    lib.sortId = 'modified-asc';
    final items = [
      dated('a', DateTime(2025, 2, 1, 7)),
      dated('b', DateTime(2025, 2, 1, 8)),
      dated('c', DateTime(2026, 1, 2, 8)),
      dated('d', DateTime(2026, 1, 2, 9)),
    ];
    final sections = lib.sections(items);
    expect(sections.length, 2);
    expect(sections[0].items.map((i) => i.name), ['c', 'd']);
    expect(sections[1].items.map((i) => i.name), ['a', 'b']);
    lib.dispose();
  });

  test('拍摄时间覆盖修改时间时退回通用分组，不漏项不重排', () {
    final lib = Library(ThumbEngine());
    lib.groupId = 'day';
    final a = dated('a', DateTime(2026, 1, 2));
    final b = dated('b', DateTime(2026, 1, 1));
    a.shotAt = DateTime(2024, 5, 1);
    final sections = lib.sections([a, b]);
    expect(sections.length, 2);
    expect(sections[0].items.single.name, 'b');
    expect(sections[1].items.single.name, 'a');
    lib.dispose();
  });
  test('真实量级混有拍摄时间时分组计数守恒', () {
    final lib = Library(ThumbEngine());
    lib.groupId = 'day';
    final items = List<MediaItem>.generate(175000, (i) {
      final item =
          dated('$i', DateTime(2026, 1, 1).subtract(Duration(minutes: i)));
      if (i % 3 == 0)
        item.shotAt = item.modified.subtract(const Duration(days: 20));
      return item;
    });
    final sw = Stopwatch()..start();
    final sections = lib.sections(items);
    sw.stop();
    // ignore: avoid_print
    print(
        'sections 175000: ${sw.elapsedMilliseconds}ms, groups=${sections.length}');
    expect(sections.fold<int>(0, (n, s) => n + s.items.length), items.length);
    final keyWatch = Stopwatch()..start();
    var checksum = 0;
    for (final item in items) {
      final d = item.when;
      checksum ^= d.year * 10000 + d.month * 100 + d.day;
    }
    keyWatch.stop();
    final mapWatch = Stopwatch()..start();
    final map = <int, List<MediaItem>>{};
    for (final item in items) {
      final d = item.when;
      final key = d.year * 10000 + d.month * 100 + d.day;
      final bucket = map[key];
      if (bucket == null) {
        map[key] = [item];
      } else {
        bucket.add(item);
      }
    }
    mapWatch.stop();
    final labelWatch = Stopwatch()..start();
    final labels = <String>[
      for (final group in map.values) dayLabel(group.first.when),
    ];
    labelWatch.stop();
    // ignore: avoid_print
    print('keys=${keyWatch.elapsedMilliseconds}ms checksum=$checksum '
        'map=${mapWatch.elapsedMilliseconds}ms groups=${map.length} '
        'labels=${labelWatch.elapsedMilliseconds}ms n=${labels.length}');
    lib.dispose();
  });

  test('文件夹隐藏：整棵子树移出文件板块，盘根不受影响', () {
    final lib = Library(ThumbEngine());
    lib.hiddenFolders = <String>{};
    MediaItem at(String rel) => MediaItem(
          sourceId: 'local:this-machine',
          rel: rel,
          name: rel.split('/').last,
          dir: rel.substring(0, rel.lastIndexOf('/')),
          kind: MediaKind.image,
          size: 1,
          modified: DateTime(2026, 1, 1),
        );
    lib.items = [
      at('C:/Media/a.jpg'),
      at('C:/Media/Sub/b.jpg'),
      at('C:/Other/c.jpg'),
    ];
    lib.toggleFolderHidden('C:/Media');
    expect(lib.isFolderHidden('C:/Media'), isTrue);
    expect(lib.isFolderHidden('C:/Media/Sub'), isTrue);
    expect(lib.isFolderHidden('C:/Other'), isFalse);
    expect(lib.items.map((i) => i.rel), ['C:/Other/c.jpg']);
    // 盘根就是存储源：要它消失应该移除存储源，右键隐藏在这里不生效。
    lib.toggleFolderHidden('C:/');
    expect(lib.hiddenFolders.length, 1);
    lib.dispose();
  });

  test('上级隐藏时，恢复下级不会把自己从隐藏标记里抹掉', () {
    final lib = Library(ThumbEngine());
    lib.hiddenFolders = <String>{};
    lib.toggleFolderHidden('C:/Media');
    lib.toggleFolderHidden('C:/Media/Sub');
    expect(lib.isFolderSelfHidden('C:/Media/Sub'), isTrue);
    // 上级仍隐藏：这一层的「恢复」只能如实失败，但隐藏标记要保留。
    lib.toggleFolderHidden('C:/Media/Sub');
    expect(lib.isFolderSelfHidden('C:/Media/Sub'), isTrue);
    lib.dispose();
  });
}
