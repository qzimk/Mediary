// MED-IARY CONTRACT
// 职责：PDF 内嵌渲染的平台无关类型。
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// PDF 内嵌渲染的平台无关类型。
///
/// 这里只有数据，不含任何渲染实现——桌面走 pdfium，浏览器走系统内置阅读器，
/// 两边返回同一套形状，预览层只认这几个类型。
library;

import 'dart:typed_data';

/// 一页的物理尺寸（PDF 点，1/72 英寸）。页面宽高在各页之间可能不同，
/// 所以按页存，不假设「整份文档一个比例」。
class PdfPageSize {
  const PdfPageSize(this.width, this.height);

  final double width;
  final double height;

  /// 高 / 宽。布局时用它锁住占位块的形状，避免出图那一刻页面跳高。
  double get ratio => (width > 0 && height > 0) ? height / width : 1.414;
}

class PdfInfo {
  const PdfInfo({required this.pageCount, required this.pageSizes});

  final int pageCount;
  final List<PdfPageSize> pageSizes;

  PdfPageSize sizeOf(int index) {
    if (pageSizes.isEmpty) return const PdfPageSize(595, 842);
    if (index < 0 || index >= pageSizes.length) return pageSizes.last;
    return pageSizes[index];
  }
}

/// 一页的像素结果：RGBA8888，长度 = width * height * 4。
class PdfBitmap {
  const PdfBitmap({required this.width, required this.height, required this.rgba});

  final int width;
  final int height;
  final Uint8List rgba;
}

/// 打开着的文档。渲染是异步的，且**永远不占 UI 线程**——
/// 桌面实现跑在常驻 worker isolate 上。
abstract class PdfDoc {
  PdfInfo get info;

  /// 把第 [index] 页渲染成约 [width] 像素宽的位图；失败返回 null。
  Future<PdfBitmap?> renderPage(int index, {required double width});

  void dispose();
}