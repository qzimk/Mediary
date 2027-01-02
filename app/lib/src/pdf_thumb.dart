// MED-IARY CONTRACT
// 职责：维护 pdf_thumb.dart 已声明的公开接口及其现有单一职责。
// 边界：只修改本文件职责内逻辑；跨文件行为变化须同步调用方、实现与测试。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

import 'dart:js_interop';

/// Bridge to `web/pdfjs/pdf_thumb.js`, which renders page 1 with pdf.js.
@JS('mediaryPdfThumb')
external JSPromise? requestPdfThumb(JSUint8Array data);

extension type PdfThumb._(JSObject _) implements JSObject {
  external String get url;
  external num get width;
  external num get height;
}

Future<PdfThumb?> pdfThumbOf(JSUint8Array data) async {
  final promise = requestPdfThumb(data);
  if (promise == null) return null;
  final result = await promise.toDart;
  if (result == null || result.isUndefinedOrNull) return null;
  return PdfThumb._(result as JSObject);
}
