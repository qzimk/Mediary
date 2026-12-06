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
