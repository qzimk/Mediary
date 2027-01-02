// MED-IARY CONTRACT
// 职责：桌面侧的权限入口实现。
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 桌面侧的权限入口实现。
import 'dart:io';

import 'package:flutter/services.dart';

/// macOS：直接把用户送到「完全磁盘访问权限」列表页。
///
/// 这是唯一能把「桌面 / 文稿 / 下载 / 外接盘」一次性放开的开关：打开一次，
/// Mediary 作为整体就有了全盘读权限，不用逐个目录授权。Linux 上没有对应物，
/// 返回 false 让调用方改走「复制授权命令」。
Future<bool> openDiskAccessSettings() async {
  try {
    if (Platform.isMacOS) {
      final r = await Process.run(
        'open',
        ['x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles'],
      );
      return r.exitCode == 0;
    }
    if (Platform.isLinux) {
      // GNOME 有「隐私」页，但没有统一的全盘授权页；用户要的是属主/ACL，
      // 所以这里只把文件管理器打开到 home，剩下的交给复制命令。
      final r = await Process.run('xdg-open', [Platform.environment['HOME'] ?? '/']);
      return r.exitCode == 0;
    }
  } catch (_) {}
  return false;
}

/// Linux：一条不会误删数据的授权命令。
///
/// 用 `setfacl` 而不是 `chown`——只加读权限、不动属主，撤销就是 `-x`。
/// 返回空串表示这个平台不需要（Windows / macOS 都走系统设置）。
String grantCommand(String path) {
  if (!Platform.isLinux || path.isEmpty) return '';
  final user = Platform.environment['USER'] ?? r'$USER';
  return 'sudo setfacl -R -m u:$user:rX "$path"';
}

/// Linux 上常见的一条补充：目录能被「穿过」但读不到内容时，需要 x 位。
String grantDeniedHint() {
  if (Platform.isLinux) {
    return '若显示「被拒绝」，多半是目录属主是 root。上面那条 setfacl 只加读权限、不改属主；'
        '要撤销就把 -m 换成 -x。装了 flatpak/snap 版的话，还得给应用加 --filesystem 访问。';
  }
  if (Platform.isMacOS) {
    return 'macOS 的「完全磁盘访问权限」是按应用整体授权的：把 Mediary.app 拖进列表、勾上，'
        '再重启一次索引服务，桌面 / 文稿 / 下载 / 外接盘就都能读了。';
  }
  if (Platform.isWindows) {
    return 'Windows 没有额外的「全盘授权」开关：能列出的盘就是能读的。'
        '个别系统目录被 ACL 挡住属于正常，不影响个人文件扫描。';
  }
  return '';
}

/// 索引服务的可执行文件位置。
///
/// macOS 优先找 app 包内（`Contents/Helpers/`）的副本——只有这个位置启动的
/// 服务才会被 TCC 认成 Mediary 自己的子进程，用户给的权限才算数。
List<String> helperCandidates() {
  final exe = Platform.resolvedExecutable;
  final dir = File(exe).parent.path;
  final out = <String>[];
  if (Platform.isMacOS) {
    // .../Mediary.app/Contents/MacOS/mediary → .../Contents/Helpers/mediary_service
    out.add('$dir/../Helpers/mediary_service');
    final home = Platform.environment['HOME'] ?? '';
    if (home.isNotEmpty) {
      out.add('$home/Library/Application Support/Mediary/mediary_service');
    }
  } else if (Platform.isLinux) {
    out.add('$dir/mediary_service');
    out.add('$dir/../../service/mediary_service');
    out.add('$dir/../../service/build/mediary_service');
  } else if (Platform.isWindows) {
    // 开发态 flutter run：exe 在 app/build/windows/x64/runner/Debug，
    // 仓库根在其上六级。优先 service/build 里的那份——服务的缓存路径
    // 按二进制位置推导（parent.parent/.cache），只有它落在 service/.cache，
    // 与手动单开时同一份索引；Debug 里的副本会把缓存劈到 runner/.cache。
    out.add('$dir\\..\\..\\..\\..\\..\\..\\service\\build\\mediary_service.exe');
    // 安装态：二进制与应用 exe 同目录。
    out.add('$dir\\mediary_service.exe');
    out.add('$dir\\..\\..\\..\\service\\build\\mediary_service.exe');
  }
  return out;
}

String? findHelper() {
  for (final p in helperCandidates()) {
    try {
      if (File(p).existsSync()) return File(p).absolute.path;
    } catch (_) {}
  }
  return null;
}

/// 索引服务进程句柄。只记我们自己起的那个：别人的进程不碰。
class ServiceHost {
  static Process? _child;

  static bool get launchedByApp => _child != null;

  /// 起服务。已经在跑就别起第二个（端口会被占，健康探测也会指向旧进程）。
  static Future<bool> start() async {
    if (_child != null) return true;
    final helper = findHelper();
    if (helper == null) return false;
    if (!Platform.isWindows) {
      try {
        await Process.run('chmod', ['+x', helper]);
      } catch (_) {}
    }
    try {
      _child = await Process.start(
        helper,
        const [],
        workingDirectory: File(helper).parent.parent.path,
        mode: ProcessStartMode.detachedWithStdio,
      );
      return true;
    } catch (_) {
      _child = null;
      return false;
    }
  }

  /// 授权之后必须换一个进程才生效（TCC 在进程启动时结算），所以「重启」
  /// 是权限流程的一部分，不是可选的运维操作。
  static Future<bool> restart() async {
    final child = _child;
    if (child != null) {
      try {
        child.kill(ProcessSignal.sigterm);
      } catch (_) {}
      await Future<void>.delayed(const Duration(milliseconds: 500));
      _child = null;
    }
    return start();
  }
}

Future<void> copyText(String text) async {
  if (text.isEmpty) return;
  try {
    await Clipboard.setData(ClipboardData(text: text));
  } catch (_) {}
}