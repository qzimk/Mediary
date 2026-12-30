/// 旧 Office 格式（ppt/pps/odp/key）借 LibreOffice 无头转 PDF 查看。
///
/// 自研解析旧二进制 ppt 是周级工程且还原度差；Shell 只能给缩略图
/// 给不了逐页查看。借力路线：检测本机 LibreOffice → 无头转换 →
/// PDF 落缓存（路径+大小+mtime 寻址）→ 复用 PDF 影幕。没装就
/// 明确降级，不转圈、不假装。
library;

export 'office_convert_io.dart'
    if (dart.library.js_interop) 'office_convert_web.dart';
