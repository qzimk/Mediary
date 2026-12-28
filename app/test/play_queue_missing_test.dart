import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/play_queue.dart';

void main() {
  test('队列顺路径找回原文件，丢失的归 missing 不吞', () async {
    final tmp = await Directory.systemTemp.createTemp('mediary_q');
    final f = File('${tmp.path}/song.mp3');
    await f.writeAsBytes([1, 2, 3]);
    final q = NamedQueue(id: 'q1', name: '常播', itemIds: ['s|song.mp3', 's|gone.mp3'], createdAt: DateTime.now(),
        itemPaths: {'s|song.mp3': f.path, 's|gone.mp3': '${tmp.path}/gone.mp3'},
        itemNames: {'s|song.mp3': 'song.mp3', 's|gone.mp3': 'gone.mp3'});
    final r = await resolveNamedQueue(q, const []);
    expect(r.items.length, 1);
    expect(r.items.first.absPath, f.path);
    expect(r.missing.length, 1);
    expect(r.missing.first.name, 'gone.mp3');
    await tmp.delete(recursive: true);
  });
  test('队列 JSON 往返保留路径', () {
    final q = NamedQueue(id: 'q1', name: '常播', itemIds: ['s|a.mp3'], createdAt: DateTime.now(), itemPaths: {'s|a.mp3': r'C:\a.mp3'});
    final back = NamedQueue.fromJson(q.toJson())!;
    expect(back.itemPaths['s|a.mp3'], r'C:\a.mp3');
  });
}
