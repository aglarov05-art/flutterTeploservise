import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'web_download.dart';
import 'web_print_outcome.dart';

const String _printFrameId = '__teploservice_pdf_print_frame__';

/// Надёжная локальная печать PDF в браузере без `MethodChannel('net.nfet.printing')`,
/// без inline `<script>` и без внешних CDN:
/// 1. Desktop-браузеры (Chrome/Edge/Safari/Firefox): Blob URL → скрытый `iframe` →
///    `iframe.contentWindow.focus()` + `iframe.contentWindow.print()`.
/// 2. Мобильные браузеры или при ошибке/таймауте `iframe`: открытие PDF в новой вкладке.
/// 3. Если всплывающее окно заблокировано — локальное скачивание PDF-файла.
Future<WebPrintOutcome> printPdfOnWeb({
  required Uint8List bytes,
  required String fileName,
}) async {
  if (bytes.isEmpty) return WebPrintOutcome.failed;

  final blob = web.Blob(
    <JSAny>[bytes.toJS].toJS,
    web.BlobPropertyBag(type: 'application/pdf'),
  );
  final pdfUrl = web.URL.createObjectURL(blob);
  var urlWillBeRevokedLater = false;

  void scheduleRevoke(Duration delay, {web.Element? elementToRemove}) {
    urlWillBeRevokedLater = true;
    Timer(delay, () {
      try {
        elementToRemove?.remove();
      } catch (_) {}
      try {
        web.URL.revokeObjectURL(pdfUrl);
      } catch (_) {}
    });
  }

  Future<WebPrintOutcome> openOrDownloadFallback() async {
    try {
      final popup = web.window.open(pdfUrl, '_blank');
      if (popup != null) {
        scheduleRevoke(const Duration(minutes: 2));
        return WebPrintOutcome.openedInTab;
      }
    } catch (_) {
      // Всплывающие окна заблокированы — переходим к скачиванию.
    }
    try {
      await triggerWebDownload(bytes, fileName, mimeType: 'application/pdf');
      return WebPrintOutcome.downloaded;
    } catch (_) {
      return WebPrintOutcome.failed;
    }
  }

  try {
    final ua = web.window.navigator.userAgent;
    final isChrome = ua.contains('Chrome') || ua.contains('Edg');
    final isSafari = ua.contains('Safari') && !isChrome;
    final isFirefox = ua.contains('Firefox');
    final isMobile = ua.contains('Mobile') ||
        ua.contains('Android') ||
        ua.contains('iPhone') ||
        ua.contains('iPad');

    final body = web.document.body;
    if (body == null || isMobile || (!isChrome && !isSafari && !isFirefox)) {
      return await openOrDownloadFallback();
    }

    // Удаляем предыдущий скрытый iframe печати, если остался от прошлого вызова.
    web.document.getElementById(_printFrameId)?.remove();

    final iframe = web.HTMLIFrameElement()..id = _printFrameId;
    if (isFirefox) {
      // В Firefox 0×0 или visibility:hidden PDF-фрейм может печататься пустым.
      iframe.setAttribute(
        'style',
        'width: 1px; height: 100px; position: fixed; left: 0; top: 0; '
            'opacity: 0; border: 0; margin: 0; padding: 0; pointer-events: none;',
      );
    } else {
      iframe.setAttribute(
        'style',
        'position: fixed; right: 0; bottom: 0; width: 0; height: 0; '
            'border: 0; visibility: hidden; pointer-events: none;',
      );
    }

    final completer = Completer<WebPrintOutcome>();
    Timer? loadTimeout;
    web.EventListener? onLoad;
    web.EventListener? onError;

    void detachListeners() {
      loadTimeout?.cancel();
      if (onLoad != null) iframe.removeEventListener('load', onLoad);
      if (onError != null) iframe.removeEventListener('error', onError);
    }

    Future<void> failFrameAndFallback() async {
      if (completer.isCompleted) return;
      detachListeners();
      iframe.remove();
      completer.complete(await openOrDownloadFallback());
    }

    onLoad = (web.Event _) {
      if (completer.isCompleted) return;
      detachListeners();
      // Safari требуется короткая пауза после load для инициализации PDF-вьюера.
      Timer(Duration(milliseconds: isSafari ? 500 : 50), () {
        if (completer.isCompleted) return;
        try {
          final win = iframe.contentWindow;
          if (win == null) {
            failFrameAndFallback();
            return;
          }
          win.focus();
          win.print();
          // Держим iframe и Blob живыми, пока открыт диалог предпросмотра печати.
          scheduleRevoke(
            const Duration(minutes: 2),
            elementToRemove: iframe,
          );
          completer.complete(WebPrintOutcome.printed);
        } catch (_) {
          failFrameAndFallback();
        }
      });
    }.toJS;

    onError = (web.Event _) {
      failFrameAndFallback();
    }.toJS;

    iframe.addEventListener('load', onLoad);
    iframe.addEventListener('error', onError);

    loadTimeout = Timer(const Duration(seconds: 6), () {
      failFrameAndFallback();
    });

    iframe.src = pdfUrl;
    body.append(iframe);

    return await completer.future;
  } catch (_) {
    return await openOrDownloadFallback();
  } finally {
    if (!urlWillBeRevokedLater) {
      try {
        web.URL.revokeObjectURL(pdfUrl);
      } catch (_) {}
    }
  }
}
