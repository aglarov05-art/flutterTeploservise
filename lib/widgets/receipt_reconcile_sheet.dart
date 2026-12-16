import 'dart:async';
import 'dart:convert';
import 'package:dio/dio.dart';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/permission_key.dart';
import '../models/receipt_reconcile_models.dart';
import '../services/permission_service.dart';
import '../services/realtime_event_bus.dart';
import '../services/receipt_reconcile_service.dart';
import '../utils/app_theme.dart';
import 'ios_ui.dart';
import 'private_document_viewer.dart';
import 'receipt_file_drop_zone.dart';

/// null — диалог закрыли, пустая строка — подтверждение без причины.
Future<String?> confirmReceiptUndo(
  BuildContext context, {
  required Key confirmKey,
  required String description,
}) {
  var reason = '';
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      scrollable: true,
      title: const Text('Отменить сверку чека?'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(description),
          const SizedBox(height: 12),
          const Text('Платёжные документы и кассовые операции вернутся к состоянию до сверки.'),
          const SizedBox(height: 16),
          TextField(
            key: const Key('reconcile_undo_reason'),
            maxLength: 500,
            maxLines: 3,
            minLines: 1,
            decoration: const InputDecoration(
              labelText: 'Причина отмены',
              hintText: 'Необязательно',
              border: OutlineInputBorder(),
            ),
            onChanged: (value) => reason = value.trim(),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('Отмена'),
        ),
        FilledButton(
          key: confirmKey,
          style: FilledButton.styleFrom(backgroundColor: AppTheme.red(ctx)),
          onPressed: () => Navigator.of(ctx).pop(reason),
          child: const Text('Откатить'),
        ),
      ],
    ),
  );
}

/// Выбранный файл скана чека в памяти (строго `Uint8List`, 100% Web-safe).
class PickedReceiptFile {
  final Uint8List bytes;
  final String filename;

  const PickedReceiptFile({required this.bytes, required this.filename});
}

/// Открывает 4-шаговый мастер сверки по чекам (для конкретного ЛС или свободно).
/// Возвращает последний актуальный [ReceiptReconcileItemModel], если элемент загружался/менялся.
Future<ReceiptReconcileItemModel?> showReceiptReconcileSheet(
  BuildContext context, {
  int? accountId,
  String? accountNumber,
  String? fio,
  String? address,
  int? initialItemId,
  ReceiptReconcileItemModel? initialItem,
  Future<List<PickedReceiptFile>?> Function()? filePickerOverride,
}) {
  return showModalBottomSheet<ReceiptReconcileItemModel?>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 780),
        child: DraggableScrollableSheet(
          initialChildSize: 0.90,
          minChildSize: 0.50,
          maxChildSize: 0.96,
          expand: false,
          builder: (_, scrollController) => ReceiptReconcileSheet(
            accountId: accountId,
            accountNumber: accountNumber,
            fio: fio,
            address: address,
            initialItemId: initialItemId,
            initialItem: initialItem,
            scrollController: scrollController,
            filePickerOverride: filePickerOverride,
          ),
        ),
      ),
    ),
  );
}

class _EditableServiceRow {
  final String service;
  final String label;
  final double? rate;
  final double? monthlyCharge;
  final TextEditingController paidCtrl;

  _EditableServiceRow({
    required this.service,
    required this.label,
    this.rate,
    this.monthlyCharge,
    required double paidAmount,
  }) : paidCtrl = TextEditingController(text: paidAmount.toStringAsFixed(2));

  void dispose() => paidCtrl.dispose();
}

/// Интерактивный 4-шаговый мастер сверки по скану чека (100% Web-safe, строго `Uint8List`).
class ReceiptReconcileSheet extends ConsumerStatefulWidget {
  final int? accountId;
  final String? accountNumber;
  final String? fio;
  final String? address;
  final int? initialItemId;
  final ReceiptReconcileItemModel? initialItem;
  final ScrollController? scrollController;

  /// Опциональный override выбора файлов для автотестов без нативного FilePicker.
  final Future<List<PickedReceiptFile>?> Function()? filePickerOverride;

  const ReceiptReconcileSheet({
    super.key,
    this.accountId,
    this.accountNumber,
    this.fio,
    this.address,
    this.initialItemId,
    this.initialItem,
    this.scrollController,
    this.filePickerOverride,
  });

  @override
  ConsumerState<ReceiptReconcileSheet> createState() =>
      _ReceiptReconcileSheetState();
}

class _ReceiptReconcileSheetState extends ConsumerState<ReceiptReconcileSheet> {
  static const int _maxFilesPerScanRequest = 50;

  final List<ReceiptReconcileItemModel> _items = [];
  int _selectedIndex = 0;

  bool _loading = false;
  bool _uploading = false;
  bool _previewing = false;
  bool _applying = false;
  bool _undoing = false;
  double? _uploadProgress;
  String? _uploadChunkStatus;
  String? _error;
  String? _dropNotice;
  String? _conflictMessage;
  bool _showUploadCard = true;

  // Контроллеры Шага 1 и Шага 2
  final _noteCtrl = TextEditingController();
  final _accountIdCtrl = TextEditingController();
  final _noticeCtrl = TextEditingController();
  final _paymentDateCtrl = TextEditingController();
  final _periodFromCtrl = TextEditingController();
  final _periodToCtrl = TextEditingController();
  final _totalPaidCtrl = TextEditingController();
  final List<_EditableServiceRow> _serviceRows = [];
  ReceiptRoundingMode _roundingMode = ReceiptRoundingMode.advance;

  StreamSubscription<List<RealtimeDomainEvent>>? _wsSub;
  int _itemRequest = 0;
  String? _editorBaseline;
  ReceiptReconcileItemModel? _pendingRemote;
  bool _unavailable = false;
  bool _refreshing = false;
  bool _refreshAfterWrite = false;

  String _editorState() => jsonEncode([
    _accountIdCtrl.text, _noticeCtrl.text, _paymentDateCtrl.text,
    _periodFromCtrl.text, _periodToCtrl.text, _totalPaidCtrl.text,
    _roundingMode.apiValue, for (final row in _serviceRows) [row.service, row.paidCtrl.text],
  ]);

  bool get _canWrite => !_unavailable && !_refreshing && _pendingRemote == null;

  ReceiptReconcileItemModel? get _currentItem {
    if (_items.isEmpty) return null;
    final idx = _selectedIndex.clamp(0, _items.length - 1);
    return _items[idx];
  }

  bool get _isBusy => _refreshing || _loading || _uploading || _previewing || _applying || _undoing;

  @override
  void initState() {
    super.initState();
    if (widget.accountId != null) {
      _accountIdCtrl.text = widget.accountId.toString();
    }
    if (widget.initialItem != null) {
      _items.add(widget.initialItem!);
      _showUploadCard = false;
      _hydrateEditorsFromItem(widget.initialItem!);
    } else if (widget.initialItemId != null) {
      _showUploadCard = false;
      _loadItemById(widget.initialItemId!);
    }
    _attachRealtime();
  }

  @override
  void dispose() {
    _wsSub?.cancel();
    _noteCtrl.dispose();
    _accountIdCtrl.dispose();
    _noticeCtrl.dispose();
    _paymentDateCtrl.dispose();
    _periodFromCtrl.dispose();
    _periodToCtrl.dispose();
    _totalPaidCtrl.dispose();
    for (final row in _serviceRows) {
      row.dispose();
    }
    super.dispose();
  }

  void _attachRealtime() {
    final bus = ref.read(realtimeEventBusProvider);
    _wsSub = bus.onEntitiesCoalesced(const {'receipt_reconcile'}, readsFromServer: true).listen((events) {
      if (!mounted) return;
      final current = _currentItem;
      final id = current?.id ?? widget.initialItemId;
      if (id == null) return;
      final matching = events.where((event) => event.affectsId(id) ||
          event.entityData?['id']?.toString() == id.toString());
      if (matching.isEmpty) return;
      if (matching.any((event) => event.entityType == 'receipt_reconcile' &&
          event.action == RealtimeAction.delete && event.affectsId(id))) {
        _markRemoved();
      } else if (_previewing || _applying || _undoing || _uploading) {
        _refreshAfterWrite = true;
      } else {
        _loadItemById(id, silent: true);
      }
    });
  }

  void _markRemoved() {
    ++_itemRequest;
    setState(() {
      _pendingRemote = null;
      _unavailable = true;
      _loading = false;
      _refreshing = false;
      _error = 'Чек удалён на другом устройстве. Сохранение недоступно.';
    });
  }

  void _afterWrite() {
    if (!mounted || !_refreshAfterWrite || _unavailable) return;
    _refreshAfterWrite = false;
    _reloadCurrentItem(silent: true);
  }

  void _clearServiceRows() {
    for (final row in _serviceRows) {
      row.dispose();
    }
    _serviceRows.clear();
  }

  void _hydrateEditorsFromItem(ReceiptReconcileItemModel item) {
    _accountIdCtrl.text = item.accountId?.toString() ??
        (widget.accountId?.toString() ?? '');
    _noticeCtrl.text = item.effectiveNoticeNumber ?? '';
    _paymentDateCtrl.text = item.effectivePaymentDate ?? '';
    _periodFromCtrl.text = item.effectivePeriodFrom ?? '';
    _periodToCtrl.text = item.effectivePeriodTo ?? '';
    final total = item.effectiveTotalPaid;
    _totalPaidCtrl.text = total != null ? total.toStringAsFixed(2) : '';
    _roundingMode = item.roundingMode;

    _clearServiceRows();
    for (final line in item.effectiveServices) {
      _serviceRows.add(
        _EditableServiceRow(
          service: line.service,
          label: line.label,
          rate: line.rate,
          monthlyCharge: line.monthlyCharge,
          paidAmount: line.paidAmount,
        ),
      );
    }
    _editorBaseline = _editorState();
    _pendingRemote = null;
    _unavailable = false;
  }

  Future<void> _loadItemById(int itemId, {bool silent = false}) async {
    final request = ++_itemRequest;
    if (silent) setState(() => _refreshing = true);
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final service = ref.read(receiptReconcileServiceProvider);
      final fetched = await service.getItem(itemId);
      if (!mounted || request != _itemRequest) return;
      setState(() {
        _refreshing = false;
        _loading = false;
        final previous = _currentItem;
        if (silent && previous?.id == itemId && _editorBaseline != null &&
            _editorBaseline != _editorState()) {
          if (previous!.updatedAt == null || previous.updatedAt != fetched.updatedAt ||
              previous.status != fetched.status) {
            _pendingRemote = fetched;
            _conflictMessage = 'Чек изменён на другом устройстве. Черновик сохранён. '
                'Загрузите новую версию или пересчитайте ваш ввод.';
          }
          return;
        }
        if (!silent) _conflictMessage = null;
        if (_items.isEmpty) {
          _items.add(fetched);
          _selectedIndex = 0;
        } else {
          final idx = _items.indexWhere((e) => e.id == fetched.id);
          if (idx >= 0) {
            _items[idx] = fetched;
          } else {
            _items.add(fetched);
            _selectedIndex = _items.length - 1;
          }
        }
        _loading = false;
        _hydrateEditorsFromItem(_currentItem!);
      });
    } catch (e) {
      if (!mounted || request != _itemRequest) return;
      if (e is DioException && e.response?.statusCode == 404) {
        _markRemoved();
        return;
      }
      setState(() {
        _refreshing = false;
        _loading = false;
        _error = ReceiptReconcileService.extractErrorMessage(e);
      });
    }
  }

  Future<void> _reloadCurrentItem({bool silent = false}) async {
    final item = _currentItem;
    if (item == null) return;
    await _loadItemById(item.id, silent: silent);
  }

  /// Строит `edited_payload` из текущих полей формы оператора.
  Map<String, dynamic> _buildEditedPayload() {
    final map = <String, dynamic>{};
    final accId = int.tryParse(_accountIdCtrl.text.trim());
    if (accId != null && accId > 0) {
      map['account_id'] = accId;
    }
    final notice = _noticeCtrl.text.trim();
    if (notice.isNotEmpty) map['notice_number'] = notice;
    final payDate = _paymentDateCtrl.text.trim();
    if (payDate.isNotEmpty) map['payment_date'] = payDate;
    final pFrom = _periodFromCtrl.text.trim();
    if (pFrom.isNotEmpty) map['period_from'] = pFrom;
    final pTo = _periodToCtrl.text.trim();
    if (pTo.isNotEmpty) map['period_to'] = pTo;

    if (_serviceRows.isNotEmpty) {
      final svcs = <Map<String, dynamic>>[];
      double svcSum = 0.0;
      for (final row in _serviceRows) {
        final parsed = double.tryParse(
              row.paidCtrl.text.trim().replaceAll(' ', '').replaceAll(',', '.'),
            ) ??
            0.0;
        svcSum += parsed;
        svcs.add({
          'service': row.service,
          'label': row.label,
          if (row.rate != null) 'rate': row.rate,
          if (row.monthlyCharge != null) 'monthly_charge': row.monthlyCharge,
          'paid_amount': parsed,
        });
      }
      map['services'] = svcs;
      final explicitTotal = double.tryParse(
        _totalPaidCtrl.text.trim().replaceAll(' ', '').replaceAll(',', '.'),
      );
      map['total_paid'] = explicitTotal ?? double.parse(svcSum.toStringAsFixed(2));
    } else {
      final explicitTotal = double.tryParse(
        _totalPaidCtrl.text.trim().replaceAll(' ', '').replaceAll(',', '.'),
      );
      if (explicitTotal != null) {
        map['total_paid'] = explicitTotal;
      }
    }
    return map;
  }

  Future<List<PickedReceiptFile>?> _pickFiles() async {
    if (widget.filePickerOverride != null) {
      return widget.filePickerOverride!();
    }
    final res = await FilePicker.pickFiles(
      allowMultiple: true,
      withData: true,
      type: FileType.custom,
      allowedExtensions: kReceiptReconcileAllowedExtensions,
    );
    if (!mounted || res == null || res.files.isEmpty) return null;
    final picked = <PickedReceiptFile>[];
    for (final f in res.files) {
      final bytes = f.bytes;
      if (bytes == null || bytes.isEmpty) {
        setState(() {
          _error =
              'Не удалось прочитать байты файла «${f.name}». Попробуйте выбрать файл заново.';
        });
        return null;
      }
      picked.add(PickedReceiptFile(bytes: bytes, filename: f.name));
    }
    return picked;
  }

  Future<void> _onPickAndScan() async {
    if (_isBusy) return;
    setState(() {
      _error = null;
      _dropNotice = null;
      _conflictMessage = null;
    });

    final picked = await _pickFiles();
    if (picked == null || picked.isEmpty || !mounted) return;

    // Клиентская проверка лимита 25 МБ на каждый файл до отправки
    for (final f in picked) {
      if (f.bytes.length > kReceiptReconcileMaxFileBytes) {
        final mb = (f.bytes.length / (1024 * 1024)).toStringAsFixed(1);
        setState(() {
          _error =
              'Файл «${f.filename}» ($mb МБ) превышает максимальный лимит 25 МБ.';
        });
        return;
      }
    }

    await _scanPickedFiles(picked);
  }

  Future<void> _onFilesDropped(DroppedReceiptExtractionResult result) async {
    if (_isBusy || !mounted) return;
    final notice = result.buildNoticeMessage();
    if (result.files.isEmpty) {
      setState(() {
        _dropNotice = null;
        _error = notice ??
            'Не найдено подходящих файлов чеков (JPG, PNG, WEBP, PDF до 25 МБ).';
      });
      return;
    }
    setState(() {
      _error = null;
      _conflictMessage = null;
      _dropNotice = notice;
    });
    await _scanPickedFiles(result.files);
  }

  Future<void> _scanPickedFiles(List<PickedReceiptFile> picked) async {
    if (picked.isEmpty || !mounted) return;

    final totalChunks =
        (picked.length + _maxFilesPerScanRequest - 1) ~/ _maxFilesPerScanRequest;
    setState(() {
      _uploading = true;
      _uploadProgress = 0.0;
      _uploadChunkStatus = totalChunks > 1
          ? 'Загрузка пачки 1 из $totalChunks (${picked.length} файлов)...'
          : null;
      _error = null;
    });

    final scannedItems = <ReceiptReconcileItemModel>[];
    try {
      final service = ref.read(receiptReconcileServiceProvider);
      final note = _noteCtrl.text.trim().isEmpty ? null : _noteCtrl.text.trim();
      for (var chunkIdx = 0; chunkIdx < totalChunks; chunkIdx++) {
        final start = chunkIdx * _maxFilesPerScanRequest;
        final end = (start + _maxFilesPerScanRequest > picked.length)
            ? picked.length
            : start + _maxFilesPerScanRequest;
        final slice = picked.sublist(start, end);

        if (mounted && totalChunks > 1) {
          setState(() {
            _uploadProgress = 0.0;
            _uploadChunkStatus =
                'Загрузка пачки ${chunkIdx + 1} из $totalChunks (${slice.length} файлов)...';
          });
        }

        final resp = await service.scanReceipts(
          files: [
            for (final f in slice) (bytes: f.bytes, filename: f.filename),
          ],
          accountId: widget.accountId,
          note: note,
          onSendProgress: (sent, total) {
            if (!mounted || total <= 0) return;
            setState(() => _uploadProgress = sent / total);
          },
        );
        scannedItems.addAll(resp.items);
      }

      if (!mounted) return;
      setState(() {
        _uploading = false;
        _uploadProgress = null;
        _uploadChunkStatus = null;
        _items
          ..clear()
          ..addAll(scannedItems);
        _selectedIndex = 0;
        _showUploadCard = false;
        if (_currentItem != null) {
          _hydrateEditorsFromItem(_currentItem!);
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _uploading = false;
        _uploadProgress = null;
        _uploadChunkStatus = null;
        if (scannedItems.isNotEmpty) {
          _items
            ..clear()
            ..addAll(scannedItems);
          _selectedIndex = 0;
          _showUploadCard = false;
          if (_currentItem != null) {
            _hydrateEditorsFromItem(_currentItem!);
          }
        }
        _error = ReceiptReconcileService.extractErrorMessage(e);
      });
    }
  }

  Future<void> _recalculatePreview({ReceiptRoundingMode? overrideMode}) async {
    final item = _currentItem;
    if (item == null || _isBusy || !_canWrite) return;

    final nextMode = overrideMode ?? _roundingMode;
    setState(() {
      _roundingMode = nextMode;
      _previewing = true;
      _error = null;
      _conflictMessage = null;
    });

    try {
      final service = ref.read(receiptReconcileServiceProvider);
      final resp = await service.previewItem(
        item.id,
        editedPayload: _buildEditedPayload(),
        roundingMode: nextMode.apiValue,
      );
      if (!mounted) return;
      setState(() {
        _items[_selectedIndex] = resp.item;
        _previewing = false;
        _hydrateEditorsFromItem(resp.item);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _previewing = false;
        _error = ReceiptReconcileService.extractErrorMessage(e);
      });
    } finally {
      _afterWrite();
    }
  }

  Future<void> _applyCurrentItem() async {
    final item = _currentItem;
    if (item == null || _isBusy || !_canWrite || !item.canApply) return;

    setState(() {
      _applying = true;
      _error = null;
      _conflictMessage = null;
    });

    try {
      final service = ref.read(receiptReconcileServiceProvider);
      final resp = await service.applyItem(
        item.id,
        editedPayload: _buildEditedPayload(),
        roundingMode: _roundingMode.apiValue,
        ifUnmodifiedSince: item.updatedAt,
      );
      if (!mounted) return;
      setState(() {
        _items[_selectedIndex] = resp.item;
        _applying = false;
        _hydrateEditorsFromItem(resp.item);
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Сверка #${resp.item.id} применена (затронуто ПД: ${resp.affectedDocIds.length}).',
          ),
          backgroundColor: AppTheme.green(context),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      if (ReceiptReconcileService.isConflictError(e)) {
        final msg = ReceiptReconcileService.extractErrorMessage(e);
        setState(() {
          _applying = false;
          _conflictMessage =
              'Конфликт версий (409): $msg. Карточка обновлена с сервера — проверьте состояние перед повтором.';
        });
        await _reloadCurrentItem(silent: true);
      } else {
        setState(() {
          _applying = false;
          _error = ReceiptReconcileService.extractErrorMessage(e);
        });
      }
    } finally {
      _afterWrite();
    }
  }

  Future<void> _confirmAndUndoCurrentItem() async {
    final item = _currentItem;
    if (item == null || _isBusy || !_canWrite || !item.canUndo) return;

    final reason = await confirmReceiptUndo(
      context,
      confirmKey: const Key('receipt_reconcile_undo_confirm_btn'),
      description: 'Сверка №${item.id} (${item.fileOriginalName})',
    );
    if (reason == null || !mounted || !_canWrite || !identical(item, _currentItem)) return;

    setState(() {
      _undoing = true;
      _error = null;
      _conflictMessage = null;
    });

    try {
      final service = ref.read(receiptReconcileServiceProvider);
      final resp = await service.undoItem(
        item.id,
        reason: reason,
        ifUnmodifiedSince: item.updatedAt,
      );
      if (!mounted) return;
      setState(() {
        _items[_selectedIndex] = resp.item;
        _undoing = false;
        _hydrateEditorsFromItem(resp.item);
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Сверка #${resp.item.id} откачена (восстановлено ПД: ${resp.restoredDocIds.length}).',
          ),
          backgroundColor: AppTheme.orange(context),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      if (ReceiptReconcileService.isConflictError(e)) {
        final msg = ReceiptReconcileService.extractErrorMessage(e);
        setState(() {
          _undoing = false;
          _conflictMessage =
              'Откат заблокирован (409 Conflict): $msg';
        });
        await _reloadCurrentItem(silent: true);
      } else {
        setState(() {
          _undoing = false;
          _error = ReceiptReconcileService.extractErrorMessage(e);
        });
      }
    } finally {
      _afterWrite();
    }
  }

  void _openOriginalScan(ReceiptReconcileItemModel item) {
    final service = ref.read(receiptReconcileServiceProvider);
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PrivateDocumentViewerScreen(
          title: 'Скан чека #${item.id}',
          filename: item.fileOriginalName,
          mimeType: item.fileMimeType,
          loadBytes: () async {
            final dl = await service.downloadItemFile(
              item.id,
              inline: true,
              fallbackFilename: item.fileOriginalName,
              fallbackMimeType: item.fileMimeType,
            );
            return dl.bytes;
          },
        ),
      ),
    );
  }

  void _addServiceRowDialog() {
    const options = [
      'maintenance',
      'odn_electricity',
      'heating',
      'hot_water',
      'cold_water',
      'wastewater',
      'electricity',
      'gas',
      'garbage',
      'capital_repair',
      'intercom',
    ];
    final existingCodes = _serviceRows.map((e) => e.service).toSet();
    final available =
        options.where((code) => !existingCodes.contains(code)).toList();
    if (available.isEmpty) return;

    showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(
              title: Text(
                'Добавить услугу из чека',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
            for (final code in available)
              ListTile(
                title: Text(receiptServiceLabelRu(code)),
                subtitle: Text(code),
                onTap: () => Navigator.of(ctx).pop(code),
              ),
          ],
        ),
      ),
    ).then((selected) {
      if (selected == null || !mounted) return;
      setState(() {
        _serviceRows.add(
          _EditableServiceRow(
            service: selected,
            label: receiptServiceLabelRu(selected),
            paidAmount: 0.0,
          ),
        );
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final perms = ref.watch(permissionStateProvider);
    final canRead = perms.hasPermission(PermissionKey.receiptReconcileRead);
    final canScan = perms.hasPermission(PermissionKey.receiptReconcileScan);
    final canApply = perms.hasPermission(PermissionKey.receiptReconcileApply);
    final canUndo = perms.hasPermission(PermissionKey.receiptReconcileUndo);

    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final bgColor =
        isDark ? AppTheme.secondaryDarkBackground : AppTheme.lightBackground;

    return Container(
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: Column(
        children: [
          _buildHeader(context, cs, canScan: canScan),
          const Divider(height: 1),
          Expanded(
            child: (!canRead && !canScan)
                ? IosEmptyState(
                    icon: Icons.lock_outline_rounded,
                    iconColor: AppTheme.orange(context),
                    title: 'Нет доступа к сверке по чекам',
                    subtitle:
                        'Требуется право «receipt_reconcile.read» или «receipt_reconcile.scan».',
                  )
                : _loading
                    ? const Center(child: CircularProgressIndicator())
                    : ListView(
                        controller: widget.scrollController,
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                        children: [
                          if (_conflictMessage != null)
                            _buildConflictBanner(context),
                          if (_error != null) _buildErrorBanner(context),
                          if (_dropNotice != null)
                            _buildDropNoticeBanner(context),
                          if (_items.length > 1) _buildBatchItemSwitcher(context),
                          if (_showUploadCard || _currentItem == null)
                            _buildStep1UploadCard(context, canScan: canScan),
                          if (_currentItem != null) ...[
                            _buildStep2ScanAndFieldsCard(
                              context,
                              _currentItem!,
                              canScan: canScan,
                            ),
                            const SizedBox(height: 12),
                            _buildStep3DiffCard(
                              context,
                              _currentItem!,
                              canScan: canScan,
                            ),
                            const SizedBox(height: 12),
                            _buildStep4ActionsCard(
                              context,
                              _currentItem!,
                              canApply: canApply,
                              canUndo: canUndo,
                            ),
                          ],
                        ],
                      ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader(
    BuildContext context,
    ColorScheme cs, {
    required bool canScan,
  }) {
    final subtitleParts = <String>[];
    if (widget.accountNumber != null && widget.accountNumber!.isNotEmpty) {
      subtitleParts.add('ЛС ${widget.accountNumber}');
    } else if (_currentItem?.effectiveAccountNumber != null) {
      subtitleParts.add('ЛС ${_currentItem!.effectiveAccountNumber}');
    }
    if (widget.fio != null && widget.fio!.isNotEmpty) {
      subtitleParts.add(widget.fio!);
    } else if (_currentItem?.effectivePayerName != null) {
      subtitleParts.add(_currentItem!.effectivePayerName!);
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 10, 10),
      child: Column(
        children: [
          Container(
            width: 38,
            height: 4,
            margin: const EdgeInsets.only(bottom: 10),
            decoration: BoxDecoration(
              color: cs.onSurface.withAlpha(55),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Row(
            children: [
              IosSquircleIcon(
                icon: Icons.document_scanner_rounded,
                color: AppTheme.accent(context),
                size: 38,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Сверка по чеку (QR + OCR)',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (subtitleParts.isNotEmpty)
                      Text(
                        subtitleParts.join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: cs.onSurface.withAlpha(160),
                        ),
                      ),
                  ],
                ),
              ),
              if (_currentItem != null && canScan && !_showUploadCard)
                IconButton(
                  tooltip: 'Загрузить ещё чеки',
                  icon: const Icon(Icons.add_photo_alternate_outlined),
                  onPressed: _isBusy
                      ? null
                      : () => setState(() => _showUploadCard = true),
                ),
              IconButton(
                tooltip: 'Закрыть',
                icon: const Icon(Icons.close_rounded),
                onPressed: () => Navigator.of(context).pop(_currentItem),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildConflictBanner(BuildContext context) {
    final red = AppTheme.orange(context);
    return Container(
      key: const Key('receipt_reconcile_conflict_banner'),
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: red.withAlpha(28),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: red.withAlpha(130)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.sync_problem_rounded, color: red, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _conflictMessage!,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (_pendingRemote != null && _pendingRemote!.canApply)
            TextButton(
              onPressed: _isBusy ? null : () {
                setState(() {
                  _items[_selectedIndex] = _pendingRemote!;
                  _pendingRemote = null;
                  _conflictMessage = null;
                });
                _recalculatePreview();
              },
              child: const Text('Пересчитать мой ввод'),
            ),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton.tonalIcon(
              onPressed: _isBusy ? null : () => _reloadCurrentItem(),
              icon: const Icon(Icons.refresh_rounded, size: 16),
              label: const Text('Обновить актуальное состояние'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildErrorBanner(BuildContext context) {
    final red = AppTheme.red(context);
    return Container(
      key: const Key('receipt_reconcile_error_banner'),
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: red.withAlpha(24),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: red.withAlpha(120)),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, color: red, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _error!,
              style: TextStyle(
                fontSize: 13,
                color: red,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDropNoticeBanner(BuildContext context) {
    final orange = AppTheme.orange(context);
    return Container(
      key: const Key('receipt_reconcile_drop_notice'),
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: orange.withAlpha(24),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: orange.withAlpha(110)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline_rounded, color: orange, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _dropNotice!,
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.close_rounded, size: 16),
            onPressed: () => setState(() => _dropNotice = null),
          ),
        ],
      ),
    );
  }

  Widget _buildBatchItemSwitcher(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: SizedBox(
        height: 40,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: _items.length,
          separatorBuilder: (_, _) => const SizedBox(width: 8),
          itemBuilder: (ctx, i) {
            final item = _items[i];
            final selected = i == _selectedIndex;
            final color = item.status.color(ctx);
            return ChoiceChip(
              selected: selected,
              avatar: Icon(item.status.icon, size: 16, color: color),
              label: Text(
                '#${item.id} · ${item.status.shortLabel}',
                style: const TextStyle(fontSize: 12.5),
              ),
              onSelected: _isBusy
                  ? null
                  : (_) {
                      setState(() {
                        ++_itemRequest;
                        _selectedIndex = i;
                        _conflictMessage = null;
                        _error = null;
                        _hydrateEditorsFromItem(item);
                      });
                    },
            );
          },
        ),
      ),
    );
  }

  Widget _buildCard(BuildContext context, {required Widget child, Key? key}) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      key: key,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isDark ? AppTheme.tertiaryDarkBackground : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: Theme.of(context).colorScheme.onSurface.withAlpha(22),
        ),
      ),
      child: child,
    );
  }

  Widget _buildStepHeader(
    BuildContext context, {
    required String step,
    required String title,
    Widget? trailing,
  }) {
    final accent = AppTheme.accent(context);
    return Row(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: accent.withAlpha(28),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            step,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: accent,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            title,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        ?trailing,
      ],
    );
  }

  // ── Шаг 1: Загрузка сканов ───────────────────────────────────────────────

  Widget _buildStep1UploadCard(
    BuildContext context, {
    required bool canScan,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: _buildCard(
        context,
        key: const Key('receipt_reconcile_step1_card'),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildStepHeader(
              context,
              step: 'Шаг 1',
              title: 'Загрузка фото или PDF чеков',
            ),
            const SizedBox(height: 8),
            Text(
              'Поддерживаются JPG, PNG, WEBP и PDF (до 25 МБ на файл). '
              'Движок извлечёт ГОСТ-QR ST00012, распознает таблицу услуг, восстановит обрезанные цифры и отделит рукописные заметки.',
              style: TextStyle(
                fontSize: 12.5,
                color: cs.onSurface.withAlpha(170),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _noteCtrl,
              enabled: canScan && !_uploading,
              decoration: const InputDecoration(
                labelText: 'Комментарий к загрузке (необязательно)',
                hintText: 'Например: чеки за ноябрь от жильца кв. 120',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            if (_uploading) ...[
              LinearProgressIndicator(value: _uploadProgress),
              const SizedBox(height: 8),
              Text(
                _uploadChunkStatus != null
                    ? _uploadChunkStatus!
                    : (_uploadProgress != null && _uploadProgress! < 1.0
                        ? 'Загрузка сканов: ${(_uploadProgress! * 100).round()}%...'
                        : 'Распознавание QR + OCR и построение Diff-превью...'),
                style: TextStyle(
                  fontSize: 12.5,
                  color: AppTheme.accent(context),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ] else
              ReceiptFileDropZone(
                compact: true,
                enabled: canScan && !_isBusy,
                isBusy: _isBusy,
                buttonKey: const Key('receipt_reconcile_upload_btn'),
                title: canScan
                    ? 'Перетащите чеки или папку сюда мышкой'
                    : 'Нет права «receipt_reconcile.scan»',
                buttonLabel: canScan
                    ? 'Выбрать скан(ы) чеков и распознать'
                    : 'Нет права «receipt_reconcile.scan»',
                onTapPick: _onPickAndScan,
                onFilesDropped: _onFilesDropped,
              ),
          ],
        ),
      ),
    );
  }

  // ── Шаг 2: Просмотр скана, рукописные заметки, валидатор и поля ──────────

  Widget _buildStep2ScanAndFieldsCard(
    BuildContext context,
    ReceiptReconcileItemModel item, {
    required bool canScan,
  }) {
    final cs = Theme.of(context).colorScheme;
    final statusColor = item.status.color(context);
    final editable = canScan && item.status != ReceiptReconcileStatus.applied && !_isBusy;
    final confidencePct =
        item.confidence != null ? '${(item.confidence! * 100).round()}%' : '—';
    final sizeKb = (item.fileSizeBytes / 1024).toStringAsFixed(0);
    final corrections = item.mathValidation?.corrections ?? const [];
    final allWarnings = item.allWarnings;

    return _buildCard(
      context,
      key: const Key('receipt_reconcile_step2_card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildStepHeader(
            context,
            step: 'Шаг 2',
            title: 'Распознанные данные чека #${item.id}',
            trailing: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: statusColor.withAlpha(28),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(item.status.icon, size: 14, color: statusColor),
                  const SizedBox(width: 4),
                  Text(
                    item.status.label,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: statusColor,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),

          // Строка файла + движок OCR + уверенность + кнопка просмотра оригинала
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Chip(
                avatar: const Icon(Icons.insert_drive_file_outlined, size: 16),
                label: Text(
                  '${item.fileOriginalName} ($sizeKb КБ)',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
              Chip(
                avatar: const Icon(Icons.psychology_alt_outlined, size: 16),
                label: Text(
                  'OCR: ${item.ocrEngine ?? "—"} · $confidencePct',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
              if (item.scenario != null)
                Chip(
                  avatar: const Icon(Icons.route_rounded, size: 16),
                  label: Text(
                    item.scenario!.shortLabel,
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              if (item.hasFile)
                OutlinedButton.icon(
                  key: const Key('receipt_reconcile_open_scan_btn'),
                  onPressed: () => _openOriginalScan(item),
                  icon: const Icon(Icons.visibility_rounded, size: 16),
                  label: const Text('Открыть скан'),
                ),
            ],
          ),

          // Отдельно выделенный предупреждающий блок «Рукописная заметка на чеке»
          if ((item.handwrittenNotes ?? '').trim().isNotEmpty) ...[
            const SizedBox(height: 12),
            Container(
              key: const Key('receipt_reconcile_handwritten_box'),
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppTheme.orange(context).withAlpha(26),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: AppTheme.orange(context).withAlpha(140),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.edit_note_rounded,
                        color: AppTheme.orange(context),
                        size: 20,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        'Рукописная заметка на чеке',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: AppTheme.orange(context),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '«${item.handwrittenNotes!.trim()}»',
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Рукописная пометка изолирована и НЕ подменила печатную сумму чека. Сверьте с оригиналом скана перед применением.',
                    style: TextStyle(
                      fontSize: 12,
                      color: cs.onSurface.withAlpha(180),
                    ),
                  ),
                ],
              ),
            ),
          ],

          // Блок математических автокоррекций и предупреждений валидатора
          if (corrections.isNotEmpty || allWarnings.isNotEmpty) ...[
            const SizedBox(height: 12),
            Container(
              key: const Key('receipt_reconcile_warnings_box'),
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: cs.surfaceContainerHighest.withAlpha(110),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: cs.onSurface.withAlpha(30)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Проверки валидатора и предупреждения',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 6),
                  for (final corr in corrections)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.auto_fix_high_rounded,
                            size: 16,
                            color: AppTheme.accent(context),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              'Автокоррекция: ${corr.displaySummary}',
                              style: const TextStyle(fontSize: 12.5),
                            ),
                          ),
                        ],
                      ),
                    ),
                  for (final w in allWarnings)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            w.isError
                                ? Icons.error_rounded
                                : (w.isInfo
                                    ? Icons.info_outline_rounded
                                    : Icons.warning_amber_rounded),
                            size: 16,
                            color: w.isError
                                ? AppTheme.red(context)
                                : (w.isInfo
                                    ? AppTheme.accent(context)
                                    : AppTheme.orange(context)),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              w.message,
                              style: const TextStyle(fontSize: 12.5),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],

          const SizedBox(height: 14),
          const Text(
            'Поля для сверки (можно уточнить вручную)',
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),

          Row(
            children: [
              Expanded(
                child: TextField(
                  key: const Key('receipt_reconcile_account_id_field'),
                  controller: _accountIdCtrl,
                  enabled: editable,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: 'ID ЛС',
                    hintText: item.accountId == null ? 'Укажите ID ЛС' : null,
                    isDense: true,
                    border: const OutlineInputBorder(),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  key: const Key('receipt_reconcile_notice_field'),
                  controller: _noticeCtrl,
                  enabled: editable,
                  decoration: const InputDecoration(
                    labelText: 'Извещение №',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: const Key('receipt_reconcile_pay_date_field'),
                  controller: _paymentDateCtrl,
                  enabled: editable,
                  decoration: const InputDecoration(
                    labelText: 'Дата оплаты',
                    hintText: 'YYYY-MM-DD',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  key: const Key('receipt_reconcile_total_paid_field'),
                  controller: _totalPaidCtrl,
                  enabled: editable,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                    labelText: 'Итого оплачено (₽)',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: const Key('receipt_reconcile_period_from_field'),
                  controller: _periodFromCtrl,
                  enabled: editable,
                  decoration: const InputDecoration(
                    labelText: 'Период с',
                    hintText: 'YYYY-MM-DD',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  key: const Key('receipt_reconcile_period_to_field'),
                  controller: _periodToCtrl,
                  enabled: editable,
                  decoration: const InputDecoration(
                    labelText: 'Период по',
                    hintText: 'YYYY-MM-DD',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
            ],
          ),

          const SizedBox(height: 12),
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Услуги на чеке',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                ),
              ),
              if (editable)
                TextButton.icon(
                  onPressed: _addServiceRowDialog,
                  icon: const Icon(Icons.add_rounded, size: 16),
                  label: const Text('Добавить услугу'),
                ),
            ],
          ),
          if (_serviceRows.isEmpty)
            Text(
              'Строки услуг не распознаны — добавьте вручную или укажите общую сумму.',
              style: TextStyle(fontSize: 12, color: cs.onSurface.withAlpha(150)),
            )
          else
            for (var i = 0; i < _serviceRows.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _serviceRows[i].label,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (_serviceRows[i].rate != null ||
                              _serviceRows[i].monthlyCharge != null)
                            Text(
                              [
                                if (_serviceRows[i].rate != null)
                                  'тариф ${_serviceRows[i].rate!.toStringAsFixed(2)}',
                                if (_serviceRows[i].monthlyCharge != null)
                                  '${_serviceRows[i].monthlyCharge!.toStringAsFixed(2)} ₽/мес',
                              ].join(' · '),
                              style: TextStyle(
                                fontSize: 11.5,
                                color: cs.onSurface.withAlpha(150),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 2,
                      child: TextField(
                        key: Key('receipt_reconcile_svc_${_serviceRows[i].service}'),
                        controller: _serviceRows[i].paidCtrl,
                        enabled: editable,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: const InputDecoration(
                          labelText: 'Оплата ₽',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                  ],
                ),
              ),

          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              key: const Key('receipt_reconcile_recalc_btn'),
              onPressed: editable && _canWrite ? () => _recalculatePreview() : null,
              icon: _previewing
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.calculate_outlined, size: 18),
              label: const Text('Пересчитать Diff'),
            ),
          ),
        ],
      ),
    );
  }

  // ── Шаг 3: Diff «Сейчас в базе → Станет после сверки» ────────────────────

  Widget _buildStep3DiffCard(
    BuildContext context,
    ReceiptReconcileItemModel item, {
    required bool canScan,
  }) {
    final diff = item.diffPreview;
    final cs = Theme.of(context).colorScheme;
    final editable = canScan && item.status != ReceiptReconcileStatus.applied && !_isBusy;

    return _buildCard(
      context,
      key: const Key('receipt_reconcile_diff_card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildStepHeader(
            context,
            step: 'Шаг 3',
            title: 'Diff: Сейчас в базе → Станет после сверки',
          ),
          const SizedBox(height: 10),
          if (diff == null)
            Text(
              'Diff-превью ещё не рассчитано. Проверьте привязку ЛС и нажмите «Пересчитать Diff».',
              style: TextStyle(fontSize: 13, color: cs.onSurface.withAlpha(165)),
            )
          else ...[
            // Сводка периода и аванса Before → After
            _buildDiffSummaryRow(
              context,
              label: 'Закрытый период',
              before: diff.before.closedPeriodLabel ?? '—',
              after: diff.after.closedPeriodLabel ?? '—',
            ),
            const SizedBox(height: 6),
            _buildDiffSummaryRow(
              context,
              label: 'Итоговый остаток / долг',
              before: '${diff.before.debtEnd.toStringAsFixed(2)} ₽',
              after: '${diff.after.debtEnd.toStringAsFixed(2)} ₽',
            ),
            const SizedBox(height: 6),
            _buildDiffSummaryRow(
              context,
              label: 'Аванс на след. месяц',
              before: '${diff.before.advanceAmount.toStringAsFixed(2)} ₽',
              after: '${diff.after.advanceAmount.toStringAsFixed(2)} ₽',
            ),

            // Сравнение по услугам
            if (diff.before.services.isNotEmpty ||
                diff.after.services.isNotEmpty) ...[
              const SizedBox(height: 12),
              const Text(
                'По услугам (Долг нач. / Оплачено / Остаток)',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              for (final svcCode in {
                ...diff.before.services.keys,
                ...diff.after.services.keys,
              })
                _buildServiceDiffTile(
                  context,
                  svcCode: svcCode,
                  before: diff.before.services[svcCode],
                  after: diff.after.services[svcCode],
                ),
            ],

            // Пошаговый список plannedSteps
            if (diff.plannedSteps.isNotEmpty) ...[
              const SizedBox(height: 12),
              const Text(
                'План изменений (атомарная транзакция)',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              for (var i = 0; i < diff.plannedSteps.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 5),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      CircleAvatar(
                        radius: 10,
                        backgroundColor: AppTheme.accent(context).withAlpha(32),
                        child: Text(
                          '${i + 1}',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: AppTheme.accent(context),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          diff.plannedSteps[i].description,
                          style: const TextStyle(fontSize: 12.5),
                        ),
                      ),
                    ],
                  ),
                ),
            ],

            // Пояснения на русском
            if (diff.explanations.isNotEmpty) ...[
              const SizedBox(height: 10),
              const Text(
                'Пояснения',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              for (final exp in diff.explanations)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    '• $exp',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: cs.onSurface.withAlpha(190),
                    ),
                  ),
                ),
            ],

            // Переключатель режима копеек округления (roundingMode)
            const SizedBox(height: 14),
            const Text(
              'Режим копеек округления',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                ChoiceChip(
                  key: const Key('receipt_reconcile_rounding_advance'),
                  selected: _roundingMode == ReceiptRoundingMode.advance,
                  label: Text(ReceiptRoundingMode.advance.shortLabel),
                  onSelected: editable
                      ? (selected) {
                          if (selected &&
                              _roundingMode != ReceiptRoundingMode.advance) {
                            _recalculatePreview(
                              overrideMode: ReceiptRoundingMode.advance,
                            );
                          }
                        }
                      : null,
                ),
                ChoiceChip(
                  key: const Key('receipt_reconcile_rounding_writeoff'),
                  selected: _roundingMode == ReceiptRoundingMode.writeoff,
                  label: Text(ReceiptRoundingMode.writeoff.label),
                  onSelected: editable
                      ? (selected) {
                          if (selected &&
                              _roundingMode != ReceiptRoundingMode.writeoff) {
                            _recalculatePreview(
                              overrideMode: ReceiptRoundingMode.writeoff,
                            );
                          }
                        }
                      : null,
                ),
              ],
            ),

            // Блокировка для duplicate / canApply == false
            if (item.isDuplicate || !diff.canApply) ...[
              const SizedBox(height: 12),
              Container(
                key: const Key('receipt_reconcile_duplicate_lock'),
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: (item.isDuplicate
                          ? AppTheme.systemPurple
                          : AppTheme.orange(context))
                      .withAlpha(24),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: (item.isDuplicate
                            ? AppTheme.systemPurple
                            : AppTheme.orange(context))
                        .withAlpha(120),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      item.isDuplicate
                          ? Icons.content_copy_rounded
                          : Icons.block_rounded,
                      size: 18,
                      color: item.isDuplicate
                          ? AppTheme.systemPurple
                          : AppTheme.orange(context),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        item.isDuplicate
                            ? 'Дубль заблокирован: этот чек или идентичная корректная оплата уже учтены в базе.'
                            : 'Применение недоступно: нет готового плана изменений. Проверьте привязку ЛС и поля выше.',
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildDiffSummaryRow(
    BuildContext context, {
    required String label,
    required String before,
    required String after,
  }) {
    final cs = Theme.of(context).colorScheme;
    final changed = before != after;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withAlpha(90),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Expanded(
            flex: 3,
            child: Text(
              label,
              style: TextStyle(fontSize: 12.5, color: cs.onSurface.withAlpha(180)),
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(
              before,
              textAlign: TextAlign.right,
              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
            ),
          ),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 6),
            child: Icon(Icons.arrow_forward_rounded, size: 14),
          ),
          Expanded(
            flex: 2,
            child: Text(
              after,
              textAlign: TextAlign.right,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: changed ? AppTheme.green(context) : cs.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildServiceDiffTile(
    BuildContext context, {
    required String svcCode,
    ReceiptDiffServiceBalance? before,
    ReceiptDiffServiceBalance? after,
  }) {
    final cs = Theme.of(context).colorScheme;
    final bStart = (before?.debtStart ?? 0.0).toStringAsFixed(2);
    final aStart = (after?.debtStart ?? 0.0).toStringAsFixed(2);
    final bPaid = (before?.paid ?? 0.0).toStringAsFixed(2);
    final aPaid = (after?.paid ?? 0.0).toStringAsFixed(2);
    final bEnd = (before?.debtEnd ?? 0.0).toStringAsFixed(2);
    final aEnd = (after?.debtEnd ?? 0.0).toStringAsFixed(2);

    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: cs.onSurface.withAlpha(24)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            receiptServiceLabelRu(svcCode),
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 4),
          Text(
            'Долг нач.: $bStart → $aStart ₽ · Оплачено: $bPaid → $aPaid ₽ · Остаток: $bEnd → $aEnd ₽',
            style: TextStyle(fontSize: 12, color: cs.onSurface.withAlpha(190)),
          ),
        ],
      ),
    );
  }

  // ── Шаг 4: Применение и Откат (Apply / Undo) ────────────────────────────

  Widget _buildStep4ActionsCard(
    BuildContext context,
    ReceiptReconcileItemModel item, {
    required bool canApply,
    required bool canUndo,
  }) {
    final green = AppTheme.green(context);
    final red = AppTheme.red(context);
    final isApplied = item.status == ReceiptReconcileStatus.applied;

    return _buildCard(
      context,
      key: const Key('receipt_reconcile_step4_card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildStepHeader(
            context,
            step: 'Шаг 4',
            title: isApplied ? 'Сверка применена' : 'Применение сверки',
          ),
          const SizedBox(height: 10),
          if (isApplied) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: green.withAlpha(24),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: green.withAlpha(110)),
              ),
              child: Row(
                children: [
                  Icon(Icons.check_circle_rounded, color: green, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Изменения применены атомарно'
                      '${item.appliedDocIds.isNotEmpty ? " (документов: ${item.appliedDocIds.length})" : ""}.',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: green,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            if (canUndo)
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  key: const Key('receipt_reconcile_undo_btn'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: red,
                    side: BorderSide(color: red.withAlpha(160)),
                  ),
                  onPressed: _isBusy || !_canWrite ? null : _confirmAndUndoCurrentItem,
                  icon: _undoing
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.undo_rounded, size: 18),
                  label: const Text('Откатить сверку (Undo)'),
                ),
              )
            else
              Text(
                'Откат недоступен: требуется право «receipt_reconcile.undo».',
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurface.withAlpha(150),
                ),
              ),
          ] else ...[
            if (!canApply)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  'Применение недоступно: требуется право «receipt_reconcile.apply».',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: AppTheme.orange(context),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                key: const Key('receipt_reconcile_apply_btn'),
                onPressed: (canApply && item.canApply && !_isBusy && _canWrite)
                    ? _applyCurrentItem
                    : null,
                icon: _applying
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.check_rounded, size: 18),
                label: const Text('Применить сверку'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
