import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/imps/video_trial.dart';
import 'package:mediary/src/models.dart';

MediaItem _video(double duration, {double? auditionStart}) {
  final item = MediaItem(
    sourceId: 'test',
    rel: 'a.mp4',
    name: 'a.mp4',
    dir: '',
    kind: MediaKind.video,
    size: 1,
    modified: DateTime(2026),
  );
  item.duration = duration;
  item.auditionStart = auditionStart;
  return item;
}

void main() {
  group('videoTrialStart', () {
    test('短视频从头试放', () {
      expect(videoTrialStart(_video(8)), 0);
      expect(videoTrialStart(_video(12)), 0);
    });

    test('长视频跳过片头取 10% 处', () {
      expect(videoTrialStart(_video(600)), 60);
      expect(videoTrialStart(_video(60)), 6);
    });

    test('起点封顶保证整段放得完', () {
      final start = videoTrialStart(_video(30));
      expect(start + kVideoTrialSeconds, lessThanOrEqualTo(30));
    });

    test('有试听窗口优先用它', () {
      expect(videoTrialStart(_video(600, auditionStart: 123)), 123);
    });

    test('试听窗口太靠后则不用', () {
      expect(videoTrialStart(_video(600, auditionStart: 595)), 60);
    });
  });
}
