// MED-IARY CONTRACT
// 职责：Web 实现：真正的 DOM 元素 + platform view。
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// Web 实现：真正的 DOM 元素 + platform view。
///
/// 这里的每个 `host*` 都返回一个已注册的 view type，调用方丢给
/// `HtmlElementView` 即可；样式与旧实现逐字一致，避免像素级偏移。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';
import 'dart:ui_web' as ui_web;

import 'package:web/web.dart' as web;

import 'types.dart';

int _viewSeq = 0;

String _register(web.Element element) {
  final viewType = 'mediary-view-${_viewSeq++}';
  ui_web.platformViewRegistry.registerViewFactory(viewType, (int viewId) => element);
  return viewType;
}

/// 浏览器可以内嵌任意的 `HtmlElementView`。
bool get supportsEmbeddedViews => true;

String? hostImage({required String url, String fit = 'contain', String maxWidth = '88%', String maxHeight = '88%'}) {
  try {
    final img = web.HTMLImageElement()..src = url;
    img.style.maxWidth = maxWidth;
    img.style.maxHeight = maxHeight;
    img.style.objectFit = fit;
    final holder = web.HTMLDivElement();
    holder.style.width = '100%';
    holder.style.height = '100%';
    holder.style.display = 'flex';
    holder.style.alignItems = 'center';
    holder.style.justifyContent = 'center';
    holder.append(img);
    return _register(holder);
  } catch (_) {
    return null;
  }
}

String? hostVideo({required String url, required double width, required double height}) {
  try {
    final video = web.HTMLVideoElement();
    video.setAttribute('src', url);
    video.setAttribute('controls', '');
    video.setAttribute('autoplay', '');
    video.setAttribute('playsinline', '');
    video.style.width = '${width}px';
    video.style.height = '${height}px';
    video.style.objectFit = 'contain';
    video.style.background = '#000';
    video.style.outline = 'none';
    video.style.borderRadius = '10px';
    return _register(video);
  } catch (_) {
    return null;
  }
}

String? hostPdf({required String url, required Uint8List bytes}) {
  try {
    if (bytes.length <= 10 * 1024 * 1024) {
      final iframe = web.HTMLIFrameElement();
      iframe.style.width = '100%';
      iframe.style.height = '100%';
      iframe.style.border = 'none';
      iframe.style.background = '#181818';
      final payload = base64Encode(bytes);
      iframe.onload = ((web.Event e) {
        final win = iframe.contentWindow;
        if (win == null) return;
        final msg = <String, Object>{'type': 'mediary-pdf', 'data': payload, 'len': bytes.length}.jsify();
        win.postMessage(msg, '*'.toJS);
      }).toJS;
      iframe.src = 'pdfjs/pdf_view.html?b=${bytes.length}&p=${payload.length}';
      return _register(iframe);
    }
    // 大文件不塞进 postMessage：让 pdf.js 自己按 URL 流式取。
    final iframe = web.HTMLIFrameElement()..src = url;
    iframe.style.width = '100%';
    iframe.style.height = '100%';
    iframe.style.border = 'none';
    iframe.style.background = '#181818';
    return _register(iframe);
  } catch (_) {
    return null;
  }
}

String? hostHtmlDocument(String html, {String sandbox = ''}) {
  try {
    final iframe = web.HTMLIFrameElement();
    iframe.setAttribute('sandbox', sandbox);
    iframe.setAttribute('allow', '');
    iframe.srcdoc = html.toJS;
    iframe.style.width = '100%';
    iframe.style.height = '100%';
    iframe.style.border = 'none';
    iframe.style.background = '#101010';
    return _register(iframe);
  } catch (_) {
    return null;
  }
}

String? hostHtmlProbing(String html, {required void Function(bool painted) onPainted}) {
  try {
    final iframe = web.HTMLIFrameElement();
    iframe.setAttribute('sandbox', 'allow-same-origin');
    iframe.setAttribute('allow', '');
    iframe.srcdoc = html.toJS;
    iframe.style.width = '100%';
    iframe.style.height = '100%';
    iframe.style.border = 'none';
    iframe.style.background = '#101010';
    iframe.style.pointerEvents = 'none';
    iframe.addEventListener(
      'load',
      (web.Event _) {
        var painted = false;
        try {
          final doc = iframe.contentDocument;
          final body = doc?.body;
          if (body != null) {
            final text = body.innerText.trim();
            final graphics = doc!.querySelectorAll('img,svg,canvas,video').length;
            painted = text.length >= 12 || graphics > 0;
          }
        } catch (_) {
          painted = false;
        }
        onPainted(painted);
      }.toJS,
    );
    return _register(iframe);
  } catch (_) {
    return null;
  }
}

/// 浏览器里解码器由 `<audio>` 元素自己管，没有「先装载内核」这一步。
void prewarmAudioEngine() {}

AudioClip? openAudioClip(
  String url, {
  double volume = 1,
  List<double> equalizer = const <double>[],
  bool dedicated = false,
  void Function()? onError,
}) {
  try {
    final el = web.HTMLAudioElement();
    el.setAttribute('src', url);
    el.preload = 'auto';
    el.volume = volume;
    el.style.display = 'none';
    web.document.body?.append(el);
    // 解码失败回传（2027-01-01）：error 事件即浏览器解不出。
    if (onError != null) {
      el.addEventListener(
          'error', ((web.Event _) => onError()).toJS);
    }
    return AudioClip(
      play: () async {
        try {
          await el.play().toDart;
        } catch (_) {}
      },
      pause: () {
        try {
          el.pause();
        } catch (_) {}
      },
      seek: (double seconds) {
        try {
          el.currentTime = seconds;
        } catch (_) {}
      },
      setVolume: (double v) {
        try {
          el.volume = v;
        } catch (_) {}
      },
      position: () {
        try {
          return el.currentTime;
        } catch (_) {
          return 0;
        }
      },
      duration: () {
        try {
          final d = el.duration;
          return d.isFinite ? d : 0.0;
        } catch (_) {
          return 0.0;
        }
      },
      paused: () {
        try {
          return el.paused;
        } catch (_) {
          return true;
        }
      },
      dispose: () {
        try {
          el.pause();
          el.removeAttribute('src');
          el.load();
        } catch (_) {}
        el.remove();
      },
    );
  } catch (_) {
    return null;
  }
}

/* ---------------- 本地键值存储 ---------------- */

String? lsGet(String key) {
  try {
    return web.window.localStorage.getItem(key);
  } catch (_) {
    return null;
  }
}

void lsSet(String key, String value) {
  try {
    web.window.localStorage.setItem(key, value);
  } catch (_) {}
}

void flushPrefs() {}

void copyToClipboard(String text) {
  try {
    web.window.navigator.clipboard.writeText(text);
  } catch (_) {}
}

/* ---------------- 外部打开 ---------------- */

Future<bool> openWithSystem(String target) async {
  try {
    web.window.open(target, '_blank');
    return true;
  } catch (_) {
    return false;
  }
}

Future<void> openHtmlInNewWindow(String html) async {
  try {
    final blob = web.Blob(<JSAny>[utf8.encode(html).toJS].toJS, web.BlobPropertyBag(type: 'text/html'));
    final url = web.URL.createObjectURL(blob);
    web.window.open(url, '_blank');
  } catch (_) {}
}

Future<bool> openItemExternally(String? absPath) async {
  if (absPath == null || absPath.isEmpty) return false;
  return openWithSystem(absPath);
}

/// Web 没有「资源管理器」与系统「打开方式」，明确返回不支持。
Future<ExternalOpenResult> revealInFileManager(String? absPath) async {
  return ExternalOpenResult.unsupported;
}

Future<ExternalOpenResult> openWithOtherApp(String? absPath) async {
  return ExternalOpenResult.unsupported;
}