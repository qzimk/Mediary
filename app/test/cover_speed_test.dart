import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/design/placeholder.dart';
import 'package:mediary/src/library.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/theme.dart';
import 'package:mediary/src/thumbs.dart';
import 'package:mediary/src/ui/collections.dart';

final _png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAF0lEQVR4nGP4z8BAEiJN9aiGUQ1DSgMAkPn/Afnh+ngAAAAASUVORK5CYII=');

MediaItem _item(String name) => MediaItem(
      sourceId: 's',
      rel: name,
      name: name,
      dir: '',
      kind: MediaKind.image,
      size: _png.length,
      modified: DateTime(2026),
      demoBytes: _png,
    );

Widget _wall(ThumbEngine thumbs, List<CollectionView> views) => MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: mediaryTheme(),
      home: Scaffold(
        backgroundColor: Pal.bg,
        body: GridView.count(
          crossAxisCount: 5,
          children: [
            for (final v in views)
              Padding(
                padding: const EdgeInsets.all(4),
                child: CoverMosaic(view: v, thumbs: thumbs),
              ),
          ],
        ),
      ),
    );

void main() {
  testWidgets('集合封面出图：无纯色门，冷骨架即时、热直达缩略图', (tester) async {
    tester.view.physicalSize = const Size(1000, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final thumbs = ThumbEngine();
    final views = [
      for (var c = 0; c < 20; c++)
        CollectionView(
          Collection(
              id: 'cov$c', name: '集合$c', smart: false, ruleLabel: ''),
          [for (var i = 0; i < 4; i++) _item('cov${c}_$i.png')],
        ),
    ];

    // 冷进：首帧就该是骨架（带类型信息），不许先铺一环纯色等错峰。
    await tester.pumpWidget(_wall(thumbs, views));
    final coldSkeleton = find.byType(MediaPlaceholder).evaluate().length;
    // ignore: avoid_print
    print('COVERSPEED cold first-frame skeleton=$coldSkeleton/80');
    expect(coldSkeleton, 80, reason: '冷进首帧骨架即时出现，纯色环已砍');

    // 冷出图计时：真异步解码与假时钟定时器交替推进，量墙钟。
    final sw = Stopwatch()..start();
    while (find.byType(Image).evaluate().length < 80 &&
        sw.elapsedMilliseconds < 15000) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    final coldMs = sw.elapsedMilliseconds;
    final coldImages = find.byType(Image).evaluate().length;
    // ignore: avoid_print
    print('COVERSPEED cold all-images=${coldMs}ms count=$coldImages/80');
    expect(coldImages, 80);
    expect(coldMs, lessThan(3000),
        reason: '冷进 80 格出图不再叠错峰+20ms/张串行贴图');

    // 热进：整墙销毁重建，缓存命中首帧直达缩略图，零骨架零纯色。
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(_wall(thumbs, views));
    final hotImages = find.byType(Image).evaluate().length;
    final hotSkeleton = find.byType(MediaPlaceholder).evaluate().length;
    // ignore: avoid_print
    print('COVERSPEED hot first-frame images=$hotImages/80 '
        'skeleton=$hotSkeleton');
    expect(hotImages, 80, reason: '热进缓存命中直达缩略图');
    expect(hotSkeleton, 0);
    await tester.pumpWidget(const SizedBox());
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 600));
    }
  });
}
