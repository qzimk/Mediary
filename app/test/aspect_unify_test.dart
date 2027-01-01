import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/ui/gallery/geometry_engine.dart';
import 'package:mediary/src/ui/gallery.dart';

/// aspect 口径统一回归（2026-12-31 业主报）：624×135 横向截图在竖向
/// 瀑布流里变纵向。根源口径分裂——索引 aspect=w/h、ThumbResult 与
/// 默认表 h/w、列式几何按 w/h、行式几何按 h/w；极横图 aspect 被
/// 钳制/回填后格子翻成纵向。现全系统 aspect = 宽/高。
Map<String, Object> _fixture(List<double> aspects, int mode) {
  final n = aspects.length;
  return <String, Object>{
    'rowAspects': Float64List.fromList(
        [for (final a in aspects) a.clamp(0.42, 2.1)]),
    'colAspects': Float64List.fromList(
        [for (final a in aspects) a.clamp(0.42, 2.4)]),
    'audioWidths': Float64List(n),
    'audioFlags': Uint8List(n),
    'sectionStarts': Int32List.fromList([0]),
    'sectionLengths': Int32List.fromList([n]),
    'headerHeights': Float64List(1),
    'yearMonths': Int32List(n),
    'withTime': false,
    'width': 1200,
    'density': 1,
    'audioRowHeight': 84,
    'mode': mode,
  };
}

void main() {
  test('索引 aspect = 宽/高：624×135 横图 > 4', () {
    final item = MediaItem(
      sourceId: 'local:C',
      rel: 'PixPin.png',
      name: 'PixPin.png',
      dir: '',
      kind: MediaKind.image,
      size: 19786,
      modified: DateTime(2026, 12, 31),
      pixelWidth: 624,
      pixelHeight: 135,
    );
    expect(item.aspect, closeTo(624 / 135, 0.001));
  });

  test('默认表 w/h：图片/视频横、PDF 纵', () {
    expect(defaultAspect(MediaKind.image), greaterThan(1));
    expect(defaultAspect(MediaKind.video), greaterThan(1.7));
    // 2027-01-01 PDF 类退役并入文档，竖版比例改由扩展名判定（sections.dart 注释），断言强度不变。
    expect(defaultAspect(MediaKind.office, 'pdf'), lessThan(1));
  });

  test('竖向瀑布流（列式）：横图格宽>高、竖图格高>宽', () {
    final g = GalleryGeometry.fromMap(galleryLayoutWorker(
        _fixture([624 / 135, 135 / 624, 16 / 9, 9 / 16], galleryLayoutCols)));
    expect(g.width[0], greaterThan(g.height[0]),
        reason: '624×135 横图不得变纵向格');
    expect(g.height[1], greaterThan(g.width[1]));
    expect(g.width[2], greaterThan(g.height[2]));
    expect(g.height[3], greaterThan(g.width[3]));
  });

  test('行式瀑布流：横图格宽>高、竖图格高>宽', () {
    final g = GalleryGeometry.fromMap(galleryLayoutWorker(_fixture(
        [624 / 135, 624 / 135, 135 / 624, 135 / 624], galleryLayoutRows)));
    expect(g.width[0], greaterThan(g.height[0]));
    expect(g.height[2], greaterThan(g.width[2]));
  });
}
