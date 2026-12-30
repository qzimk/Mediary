/// Web 无本地 LibreOffice，恒降级。
library;

class OfficeConvertResult {
  const OfficeConvertResult({this.pdfPath, this.error});
  final String? pdfPath;
  final String? error;
}

Future<bool> libreOfficeAvailable() async => false;

Future<OfficeConvertResult> convertOfficeToPdf(String path,
        {required int size, required int mtimeMs}) async =>
    const OfficeConvertResult(error: '网页版不能借本机 LibreOffice 转换');
