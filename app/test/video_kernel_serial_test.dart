import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/video_kernel.dart';

// 2027-01-01 播 mp4 掉连接：共享 Player 的 stop/open/改档竞态。
// 内核代次+串行队列的契约：过期操作跳过、stop 排在下一个 open 前、
// 释放后旧代次作废。真播放器不在云端测，这里测队列语义本身。
void main() {
  test('过期代次的排队操作跳过，不碰播放器', () async {
    final order = <String>[];
    final gate = Completer<void>();
    final gen1 = VideoKernel.claim('a.mp4');
    final first = VideoKernel.serialized(gen1, () async {
      await gate.future;
      order.add('first');
      return 1;
    });
    final stale = VideoKernel.serialized(gen1, () async {
      order.add('stale-open');
      return 2;
    });
    // 翻页：新条目认领，gen1 的排队 open 过期。
    final gen2 = VideoKernel.claim('b.mp4');
    final fresh = VideoKernel.serialized(gen2, () async {
      order.add('fresh-open');
      return 3;
    });
    gate.complete();
    expect(await first, isNull); // 执行时已过期，同样跳过
    expect(await stale, isNull);
    expect(await fresh, 3);
    expect(order, ['fresh-open']);
    VideoKernel.release(gen2, 'b.mp4', stop: () async {});
  });

  test('release 的 stop 排在后来者 open 前且真执行', () async {
    final order = <String>[];
    final gen1 = VideoKernel.claim('a.mp4');
    VideoKernel.release(gen1, 'a.mp4', stop: () async {
      order.add('stop');
    });
    expect(VideoKernel.activePath, isNull);
    expect(VideoKernel.isCurrent(gen1), isFalse);
    final gen2 = VideoKernel.claim('b.mp4');
    await VideoKernel.serialized(gen2, () async {
      order.add('open');
    });
    expect(order, ['stop', 'open']);
    VideoKernel.release(gen2, 'b.mp4', stop: () async {});
  });

  test('已被接管的旧所有者 release 不停新视频', () async {
    var stopped = false;
    final gen1 = VideoKernel.claim('a.mp4');
    final gen2 = VideoKernel.claim('b.mp4');
    VideoKernel.release(gen1, 'a.mp4', stop: () async {
      stopped = true;
    });
    await VideoKernel.serialized(gen2, () async {});
    expect(stopped, isFalse);
    expect(VideoKernel.activePath, 'b.mp4');
    VideoKernel.release(gen2, 'b.mp4', stop: () async {});
  });

  test('claimIfIdle 有人在用不抢，空闲才认领', () async {
    final gen1 = VideoKernel.claim('a.mp4');
    expect(VideoKernel.claimIfIdle('warm.mp4'), isNull);
    VideoKernel.release(gen1, 'a.mp4', stop: () async {});
    final warm = VideoKernel.claimIfIdle('warm.mp4');
    expect(warm, isNotNull);
    VideoKernel.release(warm!, 'warm.mp4', stop: () async {});
  });

  test('队列中一个操作抛错不堵死后一个', () async {
    final gen = VideoKernel.claim('a.mp4');
    final bad = VideoKernel.serialized<int>(gen, () async {
      throw StateError('boom');
    });
    await expectLater(bad, throwsStateError);
    final good = await VideoKernel.serialized(gen, () async => 42);
    expect(good, 42);
    VideoKernel.release(gen, 'a.mp4', stop: () async {});
  });
}
