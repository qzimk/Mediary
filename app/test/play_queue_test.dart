import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/play_queue.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  MediaItem song(String name) => MediaItem(
        sourceId: 'test',
        rel: 'd/$name',
        name: name,
        dir: 'd',
        kind: MediaKind.audio,
        size: 1,
        modified: DateTime(2026, 1, 1),
      );

  setUp(() => PlayQueue.i.clear());

  test('两首加入同一队列：含两首且顺序对，打开第二首不吃掉第一首', () {
    final a = song('a.mp3'), b = song('b.mp3');
    PlayQueue.i.seedOne(a); // 打开/播放第一首
    expect(PlayQueue.i.add(b), isTrue); // 加入第二首
    expect(PlayQueue.i.items.map((e) => e.name), ['a.mp3', 'b.mp3']);
    PlayQueue.i.seedOne(b); // 再打开第二首：跟随当前位，不清空
    expect(PlayQueue.i.items.map((e) => e.name), ['a.mp3', 'b.mp3']);
    expect(PlayQueue.i.current?.name, 'b.mp3');
  });

  test('addAll 多选按序入队、重复跳过、正播位不动', () {
    final a = song('a.mp3'), b = song('b.mp3'), c = song('c.mp3');
    PlayQueue.i.seedOne(a);
    expect(PlayQueue.i.addAll([b, a, c]), 2);
    expect(PlayQueue.i.items.map((e) => e.name), ['a.mp3', 'b.mp3', 'c.mp3']);
    expect(PlayQueue.i.current?.name, 'a.mp3');
    expect(PlayQueue.i.add(b), isFalse, reason: '已在队列不重复塞');
  });

  test('下一首/上一首绕回；单项移除下标修正；清空', () {
    final a = song('a.mp3'), b = song('b.mp3'), c = song('c.mp3');
    PlayQueue.i.addAll([a, b, c]);
    PlayQueue.i.jumpTo(2);
    PlayQueue.i.next();
    expect(PlayQueue.i.current?.name, 'a.mp3');
    PlayQueue.i.prev();
    expect(PlayQueue.i.current?.name, 'c.mp3');
    PlayQueue.i.removeAt(0);
    expect(PlayQueue.i.current?.name, 'c.mp3', reason: '删当前项之前不换首');
    PlayQueue.i.clear();
    expect(PlayQueue.i.isEmpty, isTrue);
    expect(PlayQueue.i.current, isNull);
  });

  test('insertNext 排到当前之后；move 后当前跟着同一首', () {
    final a = song('a.mp3'), b = song('b.mp3'), c = song('c.mp3');
    PlayQueue.i.addAll([a, c]);
    PlayQueue.i.jumpTo(0);
    expect(PlayQueue.i.insertNext(b), isTrue);
    expect(PlayQueue.i.items.map((e) => e.name), ['a.mp3', 'b.mp3', 'c.mp3']);
    PlayQueue.i.move(2, 0);
    expect(PlayQueue.i.items.map((e) => e.name), ['c.mp3', 'a.mp3', 'b.mp3']);
    expect(PlayQueue.i.current?.name, 'a.mp3');
  });

  test('随机下一位避开当前项', () {
    final a = song('a.mp3'), b = song('b.mp3');
    PlayQueue.i.addAll([a, b]);
    PlayQueue.i.jumpTo(0);
    PlayQueue.i.setShuffle(true);
    for (var i = 0; i < 20; i++) {
      expect(PlayQueue.i.nextIndex(1), 1);
    }
    PlayQueue.i.setShuffle(false);
  });
}
