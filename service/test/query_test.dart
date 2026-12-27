// 索引检索语言的口径。
//
// 为什么先测这里：它是「找得到」的唯一入口，而且解析失败时**不报错**——
// 词退化成自由词，用户只看到「结果不对」。这种静默错误只能靠断言守。

import 'package:mediary_service/query.dart';
import 'package:test/test.dart';

class Row implements QueryEntry {
  Row({
    this.name = 'a.jpg',
    this.path = 'C:/Demo/a.jpg',
    this.size = 1024,
    int? modifiedMs,
    this.shotMs,
    this.width,
    this.height,
    this.rgb,
    this.luma,
    this.camera,
    this.durationMs,
    this.sampleRate,
    this.bitrateKbps,
    this.title,
    this.artist,
    this.album,
  }) : modifiedMs = modifiedMs ?? DateTime(2026, 12, 9).millisecondsSinceEpoch;

  @override
  final String name;
  @override
  final String path;
  @override
  final int size;
  @override
  final int modifiedMs;
  @override
  final int? shotMs;
  @override
  final int? width;
  @override
  final int? height;
  @override
  final int? rgb;
  @override
  final int? luma;
  @override
  final String? camera;
  @override
  final int? durationMs;
  @override
  final int? sampleRate;
  @override
  final int? bitrateKbps;
  @override
  final String? title;
  @override
  final String? artist;
  @override
  final String? album;
}

bool hit(String q, QueryEntry row, {Set<String>? dupPaths}) =>
    IndexQuery.parse(q).matches(row, dupPaths: dupPaths);

void main() {
  group('分词与 AND', () {
    test('空查询什么都不筛，isEmpty 为真', () {
      final q = IndexQuery.parse('   ');
      expect(q.isEmpty, isTrue);
      expect(q.matches(Row()), isTrue);
    });

    test('多个自由词是 AND：命中一个不算命中', () {
      final row = Row(name: '风景_2023.jpg', path: 'C:/旅行/风景_2023.jpg');
      expect(hit('风景 2023', row), isTrue);
      expect(hit('风景 2024', row), isFalse);
    });

    test('自由词大小写不敏感，也搜路径', () {
      expect(hit('demo', Row(path: 'C:/Demo/x.jpg')), isTrue);
      expect(hit('DEMO', Row(path: 'C:/Demo/x.jpg')), isTrue);
    });

    test('自由词也匹配音频标签：搜「周杰伦」不要求文件名带这三个字', () {
      expect(hit('周杰伦', Row(name: '01.mp3', artist: '周杰伦')), isTrue);
      expect(hit('范特西', Row(name: '01.mp3', album: '范特西')), isTrue);
      expect(hit('七里香', Row(name: '01.mp3', title: '七里香')), isTrue);
    });

    test('取反：-截图 不能变成「必须包含截图」', () {
      final shot = Row(name: '截图_1.png');
      final photo = Row(name: 'IMG_0001.jpg');
      expect(hit('-截图', shot), isFalse);
      expect(hit('-截图', photo), isTrue);
    });
  });

  group('像素尺寸', () {
    test('w>2560 按真实宽度筛，没有像素信息的行不命中', () {
      expect(hit('w>2560', Row(width: 4032, height: 3024)), isTrue);
      expect(hit('w>2560', Row(width: 1920, height: 1080)), isFalse);
      expect(hit('w>2560', Row()), isFalse);
    });

    test('裸写 w1920 是精确相等', () {
      expect(hit('w1920', Row(width: 1920, height: 1080)), isTrue);
      expect(hit('w1920', Row(width: 1921, height: 1080)), isFalse);
    });

    test('精确尺寸 3840x2160 与通配 3840x*', () {
      final uhd = Row(width: 3840, height: 2160);
      expect(hit('3840x2160', uhd), isTrue);
      expect(hit('3840x*', uhd), isTrue);
      expect(hit('3840x*', Row(width: 3840, height: 1080)), isTrue);
      expect(hit('3840x2160', Row(width: 3840, height: 1080)), isFalse);
      expect(hit('3840x2160', Row()), isFalse);
    });
  });

  group('构图与色彩（阈值是口径，不是实现细节）', () {
    test('横 / 竖 / 方按 5% 容差判', () {
      expect(hit('横', Row(width: 4032, height: 3024)), isTrue);
      expect(hit('竖', Row(width: 3024, height: 4032)), isTrue);
      expect(hit('方', Row(width: 1000, height: 1000)), isTrue);
      expect(hit('方', Row(width: 1000, height: 1060)), isFalse, reason: '0.943 已低于 0.95，判成竖');
    });

    test('没有像素信息时三种构图都不命中', () {
      expect(hit('横', Row()), isFalse);
      expect(hit('竖', Row()), isFalse);
      expect(hit('方', Row()), isFalse);
    });

    test('暖 / 冷 / 灰按 R−B 与 ±12 比较', () {
      expect(hit('暖', Row(rgb: 0xE8C070)), isTrue);
      expect(hit('冷', Row(rgb: 0x7080E8)), isTrue);
      expect(hit('灰', Row(rgb: 0x707070)), isTrue);
      expect(hit('暖', Row(rgb: 0x787070)), isFalse, reason: '差值 8 在阈值内，属中性');
      expect(hit('暖', Row()), isFalse);
    });

    test('亮 / 暗是明度区间，边界值算命中', () {
      expect(hit('亮', Row(luma: 62)), isTrue);
      expect(hit('亮', Row(luma: 61)), isFalse);
      expect(hit('暗', Row(luma: 34)), isTrue);
      expect(hit('暗', Row(luma: 35)), isFalse);
      expect(hit('lu>70', Row(luma: 88)), isTrue);
    });
  });

  group('元数据条件', () {
    test('cam：相机标识包含匹配', () {
      final row = Row(camera: 'Apple iPhone 15 Pro');
      expect(hit('cam:iphone', row), isTrue);
      expect(hit('cam:sony', row), isFalse);
      expect(hit('cam:sony', Row()), isFalse);
    });

    test('year：优先拍摄年，没有拍摄时间才退回修改年', () {
      final shot2019 = Row(shotMs: DateTime(2019, 6, 1).millisecondsSinceEpoch);
      expect(hit('year:2019', shot2019), isTrue);
      expect(hit('year:2026', shot2019), isFalse, reason: '有拍摄时间就不看 mtime');

      final noExif = Row(modifiedMs: DateTime(2023, 3, 1).millisecondsSinceEpoch);
      expect(hit('year:2023', noExif), isTrue);
    });

    test('size>10mb 按 1024 进位换算', () {
      expect(hit('size>10mb', Row(size: 10 * 1024 * 1024 + 1)), isTrue);
      expect(hit('size>10mb', Row(size: 10 * 1024 * 1024)), isFalse);
      expect(hit('size>10mb', Row(size: 999)), isFalse);
    });

    test('时长支持 秒 / 分 / 时，且和体积单位不能混', () {
      expect(hit('dur>3m', Row(durationMs: 181000)), isTrue);
      expect(hit('dur>3m', Row(durationMs: 180000)), isFalse);
      expect(hit('时长<30s', Row(durationMs: 12000)), isTrue);
      expect(hit('dur>1h', Row(durationMs: 3600000)), isFalse);
    });

    test('采样率与码率', () {
      expect(hit('sr>=44100', Row(sampleRate: 44100)), isTrue);
      expect(hit('br<320', Row(bitrateKbps: 192)), isTrue);
      expect(hit('br<320', Row(bitrateKbps: 320)), isFalse);
      expect(hit('br<320', Row()), isFalse);
    });

    test('artist: / album: / cam: 的中文别名和英文等价', () {
      expect(hit('artist:jay', Row(artist: 'Jay Chou')), isTrue);
      expect(hit('艺人:周杰伦', Row(artist: '周杰伦')), isTrue, reason: '中文前缀只占 3 个字符，不能按英文 7 个切');
      expect(hit('专辑:范特西', Row(album: '范特西')), isTrue);
      expect(hit('相机:iphone', Row(camera: 'Apple iPhone 15 Pro')), isTrue);
      expect(hit('artist:', Row(artist: 'Jay Chou')), isFalse, reason: '缺少关键词时退化成自由词，不命中');
    });
  });

  group('重复图片', () {
    test('dup 只留存在于给定集合里的行', () {
      final dupPaths = {'C:/a.jpg'};
      expect(hit('dup', Row(path: 'C:/a.jpg'), dupPaths: dupPaths), isTrue);
      expect(hit('dup', Row(path: 'C:/b.jpg'), dupPaths: dupPaths), isFalse);
      expect(hit('重复图片', Row(path: 'C:/a.jpg'), dupPaths: dupPaths), isTrue);
    });

    test('没有提供 dupPaths 时 dup 不命中任何行（不是「全部命中」）', () {
      expect(hit('dup', Row(path: 'C:/a.jpg')), isFalse);
    });
  });

  group('组合与降级', () {
    test('多个谓词叠加是 AND', () {
      final row = Row(width: 3024, height: 4032, rgb: 0xE8C070);
      expect(hit('竖 暖', row), isTrue);
      expect(hit('竖 冷', row), isFalse);
      expect(hit('竖 暖 w>1000', row), isTrue);
      expect(hit('竖 暖 w>5000', row), isFalse);
    });

    test('谓词与自由词可以混用', () {
      final row = Row(name: '旅拍.jpg', width: 4032, height: 3024);
      expect(hit('旅拍 横', row), isTrue);
      expect(hit('截图 横', row), isFalse);
    });

    test('解析失败不报错：`w>` 退化成自由词，不命中也不会抛', () {
      final q = IndexQuery.parse('w>');
      expect(q.isEmpty, isFalse);
      expect(q.matches(Row()), isFalse);
    });

    test('tokens 保留原始分词，供界面回显「你搜了什么」', () {
      final q = IndexQuery.parse('  旅拍   横  cam:sony ');
      expect(q.tokens, ['旅拍', '横', 'cam:sony']);
      expect(q.text, ['旅拍']);
      expect(q.hasPredicate, isTrue);
    });
  });
}