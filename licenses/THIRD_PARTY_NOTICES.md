# Third-party notices / 第三方组件声明

Mediary 本体采用 PolyForm Noncommercial License 1.0.0（见仓库根 `LICENSE`）。
随包分发的第三方库各自按其协议授权，不受 Mediary 协议覆盖；
其中 LGPL 组件以独立动态库形式分发，用户可自行替换为 ABI 兼容的自编版本，
Mediary 的非商业限制不适用于这些库本身。

## libmpv / FFmpeg（播放引擎，LGPL）

- Windows：`libmpv-2.dll`，来自 media-kit 的
  [libmpv-win32-video-build](https://github.com/media-kit/libmpv-win32-video-build)
  release `2023-09-24`，归档 `mpv-dev-x86_64-20230924-git-652a1dd.7z`
  （MD5 `a832ef24b3a6ff97cd2560b5b9d04cd8`，由
  `media_kit_libs_windows_video` 1.0.11 的 CMake 在构建时下载校验）。
  内容为 mpv v0.36.0-403-g652a1dd907 与 FFmpeg n6.0。
- 构建配置（构建仓库 `packages/mpv.cmake` / `packages/ffmpeg.cmake`）：
  mpv 以 `-Dgpl=false` 构建（LGPL-2.1-or-later）；
  FFmpeg 以 `--disable-gpl --disable-nonfree --enable-version3` 构建
  （LGPL-3.0-or-later）。该 DLL 作为整体按 LGPL-3.0-or-later 分发，
  协议全文见同目录 `LGPL-3.0.txt`、`LGPL-2.1.txt` 与 `GPL-3.0.txt`
  （LGPL-3.0 是 GPL-3.0 的附加许可）。
- 对应源码与构建配方：上列构建仓库（配方与补丁）、
  [mpv](https://github.com/mpv-player/mpv) 提交 `652a1dd907`、
  [FFmpeg](https://github.com/FFmpeg/FFmpeg) n6.0。
  DLL 内静态链入的其余库（libass、libplacebo、dav1d、FriBidi、
  FreeType、HarfBuzz、Mbed TLS、libsoxr、uchardet 等）均为
  LGPL 或更宽松协议（ISC/MIT/BSD/Apache-2.0/zlib），清单见构建仓库。
- 替换权：`libmpv-2.dll` 与 `mediary.exe` 同目录、运行时动态加载，
  可替换为自行构建的 ABI 兼容版本，Mediary 不做完整性校验拦截。
- macOS：`Mpv.xcframework` 来自 media-kit 的
  [libmpv-darwin-build](https://github.com/media-kit/libmpv-darwin-build)
  v0.6.0，同为 LGPL 配置（mpv `-Dgpl=false`、FFmpeg 无 GPL 组件）。
- Linux：不随包分发 libmpv，运行时加载系统 `libmpv.so`，
  其协议与源码由发行版提供。

## 其它随包组件

- ExifTool（`windows/third_party/exiftool`）：Artistic License / GPL 双授权，
  协议文本随其目录分发（`exiftool_files/LICENSE`）。
- PDFium（`windows/third_party/pdfium`）：BSD-3-Clause 等，
  协议文本随其目录分发（`pdfium/LICENSES/`）。
- ANGLE（`libEGL.dll` / `libGLESv2.dll` 等）：BSD-3-Clause，
  来自 google/angle，经 media_kit 构建时下载。
- Dart/Flutter 依赖包：各包协议（多为 MIT/BSD）全文见随包
  `data/flutter_assets/NOTICES`（Flutter 构建自动生成）。
- Noto Sans SC 字体：SIL Open Font License 1.1。

## 说明

本文件是善意合规声明，不是法律意见。发现声明与实际随包文件不符，
请开 Issue 指正。
