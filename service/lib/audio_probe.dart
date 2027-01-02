// MED-IARY CONTRACT
// 职责：提取音频元数据与波形，隔离解码失败。
// 边界：保持服务接口向后兼容；重 I/O 与解码通过 isolate/批处理隔离。
// 红线：整文件读取与解码必须留在 isolate；单个坏文件不得拖垮索引进程。
// 回归：dart analyze；dart test；改动接口时补对应协议/探针回归用例。
// END CONTRACT

// Mediary · 音频探针
//
// 为什么音频也要在索引侧解码：和图片完全同一个道理。
//
// 1. 浏览器的 <audio> 只在文件被播放时才解码，索引里就没有「这首歌多长」
//    「多大码率」这些信息，任何按属性找歌的操作都无从谈起；
// 2. 音频卡片现在显示波形，如果波形要靠前端播放来生成，就等于把「理解」
//    压在用户先点一下之上；而 WAV 的 PCM 在索引期就能算出包络与响度，
//    一次算完写进索引，之后任何视图都能直接用。
//
// 依赖分工：
// - `audio_metadata_reader` 负责容器与标签（mp3 / m4a / flac / ogg / wav /
//   aiff / ape / webm）：时长、码率、采样率、标题、艺人、专辑、流派、年份。
//   它只是解析头与 ID3，不解 PCM，所以很快。
// - WAV 额外自己解 PCM：算 RMS 响度与 32 段包络。其他有损格式要有损解码器
//   才能拿到 PCM（纯 Dart 里没有可靠的 mp3 解码实现），这一步先不做——
//   宁可少一个字段，也不引一个跑不动的依赖。

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:audio_metadata_reader/audio_metadata_reader.dart';

/// 探针认识的音频扩展名。和扫描器的 `_mediaExts` 对齐，避免「能扫到但不理解」。
const Set<String> kAudioExts = {
  'mp3',
  'm4a',
  'aac',
  'flac',
  'wav',
  'ogg',
  'oga',
  'opus',
  'wma',
  'aiff',
  'aif',
  'ape',
  '669', '8svx', 'aa', 'aax', 'ac3', 'ac4', 'adx', 'aifc', 'amb', 'amr',
  'amf', 'ast', 'at3', 'at9', 'au', 'awb', 'bfstm', 'bonk', 'brstm', 'bwf',
  'c2', 'caf', 'dff', 'dsf', 'dsm', 'dss', 'dts', 'dtshd', 'dtsma', 'dvf',
  'eac3', 'ec3', 'f4a', 'f4b', 'far', 'gdm', 'gsm', 'gym', 'hca', 'hes',
  'ilbc', 'it', 'kar', 'kss', 'm4b', 'm4p', 'm4r', 'med', 'mid', 'midi',
  'mka', 'mlp', 'mmf', 'mp+', 'mp1', 'mp2', 'mpa', 'mpc', 'mpp', 'msv',
  'mtm', 'nmf', 'nsf', 'nsfe', 'ofr', 'ofs', 'okt', 'oma', 'omg', 'psm',
  'ptm', 'ra', 'ram', 'rf64', 'rmi', 's3m', 'sap', 'sd2', 'shn', 'sid',
  'snd', 'son', 'spc', 'spx', 'stm', 'tak', 'thd', 'tta', 'ult', 'uni',
  'vgm', 'vgz', 'voc', 'vox', 'w64', 'weba', 'wv', 'xi', 'xm',
  '3ga', 'a52', 'adt', 'adts', 'aob', 'm5p', 'mpga', 'mus', 'qcp', 'vqf', 'xa', 'iamf', 'mha1', 'mhm1', 'alac',
};

/// 带音轨视频的容器扩展名（2026-12-27）：听觉中心收带音频的视频，
/// 解析不出音频的不进。探针必须认这些扩展名——此前只在调用处放行、
/// probeAudio 内部仍按 kAudioExts 拦截，视频恒返回 null，听觉永远为空；
/// 且 kVideoAudioExts 当时根本没定义，服务编不过。
const Set<String> kVideoAudioExts = {
  'mp4',
  'mov',
  'm4v',
  'webm',
  'mkv',
  'avi',
  'ogv',
  'wmv',
  'flv',
  'asf',
  'mpg',
  'mpeg',
  'mpe',
  'm2ts',
  'mts',
  '3gp',
  '3g2',
  'f4v',
  'rm',
  'rmvb',
  'vob',
  'qt',
  '264', '265', '360', '3gp2', '3gpp', '3gpp2', 'amv', 'av1', 'avc', 'axv',
  'bik', 'bk2', 'cine', 'cpk', 'dif', 'divx', 'dpg', 'dv', 'dvr', 'dvr-ms',
  'dxa', 'evo', 'f4p', 'film', 'flc', 'fli', 'gifv', 'gxf', 'h261', 'h263',
  'h264', 'h265', 'hevc', 'insv', 'ivf', 'lrf', 'lrv', 'm1v', 'm2p', 'm2t',
  'm2v', 'm4s', 'mj2', 'mk3d', 'mjpg', 'mod', 'mods', 'moflex', 'mp4v',
  'mpeg4', 'mpg4', 'mpv', 'mtv', 'mve', 'mxf', 'nut', 'ogx', 'pva', 'rec',
  'roq', 'smk', 'swf', 'tod', 'tp', 'trp', 'viv', 'vivo', 'vmd', 'vp8',
  'vp9', 'vro', 'wm', 'wtv', 'xvid', 'y4m',
  'crf', 'drc', 'gvi', 'mp2v', 'mpeg1', 'mpeg2', 'mpv2', 'mxg', 'nsv', 'nuv', 'ogm', 'ps', 'rpl', 'thp', 'tts', 'txd', 'xesc', 'r3d', 'braw', 'ari', 'arx', 'crm', 'nev', 'h266', 'vvc', 'jxs',
};

/// 超过这个大小不解析标签：库里有整轨 FLAC，`readMetadata` 会把文件读进内存。
const int kAudioMaxBytes = 160 * 1024 * 1024;

class AudioMeta {
  const AudioMeta({
    this.durationMs,
    this.sampleRate,
    this.bitrateKbps,
    this.channels,
    this.title,
    this.artist,
    this.album,
    this.year,
    this.loudness,
    this.wave,
    this.hasTrack = false,
  });

  /// 只有容器信息、没有标签时的最小结果。
  const AudioMeta.durationOnly(this.durationMs)
    : sampleRate = null,
      bitrateKbps = null,
      channels = null,
      title = null,
      artist = null,
      album = null,
      year = null,
      loudness = null,
      wave = null,
      hasTrack = false;

  final int? durationMs;
  final int? sampleRate;
  final int? bitrateKbps;
  final int? channels;
  final String? title;
  final String? artist;
  final String? album;
  final int? year;

  /// 响度 0–100（dBFS 映射，-60dB 以上才有意义）。目前只有 WAV 算得出来。
  final int? loudness;

  /// 32 段峰值包络，每段一个十六进制字符（0–f）。目前只有 WAV 有。
  final String? wave;

  /// 容器里确有音轨（视频用）。时长是容器时长、无音轨也有，不能当证据；
  /// 采样率读不到时靠这个标记判定，见 hasAudibleAudio。
  final bool hasTrack;

  bool get hasWave => wave != null;

  Map<String, Object?> toJson() => {
    if (durationMs != null) 'd': durationMs,
    if (sampleRate != null) 'sr': sampleRate,
    if (bitrateKbps != null) 'br': bitrateKbps,
    if (channels != null) 'ch': channels,
    if (title != null) 'ti': title,
    if (artist != null) 'ar': artist,
    if (album != null) 'al': album,
    if (year != null) 'yr': year,
    if (loudness != null) 'lo': loudness,
    if (wave != null) 'wv': wave,
    if (hasTrack) 'at': 1,
  };

  static AudioMeta fromJson(Map<String, Object?> m) => AudioMeta(
    durationMs: (m['d'] as num?)?.toInt(),
    sampleRate: (m['sr'] as num?)?.toInt(),
    bitrateKbps: (m['br'] as num?)?.toInt(),
    channels: (m['ch'] as num?)?.toInt(),
    title: m['ti'] as String?,
    artist: m['ar'] as String?,
    album: m['al'] as String?,
    year: (m['yr'] as num?)?.toInt(),
    loudness: (m['lo'] as num?)?.toInt(),
    wave: m['wv'] as String?,
    hasTrack: m['at'] == 1,
  );
}

/// 时长缺失时是否值得为这个文件起一次 ffprobe 进程（2027-01-01
/// 索引坡冷路径合成树实测：补算等待几乎全在内容补算，音频段串行
/// 83ms/个，根源是时长缺失逐文件起 ffprobe 进程、单次约 67ms）。
/// 闸门只关一种情况：非 WAV/AIFF、标签已给码率（≥8kbps）与采样率
/// ——时长可由下方「字节×8÷码率」估算补齐（误差几秒量级，注释
/// 原已接受），ffprobe 再跑也只多补声道数；而时长正常的同格式
/// 文件本就不走 ffprobe、声道恒为空，为这一小撮文件单独起进程
/// 换一个口径不一致的字段不划算。其余情况（标签库不认的格式
/// meta 为空、码率/采样率缺失、WAV/AIFF 的 PCM 探针没给出时长）
/// 一律照旧走 ffprobe，不丢任何已有字段。
bool audioFfprobeFallbackNeeded(String ext, AudioMeta? meta) {
  if ((meta?.durationMs ?? 0) > 0) return false;
  final estimable =
      ext != 'wav' &&
      ext != 'aiff' &&
      ext != 'aif' &&
      (meta?.bitrateKbps ?? 0) >= 8 &&
      meta?.sampleRate != null;
  return !estimable;
}

/// 探测一个音频文件。失败一律返回 null——扫描不该因为一个坏文件停下。
Future<AudioMeta?> probeAudio(String path, {int? size}) async {
  final ext = path.contains('.') ? path.split('.').last.toLowerCase() : '';
  if (kVideoAudioExts.contains(ext))
    return _probeVideoAudio(path, ext, size: size);
  if (!kAudioExts.contains(ext)) return null;
  if (size != null && size > kAudioMaxBytes) return null;

  AudioMeta? meta;
  try {
    final m = readMetadata(File(path), getImage: false);
    meta = AudioMeta(
      durationMs: m.duration?.inMilliseconds,
      sampleRate: m.sampleRate,
      // 包里给的是 bps（PCM 直接报 705600），索引里统一存 kbps。
      bitrateKbps: m.bitrate == null
          ? null
          : (m.bitrate! > 10000 ? (m.bitrate! / 1000).round() : m.bitrate),
      title: _clean(m.title),
      artist: _clean(m.artist),
      album: _clean(m.album),
      year: (m.year != null && m.year!.year > 1900) ? m.year!.year : null,
    );
  } catch (_) {
    // 标签坏了不代表文件坏了：WAV 仍可以从头自己算。
    meta = null;
  }

  if (ext == 'wav' || ext == 'aiff' || ext == 'aif') {
    // AIFF 与 WAV 同为 PCM 容器（2027-01-01 业主定配解码器）：索引期
    // 直接解包络/响度/时长，不借 ffmpeg、不等播放。
    final pcm = ext == 'wav'
        ? await _probeWavPcm(path)
        : await _probeAiffPcm(path);
    if (pcm != null) {
      meta ??= AudioMeta.durationOnly(pcm.durationMs);
      // WAV 的时长由头里的字节数算，比标签可靠，直接覆盖。
      meta = AudioMeta(
        durationMs: pcm.durationMs ?? meta.durationMs,
        sampleRate: meta.sampleRate ?? pcm.sampleRate,
        bitrateKbps: meta.bitrateKbps ?? pcm.bitrateKbps,
        channels: meta.channels ?? pcm.channels,
        title: meta.title,
        artist: meta.artist,
        album: meta.album,
        year: meta.year,
        loudness: pcm.loudness,
        wave: pcm.wave,
      );
    }
  }
  // 兜底：老一点的 CBR mp3、或用导出工具重新封装的文件常常只写 ID3 不写 Xing 帧，
  // 标签里读不到时长（duration=0），但码率还在。按「字节 × 8 ÷ kbps」估一个：
  // 误差主要来自 ID3/封面占的几十 KB，几秒量级，总比卡上空白强，也绝不覆盖已有的准确值。
  // 标签库不认的格式（FFmpeg 全格式包揽后新增的 ape/shn/tta/wv/mpc/
  // dsf/caf/amr/ac3/dts 等，2027-01-01 业主定其它包能力完全发挥）：
  // ffprobe 解容器头补时长/采样率/声道/码率，不让它们只有名字没有数。
  // 闸门见 audioFfprobeFallbackNeeded：可估算时不起进程，估算在下方。
  if (audioFfprobeFallbackNeeded(ext, meta)) {
    final probed = await _probeVideoFfprobe(path);
    if (probed != null) {
      meta = AudioMeta(
        durationMs: probed.durationMs ?? meta?.durationMs,
        sampleRate: meta?.sampleRate ?? probed.sampleRate,
        bitrateKbps: meta?.bitrateKbps ?? probed.bitrateKbps,
        channels: meta?.channels ?? probed.channels,
        title: meta?.title,
        artist: meta?.artist,
        album: meta?.album,
        year: meta?.year,
        loudness: meta?.loudness,
        wave: meta?.wave,
        hasTrack: probed.hasTrack,
      );
    }
  }
  final known = meta?.durationMs ?? 0;
  if (ext != 'wav' && ext != 'aiff' && ext != 'aif' && known <= 0) {
    final br = meta?.bitrateKbps;
    if (br != null && br >= 8) {
      try {
        final bytes = size ?? await File(path).length();
        final ms = (bytes * 8 / br).round();
        if (ms > 0) {
          meta = AudioMeta(
            durationMs: ms,
            sampleRate: meta!.sampleRate,
            bitrateKbps: meta.bitrateKbps,
            channels: meta.channels,
            title: meta.title,
            artist: meta.artist,
            album: meta.album,
            year: meta.year,
            loudness: meta.loudness,
            wave: meta.wave,
          );
        }
      } catch (_) {
        // 读不到大小就放弃估算，保持原样。
      }
    }
  }
  return meta;
}

/// 视频音轨探测（2026-12-27 实测）：audio_metadata_reader 对 mp4/mkv/webm
/// 能解析，sampleRate 有值即有音轨（无音轨 mp4 时长仍有、sampleRate 为空，
/// 所以时长不能当音轨证据）。小文件走它；超过上限的大文件不能整读进内存，
/// 改扫容器头：MP4 家族找 moov 里的 soun/mp4a，MKV/WebM 找音频 CodecID。
Future<AudioMeta?> _probeVideoAudio(
  String path,
  String ext, {
  int? size,
}) async {
  final bytes = size ?? await File(path).length().catchError((_) => 0);
  if (bytes <= kAudioMaxBytes) {
    try {
      final m = readMetadata(File(path), getImage: false);
      if (m.sampleRate == null) {
        // 旧容器标签库常只给时长不给采样率，不能据此判无音轨。
        return await _probeVideoFfprobe(path) ??
            await _scanVideoHeader(path, ext);
      }
      return AudioMeta(
        durationMs: m.duration?.inMilliseconds,
        sampleRate: m.sampleRate,
        bitrateKbps: m.bitrate == null
            ? null
            : (m.bitrate! > 10000 ? (m.bitrate! / 1000).round() : m.bitrate),
        hasTrack: true,
      );
    } catch (_) {
      // 落到容器头扫描
    }
  }
  try {
    // MP4/MKV 头扫描零进程优先；其余旧容器走 ffprobe 解容器头
    // （时长+音轨），与取帧同一解码链。没装 ffprobe 返回 null，
    // 不冒充无音轨之外的事实，播放仍走 mpv。
    if (ext == 'mkv' ||
        ext == 'webm' ||
        ext == 'mp4' ||
        ext == 'mov' ||
        ext == 'm4v') {
      return await _scanVideoHeader(path, ext) ??
          await _probeVideoFfprobe(path);
    }
    return await _probeVideoFfprobe(path);
  } catch (_) {
    return null;
  }
}

String? _ffprobeExeCache;
bool _ffprobeLookedUp = false;

Future<String?> _ffprobeExe() async {
  if (_ffprobeLookedUp) return _ffprobeExeCache;
  _ffprobeLookedUp = true;
  final candidates = <String>[
    'ffprobe',
    if (Platform.isWindows) ...[
      r'C:\ffmpeg\bin\ffprobe.exe',
      r'C:\Program Files\ffmpeg\bin\ffprobe.exe',
    ],
    if (Platform.isMacOS) ...[
      '/opt/homebrew/bin/ffprobe',
      '/usr/local/bin/ffprobe',
    ],
    if (Platform.isLinux) '/usr/bin/ffprobe',
  ];
  for (final c in candidates) {
    try {
      final r = await Process.run(c, [
        '-version',
      ]).timeout(const Duration(seconds: 5));
      if (r.exitCode == 0) return _ffprobeExeCache = c;
    } catch (_) {}
  }
  return null;
}

/// ffprobe 解旧视频容器（WMV/FLV/AVI 等）：只读容器头给时长与音轨
/// 采样率/声道/码率，不解整片。无音轨也回时长（hasTrack=false），
/// 卡片时长不空白、听觉中心不误收。
Future<AudioMeta?> _probeVideoFfprobe(String path) async {
  final exe = await _ffprobeExe();
  if (exe == null) return null;
  try {
    final r = await Process.run(exe, [
      '-v',
      'error',
      '-show_entries',
      'stream=codec_type,sample_rate,channels,bit_rate:format=duration,bit_rate',
      '-of',
      'json',
      path,
    ]).timeout(const Duration(seconds: 15));
    if (r.exitCode != 0) return null;
    final j = jsonDecode('${r.stdout}') as Map<String, dynamic>;
    final fmt = j['format'] as Map<String, dynamic>?;
    final durSec = double.tryParse('${fmt?['duration'] ?? ''}');
    final durationMs = durSec != null && durSec > 0
        ? (durSec * 1000).round()
        : null;
    Map<String, dynamic>? audio;
    for (final st in (j['streams'] as List? ?? const [])) {
      final m = st as Map<String, dynamic>;
      if (m['codec_type'] == 'audio') {
        audio = m;
        break;
      }
    }
    if (durationMs == null && audio == null) return null;
    final sr = int.tryParse('${audio?['sample_rate'] ?? ''}');
    final ch = (audio?['channels'] as num?)?.toInt();
    final brRaw = int.tryParse(
      '${audio?['bit_rate'] ?? fmt?['bit_rate'] ?? ''}',
    );
    return AudioMeta(
      durationMs: durationMs,
      sampleRate: sr != null && sr > 0 ? sr : null,
      channels: ch != null && ch > 0 ? ch : null,
      bitrateKbps: brRaw != null && brRaw > 0 ? (brRaw / 1000).round() : null,
      hasTrack: audio != null,
    );
  } catch (_) {
    return null;
  }
}

Future<AudioMeta?> _scanVideoHeader(String path, String ext) async {
  final raf = await File(path).open();
  try {
    final len = await raf.length();
    if (ext == 'mkv' || ext == 'webm') {
      // Tracks 元素在文件头附近；音频 CodecID 是 ASCII，扫前 16MB 足够。
      final n = math.min(len, 16 * 1024 * 1024);
      await raf.setPosition(0);
      final head = await raf.read(n);
      const codecs = [
        'A_AAC',
        'A_OPUS',
        'A_VORBIS',
        'A_MPEG/L3',
        'A_AC3',
        'A_EAC3',
        'A_FLAC',
        'A_PCM',
        'A_DTS',
        'A_TRUEHD',
      ];
      final text = String.fromCharCodes(head);
      for (final c in codecs) {
        if (text.contains(c)) return const AudioMeta(hasTrack: true);
      }
      return null;
    }
    // MP4/MOV/M4V：逐顶层 box 找 moov（可能在文件尾），只读 moov 本身。
    var pos = 0;
    while (pos + 8 <= len) {
      await raf.setPosition(pos);
      final hdr = await raf.read(16);
      if (hdr.length < 8) break;
      var boxSize = ByteData.sublistView(hdr).getUint32(0);
      final type = String.fromCharCodes(hdr.sublist(4, 8));
      var headerLen = 8;
      if (boxSize == 1 && hdr.length >= 16) {
        boxSize = ByteData.sublistView(hdr).getUint64(8);
        headerLen = 16;
      } else if (boxSize == 0) {
        boxSize = len - pos;
      }
      if (boxSize < headerLen) break;
      if (type == 'moov') {
        final n = math.min(boxSize, 64 * 1024 * 1024);
        await raf.setPosition(pos);
        final moov = await raf.read(n);
        final text = String.fromCharCodes(moov);
        if (!text.contains('soun') && !text.contains('mp4a')) return null;
        int? sampleRate;
        final i = text.indexOf('mp4a');
        if (i >= 0 && i + 36 <= moov.length) {
          // mp4a sample entry：采样率在 mp4a 标识后 28 字节处（实测）（16.16 定点）。
          final rate = ByteData.sublistView(moov).getUint32(i + 28) >> 16;
          if (rate >= 8000 && rate <= 192000) sampleRate = rate;
        }
        int? durationMs;
        final j = text.indexOf('mvhd');
        if (j >= 0 && j + 32 <= moov.length) {
          final bd = ByteData.sublistView(moov);
          final version = moov[j + 4];
          final timescale = version == 1
              ? bd.getUint32(j + 24)
              : bd.getUint32(j + 16);
          final duration = version == 1
              ? bd.getUint64(j + 28)
              : bd.getUint32(j + 20);
          if (timescale > 0) durationMs = (duration * 1000 / timescale).round();
        }
        return AudioMeta(
          durationMs: durationMs,
          sampleRate: sampleRate,
          hasTrack: true,
        );
      }
      pos += boxSize;
    }
    return null;
  } finally {
    await raf.close();
  }
}

/// 一首歌的内嵌封面。
///
/// 单独一个类型、而不是塞进 [AudioMeta]：封面是几十 KB 到几 MB 的二进制，
/// 放进索引 JSON 会把 20 万条的索引撑成几百 MB，而且扫描期每首都要读整文件。
/// 需要的时候按需取一次，结果落在 `.covers/` 里，之后就是纯文件读取。
class AudioCover {
  const AudioCover(this.bytes, this.mime);
  final Uint8List bytes;
  final String mime;
}

/// 取一首歌的内嵌封面。没有标签图、格式不支持、文件坏了都返回 null。
///
/// 优先正面封面（`coverFront`），没有就退第一个图（很多 mp3 只写了 APIC 不写 type）。
/// 调用方负责放到 isolate 里跑：`readMetadata(getImage: true)` 会把整个文件读进内存。
AudioCover? probeCoverSync(String path, {int? size}) {
  final ext = path.contains('.') ? path.split('.').last.toLowerCase() : '';
  if (!kAudioExts.contains(ext)) return null;
  // 内嵌图优先；没有内嵌图（或文件大到不解析标签）时退同目录封面图
  // （cover/folder/front/album.*）——很多整专下载只有目录图，此前一律
  // 回「没有封面」，文件视图与影幕左边就永远是占位（2026-12-28）。
  AudioCover? embedded;
  if (size == null || size <= kAudioMaxBytes) {
    embedded = _embeddedCover(path);
  }
  return embedded ?? _folderCover(path);
}

AudioCover? _embeddedCover(String path) {
  try {
    final m = readMetadata(File(path), getImage: true);
    if (m.pictures.isEmpty) return null;
    Picture? front;
    for (final p in m.pictures) {
      if (p.pictureType == PictureType.coverFront) {
        front = p;
        break;
      }
    }
    front ??= m.pictures.first;
    if (front.bytes.isEmpty) return null;
    final mime = front.mimetype.trim().isEmpty
        ? 'image/jpeg'
        : front.mimetype.trim().toLowerCase();
    return AudioCover(front.bytes, mime);
  } catch (_) {
    return null;
  }
}

/// 同目录封面图兜底：cover/folder/front/album + 常见图片扩展名，
/// 大小写不敏感（Windows 目录里 Cover.JPG 很常见）。上限 8MB，
/// 超了不读——封面不该把几十 MB 的原图塞进响应。
AudioCover? _folderCover(String path) {
  try {
    final dir = File(path).parent;
    if (!dir.existsSync()) return null;
    const names = {'cover', 'folder', 'front', 'album', 'albumart'};
    const exts = {
      'jpg': 'image/jpeg',
      'jpeg': 'image/jpeg',
      'png': 'image/png',
      'webp': 'image/webp',
    };
    File? best;
    String? bestMime;
    for (final e in dir.listSync()) {
      if (e is! File) continue;
      final base = e.path.split(Platform.pathSeparator).last;
      final dot = base.lastIndexOf('.');
      if (dot <= 0) continue;
      final stem = base.substring(0, dot).toLowerCase();
      final ext = base.substring(dot + 1).toLowerCase();
      if (!names.contains(stem) || !exts.containsKey(ext)) continue;
      final len = e.lengthSync();
      if (len <= 0 || len > 8 * 1024 * 1024) continue;
      // cover 优先于 folder/front/album。
      if (best == null || stem == 'cover') {
        best = e;
        bestMime = exts[ext];
        if (stem == 'cover') break;
      }
    }
    if (best == null) return null;
    final bytes = best.readAsBytesSync();
    if (bytes.isEmpty) return null;
    return AudioCover(bytes, bestMime ?? 'image/jpeg');
  } catch (_) {
    return null;
  }
}

String? _clean(String? s) {
  if (s == null) return null;
  final t = s.trim();
  if (t.isEmpty) return null;
  // 标签里的换行会把索引 JSON 撑成多行日志，也会污染搜索高亮。
  return t
      .replaceAll(RegExp(r'\s+'), ' ')
      .substring(0, math.min(120, t.replaceAll(RegExp(r'\s+'), ' ').length));
}

class _WavInfo {
  const _WavInfo({
    this.durationMs,
    this.sampleRate,
    this.channels,
    this.loudness,
    this.wave,
    this.peaks,
    this.bitrateKbps,
  });
  final int? bitrateKbps;
  final int? durationMs;
  final int? sampleRate;
  final int? channels;
  final int? loudness;
  final String? wave;
  final List<double>? peaks;
}

/// 手解 WAV：RIFF 结构简单到不值得引依赖，而 PCM 恰好是唯一
/// 能「真的听懂一点」的部分（响度、包络、是否几乎静音）。
Future<_WavInfo?> _probeWavPcm(
  String path, {
  int segs = 32,
  int perSeg = 512,
}) async {
  RandomAccessFile? raf;
  try {
    raf = await File(path).open();
    final head = await raf.read(12);
    if (head.length < 12) return null;
    final riff = String.fromCharCodes(head.sublist(0, 4));
    final wave = String.fromCharCodes(head.sublist(8, 12));
    if (riff != 'RIFF' || wave != 'WAVE') return null;

    int? fmtTag, channels, sampleRate, bits, blockAlign;
    int? dataOffset, dataLength;
    var at = 12;
    final len = await raf.length();
    while (at + 8 <= len) {
      await raf.setPosition(at);
      final hdr = await raf.read(8);
      if (hdr.length < 8) break;
      final id = String.fromCharCodes(hdr.sublist(0, 4));
      final size = hdr[4] | (hdr[5] << 8) | (hdr[6] << 16) | (hdr[7] << 24);
      if (id == 'fmt ') {
        final f = await raf.read(math.min(size, 40));
        if (f.length < 16) return null;
        fmtTag = f[0] | (f[1] << 8);
        channels = f[2] | (f[3] << 8);
        sampleRate = f[4] | (f[5] << 8) | (f[6] << 16) | (f[7] << 24);
        blockAlign = f[12] | (f[13] << 8);
        bits = f[14] | (f[15] << 8);
      } else if (id == 'data') {
        dataOffset = at + 8;
        dataLength = math.min(size, len - dataOffset);
        // data 之后可能还有 LIST 等块，但拿包络不需要继续往下看。
        if (fmtTag != null) break;
      }
      at += 8 + size + (size.isOdd ? 1 : 0);
    }
    if (fmtTag == null ||
        channels == null ||
        sampleRate == null ||
        dataOffset == null ||
        dataLength == null) {
      return null;
    }
    // 提成不可空的局部量：Dart 的流程分析不认 `== null` 之后的跨语句提升，
    // 后面每一处都得再补 `!`，不如在这里一次性拿干净。
    final fmt = fmtTag;
    final ch = channels;
    final sr = sampleRate;
    final dataAt = dataOffset;
    final dataLen = dataLength;
    final bitDepth = bits ?? 0;
    // 只认 PCM（1）与 IEEE float（3）；其他（ADPCM 等）跳过响度计算。
    final pcmOk =
        (fmt == 1 || fmt == 3) &&
        (bitDepth == 8 || bitDepth == 16 || bitDepth == 24 || bitDepth == 32);
    final bytesPerSample = bitDepth ~/ 8;
    final frameBytes = (blockAlign != null && blockAlign > 0)
        ? blockAlign
        : bytesPerSample * ch;
    final frames = frameBytes > 0 ? dataLen ~/ frameBytes : 0;
    final durationMs = sr > 0 ? (frames * 1000 / sr).round() : null;
    if (!pcmOk || frames == 0) {
      return _WavInfo(durationMs: durationMs, sampleRate: sr, channels: ch);
    }

    // 采样点很多（一小时的立体声 44.1k 就是 3 亿个），不做全量扫描：
    // 每段等距抽样取峰。索引期 32 段×512 帧；影幕高密解析 1024 段×2048 帧，
    // 段内读数封顶，段越长越只读中段，避免大文件全量读。
    final peaks = List<int>.filled(segs, 0);
    final peaks01 = List<double>.filled(segs, 0);
    var sumSq = 0.0;
    var count = 0;
    for (var s = 0; s < segs; s++) {
      final segFrames = frames ~/ segs;
      var startFrame = (frames * s / segs).floor();
      // 段比抽样窗长时读段中部，峰值不偏向段首。
      if (segFrames > perSeg) startFrame += (segFrames - perSeg) ~/ 2;
      final byteAt = dataAt + startFrame * frameBytes;
      // 一段只做一次 seek + 一次 read。之前是「每个采样点都 seek+read」，
      // 32×512 次系统调用让一个 5 秒的 wav 走了 1.4 秒；改成整段读完后
      // 在内存里拆，同一个文件降到十几毫秒。
      final want = math.min(perSeg * frameBytes, dataAt + dataLen - byteAt);
      if (want <= 0) break;
      await raf.setPosition(byteAt);
      final block = await raf.read(want);
      var peak = 0.0;
      for (var k = 0; k + bytesPerSample <= block.length; k += frameBytes) {
        final v = _sample(block.sublist(k, k + bytesPerSample), bitDepth, fmt);
        final a = v.abs();
        if (a > peak) peak = a;
        sumSq += v * v;
        count++;
      }
      peaks[s] = (peak * 15).round().clamp(0, 15);
      peaks01[s] = peak.clamp(0.0, 1.0);
    }
    final rms = count > 0 ? math.sqrt(sumSq / count) : 0.0;
    final dbfs = rms <= 0.000001 ? -100.0 : 20 * (math.log(rms) / math.ln10);
    final loudness = ((dbfs + 60) / 60 * 100).round().clamp(0, 100);
    return _WavInfo(
      durationMs: durationMs,
      sampleRate: sampleRate,
      channels: channels,
      loudness: loudness,
      wave: peaks.map((e) => e.toRadixString(16)).join(),
      peaks: peaks01,
    );
  } catch (_) {
    return null;
  } finally {
    await raf?.close();
  }
}

/// 把一帧的单声道样本归一化到 -1..1。
double _sample(Uint8List b, int bits, int fmtTag) {
  switch (bits) {
    case 8:
      return (b[0] - 128) / 128.0; // WAV 的 8bit 是无符号
    case 16:
      final v = (b[1] << 8) | b[0];
      return ((v ^ 0x8000) - 0x8000) / 32768.0;
    case 24:
      var v = b[0] | (b[1] << 8) | (b[2] << 16);
      if (v & 0x800000 != 0) v -= 0x1000000;
      return v / 8388608.0;
    case 32:
      if (fmtTag == 3) {
        final f = Float32List.view(Uint8List.fromList(b).buffer)[0];
        return f.isFinite ? f.clamp(-1.0, 1.0) : 0.0;
      }
      final v = b[0] | (b[1] << 8) | (b[2] << 16) | (b[3] << 24);
      return v / 2147483648.0;
    default:
      return 0.0;
  }
}

/// 手解 AIFF/AIFC PCM（2027-01-01）：FORM/COMM/SSND 大端结构，
/// 采样率是 80 位扩展浮点。支持 NONE（大端有符号）、sowt（小端）、
/// fl32/fl64（大端浮点）；压缩型（ima4 等）只报时长/采样率，不冒充波形。
Future<_WavInfo?> _probeAiffPcm(
  String path, {
  int segs = 32,
  int perSeg = 512,
}) async {
  RandomAccessFile? raf;
  try {
    raf = await File(path).open();
    final len = await raf.length();
    final head = await raf.read(12);
    if (head.length < 12) return null;
    if (String.fromCharCodes(head.sublist(0, 4)) != 'FORM') return null;
    final form = String.fromCharCodes(head.sublist(8, 12));
    if (form != 'AIFF' && form != 'AIFC') return null;
    int? channels, frames, bits, sampleRate;
    var compression = 'NONE';
    int? dataOffset, dataLength;
    var at = 12;
    while (at + 8 <= len) {
      await raf.setPosition(at);
      final hdr = await raf.read(8);
      if (hdr.length < 8) break;
      final id = String.fromCharCodes(hdr.sublist(0, 4));
      final size = ByteData.sublistView(hdr).getUint32(4);
      if (id == 'COMM') {
        final c = await raf.read(math.min(size, 64));
        if (c.length < 18) return null;
        final bd = ByteData.sublistView(c);
        channels = bd.getInt16(0);
        frames = bd.getUint32(2);
        bits = bd.getInt16(6);
        sampleRate = _extended80(c.sublist(8, 18)).round();
        if (form == 'AIFC' && c.length >= 22) {
          compression = String.fromCharCodes(c.sublist(18, 22));
        }
      } else if (id == 'SSND') {
        final c = await raf.read(8);
        if (c.length < 8) return null;
        final offset = ByteData.sublistView(c).getUint32(0);
        dataOffset = at + 8 + 8 + offset;
        dataLength = math.min(size - 8 - offset, len - dataOffset);
        if (channels != null) break;
      }
      at += 8 + size + (size.isOdd ? 1 : 0);
    }
    if (channels == null ||
        frames == null ||
        bits == null ||
        sampleRate == null ||
        dataOffset == null ||
        dataLength == null) {
      return null;
    }
    final ch = channels, sr = sampleRate, bitDepth = bits;
    final dataAt = dataOffset, dataLen = dataLength;
    final durationMs = sr > 0 ? (frames * 1000 / sr).round() : null;
    final bitrate = (sr * bitDepth * ch / 1000).round();
    final bytesPerSample = (bitDepth + 7) ~/ 8;
    final frameBytes = bytesPerSample * ch;
    final totalFrames = frameBytes > 0
        ? math.min(frames, dataLen ~/ frameBytes)
        : 0;
    final pcmOk =
        const {'NONE', 'sowt', 'fl32', 'fl64'}.contains(compression) &&
        (bitDepth == 8 ||
            bitDepth == 16 ||
            bitDepth == 24 ||
            bitDepth == 32 ||
            bitDepth == 64);
    if (!pcmOk || totalFrames == 0) {
      return _WavInfo(
        durationMs: durationMs,
        sampleRate: sr,
        channels: ch,
        bitrateKbps: bitrate,
      );
    }
    final peaks = List<int>.filled(segs, 0);
    final peaks01 = List<double>.filled(segs, 0);
    var sumSq = 0.0;
    var count = 0;
    for (var s = 0; s < segs; s++) {
      final segFrames = totalFrames ~/ segs;
      var startFrame = (totalFrames * s / segs).floor();
      if (segFrames > perSeg) startFrame += (segFrames - perSeg) ~/ 2;
      final byteAt = dataAt + startFrame * frameBytes;
      final want = math.min(perSeg * frameBytes, dataAt + dataLen - byteAt);
      if (want <= 0) break;
      await raf.setPosition(byteAt);
      final block = await raf.read(want);
      var peak = 0.0;
      for (var k = 0; k + bytesPerSample <= block.length; k += frameBytes) {
        final v = _sampleAiff(
          block.sublist(k, k + bytesPerSample),
          bitDepth,
          compression,
        );
        final a = v.abs();
        if (a > peak) peak = a;
        sumSq += v * v;
        count++;
      }
      peaks[s] = (peak * 15).round().clamp(0, 15);
      peaks01[s] = peak.clamp(0.0, 1.0);
    }
    final rms = count > 0 ? math.sqrt(sumSq / count) : 0.0;
    final dbfs = rms <= 0.000001 ? -100.0 : 20 * (math.log(rms) / math.ln10);
    final loudness = ((dbfs + 60) / 60 * 100).round().clamp(0, 100);
    return _WavInfo(
      durationMs: durationMs,
      sampleRate: sr,
      channels: ch,
      loudness: loudness,
      wave: peaks.map((e) => e.toRadixString(16)).join(),
      peaks: peaks01,
      bitrateKbps: bitrate,
    );
  } catch (_) {
    return null;
  } finally {
    await raf?.close();
  }
}

/// 80 位 IEEE 扩展浮点（AIFF 采样率）。
double _extended80(Uint8List b) {
  final bd = ByteData.sublistView(b);
  final sign = (b[0] & 0x80) != 0 ? -1.0 : 1.0;
  final exp = bd.getUint16(0) & 0x7FFF;
  if (exp == 0) return 0;
  var mantissa = 0.0;
  for (var i = 0; i < 8; i++) {
    mantissa = mantissa * 256 + b[2 + i];
  }
  return sign * mantissa / math.pow(2, 63) * math.pow(2, exp - 16383);
}

double _sampleAiff(Uint8List b, int bits, String compression) {
  if (compression == 'fl32') {
    final f = ByteData.sublistView(b).getFloat32(0);
    return f.isFinite ? f.clamp(-1.0, 1.0) : 0.0;
  }
  if (compression == 'fl64') {
    final f = ByteData.sublistView(b).getFloat64(0);
    return f.isFinite ? f.clamp(-1.0, 1.0) : 0.0;
  }
  final little = compression == 'sowt';
  int byteAt(int i) => little ? b[b.length - 1 - i] : b[i];
  var v = 0;
  for (var i = 0; i < b.length; i++) {
    v = (v << 8) | byteAt(i);
  }
  final signBit = 1 << (bits - 1);
  if (v & signBit != 0) v -= 1 << bits;
  return v / signBit;
}

/// 影幕高密波形（2026-12-28 业主定）：打开影幕即解析，段数远高于索引期
/// 32 段包络。WAV 直接解 PCM；其它格式借本机 ffmpeg 解码（不内置解码器，
/// 与网页截图借本机浏览器同一口径），没装 ffmpeg 返回 null，影幕退回
/// 索引包络。调用方放 isolate / 服务进程跑，不卡应用主线程。
Future<List<double>?> probeWavePeaks(String path, {int segs = 1024}) async {
  final ext = path.contains('.') ? path.split('.').last.toLowerCase() : '';
  if (ext == 'wav' || ext == 'aiff' || ext == 'aif') {
    final info = ext == 'wav'
        ? await _probeWavPcm(path, segs: segs, perSeg: 2048)
        : await _probeAiffPcm(path, segs: segs, perSeg: 2048);
    return info?.peaks;
  }
  if (!kAudioExts.contains(ext) && !kVideoAudioExts.contains(ext)) return null;
  return _ffmpegPeaks(path, segs);
}

String? _ffmpegExeCache;
bool _ffmpegLookedUp = false;

Future<String?> _ffmpegExe() async {
  if (_ffmpegLookedUp) return _ffmpegExeCache;
  _ffmpegLookedUp = true;
  final candidates = <String>[
    'ffmpeg',
    if (Platform.isWindows) ...[
      r'C:\ffmpeg\bin\ffmpeg.exe',
      r'C:\Program Files\ffmpeg\bin\ffmpeg.exe',
    ],
    if (Platform.isMacOS) ...[
      '/opt/homebrew/bin/ffmpeg',
      '/usr/local/bin/ffmpeg',
    ],
    if (Platform.isLinux) '/usr/bin/ffmpeg',
  ];
  for (final c in candidates) {
    try {
      final r = await Process.run(c, [
        '-version',
      ]).timeout(const Duration(seconds: 5));
      if (r.exitCode == 0) return _ffmpegExeCache = c;
    } catch (_) {}
  }
  return null;
}

/// ffmpeg 解成单声道 16k f32 流，按 0.02 秒一窗取峰再重采样到 segs。
/// 流式处理，内存只留窗峰值序列；60 秒超时杀进程，坏文件不挂死服务。
Future<List<double>?> _ffmpegPeaks(String path, int segs) async {
  final exe = await _ffmpegExe();
  if (exe == null) return null;
  Process? proc;
  try {
    proc = await Process.start(exe, [
      '-v',
      'error',
      '-i',
      path,
      '-map',
      '0:a:0',
      '-ac',
      '1',
      '-ar',
      '16000',
      '-f',
      'f32le',
      '-',
    ]);
    final windows = <double>[];
    var carry = Uint8List(0);
    var winPeak = 0.0;
    var winCount = 0;
    const winSamples = 320; // 0.02s @16k，窗太粗细段只是拉伸
    final done = proc.stdout.listen((chunk) {
      final buf = carry.isEmpty
          ? chunk
          : (BytesBuilder()
                  ..add(carry)
                  ..add(chunk))
                .takeBytes();
      final usable = buf.length - (buf.length % 4);
      final bd = ByteData.sublistView(Uint8List.fromList(buf), 0, usable);
      for (var i = 0; i < usable; i += 4) {
        final v = bd.getFloat32(i, Endian.little).abs();
        if (v.isFinite && v > winPeak) winPeak = v;
        if (++winCount >= winSamples) {
          windows.add(winPeak.clamp(0.0, 1.0));
          winPeak = 0;
          winCount = 0;
        }
      }
      carry = Uint8List.fromList(buf.sublist(usable));
    }).asFuture<void>();
    proc.stderr.drain<void>().ignore();
    final code = await proc.exitCode.timeout(
      const Duration(seconds: 60),
      onTimeout: () {
        proc?.kill();
        return -1;
      },
    );
    await done.timeout(const Duration(seconds: 5), onTimeout: () {});
    if (winCount > 0) windows.add(winPeak.clamp(0.0, 1.0));
    if (code != 0 || windows.isEmpty) return null;
    // 峰值保持重采样到 segs：瞬态不被平均抹掉。
    return List<double>.generate(segs, (i) {
      final a = (i * windows.length / segs).floor();
      final b = math.max(a + 1, ((i + 1) * windows.length / segs).ceil());
      var m = 0.0;
      for (var j = a; j < b && j < windows.length; j++) {
        if (windows[j] > m) m = windows[j];
      }
      return m;
    });
  } catch (_) {
    proc?.kill();
    return null;
  }
}
