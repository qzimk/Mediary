// MED-IARY CONTRACT
// 职责：服务日志与记账统计。
// 边界：只记账与打日志；业务判断留在调用方。
// 红线：日志不得写入凭据与文件内容。
// 回归：dart analyze；dart test。
// END CONTRACT

// Mediary · 服务日志与链路记账
//
// 2027-01-01 爬坡拆分第七块（scanner 前置块）：自 bin/mediary_service.dart
// 机械搬移，注释原样跟随、行为不变。WatchStats / kWatchStats /
// kDirtyStats 本就是公开名，无改名；_log 跨文件须改公开名 log，
// bin 内调用点同步改名（与 config 轮 _safeIsDir、duplicates 轮
// _dupPathSet 同一口径）。scanner 依赖 _log 与 kDirtyStats，先抽此块，
// 之后再拆 scanner 本体。
// 回归：dart analyze bin lib test；dart test（service）对照拆分基线。

import 'dart:io';

/// 监听器的自检面。`/api/watch` 直接读它——文件变更这条路是「看不见的」，
/// 没有计数就只能靠猜。
class WatchStats {
  int messages = 0;
  int events = 0;
  int bytes = 0;
  bool ready = false;
  bool fatal = false;
  String error = '';
  DateTime? lastAt;
  Map<String, Object?> toJson() => {
        'ready': ready,
        'fatal': fatal,
        'error': error,
        'messages': messages,
        'events': events,
        'bytes': bytes,
        'lastAt': lastAt?.toIso8601String(),
      };
}

final Map<String, WatchStats> kWatchStats = {};

/// 脏目录增量的记账：跑了几轮、一共改了几条、最后一次的目录与错误。
/// 和 [kWatchStats] 一样，是给「看不见的这条链路」留的证据。
final Map<String, Object?> kDirtyStats = {
  'rounds': 0,
  'entered': 0,
  'listed': 0,
  'changed': 0,
  'lastDirs': <String>[],
  'lastError': '',
  'lastAt': '',
};

void log(String message) {
  final ts = DateTime.now().toIso8601String().substring(11, 19);
  stdout.writeln('[$ts] $message');
}
