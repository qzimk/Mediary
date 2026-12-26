// Compare the real fixture files through the renderer.
// Run: dart run tool/fixture_probe.dart
import 'dart:io';
import '../lib/src/imps/mesh.dart';

void main() {
  final home = Platform.environment['USERPROFILE'] ?? '';
  final dir = '$home\\Desktop\\Mediary\\test-assets';
  for (final name in ['fixture-cube.obj', 'fixture-cube.stl']) {
    final bytes = File('$dir\\$name').readAsBytesSync();
    final ext = name.split('.').last;
    final m = readMesh(ext, bytes);
    if (m == null) {
      print('$name -> NULL');
      continue;
    }
    final rgba = renderMeshRgba(m, 256, 256);
    print('$name -> tris=${m.triangleCount} verts=${m.positions.length ~/ 3} '
        'coverage=${meshCoverage(rgba).toStringAsFixed(3)} '
        'bounds=${meshBounds(m)}');
  }
}