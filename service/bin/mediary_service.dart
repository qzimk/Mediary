// MED-IARY CONTRACT
// 职责：索引服务入口组装。
// 边界：只组装配置、扫描器与 API 并启动；业务逻辑留在 lib。
// 红线：入口不得新增业务逻辑，新逻辑进对应模块。
// 回归：dart analyze；dart test。
// END CONTRACT

// Mediary · 本机文件索引服务
//
// 目的：让 Mediary 在桌面端启动后就能“后台静默读取”本机文件，
// 而不需要用户每次手选文件夹（浏览器安全模型不允许网页这样做）。
//
// 设计要点
//  - 纯 dart:io，无第三方依赖；Windows / macOS / Linux 同一份实现。
//  - 只监听 127.0.0.1，只服务索引里登记过的文件，不接受任意路径读取。
//  - 首次全量扫描，之后启动做增量比对（size + mtime），缓存落盘，秒开。
//  - 扫描在后台进行，界面可先用上次缓存，扫描结束再刷新。
//
// 运行：dart run bin/mediary_service.dart
// 编译：dart compile exe bin/mediary_service.dart -o build/mediary_service.exe

import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:mediary_service/api_server.dart';
import 'package:mediary_service/apply_update.dart';
import 'package:mediary_service/config.dart';
import 'package:mediary_service/drives.dart';
import 'package:mediary_service/index_store.dart';
import 'package:mediary_service/scanner.dart';
import 'package:mediary_service/stats.dart';
import 'package:mediary_service/watcher.dart';


/* ------------------------------------------------------------------ */
/* 入口                                                                */
/* ------------------------------------------------------------------ */

/// 把整个服务降到「后台优先级」——三个桌面端各有各的叫法，效果一致。
///
/// Windows 走 `SetPriorityClass(BELOW_NORMAL)`；macOS 与 Linux 都是 POSIX，
/// libc 里就有 `setpriority(PRIO_PROCESS, 0, n)`，等价于 `nice +10`（给谁都不抢）。
///
/// 扫描是纯后台活，前台永远应该先拿到 CPU。进程级降级比任何手写限速都稳：
/// 系统忙的时候把时间片让出去，界面闲下来它又自己跑满，不需要我们猜「现在算不算忙」。
///
/// 返回给横幅显示的实际档位；拿不到就用默认优先级，扫描本身照旧。
String _setBackgroundPriority() {
  try {
    if (Platform.isWindows) {
      final k32 = DynamicLibrary.open('kernel32.dll');
      final getCurrentProcess =
          k32.lookupFunction<IntPtr Function(), int Function()>(
              'GetCurrentProcess');
      final setPriorityClass = k32.lookupFunction<
          Int32 Function(IntPtr, Uint32),
          int Function(int, int)>('SetPriorityClass');
      const belowNormalPriorityClass = 0x00004000;
      final ok =
          setPriorityClass(getCurrentProcess(), belowNormalPriorityClass);
      return ok != 0 ? 'below-normal' : 'normal';
    }
    // macOS / Linux：DynamicLibrary.process() 能解析到 libc 导出的 POSIX 符号。
    final setpriority = DynamicLibrary.process().lookupFunction<
        Int32 Function(Int32, Uint32, Int32),
        int Function(int, int, int)>('setpriority');
    const prioProcess = 0; // PRIO_PROCESS
    const who = 0; // 自己
    const nice = 10; // 越低越让路，10 = nice +10
    final rc = setpriority(prioProcess, who, nice);
    return rc == 0 ? 'nice +$nice' : 'normal';
  } catch (_) {
    return 'normal';
  }
}

Future<void> main(List<String> args) async {
  // 静默更新 helper 模式：应用退出后由本二进制的临时副本等旧进程退出、
  // 静默安装、拉起新版，全程无窗口（见 lib/apply_update.dart）。
  final applyUpdate = parseApplyUpdateArgs(args);
  if (applyUpdate != null) {
    exit(await runApplyUpdate(
      installerPath: applyUpdate.installer,
      parentPid: applyUpdate.parentPid,
      appExe: applyUpdate.app,
      appImagePath: applyUpdate.appImage,
    ));
  }
  // 单例调度：已有实例在跑就直接退出，绝不顺延端口再开一个
  // （2027-01-01 业主杀出 6 个服务进程）。--allow-multi 仅供测试。
  if (!args.contains('--allow-multi')) {
    final existing = await kSingleton.acquire(
        firstPort: kDefaultPort, span: kPortSpan);
    if (existing != null) {
      stdout.writeln('mediary_service 已在 127.0.0.1:$existing 运行，本进程退出');
      return;
    }
  }
  final priorityLabel = _setBackgroundPriority();
  final cliRoots = args
      .where((a) => a.startsWith('--root='))
      .map((a) => a.substring(7).replaceAll('\\', '/'))
      .toList();
  final cliWorkers = args
      .where((a) => a.startsWith('--workers='))
      .map((a) => int.tryParse(a.substring(10)))
      .whereType<int>()
      .toList();
  final base = ServiceConfig.load();
  final config = cliRoots.isEmpty
      ? base
      : ServiceConfig(
          roots: cliRoots.map((r) => r.endsWith('/') ? r : '$r/').toList(),
          extraExcludes: base.extraExcludes,
          autoExcludes: base.autoExcludes,
          includeBinary: base.includeBinary,
          includeArchive: base.includeArchive,
        );
  final store = IndexStore();
  final scanner = Scanner(config, store,
      workers: cliWorkers.isEmpty ? null : cliWorkers.first);

  final loaded = await Scanner.loadCache(store);
  final server = ApiServer(store, scanner);
  await server.bind();

  stdout.writeln('');
  stdout.writeln('  Mediary · 本机索引服务');
  stdout.writeln('  ---------------------------------------------');
  stdout.writeln('  地址      http://127.0.0.1:${server.port}');
  stdout.writeln('  平台      ${Platform.operatingSystem}');
  stdout.writeln('  扫描范围  ${config.roots.join('  ')}');
  stdout.writeln(
      '  并发      ${scanner.poolWorkers} 个解码 worker / ${Platform.numberOfProcessors} 逻辑核 · 进程优先级 $priorityLabel');
  stdout.writeln('  缓存      ${loaded ? '${store.total} 个文件' : '无（首次全量扫描）'}');
  stdout.writeln('  端口      仅监听 127.0.0.1，不对外网开放');
  stdout.writeln('');

  if (args.contains('--scan-now')) {
    unawaited(scanner.start(kind: 'cli'));
  } else {
    // **启动不扫全盘。** 以前这里「没有缓存就全量扫、缓存超过 24 小时也全量
    // 扫」：一次全盘扫描实测 76–214 秒，用户双击图标只是想看一眼库，却先
    // 被这个后台活按住一个多核。现在启动只做两件事：读落盘索引、校验盘符。
    // 真要索引某个盘，由界面上的许可条发起（`POST /api/scan/start?d=C`）。
    log('startup · 不做全量重扫（索引 ${store.total} 条，'
        '缓存 ${loaded ? '已载入' : '不存在'}）');
    // 排除目录里的历史条目：异步清，不挡启动。
    unawaited(scanner.pruneExcluded());

    // 文件系统变更：递归监听在线盘，事件只标脏，静止 2 秒后才补脏目录。
    if (!args.contains('--no-watch')) {
      final dirtyDirs = <String, Set<String>>{};
      Timer? retry;
      DateTime? burstStart;
      void schedule() {
        final now = DateTime.now();
        burstStart ??= now;
        retry?.cancel();
        // 「该 scope 静止 ≥2 秒」才重算：一次拖拽会连着丢几十个事件，每个都
        // 算一遍等于把磁盘按在墙上摩擦。
        //
        // 但**纯 debounce 会被无穷事件饿死**（实测：构建/解压时事件连着来，
        // 2 秒的定时器被一次次重置，永远不触发，整条增量链路等于不存在）。
        // 所以加一个 10 秒上限：一个连续突发最多等 10 秒就必须算一次。
        final waited = now.difference(burstStart!);
        final delay = waited >= const Duration(seconds: 10)
            ? Duration.zero
            : const Duration(seconds: 2);
        retry = Timer(delay, () async {
          kDirtyStats['fire'] = ((kDirtyStats['fire'] as int?) ?? 0) + 1;
          if (dirtyDirs.isEmpty) {
            burstStart = null;
            return;
          }
          if (scanner.paused || scanner.running) {
            kDirtyStats['guardSkip'] =
                ((kDirtyStats['guardSkip'] as int?) ?? 0) + 1;
            retry?.cancel();
            retry = Timer(const Duration(seconds: 2), () {});
            return;
          }
          final taken = Map<String, Set<String>>.from(dirtyDirs);
          dirtyDirs.clear();
          burstStart = null;
          for (final entry in taken.entries) {
            try {
              final n = await scanner.rescanDirs(entry.value);
              kDirtyStats['rounds'] = (kDirtyStats['rounds'] as int) + 1;
              kDirtyStats['changed'] = (kDirtyStats['changed'] as int) + n;
              kDirtyStats['lastDirs'] = entry.value.take(5).toList();
              kDirtyStats['lastAt'] = DateTime.now().toIso8601String();
            } catch (e) {
              // 增量失败不能连累监听：记下来，等下一次事件再来。
              kDirtyStats['lastError'] = '$e';
              log('dirty rescan failed · $e');
            }
          }
        });
      }

      final watcher = DirWatcher((drive, dirs, overflow) {
        if (drive == '/') return;
        if (overflow) {
          // 缓冲区溢出：这一段变更已经不可枚举，只能整盘标脏。整盘重扫是
          // 重活，服务不自己跑——界面看到 stale 会发许可条。
          if (kStaleDrives.add(drive)) {
            log('dirty overflow · $drive 标脏，等界面发整盘增量');
          }
        }
        if (dirs.isNotEmpty) (dirtyDirs[drive] ??= <String>{}).addAll(dirs);
        schedule();
      });
      for (final r in config.roots) {
        if (driveOnline(driveKeyOf(r))) {
          unawaited(watcher.watchRoot(r));
        } else {
          log('watch · ${driveKeyOf(r)} 离线，先不挂监听');
        }
      }
    } else {
      log('watch · 已按 --no-watch 关闭');
    }
  }

  ProcessSignal.sigint.watch().listen((_) async {
    log('shutting down');
    await server.close();
    exit(0);
  });
}
