// MED-IARY CONTRACT
// 职责：Minimal mesh reader + software rasteriser used to give 3D files a real
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// Minimal mesh reader + software rasteriser used to give 3D files a real
/// thumbnail and a real preview. Pure Dart: no Flutter, no WebGL, so it is
/// unit-testable and works the same in every browser.
///
/// Supported: STL (binary and ASCII), OBJ (v/vt/f + `.mtl`), GLB (POSITION +
/// indices + 基色材质/贴图). 材质只取「文件自带的那一份」：基色、粗糙度、
/// 金属度、基色贴图；不做材质编辑、不做 PBR 环境光、不做动画。
///
/// 两档三角形上限：[kMaxTriangles] 给缩略图，[kMaxPreviewTriangles] 给预览
/// （ADR-0003：≤20 万，超出按步长抽稀）。缩略图档的既有输出必须保持逐字节
/// 不变——`tool/mesh_check.dart` 有断言。
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

/// Above this we decimate by striding; a thumbnail cannot show more detail
/// than this anyway, and decoding huge meshes would stall the UI.
const int kMaxTriangles = 24000;

/// 预览的三角形上限（ADR-0003）。超出按步长抽稀，不是拒绝打开。
const int kMaxPreviewTriangles = 200000;

/// 没有材质信息时的中性基色（STL、缺省材质）。
///
/// 不是纯白：纯白面在深色底上轮廓会糊成一片，也看不出法线朝向。这个是「一条
/// 常量可切换」的默认色，改它就换所有无材质网格的底色。
const double kNeutralBaseR = 0.72;
const double kNeutralBaseG = 0.74;
const double kNeutralBaseB = 0.79;

/// 一张解码后的贴图：RGBA8888，行主序。
class MeshTexture {
  const MeshTexture(this.width, this.height, this.rgba);
  final int width;
  final int height;
  final Uint8List rgba;
}

/// 文件自带的材质。`textureBytes` 是**未解码**的图片载荷（PNG/JPEG 原文），
/// 解码要 `dart:ui`，所以放在应用层做（见 `src/imps/mesh_texture.dart`），
/// 这里保持纯 Dart 可单测。
class MeshMaterial {
  MeshMaterial({
    this.r = kNeutralBaseR,
    this.g = kNeutralBaseG,
    this.b = kNeutralBaseB,
    this.metallic = 0.0,
    this.roughness = 0.55,
    this.textureBytes,
    this.textureRef,
    this.texture,
  });

  double r, g, b;
  double metallic;
  double roughness;

  /// 内嵌贴图（GLB 的 bufferView 原文）。
  Uint8List? textureBytes;

  /// 外部贴图文件名（`.mtl` 的 `map_Kd`），由应用层按同目录解析。
  String? textureRef;

  /// 解码结果，由应用层挂上；为空则只做纯色着色。
  MeshTexture? texture;
}

class Mesh {
  Mesh(
    this.positions,
    this.indices, {
    this.materials = const <MeshMaterial>[],
    this.triMaterial,
    this.uvs,
  });

  /// Flat xyz triples.
  final Float32List positions;

  /// Triangle vertex indices into [positions] (index = vertex, not component).
  final Uint32List indices;

  /// 文件自带的材质表；为空表示「没有材质信息」，走中性灰阶。
  final List<MeshMaterial> materials;

  /// 每个三角形一个材质下标（进 [materials]）。空表示整块用第一个材质。
  final Uint16List? triMaterial;

  /// 每个三角形 6 个浮点：`u0,v0,u1,v1,u2,v2`。只在有贴图时才保留，
  /// 否则为 null（省内存：20 万面会多出 4.8MB）。
  final Float32List? uvs;

  int get triangleCount => indices.length ~/ 3;
  bool get isEmpty => triangleCount == 0;
  bool get hasTexture => uvs != null &&
      materials.any((m) => m.texture != null || m.textureBytes != null);

  /// 包围盒缓存：拖动时每帧都要用，顶点数是三角形数的 3 倍，重算不划算。
  List<double>? _bounds;
  List<double> get bounds => _bounds ??= meshBounds(this);

  /// 每个三角形的物体空间单位法线（3 个浮点/面）。
  ///
  /// 拖动时每帧都要算光照：每帧重做「叉积 + 开方 + 归一」在 20 万面上是几十
  /// 毫秒级的固定开销，缓存一次之后每帧只剩旋转。退化面写 0，渲染时跳过。
  /// 代价是 3 × 4 字节/面（20 万面 = 2.4MB）。
  Float32List? _normals;
  Float32List get faceNormals => _normals ??= _computeNormals();

  Float32List _computeNormals() {
    final t = triangleCount;
    final out = Float32List(t * 3);
    final p = positions;
    final ix = indices;
    final vc = p.length ~/ 3;
    for (var i = 0; i < t; i++) {
      final ia = ix[i * 3], ib = ix[i * 3 + 1], ic = ix[i * 3 + 2];
      if (ia >= vc || ib >= vc || ic >= vc) continue;
      final a = ia * 3, b = ib * 3, c = ic * 3;
      final ux = p[b] - p[a], uy = p[b + 1] - p[a + 1], uz = p[b + 2] - p[a + 2];
      final vx = p[c] - p[a], vy = p[c + 1] - p[a + 1], vz = p[c + 2] - p[a + 2];
      final nx = uy * vz - uz * vy;
      final ny = uz * vx - ux * vz;
      final nz = ux * vy - uy * vx;
      final len = math.sqrt(nx * nx + ny * ny + nz * nz);
      if (len <= 0 || !len.isFinite) continue;
      out[i * 3] = nx / len;
      out[i * 3 + 1] = ny / len;
      out[i * 3 + 2] = nz / len;
    }
    return out;
  }
}

/// Read a mesh from bytes. Returns null when the format is unsupported or the
/// data is unusable — callers must then fall back, never fake a picture.
///
/// [maxTriangles] 是抽稀上限：缩略图传默认的 [kMaxTriangles]，预览传
/// [kMaxPreviewTriangles]。超出按等步长取三角形，形状分布不变、面数变稀。
///
/// [mtlText] 只对 OBJ 生效：`.mtl` 是外部文件，纯解析器读不到，由调用方按
/// 同目录取出原文传进来。缺省或不传就等于「没有材质」，不报错。
Mesh? readMesh(
  String ext,
  Uint8List bytes, {
  int maxTriangles = kMaxTriangles,
  String? mtlText,
}) {
  try {
    switch (ext.toLowerCase()) {
      case 'stl':
        return _readStl(bytes, maxTriangles);
      case 'obj':
        return _readObj(bytes, maxTriangles, mtlText);
      case 'glb':
        return _readGlb(bytes, maxTriangles);
      default:
        return null;
    }
  } catch (_) {
    return null;
  }
}

/* ---------------- STL ---------------- */

Mesh? _readStl(Uint8List b, int maxTriangles) {
  // Binary STL: 80-byte header, uint32 triangle count, then 50 bytes each.
  if (b.length >= 84) {
    final bd = ByteData.sublistView(b);
    final n = bd.getUint32(80, Endian.little);
    if (84 + n * 50 == b.length && n > 0) {
      final take = math.min(n, maxTriangles);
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
    if (count >= maxTriangles * 3) break;
  }
  // Keep whole triangles. `usable` counts vertices, and each vertex owns three
  // coordinates — truncating the coordinate list by the vertex count would
  // silently drop most of the mesh.
  final usable = (idx.length ~/ 3) * 3;
  if (usable < 3) return null;
  return Mesh(Float32List.fromList(verts.sublist(0, usable * 3)),
      Uint32List.fromList(idx.sublist(0, usable)));
}

/* ---------------- OBJ + MTL ---------------- */

Mesh? _readObj(Uint8List b, int maxTriangles, String? mtlText) {
  final text = utf8.decode(b, allowMalformed: true);
  final lib = _parseMtl(mtlText);
  final verts = <double>[];
  final idx = <int>[];
  final texcoords = <double>[]; // 每对 uv 两个数
  final uvs = <double>[]; // 每三角形 6 个数
  final triMat = <int>[];
  final materials = <MeshMaterial>[];
  final nameToIndex = <String, int>{};
  var current = -1;
  // 贴图坐标只在这块模型真带贴图时才存：没贴图的 OBJ 存了也是死重量。
  final wantsUv = lib.values.any((m) => m.textureRef != null);
  for (final raw in const LineSplitter().convert(text)) {
    final line = raw.trim();
    if (line.startsWith('v ')) {
      final p = line.split(RegExp(r'\s+'));
      if (p.length >= 4) {
        verts.add(double.parse(p[1]));
        verts.add(double.parse(p[2]));
        verts.add(double.parse(p[3]));
      }
    } else if (line.startsWith('vt ')) {
      final p = line.split(RegExp(r'\s+'));
      if (p.length >= 3) {
        texcoords
          ..add(double.parse(p[1]))
          ..add(double.parse(p[2]));
      }
    } else if (line.startsWith('usemtl ')) {
      final name = line.substring(7).trim();
      final known = nameToIndex[name];
      if (known != null) {
        current = known;
      } else {
        final src = lib[name];
        final mat = src == null
            ? MeshMaterial()
            : MeshMaterial(
                r: src.r,
                g: src.g,
                b: src.b,
                metallic: src.metallic,
                roughness: src.roughness,
                textureRef: src.textureRef,
              );
        current = materials.length;
        nameToIndex[name] = current;
        materials.add(mat);
      }
    } else if (line.startsWith('f ')) {
      final p = line.split(RegExp(r'\s+'));
      final corner = <int>[];
      final cornerUv = <int>[];
      for (var i = 1; i < p.length; i++) {
        final parts = p[i].split('/');
        final tok = parts.first;
        if (tok.isEmpty) continue;
        var vi = int.parse(tok);
        if (vi < 0) vi = (verts.length ~/ 3) + vi + 1; // relative index
        corner.add(vi - 1);
        var ti = 0;
        if (parts.length > 1 && parts[1].isNotEmpty) {
          ti = int.parse(parts[1]);
          if (ti < 0) ti = (texcoords.length ~/ 2) + ti + 1;
          ti -= 1;
        } else {
          ti = -1;
        }
        cornerUv.add(ti);
      }
      // Fan-triangulate polygons.
      for (var i = 1; i + 1 < corner.length; i++) {
        idx..add(corner[0])..add(corner[i])..add(corner[i + 1]);
        if (materials.isNotEmpty) triMat.add(current < 0 ? 0 : current);
        if (wantsUv) {
          for (var k = 0; k < 3; k++) {
            final ci = k == 0 ? 0 : (k == 1 ? i : i + 1);
            final ti = cornerUv.length > ci ? cornerUv[ci] : -1;
            final ok = ti >= 0 && ti * 2 + 1 < texcoords.length;
            uvs..add(ok ? texcoords[ti * 2] : 0)
              ..add(ok ? texcoords[ti * 2 + 1] : 0);
          }
        }
      }
      if (idx.length >= maxTriangles * 3) break;
    }
  }
  if (idx.isEmpty || verts.isEmpty) return null;
  final vc = verts.length ~/ 3;
  final clean = <int>[];
  final cleanMat = <int>[];
  final cleanUv = <double>[];
  for (var i = 0; i + 2 < idx.length; i += 3) {
    final a = idx[i], b2 = idx[i + 1], c = idx[i + 2];
    if (a >= 0 && b2 >= 0 && c >= 0 && a < vc && b2 < vc && c < vc) {
      clean..add(a)..add(b2)..add(c);
      if ((i ~/ 3) < triMat.length) cleanMat.add(triMat[i ~/ 3]);
      if ((i ~/ 3) * 6 + 6 <= uvs.length) {
        final o = (i ~/ 3) * 6;
        cleanUv.addAll(uvs.sublist(o, o + 6));
      }
    }
  }
  if (clean.isEmpty) return null;
  final textured = wantsUv && cleanUv.isNotEmpty;
  return Mesh(
    Float32List.fromList(verts),
    Uint32List.fromList(clean),
    materials: materials,
    triMaterial: cleanMat.isEmpty ? null : Uint16List.fromList(cleanMat),
    uvs: textured ? Float32List.fromList(cleanUv) : null,
  );
}

/// 解析 `.mtl`。只认四项：`Kd` 基色、`Ns` 高光指数（换成粗糙度）、`d`/`Tr`
/// 透明度（当前并入基色亮度，不做透明混合）、`map_Kd` 基色贴图。
///
/// 认不出的关键字一律跳过——MTL 的方言太多，报错等于把能看的模型拒之门外。
Map<String, MeshMaterial> _parseMtl(String? text) {
  final out = <String, MeshMaterial>{};
  if (text == null || text.isEmpty) return out;
  MeshMaterial? cur;
  for (final raw in const LineSplitter().convert(text)) {
    final line = raw.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    final sp = line.indexOf(RegExp(r'\s'));
    final key = (sp < 0 ? line : line.substring(0, sp)).toLowerCase();
    final rest = sp < 0 ? '' : line.substring(sp + 1).trim();
    switch (key) {
      case 'newmtl':
        cur = MeshMaterial();
        out[rest] = cur;
      case 'kd':
        if (cur == null) continue;
        final p = rest.split(RegExp(r'\s+'));
        if (p.length >= 3) {
          cur.r = _clamp01(double.tryParse(p[0]) ?? cur.r);
          cur.g = _clamp01(double.tryParse(p[1]) ?? cur.g);
          cur.b = _clamp01(double.tryParse(p[2]) ?? cur.b);
        }
      case 'ns':
        if (cur == null) continue;
        // Ns 是 Phong 指数 0–1000；粗糙度取它的反相平方根，clamp 到 [0.05,1]。
        final ns = double.tryParse(rest);
        if (ns != null && ns > 0) {
          cur.roughness = (1 - math.sqrt(math.min(ns, 1000) / 1000)).clamp(0.05, 1.0);
        }
      case 'map_kd':
        if (cur == null) continue;
        // 选项（-o/-s/-bm 等）带参数，取最后一个不是选项的片段当文件名。
        final parts = rest.split(RegExp(r'\s+'));
        for (var i = parts.length - 1; i >= 0; i--) {
          final t = parts[i];
          if (t.isEmpty || t.startsWith('-')) continue;
          cur.textureRef = t.replaceAll('\\', '/');
          break;
        }
      default:
        break;
    }
  }
  return out;
}

double _clamp01(double v) => v.isFinite ? v.clamp(0.0, 1.0) : 0.0;

/* ---------------- GLB ---------------- */

Mesh? _readGlb(Uint8List b, int maxTriangles) {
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

  /// 贴图坐标：只认 float VEC2。量化过的（ubyte/ushort 归一）走「没贴图」，
  /// 不猜、也不报错。
  List<double>? readVec2(int? accessorIndex) {
    if (accessorIndex == null ||
        accessorIndex < 0 ||
        accessorIndex >= accessors.length) {
      return null;
    }
    final a = accessors[accessorIndex] as Map<String, dynamic>;
    if (a['type'] != 'VEC2') return null;
    if ((a['componentType'] as num?)?.toInt() != 5126) return null;
    final count = (a['count'] as num).toInt();
    final bvIndex = (a['bufferView'] as num?)?.toInt();
    if (bvIndex == null || bvIndex >= views.length) return null;
    final bv = views[bvIndex] as Map<String, dynamic>;
    final base = ((bv['byteOffset'] as num?)?.toInt() ?? 0) +
        ((a['byteOffset'] as num?)?.toInt() ?? 0);
    final stride = (bv['byteStride'] as num?)?.toInt() ?? 8;
    final out = <double>[];
    for (var i = 0; i < count; i++) {
      final o = base + i * stride;
      if (o + 8 > binBytes.length) break;
      out..add(binData.getFloat32(o, Endian.little))
        ..add(binData.getFloat32(o + 4, Endian.little));
    }
    return out;
  }

  List<int>? readIndices(int accessorIndex) {    if (accessorIndex < 0 || accessorIndex >= accessors.length) return null;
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
  final uvs = <double>[];
  final triMat = <int>[];
  final materials = _glbMaterials(json, views, binBytes);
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
      final matIndex = (prim['material'] as num?)?.toInt() ?? 0;
      final wantsUv = materials.isNotEmpty &&
          matIndex >= 0 &&
          matIndex < materials.length &&
          materials[matIndex].textureBytes != null;
      final primUv = wantsUv
          ? readVec2(((prim['attributes'] as Map?)?['TEXCOORD_0'] as num?)?.toInt())
          : null;
      final iAcc = (prim['indices'] as num?)?.toInt();
      final ii = iAcc == null ? null : readIndices(iAcc);
      final triCount = ii != null
          ? ii.length ~/ 3
          : (pos.length ~/ 3) ~/ 3;
      for (var t = 0; t < triCount; t++) {
        final a = ii != null ? ii[t * 3] : t * 3;
        final b2 = ii != null ? ii[t * 3 + 1] : t * 3 + 1;
        final c = ii != null ? ii[t * 3 + 2] : t * 3 + 2;
        idx..add(baseVertex + a)..add(baseVertex + b2)..add(baseVertex + c);
        if (materials.isNotEmpty) {
          triMat.add(matIndex < materials.length ? matIndex : 0);
        }
        if (primUv != null) {
          for (final vi in [a, b2, c]) {
            final o = vi * 2;
            uvs..add(o + 1 < primUv.length ? primUv[o] : 0)
              ..add(o + 1 < primUv.length ? primUv[o + 1] : 0);
          }
        } else if (wantsUv) {
          uvs.addAll(const [0.0, 0.0, 0.0, 0.0, 0.0, 0.0]);
        }
      }
      if (idx.length >= maxTriangles * 3) break;
    }
    if (idx.length >= maxTriangles * 3) break;
  }
  if (idx.isEmpty || verts.isEmpty) return null;
  final textured = uvs.isNotEmpty && uvs.length ~/ 6 == idx.length ~/ 3;
  return Mesh(
    Float32List.fromList(verts),
    Uint32List.fromList(idx),
    materials: materials,
    triMaterial: triMat.isEmpty ? null : Uint16List.fromList(triMat),
    uvs: textured ? Float32List.fromList(uvs) : null,
  );
}

/// 从 glTF 的 `materials` / `textures` / `images` 里取基色那一档。
///
/// 只做「文件自带材质的最近一档」：基色因子、基色贴图、metal/rough 系数。
/// KHR 的扩展材质、法线贴图、AO、自发光全部忽略——它们要么需要切线空间，
/// 要么需要 PBR 环境光，软件光栅里做不了，假装做了反而更难看。
List<MeshMaterial> _glbMaterials(
  Map<String, dynamic> json,
  List views,
  Uint8List bin,
) {
  final mats = (json['materials'] as List?) ?? const [];
  final textures = (json['textures'] as List?) ?? const [];
  final images = (json['images'] as List?) ?? const [];
  final out = <MeshMaterial>[];
  double num0(dynamic v, double dflt) => v is num ? v.toDouble() : dflt;
  for (final raw in mats) {
    if (out.length >= 32) break; // 材质表上限：再多也只是没贴图的一块块面
    final map = raw as Map<String, dynamic>;
    final pbr = (map['pbrMetallicRoughness'] as Map?) ?? const {};
    final bc = (pbr['baseColorFactor'] as List?) ?? const [];
    Uint8List? texBytes;
    final texIndex =
        ((pbr['baseColorTexture'] as Map?)?['index'] as num?)?.toInt();
    if (texIndex != null && texIndex >= 0 && texIndex < textures.length) {
      final src = ((textures[texIndex] as Map)['source'] as num?)?.toInt();
      if (src != null && src >= 0 && src < images.length) {
        final bvIndex = ((images[src] as Map)['bufferView'] as num?)?.toInt();
        if (bvIndex != null && bvIndex >= 0 && bvIndex < views.length) {
          final bv = views[bvIndex] as Map;
          final base = (bv['byteOffset'] as num?)?.toInt() ?? 0;
          final len = (bv['byteLength'] as num?)?.toInt() ?? 0;
          if (base >= 0 && len > 0 && base + len <= bin.length) {
            // 复制一份：sublistView 会把整份 GLB 字节（最多 64MB）一起留住。
            texBytes = Uint8List.fromList(
              Uint8List.sublistView(bin, base, base + len),
            );
          }
        }
      }
    }
    out.add(MeshMaterial(
      r: bc.isNotEmpty ? _clamp01(num0(bc[0], 1)) : kNeutralBaseR,
      g: bc.length > 1 ? _clamp01(num0(bc[1], 1)) : kNeutralBaseG,
      b: bc.length > 2 ? _clamp01(num0(bc[2], 1)) : kNeutralBaseB,
      metallic: num0(pbr['metallicFactor'], 0.0).clamp(0.0, 1.0),
      roughness: num0(pbr['roughnessFactor'], 0.55).clamp(0.05, 1.0),
      textureBytes: texBytes,
    ));
  }
  return out;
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

/// 正交相机：[yaw]、[pitch] 是朝向（弧度），[zoom] 是缩放倍数，
/// [panX]/[panY] 是屏幕像素平移。默认值就是缩略图一直用的四分之三视角，
/// 所以不传相机时出图与旧版一致。
class MeshCamera {
  const MeshCamera({
    this.yaw = -0.62,
    this.pitch = 0.42,
    this.zoom = 1.0,
    this.panX = 0.0,
    this.panY = 0.0,
  });

  final double yaw;
  final double pitch;
  final double zoom;
  final double panX;
  final double panY;

  MeshCamera copyWith({
    double? yaw,
    double? pitch,
    double? zoom,
    double? panX,
    double? panY,
  }) =>
      MeshCamera(
        yaw: yaw ?? this.yaw,
        pitch: pitch ?? this.pitch,
        zoom: zoom ?? this.zoom,
        panX: panX ?? this.panX,
        panY: panY ?? this.panY,
      );
}

/// Render a three-quarter view of [mesh] into RGBA pixels.
///
/// Orthographic projection with a z-buffer, per-triangle flat shading and
/// optional base-colour texture sampling. Background stays transparent so the
/// card's own backdrop shows through.
Uint8List renderMeshRgba(
  Mesh mesh,
  int width,
  int height, {
  MeshCamera camera = const MeshCamera(),
}) {
  final r = _MeshRender(mesh, width, height, camera);
  r.renderRange(0, r.triangleCount);
  return r.px;
}

/// Same picture as [renderMeshRgba], rasterised in batches of [batchSize]
/// triangles with [pause] awaited between batches. On Flutter Web there is no
/// worker isolate, so chunking is what keeps a mesh from freezing interaction.
Future<Uint8List> renderMeshRgbaChunked(
  Mesh mesh,
  int width,
  int height, {
  int batchSize = 400,
  Future<void> Function()? pause,
  MeshCamera camera = const MeshCamera(),
}) async {
  final r = _MeshRender(mesh, width, height, camera);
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
  _MeshRender(this.mesh, this.width, this.height, this.camera)
      : px = Uint8List(width * height * 4),
        depth = Float32List(width * height) {
    depth.fillRange(0, depth.length, double.negativeInfinity);
    _setup();
  }

  final Mesh mesh;
  final int width;
  final int height;
  final MeshCamera camera;
  final Uint8List px;
  final Float32List depth;

  bool ready = false;
  late final Float32List sx, sy2, sz;
  double span = 1;
  int vertexCount = 0;

  int get triangleCount => mesh.indices.length ~/ 3;

  late final double _cy2 = math.cos(camera.yaw), _sy = math.sin(camera.yaw);
  late final double _cp = math.cos(camera.pitch), _sp = math.sin(camera.pitch);

  // Key light from upper-left-front, in view space.
  static const double _lx = -0.42, _ly = 0.62, _lz = 0.66;
  static final double _ll = math.sqrt(_lx * _lx + _ly * _ly + _lz * _lz);

  // 半程向量 H = normalize(L + V)，V 是「指向观察者」的 (0,0,1)。
  static final double _hlen = math.sqrt(
    (_lx / _ll) * (_lx / _ll) +
        (_ly / _ll) * (_ly / _ll) +
        (_lz / _ll + 1) * (_lz / _ll + 1),
  );
  static final double _hx = (_lx / _ll) / _hlen;
  static final double _hy = (_ly / _ll) / _hlen;
  static final double _hz = (_lz / _ll + 1) / _hlen;

  /// 没有材质信息时的默认材质（STL）。单独一份，避免每个三角形 new。
  static final MeshMaterial _plain = MeshMaterial();

  double _rx(double x, double y, double z) => x * _cy2 + z * _sy;
  double _rz(double x, double y, double z) => -x * _sy + z * _cy2;
  double _ry(double x, double y, double z) => y * _cp - _rz(x, y, z) * _sp;
  double _rd(double x, double y, double z) => y * _sp + _rz(x, y, z) * _cp;

  void _setup() {
    if (mesh.isEmpty) return;

    final b = mesh.bounds;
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
    final zoom = camera.zoom.isFinite && camera.zoom > 0 ? camera.zoom : 1.0;
    final scale = math.min(width * 0.84 / pw, height * 0.84 / ph) * zoom;
    final ox = width / 2 - (pMinX + pMaxX) / 2 * scale + camera.panX;
    final oy = height / 2 + (pMinY + pMaxY) / 2 * scale + camera.panY;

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
    final indices = mesh.indices;
    final normals = mesh.faceNormals;
    final mats = mesh.materials;
    final triMat = mesh.triMaterial;
    final uvs = mesh.uvs;
    final end = math.min(toTri, triangleCount);

    for (var tri = fromTri; tri < end; tri++) {
      final t = tri * 3;
      final ia = indices[t], ib = indices[t + 1], ic = indices[t + 2];
      if (ia >= n || ib >= n || ic >= n) continue;
      final ax = sx[ia], ay = sy2[ia], bx = sx[ib], by = sy2[ib], cx2 = sx[ic], cy3 = sy2[ic];
      if (ax.isNaN || bx.isNaN || cx2.isNaN) continue;

      // 物体空间法线是预计算的（单位向量）；旋转不改变长度，不用再归一。
      final nx0 = normals[t], ny0 = normals[t + 1], nz0 = normals[t + 2];
      if (nx0 == 0 && ny0 == 0 && nz0 == 0) continue;
      final nx = _rx(nx0, ny0, nz0);
      final ny = _ry(nx0, ny0, nz0);
      final nz = _rd(nx0, ny0, nz0);
      // Two-sided: thumbnails should not have holes where winding is inverted.
      var lambert = (nx * _lx + ny * _ly + nz * _lz) / _ll;
      if (lambert < 0) lambert = -lambert;

      final minX = math.max(0, math.min(ax, math.min(bx, cx2)).floor());
      final maxX = math.min(width - 1, math.max(ax, math.max(bx, cx2)).ceil());
      final minY = math.max(0, math.min(ay, math.min(by, cy3)).floor());
      final maxY = math.min(height - 1, math.max(ay, math.max(by, cy3)).ceil());
      if (minX > maxX || minY > maxY) continue;

      final area = (bx - ax) * (cy3 - ay) - (cx2 - ax) * (by - ay);
      if (area.abs() < 1e-9) continue;
      final inv = 1 / area;
      final za = sz[ia], zb = sz[ib], zc = sz[ic];

      // ---- 材质：文件自带的那一份，缺省是中性灰 ----
      final mi = triMat != null && tri < triMat.length ? triMat[tri] : 0;
      final mat = mats.isEmpty
          ? _plain
          : (mi < mats.length ? mats[mi] : mats[0]);
      final tex = mat.texture;
      // 漫反射：环境 0.26 + 直射 0.74。金属多的面漫反射压暗，靠高光提亮。
      final diff = 0.26 + 0.74 * lambert;
      final metal = mat.metallic.clamp(0.0, 1.0);
      final diffuseK = diff * (1 - 0.55 * metal);
      // 高光：Blinn-Phong，指数由粗糙度反推（粗糙 → 大而弱）。
      final rough = mat.roughness.clamp(0.05, 1.0);
      var ndoth = nx * _hx + ny * _hy + nz * _hz;
      if (ndoth < 0) ndoth = 0;
      final shininess = (2 + 200 * (1 - rough) * (1 - rough)).round();
      final spec = _fastPow(ndoth, shininess) * (0.35 + 0.65 * metal);
      final f0r = 0.04 + (mat.r - 0.04) * metal;
      final f0g = 0.04 + (mat.g - 0.04) * metal;
      final f0b = 0.04 + (mat.b - 0.04) * metal;
      final br = mat.r * diffuseK + f0r * spec;
      final bg = mat.g * diffuseK + f0g * spec;
      final bb = mat.b * diffuseK + f0b * spec;

      // 每个三角形只算一次 uv，像素里按重心插值。
      final uo = tri * 6;
      final hasUv = tex != null && uvs != null && uo + 5 < uvs.length;
      final u0 = hasUv ? uvs[uo] : 0.0, v0 = hasUv ? uvs[uo + 1] : 0.0;
      final u1 = hasUv ? uvs[uo + 2] : 0.0, v1 = hasUv ? uvs[uo + 3] : 0.0;
      final u2 = hasUv ? uvs[uo + 4] : 0.0, v2 = hasUv ? uvs[uo + 5] : 0.0;
      final tw = tex?.width ?? 0, th = tex?.height ?? 0;
      final trgba = hasUv ? tex.rgba : null;

      // 边函数按行增量推进：每个像素只剩一次加法和三次比较，
      // 比每像素重算五个乘法的重心坐标快一倍以上（20 万面时这是主要成本）。
      final dw0dx = (by - cy3) * inv;
      final dw1dx = (cy3 - ay) * inv;
      final dzdx = dw0dx * (za - zc) + dw1dx * (zb - zc);
      final dudx = dw0dx * (u0 - u2) + dw1dx * (u1 - u2);
      final dvdx = dw0dx * (v0 - v2) + dw1dx * (v1 - v2);
      final cueK = 0.10 / span;

      for (var y = minY; y <= maxY; y++) {
        final pyc = y + 0.5;
        // 行首：x = minX 处的重心坐标（与逐像素公式等价）。
        final pxc0 = minX + 0.5;
        var w0 = ((bx - pxc0) * (cy3 - pyc) - (cx2 - pxc0) * (by - pyc)) * inv;
        var w1 = ((cx2 - pxc0) * (ay - pyc) - (ax - pxc0) * (cy3 - pyc)) * inv;
        var z = zc + w0 * (za - zc) + w1 * (zb - zc);
        var tu = u2 + w0 * (u0 - u2) + w1 * (u1 - u2);
        var tv = v2 + w0 * (v0 - v2) + w1 * (v1 - v2);
        var di = y * width + minX;
        for (var x = minX; x <= maxX; x++) {
          final w2 = 1 - w0 - w1;
          final inside = w0 >= 0 && w1 >= 0 && w2 >= 0;
          if (inside) {
            if (z > depth[di]) {
              depth[di] = z;
              // 轻微深度线索：远处的面暗一档，否则贴图会把立体感抹平。
              final cue = 0.90 + (z / span + 0.5) * cueK;
              final o = di * 4;
              if (trgba != null) {
                var su = tu - tu.floor();
                var sv = tv - tv.floor();
                var tx = (su * tw).toInt();
                var ty = (sv * th).toInt();
                if (tx >= tw) tx = tw - 1;
                if (ty >= th) ty = th - 1;
                final to = (ty * tw + tx) * 4;
                px[o] = (trgba[to] * br * cue).clamp(0.0, 255.0).round();
                px[o + 1] = (trgba[to + 1] * bg * cue).clamp(0.0, 255.0).round();
                px[o + 2] = (trgba[to + 2] * bb * cue).clamp(0.0, 255.0).round();
              } else {
                px[o] = (255 * br * cue).clamp(0.0, 255.0).round();
                px[o + 1] = (255 * bg * cue).clamp(0.0, 255.0).round();
                px[o + 2] = (255 * bb * cue).clamp(0.0, 255.0).round();
              }
              px[o + 3] = 255;
            }
          }
          w0 += dw0dx;
          w1 += dw1dx;
          z += dzdx;
          tu += dudx;
          tv += dvdx;
          di++;
        }
      }
    }
  }
}

/// 整数指数的快速幂：每个三角形一次，`math.pow` 的通用路径太贵。
double _fastPow(double x, int e) {
  if (x <= 0) return 0;
  if (e <= 0) return 1;
  var result = 1.0;
  var base = x;
  var exp = e;
  while (exp > 0) {
    if ((exp & 1) == 1) result *= base;
    base *= base;
    exp >>= 1;
  }
  return result;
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