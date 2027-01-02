// MED-IARY CONTRACT
// 职责：维护 fullscreen_io.dart 已声明的公开接口及其现有单一职责。
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

import 'dart:ffi' as ffi;
import 'dart:io';

/// Windows 全屏：user32 FFI 切窗口样式+铺满显示器，保存原矩形/样式供退出恢复。
bool _fs = false;
bool get isFullscreen => _fs;
int _savedStyle = 0;
List<int> _savedRect = const [0, 0, 0, 0];

bool toggleFullscreen() {
  if (!Platform.isWindows) return false;
  try {
    final user32 = ffi.DynamicLibrary.open('user32.dll');
    final getFg = user32.lookupFunction<ffi.IntPtr Function(), int Function()>('GetForegroundWindow');
    final getStyle = user32.lookupFunction<ffi.IntPtr Function(ffi.IntPtr, ffi.Int32), int Function(int, int)>('GetWindowLongPtrW');
    final setStyle = user32.lookupFunction<ffi.IntPtr Function(ffi.IntPtr, ffi.Int32, ffi.IntPtr), int Function(int, int, int)>('SetWindowLongPtrW');
    final setPos = user32.lookupFunction<ffi.Int32 Function(ffi.IntPtr, ffi.IntPtr, ffi.Int32, ffi.Int32, ffi.Int32, ffi.Int32, ffi.Uint32), int Function(int, int, int, int, int, int, int)>('SetWindowPos');
    final getRect = user32.lookupFunction<ffi.Int32 Function(ffi.IntPtr, ffi.Pointer<ffi.Int32>), int Function(int, ffi.Pointer<ffi.Int32>)>('GetWindowRect');
    final getMetric = user32.lookupFunction<ffi.Int32 Function(ffi.Int32), int Function(int)>('GetSystemMetrics');
    final hwnd = getFg();
    if (hwnd == 0) return _fs;
    const gwlStyle = -16;
    const wsOverlappedWindow = 0x00CF0000;
    const wsPopup = 0x80000000;
    const wsVisible = 0x10000000;
    if (!_fs) {
      _savedStyle = getStyle(hwnd, gwlStyle);
      final buf = _alloc4();
      if (getRect(hwnd, buf) != 0) {
        _savedRect = [buf[0], buf[1], buf[2], buf[3]];
      }
      _free(buf);
      setStyle(hwnd, gwlStyle, wsPopup | wsVisible);
      final w = getMetric(0), h = getMetric(1);
      setPos(hwnd, 0, 0, 0, w, h, 0x0020 | 0x0040);
      _fs = true;
    } else {
      setStyle(hwnd, gwlStyle, _savedStyle == 0 ? wsOverlappedWindow | wsVisible : _savedStyle);
      final r = _savedRect;
      setPos(hwnd, 0, r[0], r[1], r[2] - r[0], r[3] - r[1], 0x0020 | 0x0040);
      _fs = false;
    }
  } catch (_) {}
  return _fs;
}

ffi.Pointer<ffi.Int32> _alloc4() {
  final libc = ffi.DynamicLibrary.open('msvcrt.dll');
  final malloc = libc.lookupFunction<ffi.Pointer<ffi.Void> Function(ffi.IntPtr), ffi.Pointer<ffi.Void> Function(int)>('malloc');
  return malloc(16).cast<ffi.Int32>();
}

void _free(ffi.Pointer<ffi.Int32> p) {
  final libc = ffi.DynamicLibrary.open('msvcrt.dll');
  final free = libc.lookupFunction<ffi.Void Function(ffi.Pointer<ffi.Void>), void Function(ffi.Pointer<ffi.Void>)>('free');
  free(p.cast());
}
