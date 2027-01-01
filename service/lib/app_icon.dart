// MED-IARY CONTRACT
// 职责：软件图标（缩略图生成规则第二档，2026-12-28 业主定）。
// 边界：保持服务接口向后兼容；重 I/O 与解码通过 isolate/批处理隔离。
// 红线：不得阻塞服务事件循环，不得因单个坏文件中断全库索引，不得改动用户原文件。
// 回归：dart analyze；dart test；改动接口时补对应协议/探针回归用例。
// END CONTRACT

/// 软件图标（缩略图生成规则第二档，2026-12-28 业主定）。
///
/// 文档 / 设计稿 / 工程文件取不到内嵌预览时，显示「能打开它的软件」的图标
/// （如 .psd 显示 Photoshop）。一种格式多个软件能打开时，识别本机装了哪个：
/// 1. 用户默认打开方式若是候选软件之一，用它（尊重用户选择）；
/// 2. 否则用候选表里优先级最高且本机已装的（.psd 装了 PS 就显示 PS，
///    哪怕默认关联是某个看图器）；
/// 3. 都没有，退回系统默认关联的 DefaultIcon；
/// 4. 再没有，退系统通用图标（SHGetFileInfo / hicolor generic），
///    保证每种格式至少有回退图标；仍取不到才返回 null，前端画类型字形。
///
/// Windows：注册表读 UserChoice / ProgID / App Paths，shell32 抽图标，
/// GDI 取像素，自己编码 PNG。Linux：mimeapps/xdg-mime 默认应用 + 候选
/// .desktop 识别已装，图标走当前主题继承链（hicolor 兜底），SVG 有
/// rsvg-convert/inkscape/ImageMagick 时栅格化。macOS：LaunchServices
/// 偏好读默认打开方式，扫描 /Applications 的 bundle id 识别已装，
/// .app 内 .icns 取最大 PNG 条目（Assets.car 不解析，退 icns/通用图标）。
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

class AppCandidate {
  const AppCandidate(this.id, this.name, this.exeNames, this.progIdHints);
  final String id;
  final String name;

  /// App Paths 注册表键名 / 可执行文件名，任一命中即视为已装。
  final List<String> exeNames;

  /// ProgID 里出现的特征串（小写），用来认「默认打开方式是不是它」。
  final List<String> progIdHints;
}

const _photoshop =
    AppCandidate('photoshop', 'Photoshop', ['Photoshop.exe'], ['photoshop']);
const _illustrator = AppCandidate(
    'illustrator', 'Illustrator', ['Illustrator.exe'], ['illustrator']);
const _affinityPhoto = AppCandidate('affinity-photo', 'Affinity Photo',
    ['Photo.exe'], ['affinity.photo', 'serif.photo']);
const _affinityDesigner = AppCandidate('affinity-designer', 'Affinity Designer',
    ['Designer.exe'], ['affinity.designer', 'serif.designer']);
const _affinityPublisher = AppCandidate(
    'affinity-publisher',
    'Affinity Publisher',
    ['Publisher.exe'],
    ['affinity.publisher', 'serif.publisher']);
const _gimp = AppCandidate('gimp', 'GIMP',
    ['gimp-3.exe', 'gimp-2.10.exe', 'gimp-2.8.exe', 'gimp.exe'], ['gimp']);
const _krita = AppCandidate('krita', 'Krita', ['krita.exe'], ['krita']);
const _inkscape =
    AppCandidate('inkscape', 'Inkscape', ['inkscape.exe'], ['inkscape']);
const _coreldraw = AppCandidate(
    'coreldraw', 'CorelDRAW', ['CorelDRW.exe'], ['coreldraw', 'corel']);
const _figma = AppCandidate('figma', 'Figma', ['Figma.exe'], ['figma']);
const _xd =
    AppCandidate('adobe-xd', 'Adobe XD', ['XD.exe'], ['adobe.xd', 'xd.']);
const _clipStudio = AppCandidate('clip-studio', 'CLIP STUDIO PAINT',
    ['CLIPStudioPaint.exe'], ['clipstudio']);
const _indesign =
    AppCandidate('indesign', 'InDesign', ['InDesign.exe'], ['indesign']);
const _sai =
    AppCandidate('sai', 'PaintTool SAI', ['sai2.exe', 'sai.exe'], ['sai']);
const _word = AppCandidate('word', 'Word', ['WINWORD.EXE'], ['word.document']);
const _excel = AppCandidate('excel', 'Excel', ['EXCEL.EXE'], ['excel.sheet']);
const _powerpoint = AppCandidate(
    'powerpoint', 'PowerPoint', ['POWERPNT.EXE'], ['powerpoint.show']);
const _wpsWriter =
    AppCandidate('wps-writer', 'WPS 文字', ['wps.exe'], ['wps.writer', 'kwps']);
const _wpsSheet =
    AppCandidate('wps-sheet', 'WPS 表格', ['et.exe'], ['wps.et', 'ket']);
const _wpsSlides =
    AppCandidate('wps-slides', 'WPS 演示', ['wpp.exe'], ['wps.wpp', 'kwpp']);
const _loWriter = AppCandidate('libreoffice-writer', 'LibreOffice Writer',
    ['swriter.exe', 'soffice.exe'], ['libreoffice.writer']);
const _loCalc = AppCandidate('libreoffice-calc', 'LibreOffice Calc',
    ['scalc.exe', 'soffice.exe'], ['libreoffice.calc']);
const _loImpress = AppCandidate('libreoffice-impress', 'LibreOffice Impress',
    ['simpress.exe', 'soffice.exe'], ['libreoffice.impress']);
const _calibre =
    AppCandidate('calibre', 'calibre', ['calibre.exe'], ['calibre']);
const _blender =
    AppCandidate('blender', 'Blender', ['blender.exe'], ['blender']);
const _sketchup =
    AppCandidate('sketchup', 'SketchUp', ['SketchUp.exe'], ['sketchup']);
const _max3ds = AppCandidate('3dsmax', '3ds Max', ['3dsmax.exe'], ['3dsmax']);
const _c4d =
    AppCandidate('c4d', 'Cinema 4D', ['Cinema 4D.exe'], ['cinema4d', 'c4d']);
const _maya = AppCandidate('maya', 'Maya', ['maya.exe'], ['maya']);
const _autocad = AppCandidate('autocad', 'AutoCAD', ['acad.exe'], ['autocad']);
const _bricscad =
    AppCandidate('bricscad', 'BricsCAD', ['bricscad.exe'], ['bricscad']);
const _premiere = AppCandidate(
    'premiere', 'Premiere Pro', ['Adobe Premiere Pro.exe'], ['premiere']);
const _afterEffects = AppCandidate(
    'after-effects', 'After Effects', ['AfterFX.exe'], ['aftereffects']);
const _resolve = AppCandidate(
    'davinci-resolve', 'DaVinci Resolve', ['Resolve.exe'], ['resolve']);
const _flStudio = AppCandidate(
    'fl-studio', 'FL Studio', ['FL64.exe', 'FL.exe'], ['flstudio']);
const _reaper = AppCandidate('reaper', 'REAPER', ['reaper.exe'], ['reaper']);
const _unity = AppCandidate('unity', 'Unity', ['Unity.exe'], ['unity']);
const _revit = AppCandidate('revit', 'Revit', ['Revit.exe'], ['revit']);
const _solidworks =
    AppCandidate('solidworks', 'SOLIDWORKS', ['SLDWORKS.exe'], ['solidworks']);
const _zbrush = AppCandidate('zbrush', 'ZBrush', ['ZBrush.exe'], ['zbrush']);
const _houdini =
    AppCandidate('houdini', 'Houdini', ['houdini.exe'], ['houdini']);
const _sevenZip = AppCandidate('7zip', '7-Zip', ['7zFM.exe'], ['7-zip']);
const _winrar = AppCandidate('winrar', 'WinRAR', ['WinRAR.exe'], ['winrar']);
const _bandizip =
    AppCandidate('bandizip', 'Bandizip', ['Bandizip.exe'], ['bandizip']);
const _edge = AppCandidate('edge', 'Microsoft Edge', ['msedge.exe'],
    ['msedge', 'edgehtml', 'microsoft-edge']);
const _chrome = AppCandidate(
    'chrome', 'Google Chrome', ['chrome.exe'], ['chromehtml', 'chrome']);
const _firefox =
    AppCandidate('firefox', 'Firefox', ['firefox.exe'], ['firefox']);
const _brave =
    AppCandidate('brave', 'Brave', ['brave.exe'], ['bravehtml', 'brave']);
const _arc = AppCandidate('arc', 'Arc', ['Arc.exe'], ['arc']);
const _opera = AppCandidate('opera', 'Opera', ['opera.exe'], ['opera']);
const _vivaldi =
    AppCandidate('vivaldi', 'Vivaldi', ['vivaldi.exe'], ['vivaldi']);
const _safari = AppCandidate('safari', 'Safari', ['Safari.exe'], ['safari']);
const _keynote =
    AppCandidate('keynote', 'Keynote', ['Keynote.exe'], ['keynote']);
const _pages = AppCandidate('pages', 'Pages', ['Pages.exe'], ['pages']);
const _numbers =
    AppCandidate('numbers', 'Numbers', ['Numbers.exe'], ['numbers']);
const _sketch = AppCandidate('sketch', 'Sketch', ['Sketch.exe'], ['sketch']);
// PDF 的业内标准/发明者是 Adobe Acrobat：装了取本机真图标，没装前端落内置 Acrobat 真图。
const _acrobat = AppCandidate('acrobat', 'Adobe Acrobat',
    ['Acrobat.exe', 'AcroRd32.exe'], ['acrobat', 'acroread']);
const _procreate =
    AppCandidate('procreate', 'Procreate', ['Procreate.exe'], ['procreate']);
const _vegas =
    AppCandidate('vegas', 'VEGAS Pro', ['vegas.exe'], ['vegas']);
const _kdenlive =
    AppCandidate('kdenlive', 'Kdenlive', ['kdenlive.exe'], ['kdenlive']);
const _finalCut = AppCandidate(
    'final-cut', 'Final Cut Pro', ['Final Cut Pro.exe'], ['finalcut']);
const _audition = AppCandidate(
    'audition', 'Adobe Audition', ['Adobe Audition.exe'], ['audition']);
const _ableton =
    AppCandidate('ableton', 'Ableton Live', ['Ableton Live.exe'], ['ableton']);
const _cubase = AppCandidate('cubase', 'Cubase', ['Cubase.exe'], ['cubase']);
const _proTools =
    AppCandidate('pro-tools', 'Pro Tools', ['ProTools.exe'], ['protools']);
const _garageBand = AppCandidate(
    'garageband', 'GarageBand', ['GarageBand.exe'], ['garageband']);
const _unreal =
    AppCandidate('unreal', 'Unreal Engine', ['UnrealEditor.exe'], ['unreal']);
const _microstation = AppCandidate(
    'microstation', 'MicroStation', ['microstation.exe'], ['microstation']);
const _archicad =
    AppCandidate('archicad', 'Archicad', ['ARCHICAD.exe'], ['archicad']);
const _rhino = AppCandidate('rhino', 'Rhino', ['Rhino.exe'], ['rhino']);
const _lightwave =
    AppCandidate('lightwave', 'LightWave', ['Layout.exe'], ['lightwave']);
const _fusion = AppCandidate(
    'fusion', 'Fusion', ['Fusion360.exe', 'Fusion.exe'], ['fusion360']);
const _photos = AppCandidate('photos', 'Microsoft Photos',
    ['Microsoft.Photos.exe', 'Photos.exe'], ['photos', 'photoviewer']);
const _fontview =
    AppCandidate('fontview', 'FontView', ['fontview.exe'], ['fontview']);
const _visio =
    AppCandidate('visio', 'Microsoft Visio', ['VISIO.EXE'], ['visio']);
const _xmind = AppCandidate('xmind', 'XMind', ['XMind.exe'], ['xmind']);
const _drawio =
    AppCandidate('drawio', 'draw.io', ['draw.io.exe'], ['drawio', 'jgraph']);
const _vscode = AppCandidate(
    'vscode', 'Visual Studio Code', ['Code.exe'], ['vscode', 'visualstudio.code']);

/// 候选 id → macOS bundle id（小写特征串，任一相等/包含即认）。
const Map<String, List<String>> kMacBundleIds = {
  'photoshop': ['com.adobe.photoshop'],
  'illustrator': ['com.adobe.illustrator'],
  'affinity-photo': ['com.seriflabs.affinityphoto'],
  'affinity-designer': ['com.seriflabs.affinitydesigner'],
  'affinity-publisher': ['com.seriflabs.affinitypublisher'],
  'gimp': ['org.gimp.gimp'],
  'krita': ['org.krita.krita'],
  'inkscape': ['org.inkscape.inkscape'],
  'figma': ['com.figma.desktop'],
  'adobe-xd': ['com.adobe.xd'],
  'clip-studio': ['jp.co.celsys.clipstudiopaint'],
  'indesign': ['com.adobe.indesign'],
  'word': ['com.microsoft.word'],
  'excel': ['com.microsoft.excel'],
  'powerpoint': ['com.microsoft.powerpoint'],
  'libreoffice-writer': ['org.libreoffice.script'],
  'libreoffice-calc': ['org.libreoffice.script'],
  'libreoffice-impress': ['org.libreoffice.script'],
  'calibre': ['net.kovidgoyal.calibre'],
  'blender': ['org.blenderfoundation.blender'],
  'sketchup': ['com.sketchup.sketchup'],
  'c4d': ['com.maxon.cinema4d'],
  'maya': ['com.autodesk.maya'],
  'autocad': ['com.autodesk.autocad'],
  'premiere': ['com.adobe.premierepro'],
  'after-effects': ['com.adobe.aftereffects'],
  'davinci-resolve': ['com.blackmagic-design.davinciresolve'],
  'fl-studio': ['com.image-line.flstudio'],
  'reaper': ['com.cockos.reaper'],
  'unity': ['com.unity3d.unityeditor'],
  'zbrush': ['com.pixologic.zbrush'],
  'houdini': ['com.sidefx.houdini'],
  'edge': ['com.microsoft.edgemac'],
  'chrome': ['com.google.chrome'],
  'firefox': ['org.mozilla.firefox'],
  'brave': ['com.brave.browser'],
  'arc': ['company.thebrowser.browser'],
  'opera': ['com.operasoftware.opera'],
  'vivaldi': ['com.vivaldi.vivaldi'],
  'safari': ['com.apple.safari'],
  'keynote': ['com.apple.iwork.keynote'],
  'pages': ['com.apple.iwork.pages'],
  'numbers': ['com.apple.iwork.numbers'],
  'sketch': ['com.bohemiancoding.sketch3'],
  'acrobat': ['com.adobe.acrobat.pro', 'com.adobe.reader'],
  'procreate': ['com.savageinteractive.procreate'],
  'kdenlive': ['org.kde.kdenlive'],
  'final-cut': ['com.apple.finalcutpro'],
  'audition': ['com.adobe.audition'],
  'ableton': ['com.ableton.live'],
  'cubase': ['com.steinberg.cubase'],
  'pro-tools': ['com.avid.protools'],
  'garageband': ['com.apple.garageband'],
  'unreal': ['com.epicgames.unrealeditor'],
  'archicad': ['com.graphisoft.archicad'],
  'rhino': ['com.mcneel.rhinoceros'],
  'lightwave': ['com.newtek.lightwave'],
  'fusion': ['com.autodesk.fusion360'],
};

/// 候选 id → Linux .desktop id / Icon / Exec 特征串（小写）。
const Map<String, List<String>> kLinuxDesktopHints = {
  'gimp': ['gimp'],
  'krita': ['krita'],
  'inkscape': ['inkscape'],
  'figma': ['figma'],
  'libreoffice-writer': [
    'libreoffice-writer',
    'swriter',
    'libreoffice-startcenter'
  ],
  'libreoffice-calc': ['libreoffice-calc', 'scalc', 'libreoffice-startcenter'],
  'libreoffice-impress': [
    'libreoffice-impress',
    'simpress',
    'libreoffice-startcenter'
  ],
  'calibre': ['calibre'],
  'blender': ['blender'],
  'bricscad': ['bricscad'],
  'davinci-resolve': ['resolve', 'davinci'],
  'reaper': ['reaper'],
  'unity': ['unity'],
  'houdini': ['houdini'],
  '7zip': ['7z', 'p7zip', 'ark', 'file-roller'],
  'edge': ['microsoft-edge'],
  'chrome': ['google-chrome', 'chromium'],
  'firefox': ['firefox'],
  'brave': ['brave'],
  'opera': ['opera'],
  'vivaldi': ['vivaldi'],
  'photoshop': ['photoshop'],
  'illustrator': ['illustrator'],
  'acrobat': ['acrobat', 'acroread', 'evince', 'okular'],
  'kdenlive': ['kdenlive', 'org.kde.kdenlive'],
  'unreal': ['unreal'],
  'rhino': ['rhino'],
};

/// 网页文件候选 = 本机浏览器。默认浏览器由 http 的 UserChoice 决定，
/// 不看 .url/.webloc 自己的关联（那通常只是系统快捷方式类）。
const List<AppCandidate> kBrowserCandidates = [
  _edge,
  _chrome,
  _firefox,
  _brave,
  _arc,
  _opera,
  _vivaldi,
  _safari,
];

/// 扩展名 → 候选软件（优先级从高到低）。不在表里的格式直接走默认关联。
final Map<String, List<AppCandidate>> kAppCandidates = {
  'pdf': [_acrobat],
  'psd': [_photoshop, _affinityPhoto, _gimp, _krita],
  'psb': [_photoshop, _affinityPhoto],
  'ai': [_illustrator, _affinityDesigner, _coreldraw, _inkscape],
  'eps': [_illustrator, _affinityDesigner, _coreldraw, _inkscape],
  'fig': [_figma],
  'xd': [_xd],
  'kra': [_krita],
  'clip': [_clipStudio],
  'afdesign': [_affinityDesigner],
  'afphoto': [_affinityPhoto],
  'afpub': [_affinityPublisher],
  'indd': [_indesign, _affinityPublisher],
  'idml': [_indesign, _affinityPublisher],
  'cdr': [_coreldraw, _affinityDesigner],
  'xcf': [_gimp, _krita],
  'sai': [_sai],
  'sai2': [_sai],
  'sketch': [_sketch],
  'procreate': [_procreate],
  'fh': [_illustrator],
  'docx': [_word, _wpsWriter, _loWriter, _pages],
  'doc': [_word, _wpsWriter, _loWriter, _pages],
  'pages': [_pages, _word, _loWriter],
  'rtf': [_word, _wpsWriter, _loWriter, _pages],
  'odt': [_loWriter, _word, _wpsWriter, _pages],
  'xlsx': [_excel, _wpsSheet, _loCalc, _numbers],
  'xls': [_excel, _wpsSheet, _loCalc, _numbers],
  'numbers': [_numbers, _excel, _loCalc],
  'ods': [_loCalc, _excel, _wpsSheet, _numbers],
  'pptx': [_powerpoint, _wpsSlides, _loImpress, _keynote],
  'ppt': [_powerpoint, _wpsSlides, _loImpress, _keynote],
  'ppsx': [_powerpoint, _wpsSlides, _loImpress, _keynote],
  'pps': [_powerpoint, _wpsSlides, _loImpress, _keynote],
  'odp': [_loImpress, _powerpoint, _wpsSlides, _keynote],
  'key': [_keynote, _powerpoint, _loImpress],
  'epub': [_calibre],
  'blend': [_blender],
  'blend1': [_blender],
  'skp': [_sketchup],
  'max': [_max3ds],
  'c4d': [_c4d],
  'ma': [_maya],
  'mb': [_maya],
  'dwg': [_autocad, _bricscad],
  'dxf': [_autocad, _bricscad],
  'dgn': [_microstation],
  'ifc': [_archicad, _revit],
  'prproj': [_premiere],
  'aep': [_afterEffects],
  'aepx': [_afterEffects],
  'mogrt': [_afterEffects, _premiere],
  'veg': [_vegas],
  'kdenlive': [_kdenlive],
  'fcpxml': [_finalCut],
  'drp': [_resolve],
  'flp': [_flStudio],
  'als': [_ableton],
  'rpp': [_reaper],
  'cpr': [_cubase],
  'sesx': [_audition],
  'ptx': [_proTools],
  'band': [_garageBand],
  'unitypackage': [_unity],
  'uasset': [_unreal],
  'umap': [_unreal],
  'rvt': [_revit],
  'rfa': [_revit],
  'sldprt': [_solidworks],
  'sldasm': [_solidworks],
  'prt': [_fusion, _solidworks],
  'stp': [_fusion, _solidworks],
  'step': [_fusion, _solidworks],
  'iges': [_fusion, _solidworks],
  'igs': [_fusion, _solidworks],
  'f3d': [_fusion],
  '3dm': [_rhino],
  'lwo': [_lightwave, _blender],
  'lws': [_lightwave],
  'x3d': [_blender],
  'wrl': [_blender],
  'abc': [_blender, _maya, _houdini],
  'vrm': [_blender],
  'gltf': [_blender],
  'glb': [_blender],
  'stl': [_blender],
  'ztl': [_zbrush],
  'zpr': [_zbrush],
  'hip': [_houdini],
  'hipnc': [_houdini],
  'fbx': [_blender, _max3ds, _maya],
  'obj': [_blender, _max3ds, _maya],
  'dae': [_blender, _max3ds, _maya],
  '3ds': [_max3ds, _blender],
  'ply': [_blender],
  'usd': [_blender],
  'usda': [_blender],
  'usdc': [_blender],
  'usdz': [_blender],
  'zip': [_sevenZip, _winrar, _bandizip],
  'rar': [_winrar, _sevenZip, _bandizip],
  '7z': [_sevenZip, _winrar, _bandizip],
  'html': kBrowserCandidates,
  'htm': kBrowserCandidates,
  'url': kBrowserCandidates,
  'webloc': kBrowserCandidates,
  // 图片拿不到缩略图才应用图标顶上。音频波形/封面、视频帧缩略图、
  // 文本透视同地位，不许落应用图标（2026-12-29 业主定）：音视频与
  // log/txt/md 等文本扩展名不进候选表，问了也回 null。
  // 位图全格式（2027-01-01）：解不了落照片/GIMP 真图标。
  for (final e in ['jpg', 'jpeg', 'jpe', 'png', 'gif', 'webp', 'bmp', 'tif', 'tiff', 'avif', 'heic', 'ico', 'jfif', 'pjpeg', 'pjp', 'jfi', 'apng', 'cur', 'ani', 'dib', 'heif', 'heics', 'heifs', 'hif', 'avifs', 'jxl', 'jp2', 'j2k', 'jpf', 'jpx', 'jpm', 'j2c', 'jpc', 'tga', 'icb', 'vda', 'pcx', 'pnm', 'pbm', 'pgm', 'ppm', 'pam', 'pfm', 'exr', 'hdr', 'rgbe', 'qoi', 'dds', 'ktx', 'ktx2', 'xbm', 'xpm', 'mpo', 'wbmp', 'jxr', 'hdp', 'wdp', 'jng', 'mng', 'fpx', 'pcd', 'pict', 'pct', 'ras', 'sun', 'sgi', 'rgb', 'rgba', 'bw', 'int', 'inta', 'xwd', 'cin', 'dpx', 'fits', 'fit', 'fts', 'flif', 'bpg', 'miff', 'otb', 'sct', 'vtf', 'astc', 'pvr', 'basis', 'iff', 'ilbm', 'lbm', 'koa', 'ora', 'icns', 'ecw', 'jls', 'cr2', 'cr3', 'crw', 'nef', 'nrw', 'arw', 'srf', 'sr2', 'dng', 'orf', 'rw2', 'raf', 'srw', 'pef', 'erf', 'kdc', 'dcr', 'mos', 'mrw', 'x3f', 'iiq', '3fr', 'fff', 'gpr', 'rwl', 'mef']) e: [_photos, _gimp],
  for (final e in ['svg', 'svgz', 'emf', 'wmf', 'emz', 'wmz', 'cgm', 'hpgl', 'plt', 'hgl', 'dia', 'odg', 'otg', 'fodg', 'sxd', 'ipe', 'drw', 'wpg', 'cmx']) e: [_inkscape, _illustrator],
  for (final e in ['vsd', 'vsdx', 'vss', 'vssx', 'vst', 'vstx', 'vdx', 'vsdm', 'vssm', 'vstm'])
    e: [_visio],
  'xmind': [_xmind],
  'drawio': [_drawio, _vscode],
  'dio': [_drawio, _vscode],
  for (final e in ['mmd', 'mermaid', 'puml', 'plantuml', 'pu', 'iuml', 'wsd', 'dot', 'gv', 'gml', 'graphml', 'gexf', 'excalidraw', 'excalidrawlib', 'tldraw', 'tldr', 'opml', 'mm'])
    e: [_vscode],
  'tar': [_sevenZip, _winrar],
  'gz': [_sevenZip, _winrar],
  for (final e in ['ttf', 'otf', 'woff', 'woff2']) e: [_fontview],
};

/// 选哪个软件的图标。纯逻辑，可测：[installed] 是已装候选 id 集合，
/// [defaultProgId] 是用户默认打开方式的 ProgID（可空）。
AppCandidate? chooseCandidate(List<AppCandidate> candidates,
    Set<String> installed, String? defaultProgId) {
  final prog = defaultProgId?.toLowerCase();
  if (prog != null && prog.isNotEmpty) {
    for (final c in candidates) {
      final hints = [
        ...c.progIdHints,
        ...(kMacBundleIds[c.id] ?? const []),
        ...(kLinuxDesktopHints[c.id] ?? const []),
      ];
      if (installed.contains(c.id) && hints.any((h) => prog.contains(h))) {
        return c;
      }
    }
  }
  for (final c in candidates) {
    if (installed.contains(c.id)) return c;
  }
  return null;
}

/// 取某扩展名的本机软件图标 PNG。取不到返回 null（前端落内置真图）。
/// 只接受扩展名，不接受路径——接口面越小越安全。
Uint8List? appIconPng(String ext) {
  final e = ext.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
  if (e.isEmpty || e.length > 12) return null;
  try {
    final got = Platform.isWindows
        ? _windowsAppIcon(e)
        : Platform.isLinux
            ? _linuxAppIcon(e)
            : Platform.isMacOS
                ? _macAppIcon(e)
                : null;
    if (got != null) return got;
  } catch (_) {}
  // 本机无对应软件：回 null，客户端落内置真应用图标（网上搜到的
  // 业内标准/发明该格式软件的真图，assets/app_icons/）。
  // 服务端不许自绘假图标（2026-12-28 业主纠正：品牌色+缩写不是
  // 应用图标）。
  return null;
}

/* ---------------- Windows ---------------- */

const _hkcr = 0x80000000;
const _hkcu = 0x80000001;
const _hklm = 0x80000002;

DynamicLibrary? _advapi32;
DynamicLibrary? _user32;
DynamicLibrary? _gdi32;
DynamicLibrary? _kernel32;
DynamicLibrary? _msvcrt;

Pointer<Uint16> _wide(String s, Pointer<Uint8> Function(int) malloc) {
  final p = malloc((s.length + 1) * 2).cast<Uint16>();
  for (var i = 0; i < s.length; i++) {
    p[i] = s.codeUnitAt(i);
  }
  p[s.length] = 0;
  return p;
}

String _readWide(Pointer<Uint16> p, int maxChars) {
  final units = <int>[];
  for (var i = 0; i < maxChars; i++) {
    final c = p[i];
    if (c == 0) break;
    units.add(c);
  }
  return String.fromCharCodes(units);
}

({Pointer<Uint8> Function(int) malloc, void Function(Pointer<Uint8>) free})
    _alloc() {
  final crt = _msvcrt ??= DynamicLibrary.open('msvcrt.dll');
  final malloc = crt.lookupFunction<Pointer<Uint8> Function(IntPtr),
      Pointer<Uint8> Function(int)>('malloc');
  final free = crt.lookupFunction<Void Function(Pointer<Uint8>),
      void Function(Pointer<Uint8>)>('free');
  return (malloc: malloc, free: free);
}

/// 读注册表字符串值；[value] 为 null 读默认值。
String? _regString(int hive, String subKey, String? value) {
  final adv = _advapi32 ??= DynamicLibrary.open('advapi32.dll');
  final regGetValue = adv.lookupFunction<
      Int32 Function(IntPtr, Pointer<Uint16>, Pointer<Uint16>, Uint32,
          Pointer<Uint32>, Pointer<Uint8>, Pointer<Uint32>),
      int Function(int, Pointer<Uint16>, Pointer<Uint16>, int, Pointer<Uint32>,
          Pointer<Uint8>, Pointer<Uint32>)>('RegGetValueW');
  final a = _alloc();
  final keyP = _wide(subKey, a.malloc);
  final valP = value == null ? nullptr.cast<Uint16>() : _wide(value, a.malloc);
  final sizeP = a.malloc(4).cast<Uint32>();
  try {
    sizeP.value = 0;
    // RRF_RT_ANY = 0xFFFF；先问大小再取数，避免截断长路径。
    var rc = regGetValue(hive, keyP, valP, 0xFFFF, nullptr, nullptr, sizeP);
    if (rc != 0 && rc != 234) return null; // 234 = ERROR_MORE_DATA
    var cap = sizeP.value;
    if (cap <= 0) cap = 1024;
    if (cap > 65536) return null;
    final buf = a.malloc(cap);
    try {
      sizeP.value = cap;
      rc = regGetValue(hive, keyP, valP, 0xFFFF, nullptr, buf, sizeP);
      if (rc != 0) return null;
      final s = _readWide(buf.cast<Uint16>(), cap ~/ 2).trim();
      return s.isEmpty ? null : s;
    } finally {
      a.free(buf);
    }
  } finally {
    a.free(keyP.cast());
    if (value != null) a.free(valP.cast());
    a.free(sizeP.cast());
  }
}

String _expandEnv(String s) {
  if (!s.contains('%')) return s;
  final kernel = _kernel32 ??= DynamicLibrary.open('kernel32.dll');
  final expand = kernel.lookupFunction<
      Uint32 Function(Pointer<Uint16>, Pointer<Uint16>, Uint32),
      int Function(
          Pointer<Uint16>, Pointer<Uint16>, int)>('ExpandEnvironmentStringsW');
  final a = _alloc();
  final src = _wide(s, a.malloc);
  final dst = a.malloc(4096 * 2).cast<Uint16>();
  try {
    final n = expand(src, dst, 4096);
    if (n <= 0 || n > 4096) return s;
    return _readWide(dst, 4096);
  } finally {
    a.free(src.cast());
    a.free(dst.cast());
  }
}

/// 解析 DefaultIcon 值：`C:\...\app.exe,0` / `"C:\...\app.dll",-123` / 纯路径。
({String path, int index})? parseIconSpec(String spec) {
  var s = spec.trim();
  if (s.isEmpty) return null;
  var index = 0;
  final comma = s.lastIndexOf(',');
  if (comma > 0) {
    final tail = s.substring(comma + 1).trim();
    final n = int.tryParse(tail);
    if (n != null) {
      index = n;
      s = s.substring(0, comma).trim();
    }
  }
  if (s.length >= 2 && s.startsWith('"') && s.endsWith('"')) {
    s = s.substring(1, s.length - 1);
  }
  if (s.isEmpty) return null;
  return (path: s, index: index);
}

/// 从 shell\open\command 里抠出 exe 路径。
String? exeFromCommand(String command) {
  final s = command.trim();
  if (s.isEmpty) return null;
  if (s.startsWith('"')) {
    final end = s.indexOf('"', 1);
    if (end > 1) return s.substring(1, end);
    return null;
  }
  final exeAt = s.toLowerCase().indexOf('.exe');
  if (exeAt > 0) return s.substring(0, exeAt + 4);
  return s.split(' ').first;
}

String? _appPathOf(String exeName) {
  for (final hive in [_hklm, _hkcu]) {
    final v = _regString(
        hive,
        'Software\\Microsoft\\Windows\\CurrentVersion\\App Paths\\$exeName',
        null);
    if (v != null) {
      final p = _expandEnv(v.replaceAll('"', ''));
      if (File(p).existsSync()) return p;
    }
  }
  return null;
}

Uint8List? _windowsAppIcon(String ext) {
  final candidates = kAppCandidates[ext] ?? const <AppCandidate>[];
  final isWeb = const {'html', 'htm', 'url', 'webloc'}.contains(ext);
  final defaultProgId = isWeb
      // 网页文件认默认浏览器（http 关联），不认快捷方式类本身。
      ? _regString(
          _hkcu,
          'Software\\Microsoft\\Windows\\Shell\\Associations\\UrlAssociations\\http\\UserChoice',
          'ProgId')
      : _regString(
              _hkcu,
              'Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\FileExts\\.$ext\\UserChoice',
              'ProgId') ??
          _regString(_hkcr, '.$ext', null);

  // 识别已装候选：App Paths 命中，或其 ProgID 已注册且 exe 在盘上。
  final installed = <String>{};
  final exeOf = <String, String>{};
  for (final c in candidates) {
    for (final exe in c.exeNames) {
      final p = _appPathOf(exe);
      if (p != null) {
        installed.add(c.id);
        exeOf[c.id] = p;
        break;
      }
    }
  }
  final chosen = chooseCandidate(candidates, installed, defaultProgId);
  if (chosen != null) {
    final png = _extractIconPng(exeOf[chosen.id]!, 0);
    if (png != null) return png;
  }
  // 退回默认关联的 DefaultIcon（ProgID 的，或扩展名类自己的）。
  for (final key in [
    if (defaultProgId != null) '$defaultProgId\\DefaultIcon',
    '.$ext\\DefaultIcon',
  ]) {
    final spec = _regString(_hkcr, key, null);
    if (spec == null) continue;
    final parsed = parseIconSpec(_expandEnv(spec));
    if (parsed == null) continue;
    final png = _extractIconPng(parsed.path, parsed.index);
    if (png != null) return png;
  }
  // 默认打开命令的 exe 图标。
  if (defaultProgId != null) {
    final cmd = _regString(_hkcr, '$defaultProgId\\shell\\open\\command', null);
    final exe = cmd == null ? null : exeFromCommand(_expandEnv(cmd));
    if (exe != null && File(exe).existsSync()) {
      final png = _extractIconPng(exe, 0);
      if (png != null) return png;
    }
  }
  // 兜底：系统给这个扩展名的关联/通用图标。保证每种格式至少有回退图标，
  // 不出现「什么都没有」。
  return candidates.isEmpty ? _shellFileIconPng(ext) : null; // 有标准软件则落内置默认图标
}

/// SHGetFileInfoW + USEFILEATTRIBUTES：不碰真实文件，按扩展名问系统图标。
Uint8List? _shellFileIconPng(String ext) {
  final shell = DynamicLibrary.open('shell32.dll');
  final user = _user32 ??= DynamicLibrary.open('user32.dll');
  final getFileInfo = shell.lookupFunction<
      IntPtr Function(Pointer<Uint16>, Uint32, Pointer<Uint8>, Uint32, Uint32),
      int Function(
          Pointer<Uint16>, int, Pointer<Uint8>, int, int)>('SHGetFileInfoW');
  final destroyIcon = user
      .lookupFunction<Int32 Function(IntPtr), int Function(int)>('DestroyIcon');
  final a = _alloc();
  final nameP = _wide('file.$ext', a.malloc);
  final info = a.malloc(696); // SHFILEINFOW (x64)
  try {
    for (var i = 0; i < 696; i++) {
      info[i] = 0;
    }
    // SHGFI_ICON | SHGFI_LARGEICON | SHGFI_USEFILEATTRIBUTES
    final rc = getFileInfo(nameP, 0x80, info, 696, 0x100 | 0x10);
    if (rc == 0) return null;
    final hicon =
        ByteData.sublistView(info.asTypedList(696)).getInt64(0, Endian.little);
    if (hicon == 0) return null;
    try {
      return _hiconToPng(hicon);
    } finally {
      destroyIcon(hicon);
    }
  } finally {
    a.free(nameP.cast());
    a.free(info);
  }
}

/// 从 exe/dll/ico 抽图标并编码 PNG。优先 256，其次 48/32。
Uint8List? _extractIconPng(String path, int index) {
  if (!File(path).existsSync()) return null;
  if (path.toLowerCase().endsWith('.ico')) {
    final fromIco = icoToPng(File(path).readAsBytesSync());
    if (fromIco != null) return fromIco;
  }
  final user = _user32 ??= DynamicLibrary.open('user32.dll');
  final extract = user.lookupFunction<
      Uint32 Function(Pointer<Uint16>, Int32, Int32, Int32, Pointer<IntPtr>,
          Pointer<Uint32>, Uint32, Uint32),
      int Function(Pointer<Uint16>, int, int, int, Pointer<IntPtr>,
          Pointer<Uint32>, int, int)>('PrivateExtractIconsW');
  final destroyIcon = user
      .lookupFunction<Int32 Function(IntPtr), int Function(int)>('DestroyIcon');
  final a = _alloc();
  final pathP = _wide(path, a.malloc);
  try {
    for (final size in [256, 128, 64, 48, 32]) {
      final hiconP = a.malloc(8).cast<IntPtr>();
      final idP = a.malloc(4).cast<Uint32>();
      try {
        hiconP.value = 0;
        final got = extract(pathP, index, size, size, hiconP, idP, 1, 0);
        final hicon = hiconP.value;
        if (got == 0 || hicon == 0) continue;
        try {
          final png = _hiconToPng(hicon);
          if (png != null) return png;
        } finally {
          destroyIcon(hicon);
        }
      } finally {
        a.free(hiconP.cast());
        a.free(idP.cast());
      }
    }
    return null;
  } finally {
    a.free(pathP.cast());
  }
}

Uint8List? _hiconToPng(int hicon) {
  final user = _user32 ??= DynamicLibrary.open('user32.dll');
  final gdi = _gdi32 ??= DynamicLibrary.open('gdi32.dll');
  final getIconInfo = user.lookupFunction<
      Int32 Function(IntPtr, Pointer<Uint8>),
      int Function(int, Pointer<Uint8>)>('GetIconInfo');
  final getObject = gdi.lookupFunction<
      Int32 Function(IntPtr, Int32, Pointer<Uint8>),
      int Function(int, int, Pointer<Uint8>)>('GetObjectW');
  final getDc =
      user.lookupFunction<IntPtr Function(IntPtr), int Function(int)>('GetDC');
  final releaseDc = user.lookupFunction<Int32 Function(IntPtr, IntPtr),
      int Function(int, int)>('ReleaseDC');
  final createDc =
      gdi.lookupFunction<IntPtr Function(IntPtr), int Function(int)>(
          'CreateCompatibleDC');
  final deleteDc =
      gdi.lookupFunction<Int32 Function(IntPtr), int Function(int)>('DeleteDC');
  final deleteObject =
      gdi.lookupFunction<Int32 Function(IntPtr), int Function(int)>(
          'DeleteObject');
  final getDibits = gdi.lookupFunction<
      Int32 Function(IntPtr, IntPtr, Uint32, Uint32, Pointer<Uint8>,
          Pointer<Uint8>, Uint32),
      int Function(int, int, int, int, Pointer<Uint8>, Pointer<Uint8>,
          int)>('GetDIBits');

  final a = _alloc();
  final info = a.malloc(32); // ICONINFO (x64)
  var hbmColor = 0;
  var hbmMask = 0;
  try {
    for (var i = 0; i < 32; i++) {
      info[i] = 0;
    }
    if (getIconInfo(hicon, info) == 0) return null;
    final bd = ByteData.sublistView(info.asTypedList(32));
    hbmMask = bd.getInt64(16, Endian.little);
    hbmColor = bd.getInt64(24, Endian.little);
    if (hbmColor == 0) return null;

    final bmp = a.malloc(32); // BITMAP (x64 24 字节，留余量)
    int w, h;
    try {
      if (getObject(hbmColor, 24, bmp) == 0) return null;
      final bb = ByteData.sublistView(bmp.asTypedList(32));
      w = bb.getInt32(4, Endian.little);
      h = bb.getInt32(8, Endian.little);
    } finally {
      a.free(bmp);
    }
    if (w <= 0 || h <= 0 || w > 1024 || h > 1024) return null;

    final bmi = a.malloc(40);
    final pixels = a.malloc(w * h * 4);
    final screenDc = getDc(0);
    final memDc = createDc(screenDc);
    try {
      final bb = ByteData.sublistView(bmi.asTypedList(40));
      bb.setUint32(0, 40, Endian.little);
      bb.setInt32(4, w, Endian.little);
      bb.setInt32(8, -h, Endian.little); // 自上而下
      bb.setUint16(12, 1, Endian.little);
      bb.setUint16(14, 32, Endian.little);
      bb.setUint32(16, 0, Endian.little); // BI_RGB
      final lines = getDibits(memDc, hbmColor, 0, h, pixels, bmi, 0);
      if (lines == 0) return null;
      final bgra = pixels.asTypedList(w * h * 4);
      // BGRA → RGBA；老式图标 alpha 全 0，按不透明处理。
      final rgba = Uint8List(w * h * 4);
      var anyAlpha = false;
      for (var i = 0; i < w * h; i++) {
        final s = i * 4;
        rgba[s] = bgra[s + 2];
        rgba[s + 1] = bgra[s + 1];
        rgba[s + 2] = bgra[s];
        rgba[s + 3] = bgra[s + 3];
        if (bgra[s + 3] != 0) anyAlpha = true;
      }
      if (!anyAlpha) {
        for (var i = 3; i < rgba.length; i += 4) {
          rgba[i] = 255;
        }
      }
      return encodePngRgba(rgba, w, h);
    } finally {
      if (memDc != 0) deleteDc(memDc);
      if (screenDc != 0) releaseDc(0, screenDc);
      a.free(bmi);
      a.free(pixels);
    }
  } finally {
    if (hbmColor != 0) deleteObject(hbmColor);
    if (hbmMask != 0) deleteObject(hbmMask);
    a.free(info);
  }
}

/* ---------------- ICO / PNG 纯逻辑 ---------------- */

/// .ico → PNG：优先最大的 PNG 条目；只有 BMP 条目时解 DIB 再编码。
Uint8List? icoToPng(Uint8List ico) {
  if (ico.length < 6) return null;
  final bd = ByteData.sublistView(ico);
  if (bd.getUint16(0, Endian.little) != 0) return null;
  if (bd.getUint16(2, Endian.little) != 1) return null;
  final count = bd.getUint16(4, Endian.little);
  Uint8List? bestPng;
  var bestArea = -1;
  ({int offset, int size, int area})? bestBmp;
  for (var i = 0; i < count; i++) {
    final e = 6 + i * 16;
    if (e + 16 > ico.length) break;
    final w = ico[e] == 0 ? 256 : ico[e];
    final h = ico[e + 1] == 0 ? 256 : ico[e + 1];
    final size = bd.getUint32(e + 8, Endian.little);
    final offset = bd.getUint32(e + 12, Endian.little);
    if (offset + size > ico.length || size <= 0) continue;
    final area = w * h;
    final isPng = size > 8 &&
        ico[offset] == 0x89 &&
        ico[offset + 1] == 0x50 &&
        ico[offset + 2] == 0x4E &&
        ico[offset + 3] == 0x47;
    if (isPng && area > bestArea) {
      bestArea = area;
      bestPng = ico.sublist(offset, offset + size);
    } else if (!isPng && (bestBmp == null || area > bestBmp.area)) {
      bestBmp = (offset: offset, size: size, area: area);
    }
  }
  if (bestPng != null) return bestPng;
  if (bestBmp == null) return null;
  return _icoBmpToPng(
      ico.sublist(bestBmp.offset, bestBmp.offset + bestBmp.size));
}

/// ICO 里的 BMP 条目是 BITMAPINFOHEADER + 像素 + AND 掩码，高度是双倍。
Uint8List? _icoBmpToPng(Uint8List dib) {
  if (dib.length < 40) return null;
  final bd = ByteData.sublistView(dib);
  final headerSize = bd.getUint32(0, Endian.little);
  if (headerSize < 40) return null;
  final w = bd.getInt32(4, Endian.little);
  final h2 = bd.getInt32(8, Endian.little);
  final bpp = bd.getUint16(14, Endian.little);
  if (w <= 0 || h2 <= 0 || bpp != 32) return null;
  final h = h2 ~/ 2;
  final pxAt = headerSize;
  if (pxAt + w * h * 4 > dib.length) return null;
  final rgba = Uint8List(w * h * 4);
  var anyAlpha = false;
  for (var y = 0; y < h; y++) {
    final srcRow = pxAt + (h - 1 - y) * w * 4;
    for (var x = 0; x < w; x++) {
      final s = srcRow + x * 4;
      final d = (y * w + x) * 4;
      rgba[d] = dib[s + 2];
      rgba[d + 1] = dib[s + 1];
      rgba[d + 2] = dib[s];
      rgba[d + 3] = dib[s + 3];
      if (dib[s + 3] != 0) anyAlpha = true;
    }
  }
  if (!anyAlpha) {
    // 用 AND 掩码补 alpha：掩码位 1 = 透明。
    final maskAt = pxAt + w * h * 4;
    final maskRow = ((w + 31) ~/ 32) * 4;
    for (var y = 0; y < h; y++) {
      final row = maskAt + (h - 1 - y) * maskRow;
      for (var x = 0; x < w; x++) {
        final byteAt = row + (x >> 3);
        final transparent =
            byteAt < dib.length && (dib[byteAt] >> (7 - (x & 7))) & 1 == 1;
        rgba[(y * w + x) * 4 + 3] = transparent ? 0 : 255;
      }
    }
  }
  return encodePngRgba(rgba, w, h);
}

final List<int> _crcTable = () {
  final table = List<int>.filled(256, 0);
  for (var n = 0; n < 256; n++) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
    }
    table[n] = c;
  }
  return table;
}();

int _crc32(List<int> data) {
  var c = 0xFFFFFFFF;
  for (final b in data) {
    c = _crcTable[(c ^ b) & 0xFF] ^ (c >> 8);
  }
  return c ^ 0xFFFFFFFF;
}

/// 最小 PNG 编码（RGBA8、无滤波、zlib 压缩）。
Uint8List encodePngRgba(Uint8List rgba, int w, int h) {
  final raw = Uint8List(h * (1 + w * 4));
  for (var y = 0; y < h; y++) {
    raw[y * (1 + w * 4)] = 0; // filter: none
    raw.setRange(y * (1 + w * 4) + 1, (y + 1) * (1 + w * 4),
        rgba.sublist(y * w * 4, (y + 1) * w * 4));
  }
  final idat = ZLibEncoder().convert(raw);
  final out = BytesBuilder();
  out.add([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  void chunk(String type, List<int> data) {
    final len = ByteData(4)..setUint32(0, data.length, Endian.big);
    out.add(len.buffer.asUint8List());
    final typeBytes = type.codeUnits;
    out.add(typeBytes);
    out.add(data);
    final crc = ByteData(4)
      ..setUint32(0, _crc32([...typeBytes, ...data]), Endian.big);
    out.add(crc.buffer.asUint8List());
  }

  final ihdr = ByteData(13)
    ..setUint32(0, w, Endian.big)
    ..setUint32(4, h, Endian.big)
    ..setUint8(8, 8) // bit depth
    ..setUint8(9, 6); // color type RGBA
  chunk('IHDR', ihdr.buffer.asUint8List());
  chunk('IDAT', idat);
  chunk('IEND', const []);
  return out.toBytes();
}

/* ---------------- Linux ---------------- */

const Map<String, String> _linuxMime = {
  'pdf': 'application/pdf',
  'psd': 'image/vnd.adobe.photoshop',
  'psb': 'image/vnd.adobe.photoshop',
  'ai': 'application/illustrator',
  'eps': 'application/postscript',
  'kra': 'application/x-krita',
  'xcf': 'image/x-xcf',
  'fig': 'application/octet-stream',
  'sketch': 'application/octet-stream',
  'docx':
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  'doc': 'application/msword',
  'xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  'xls': 'application/vnd.ms-excel',
  'pptx':
      'application/vnd.openxmlformats-officedocument.presentationml.presentation',
  'ppt': 'application/vnd.ms-powerpoint',
  'odt': 'application/vnd.oasis.opendocument.text',
  'ods': 'application/vnd.oasis.opendocument.spreadsheet',
  'odp': 'application/vnd.oasis.opendocument.presentation',
  'rtf': 'application/rtf',
  'epub': 'application/epub+zip',
  'blend': 'application/x-blender',
  'dwg': 'image/vnd.dwg',
  'dxf': 'image/vnd.dxf',
  'zip': 'application/zip',
  'rar': 'application/vnd.rar',
  '7z': 'application/x-7z-compressed',
  'html': 'text/html',
  'htm': 'text/html',
  'url': 'text/html',
  'webloc': 'text/html',
  'fbx': 'application/octet-stream',
  'obj': 'model/obj',
};

/// 解析 .desktop 内容（纯逻辑可测）：只取 [Desktop Entry] 段的键。
Map<String, String> parseDesktopEntry(String text) {
  final out = <String, String>{};
  var inEntry = false;
  for (final raw in const LineSplitter().convert(text)) {
    final line = raw.trim();
    if (line.startsWith('[')) {
      inEntry = line == '[Desktop Entry]';
      continue;
    }
    if (!inEntry || line.startsWith('#')) continue;
    final eq = line.indexOf('=');
    if (eq <= 0) continue;
    out.putIfAbsent(
        line.substring(0, eq).trim(), () => line.substring(eq + 1).trim());
  }
  return out;
}

/// 解析 mimeapps.list（纯逻辑可测）：[Default Applications] 优先，
/// 其次 [Added Associations]；返回 mime → desktop id（第一个）。
Map<String, String> parseMimeApps(String text) {
  final defaults = <String, String>{};
  final added = <String, String>{};
  var section = '';
  for (final raw in const LineSplitter().convert(text)) {
    final line = raw.trim();
    if (line.startsWith('[')) {
      section = line;
      continue;
    }
    final eq = line.indexOf('=');
    if (eq <= 0) continue;
    final mime = line.substring(0, eq).trim();
    final id = line.substring(eq + 1).split(';').first.trim();
    if (id.isEmpty) continue;
    if (section == '[Default Applications]') {
      defaults.putIfAbsent(mime, () => id);
    } else if (section == '[Added Associations]') {
      added.putIfAbsent(mime, () => id);
    }
  }
  return {...added, ...defaults};
}

List<String> _xdgDataDirs() {
  final home = Platform.environment['HOME'] ?? '';
  final dataHome = Platform.environment['XDG_DATA_HOME'] ??
      (home.isEmpty ? '' : '$home/.local/share');
  final dataDirs =
      (Platform.environment['XDG_DATA_DIRS'] ?? '/usr/local/share:/usr/share')
          .split(':')
          .where((d) => d.isNotEmpty);
  return [if (dataHome.isNotEmpty) dataHome, ...dataDirs];
}

class _DesktopApp {
  _DesktopApp(this.id, this.fields);
  final String id; // 文件名，如 org.gimp.GIMP.desktop
  final Map<String, String> fields;
  String get icon => fields['Icon'] ?? '';
  String get exec => fields['Exec'] ?? '';
  bool get noDisplay => fields['NoDisplay'] == 'true';
}

List<_DesktopApp>? _desktopCache;
List<_DesktopApp> _desktopApps() {
  if (_desktopCache != null) return _desktopCache!;
  final byId = <String, _DesktopApp>{};
  for (final base in _xdgDataDirs()) {
    final dir = Directory('$base/applications');
    if (!dir.existsSync()) continue;
    try {
      for (final f in dir.listSync(recursive: true).whereType<File>()) {
        if (!f.path.endsWith('.desktop')) continue;
        final id = f.uri.pathSegments.last;
        if (byId.containsKey(id)) continue; // XDG 优先序：先到先得
        try {
          byId[id] = _DesktopApp(id, parseDesktopEntry(f.readAsStringSync()));
        } catch (_) {}
      }
    } catch (_) {}
  }
  return _desktopCache = byId.values.toList();
}

bool _desktopMatches(_DesktopApp app, List<String> hints) {
  final hay = '${app.id} ${app.icon} ${app.exec}'.toLowerCase();
  return hints.any((h) => hay.contains(h));
}

/// 当前图标主题 + Inherits 链 + hicolor（纯文件解析，不起 gsettings）。
List<String> linuxIconThemes({String? home, List<String>? dataDirs}) {
  final h = home ?? Platform.environment['HOME'] ?? '';
  final dirs = dataDirs ?? _xdgDataDirs();
  var theme = '';
  for (final ini in [
    '$h/.config/gtk-4.0/settings.ini',
    '$h/.config/gtk-3.0/settings.ini',
  ]) {
    final f = File(ini);
    if (!f.existsSync()) continue;
    for (final line in f.readAsLinesSync()) {
      final t = line.trim();
      if (t.startsWith('gtk-icon-theme-name')) {
        theme = t.split('=').last.trim();
      }
    }
    if (theme.isNotEmpty) break;
  }
  final out = <String>[];
  void visit(String name, int depth) {
    if (name.isEmpty || depth > 4 || out.contains(name)) return;
    out.add(name);
    for (final base in dirs) {
      final idx = File('$base/icons/$name/index.theme');
      if (!idx.existsSync()) continue;
      for (final line in idx.readAsLinesSync()) {
        final t = line.trim();
        if (t.startsWith('Inherits=')) {
          for (final parent in t.substring(9).split(',')) {
            visit(parent.trim(), depth + 1);
          }
        }
      }
      break;
    }
  }

  visit(theme, 0);
  if (!out.contains('hicolor')) out.add('hicolor');
  return out;
}

/// 在图标主题里找 [iconName] 的 PNG（apps/mimetypes 两类，尺寸从大到小，
/// 兼容 <size>/<cat> 与 <cat>/<size> 两种布局及 @2x）。纯逻辑可测。
File? findLinuxThemeIcon(
  String iconName, {
  required List<String> themes,
  required List<String> dataDirs,
  List<String> categories = const ['apps', 'mimetypes'],
}) {
  const sizes = [
    '512x512',
    '256x256',
    '192x192',
    '128x128',
    '96x96',
    '72x72',
    '64x64',
    '48x48',
    '36x36',
    '32x32',
    '24x24',
    '22x22',
    '16x16',
  ];
  for (final theme in themes) {
    for (final base in dataDirs) {
      final root = '$base/icons/$theme';
      for (final size in sizes) {
        for (final scaled in [size, '$size@2x']) {
          for (final cat in categories) {
            for (final p in [
              '$root/$scaled/$cat/$iconName.png',
              '$root/$cat/$scaled/$iconName.png',
            ]) {
              final f = File(p);
              if (f.existsSync()) return f;
            }
          }
        }
      }
      // scalable 只有 SVG，留给栅格化路径。
      for (final cat in categories) {
        final f = File('$root/scalable/$cat/$iconName.svg');
        if (f.existsSync()) return f;
      }
    }
  }
  return null;
}

/// SVG 图标栅格化：本机有 rsvg-convert / inkscape / ImageMagick 才做，
/// 没有就返回 null（退通用图标），不内置渲染器。
Uint8List? _rasterizeSvg(File svg) {
  final tmp = Directory.systemTemp.createTempSync('mediary-icon-');
  try {
    final out = '${tmp.path}/icon.png';
    final attempts = <List<String>>[
      ['rsvg-convert', '-w', '256', '-h', '256', svg.path, '-o', out],
      ['inkscape', svg.path, '-w', '256', '-h', '256', '-o', out],
      ['convert', '-background', 'none', svg.path, '-resize', '256x256', out],
      ['magick', '-background', 'none', svg.path, '-resize', '256x256', out],
    ];
    for (final cmd in attempts) {
      try {
        final r = Process.runSync(cmd.first, cmd.sublist(1));
        final f = File(out);
        if (r.exitCode == 0 && f.existsSync() && f.lengthSync() > 8) {
          return f.readAsBytesSync();
        }
      } catch (_) {}
    }
    return null;
  } finally {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  }
}

Uint8List? _linuxIconByName(String iconName) {
  if (iconName.isEmpty) return null;
  if (iconName.startsWith('/')) {
    final f = File(iconName);
    if (!f.existsSync()) return null;
    if (iconName.endsWith('.png')) return f.readAsBytesSync();
    if (iconName.endsWith('.svg')) return _rasterizeSvg(f);
    return null;
  }
  final name = iconName.replaceAll(RegExp(r'\.(png|svg|xpm)$'), '');
  var f = findLinuxThemeIcon(name,
      themes: linuxIconThemes(), dataDirs: _xdgDataDirs());
  if (f == null) {
    // 当前主题链没有时扫本机全部已装主题（通用图标常只在 Adwaita 等
    // 基础主题里，hicolor 未必带），保证回退图标不落空。
    final all = <String>{};
    for (final base in _xdgDataDirs()) {
      final dir = Directory('$base/icons');
      if (!dir.existsSync()) continue;
      try {
        for (final e in dir.listSync().whereType<Directory>()) {
          all.add(e.uri.pathSegments.where((s) => s.isNotEmpty).last);
        }
      } catch (_) {}
    }
    f = findLinuxThemeIcon(name,
        themes: all.toList(), dataDirs: _xdgDataDirs());
  }
  if (f != null) {
    return f.path.endsWith('.svg') ? _rasterizeSvg(f) : f.readAsBytesSync();
  }
  for (final base in _xdgDataDirs()) {
    final pix = File('$base/pixmaps/$name.png');
    if (pix.existsSync()) return pix.readAsBytesSync();
  }
  return null;
}

String? _linuxDefaultDesktopId(String mime) {
  final home = Platform.environment['HOME'] ?? '';
  final configHome = Platform.environment['XDG_CONFIG_HOME'] ??
      (home.isEmpty ? '' : '$home/.config');
  for (final path in [
    '$configHome/mimeapps.list',
    '$home/.local/share/applications/mimeapps.list',
    '/etc/xdg/mimeapps.list',
    '/usr/share/applications/mimeapps.list',
  ]) {
    final f = File(path);
    if (!f.existsSync()) continue;
    try {
      final id = parseMimeApps(f.readAsStringSync())[mime];
      if (id != null) return id;
    } catch (_) {}
  }
  try {
    final r = Process.runSync('xdg-mime', ['query', 'default', mime]);
    final id = (r.stdout as String).trim();
    if (r.exitCode == 0 && id.isNotEmpty) return id;
  } catch (_) {}
  return null;
}

/// Linux：候选 .desktop 识别已装（装了 GIMP 显示 GIMP），默认应用是
/// 候选之一尊重选择；再退默认应用图标、mime 类型图标、通用图标。
Uint8List? _linuxAppIcon(String ext) {
  final candidates = kAppCandidates[ext] ?? const <AppCandidate>[];
  final mime = _linuxMime[ext];
  final apps = _desktopApps();
  final installed = <String>{};
  final appOf = <String, _DesktopApp>{};
  for (final c in candidates) {
    final hints = kLinuxDesktopHints[c.id] ?? [c.id];
    for (final app in apps) {
      if (_desktopMatches(app, hints)) {
        installed.add(c.id);
        appOf[c.id] = app;
        break;
      }
    }
  }
  final defaultId = mime == null ? null : _linuxDefaultDesktopId(mime);
  final chosen = chooseCandidate(candidates, installed, defaultId);
  if (chosen != null) {
    final png = _linuxIconByName(appOf[chosen.id]!.icon);
    if (png != null) return png;
  }
  if (defaultId != null) {
    for (final app in apps) {
      if (app.id == defaultId) {
        final png = _linuxIconByName(app.icon);
        if (png != null) return png;
        break;
      }
    }
  }
  if (mime != null) {
    final png = _linuxIconByName(mime.replaceAll('/', '-'));
    if (png != null) return png;
  }
  return candidates.isEmpty ? _linuxGenericIcon() : null;
}

/// Linux 通用回退：主题 mimetypes 通用文档图标，
/// 保证每种格式至少有回退图标。
Uint8List? _linuxGenericIcon() {
  for (final name in [
    'application-x-generic',
    'text-x-generic',
    'application-octet-stream',
    'gnome-mime-application-x-generic',
  ]) {
    final png = _linuxIconByName(name);
    if (png != null) return png;
  }
  return null;
}

/* ---------------- macOS ---------------- */

/// 扩展名 → UTType（LaunchServices 默认打开方式按它查）。
const Map<String, String> _macUti = {
  'pdf': 'com.adobe.pdf',
  'psd': 'com.adobe.photoshop-image',
  'psb': 'com.adobe.photoshop-image',
  'ai': 'com.adobe.illustrator.ai-image',
  'eps': 'com.adobe.encapsulated-postscript',
  'kra': 'org.krita.kra',
  'xcf': 'org.gimp.xcf',
  'fig': 'com.figma.fig',
  'sketch': 'com.bohemiancoding.sketch.drawing',
  'xd': 'com.adobe.xd',
  'docx': 'org.openxmlformats.wordprocessingml.document',
  'doc': 'com.microsoft.word.doc',
  'pages': 'com.apple.iwork.pages.pages',
  'xlsx': 'org.openxmlformats.spreadsheetml.sheet',
  'xls': 'com.microsoft.excel.xls',
  'numbers': 'com.apple.iwork.numbers.numbers',
  'pptx': 'org.openxmlformats.presentationml.presentation',
  'ppt': 'com.microsoft.powerpoint.ppt',
  'key': 'com.apple.iwork.keynote.key',
  'odt': 'org.oasis-open.opendocument.text',
  'ods': 'org.oasis-open.opendocument.spreadsheet',
  'odp': 'org.oasis-open.opendocument.presentation',
  'rtf': 'public.rtf',
  'epub': 'org.idpf.epub-container',
  'blend': 'org.blenderfoundation.blender',
  'dwg': 'com.autodesk.dwg',
  'zip': 'public.zip-archive',
  'rar': 'com.rarlab.rar-archive',
  '7z': 'org.7-zip.7-zip-archive',
  'html': 'public.html',
  'htm': 'public.html',
  'url': 'public.url',
  'webloc': 'com.apple.web-internet-location',
  'fbx': 'com.autodesk.fbx',
  'obj': 'public.geometry-definition-format',
};

/// .icns → PNG：取最大的 PNG 条目（ic10/ic14 等）；JPEG2000 条目不解。
/// 纯逻辑可测。icns 结构：'icns' + 总长 + [type(4) + len(4) + data]*
Uint8List? icnsToPng(Uint8List icns) {
  if (icns.length < 8) return null;
  if (String.fromCharCodes(icns.sublist(0, 4)) != 'icns') return null;
  final bd = ByteData.sublistView(icns);
  Uint8List? best;
  var at = 8;
  while (at + 8 <= icns.length) {
    final len = bd.getUint32(at + 4, Endian.big);
    if (len < 8 || at + len > icns.length) break;
    final dataAt = at + 8;
    final dataLen = len - 8;
    final isPng = dataLen > 8 &&
        icns[dataAt] == 0x89 &&
        icns[dataAt + 1] == 0x50 &&
        icns[dataAt + 2] == 0x4E &&
        icns[dataAt + 3] == 0x47;
    if (isPng && (best == null || dataLen > best.length)) {
      best = icns.sublist(dataAt, dataAt + dataLen);
    }
    at += len;
  }
  return best;
}

/// 从 LaunchServices 偏好（plutil 转出的 JSON 结构）里取默认打开方式
/// bundle id。网页认 http scheme，其余认 UTType。纯逻辑可测。
String? macDefaultHandlerBundleId(Object? lsPrefsJson,
    {String? uti, String? scheme}) {
  if (lsPrefsJson is! Map) return null;
  final handlers = lsPrefsJson['LSHandlers'];
  if (handlers is! List) return null;
  for (final h in handlers) {
    if (h is! Map) continue;
    final match = (uti != null && h['LSHandlerContentType'] == uti) ||
        (scheme != null && h['LSHandlerURLScheme'] == scheme);
    if (!match) continue;
    final bundle = h['LSHandlerRoleAll'] ?? h['LSHandlerRoleViewer'];
    if (bundle is String && bundle.isNotEmpty) return bundle;
  }
  return null;
}

Map<String, Object?>? _plistJson(String path) {
  try {
    final r = Process.runSync(
        '/usr/bin/plutil', ['-convert', 'json', '-o', '-', path]);
    if (r.exitCode != 0) return null;
    final decoded = jsonDecode(r.stdout as String);
    return decoded is Map<String, Object?> ? decoded : null;
  } catch (_) {
    return null;
  }
}

class _MacApp {
  _MacApp(this.path, this.bundleId, this.iconFile);
  final String path;
  final String bundleId;
  final String? iconFile;
}

List<_MacApp>? _macAppsCache;
List<_MacApp> _macApps() {
  if (_macAppsCache != null) return _macAppsCache!;
  final home = Platform.environment['HOME'] ?? '';
  final out = <_MacApp>[];
  for (final base in [
    '/Applications',
    '$home/Applications',
    '/System/Applications',
    '/System/Library/CoreServices',
  ]) {
    final dir = Directory(base);
    if (!dir.existsSync()) continue;
    try {
      for (final e in dir.listSync(recursive: true, followLinks: false)) {
        if (!e.path.endsWith('.app')) continue;
        final info = _plistJson('${e.path}/Contents/Info.plist');
        final bundle = info?['CFBundleIdentifier'];
        if (bundle is! String || bundle.isEmpty) continue;
        final icon = info?['CFBundleIconFile'];
        out.add(_MacApp(e.path, bundle, icon is String ? icon : null));
      }
    } catch (_) {}
  }
  return _macAppsCache = out;
}

/// .app 图标：CFBundleIconFile 的 .icns 优先，其次 Resources 里
/// AppIcon.icns / 任一 .icns（Assets.car 不解析）。
Uint8List? macAppBundleIconPng(String appPath, String? iconFile) {
  final res = Directory('$appPath/Contents/Resources');
  if (!res.existsSync()) return null;
  final names = <String>[
    if (iconFile != null && iconFile.isNotEmpty)
      iconFile.endsWith('.icns') ? iconFile : '$iconFile.icns',
    'AppIcon.icns',
  ];
  for (final name in names) {
    final f = File('${res.path}/$name');
    if (f.existsSync()) {
      final png = icnsToPng(f.readAsBytesSync());
      if (png != null) return png;
    }
  }
  try {
    for (final f in res.listSync().whereType<File>()) {
      if (!f.path.endsWith('.icns')) continue;
      final png = icnsToPng(f.readAsBytesSync());
      if (png != null) return png;
    }
  } catch (_) {}
  return null;
}

/// macOS：候选 bundle id 识别已装，LaunchServices 默认打开方式是候选
/// 之一尊重选择；再退默认应用图标、CoreTypes 通用图标。
/// 未在真机实测（云端无 macOS），按 LaunchServices/plist 结构写。
Uint8List? _macAppIcon(String ext) {
  final candidates = kAppCandidates[ext] ?? const <AppCandidate>[];
  final isWeb = const {'html', 'htm', 'url', 'webloc'}.contains(ext);
  final home = Platform.environment['HOME'] ?? '';
  final lsPrefs = _plistJson(
      '$home/Library/Preferences/com.apple.LaunchServices/com.apple.launchservices.secure.plist');
  final defaultBundle = macDefaultHandlerBundleId(lsPrefs,
      uti: isWeb ? null : _macUti[ext], scheme: isWeb ? 'http' : null);
  final apps = _macApps();
  final installed = <String>{};
  final appOf = <String, _MacApp>{};
  for (final c in candidates) {
    final ids = kMacBundleIds[c.id] ?? const <String>[];
    for (final app in apps) {
      if (ids.any((id) => app.bundleId.toLowerCase().contains(id))) {
        installed.add(c.id);
        appOf[c.id] = app;
        break;
      }
    }
  }
  final chosen = chooseCandidate(candidates, installed, defaultBundle);
  if (chosen != null) {
    final app = appOf[chosen.id]!;
    final png = macAppBundleIconPng(app.path, app.iconFile);
    if (png != null) return png;
  }
  if (defaultBundle != null) {
    for (final app in apps) {
      if (app.bundleId.toLowerCase() == defaultBundle.toLowerCase()) {
        final png = macAppBundleIconPng(app.path, app.iconFile);
        if (png != null) return png;
        break;
      }
    }
  }
  // 通用回退：CoreTypes 的通用文档图标，保证至少有回退图标。
  for (final name in [
    'GenericDocumentIcon.icns',
    'GenericApplicationIcon.icns',
    'public.generic-document.icns',
  ]) {
    final f = File(
        '/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/$name');
    if (f.existsSync()) {
      final png = icnsToPng(f.readAsBytesSync());
      if (png != null) return png;
    }
  }
  return null;
}
