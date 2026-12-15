/// 浏览器端：PDF 交给系统自带的阅读器（内嵌 iframe），这里不提供 pdfium。
///
/// 桌面端不这么干，因为用户的机器上可能一个浏览器都没有。
library;

import 'dart:typed_data';

import 'pdf_types.dart';

bool get pdfAvailable => false;

int get pdfLastError => 0;

Future<PdfDoc?> openPdf({String? path, Uint8List? bytes}) async => null;