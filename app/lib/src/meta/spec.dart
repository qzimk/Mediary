// MED-IARY CONTRACT
// 职责：字段规格表：**唯一真源**。
// 边界：只修改本文件职责内逻辑；跨文件行为变化须同步调用方、实现与测试。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 字段规格表：**唯一真源**。
///
/// 单条编辑、批量编辑、推荐、写入引擎全部读这一张表，谁都不许在调用点自己
/// 拼 tag 名或猜某个格式支不支持这个字段。理由很实在：同一个「标题」，在
/// JPEG 里是 `XMP:Title`，在 MP3 里是 `Title`（TIT2），在 FLAC 里是
/// `VORBIS:Title`——散在三个地方写，早晚会有一处写错，而写错的代价是用户
/// 的照片多了一条错误的 XMP，撤不回来。
library;

import 'segments.dart';

enum MetaFieldType {
  /// 单行文本。
  text,

  /// 多值文本（关键词、创作者）。写入时用并集，不做隐式覆盖。
  multiText,

  /// 日期时间。EXIF 口径是 `yyyy:MM:dd HH:mm:ss`。
  dateTime,

  /// 整数（方向、曲目号、年份）。
  integer,

  /// 坐标。值形如 `23.5N` / `112.4E`，带方向字母，由 exiftool 拆成值+Ref。
  coordinate,

  /// 时长。容器里是秒（可能是小数），界面上按「秒」显示。
  seconds,
}

enum MetaField {
  shotAt,
  make,
  model,
  lens,
  iso,
  aperture,
  shutter,
  focal,
  orientation,
  gpsLat,
  gpsLon,
  gpsAlt,
  title,
  caption,
  creator,
  copyright,
  keywords,
  rating,
  audioTitle,
  audioArtist,
  audioAlbum,
  audioAlbumArtist,
  audioYear,
  audioTrack,
  audioGenre,
  audioComment,
  videoTitle,
  videoCreated,
  videoCodec,
  videoDuration,
}

class MetaFieldSpec {
  const MetaFieldSpec({
    required this.field,
    required this.label,
    required this.type,
    required this.formats,
    required this.tags,
    this.maxLength,
    this.hint,
    this.writable = true,
  });

  final MetaField field;
  final String label;
  final MetaFieldType type;
  final Set<MetaFormat> formats;

  /// 每种容器要写的 tag 名（exiftool 口径）。
  final Map<MetaFormat, String> tags;
  final int? maxLength;

  /// 给界面用的一句话说明（只写"这个字段是什么"，不写营销话术）。
  final String? hint;

  /// 能不能写。这一轮「读做全、写只做高频」：EXIF 里那些拍摄参数与视频的
  /// 几个字段只读，表格里看得到值，但格子不进编辑态、写入引擎也会跳过。
  final bool writable;

  bool supports(MetaFormat f) => formats.contains(f);
  String? tagFor(MetaFormat f) => tags[f];
}

const Set<MetaFormat> _images = {
  MetaFormat.jpeg,
  MetaFormat.png,
  MetaFormat.heic,
  MetaFormat.tiff,
};
const Set<MetaFormat> _imagesWritable = {
  MetaFormat.jpeg,
  MetaFormat.png,
  MetaFormat.heic,
};
const Set<MetaFormat> _audios = {
  MetaFormat.mp3,
  MetaFormat.flac,
  MetaFormat.m4a,
};
const Set<MetaFormat> _videos = {MetaFormat.mp4};

const Map<MetaFormat, String> _shotAtTags = {
  MetaFormat.jpeg: 'EXIF:DateTimeOriginal',
  MetaFormat.png: 'EXIF:DateTimeOriginal',
  MetaFormat.heic: 'EXIF:DateTimeOriginal',
  MetaFormat.tiff: 'EXIF:DateTimeOriginal',
  MetaFormat.m4a: 'QuickTime:CreationDate',
};

const Map<MetaFormat, String> _makeTags = {
  MetaFormat.jpeg: 'EXIF:Make',
  MetaFormat.png: 'EXIF:Make',
  MetaFormat.heic: 'EXIF:Make',
  MetaFormat.tiff: 'EXIF:Make',
};

const Map<MetaFormat, String> _modelTags = {
  MetaFormat.jpeg: 'EXIF:Model',
  MetaFormat.png: 'EXIF:Model',
  MetaFormat.heic: 'EXIF:Model',
  MetaFormat.tiff: 'EXIF:Model',
};

const Map<MetaFormat, String> _lensTags = {
  MetaFormat.jpeg: 'EXIF:LensModel',
  MetaFormat.png: 'EXIF:LensModel',
  MetaFormat.heic: 'EXIF:LensModel',
  MetaFormat.tiff: 'EXIF:LensModel',
};

const Map<MetaFormat, String> _isoTags = {
  MetaFormat.jpeg: 'EXIF:ISO',
  MetaFormat.png: 'EXIF:ISO',
  MetaFormat.heic: 'EXIF:ISO',
  MetaFormat.tiff: 'EXIF:ISO',
};

const Map<MetaFormat, String> _apertureTags = {
  MetaFormat.jpeg: 'EXIF:FNumber',
  MetaFormat.png: 'EXIF:FNumber',
  MetaFormat.heic: 'EXIF:FNumber',
  MetaFormat.tiff: 'EXIF:FNumber',
};

const Map<MetaFormat, String> _shutterTags = {
  MetaFormat.jpeg: 'EXIF:ExposureTime',
  MetaFormat.png: 'EXIF:ExposureTime',
  MetaFormat.heic: 'EXIF:ExposureTime',
  MetaFormat.tiff: 'EXIF:ExposureTime',
};

const Map<MetaFormat, String> _focalTags = {
  MetaFormat.jpeg: 'EXIF:FocalLength',
  MetaFormat.png: 'EXIF:FocalLength',
  MetaFormat.heic: 'EXIF:FocalLength',
  MetaFormat.tiff: 'EXIF:FocalLength',
};

const Map<MetaFormat, String> _orientationTags = {
  MetaFormat.jpeg: 'EXIF:Orientation',
  MetaFormat.png: 'EXIF:Orientation',
  MetaFormat.heic: 'EXIF:Orientation',
  MetaFormat.tiff: 'EXIF:Orientation',
};

const Map<MetaFormat, String> _gpsLatTags = {
  MetaFormat.jpeg: 'EXIF:GPSLatitude',
  MetaFormat.png: 'EXIF:GPSLatitude',
  MetaFormat.heic: 'EXIF:GPSLatitude',
  MetaFormat.tiff: 'EXIF:GPSLatitude',
};

const Map<MetaFormat, String> _gpsLonTags = {
  MetaFormat.jpeg: 'EXIF:GPSLongitude',
  MetaFormat.png: 'EXIF:GPSLongitude',
  MetaFormat.heic: 'EXIF:GPSLongitude',
  MetaFormat.tiff: 'EXIF:GPSLongitude',
};

const Map<MetaFormat, String> _gpsAltTags = {
  MetaFormat.jpeg: 'EXIF:GPSAltitude',
  MetaFormat.png: 'EXIF:GPSAltitude',
  MetaFormat.heic: 'EXIF:GPSAltitude',
  MetaFormat.tiff: 'EXIF:GPSAltitude',
};

const Map<MetaFormat, String> _titleTags = {
  MetaFormat.jpeg: 'XMP:Title',
  MetaFormat.png: 'XMP:Title',
  MetaFormat.heic: 'XMP:Title',
  MetaFormat.tiff: 'XMP:Title',
};

const Map<MetaFormat, String> _captionTags = {
  MetaFormat.jpeg: 'XMP:Description',
  MetaFormat.png: 'XMP:Description',
  MetaFormat.heic: 'XMP:Description',
  MetaFormat.tiff: 'XMP:Description',
};

const Map<MetaFormat, String> _creatorTags = {
  MetaFormat.jpeg: 'XMP:Creator',
  MetaFormat.png: 'XMP:Creator',
  MetaFormat.heic: 'XMP:Creator',
  MetaFormat.tiff: 'XMP:Creator',
};

const Map<MetaFormat, String> _copyrightTags = {
  MetaFormat.jpeg: 'EXIF:Copyright',
  MetaFormat.png: 'EXIF:Copyright',
  MetaFormat.heic: 'EXIF:Copyright',
  MetaFormat.tiff: 'EXIF:Copyright',
};

const Map<MetaFormat, String> _keywordTags = {
  MetaFormat.jpeg: 'XMP:Subject',
  MetaFormat.png: 'XMP:Subject',
  MetaFormat.heic: 'XMP:Subject',
  MetaFormat.tiff: 'XMP:Subject',
};

const Map<MetaFormat, String> _ratingTags = {
  MetaFormat.jpeg: 'XMP:Rating',
  MetaFormat.png: 'XMP:Rating',
  MetaFormat.heic: 'XMP:Rating',
  MetaFormat.tiff: 'XMP:Rating',
};

const Map<MetaFormat, String> _audioTitleTags = {
  MetaFormat.mp3: 'ID3:Title',
  MetaFormat.flac: 'VORBIS:Title',
  MetaFormat.m4a: 'ItemList:Title',
};

const Map<MetaFormat, String> _audioArtistTags = {
  MetaFormat.mp3: 'ID3:Artist',
  MetaFormat.flac: 'VORBIS:Artist',
  MetaFormat.m4a: 'ItemList:Artist',
};

const Map<MetaFormat, String> _audioAlbumTags = {
  MetaFormat.mp3: 'ID3:Album',
  MetaFormat.flac: 'VORBIS:Album',
  MetaFormat.m4a: 'ItemList:Album',
};

const Map<MetaFormat, String> _audioAlbumArtistTags = {
  MetaFormat.mp3: 'ID3:AlbumArtist',
  MetaFormat.flac: 'VORBIS:AlbumArtist',
  MetaFormat.m4a: 'ItemList:AlbumArtist',
};

const Map<MetaFormat, String> _audioYearTags = {
  MetaFormat.mp3: 'ID3:Year',
  MetaFormat.flac: 'VORBIS:Date',
  MetaFormat.m4a: 'ItemList:ContentCreateDate',
};

const Map<MetaFormat, String> _audioTrackTags = {
  MetaFormat.mp3: 'ID3:TrackNumber',
  MetaFormat.flac: 'VORBIS:TrackNumber',
  MetaFormat.m4a: 'ItemList:TrackNumber',
};

const Map<MetaFormat, String> _audioGenreTags = {
  MetaFormat.mp3: 'ID3:Genre',
  MetaFormat.flac: 'VORBIS:Genre',
  MetaFormat.m4a: 'ItemList:Genre',
};

const Map<MetaFormat, String> _audioCommentTags = {
  MetaFormat.mp3: 'ID3:Comment',
  MetaFormat.flac: 'VORBIS:Comment',
  MetaFormat.m4a: 'ItemList:Comment',
};

const Map<MetaFormat, String> _videoTitleTags = {
  MetaFormat.mp4: 'ItemList:Title',
};

const Map<MetaFormat, String> _videoCreatedTags = {
  MetaFormat.mp4: 'QuickTime:CreateDate',
};

const Map<MetaFormat, String> _videoCodecTags = {
  MetaFormat.mp4: 'QuickTime:CompressorID',
};

const Map<MetaFormat, String> _videoDurationTags = {
  MetaFormat.mp4: 'QuickTime:Duration',
};

/// 表本身就是 JSON —— 顺序即界面顺序，不另排。
const List<MetaFieldSpec> metaSpecs = [
  MetaFieldSpec(
    field: MetaField.shotAt,
    label: '拍摄时间',
    type: MetaFieldType.dateTime,
    formats: {..._images, MetaFormat.m4a},
    tags: _shotAtTags,
    hint: '照片的时间轴、分组、排序都按它排。缺了才会退到文件修改时间。',
  ),
  MetaFieldSpec(
    field: MetaField.make,
    label: '相机厂商',
    type: MetaFieldType.text,
    formats: _images,
    tags: _makeTags,
    maxLength: 64,
  ),
  MetaFieldSpec(
    field: MetaField.model,
    label: '相机型号',
    type: MetaFieldType.text,
    formats: _images,
    tags: _modelTags,
    maxLength: 64,
  ),
  MetaFieldSpec(
    field: MetaField.lens,
    label: '镜头',
    type: MetaFieldType.text,
    formats: _images,
    tags: _lensTags,
    maxLength: 96,
  ),
  MetaFieldSpec(
    field: MetaField.iso,
    label: 'ISO',
    type: MetaFieldType.integer,
    formats: _images,
    tags: _isoTags,
    hint: '感光度。数值越大越吃光，噪点也越多。',
    writable: false,
  ),
  MetaFieldSpec(
    field: MetaField.aperture,
    label: '光圈',
    type: MetaFieldType.text,
    formats: _images,
    tags: _apertureTags,
    maxLength: 16,
    hint: '镜头的 F 值（EXIF FNumber），1.8 表示大光圈。',
    writable: false,
  ),
  MetaFieldSpec(
    field: MetaField.shutter,
    label: '快门',
    type: MetaFieldType.text,
    formats: _images,
    tags: _shutterTags,
    maxLength: 24,
    hint: '曝光时间，形如 1/250 或 2。',
    writable: false,
  ),
  MetaFieldSpec(
    field: MetaField.focal,
    label: '焦距',
    type: MetaFieldType.text,
    formats: _images,
    tags: _focalTags,
    maxLength: 24,
    hint: '单位是毫米，35 表示 35mm 镜头。',
    writable: false,
  ),
  MetaFieldSpec(
    field: MetaField.orientation,
    label: '方向',
    type: MetaFieldType.integer,
    formats: _images,
    tags: _orientationTags,
    hint: '1=正常 3=旋转180° 6=顺时针90° 8=逆时针90°。多数情况不需要手改。',
  ),
  MetaFieldSpec(
    field: MetaField.gpsLat,
    label: '纬度',
    type: MetaFieldType.coordinate,
    formats: _imagesWritable,
    tags: _gpsLatTags,
    hint: '形如 23.5N；南纬用 S。',
  ),
  MetaFieldSpec(
    field: MetaField.gpsLon,
    label: '经度',
    type: MetaFieldType.coordinate,
    formats: _imagesWritable,
    tags: _gpsLonTags,
    hint: '形如 112.4E；西经用 W。',
  ),
  MetaFieldSpec(
    field: MetaField.gpsAlt,
    label: '海拔',
    type: MetaFieldType.integer,
    formats: _imagesWritable,
    tags: _gpsAltTags,
    hint: '米。',
  ),
  MetaFieldSpec(
    field: MetaField.title,
    label: '标题',
    type: MetaFieldType.text,
    formats: _images,
    tags: _titleTags,
    maxLength: 128,
  ),
  MetaFieldSpec(
    field: MetaField.caption,
    label: '说明',
    type: MetaFieldType.text,
    formats: _images,
    tags: _captionTags,
    maxLength: 512,
  ),
  MetaFieldSpec(
    field: MetaField.creator,
    label: '作者',
    type: MetaFieldType.multiText,
    formats: _images,
    tags: _creatorTags,
    maxLength: 64,
  ),
  MetaFieldSpec(
    field: MetaField.copyright,
    label: '版权',
    type: MetaFieldType.text,
    formats: _images,
    tags: _copyrightTags,
    maxLength: 128,
  ),
  MetaFieldSpec(
    field: MetaField.keywords,
    label: '关键词',
    type: MetaFieldType.multiText,
    formats: _images,
    tags: _keywordTags,
    maxLength: 64,
    hint: '写入时与文件里已有的关键词取并集，不覆盖别人写的。',
  ),
  MetaFieldSpec(
    field: MetaField.rating,
    label: '评级',
    type: MetaFieldType.integer,
    formats: _images,
    tags: _ratingTags,
    hint: '0–5 星，与资源管理器同一口径（XMP Rating）。',
    writable: false,
  ),
  MetaFieldSpec(
    field: MetaField.audioTitle,
    label: '标题',
    type: MetaFieldType.text,
    formats: _audios,
    tags: _audioTitleTags,
    maxLength: 128,
  ),
  MetaFieldSpec(
    field: MetaField.audioArtist,
    label: '艺人',
    type: MetaFieldType.text,
    formats: _audios,
    tags: _audioArtistTags,
    maxLength: 64,
  ),
  MetaFieldSpec(
    field: MetaField.audioAlbum,
    label: '专辑',
    type: MetaFieldType.text,
    formats: _audios,
    tags: _audioAlbumTags,
    maxLength: 64,
  ),
  MetaFieldSpec(
    field: MetaField.audioAlbumArtist,
    label: '专辑艺人',
    type: MetaFieldType.text,
    formats: _audios,
    tags: _audioAlbumArtistTags,
    maxLength: 64,
  ),
  MetaFieldSpec(
    field: MetaField.audioYear,
    label: '年份',
    type: MetaFieldType.integer,
    formats: _audios,
    tags: _audioYearTags,
  ),
  MetaFieldSpec(
    field: MetaField.audioTrack,
    label: '曲目',
    type: MetaFieldType.integer,
    formats: _audios,
    tags: _audioTrackTags,
    hint: '只填序号；要写总数用「3/12」这种形式时后续版本再放开。',
  ),
  MetaFieldSpec(
    field: MetaField.audioGenre,
    label: '流派',
    type: MetaFieldType.text,
    formats: _audios,
    tags: _audioGenreTags,
    maxLength: 48,
  ),
  MetaFieldSpec(
    field: MetaField.audioComment,
    label: '备注',
    type: MetaFieldType.text,
    formats: _audios,
    tags: _audioCommentTags,
    maxLength: 512,
  ),
  MetaFieldSpec(
    field: MetaField.videoTitle,
    label: '标题',
    type: MetaFieldType.text,
    formats: _videos,
    tags: _videoTitleTags,
    maxLength: 128,
    writable: false,
  ),
  MetaFieldSpec(
    field: MetaField.videoCreated,
    label: '创建时间',
    type: MetaFieldType.dateTime,
    formats: _videos,
    tags: _videoCreatedTags,
    hint: '视频容器自带的创建时间，不一定等于文件修改时间。',
    writable: false,
  ),
  MetaFieldSpec(
    field: MetaField.videoCodec,
    label: '编码',
    type: MetaFieldType.text,
    formats: _videos,
    tags: _videoCodecTags,
    maxLength: 32,
    hint: '视频轨的编码标识，如 avc1（H.264）、hvc1（H.265）。',
    writable: false,
  ),
  MetaFieldSpec(
    field: MetaField.videoDuration,
    label: '时长',
    type: MetaFieldType.seconds,
    formats: _videos,
    tags: _videoDurationTags,
    hint: '视频时长，单位秒。',
    writable: false,
  ),
];

final Map<MetaField, MetaFieldSpec> _byField = {
  for (final s in metaSpecs) s.field: s,
};

MetaFieldSpec specOf(MetaField f) => _byField[f]!;

/// 这份格式能读的字段，顺序与 [metaSpecs] 一致。表格一列一个字段就是按它排。
List<MetaFieldSpec> specsFor(MetaFormat f) =>
    [for (final s in metaSpecs) if (s.supports(f)) s];

/// 能读且能写的子集。凡是「会往文件里写」的界面（批量页、信息面板）都按它
/// 渲染：只读字段摆一个输入框，用户改完却写不进去，比不显示更糟。
List<MetaFieldSpec> writableSpecsFor(MetaFormat f) =>
    [for (final s in metaSpecs) if (s.supports(f) && s.writable) s];

/// 选中的一批文件里，这个字段能作用于几个 —— 批量页显示「适用于 62/80 个」
/// 用这个数，别让用户以为全改了。
int coverage(MetaField f, Iterable<MetaFormat> formats) {
  final spec = specOf(f);
  var n = 0;
  for (final m in formats) {
    if (spec.supports(m)) n++;
  }
  return n;
}