import 'dart:io';
import 'package:image/image.dart' as img;
void main() {
  final dir = (Platform.environment['USERPROFILE'] ?? '') + r"/Documents/Tencent Files/1175835683/nt_qq/nt_data/Video/2026-08/Thumb";
  final files = Directory(dir).listSync(recursive: true).whereType<File>().take(6).toList();
  for (final f in files) {
    final bytes = f.readAsBytesSync();
    final sw = Stopwatch()..start();
    final dec = img.findDecoderForData(bytes);
    final info = dec?.startDecode(bytes);
    final t1 = sw.elapsedMilliseconds;
    final frame = dec?.decodeFrame(0);
    final t2 = sw.elapsedMilliseconds;
    print('${f.path.split(RegExp(r"[\\/]")).last} ${bytes.length}B frames=${info?.numFrames} ${info?.width}x${info?.height} head=${t1}ms frame0=${t2}ms got=${frame?.width}x${frame?.height}');
  }
}

