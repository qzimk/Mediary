/// Minimal mesh reader + software rasteriser used to give 3D files a real
/// thumbnail. Pure Dart: no Flutter, no WebGL, so it is unit-testable and works
/// the same in every browser.
///
/// Supported: STL (binary and ASCII), OBJ (v/f), GLB (POSITION + indices).
/// Thumbnails only — we deliberately cap triangle count and ignore materials,
/// textures and animation. The goal is a recognisable silhouette, not a viewer.
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

/// Above this we decimate by striding; a thumbnail cannot show more detail
/// than this anyway, and decoding huge meshes would stall the UI.
const int kMaxTriangles = 24000;

class Mesh {
  Mesh(this.positions, this.indices);

  /// Flat xyz triples.
  final Float32List positions;

  /// Triangle vertex indices into [positions] (index = vertex, not component).
  final Uint32List indices;

  int get triangleCount => indices.length ~/ 3;
  bool get isEmpty => triangleCount == 0;
}

/// Read a mesh from bytes. Returns null when the format is unsupported or the
/// data is unusable — callers must then fall back, never fake a picture.
Mesh? readMesh(String ext, Uint8List bytes) {
  try {
    switch (ext.toLowerCase()) {
      case 'stl':
        return _readStl(bytes);
      case 'obj':
        return _readObj(bytes);
      case 'glb':
        return _readGlb(bytes);
      default:
        return null;
    }
  } catch (_) {
    return null;
  }
}

/* ---------------- STL ---------------- */

Mesh? _readStl(Uint8List b) {
  // Binary STL: 80-byte header, uint32 triangle count, then 50 bytes each.
  if (b.length >= 84) {
    final bd = ByteData.sublistView(b);
    final n = bd.getUint32(80, Endian.little);
    if (84 + n * 50 == b.length && n > 0) {
      final take = math.min(n, kMaxTriangles);
      final stride = n / take;
      final pos = Float32List(take * 9);
      final idx = Uint32List(take * 3);
      var w = 0;
      for (var k = 0; k < take; k++) {
        final t = (k * stride).floor();
        final o = 84 + t * 50 + 12; // skip normal
        for (var v = 0; v < 3; v++) {
          pos[w] = bd.getFloat32(o + v * 12, Endian.little);
          pos[w + 1] = bd.getFloat32(o + v * 12 + 4, Endian.little);
          pos[w + 2] = bd.getFloat32(o + v * 12 + 8, Endian.little);
          idx[k * 3 + v] = k * 3 + v;
          w += 3;
        }
      }
      return Mesh(pos, idx);
    }
  }
  // ASCII STL.
  final text = utf8.decode(b, allowMalformed: true);
  if (!text.contains('facet')) return null;
  final verts = <double>[];
  final idx = <int>[];
  final re = RegExp(r'vertex\s+(\S+)\s+(\S+)\s+(\S+)');
  var count = 0;
  for (final m in re.allMatches(text)) {
    verts.add(double.parse(m[1]!));
    verts.add(double.parse(m[2]!));
    verts.add(double.parse(m[3]!));
    idx.add(count++);
    if (count >= kMaxTriangles * 3) break;
  }
  // Keep whole triangles. `usable` counts vertices, and each vertex owns three
  // coordinates — truncating the coordinate list by the vertex count would
  // silently drop most of the mesh.
  final usable = (idx.length ~/ 3) * 3;
  if (usable < 3) return null;
  return Mesh(Float32List.fromList(verts.sublist(0, usable * 3)),
      Uint32List.fromList(idx.sublist(0, usable)));
}

/* ---------------- OBJ ---------------- */

Mesh? _readObj(Uint8List b) {
  final text = utf8.decode(b, allowMalformed: true);
  final verts = <double>[];
  final idx = <int>[];
  for (final raw in const LineSplitter().convert(text)) {
    final line = raw.trim();
    if (line.startsWith('v ')) {
      final p = line.split(RegExp(r'\s+'));
      if (p.length >= 4) {
        verts.add(double.parse(p[1]));
        verts.add(double.parse(p[2]));
        verts.add(double.parse(p[3]));
      }
    } else if (line.startsWith('f ')) {
      final p = line.split(RegExp(r'\s+'));
      final corner = <int>[];
      for (var i = 1; i < p.length; i++) {
        final tok = p[i].split('/').first;
        if (tok.isEmpty) continue;
        var vi = int.parse(tok);
        if (vi < 0) vi = (verts.length ~/ 3) + vi + 1; // relative index
        corner.add(vi - 1);
      }
      // Fan-triangulate polygons.
      for (var i = 1; i + 1 < corner.length; i++) {
        idx..add(corner[0])..add(corner[i])..add(corner[i + 1]);
      }
      if (idx.length >= kMaxTriangles * 3) break;
    }
  }
  if (idx.isEmpty || verts.isEmpty) return null;
  final vc = verts.length ~/ 3;
  final clean = <int>[];
  for (var i = 0; i + 2 < idx.length; i += 3) {
    final a = idx[i], b2 = idx[i + 1], c = idx[i + 2];
    if (a >= 0 && b2 >= 0 && c >= 0 && a < vc && b2 < vc && c < vc) {
      clean..add(a)..add(b2)..add(c);
    }
  }
  if (clean.isEmpty) return null;
  return Mesh(Float32List.fromList(verts), Uint32List.fromList(clean));
}

/* ---------------- GLB ---------------- */

Mesh? _readGlb(Uint8List b) {
  if (b.length < 20) return null;
  final bd = ByteData.sublistView(b);
  if (bd.getUint32(0, Endian.little) != 0x46546C67) return null; // 'glTF'
  var off = 12;
  Map<String, dynamic>? json;
  Uint8List? bin;
  while (off + 8 <= b.length) {
    final len = bd.getUint32(off, Endian.little);
    final type = bd.getUint32(off + 4, Endian.little);
    final start = off + 8;
    if (start + len > b.length) break;
    if (type == 0x4E4F534A) {
      json = jsonDecode(utf8.decode(b.sublist(start, start + len)))
          as Map<String, dynamic>;
    } else if (type == 0x004E4942) {
      bin = b.sublist(start, start + len);
    }
    off = start + len;
  }
  if (json == null || bin == null) return null;

  final accessors = (json['accessors'] as List?) ?? const [];
  final views = (json['bufferViews'] as List?) ?? const [];
  final meshes = (json['meshes'] as List?) ?? const [];
  final binBytes = bin;
  final binData = ByteData.sublistView(binBytes);

  List<double>? readVec3(int accessorIndex) {
    if (accessorIndex < 0 || accessorIndex >= accessors.length) return null;
    final a = accessors[accessorIndex] as Map<String, dynamic>;
    if (a['type'] != 'VEC3') return null;
    final count = (a['count'] as num).toInt();
    final bvIndex = (a['bufferView'] as num?)?.toInt();
    if (bvIndex == null || bvIndex >= views.length) return null;
    final bv = views[bvIndex] as Map<String, dynamic>;
    final base = ((bv['byteOffset'] as num?)?.toInt() ?? 0) +
        ((a['byteOffset'] as num?)?.toInt() ?? 0);
    final stride = (bv['byteStride'] as num?)?.toInt() ?? 12;
    final comp = (a['componentType'] as num).toInt();
    if (comp != 5126) return null; // float only; quantised meshes fall back
    final out = <double>[];
    for (var i = 0; i < count; i++) {
      final o = base + i * stride;
      if (o + 12 > binBytes.length) break;
      out..add(binData.getFloat32(o, Endian.little))
        ..add(binData.getFloat32(o + 4, Endian.little))
        ..add(binData.getFloat32(o + 8, Endian.little));
    }
    return out;
  }

  List<int>? readIndices(int accessorIndex) {
    if (accessorIndex < 0 || accessorIndex >= accessors.length) return null;
    final a = accessors[accessorIndex] as Map<String, dynamic>;
    final count = (a['count'] as num).toInt();
    final bvIndex = (a['bufferView'] as num?)?.toInt();
    if (bvIndex == null || bvIndex >= views.length) return null;
    final bv = views[bvIndex] as Map<String, dynamic>;
    final base = ((bv['byteOffset'] as num?)?.toInt() ?? 0) +
        ((a['byteOffset'] as num?)?.toInt() ?? 0);
    final comp = (a['componentType'] as num).toInt();
    final out = <int>[];
    for (var i = 0; i < count; i++) {
      switch (comp) {
        case 5121:
          out.add(binBytes[base + i]);
        case 5123:
          out.add(binData.getUint16(base + i * 2, Endian.little));
        case 5125:
          out.add(binData.getUint32(base + i * 4, Endian.little));
        default:
          return null;
      }
    }
    return out;
  }

  final verts = <double>[];
  final idx = <int>[];
  for (final m in meshes) {
    final prims = ((m as Map<String, dynamic>)['primitives'] as List?) ?? const [];
    for (final p in prims) {
      final prim = p as Map<String, dynamic>;
      final posAcc = ((prim['attributes'] as Map?)?['POSITION'] as num?)?.toInt();
      if (posAcc == null) continue;
      final pos = readVec3(posAcc);
      if (pos == null || pos.isEmpty) continue;
      final baseVertex = verts.length ~/ 3;
      verts.addAll(pos);
      final iAcc = (prim['indices'] as num?)?.toInt();
      final ii = iAcc == null ? null : readIndices(iAcc);
      if (ii != null) {
        for (var i = 0; i + 2 < ii.length; i += 3) {
          idx..add(baseVertex + ii[i])
            ..add(baseVertex + ii[i + 1])
            ..add(baseVertex + ii[i + 2]);
        }
      } else {
        for (var i = 0; i + 2 < pos.length ~/ 3; i += 3) {
          idx..add(baseVertex + i)
            ..add(baseVertex + i + 1)
            ..add(baseVertex + i + 2);
        }
      }
      if (idx.length >= kMaxTriangles * 3) break;
    }
    if (idx.length >= kMaxTriangles * 3) break;
  }
  if (idx.isEmpty || verts.isEmpty) return null;
  return Mesh(Float32List.fromList(verts), Uint32List.fromList(idx));
}

/* ---------------- rendering ---------------- */

/// Bounding box of a mesh, as (minX, minY, minZ, maxX, maxY, maxZ).
List<double> meshBounds(Mesh m) {
  var minX = double.infinity, minY = double.infinity, minZ = double.infinity;
  var maxX = double.negativeInfinity,
      maxY = double.negativeInfinity,
      maxZ = double.negativeInfinity;
  for (var i = 0; i + 2 < m.positions.length; i += 3) {
    final x = m.positions[i], y = m.positions[i + 1], z = m.positions[i + 2];
    if (!x.isFinite || !y.isFinite || !z.isFinite) continue;
    if (x < minX) minX = x;
    if (y < minY) minY = y;
    if (z < minZ) minZ = z;
    if (x > maxX) maxX = x;
    if (y > maxY) maxY = y;
    if (z > maxZ) maxZ = z;
  }
  if (!minX.isFinite) return [0, 0, 0, 0, 0, 0];
  return [minX, minY, minZ, maxX, maxY, maxZ];
}

/// Render a three-quarter view of [mesh] into RGBA pixels.
///
/// Orthographic projection with a z-buffer and flat Lambert shading: cheap,
/// stable, and enough to recognise a shape. Background is transparent so the
/// card's own backdrop shows through.
Uint8List renderMeshRgba(Mesh mesh, int width, int height) {
  final r = _MeshRender(mesh, width, height);
  r.renderRange(0, r.triangleCount);
  return r.px;
}

/// Same picture as [renderMeshRgba], rasterised in batches of [batchSize]
/// triangles with [pause] awaited between batches. On Flutter Web there is no
/// worker isolate, so chunking is what keeps a 24k-triangle mesh from freezing
/// interaction while its thumbnail is generated.
Future<Uint8List> renderMeshRgbaChunked(
  Mesh mesh,
  int width,
  int height, {
  int batchSize = 400,
  Future<void> Function()? pause,
}) async {
  final r = _MeshRender(mesh, width, height);
  final total = r.triangleCount;
  for (var start = 0; start < total; start += batchSize) {
    r.renderRange(start, math.min(start + batchSize, total));
    if (pause != null) await pause();
  }
  return r.px;
}

/// Rasterisation state for one render: the projection is set up once, then
/// triangles are drawn in one or more ranges so callers can interleave other
/// work (see [renderMeshRgbaChunked]).
class _MeshRender {
  _MeshRender(this.mesh, this.width, this.height)
      : px = Uint8List(width * height * 4),
        depth = Float32List(width * height) {
    depth.fillRange(0, depth.length, double.negativeInfinity);
    _setup();
  }

  final Mesh mesh;
  final int width;
  final int height;
  final Uint8List px;
  final Float32List depth;

  bool ready = false;
  late final Float32List sx, sy2, sz;
  double span = 1;
  int vertexCount = 0;

  int get triangleCount => mesh.indices.length ~/ 3;

  // Three-quarter view: yaw then pitch.
  static const double _yaw = -0.62, _pitch = 0.42;
  late final double _cy2 = math.cos(_yaw), _sy = math.sin(_yaw);
  late final double _cp = math.cos(_pitch), _sp = math.sin(_pitch);

  // Key light from upper-left-front, in view space.
  static const double _lx = -0.42, _ly = 0.62, _lz = 0.66;
  static final double _ll = math.sqrt(_lx * _lx + _ly * _ly + _lz * _lz);

  double _rx(double x, double y, double z) => x * _cy2 + z * _sy;
  double _rz(double x, double y, double z) => -x * _sy + z * _cy2;
  double _ry(double x, double y, double z) => y * _cp - _rz(x, y, z) * _sp;
  double _rd(double x, double y, double z) => y * _sp + _rz(x, y, z) * _cp;

  void _setup() {
    if (mesh.isEmpty) return;

    final b = meshBounds(mesh);
    final cx = (b[0] + b[3]) / 2, cy = (b[1] + b[4]) / 2, cz = (b[2] + b[5]) / 2;
    final span0 = math.max(b[3] - b[0], math.max(b[4] - b[1], b[5] - b[2]));
    if (span0 <= 0 || !span0.isFinite) return;
    span = span0;

    // Fit against the *projected* extents: a rotated cube is wider than its
    // axis-aligned span, so fitting on the raw span would clip the silhouette.
    final n = mesh.positions.length ~/ 3;
    vertexCount = n;
    final rxv = Float32List(n), ryv = Float32List(n), rzv = Float32List(n);
    var pMinX = double.infinity, pMaxX = double.negativeInfinity;
    var pMinY = double.infinity, pMaxY = double.negativeInfinity;
    for (var i = 0; i < n; i++) {
      final x = mesh.positions[i * 3] - cx;
      final y = mesh.positions[i * 3 + 1] - cy;
      final z = mesh.positions[i * 3 + 2] - cz;
      if (!x.isFinite || !y.isFinite || !z.isFinite) {
        rxv[i] = double.nan;
        continue;
      }
      final vx = _rx(x, y, z), vy = _ry(x, y, z), vz = _rd(x, y, z);
      rxv[i] = vx;
      ryv[i] = vy;
      rzv[i] = vz;
      if (vx < pMinX) pMinX = vx;
      if (vx > pMaxX) pMaxX = vx;
      if (vy < pMinY) pMinY = vy;
      if (vy > pMaxY) pMaxY = vy;
    }
    if (!pMinX.isFinite) return;
    final pw = math.max(pMaxX - pMinX, 1e-6);
    final ph = math.max(pMaxY - pMinY, 1e-6);
    final scale = math.min(width * 0.84 / pw, height * 0.84 / ph);
    final ox = width / 2 - (pMinX + pMaxX) / 2 * scale;
    final oy = height / 2 + (pMinY + pMaxY) / 2 * scale;

    sx = Float32List(n);
    sy2 = Float32List(n);
    sz = Float32List(n);
    for (var i = 0; i < n; i++) {
      if (rxv[i].isNaN) {
        sx[i] = double.nan;
        continue;
      }
      sx[i] = ox + rxv[i] * scale;
      sy2[i] = oy - ryv[i] * scale;
      sz[i] = rzv[i];
    }
    ready = true;
  }

  /// Draw triangles `[fromTri, toTri)` into [px]/[depth].
  void renderRange(int fromTri, int toTri) {
    if (!ready) return;
    final n = vertexCount;
    final positions = mesh.positions;
    final indices = mesh.indices;
    final end = math.min(toTri, triangleCount);

    for (var tri = fromTri; tri < end; tri++) {
      final t = tri * 3;
      final ia = indices[t], ib = indices[t + 1], ic = indices[t + 2];
      if (ia >= n || ib >= n || ic >= n) continue;
      final ax = sx[ia], ay = sy2[ia], bx = sx[ib], by = sy2[ib], cx2 = sx[ic], cy3 = sy2[ic];
      if (ax.isNaN || bx.isNaN || cx2.isNaN) continue;

      // View-space normal for shading.
      final ux = positions[ib * 3] - positions[ia * 3];
      final uy = positions[ib * 3 + 1] - positions[ia * 3 + 1];
      final uz = positions[ib * 3 + 2] - positions[ia * 3 + 2];
      final vx = positions[ic * 3] - positions[ia * 3];
      final vy = positions[ic * 3 + 1] - positions[ia * 3 + 1];
      final vz = positions[ic * 3 + 2] - positions[ia * 3 + 2];
      final nx0 = uy * vz - uz * vy;
      final ny0 = uz * vx - ux * vz;
      final nz0 = ux * vy - uy * vx;
      final nl = math.sqrt(nx0 * nx0 + ny0 * ny0 + nz0 * nz0);
      if (nl <= 0) continue;
      final nx = _rx(nx0, ny0, nz0) / nl;
      final ny = _ry(nx0, ny0, nz0) / nl;
      final nz = _rd(nx0, ny0, nz0) / nl;
      // Two-sided: thumbnails should not have holes where winding is inverted.
      var lambert = (nx * _lx + ny * _ly + nz * _lz) / _ll;
      if (lambert < 0) lambert = -lambert;
      final shade = 0.30 + 0.70 * lambert;

      final minX = math.max(0, math.min(ax, math.min(bx, cx2)).floor());
      final maxX = math.min(width - 1, math.max(ax, math.max(bx, cx2)).ceil());
      final minY = math.max(0, math.min(ay, math.min(by, cy3)).floor());
      final maxY = math.min(height - 1, math.max(ay, math.max(by, cy3)).ceil());
      if (minX > maxX || minY > maxY) continue;

      final area = (bx - ax) * (cy3 - ay) - (cx2 - ax) * (by - ay);
      if (area.abs() < 1e-9) continue;
      final inv = 1 / area;
      final za = sz[ia], zb = sz[ib], zc = sz[ic];

      for (var y = minY; y <= maxY; y++) {
        for (var x = minX; x <= maxX; x++) {
          final pxc = x + 0.5, pyc = y + 0.5;
          final w0 = ((bx - pxc) * (cy3 - pyc) - (cx2 - pxc) * (by - pyc)) * inv;
          if (w0 < 0) continue;
          final w1 = ((cx2 - pxc) * (ay - pyc) - (ax - pxc) * (cy3 - pyc)) * inv;
          if (w1 < 0) continue;
          final w2 = 1 - w0 - w1;
          if (w2 < 0) continue;
          final z = w0 * za + w1 * zb + w2 * zc;
          final di = y * width + x;
          if (z <= depth[di]) continue;
          depth[di] = z;
          // Cool neutral material; slight depth cue so far faces recede.
          final cue = 0.86 + 0.14 * ((z / span).clamp(-0.5, 0.5) + 0.5);
          final lum = (shade * cue).clamp(0.0, 1.0);
          final o = di * 4;
          px[o] = (168 + 74 * lum).round().clamp(0, 255);
          px[o + 1] = (178 + 68 * lum).round().clamp(0, 255);
          px[o + 2] = (196 + 56 * lum).round().clamp(0, 255);
          px[o + 3] = 255;
        }
      }
    }
  }
}

/// Fraction of non-transparent pixels — used to reject empty renders.
double meshCoverage(Uint8List rgba) {
  if (rgba.isEmpty) return 0;
  var solid = 0;
  for (var i = 3; i < rgba.length; i += 4) {
    if (rgba[i] > 8) solid++;
  }
  return solid / (rgba.length ~/ 4);
}