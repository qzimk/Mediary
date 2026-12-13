import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/meta/spec.dart';
import 'package:mediary/src/meta/suggest.dart';

MediaItem _item(
  String name, {
  String dir = 'trip',
  DateTime? modified,
  DateTime? createdAt,
  DateTime? shotAt,
}) {
  return MediaItem(
    sourceId: 'machine',
    rel: '$dir/$name',
    name: name,
    dir: dir,
    kind: MediaKind.image,
    size: 100,
    modified: modified ?? DateTime(2024, 6, 1, 9, 0, 0),
    createdAt: createdAt,
    shotAt: shotAt,
  );
}

SuggestSibling _sib(String name, DateTime? shotAt, {String dir = 'trip'}) =>
    SuggestSibling(name: name, dir: dir, shotAt: shotAt);

/// 取出某个字段、某级证据的建议，方便逐条断言。
List<MetaSuggestion> _pick(
  List<MetaSuggestion> list,
  MetaField field,
  SuggestEvidence evidence,
) =>
    [
      for (final s in list)
        if (s.field == field && s.evidence == evidence) s,
    ];

void main() {
  group('a 级：文件名时间戳', () {
    test('IMG_20190815_142233 形态解析出完整日期时间', () {
      final r = suggestMetadata(_item('IMG_20190815_142233.jpg'));
      final hit = _pick(r, MetaField.shotAt, SuggestEvidence.filenameTimestamp);
      expect(hit, hasLength(1));
      expect(hit.single.kind, SuggestKind.fillEmpty);
      expect(hit.single.candidate, DateTime(2019, 8, 15, 14, 22, 33));
      expect(hit.single.reasons.single, '文件名里有 20190815_142233');
    });

    test('2019-08-15 14.22.33 形态（点分时间）', () {
      final r = suggestMetadata(_item('2019-08-15 14.22.33.jpg'));
      final hit = _pick(r, MetaField.shotAt, SuggestEvidence.filenameTimestamp);
      expect(hit.single.candidate, DateTime(2019, 8, 15, 14, 22, 33));
    });

    test('Screenshot 2023-05-04 at 10.30.00 形态', () {
      final r = suggestMetadata(_item('Screenshot 2023-05-04 at 10.30.00.png'));
      final hit = _pick(r, MetaField.shotAt, SuggestEvidence.filenameTimestamp);
      expect(hit.single.candidate, DateTime(2023, 5, 4, 10, 30, 0));
      expect(hit.single.reasons.single, contains('2023-05-04 at 10.30.00'));
    });

    test('只有日期没有时间时取当天零点', () {
      final r = suggestMetadata(_item('IMG_20190815.jpg'));
      final hit = _pick(r, MetaField.shotAt, SuggestEvidence.filenameTimestamp);
      expect(hit.single.candidate, DateTime(2019, 8, 15));
    });

    test('VID 前缀的视频编号同样认得', () {
      final r = suggestMetadata(_item('VID_20230102_030405.mp4'));
      final hit = _pick(r, MetaField.shotAt, SuggestEvidence.filenameTimestamp);
      expect(hit.single.candidate, DateTime(2023, 1, 2, 3, 4, 5));
    });

    test('分段日期 2019_08_15_142233 形态', () {
      final r = suggestMetadata(_item('2019_08_15_142233.jpg'));
      final hit = _pick(r, MetaField.shotAt, SuggestEvidence.filenameTimestamp);
      expect(hit, hasLength(1));
      expect(hit.single.candidate, DateTime(2019, 8, 15, 14, 22, 33));
    });

    test('WA 序号后缀 IMG-20190815-WA0001 只取日期', () {
      final r = suggestMetadata(_item('IMG-20190815-WA0001.jpg'));
      final hit = _pick(r, MetaField.shotAt, SuggestEvidence.filenameTimestamp);
      expect(hit, hasLength(1));
      expect(hit.single.candidate, DateTime(2019, 8, 15));
    });

    test('纯八位日期 20230504 取当天零点', () {
      final r = suggestMetadata(_item('20230504.jpg'));
      final hit = _pick(r, MetaField.shotAt, SuggestEvidence.filenameTimestamp);
      expect(hit.single.candidate, DateTime(2023, 5, 4));
    });

    test('十四位连续 20190815142233 形态', () {
      final r = suggestMetadata(_item('20190815142233.jpg'));
      final hit = _pick(r, MetaField.shotAt, SuggestEvidence.filenameTimestamp);
      expect(hit.single.candidate, DateTime(2019, 8, 15, 14, 22, 33));
    });

    test('PXL_20230504_103000123 丢掉三位毫秒', () {
      final r = suggestMetadata(_item('PXL_20230504_103000123.jpg'));
      final hit = _pick(r, MetaField.shotAt, SuggestEvidence.filenameTimestamp);
      expect(hit.single.candidate, DateTime(2023, 5, 4, 10, 30, 0));
    });
  });

  group('日期自校验：非法日期必须拒绝', () {
    test('月份 13 不进位成次年一月', () {
      final r = suggestMetadata(_item('IMG_20231301_120000.jpg'));
      expect(_pick(r, MetaField.shotAt, SuggestEvidence.filenameTimestamp), isEmpty);
    });

    test('2 月 30 日拒绝', () {
      final r = suggestMetadata(_item('IMG_20230230.jpg'));
      expect(_pick(r, MetaField.shotAt, SuggestEvidence.filenameTimestamp), isEmpty);
    });

    test('25 点、61 分拒绝', () {
      final r = suggestMetadata(_item('IMG_20230101_256100.jpg'));
      expect(_pick(r, MetaField.shotAt, SuggestEvidence.filenameTimestamp), isEmpty);
    });

    test('闰日 2 月 29 日放行', () {
      final r = suggestMetadata(_item('IMG_20200229.jpg'));
      final hit = _pick(r, MetaField.shotAt, SuggestEvidence.filenameTimestamp);
      expect(hit.single.candidate, DateTime(2020, 2, 29));
    });

    test('分段形态月份 13 拒绝', () {
      final r = suggestMetadata(_item('2019_13_01_142233.jpg'));
      expect(_pick(r, MetaField.shotAt, SuggestEvidence.filenameTimestamp), isEmpty);
    });

    test('十四位形态 2 月 30 日拒绝', () {
      final r = suggestMetadata(_item('20190230142233.jpg'));
      expect(_pick(r, MetaField.shotAt, SuggestEvidence.filenameTimestamp), isEmpty);
    });

    test('PXL 形态月份越界拒绝', () {
      final r = suggestMetadata(_item('PXL_20231301_103000123.jpg'));
      expect(_pick(r, MetaField.shotAt, SuggestEvidence.filenameTimestamp), isEmpty);
    });

    test('分段形态 25 点 61 分拒绝', () {
      final r = suggestMetadata(_item('2019_08_15_256100.jpg'));
      expect(_pick(r, MetaField.shotAt, SuggestEvidence.filenameTimestamp), isEmpty);
    });
  });

  group('b 级：同批推断', () {
    test('同目录同前缀、已知条目同月，顺延该月份并写明依据条目', () {
      final siblings = [
        _sib('IMG_0029.jpg', DateTime(2023, 5, 20, 10, 0)),
        _sib('IMG_0030.jpg', DateTime(2023, 5, 21, 11, 0)),
      ];
      final r = suggestMetadata(_item('IMG_0031.jpg'), siblings: siblings);
      final hit = _pick(r, MetaField.shotAt, SuggestEvidence.batchInfer);
      expect(hit, hasLength(1));
      expect(hit.single.kind, SuggestKind.fillEmpty);
      expect(hit.single.candidate, DateTime(2023, 5, 1));
      final reason = hit.single.reasons.single;
      expect(reason, contains('2023-05'));
      expect(reason, contains('IMG_0029.jpg'));
      expect(reason, contains('IMG_0030.jpg'));
    });

    test('已知条目月份分歧时不顺延', () {
      final siblings = [
        _sib('IMG_0029.jpg', DateTime(2023, 5, 20)),
        _sib('IMG_0030.jpg', DateTime(2023, 7, 21)),
      ];
      final r = suggestMetadata(_item('IMG_0031.jpg'), siblings: siblings);
      expect(_pick(r, MetaField.shotAt, SuggestEvidence.batchInfer), isEmpty);
    });

    test('只有一条已知值时证据太单薄，不出同批建议', () {
      final siblings = [_sib('IMG_0030.jpg', DateTime(2023, 5, 21))];
      final r = suggestMetadata(_item('IMG_0031.jpg'), siblings: siblings);
      expect(_pick(r, MetaField.shotAt, SuggestEvidence.batchInfer), isEmpty);
    });

    test('不同目录的条目不参与本组推断', () {
      final siblings = [
        _sib('IMG_0029.jpg', DateTime(2023, 5, 20), dir: 'other'),
        _sib('IMG_0030.jpg', DateTime(2023, 5, 21), dir: 'other'),
      ];
      final r = suggestMetadata(_item('IMG_0031.jpg'), siblings: siblings);
      expect(_pick(r, MetaField.shotAt, SuggestEvidence.batchInfer), isEmpty);
    });

    test('目标编号落在同组编号区间内，写明缺号条目与具体文件名', () {
      final siblings = [
        _sib('IMG_0029.jpg', DateTime(2023, 5, 20, 10, 0)),
        _sib('IMG_0031.jpg', DateTime(2023, 5, 21, 11, 0)),
      ];
      final r = suggestMetadata(_item('IMG_0030.jpg'), siblings: siblings);
      final hit = _pick(r, MetaField.shotAt, SuggestEvidence.batchInfer);
      expect(hit, hasLength(1));
      final reason = hit.single.reasons.single;
      expect(reason, contains('同目录 3 张同前缀里 2 张'));
      expect(reason, contains('IMG_0029.jpg'));
      expect(reason, contains('IMG_0031.jpg'));
      expect(reason, contains('编号 29–31 同组内，IMG_0030.jpg 缺拍摄时间'));
    });
  });

  group('证据去重：文件名与同批同时命中只出一条', () {
    test('保留文件名那条，同批原话依据并入 reasons', () {
      final siblings = [
        _sib('IMG_20190815-0029.jpg', DateTime(2019, 8, 20, 10, 0)),
        _sib('IMG_20190815-0030.jpg', DateTime(2019, 8, 21, 11, 0)),
      ];
      final r = suggestMetadata(
        _item('IMG_20190815-0031.jpg'),
        siblings: siblings,
      );
      final shot = r.where((s) => s.field == MetaField.shotAt).toList();
      expect(shot, hasLength(1));
      expect(shot.single.evidence, SuggestEvidence.filenameTimestamp);
      expect(_pick(r, MetaField.shotAt, SuggestEvidence.batchInfer), isEmpty);
      final reasons = shot.single.reasons;
      expect(reasons.first, contains('文件名里有'));
      expect(
        reasons.any((x) =>
            x.contains('同目录') && x.contains('IMG_20190815-0029.jpg')),
        isTrue,
      );
    });

    test('疑似错场景同样只出一条，同批依据并入而不另起条目', () {
      final siblings = [
        _sib('IMG_20190815-0029.jpg', DateTime(2019, 8, 20, 10, 0)),
        _sib('IMG_20190815-0030.jpg', DateTime(2019, 8, 21, 11, 0)),
      ];
      final r = suggestMetadata(
        _item('IMG_20190815-0031.jpg', shotAt: DateTime(2021, 3, 3)),
        siblings: siblings,
        current: {MetaField.shotAt: DateTime(2021, 3, 3)},
      );
      final shot = r.where((s) => s.field == MetaField.shotAt).toList();
      expect(shot, hasLength(1));
      expect(shot.single.kind, SuggestKind.likelyWrong);
      expect(shot.single.evidence, SuggestEvidence.filenameTimestamp);
      expect(_pick(r, MetaField.shotAt, SuggestEvidence.batchInfer), isEmpty);
    });
  });

  group('c 级：系统标签 → 关键词映射', () {
    test('表里有的标签补出对应关键词', () {
      final r = suggestMetadata(
        _item('shot.jpg'),
        systemLabels: ['截图记录'],
      );
      final hit = _pick(r, MetaField.keywords, SuggestEvidence.systemTagMapping);
      expect(hit, hasLength(1));
      expect(hit.single.kind, SuggestKind.fillEmpty);
      expect(hit.single.candidate, ['截图']);
      expect(hit.single.reasons.single, '系统标签「截图记录」对应关键词「截图」');
    });

    test('表里没有对应关系的标签不出建议', () {
      final r = suggestMetadata(
        _item('shot.jpg'),
        systemLabels: ['UI 界面', '中性灰'],
      );
      expect(_pick(r, MetaField.keywords, SuggestEvidence.systemTagMapping), isEmpty);
    });

    test('关键词已存在时不重复建议', () {
      final r = suggestMetadata(
        _item('shot.jpg'),
        current: {MetaField.keywords: ['截图']},
        systemLabels: ['截图记录'],
      );
      expect(_pick(r, MetaField.keywords, SuggestEvidence.systemTagMapping), isEmpty);
    });
  });

  group('d 级：文件时间候选', () {
    test('没有更硬证据时给出文件时间，并注明不是拍摄时间', () {
      final modified = DateTime(2024, 6, 1, 9, 0, 0);
      final r = suggestMetadata(_item('random.bin', modified: modified));
      final hit = _pick(r, MetaField.shotAt, SuggestEvidence.fileSystemTime);
      expect(hit, isNotEmpty);
      for (final s in hit) {
        expect(s.kind, SuggestKind.fillEmpty);
        expect(s.reasons.join('；'), contains('这是文件时间，不是拍摄时间'));
      }
    });

    test('createdAt 与 modified 不同时各列一条文件时间候选', () {
      final r = suggestMetadata(
        _item('random.bin',
            modified: DateTime(2024, 6, 1, 9, 0),
            createdAt: DateTime(2023, 12, 31, 20, 30)),
      );
      final hit = _pick(r, MetaField.shotAt, SuggestEvidence.fileSystemTime);
      expect(hit, hasLength(2));
    });

    test('已有拍摄时间时不拿文件时间挑错', () {
      final r = suggestMetadata(
        _item('random.bin', shotAt: DateTime(2021, 1, 1)),
        current: {MetaField.shotAt: DateTime(2021, 1, 1)},
      );
      expect(_pick(r, MetaField.shotAt, SuggestEvidence.fileSystemTime), isEmpty);
      expect(r.where((s) => s.kind == SuggestKind.likelyWrong), isEmpty);
    });
  });

  group('空→填 与 有值→疑似错 严格分开', () {
    test('当前无值：文件名证据归为空→填', () {
      final r = suggestMetadata(_item('IMG_20190815_142233.jpg'));
      final hit = _pick(r, MetaField.shotAt, SuggestEvidence.filenameTimestamp);
      expect(hit.single.kind, SuggestKind.fillEmpty);
    });

    test('当前有值且与文件名不符：另出一条疑似错，不与空填混在一起', () {
      final r = suggestMetadata(
        _item('IMG_20190815_142233.jpg', shotAt: DateTime(2021, 3, 3, 8, 0)),
        current: {MetaField.shotAt: DateTime(2021, 3, 3, 8, 0)},
      );
      final hit = _pick(r, MetaField.shotAt, SuggestEvidence.filenameTimestamp);
      expect(hit, hasLength(1));
      expect(hit.single.kind, SuggestKind.likelyWrong);
      expect(hit.single.candidate, DateTime(2019, 8, 15, 14, 22, 33));
      expect(hit.single.reasons.any((r) => r.contains('疑似不一致')), isTrue);
      // 同一条建议不能同时挂两种类别。
      expect(hit.single.kind != SuggestKind.fillEmpty, isTrue);
    });

    test('当前值与证据一致时不出建议', () {
      final r = suggestMetadata(
        _item('IMG_20190815_142233.jpg',
            shotAt: DateTime(2019, 8, 15, 14, 22, 33)),
        current: {MetaField.shotAt: DateTime(2019, 8, 15, 14, 22, 33)},
      );
      expect(_pick(r, MetaField.shotAt, SuggestEvidence.filenameTimestamp), isEmpty);
    });

    test('已有旧关键词时映射出的新关键词归为疑似错', () {
      final r = suggestMetadata(
        _item('shot.jpg'),
        current: {MetaField.keywords: ['旧标签']},
        systemLabels: ['暖色'],
      );
      final hit = _pick(r, MetaField.keywords, SuggestEvidence.systemTagMapping);
      expect(hit.single.kind, SuggestKind.likelyWrong);
      expect(hit.single.candidate, ['暖色']);
    });

    test('同批月份与当前不符时出同批疑似错', () {
      final siblings = [
        _sib('IMG_0029.jpg', DateTime(2023, 5, 20)),
        _sib('IMG_0030.jpg', DateTime(2023, 5, 21)),
      ];
      final r = suggestMetadata(
        _item('IMG_0031.jpg', shotAt: DateTime(2021, 3, 3)),
        siblings: siblings,
        current: {MetaField.shotAt: DateTime(2021, 3, 3)},
      );
      final hit = _pick(r, MetaField.shotAt, SuggestEvidence.batchInfer);
      expect(hit.single.kind, SuggestKind.likelyWrong);
      expect(hit.single.reasons.any((r) => r.contains('疑似不在同一月份')), isTrue);
    });
  });

  group('无证据不凑数', () {
    test('文件名无日期、无同批、无标签时，关键词侧一条都不出', () {
      final r = suggestMetadata(_item('random.bin'), systemLabels: []);
      expect(_pick(r, MetaField.keywords, SuggestEvidence.systemTagMapping), isEmpty);
      expect(r.where((s) => s.kind == SuggestKind.likelyWrong), isEmpty);
    });
  });

  group('措辞纪律：不得出现百分比 / 置信度 / 打分', () {
    test('内核源码里不存在分数相关命名或字样', () {
      final file = File('lib/src/meta/suggest.dart');
      final text = file.readAsStringSync();
      // 取模运算符里的 % 不是百分比，不在这里扫；百分比只在建议数据那组用例里查。
      const forbidden = ['confidence', 'score', '置信度', '打分', 'probability'];
      for (final token in forbidden) {
        expect(text.toLowerCase(), isNot(contains(token.toLowerCase())),
            reason: '内核里不应出现「$token」');
      }
    });

    test('所有建议的 toString 与依据里都不带百分比或分数', () {
      final siblings = [
        _sib('IMG_0029.jpg', DateTime(2023, 5, 20)),
        _sib('IMG_0030.jpg', DateTime(2023, 5, 21)),
      ];
      final r = suggestMetadata(
        _item('IMG_0031.jpg'),
        siblings: siblings,
        systemLabels: ['截图记录', '暖色'],
        current: {MetaField.keywords: ['旧标签']},
      );
      expect(r, isNotEmpty);
      for (final s in r) {
        final dump = '${s.toString()}|${s.reasons.join('|')}|${s.candidate}';
        expect(dump, isNot(contains('%')));
        expect(dump, isNot(contains('confidence')));
        expect(dump, isNot(contains('score')));
      }
    });
  });
}
