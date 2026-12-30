/// Web 无本地 LibreOffice，恒降级。
library;

class OfficeConvertResult {
  const OfficeConvertResult(
      {this.pdfPath,
      this.error,
      this.cancelled = false,
      this.missingLibreOffice = false});
  final String? pdfPath;
  final String? error;
  final bool cancelled;
  final bool missingLibreOffice;
}

class OfficeConvertCancel {
  bool _cancelled = false;
  bool get cancelled => _cancelled;
  void cancel() => _cancelled = true;
}

Future<bool> libreOfficeAvailable() async => false;

Future<OfficeConvertResult> convertOfficeToPdf(String path,
        {required int size,
        required int mtimeMs,
        void Function(String phase)? onPhase,
        OfficeConvertCancel? cancel}) async =>
    const OfficeConvertResult(
        error: '网页版不能借本机 LibreOffice 转换', missingLibreOffice: true);

void prewarmOfficeConvert(String path,
    {required int size, required int mtimeMs}) {}
