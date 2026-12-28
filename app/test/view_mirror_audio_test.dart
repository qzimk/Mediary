import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/core/view_worker.dart';
import 'package:mediary/src/imps/local_service.dart';
import 'package:mediary/src/models.dart';

MediaItem item(String name, MediaKind kind, {AudioInfo? audio}) => MediaItem(
      sourceId: 'local',
      rel: name,
      name: name,
      dir: 'C:/x',
      kind: kind,
      size: 1,
      modified: DateTime.fromMillisecondsSinceEpoch(0),
      audio: audio,
    );

void main() {
  test('镜子往返保留带音轨视频的听觉双归属', () {
    final rows = [
      item('a.mp4', MediaKind.video,
          audio: const AudioInfo(sampleRate: 48000)),
      item('b.mp4', MediaKind.video),
      item('c.mp3', MediaKind.audio,
          audio: const AudioInfo(sampleRate: 44100)),
    ];
    final blob = ViewMirror.encode(rows).materialize().asUint8List();
    final back = ViewMirror.decode(ByteData.sublistView(blob));
    expect(back.where((i) => inCenter(i, MediaCenter.audio)).length, 2,
        reason: '带音轨视频+音频进听觉，无音轨视频不进');
    expect(hasAudibleAudio(back[0]), isTrue);
    expect(hasAudibleAudio(back[1]), isFalse);
    // 增量第二份（走 _base 复用）也不能丢标记。
    final blob2 = ViewMirror.encode(rows).materialize().asUint8List();
    final back2 = ViewMirror.decode(ByteData.sublistView(blob2));
    expect(hasAudibleAudio(back2[0]), isTrue);
  });
}
