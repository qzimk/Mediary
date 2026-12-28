import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'plat/net.dart';
import 'plat/update.dart';

/// 当前版本，与 pubspec.yaml version 同步（改版本时两处一起改）。
const kAppVersion = '0.3.0';

/// 发布源：GitHub Releases。仓库私有/未发 Release 时接口 404，
/// 状态落 noSource（链路完整、诚实标注未接发布），不假装已是最新。
const kUpdateFeedUrl =
    'https://api.github.com/repos/qzimk/Mediary/releases/latest';

enum UpdatePhase {
  idle,
  checking,
  upToDate,
  available,
  downloading,
  readyToRestart,
  noSource,
  error,
}

/// 比较语义版本：a>b 返回正，相等 0，a<b 返回负。容忍 v 前缀与 +build。
int compareVersions(String a, String b) {
  List<int> parse(String v) => v
      .trim()
      .replaceFirst(RegExp(r'^[vV]'), '')
      .split('+')
      .first
      .split('-')
      .first
      .split('.')
      .map((s) => int.tryParse(s) ?? 0)
      .toList();
  final pa = parse(a), pb = parse(b);
  for (var i = 0; i < 3; i++) {
    final x = i < pa.length ? pa[i] : 0;
    final y = i < pb.length ? pb[i] : 0;
    if (x != y) return x.compareTo(y);
  }
  return 0;
}

/// 软件更新状态机：检查 → 后台静默下载 → 点击重启更新。
/// 下载在后台自动进行不打扰用户；重启更新后软件关闭、静默安装、
/// 自动重启，中间无安装器窗口无杂项弹窗。单例，左栏左上呈现。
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
      phase == UpdatePhase.downloading ||
      phase == UpdatePhase.readyToRestart;

  String get label => switch (phase) {
        UpdatePhase.idle => '检查更新',
        UpdatePhase.checking => '正在检查更新…',
        UpdatePhase.upToDate => '已是最新 · v$kAppVersion',
        UpdatePhase.available => '发现新版本 v$latestVersion · 后台下载中',
        UpdatePhase.downloading =>
          '新版本后台下载中 ${(progress * 100).clamp(0, 100).toStringAsFixed(0)}%',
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
    if (phase == UpdatePhase.checking ||
        phase == UpdatePhase.downloading) {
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
      final tag = (json['tag_name'] as String? ?? '').trim();
      latestVersion = tag.replaceFirst(RegExp(r'^[vV]'), '');
      if (tag.isEmpty || compareVersions(tag, kAppVersion) <= 0) {
        phase = UpdatePhase.upToDate;
        notifyListeners();
        return;
      }
      // 按平台挑安装包资产；挑不到仍报有新版本，下载时再诚实失败。
      final assets = (json['assets'] as List? ?? const [])
          .whereType<Map<String, dynamic>>()
          .toList();
      final picked = _pickAsset(assets);
      _assetUrl = picked?['browser_download_url'] as String?;
      _assetName = picked?['name'] as String?;
      phase = UpdatePhase.available;
    } catch (_) {
      phase = UpdatePhase.error;
    }
    notifyListeners();
    // 后台静默下载：发现新版本就直接下，不等用户点、不弹窗，
    // 下完左上变「点击重启更新」，用户只在重启那一下参与。
    if (phase == UpdatePhase.available) download();
  }

  Map<String, dynamic>? _pickAsset(List<Map<String, dynamic>> assets) {
    bool nameHas(Map<String, dynamic> a, List<String> keys) {
      final n = (a['name'] as String? ?? '').toLowerCase();
      return keys.any(n.contains);
    }

    final order = switch (defaultTargetPlatform) {
      TargetPlatform.windows => ['.exe', '.msi', 'windows'],
      TargetPlatform.macOS => ['.dmg', '.pkg', 'macos', 'mac'],
      TargetPlatform.linux => ['.appimage', '.tar.gz', 'linux'],
      _ => const <String>[],
    };
    for (final key in order) {
      for (final a in assets) {
        if (nameHas(a, [key])) return a;
      }
    }
    return assets.isEmpty ? null : assets.first;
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
        _assetUrl!, _assetName ?? 'mediary-update.bin',
        onProgress: (p) {
      // 进度按整百分点通知，别让后台下载每块都刷左栏。
      if ((p * 100).floor() == (progress * 100).floor() && p < 1) return;
      progress = p;
      notifyListeners();
    });
    phase = _installerPath == null
        ? UpdatePhase.error
        : UpdatePhase.readyToRestart;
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
