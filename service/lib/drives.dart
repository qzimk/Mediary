// MED-IARY CONTRACT
// 职责：盘符在线与卷信息探测。
// 边界：只做只读探测；不挂载、不写盘。
// 红线：探测失败按离线降级，不抛异常到主线。
// 回归：dart analyze；dart test。
// END CONTRACT

// Mediary · 盘在线判定与卷信息
//
// 2027-01-01 爬坡拆分第六块（scanner 前置块）：自 bin/mediary_service.dart
// 机械搬移，注释原样跟随、行为不变。driveOnline / volumeTypeOf /
// volumeLabelOf / kStaleDrives 本就是公开名，无改名；_kernel32 / _msvcrt
// 私有句柄随块搬移、块外无引用。driveOnline 依赖 config.dart 的
// ServiceConfig.safeIsDir，随搬移加 import。
// 回归：dart analyze bin lib test；dart test（service）对照拆分基线。

import 'dart:ffi';
import 'dart:io';

import 'config.dart';



/// 盘根是否在线。「设备未就绪」的空光驱 / 已拔的移动盘会在 `existsSync` 抛错，
/// 一律按离线处理——离线不是错误，是这一层要如实呈现的一种状态。
bool driveOnline(String letter) {
  if (letter == '/') return true;
  return ServiceConfig.safeIsDir('$letter:/');
}

/* ------------------------------------------------------------------ */
/* 卷类型与卷标（Windows）                                              */
/* ------------------------------------------------------------------ */

DynamicLibrary? _kernel32;
DynamicLibrary? _msvcrt;

/// 一块盘是哪一类载体：`fixed` / `removable` / `remote` / `cdrom` /
/// `ramdisk` / `unknown`。
///
/// 界面靠它区分「本机磁盘 / U 盘 / 映射网络盘」，而不是把所有盘符都画成
/// 同一个图标。非 Windows 一律报 `fixed`（挂载点语义由上层再细分）。
String volumeTypeOf(String letter) {
  if (!Platform.isWindows || letter.length != 1) return 'fixed';
  try {
    final kernel = _kernel32 ??= DynamicLibrary.open('kernel32.dll');
    final crt = _msvcrt ??= DynamicLibrary.open('msvcrt.dll');
    final getDriveType = kernel.lookupFunction<Uint32 Function(Pointer<Uint16>),
        int Function(Pointer<Uint16>)>('GetDriveTypeW');
    final malloc = crt.lookupFunction<Pointer<Uint8> Function(IntPtr),
        Pointer<Uint8> Function(int)>('malloc');
    final free = crt.lookupFunction<Void Function(Pointer<Uint8>),
        void Function(Pointer<Uint8>)>('free');
    final p = malloc(8).cast<Uint16>();
    p[0] = letter.codeUnitAt(0);
    p[1] = 0x3A; // :
    p[2] = 0x5C; // backslash
    p[3] = 0;
    final type = getDriveType(p);
    free(p.cast<Uint8>());
    return switch (type) {
      2 => 'removable',
      3 => 'fixed',
      4 => 'remote',
      5 => 'cdrom',
      6 => 'ramdisk',
      _ => 'unknown',
    };
  } catch (_) {
    return 'unknown';
  }
}

/// 卷标（用户在资源管理器里给盘起的名字）。取不到就是空串，不编造。
String volumeLabelOf(String letter) {
  if (!Platform.isWindows || letter.length != 1) return '';
  try {
    final kernel = _kernel32 ??= DynamicLibrary.open('kernel32.dll');
    final crt = _msvcrt ??= DynamicLibrary.open('msvcrt.dll');
    final getInfo = kernel.lookupFunction<
        Int32 Function(
            Pointer<Uint16>,
            Pointer<Uint16>,
            Uint32,
            Pointer<Uint32>,
            Pointer<Uint32>,
            Pointer<Uint32>,
            Pointer<Uint16>,
            Uint32),
        int Function(
            Pointer<Uint16>,
            Pointer<Uint16>,
            int,
            Pointer<Uint32>,
            Pointer<Uint32>,
            Pointer<Uint32>,
            Pointer<Uint16>,
            int)>('GetVolumeInformationW');
    final malloc = crt.lookupFunction<Pointer<Uint8> Function(IntPtr),
        Pointer<Uint8> Function(int)>('malloc');
    final free = crt.lookupFunction<Void Function(Pointer<Uint8>),
        void Function(Pointer<Uint8>)>('free');

    final root = malloc(8).cast<Uint16>();
    root[0] = letter.codeUnitAt(0);
    root[1] = 0x3A;
    root[2] = 0x5C;
    root[3] = 0;
    const labelChars = 256;
    final label = malloc(labelChars * 2).cast<Uint16>();
    final fsName = malloc(64 * 2).cast<Uint16>();
    final ok =
        getInfo(root, label, labelChars, nullptr, nullptr, nullptr, fsName, 64);
    var out = '';
    if (ok != 0) {
      final buf = StringBuffer();
      for (var i = 0; i < labelChars; i++) {
        final c = label[i];
        if (c == 0) break;
        buf.writeCharCode(c);
      }
      out = buf.toString().trim();
    }
    free(root.cast<Uint8>());
    free(label.cast<Uint8>());
    free(fsName.cast<Uint8>());
    return out;
  } catch (_) {
    return '';
  }
}

/// 变更通知溢出（或目录句柄失效）后「整盘都脏了」的盘。服务不会自动跑整盘
/// 增量——那是重活，得由界面上的许可条发起，跑完再清掉这个标记。
final Set<String> kStaleDrives = <String>{};
