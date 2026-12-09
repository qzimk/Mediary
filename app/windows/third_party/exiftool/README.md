# 随包 exiftool

Mediary 用它写文件元数据（EXIF / XMP / IPTC / ID3 / Vorbis）。

## 版本

- ExifTool **13.67**（官方 Windows 64 位包 `exiftool-13.67_64.zip`，取自
  SourceForge `exiftool/files`）。
- 目录内 `exiftool.exe` 由官方包里的 `exiftool(-k).exe` 改名而来：带 `-k` 的
  那个版本跑完会停下来等按键，命令行调用会永久挂住。

## 许可证

ExifTool 是 Phil Harvey 的作品，双许可：**Perl Artistic License** 或
**GNU GPL**。完整许可与第三方组件清单见：

- `exiftool_files/LICENSE`
- `exiftool_files/Licenses_Strawberry_Perl.zip`（Strawberry Perl 及其组件）

随包分发属于「原样转发未修改的二进制」，不改变其许可条款。

## 调用方式（重要）

**不要直接执行 `exiftool.exe`。** 它只是个 launcher，运行时动态加载
`exiftool_files\perl532.dll`；实测连续拉起 120 次里有 17–18 次报
`Failed to load Perl DLL "perl532.dll" code 126`，把工作目录固定到它旁边也
没有任何改善。

产品代码因此优先走这条等价命令：

```
exiftool_files\perl.exe exiftool_files\exiftool.pl <参数...>
```

同样连打 120 次，0 失败。见 `app/lib/src/meta/writer.dart` 里的
`ExifToolWriter._engineFor`：只要同级存在 `perl.exe` 与 `exiftool.pl` 就走 perl，
否则才退回 launcher 形态。