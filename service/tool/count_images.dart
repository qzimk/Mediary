import 'dart:convert';
import 'dart:io';
void main() {
  final raw = gzip.decode(File('.cache/index.json.gz').readAsBytesSync());
  final map = jsonDecode(utf8.decode(raw)) as Map<String, dynamic>;
  final files = (map['files'] as List).cast<Map<String, dynamic>>();
  const exts = {'jpg','jpeg','jpe','png','webp','gif','bmp','tif','tiff','ico'};
  var n = 0, bytes = 0, big = 0;
  for (final f in files) {
    final p = (f['p'] as String);
    final dot = p.lastIndexOf('.');
    if (dot < 0) continue;
    final e = p.substring(dot + 1).toLowerCase();
    if (!exts.contains(e)) continue;
    final s = (f['s'] as num?)?.toInt() ?? 0;
    if (s <= 512) continue;
    n++;
    bytes += s;
    if (s > 12 * 1024 * 1024) big++;
  }
  print('index=${files.length} images=$n totalMB=${(bytes / 1048576).round()} >12MB=$big');
}
