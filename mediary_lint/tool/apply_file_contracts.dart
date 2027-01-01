// Adds short file-level contracts without changing any executable statement.
// Idempotent: files already containing MED-IARY CONTRACT are left untouched.
import 'dart:io';

const marker = '// MED-IARY CONTRACT';

const responsibilities = <String, String>{
  'app/lib/main.dart': '装配 Flutter 桌面入口、全局止损、调度与外壳。',
  'app/lib/src/thumbs.dart': '生产、缓存和调度各显示面的缩略图成品。',
  'app/lib/src/perf/tasks.dart': '按用户焦点与内存压力调度前后台任务。',
  'app/lib/src/ui/preview.dart': '承载预览浮层、媒体解码与播放器生命周期。',
  'app/lib/src/ui/gallery/virtual_grid.dart': '用有界实体卡片呈现全库虚拟网格。',
  'app/lib/src/imps/local_service.dart': '连接桌面端与本机索引服务的 HTTP 接口。',
  'service/bin/mediary_service.dart': '提供本机索引、扫描、查询与文件服务 HTTP  API。',
  'service/lib/audio_probe.dart': '提取音频元数据与波形，隔离解码失败。',
  'service/lib/image_probe.dart': '提取图片尺寸、主色与封面信息，隔离坏图。',
  'service/lib/query.dart': '执行索引查询、过滤与排序的纯查询逻辑。',
};

const redlines = <String, String>{
  'app/lib/main.dart': '不得移除冷启动安静期、imageCache 上限、RSS 探测或原生崩溃取证。',
  'app/lib/src/thumbs.dart':
      'direct 只能经 _directEligible；边长不得超过 480，禁止绕过重编码输出超大原图。',
  'app/lib/src/perf/tasks.dart': '不得绕过焦点让路、分档限流、交互静默与 RSS 降级；调并发须附同负载数据。',
  'app/lib/src/ui/preview.dart':
      'Player/Controller/Codec/Image 必须成对释放；预览切换不得让后台解码失去取消。',
  'app/lib/src/ui/gallery/virtual_grid.dart':
      '实体卡片数与帧内工作必须有界，禁止退化为全库 Widget 或全量同步布局。',
  'app/lib/src/plat/crash_io.dart': '取证失败不得影响界面；不得把原生崩溃误记成 Dart 异常或清空历史证据。',
  'service/bin/mediary_service.dart': '扫描、解码和压缩不得阻塞 HTTP 事件循环；不得删除或覆盖用户媒体。',
  'service/lib/audio_probe.dart': '整文件读取与解码必须留在 isolate；单个坏文件不得拖垮索引进程。',
  'service/lib/image_probe.dart': '尺寸探测不得无意解码整图；坏图必须局部失败并保留其余索引结果。',
};

const regressions = <String, String>{
  'app/lib/src/thumbs.dart':
      'flutter test --no-pub test/media_visual_thumb_test.dart；滚动 trace 复核 direct 尺寸。',
  'app/lib/src/perf/tasks.dart':
      'flutter test --no-pub test/task_priority_test.dart test/perf_budget_test.dart。',
  'app/lib/src/ui/gallery/virtual_grid.dart':
      'flutter test --no-pub test/virtual_grid_widget_test.dart test/gallery_geometry_test.dart。',
  'app/lib/src/ui/preview.dart':
      'flutter test --no-pub test/preview_loading_test.dart test/embedded_preview_test.dart。',
  'app/lib/main.dart': 'flutter analyze --no-pub；test/run_all.ps1 与冷启动、滚动压测。',
};

void main(List<String> args) {
  final root = args.isEmpty ? Directory.current.path : args.first;
  final targets = [
    Directory('$root/app/lib'),
    Directory('$root/service/lib'),
    Directory('$root/service/bin'),
  ];
  var changed = 0;
  var skipped = 0;
  for (final directory in targets) {
    if (!directory.existsSync()) continue;
    final files = directory
        .listSync(recursive: true)
        .whereType<File>()
        .where((file) => file.path.endsWith('.dart'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    for (final file in files) {
      final text = file.readAsStringSync();
      if (text.contains(marker)) {
        skipped++;
        continue;
      }
      final rel = file.path.substring(root.length + 1).replaceAll('\\', '/');
      final newline = text.contains('\r\n') ? '\r\n' : '\n';
      final contract = <String>[
        marker,
        '// 职责：${responsibilities[rel] ?? _summary(text, file)}',
        '// 边界：${_boundary(rel, text)}',
        '// 红线：${redlines[rel] ?? _defaultRedline(rel)}',
        '// 回归：${regressions[rel] ?? _defaultRegression(rel)}',
        '// END CONTRACT',
        '',
        '',
      ].join(newline);
      file.writeAsStringSync(contract + text);
      changed++;
      stdout.writeln('CONTRACT $rel');
    }
  }
  stdout.writeln('added=$changed existing=$skipped');
}

String _summary(String text, File file) {
  final lines = text.split(RegExp(r'\r?\n'));
  for (final raw in lines.take(80)) {
    final line = raw.trim();
    if (!(line.startsWith('//') ||
        line.startsWith('/*') ||
        line.startsWith('*'))) {
      if (line.isNotEmpty) break;
      continue;
    }
    var value = line
        .replaceFirst(RegExp(r'^///?\s?'), '')
        .replaceFirst(RegExp(r'^/\*+\s?'), '')
        .replaceFirst(RegExp(r'^\*\s?'), '')
        .trim();
    if (value.isEmpty ||
        value.startsWith('ignore') ||
        value.startsWith('ignore_for_file') ||
        value.startsWith('library')) {
      continue;
    }
    value = value.replaceAll('`', '');
    if (value.length > 96) value = '${value.substring(0, 95)}…';
    return value;
  }
  final name = file.uri.pathSegments.last;
  return '维护 $name 已声明的公开接口及其现有单一职责。';
}

String _boundary(String rel, String text) {
  if (RegExp(r'^\s*part\s+of\s+', multiLine: true).hasMatch(text)) {
    return '仅维护当前 part 分片，不改成独立 library，不新增跨层或循环依赖。';
  }
  if (rel.contains('/core/') ||
      rel.endsWith('/models.dart') ||
      rel.endsWith('/kinds.dart') ||
      rel.endsWith('/classify.dart')) {
    return '保持纯数据/纯逻辑，不引入 dart:io、网络、平台通道或 Flutter UI。';
  }
  if (rel.contains('/design/')) {
    return '只放设计令牌与通用视觉原语，不承载业务状态或文件访问。';
  }
  if (rel.startsWith('service/')) {
    return '保持服务接口向后兼容；重 I/O 与解码通过 isolate/批处理隔离。';
  }
  if (rel.contains('/plat/') || rel.contains('/imps/')) {
    return '平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。';
  }
  if (rel.contains('/ui/') ||
      rel.contains('/app/') ||
      rel.endsWith('/main.dart')) {
    return '构建层只装配与呈现；重活进调度器/isolate，监听与控制器随生命周期释放。';
  }
  return '只修改本文件职责内逻辑；跨文件行为变化须同步调用方、实现与测试。';
}

String _defaultRedline(String rel) {
  if (rel.contains('/plat/') || rel.contains('/imps/')) {
    return '不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。';
  }
  if (rel.startsWith('service/')) {
    return '不得阻塞服务事件循环，不得因单个坏文件中断全库索引，不得改动用户原文件。';
  }
  return '不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。';
}

String _defaultRegression(String rel) {
  if (rel.startsWith('service/')) {
    return 'dart analyze；dart test；改动接口时补对应协议/探针回归用例。';
  }
  return 'flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。';
}
