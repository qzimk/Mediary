// Acceptance checks for the 3D thumbnail renderer: a real mesh must produce a
// real picture. Run: dart run tool/mesh_check.dart
import 'dart:convert';
import 'dart:typed_data';

import '../lib/src/imps/mesh.dart';

int failures = 0;
void check(String name, bool ok) {
  if (!ok) failures++;
  print('${ok ? 'OK  ' : 'FAIL'}  $name');
}

/// ASCII STL of a unit cube (12 triangles).
Uint8List cubeAsciiStl() {
  const v = [
    [0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0],
    [0, 0, 1], [1, 0, 1], [1, 1, 1], [0, 1, 1],
  ];
  const faces = [
    [0, 2, 1], [0, 3, 2], [4, 5, 6], [4, 6, 7],
    [0, 1, 5], [0, 5, 4], [2, 3, 7], [2, 7, 6],
    [1, 2, 6], [1, 6, 5], [0, 4, 7], [0, 7, 3],
  ];
  final sb = StringBuffer('solid cube\n');
  for (final f in faces) {
    sb.writeln('facet normal 0 0 0\n outer loop');
    for (final i in f) {
      sb.writeln('  vertex ${v[i][0]} ${v[i][1]} ${v[i][2]}');
    }
    sb.writeln(' endloop\nendfacet');
  }
  sb.writeln('endsolid cube');
  return Uint8List.fromList(utf8.encode(sb.toString()));
}

Uint8List cubeBinaryStl() {
  final ascii = cubeAsciiStl();
  final text = utf8.decode(ascii);
  final re = RegExp(r'vertex\s+(\S+)\s+(\S+)\s+(\S+)');
  final nums = re.allMatches(text).map((m) => [
        double.parse(m[1]!), double.parse(m[2]!), double.parse(m[3]!),
      ]).toList();
  final tris = nums.length ~/ 3;
  final out = Uint8List(84 + tris * 50);
  final bd = ByteData.sublistView(out);
  bd.setUint32(80, tris, Endian.little);
  for (var t = 0; t < tris; t++) {
    final o = 84 + t * 50 + 12;
    for (var k = 0; k < 3; k++) {
      final p = nums[t * 3 + k];
      bd.setFloat32(o + k * 12, p[0], Endian.little);
      bd.setFloat32(o + k * 12 + 4, p[1], Endian.little);
      bd.setFloat32(o + k * 12 + 8, p[2], Endian.little);
    }
  }
  return out;
}

Uint8List cubeObj() {
  const s = '''
v 0 0 0
v 1 0 0
v 1 1 0
v 0 1 0
v 0 0 1
v 1 0 1
v 1 1 1
v 0 1 1
f 1 3 2
f 1 4 3
f 5 6 7
f 5 7 8
f 1 2 6
f 1 6 5
f 3 4 8
f 3 8 7
f 2 3 7
f 2 7 6
f 1 5 8
f 1 8 4
''';
  return Uint8List.fromList(utf8.encode(s));
}

void main() async {
  final ascii = readMesh('stl', cubeAsciiStl());
  check('ascii STL parsed', ascii != null && ascii.triangleCount == 12);
  // Regression: every triangle needs all three of its vertices, so an ASCII
  // cube must carry 36 vertices, not 12.
  check('ascii STL keeps all vertices', ascii!.positions.length ~/ 3 == 36);
  final asciiCov = meshCoverage(renderMeshRgba(ascii, 128, 128));
  check('ascii STL renders a full cube (coverage=$asciiCov)', asciiCov > 0.4);

  final bin = readMesh('stl', cubeBinaryStl());
  check('binary STL parsed', bin != null && bin.triangleCount == 12);

  final obj = readMesh('obj', cubeObj());
  check('OBJ parsed', obj != null && obj.triangleCount == 12);

  // Bounds must reflect the actual geometry.
  final b = meshBounds(obj!);
  check('bounds correct', b[0] == 0 && b[3] == 1 && b[4] == 1 && b[5] == 1);

  // A cube seen from a three-quarter angle must fill a sensible part of frame.
  final rgba = renderMeshRgba(obj, 128, 128);
  final cov = meshCoverage(rgba);
  check('cube renders visible pixels (coverage=$cov)', cov > 0.15 && cov < 0.85);

  // Shading must vary — a flat single-colour blob is not a recognisable render.
  final lums = <int>{};
  for (var i = 0; i < rgba.length; i += 4) {
    if (rgba[i + 3] > 8) lums.add(rgba[i]);
  }
  check('render has shading variation (${lums.length} tones)', lums.length >= 3);

  // Different shapes must produce different pictures.
  final flat = Mesh(
    Float32List.fromList([0, 0, 0, 4, 0, 0, 4, 0.02, 0, 0, 0.02, 0]),
    Uint32List.fromList([0, 1, 2, 0, 2, 3]),
  );
  final flatCov = meshCoverage(renderMeshRgba(flat, 128, 128));
  check('thin plate differs from cube', (flatCov - cov).abs() > 0.02);

  // Degenerate input must fail cleanly rather than draw nonsense.
  check('unsupported format returns null', readMesh('fbx', cubeObj()) == null);
  check('garbage returns null', readMesh('stl', Uint8List.fromList([1, 2, 3])) == null);
  final empty = Mesh(Float32List(0), Uint32List(0));
  check('empty mesh renders nothing', meshCoverage(renderMeshRgba(empty, 64, 64)) == 0);

  // Chunked (interactivity-friendly) rendering must be byte-identical to the
  // synchronous one-shot renderer — same picture, just scheduled in batches.
  final sync = renderMeshRgba(obj, 128, 128);
  var paused = 0;
  final chunked = await renderMeshRgbaChunked(obj, 128, 128,
      batchSize: 1, pause: () async => paused++);
  check('chunked render pauses between batches ($paused)', paused >= 12);
  check('chunked render matches sync render exactly',
      sync.length == chunked.length && _sameBytes(sync, chunked));

  print(failures == 0 ? '\nALL PASS' : '\n$failures CHECK(S) FAILED');
}

bool _sameBytes(Uint8List a, Uint8List b) {
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}