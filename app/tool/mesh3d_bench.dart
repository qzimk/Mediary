// 3D 预览的渲染基准：面数 × 分辨率 × 是否贴图，外加进程 RSS。
//
//   dart run tool/mesh3d_bench.dart
//
// 这里量的是**纯光栅**（不含 Flutter 纹理上传、不含 isolate 往返），用来判断
// 「软件光栅这条路够不够用」。应用内的实测读数在 `_trace.log` 的 `P3D` 行。
import 'dart:io';
import 'dart:typed_data';

import '../lib/src/imps/mesh.dart';

void main() {
  final base = '${Directory.current.path}\\..\\test-assets\\models';
  final rss0 = ProcessInfo.currentRss;
  stdout.writeln('RSS start ${_mb(rss0)}');

  for (final entry in const [
    ('sphere-textured.obj', 'obj'),
    ('sphere-textured.glb', 'glb'),
    ('torus-plain.stl', 'stl'),
    ('big-100k.stl', 'stl'),
    ('big-200k.stl', 'stl'),
    ('big-200k-textured.glb', 'glb'),
  ]) {
    final name = entry.$1;
    final ext = entry.$2;
    final file = File('$base\\$name');
    if (!file.existsSync()) {
      stdout.writeln('$name 缺失，先跑 tool/mesh3d_fixtures.dart');
      continue;
    }
    final bytes = file.readAsBytesSync();
    final mtl = ext == 'obj' ? _mtl(base) : null;
    final sw = Stopwatch()..start();
    final mesh = readMesh(ext, bytes,
        maxTriangles: kMaxPreviewTriangles, mtlText: mtl);
    final parseMs = sw.elapsedMicroseconds / 1000;
    if (mesh == null) {
      stdout.writeln('$name 解析失败');
      continue;
    }
    final texCount = mesh.materials.where((m) => m.textureBytes != null).length;
    stdout.writeln('\n$name  tris=${mesh.triangleCount} '
        'verts=${mesh.positions.length ~/ 3} mats=${mesh.materials.length} '
        'texBytes=$texCount uv=${mesh.uvs != null} '
        'parse=${parseMs.toStringAsFixed(1)}ms '
        'rss=${_mb(ProcessInfo.currentRss)}');

    // 贴图在应用里由 dart:ui 解码；这里用同尺寸的程序化贴图代表解码后的样子。
    if (mesh.uvs != null) {
      for (final m in mesh.materials) {
        if (m.textureBytes == null && m.textureRef == null) continue;
        m.texture = _checkerTexture(256);
        m.textureBytes = null;
      }
    }

    // 64px 一帧 ≈ 只剩「投影 + 三角形装配」的固定成本，用来看瓶颈在哪一侧。
    renderMeshRgba(mesh, 64, 64, camera: const MeshCamera());
    final setupSw = Stopwatch()..start();
    renderMeshRgba(mesh, 64, 64, camera: const MeshCamera());
    stdout.writeln('   setup 64x64 '
        '${(setupSw.elapsedMicroseconds / 1000).toStringAsFixed(1)}ms');
    for (final side in const [320, 800, 1024]) {
      final best = <double>[];
      for (var r = 0; r < 3; r++) {
        final s2 = Stopwatch()..start();
        final rgba = renderMeshRgba(mesh, side, side);
        best.add(s2.elapsedMicroseconds / 1000);
        if (r == 2) {
          stdout.writeln('   ${side}x$side '
              '${best.map((v) => v.toStringAsFixed(1)).join('/')}ms '
              'cov=${meshCoverage(rgba).toStringAsFixed(2)}');
        }
      }
    }
    // 拖动档：320 见方的画布（预览实际用的那一档分辨率）。
    final dragBest = <double>[];
    for (var r = 0; r < 3; r++) {
      final s2 = Stopwatch()..start();
      final rgba = renderMeshRgba(mesh, 320, 288);
      dragBest.add(s2.elapsedMicroseconds / 1000);
      if (r == 2) {
        stdout.writeln('   drag 320x288 '
            '${dragBest.map((v) => v.toStringAsFixed(1)).join('/')}ms '
            'cov=${meshCoverage(rgba).toStringAsFixed(2)}');
      }
    }
  }

  stdout.writeln('\nRSS end ${_mb(ProcessInfo.currentRss)} '
      'peak=${_mb(ProcessInfo.maxRss)}');
}

String _mtl(String base) {
  final f = File('$base\\sphere-textured.mtl');
  return f.existsSync() ? f.readAsStringSync() : '';
}

String _mb(int bytes) => '${(bytes / (1024 * 1024)).toStringAsFixed(1)}MB';

MeshTexture _checkerTexture(int side) {
  final rgba = Uint8List(side * side * 4);
  for (var y = 0; y < side; y++) {
    for (var x = 0; x < side; x++) {
      final dark = ((x ~/ 16) + (y ~/ 16)) % 2 == 0;
      final o = (y * side + x) * 4;
      final v = dark ? 200 : 235;
      rgba[o] = v;
      rgba[o + 1] = dark ? 140 : 230;
      rgba[o + 2] = dark ? 70 : 220;
      rgba[o + 3] = 255;
    }
  }
  return MeshTexture(side, side, rgba);
}
