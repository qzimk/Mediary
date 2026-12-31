/// 全量图库的轻量几何计划。
///
/// 这里只处理 typed data 和数字，不依赖 Flutter、不创建卡片 Widget。
/// UI isolate 只收集输入；[galleryLayoutWorker] 可交给 compute 在后台执行。
library;

import 'dart:math' as math;
import 'dart:typed_data';

const int galleryLayoutRows = 0;
const int galleryLayoutCols = 1;
const int galleryLayoutSquare = 2;
const double galleryLayoutGap = 8;

/// 分组也在后台完成，UI 只接收边界与源下标，不在全库 build 中建哈希桶。
const int galleryGroupingProvided = -1;
const int galleryGroupingNone = 0;
const int galleryGroupingDay = 1;
const int galleryGroupingMonth = 2;
const int galleryGroupingFolder = 3;

String _dayLabelFromKey(int key, DateTime now, DateTime today) {
  final year = key ~/ 10000;
  final month = (key % 10000) ~/ 100;
  final day = key % 100;
  final diff = today.difference(DateTime(year, month, day)).inDays;
  if (diff == 0) return '今天';
  if (diff == 1) return '昨天';
  if (diff == 2) return '前天';
  if (diff < 7) return '$diff 天前';
  if (year == now.year) return '$month 月 $day 日';
  return '$year 年 $month 月 $day 日';
}

Map<String, Object> _prepareGrouping(
  int mode,
  int count,
  Int32List dateKeys,
  List<String> folderKeys,
  double dayHeaderHeight,
  double groupHeaderHeight,
) {
  if (mode == galleryGroupingNone) {
    return <String, Object>{
      'sourceOrder': Int32List.fromList(List<int>.generate(count, (i) => i)),
      'sectionStarts': Int32List.fromList([0]),
      'sectionLengths': Int32List.fromList([count]),
      'headerHeights': Float64List.fromList([0]),
      'sectionLabels': <String>[''],
      'sectionTypes': Int32List.fromList([0]),
    };
  }
  final buckets = <List<int>>[];
  final sourceOrder = <int>[];
  final starts = <int>[];
  final lengths = <int>[];
  final headers = <double>[];
  final labels = <String>[];
  final types = <int>[];

  if (mode == galleryGroupingFolder) {
    final byKey = <String, int>{};
    final keys = <String>[];
    for (var i = 0; i < count; i++) {
      final key = folderKeys[i];
      var bucket = byKey[key];
      if (bucket == null) {
        bucket = buckets.length;
        byKey[key] = bucket;
        keys.add(key);
        buckets.add(<int>[]);
      }
      buckets[bucket].add(i);
    }
    final groups = List<int>.generate(keys.length, (i) => i)
      ..sort((a, b) => keys[a].compareTo(keys[b]));
    for (final group in groups) {
      starts.add(sourceOrder.length);
      lengths.add(buckets[group].length);
      headers.add(groupHeaderHeight);
      labels.add(keys[group]);
      types.add(3);
      sourceOrder.addAll(buckets[group]);
    }
  } else {
    final byKey = <int, int>{};
    final keys = <int>[];
    for (var i = 0; i < count; i++) {
      final key = dateKeys[i];
      var bucket = byKey[key];
      if (bucket == null) {
        bucket = buckets.length;
        byKey[key] = bucket;
        keys.add(key);
        buckets.add(<int>[]);
      }
      buckets[bucket].add(i);
    }
    final groups = List<int>.generate(keys.length, (i) => i)
      ..sort((a, b) => keys[b].compareTo(keys[a]));
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    for (final group in groups) {
      final key = keys[group];
      starts.add(sourceOrder.length);
      lengths.add(buckets[group].length);
      if (mode == galleryGroupingMonth) {
        headers.add(groupHeaderHeight);
        labels.add('${key ~/ 100} 年 ${key % 100} 月');
        types.add(2);
      } else {
        headers.add(dayHeaderHeight);
        labels.add(_dayLabelFromKey(key, now, today));
        types.add(1);
      }
      sourceOrder.addAll(buckets[group]);
    }
  }
  return <String, Object>{
    'sourceOrder': Int32List.fromList(sourceOrder),
    'sectionStarts': Int32List.fromList(starts),
    'sectionLengths': Int32List.fromList(lengths),
    'headerHeights': Float64List.fromList(headers),
    'sectionLabels': labels,
    'sectionTypes': Int32List.fromList(types),
  };
}

/// 后台计算的返回值通过 Map 跨 isolate，避免自定义对象的消息传递限制。
Map<String, Object> galleryLayoutWorker(Map<String, Object> input) {
  var rowAspects = input['rowAspects']! as Float64List;
  var colAspects = input['colAspects']! as Float64List;
  var audioWidths = input['audioWidths']! as Float64List;
  var audioFlags = input['audioFlags']! as Uint8List;
  var sectionStarts = input['sectionStarts']! as Int32List;
  var sectionLengths = input['sectionLengths']! as Int32List;
  var headerHeights = input['headerHeights']! as Float64List;
  var yearMonths = input['yearMonths']! as Int32List;
  final withTime = input['withTime']! as bool;
  final width = (input['width']! as num).toDouble();
  final density = (input['density']! as num).toDouble();
  final audioRowHeight = (input['audioRowHeight']! as num).toDouble();
  final mode = input['mode']! as int;
  final count = rowAspects.length;
  final groupMode = input['groupMode'] as int? ?? galleryGroupingProvided;
  final dateKeys = input['dateKeys'] as Int32List? ?? yearMonths;
  final folderKeys = input['folderKeys'] as List<String>? ?? const <String>[];
  late final Int32List sourceOrder;
  late final List<String> sectionLabels;
  late final Int32List sectionTypes;
  if (groupMode == galleryGroupingProvided) {
    sourceOrder = Int32List(0);
    sectionLabels = const <String>[];
    sectionTypes = Int32List(0);
  } else {
    final prepared = _prepareGrouping(
      groupMode,
      count,
      dateKeys,
      folderKeys,
      (input['dayHeaderHeight'] as num? ?? 58).toDouble(),
      (input['groupHeaderHeight'] as num? ?? 54).toDouble(),
    );
    sourceOrder = prepared['sourceOrder']! as Int32List;
    sectionStarts = prepared['sectionStarts']! as Int32List;
    sectionLengths = prepared['sectionLengths']! as Int32List;
    headerHeights = prepared['headerHeights']! as Float64List;
    sectionLabels = prepared['sectionLabels']! as List<String>;
    sectionTypes = prepared['sectionTypes']! as Int32List;
    final oldRows = rowAspects;
    final oldCols = colAspects;
    final oldAudioWidths = audioWidths;
    final oldAudioFlags = audioFlags;
    final oldMonths = yearMonths;
    rowAspects = Float64List(count);
    colAspects = Float64List(count);
    audioWidths = Float64List(count);
    audioFlags = Uint8List(count);
    yearMonths = Int32List(count);
    for (var i = 0; i < count; i++) {
      final source = sourceOrder[i];
      rowAspects[i] = oldRows[source];
      colAspects[i] = oldCols[source];
      audioWidths[i] = oldAudioWidths[source];
      audioFlags[i] = oldAudioFlags[source];
      yearMonths[i] = oldMonths[source];
    }
  }

  final left = Float64List(count);
  final top = Float64List(count);
  final cardWidth = Float64List(count);
  final cardHeight = Float64List(count);
  final headerSection = <int>[];
  final headerTop = <double>[];
  final headerHeight = <double>[];
  var maxCardHeight = 0.0;
  var y = 0.0;

  void put(int index, double x, double yy, double w, double h) {
    left[index] = x;
    top[index] = yy;
    cardWidth[index] = w;
    cardHeight[index] = h;
    if (h > maxCardHeight) maxCardHeight = h;
  }

  if (width >= 4 && count > 0) {
    for (var section = 0; section < sectionStarts.length; section++) {
      final start = sectionStarts[section];
      final length = sectionLengths[section];
      if (length <= 0 || start < 0 || start + length > count) continue;
      final header = headerHeights[section];
      if (header > 0) {
        headerSection.add(section);
        headerTop.add(y);
        headerHeight.add(header);
        y += header;
      }

      if (mode == galleryLayoutSquare) {
        final target = 172 * density;
        final columns =
            ((width + galleryLayoutGap) / (target + galleryLayoutGap))
                .floor()
                .clamp(2, 12);
        final tile = (width - galleryLayoutGap * (columns - 1)) / columns;
        for (var local = 0; local < length; local++) {
          final row = local ~/ columns;
          final col = local % columns;
          put(
            start + local,
            col * (tile + galleryLayoutGap),
            y + row * (tile + galleryLayoutGap),
            tile,
            tile,
          );
        }
        final rows = (length + columns - 1) ~/ columns;
        y += rows * (tile + galleryLayoutGap);
        continue;
      }

      if (mode == galleryLayoutCols) {
        final targetColW = 208 * density;
        final columns =
            ((width + galleryLayoutGap) / (targetColW + galleryLayoutGap))
                .floor()
                .clamp(2, 7);
        final colW = (width - galleryLayoutGap * (columns - 1)) / columns;
        final colY = List<double>.filled(columns, 0);
        for (var local = 0; local < length; local++) {
          var col = 0;
          for (var c = 1; c < columns; c++) {
            if (colY[c] < colY[col]) col = c;
          }
          final index = start + local;
          final h = colW / colAspects[index];
          put(index, col * (colW + galleryLayoutGap), y + colY[col], colW, h);
          colY[col] += h + galleryLayoutGap;
        }
        y += colY.reduce(math.max);
        continue;
      }

      final targetH = 260 * density;
      final maxH = targetH * 1.8;
      var allAudio = length > 0;
      for (var local = 0; local < length; local++) {
        if (audioFlags[start + local] == 0) {
          allAudio = false;
          break;
        }
      }

      if (allAudio) {
        final h = audioRowHeight * density;
        final row = <int>[];
        var sum = 0.0;

        void flush({required bool fill}) {
          if (row.isEmpty) return;
          final gaps = galleryLayoutGap * (row.length - 1);
          final available = width - gaps;
          final natural = row.fold<double>(0, (s, i) => s + audioWidths[i]);
          var scale = fill && natural > 0 ? available / natural : 1.0;
          if (fill && scale < 1) scale = 1;
          final widths = <double>[
            for (final index in row) audioWidths[index] * scale,
          ];
          if (fill) {
            final used = widths.fold<double>(0, (s, w) => s + w);
            final rest = available - used;
            if (rest > 0.5) widths[widths.length - 1] += rest;
          }
          var x = 0.0;
          for (var i = 0; i < row.length; i++) {
            put(row[i], x, y, widths[i], h);
            x += widths[i] + galleryLayoutGap;
          }
          y += h + galleryLayoutGap;
          row.clear();
          sum = 0;
        }

        for (var local = 0; local < length; local++) {
          final index = start + local;
          final w = audioWidths[index];
          if (row.isNotEmpty && sum + galleryLayoutGap + w > width) {
            flush(fill: true);
          }
          row.add(index);
          sum += (row.length == 1 ? 0 : galleryLayoutGap) + w;
        }
        flush(fill: false);
        continue;
      }

      final row = <int>[];
      var sumW = 0.0;

      double heightFor(double sum, int n) {
        final available = width - galleryLayoutGap * (n - 1);
        if (available <= 0 || sum <= 0) return targetH;
        return targetH * available / sum;
      }

      void flush(double h) {
        if (row.isEmpty) return;
        var x = 0.0;
        var accumulated = 0.0;
        for (var i = 0; i < row.length; i++) {
          final index = row[i];
          late final double w;
          if (i == row.length - 1) {
            final rest =
                width - galleryLayoutGap * (row.length - 1) - accumulated;
            w = rest.clamp(1.0, width);
          } else {
            w = h * rowAspects[index];
            accumulated += w;
          }
          put(index, x, y, w, h);
          x += w + galleryLayoutGap;
        }
        y += h + galleryLayoutGap;
        row.clear();
        sumW = 0;
      }

      for (var local = 0; local < length; local++) {
        final index = start + local;
        row.add(index);
        sumW += targetH * rowAspects[index];
        final h = heightFor(sumW, row.length);
        if (h > targetH) continue;
        if (row.length >= 2) {
          final last = row.last;
          final sumPrevious = sumW - targetH * rowAspects[last];
          final previousH = heightFor(sumPrevious, row.length - 1);
          final closerPrevious =
              (previousH - targetH).abs() < (h - targetH).abs();
          if (closerPrevious && previousH <= maxH) {
            row.removeLast();
            sumW = sumPrevious;
            flush(previousH);
            row.add(last);
            sumW = targetH * rowAspects[last];
            continue;
          }
        }
        flush(h);
      }
      if (row.isNotEmpty) {
        final fill = heightFor(sumW, row.length);
        flush(fill <= maxH ? fill : targetH);
      }
    }
  }

  final order = List<int>.generate(count, (i) => i);
  if (mode == galleryLayoutCols) {
    order.sort((a, b) {
      final byTop = top[a].compareTo(top[b]);
      return byTop != 0 ? byTop : a.compareTo(b);
    });
  }
  final timeMonths = <int>[];
  final timeTops = <double>[];
  if (withTime && count > 0) {
    // 坐标轴必须单调：按显示顺序（top 升序）走，只在月份沿排序方向
    // 突破此前极值时落一格。旧实现按「每月的最早出现位置」排刻度，
    // 月份在序列里复现（拍摄时间与修改时间不一致、日期分组重排）时
    // 年份锚点就乱序（2026/2024/2025/2004…）。包络保证刻度与悬停
    // 读数同源单调，方向由显示序列首尾决定（升序递增、降序递减）。
    final descending =
        yearMonths[order.first] >= yearMonths[order.last];
    var extremum = yearMonths[order.first];
    timeMonths.add(extremum);
    timeTops.add(top[order.first]);
    for (final index in order) {
      final month = yearMonths[index];
      if (descending ? month < extremum : month > extremum) {
        extremum = month;
        timeMonths.add(month);
        timeTops.add(top[index]);
      }
    }
  }
  return <String, Object>{
    'left': left,
    'top': top,
    'width': cardWidth,
    'height': cardHeight,
    'order': Int32List.fromList(order),
    'headerSection': Int32List.fromList(headerSection),
    'headerTop': Float64List.fromList(headerTop),
    'headerHeight': Float64List.fromList(headerHeight),
    'contentHeight': y,
    'maxCardHeight': maxCardHeight,
    'timeMonths': Int32List.fromList(timeMonths),
    'timeTop': Float64List.fromList(timeTops),
    'sourceOrder': sourceOrder,
    'sectionStarts': sectionStarts,
    'sectionLengths': sectionLengths,
    'sectionLabels': sectionLabels,
    'sectionTypes': sectionTypes,
  };
}

/// UI 侧查询计划。数组按原始条目下标寻址，[order] 只用于纵向二分。
class GalleryGeometry {
  const GalleryGeometry({
    required this.left,
    required this.top,
    required this.width,
    required this.height,
    required this.order,
    required this.headerSection,
    required this.headerTop,
    required this.headerHeight,
    required this.contentHeight,
    required this.maxCardHeight,
    required this.timeMonths,
    required this.timeTop,
  });

  factory GalleryGeometry.fromMap(Map<String, Object> map) => GalleryGeometry(
        left: map['left']! as Float64List,
        top: map['top']! as Float64List,
        width: map['width']! as Float64List,
        height: map['height']! as Float64List,
        order: map['order']! as Int32List,
        headerSection: map['headerSection']! as Int32List,
        headerTop: map['headerTop']! as Float64List,
        headerHeight: map['headerHeight']! as Float64List,
        contentHeight: map['contentHeight']! as double,
        maxCardHeight: map['maxCardHeight']! as double,
        timeMonths: map['timeMonths']! as Int32List,
        timeTop: map['timeTop']! as Float64List,
      );

  final Float64List left;
  final Float64List top;
  final Float64List width;
  final Float64List height;
  final Int32List order;
  final Int32List headerSection;
  final Float64List headerTop;
  final Float64List headerHeight;
  final double contentHeight;
  final double maxCardHeight;
  final Int32List timeMonths;
  final Float64List timeTop;

  int get itemCount => order.length;

  int _lowerBound(double value) {
    var low = 0;
    var high = order.length;
    while (low < high) {
      final mid = low + ((high - low) >> 1);
      if (top[order[mid]] < value) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low;
  }

  /// 只返回与纵向范围相交的卡片。跳到任意深度都不遍历中间条目。
  Iterable<int> visibleIndices(double minY, double maxY) sync* {
    if (order.isEmpty || maxY < minY) return;
    var position = _lowerBound(minY - maxCardHeight - 1);
    while (position < order.length) {
      final index = order[position++];
      final cardTop = top[index];
      if (cardTop > maxY) break;
      if (cardTop + height[index] >= minY) yield index;
    }
  }

  Iterable<int> visibleHeaders(double minY, double maxY) sync* {
    // 分区头按 top 升序且不重叠：二分到 minY 附近再扫，
    // 深位置拖动时不再每帧从第 0 个头线性扫过几千个分区。
    var low = 0;
    var high = headerTop.length;
    while (low < high) {
      final mid = low + ((high - low) >> 1);
      if (headerTop[mid] < minY) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    // 紧邻的前一个头可能向下延伸进视口，从它开始扫。
    final start = low > 0 ? low - 1 : 0;
    for (var i = start; i < headerTop.length; i++) {
      if (headerTop[i] > maxY) break;
      if (headerTop[i] + headerHeight[i] >= minY) yield i;
    }
  }

  /// 位于某个偏移附近的条目，供滚动锚点与时间读数共用。
  int? itemAt(double offset) {
    if (order.isEmpty) return null;
    var position = _lowerBound(offset - maxCardHeight - 1);
    int? previous;
    while (position < order.length) {
      final index = order[position++];
      if (top[index] > offset) return previous ?? index;
      previous = index;
      if (top[index] + height[index] >= offset) return index;
    }
    return previous;
  }
}
