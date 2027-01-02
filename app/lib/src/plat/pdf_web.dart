// MED-IARY CONTRACT
// 职责：浏览器端：PDF 交给系统自带的阅读器（内嵌 iframe），这里不提供 pdfium。
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 浏览器端：PDF 交给系统自带的阅读器（内嵌 iframe），这里不提供 pdfium。
///
/// 桌面端不这么干，因为用户的机器上可能一个浏览器都没有。
library;

import 'dart:typed_data';

import 'pdf_types.dart';

bool get pdfAvailable => false;

int get pdfLastError => 0;

Future<PdfDoc?> openPdf({String? path, Uint8List? bytes}) async => null;