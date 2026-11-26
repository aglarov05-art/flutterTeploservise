import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';

import '../services/print_service.dart';
import '../utils/app_theme.dart';

/// Панель выбора принтера:
/// - На Desktop (`macOS / Windows / Linux`): реальный список принтеров ОС +
///   «Системный диалог» + кнопка обновления.
/// - На iOS / Android / Web: честная инфо-плашка (AirPrint / диалог браузера),
///   без вызова desktop-only `listPrinters()`.
class PrinterSelectorBar extends ConsumerStatefulWidget {
  final String? selectedPrinterUrl;
  final ValueChanged<Printer?> onPrinterSelected;

  const PrinterSelectorBar({
    super.key,
    this.selectedPrinterUrl,
    required this.onPrinterSelected,
  });

  @override
  ConsumerState<PrinterSelectorBar> createState() => _PrinterSelectorBarState();
}

class _PrinterSelectorBarState extends ConsumerState<PrinterSelectorBar> {
  List<Printer> _printers = const [];
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _loadPrinters();
  }

  Future<void> _loadPrinters() async {
    final svc = ref.read(printServiceProvider);
    if (!svc.supportsDirectPrinterList) return;
    setState(() => _loading = true);
    final list = await svc.listPrinters();
    if (!mounted) return;
    setState(() {
      _printers = list;
      _loading = false;
    });
    if (widget.selectedPrinterUrl != null) {
      final matched = list.where((p) => p.url == widget.selectedPrinterUrl);
      if (matched.isNotEmpty) {
        widget.onPrinterSelected(matched.first);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final svc = ref.watch(printServiceProvider);
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);

    if (!svc.supportsDirectPrinterList) {
      return Container(
        key: const Key('printer_selector_platform_hint'),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: accent.withAlpha(18),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: accent.withAlpha(70)),
        ),
        child: Row(
          children: [
            Icon(Icons.print_rounded, size: 17, color: accent),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                svc.platformPrintHint,
                style: TextStyle(fontSize: 12, color: cs.onSurface.withAlpha(210)),
              ),
            ),
          ],
        ),
      );
    }

    final selectedUrl = _printers.any((p) => p.url == widget.selectedPrinterUrl)
        ? widget.selectedPrinterUrl
        : null;

    return Row(
      key: const Key('printer_selector_desktop_bar'),
      children: [
        Expanded(
          child: DropdownButtonFormField<String?>(
            key: ValueKey('printer_dropdown_${selectedUrl ?? 'system'}_${_printers.length}'),
            initialValue: selectedUrl,
            isExpanded: true,
            decoration: InputDecoration(
              labelText: 'Принтер',
              prefixIcon: const Icon(Icons.print_rounded, size: 18),
              isDense: true,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
            ),
            items: [
              const DropdownMenuItem<String?>(
                value: null,
                child: Text(
                  'Системный диалог печати',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13),
                ),
              ),
              for (final p in _printers)
                DropdownMenuItem<String?>(
                  value: p.url,
                  child: Text(
                    '${p.name}${p.isDefault ? ' (по умолч.)' : ''}',
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
            ],
            onChanged: (url) {
              if (url == null) {
                widget.onPrinterSelected(null);
              } else {
                final found = _printers.firstWhere((p) => p.url == url);
                widget.onPrinterSelected(found);
              }
            },
          ),
        ),
        const SizedBox(width: 6),
        IconButton.filledTonal(
          tooltip: 'Обновить список принтеров',
          onPressed: _loading ? null : _loadPrinters,
          icon: _loading
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.refresh_rounded, size: 18),
        ),
      ],
    );
  }
}
