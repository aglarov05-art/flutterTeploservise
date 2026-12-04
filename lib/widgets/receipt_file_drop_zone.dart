import 'dart:typed_data';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';

import '../models/receipt_reconcile_models.dart';
import '../utils/app_theme.dart';
import 'receipt_reconcile_sheet.dart';

/// Системные служебные файлы macOS/Windows, которые игнорируются при перетаскивании папки.
bool _isIgnoredSystemFilename(String name) {
  final trimmed = name.trim();
  if (trimmed.isEmpty) return true;
  final lower = trimmed.toLowerCase();
  return trimmed.startsWith('._') ||
      lower == '.ds_store' ||
      lower == 'thumbs.db' ||
      lower == 'desktop.ini';
}

/// Извлекает расширение файла в нижнем регистре без ведущей точки.
String _fileExtensionLower(String name) {
  final dot = name.lastIndexOf('.');
  if (dot < 0 || dot == name.length - 1) return '';
  return name.substring(dot + 1).trim().toLowerCase();
}

/// Вычисляет безопасное имя файла из [DropItem] (если `name` пуст — берёт basename из `path`).
String _resolveDropItemName(DropItem item) {
  final n = item.name.trim();
  if (n.isNotEmpty) return n;
  final p = item.path.replaceAll('\\', '/');
  final slash = p.lastIndexOf('/');
  return slash >= 0 ? p.substring(slash + 1).trim() : p.trim();
}

/// Результат разбора перетащенных файлов/папок (100% Web-safe, строго `Uint8List`).
class DroppedReceiptExtractionResult {
  final List<PickedReceiptFile> files;
  final List<String> skippedUnsupported;
  final List<String> skippedOversized;
  final List<String> readErrors;

  const DroppedReceiptExtractionResult({
    required this.files,
    this.skippedUnsupported = const [],
    this.skippedOversized = const [],
    this.readErrors = const [],
  });

  bool get hasSkippedOrErrors =>
      skippedUnsupported.isNotEmpty ||
      skippedOversized.isNotEmpty ||
      readErrors.isNotEmpty;

  /// Короткое человекочитаемое сообщение о пропущенных файлах (или `null`, если всё чисто).
  String? buildNoticeMessage() {
    final parts = <String>[];
    if (skippedUnsupported.isNotEmpty) {
      final sample = skippedUnsupported.take(3).join(', ');
      final extra = skippedUnsupported.length > 3
          ? ' и ещё ${skippedUnsupported.length - 3}'
          : '';
      parts.add(
        'Пропущены неподдерживаемые (${skippedUnsupported.length}): $sample$extra. '
        'Допустимы JPG, PNG, WEBP, PDF.',
      );
    }
    if (skippedOversized.isNotEmpty) {
      final sample = skippedOversized.take(3).join(', ');
      final extra = skippedOversized.length > 3
          ? ' и ещё ${skippedOversized.length - 3}'
          : '';
      parts.add(
        'Превышают лимит 25 МБ (${skippedOversized.length}): $sample$extra.',
      );
    }
    if (readErrors.isNotEmpty) {
      final sample = readErrors.take(3).join(', ');
      final extra = readErrors.length > 3 ? ' и ещё ${readErrors.length - 3}' : '';
      parts.add('Не удалось прочитать (${readErrors.length}): $sample$extra.');
    }
    return parts.isEmpty ? null : parts.join('\n');
  }
}

/// Рекурсивно разворачивает перетащенные файлы и папки (`DropItemDirectory`),
/// проверяет допустимые расширения и лимит 25 МБ, аккуратно работает с macOS
/// security-scoped bookmarks (`extraAppleBookmark`) и `XFile.readAsBytes()`.
Future<DroppedReceiptExtractionResult> extractReceiptFilesFromDropItems(
  List<DropItem> items, {
  Future<bool> Function(Uint8List bookmark)? startBookmarkAccess,
  Future<bool> Function(Uint8List bookmark)? stopBookmarkAccess,
}) async {
  final files = <PickedReceiptFile>[];
  final skippedUnsupported = <String>[];
  final skippedOversized = <String>[];
  final readErrors = <String>[];

  final startAccess = startBookmarkAccess ??
      (Uint8List bm) => DesktopDrop.instance
          .startAccessingSecurityScopedResource(bookmark: bm);
  final stopAccess = stopBookmarkAccess ??
      (Uint8List bm) => DesktopDrop.instance
          .stopAccessingSecurityScopedResource(bookmark: bm);

  Future<void> visit(DropItem item) async {
    final bookmark = item.extraAppleBookmark;
    var accessStarted = false;
    if (bookmark != null && bookmark.isNotEmpty) {
      try {
        accessStarted = await startAccess(bookmark);
      } catch (_) {
        accessStarted = false;
      }
    }

    try {
      if (item is DropItemDirectory) {
        for (final child in item.children) {
          await visit(child);
        }
        return;
      }

      final filename = _resolveDropItemName(item);
      if (_isIgnoredSystemFilename(filename)) {
        return;
      }

      final ext = _fileExtensionLower(filename);
      if (!kReceiptReconcileAllowedExtensions.contains(ext)) {
        skippedUnsupported.add(filename);
        return;
      }

      try {
        final bytes = await item.readAsBytes();
        if (bytes.isEmpty) {
          readErrors.add(filename);
          return;
        }
        if (bytes.length > kReceiptReconcileMaxFileBytes) {
          skippedOversized.add(filename);
          return;
        }
        files.add(PickedReceiptFile(bytes: bytes, filename: filename));
      } catch (_) {
        readErrors.add(filename);
      }
    } finally {
      if (accessStarted && bookmark != null && bookmark.isNotEmpty) {
        try {
          await stopAccess(bookmark);
        } catch (_) {
          // Игнорируем ошибку освобождения закладки при закрытии
        }
      }
    }
  }

  for (final item in items) {
    await visit(item);
  }

  return DroppedReceiptExtractionResult(
    files: files,
    skippedUnsupported: skippedUnsupported,
    skippedOversized: skippedOversized,
    readErrors: readErrors,
  );
}

/// Интерактивная зона перетаскивания файлов и папок чеков для macOS, Windows и Web.
/// Также открывает системный выбор файлов по клику.
class ReceiptFileDropZone extends StatefulWidget {
  final bool enabled;
  final bool isBusy;
  final VoidCallback? onTapPick;
  final Future<void> Function(DroppedReceiptExtractionResult result) onFilesDropped;
  final String title;
  final String subtitle;
  final String buttonLabel;
  final Key? buttonKey;
  final bool compact;

  const ReceiptFileDropZone({
    super.key,
    required this.enabled,
    required this.isBusy,
    required this.onTapPick,
    required this.onFilesDropped,
    this.title = 'Перетащите чеки или папку сюда мышкой',
    this.subtitle =
        'JPG, PNG, WEBP, PDF до 25 МБ · можно сразу много файлов (macOS / Windows / Web)',
    this.buttonLabel = 'Выбрать чеки (фото / PDF)',
    this.buttonKey,
    this.compact = false,
  });

  @override
  State<ReceiptFileDropZone> createState() => _ReceiptFileDropZoneState();
}

class _ReceiptFileDropZoneState extends State<ReceiptFileDropZone> {
  bool _isDragging = false;
  bool _readingDrop = false;

  bool get _canAccept => widget.enabled && !widget.isBusy && !_readingDrop;

  Future<void> _handleDrop(DropDoneDetails details) async {
    if (mounted && _isDragging) {
      setState(() => _isDragging = false);
    }
    if (!_canAccept || details.files.isEmpty) return;

    setState(() => _readingDrop = true);
    try {
      final extracted = await extractReceiptFilesFromDropItems(details.files);
      if (!mounted) return;
      await widget.onFilesDropped(extracted);
    } finally {
      if (mounted) {
        setState(() => _readingDrop = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final accent = AppTheme.accent(context);
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isRouteCurrent = ModalRoute.of(context)?.isCurrent ?? true;
    final dropEnabled = _canAccept && isRouteCurrent;
    final activeHighlight = _isDragging && dropEnabled;

    final bgColor = activeHighlight
        ? accent.withAlpha(isDark ? 48 : 28)
        : (isDark
            ? cs.surfaceContainerHighest.withAlpha(70)
            : accent.withAlpha(10));
    final borderColor = activeHighlight
        ? accent
        : (widget.enabled
            ? accent.withAlpha(isDark ? 95 : 80)
            : cs.onSurface.withAlpha(35));

    return DropTarget(
      key: const Key('receipt_drop_target'),
      enable: dropEnabled,
      onDragEntered: (_) {
        if (!_canAccept) return;
        setState(() => _isDragging = true);
      },
      onDragExited: (_) {
        if (_isDragging) {
          setState(() => _isDragging = false);
        }
      },
      onDragDone: _handleDrop,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: const Key('receipt_drop_zone_tap'),
          onTap: _canAccept ? widget.onTapPick : null,
          borderRadius: BorderRadius.circular(14),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            width: double.infinity,
            padding: EdgeInsets.symmetric(
              horizontal: 16,
              vertical: widget.compact ? 14 : 20,
            ),
            decoration: BoxDecoration(
              color: bgColor,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: borderColor,
                width: activeHighlight ? 2.0 : 1.25,
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  activeHighlight
                      ? Icons.file_download_done_rounded
                      : Icons.drive_folder_upload_rounded,
                  size: widget.compact ? 30 : 38,
                  color: widget.enabled ? accent : cs.onSurface.withAlpha(110),
                ),
                const SizedBox(height: 8),
                Text(
                  _readingDrop
                      ? 'Чтение перетащенных файлов...'
                      : (activeHighlight
                          ? 'Отпустите файлы, чтобы загрузить и распознать'
                          : widget.title),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: widget.compact ? 13.5 : 14.5,
                    fontWeight: FontWeight.w700,
                    color: activeHighlight
                        ? accent
                        : (widget.enabled
                            ? cs.onSurface
                            : cs.onSurface.withAlpha(125)),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  widget.subtitle,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12,
                    color: cs.onSurface.withAlpha(155),
                  ),
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  key: widget.buttonKey,
                  onPressed: _canAccept ? widget.onTapPick : null,
                  icon: _readingDrop
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.upload_file_rounded, size: 18),
                  label: Text(widget.buttonLabel),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
