import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/playback_engine.dart';

// 视频关影幕停播（2026-12-29 业主定）：点右上角关闭影幕就是停，
// 不转后台以音频形式继续自动播放；条目与进度留在播放条呈暂停态。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('stopStageVideo 停播并保留条目与进度', () {
    final engine = PlaybackEngine.i;
    final item = MediaItem(
      sourceId: 'test',
      rel: 'a.mp4',
      name: 'a.mp4',
      dir: 'fixture',
      kind: MediaKind.video,
      size: 1,
      modified: DateTime(2026, 1, 1),
    );
    engine.claimStage(item);
    engine.syncFromStage(item, 42, 120, true);
    expect(engine.playing, isTrue);

    final wasStage = engine.detachStage(item);
    expect(wasStage, isTrue);
    engine.stopStageVideo(item, 42);

    expect(engine.playing, isFalse);
    expect(engine.current?.id, item.id);
    expect(engine.pos, 42);
    expect(engine.stageActive, isFalse);
    engine.stop();
  });
}
