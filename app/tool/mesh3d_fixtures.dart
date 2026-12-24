// 生成 3D 预览的样例与压测样本（一次性工具，产物落在 test-assets/models）。
//
//   dart run tool/mesh3d_fixtures.dart
//
// 产物：
//   sphere-textured.glb   球 + 内嵌 PNG 基色贴图（glb / 材质 / 贴图路线）
//   sphere-textured.obj  同一个球 + sphere-textured.mtl + sphere-textured.png
//   torus-plain.stl      环面（无材质 → 中性灰阶）
//   big-100k.stl         10 万面球（帧时间与内存量级）
//   big-200k.stl         20 万面球（ADR-0003 的压测上限）
//   big-200k-textured.glb 20 万面 + 贴图（最坏情况：面数与贴图叠加）
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

void main() {
  final dir = Directory('${Directory.current.path}${Platform.pathSeparator}'
      '..${Platform.pathSeparator}test-assets${Platform.pathSeparator}models');
  dir.createSync(recursive: true);
  final base = dir.path;

  final png = checkerPng(64);
  final sphere = _sphere(48, 24);

  File('$base${_s}sphere-textured.png').writeAsBytesSync(png);
  File('$base${_s}sphere-textured.obj').writeAsStringSync(_obj(sphere));
  File('$base${_s}sphere-textured.mtl').writeAsStringSync(_mtl());
  File('$base${_s}sphere-textured.glb')
      .writeAsBytesSync(_glb(sphere, png, 'sphere-textured.png'));

  final torus = _torus(64, 24);
  File('$base${_s}torus-plain.stl').writeAsBytesSync(_stl(torus));

  final big100 = _sphere(224, 224); // 2 * 224 * 224 = 100,352 面
  File('$base${_s}big-100k.stl').writeAsBytesSync(_stl(big100));

  final big200 = _sphere(316, 316); // 2 * 316 * 316 = 199,712 面
  File('$base${_s}big-200k.stl').writeAsBytesSync(_stl(big200));
  File('$base${_s}big-200k-textured.glb')
      .writeAsBytesSync(_glb(big200, png, 'sphere-textured.png'));

  for (final f in dir.listSync().whereType<File>()) {
    final kb = (f.lengthSync() / 1024).toStringAsFixed(0);
    stdout.writeln('${f.path.split(_s).last}  ${kb}KB');
  }
}

const _s = r'\';

class _Grid {
  _Grid(this.positions, this.uvs, this.indices);
  final List<double> positions;
  final List<double> uvs; // 每个顶点一对
  final List<int> indices;
  int get triangles => indices.length ~/ 3;
}

/// 经度 [seg] × 纬度 [ring] 的 UV 球。
_Grid _sphere(int seg, int ring) {
  final pos = <double>[];
  final uv = <double>[];
  for (var y = 0; y <= ring; y++) {
    final v = y / ring;
    final phi = v * math.pi;
    for (var x = 0; x <= seg; x++) {
      final u = x / seg;
      final theta = u * math.pi * 2;
      pos.addAll([
        math.sin(phi) * math.cos(theta),
        math.cos(phi),
        math.sin(phi) * math.sin(theta),
      ]);
      uv.addAll([u, v]);
    }
  }
  final idx = <int>[];
  for (var y = 0; y < ring; y++) {
    for (var x = 0; x < seg; x++) {
      final a = y * (seg + 1) + x;
      final b = a + seg + 1;
      idx.addAll([a, b, a + 1, b, b + 1, a + 1]);
    }
  }
  return _Grid(pos, uv, idx);
}

/// 环面：只做几何，用来验证「没有材质信息 → 中性灰阶」这一档。
_Grid _torus(int seg, int ring) {
  const r1 = 1.0, r2 = 0.38;
  final pos = <double>[];
  final uv = <double>[];
  for (var i = 0; i <= ring; i++) {
    final v = i / ring * math.pi * 2;
    for (var j = 0; j <= seg; j++) {
      final u = j / seg * math.pi * 2;
      pos.addAll([
        (r1 + r2 * math.cos(v)) * math.cos(u),
        r2 * math.sin(v),
        (r1 + r2 * math.cos(v)) * math.sin(u),
      ]);
      uv.addAll([j / seg, i / ring]);
    }
  }
  final idx = <int>[];
  for (var i = 0; i < ring; i++) {
    for (var j = 0; j < seg; j++) {
      final a = i * (seg + 1) + j;
      final b = a + seg + 1;
      idx.addAll([a, b, a + 1, b, b + 1, a + 1]);
    }
  }
  return _Grid(pos, uv, idx);
}

String _obj(_Grid g) {
  final sb = StringBuffer('mtllib sphere-textured.mtl\n');
  for (var i = 0; i < g.positions.length; i += 3) {
    sb.writeln('v ${_f(g.positions[i])} ${_f(g.positions[i + 1])} '
        '${_f(g.positions[i + 2])}');
  }
  for (var i = 0; i < g.uvs.length; i += 2) {
    sb.writeln('vt ${_f(g.uvs[i])} ${_f(g.uvs[i + 1])}');
  }
  sb.writeln('usemtl textured');
  for (var i = 0; i < g.indices.length; i += 3) {
    sb.writeln('f ${g.indices[i] + 1}/${g.indices[i] + 1} '
        '${g.indices[i + 1] + 1}/${g.indices[i + 1] + 1} '
        '${g.indices[i + 2] + 1}/${g.indices[i + 2] + 1}');
  }
  return sb.toString();
}

String _mtl() => '''
newmtl textured
Kd 0.95 0.86 0.74
Ks 0.10 0.10 0.10
Ns 24
d 1.0
map_Kd sphere-textured.png
''';

String _f(double v) => v.toStringAsFixed(6);

/// 二进制 STL（法线写 0，解析器本来就不读）。
Uint8List _stl(_Grid g) {
  final tris = g.indices.length ~/ 3;
  final out = Uint8List(84 + tris * 50);
  final bd = ByteData.sublistView(out);
  bd.setUint32(80, tris, Endian.little);
  for (var t = 0; t < tris; t++) {
    var o = 84 + t * 50 + 12;
    for (var k = 0; k < 3; k++) {
      final vi = g.indices[t * 3 + k] * 3;
      bd.setFloat32(o, g.positions[vi], Endian.little);
      bd.setFloat32(o + 4, g.positions[vi + 1], Endian.little);
      bd.setFloat32(o + 8, g.positions[vi + 2], Endian.little);
      o += 12;
    }
  }
  return out;
}

/// 最小 GLB：一个 mesh / 一个 primitive / 一个材质 + 内嵌 PNG 贴图。
Uint8List _glb(_Grid g, Uint8List png, String imageName) {
  final bin = BytesBuilder();
  final posBytes = Float32List.fromList(g.positions).buffer.asUint8List();
  final uvBytes = Float32List.fromList(g.uvs).buffer.asUint8List();
  final idx = g.indices;
  final useU32 = g.positions.length ~/ 3 > 65535;
  final idxBytes = useU32
      ? Uint32List.fromList(idx).buffer.asUint8List()
      : Uint16List.fromList(idx).buffer.asUint8List();

  final offsets = <int>[];
  final lengths = <int>[];
  void addBlock(Uint8List bytes) {
    final pad = (4 - bin.length % 4) % 4;
    if (pad > 0) bin.add(Uint8List(pad));
    offsets.add(bin.length);
    lengths.add(bytes.length);
    bin.add(bytes);
  }

  addBlock(posBytes);
  addBlock(uvBytes);
  addBlock(idxBytes);
  addBlock(png);

  final targets = [34962, 34962, 34963, null];
  final bvList = <Map<String, Object?>>[
    for (var i = 0; i < offsets.length; i++)
      {
        'buffer': 0,
        'byteOffset': offsets[i],
        'byteLength': lengths[i],
        if (targets[i] != null) 'target': targets[i],
      },
  ];
  final binBytes = bin.takeBytes();

  final vcount = g.positions.length ~/ 3;
  final minV = List<double>.filled(3, double.infinity);
  final maxV = List<double>.filled(3, -double.infinity);
  for (var i = 0; i < g.positions.length; i += 3) {
    for (var k = 0; k < 3; k++) {
      final v = g.positions[i + k];
      if (v < minV[k]) minV[k] = v;
      if (v > maxV[k]) maxV[k] = v;
    }
  }

  final json = {
    'asset': {'version': '2.0', 'generator': 'mediary fixtures'},
    'scene': 0,
    'scenes': [
      {
        'nodes': [0],
      },
    ],
    'nodes': [
      {'mesh': 0},
    ],
    'meshes': [
      {
        'primitives': [
          {
            'attributes': {'POSITION': 0, 'TEXCOORD_0': 1},
            'indices': 2,
            'material': 0,
          },
        ],
      },
    ],
    'materials': [
      {
        'name': 'textured',
        'pbrMetallicRoughness': {
          'baseColorFactor': [1.0, 1.0, 1.0, 1.0],
          'baseColorTexture': {'index': 0},
          'metallicFactor': 0.10,
          'roughnessFactor': 0.45,
        },
      },
    ],
    'textures': [
      {
        'sampler': 0,
        'source': 0,
      },
    ],
    'samplers': [
      {'magFilter': 9729, 'minFilter': 9987, 'wrapS': 10497, 'wrapT': 10497},
    ],
    'images': [
      {'bufferView': 3, 'mimeType': 'image/png', 'name': imageName},
    ],
    'accessors': [
      {
        'bufferView': 0,
        'componentType': 5126,
        'count': vcount,
        'type': 'VEC3',
        'min': minV,
        'max': maxV,
      },
      {
        'bufferView': 1,
        'componentType': 5126,
        'count': vcount,
        'type': 'VEC2',
      },
      {
        'bufferView': 2,
        'componentType': useU32 ? 5125 : 5123,
        'count': idx.length,
        'type': 'SCALAR',
      },
    ],
    'bufferViews': bvList,
    'buffers': [
      {'byteLength': binBytes.length},
    ],
  };

  final jsonBytes = utf8.encode(jsonEncode(json));
  final jsonPad = (4 - jsonBytes.length % 4) % 4;
  final binPad = (4 - binBytes.length % 4) % 4;
  final jsonChunk = <int>[...jsonBytes, ...List.filled(jsonPad, 0x20)];
  final binChunk = <int>[...binBytes, ...List.filled(binPad, 0)];

  final total = 12 + 8 + jsonChunk.length + 8 + binChunk.length;
  final out = Uint8List(total);
  final bd = ByteData.sublistView(out);
  bd.setUint32(0, 0x46546C67, Endian.little); // 'glTF'
  bd.setUint32(4, 2, Endian.little);
  bd.setUint32(8, total, Endian.little);
  var o = 12;
  bd.setUint32(o, jsonChunk.length, Endian.little);
  bd.setUint32(o + 4, 0x4E4F534A, Endian.little);
  out.setRange(o + 8, o + 8 + jsonChunk.length, jsonChunk);
  o += 8 + jsonChunk.length;
  bd.setUint32(o, binChunk.length, Endian.little);
  bd.setUint32(o + 4, 0x004E4942, Endian.little);
  out.setRange(o + 8, o + 8 + binChunk.length, binChunk);
  return out;
}

/* ---------------- 最小 PNG 编码器（RGBA，filter 0） ---------------- */

Uint8List checkerPng(int side) {
  final rgba = Uint8List(side * side * 4);
  const cell = 8;
  const a = [0xD9, 0x8C, 0x4A]; // 暖橙
  const b = [0xE8, 0xE6, 0xE1]; // 米白
  for (var y = 0; y < side; y++) {
    for (var x = 0; x < side; x++) {
      final dark = ((x ~/ cell) + (y ~/ cell)) % 2 == 0;
      final c = dark ? a : b;
      final o = (y * side + x) * 4;
      rgba[o] = c[0];
      rgba[o + 1] = c[1];
      rgba[o + 2] = c[2];
      rgba[o + 3] = 255;
    }
  }
  final raw = BytesBuilder();
  for (var y = 0; y < side; y++) {
    raw.addByte(0); // filter type 0
    raw.add(Uint8List.sublistView(rgba, y * side * 4, (y + 1) * side * 4));
  }
  final idat = ZLibCodec(level: 6).encode(raw.takeBytes());

  final ihdr = ByteData(13)
    ..setUint32(0, side)
    ..setUint32(4, side)
    ..setUint8(8, 8) // bit depth
    ..setUint8(9, 6) // RGBA
    ..setUint8(10, 0)
    ..setUint8(11, 0)
    ..setUint8(12, 0);

  final png = BytesBuilder()
    ..add(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  _chunk(png, 'IHDR', ihdr.buffer.asUint8List());
  _chunk(png, 'IDAT', Uint8List.fromList(idat));
  _chunk(png, 'IEND', Uint8List(0));
  return png.takeBytes();
}

void _chunk(BytesBuilder out, String type, Uint8List data) {
  final len = ByteData(4)..setUint32(0, data.length);
  out.add(len.buffer.asUint8List());
  final body = <int>[...ascii.encode(type), ...data];
  out.add(body);
  final crc = ByteData(4)..setUint32(0, _crc32(body) & 0xFFFFFFFF);
  out.add(crc.buffer.asUint8List());
}

int _crc32(List<int> data) {
  var crc = 0xFFFFFFFF;
  for (final b in data) {
    crc ^= b;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 1) == 1 ? (crc >> 1) ^ 0xEDB88320 : crc >> 1;
    }
  }
  return crc ^ 0xFFFFFFFF;
}
