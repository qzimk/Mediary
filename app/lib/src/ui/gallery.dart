// MED-IARY CONTRACT
// 职责：维护 gallery.dart 已声明的公开接口及其现有单一职责。
// 边界：构建层只装配与呈现；重活进调度器/isolate，监听与控制器随生命周期释放。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/gestures.dart' show kSecondaryMouseButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../centers.dart';
import '../design/tokens.dart';
import '../imps/local_service.dart';
import '../library.dart';
import '../meta/edit.dart';
import '../meta/segments.dart';
import '../meta/spec.dart';
import '../meta/task_source.dart';
import '../models.dart';
import '../perf.dart';
import '../perf/frames.dart' show BuildProbe, BuildBeat;
import '../perf/tasks.dart' show TaskScheduler;
import '../plat/trace.dart';
import '../theme.dart';
import '../thumbs.dart';
import 'collections.dart';
import 'common.dart';
import 'content_thumb.dart';
import 'context_menu.dart';
import 'date_time_menu.dart';
import 'home.dart';
import 'gallery/geometry_engine.dart';
import 'gallery/time_ticks.dart';
import 'scroll_memory.dart';
import 'selection_bar.dart';
import 'settings.dart';
import 'thumb_pace.dart';

import 'package:media_kit_video/media_kit_video.dart'
    show NoVideoControls, Video;

import '../imps/video_trial.dart';
import '../video_kernel.dart';

part 'gallery/gallery_view.dart';
part 'gallery/view_spec.dart';
part 'gallery/virtual_grid.dart';
part 'gallery/sections.dart';
part 'gallery/media_card.dart';
part 'gallery/list_view.dart';
part 'gallery/table_view.dart';
part 'gallery/table_schema.dart';
part 'gallery/table_logic.dart';
part 'gallery/table_render.dart';
part 'gallery/table_controls.dart';
part 'gallery/timeline_view.dart';
part 'gallery/timeline_day.dart';
part 'gallery/timeline_picker.dart';
part 'gallery/month_grid.dart';
part 'gallery/folder_view.dart';
part 'gallery/dups_view.dart';
