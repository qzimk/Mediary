// MED-IARY CONTRACT
// 职责：3D 贴图解码：把材质里那一段**未解码**的图片载荷（PNG/JPEG 原文）解成
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 3D 贴图解码：把材质里那一段**未解码**的图片载荷（PNG/JPEG 原文）解成
/// RGBA 交给软件光栅。
///
/// 为什么不放在 `mesh.dart`：那边要求纯 Dart（`dart run tool/mesh_check.dart`
/// 能跑、Web 也能跑），而解码必须走 `dart:ui`。所以「解析」和「解码」分成两层：
/// 解析认得出贴图存在（哪怕解不出来也能用基色渲），解码失败只是退回纯色。
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'mesh.dart';

/// 单张贴图的解码边长上限。
///
/// 软件光栅用的是近邻采样，图上细节超过 256 边在屏幕上已经看不出来；但每张
/// 256 见方就是 256KB，20 万面的模型最多挂 4 张（见 [attachMeshTextures]），
/// 合计约 1MB——相对 420MB 的 RSS 门禁可以忽略。
const int kMeshTextureSide = 256;

/// 一次最多解码几张：材质表可能很长，贴图张数必须封顶。
const int kMeshTextureMaxCount = 4;

/// 把 [bytes] 解成 256×256 的 RGBA 贴图（长宽都取上限，均匀缩放）。
///
/// 采样只认归一化 uv，所以不保留原始长宽比也不会让图案错位。
Future<MeshTexture?> decodeMeshTexture(
  Uint8List bytes, {
  int side = kMeshTextureSide,
}) async {
  if (bytes.isEmpty) return null;
  ui.Codec? codec;
  ui.Image? image;
  try {
    codec = await ui.instantiateImageCodec(
      bytes,
      targetWidth: side,
      targetHeight: side,
    );
    final frame = await codec.getNextFrame();
    image = frame.image;
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) return null;
    // toByteData 回来的 buffer 归引擎所有，复制一份再持有。
    final rgba = Uint8List.fromList(data.buffer.asUint8List());
    return MeshTexture(image.width, image.height, rgba);
  } catch (_) {
    return null;
  } finally {
    image?.dispose();
    codec?.dispose();
  }
}

/// 给 [mesh] 的材质挂上解码后的贴图。
///
/// [resolveRef] 用来取外部贴图（`.mtl` 里的 `map_Kd`）：同目录读文件这件事
/// 只有调用方知道怎么走（本地索引服务 / 浏览器句柄）。
Future<int> attachMeshTextures(
  Mesh mesh, {
  Future<Uint8List?> Function(String ref)? resolveRef,
}) async {
  if (mesh.materials.isEmpty) return 0;
  var done = 0;
  for (final m in mesh.materials) {
    if (done >= kMeshTextureMaxCount) break;
    if (m.texture != null) {
      done++;
      continue;
    }
    Uint8List? bytes = m.textureBytes;
    if (bytes == null && m.textureRef != null && resolveRef != null) {
      try {
        bytes = await resolveRef(m.textureRef!);
      } catch (_) {
        bytes = null;
      }
    }
    if (bytes == null) continue;
    final tex = await decodeMeshTexture(bytes);
    if (tex == null) continue;
    m.texture = tex;
    m.textureBytes = null; // 解完就放手：原文留着只是多一份内存
    done++;
  }
  return done;
}
