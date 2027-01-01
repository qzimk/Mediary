// MED-IARY CONTRACT
// 职责：维护 app_update.dart 已声明的公开接口及其现有单一职责。
// 边界：只修改本文件职责内逻辑；跨文件行为变化须同步调用方、实现与测试。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'plat/net.dart';
import 'plat/update.dart';

/// 当前版本，与 pubspec.yaml version 同步（改版本时两处一起改）。
const kAppVersion = '0.3.7+14';

/// 发布源：GitHub Releases。仓库私有/未发 Release 时接口 404，
/// 状态落 noSource（链路完整、诚实标注未接发布），不假装已是最新。
const kUpdateFeedUrl =
    'https://api.github.com/repos/qzimk/Mediary/releases/latest';

enum UpdatePhase {
  idle,
  checking,
  upToDate,
  available,

  /// 有新版本但 Release 里没有本平台可静默安装的资产：
  /// 只告知，不提示下载（点了也下不到能装的包）。
  availableNoDownload,
  downloading,
  readyToRestart,
  noSource,
  error,
}

/// 比较版本：a>b 返回正，相等 0，a<b 返回负。容忍 v 前缀。
/// 三段相同再比 +构建号：P0 覆盖同一 Release 只加构建号，
/// 不比构建号就永远检不出那次修复（2026-12-31 业主定核对准确）。
/// 缺构建号按 0：远程只有 tag 三段时，同三段本地带构建号即本地不旧。
int compareVersions(String a, String b) {
  (List<int>, int) parse(String v) {
    final t = v.trim().replaceFirst(RegExp(r'^[vV]'), '');
    final plus = t.split('+');
    final core = plus.first
        .split('-')
        .first
        .split('.')
        .map((e) => int.tryParse(e) ?? 0)
        .toList();
    final build = plus.length > 1 ? (int.tryParse(plus[1]) ?? 0) : 0;
    return (core, build);
  }

  final (pa, ba) = parse(a);
  final (pb, bb) = parse(b);
  for (var i = 0; i < 3; i++) {
    final x = i < pa.length ? pa[i] : 0;
    final y = i < pb.length ? pb[i] : 0;
    if (x != y) return x.compareTo(y);
  }
  return ba.compareTo(bb);
}

/// 远程版本号：Release 名带构建号（如「Mediary 0.3.4+11」）优先，
/// tag 只有三段。两者都解析不出返回 null（不误报有更新）。
String? remoteVersionOf({String? tag, String? name}) {
  final m = RegExp(r'(\d+\.\d+\.\d+\+\d+)').firstMatch(name ?? '');
  if (m != null) return m.group(1);
  final t = (tag ?? '').trim().replaceFirst(RegExp(r'^[vV]'), '');
  return RegExp(r'^\d+\.\d+\.\d+(\+\d+)?$').hasMatch(t) ? t : null;
}

enum UpdateDecision { upToDate, available, availableNoDownload }

/// 是否提示更新的纯判定：本地相等/更新不提示；远程更新但无
/// 本平台资产只告知不提示下载。
UpdateDecision decideUpdate(
    {required String current,
    required String? remote,
    required bool hasAsset}) {
  if (remote == null || compareVersions(remote, current) <= 0) {
    return UpdateDecision.upToDate;
  }
  return hasAsset
      ? UpdateDecision.available
      : UpdateDecision.availableNoDownload;
}

/// 软件更新状态机：只检测+提示，用户点击确认才下载
/// （2026-12-31 业主定：新版本不要自动下载）。下载后点击重启：
/// 软件关闭、静默安装、自动重启，中间无杂项弹窗。单例，左栏呈现。
class AppUpdate extends ChangeNotifier {
  AppUpdate._();
  static final AppUpdate i = AppUpdate._();

  UpdatePhase phase = UpdatePhase.idle;
  String? latestVersion;
  String? _assetUrl;
  String? _assetName;
  String? _installerPath;
  double progress = 0;
  bool _checkedOnce = false;

  bool get hasUpdate =>
      phase == UpdatePhase.available ||
      phase == UpdatePhase.availableNoDownload ||
      phase == UpdatePhase.downloading ||
      phase == UpdatePhase.readyToRestart;

  String get label => switch (phase) {
        UpdatePhase.idle => '检查更新',
        UpdatePhase.checking => '正在检查更新…',
        UpdatePhase.upToDate => '已是最新 · v$kAppVersion',
        UpdatePhase.available => '发现新版本 v$latestVersion · 点击下载',
        UpdatePhase.availableNoDownload => '发现新版本 v$latestVersion · 暂无本平台安装包',
        UpdatePhase.downloading =>
          '正在下载新版本 ${(progress * 100).clamp(0, 100).toStringAsFixed(0)}%',
        UpdatePhase.readyToRestart => '点击重启更新到 v$latestVersion',
        UpdatePhase.noSource => 'v$kAppVersion · 未接发布源',
        UpdatePhase.error => '更新失败 · 点击重试',
      };

  /// 首次呈现时自动检查一次，之后靠点击复查。
  void ensureChecked() {
    if (_checkedOnce) return;
    _checkedOnce = true;
    check();
  }

  Future<void> check() async {
    if (phase == UpdatePhase.checking || phase == UpdatePhase.downloading) {
      return;
    }
    phase = UpdatePhase.checking;
    notifyListeners();
    final res = await httpText(kUpdateFeedUrl,
        timeout: const Duration(seconds: 8),
        headers: const {'Accept': 'application/vnd.github+json'});
    if (res == null) {
      phase = UpdatePhase.error;
      notifyListeners();
      return;
    }
    if (res.status == 404) {
      phase = UpdatePhase.noSource;
      notifyListeners();
      return;
    }
    if (res.status != 200) {
      phase = UpdatePhase.error;
      notifyListeners();
      return;
    }
    try {
      final json = jsonDecode(res.body) as Map<String, dynamic>;
      final remote = remoteVersionOf(
          tag: json['tag_name'] as String?, name: json['name'] as String?);
      latestVersion = remote;
      final assets = (json['assets'] as List? ?? const [])
          .whereType<Map<String, dynamic>>()
          .toList();
      final picked = _pickAsset(assets);
      _assetUrl = picked?['browser_download_url'] as String?;
      _assetName = picked?['name'] as String?;
      phase = switch (decideUpdate(
          current: kAppVersion, remote: remote, hasAsset: _assetUrl != null)) {
        UpdateDecision.upToDate => UpdatePhase.upToDate,
        UpdateDecision.available => UpdatePhase.available,
        UpdateDecision.availableNoDownload => UpdatePhase.availableNoDownload,
      };
    } catch (_) {
      phase = UpdatePhase.error;
    }
    notifyListeners();
    // 只提示不自动下载：用户点左栏确认后 onTap 才进 download()。
  }

  Map<String, dynamic>? _pickAsset(List<Map<String, dynamic>> assets) {
    bool nameHas(Map<String, dynamic> a, List<String> keys) {
      final n = (a['name'] as String? ?? '').toLowerCase();
      return keys.any(n.contains);
    }

    // 只挑本平台能静默安装的资产：Windows 安装包（portable zip
    // 不算）、mac dmg/pkg、Linux AppImage/tar.gz（deb 需提权，
    // helper 装不了，不挑）。挑不到返回 null，不拿别平台的包顶替。
    final order = switch (defaultTargetPlatform) {
      TargetPlatform.windows => ['setup.exe', '.msi'],
      TargetPlatform.macOS => ['.dmg', '.pkg'],
      TargetPlatform.linux => ['.appimage', '.tar.gz'],
      _ => const <String>[],
    };
    for (final key in order) {
      for (final a in assets) {
        if (nameHas(a, [key])) return a;
      }
    }
    return null;
  }

  Future<void> download() async {
    if (phase != UpdatePhase.available) return;
    if (_assetUrl == null) {
      phase = UpdatePhase.error;
      notifyListeners();
      return;
    }
    phase = UpdatePhase.downloading;
    progress = 0;
    notifyListeners();
    _installerPath = await downloadUpdate(
        _assetUrl!, _assetName ?? 'mediary-update.bin', onProgress: (p) {
      // 进度按整百分点通知，别让后台下载每块都刷左栏。
      if ((p * 100).floor() == (progress * 100).floor() && p < 1) return;
      progress = p;
      notifyListeners();
    });
    phase =
        _installerPath == null ? UpdatePhase.error : UpdatePhase.readyToRestart;
    notifyListeners();
  }

  Future<void> restart() async {
    if (phase != UpdatePhase.readyToRestart) return;
    final ok = await restartForUpdate(_installerPath);
    if (!ok) {
      phase = UpdatePhase.error;
      notifyListeners();
    }
  }

  /// 左上整行点击：按阶段推进链路。
  void onTap() {
    switch (phase) {
      case UpdatePhase.available:
        download();
      case UpdatePhase.readyToRestart:
        restart();
      case UpdatePhase.checking:
      case UpdatePhase.downloading:
        break;
      default:
        check();
    }
  }
}
