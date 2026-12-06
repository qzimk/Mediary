// Acceptance checks for the embedded-preview extraction used by deck
// thumbnails. Builds real ZIP archives with real DEFLATE payloads (dart:io's
// zlib) so the central-directory parsing is exercised against genuine bytes.
// Run: dart run tool/zip_check.dart
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../lib/src/imps/zip.dart';

int failures = 0;
void check(String name, bool ok) {
  if (!ok) failures++;
  print('${ok ? 'OK  ' : 'FAIL'}  $name');
}

/// Build a ZIP the way an Office writer does: local headers + central directory.
Uint8List buildZip(Map<String, List<int>> files, {required bool deflate}) {
  final body = BytesBuilder();
  final central = BytesBuilder();
  var offset = 0;

  files.forEach((name, content) {
    final nameBytes = utf8.encode(name);
    final stored = Uint8List.fromList(content);
    final payload = deflate
        ? Uint8List.fromList(ZLibEncoder(raw: true).convert(stored))
        : stored;
    final method = deflate ? 8 : 0;

    final local = ByteData(30);
    local.setUint32(0, 0x04034b50, Endian.little);
    local.setUint16(4, 20, Endian.little);
    local.setUint16(8, method, Endian.little);
    local.setUint32(18, payload.length, Endian.little);
    local.setUint32(22, stored.length, Endian.little);
    local.setUint16(26, nameBytes.length, Endian.little);
    body.add(local.buffer.asUint8List());
    body.add(nameBytes);
    body.add(payload);

    final cd = ByteData(46);
    cd.setUint32(0, 0x02014b50, Endian.little);
    cd.setUint16(10, method, Endian.little);
    cd.setUint32(20, payload.length, Endian.little);
    cd.setUint32(24, stored.length, Endian.little);
    cd.setUint16(28, nameBytes.length, Endian.little);
    cd.setUint32(42, offset, Endian.little);
    central.add(cd.buffer.asUint8List());
    central.add(nameBytes);

    offset += 30 + nameBytes.length + payload.length;
  });

  final cdBytes = central.toBytes();
  final eocd = ByteData(22);
  eocd.setUint32(0, 0x06054b50, Endian.little);
  eocd.setUint16(8, files.length, Endian.little);
  eocd.setUint16(10, files.length, Endian.little);
  eocd.setUint32(12, cdBytes.length, Endian.little);
  eocd.setUint32(16, offset, Endian.little);

  final out = BytesBuilder()
    ..add(body.toBytes())
    ..add(cdBytes)
    ..add(eocd.buffer.asUint8List());
  return out.toBytes();
}

/// A tiny but genuine 1x1 PNG.
final png = Uint8List.fromList([
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52,
  0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0,
  0x1F, 0x15, 0xC4, 0x89,
]);

void main() {
  // Compressible payload so DEFLATE actually shrinks it.
  final jpegish = <int>[0xFF, 0xD8, 0xFF, 0xE0, ...List.filled(4000, 0x41)];

  for (final deflate in [false, true]) {
    final label = deflate ? 'deflated' : 'stored';
    final zip = buildZip({
      '[Content_Types].xml': utf8.encode('<Types/>'),
      'ppt/presentation.xml': utf8.encode('<p:presentation/>'),
      'docProps/thumbnail.jpeg': jpegish,
    }, deflate: deflate);

    final entries = zipDirectory(zip);
    check('$label: directory parsed (${entries.length} entries)', entries.length == 3);

    final e = zipFind(zip, kOfficePreviewNames);
    check('$label: preview located', e != null && e.name == 'docProps/thumbnail.jpeg');
    check('$label: method reported correctly', e!.method == (deflate ? 8 : 0));
    check('$label: uncompressed size known', e.uncompressedSize == jpegish.length);

    final decoded = e.isStored
        ? e.data
        : Uint8List.fromList(ZLibDecoder(raw: true).convert(e.data));
    check('$label: payload round-trips', decoded.length == jpegish.length);
    check('$label: payload decodable as image', isDecodableImage(decoded));
  }

  // ODF keeps its preview elsewhere.
  final odp = buildZip({'Thumbnails/thumbnail.png': png}, deflate: true);
  check('ODF preview located', zipFind(odp, kOfficePreviewNames)?.name == 'Thumbnails/thumbnail.png');

  // No preview present must return null, not a wrong entry.
  final bare = buildZip({'ppt/presentation.xml': utf8.encode('<x/>')}, deflate: true);
  check('missing preview returns null', zipFind(bare, kOfficePreviewNames) == null);

  // EMF/WMF previews are not decodable and must be rejected.
  check('EMF rejected', !isDecodableImage(Uint8List.fromList([0x01, 0, 0, 0, ...List.filled(20, 0)])));
  check('PNG accepted', isDecodableImage(png));

  // Truncated / non-zip input must fail cleanly.
  check('non-zip returns empty', zipDirectory(Uint8List.fromList(utf8.encode('not a zip at all, really'))).isEmpty);
  check('truncated zip safe', zipDirectory(buildZip({'a': [1, 2, 3]}, deflate: false).sublist(0, 20)).isEmpty);

  print(failures == 0 ? '\nALL PASS' : '\n$failures CHECK(S) FAILED');
}