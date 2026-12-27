import 'dart:io';
import 'package:image/image.dart' as img;
void main() {
  final p = (Platform.environment['USERPROFILE'] ?? '') + r"/Downloads/BaiduNetdiskDownload/Maya2022破解直装版/Maya2022破解直装版/x64/Maya/ADSK/MAYA/Ex_/Modeling/People/sourceimages/rp_alison_posed_spec_eyes01.tif";
  final bytes = File(p).readAsBytesSync();
  final sw = Stopwatch()..start();
  final dec = img.findDecoderForData(bytes);
  final info = dec?.startDecode(bytes);
  sw.stop();
  print('decoder=${dec.runtimeType} info=${info?.width}x${info?.height} in ${sw.elapsedMilliseconds}ms');
}
