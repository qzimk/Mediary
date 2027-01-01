import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/centers.dart';
import 'package:mediary/src/kinds.dart';

/// FFmpeg/mpv 全格式包揽（2027-01-01 业主定）：分类表、服务扫描表、
/// 探针表三处扩展名不许再漂移——WMV/FLV/AIFF 的教训就是一处认、
/// 一处不认，文件落「其它」或扫不到。
Set<String> _extsIn(String path, String startMarker, String endMarker) {
  final text = File(path).readAsStringSync();
  final start = text.indexOf(startMarker);
  expect(start, greaterThanOrEqualTo(0), reason: '$path 缺 $startMarker');
  final end = text.indexOf(endMarker, start);
  expect(end, greaterThan(start), reason: '$path 缺 $endMarker');
  return RegExp(r"'([a-z0-9][a-z0-9+\-]*)'")
      .allMatches(text.substring(start, end))
      .map((m) => m.group(1)!)
      .toSet();
}

void main() {
  final videoExts = {
    for (final e in extKindMap.entries)
      if (e.value == MediaKind.video) e.key
  };
  final audioExts = {
    for (final e in extKindMap.entries)
      if (e.value == MediaKind.audio) e.key
  };

  test('音视频扩展名全集规模与代表格式在位', () {
    expect(videoExts.length, greaterThanOrEqualTo(95));
    expect(audioExts.length, greaterThanOrEqualTo(110));
    expect(
        videoExts,
        containsAll([
          'wmv', 'flv', 'mxf', 'nut', 'dv', 'wtv', 'dvr-ms', 'vro', 'tod',
          'mod', 'insv', 'lrv', 'swf', 'bik', 'smk', 'h264', 'hevc', 'av1',
          'y4m', 'ivf', 'mk3d', 'ogx', 'divx', '3gpp', 'mj2', 'm4s',
        ]));
    expect(
        audioExts,
        containsAll([
          'aiff', 'ape', 'shn', 'tta', 'wv', 'mpc', 'tak', 'dsf', 'dff',
          'caf', 'au', 'amr', 'ac3', 'eac3', 'dts', 'mka', 'mid', 'midi',
          'ra', 'spx', 'weba', 'm4b', 'aa', 'aax', 'voc', 'gsm', 'xm', 'it',
          'sid', 'spc', 'vgm',
        ]));
    // 撞名处理：.ts 代码优先不收视频，播放列表/裸流不收。
    expect(extKindMap['ts'], MediaKind.code);
    for (final e in ['m3u', 'pls', 'cue', 'asx', 'pcm', 'raw', 'dat']) {
      expect(videoExts.contains(e) || audioExts.contains(e), isFalse,
          reason: '$e 不收');
    }
  });

  test('分类归属：视频进视觉、音频进听觉，无一落其它', () {
    for (final ext in videoExts) {
      expect(centerOfKind(MediaKind.video, ext), MediaCenter.visual,
          reason: ext);
      expect(groupOfKind(MediaKind.video, ext), MediaGroup.video,
          reason: ext);
    }
    for (final ext in audioExts) {
      expect(centerOfKind(MediaKind.audio, ext), MediaCenter.audio,
          reason: ext);
      expect(groupOfKind(MediaKind.audio, ext), MediaGroup.audio,
          reason: ext);
    }
  });

  test('三表一致：扫描表与探针表覆盖分类表全部音视频', () {
    final scan = _extsIn('../service/bin/mediary_service.dart',
        'const Set<String> _mediaExts', 'const Set<String> _archiveExts');
    final probeAudio = _extsIn('../service/lib/audio_probe.dart',
        'const Set<String> kAudioExts', '/// 带音轨视频');
    final probeVideo = _extsIn('../service/lib/audio_probe.dart',
        'const Set<String> kVideoAudioExts', '/// 超过这个大小');
    for (final ext in videoExts) {
      expect(scan, contains(ext), reason: '扫描表缺视频 $ext');
      expect(probeVideo, contains(ext), reason: '探针表缺视频 $ext');
    }
    for (final ext in audioExts) {
      expect(scan, contains(ext), reason: '扫描表缺音频 $ext');
      expect(probeAudio, contains(ext), reason: '探针表缺音频 $ext');
    }
  });
}
