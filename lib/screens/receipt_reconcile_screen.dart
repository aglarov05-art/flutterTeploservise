import 'dart:async';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/permission_key.dart';
import '../models/receipt_reconcile_models.dart';
import '../services/permission_service.dart';
import '../services/realtime_event_bus.dart';
import '../services/receipt_reconcile_service.dart';
import '../utils/app_theme.dart';
import '../utils/money_format.dart';
import '../utils/realtime_list_patcher.dart';
import '../widgets/ios_ui.dart';
import '../widgets/private_document_viewer.dart';
import '../widgets/receipt_file_drop_zone.dart';
import '../widgets/receipt_reconcile_sheet.dart';
import 'receipt_diagnostics_screen.dart';

/// Полноценный экран пакетной сверки по сканам чеков и истории сверок.
/// 100% Web-safe (`Uint8List`), с live-обновлением списка через `RealtimeListPatcher`.
class ReceiptReconcileScreen extends ConsumerStatefulWidget {
  /// Опциональный override выбора файлов для автотестов без нативного FilePicker.
  final Future<List<PickedReceiptFile>?> Function()? filePickerOverride;

  /// Начальная вкладка: 0 — «Новая сверка», 1 — «История».
  final int initialTabIndex;

  const ReceiptReconcileScreen({
    super.key,
    this.filePickerOverride,
    this.initialTabIndex = 0,
  });

  @override
  ConsumerState<ReceiptReconcileScreen> createState() =>
      _ReceiptReconcileScreenState();
}

class _ReceiptReconcileScreenState
    extends ConsumerState<ReceiptReconcileScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;

  // Вкладка 1: Новая сверка
  static const int _maxFilesPerScanRequest = 50;
  final _batchNoteCtrl = TextEditingController();
  final List<ReceiptReconcileBatchModel> _activeBatches = [];
  ReceiptReconcileBatchModel? get _activeBatch =>
      _activeBatches.isEmpty ? null : _activeBatches.last;
  List<ReceiptReconcileItemModel> _batchItems = [];
  bool _uploadingBatch = false;
  bool _applyingBatch = false;
  bool _readingDroppedFiles = false;
  bool _isDraggingOverBatchTab = false;
  double? _uploadProgress;
  String? _uploadStatusLabel;
  String? _batchError;
  String? _batchDropNotice;

  // Вкладка 2: История
  final _searchCtrl = TextEditingController();
  ReceiptReconcileStatus? _statusFilter;
  List<ReceiptReconcileItemModel> _historyItems = [];
  bool _loadingHistory = false;
  String? _historyError;
  final Set<int> _undoingIds = {};

  StreamSubscription<List<RealtimeDomainEvent>>? _wsSub;
  int _historyRequest = 0;
  int _batchRequest = 0;
  bool _refreshingHistory = false;
  bool _refreshingBatches = false;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(
      length: 2,
      vsync: this,
      initialIndex: widget.initialTabIndex.clamp(0, 1),
    );
    _tabController.addListener(_onTabChanged);
    _attachRealtime();
    _loadHistory();
  }

  void _onTabChanged() {
    if (!mounted) return;
    if (_tabController.index != 0 && _isDraggingOverBatchTab) {
      setState(() => _isDraggingOverBatchTab = false);
    } else {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _wsSub?.cancel();
    _tabController.removeListener(_onTabChanged);
    _tabController.dispose();
    _batchNoteCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _attachRealtime() {
    final bus = ref.read(realtimeEventBusProvider);
    _wsSub = bus.onEntitiesCoalesced(const {'receipt_reconcile'}, readsFromServer: true).listen((events) {
      if (!mounted) return;
      if (_refreshingHistory || _refreshingBatches ||
          !events.every((event) => event.entityType == 'receipt_reconcile' &&
              !event.isBulkReload && _patchItem(event))) {
        _loadHistory(silent: true);
        _refreshBatches();
      }
    });
  }

  Future<void> _refreshBatches() async {
    if (_activeBatches.isEmpty ||
        !ref.read(permissionStateProvider).hasPermission(PermissionKey.receiptReconcileRead)) {
      return;
    }
    final request = ++_batchRequest;
    _refreshingBatches = true;
    try {
      final service = ref.read(receiptReconcileServiceProvider);
      final items = <ReceiptReconcileItemModel>[];
      for (final batch in _activeBatches.toList()) {
        final response = await service.getItems(batchId: batch.id, limit: 200);
        if (!mounted || request != _batchRequest) return;
        items.addAll(response.items);
      }
      setState(() {
        _batchItems = items;
        _batchError = null;
      });
    } catch (error) {
      if (mounted && request == _batchRequest) {
        setState(() => _batchError = ReceiptReconcileService.extractErrorMessage(error));
      }
    } finally {
      if (request == _batchRequest) _refreshingBatches = false;
    }
  }

  bool _patchItem(RealtimeDomainEvent event) {
    ReceiptReconcileItemModel? parseWithMerge(
      List<ReceiptReconcileItemModel> list,
      Map<String, dynamic> json,
    ) {
      final incoming = ReceiptReconcileItemModel.fromJson(json);
      if (incoming.id == 0) return null;
      final existingIdx = list.indexWhere((e) => e.id == incoming.id);
      if (existingIdx >= 0) {
        return list[existingIdx].mergeWsSummary(incoming);
      }
      return incoming;
    }

    // 1) In-place патч истории сверок (не сбрасываем скролл и фильтры!)
    final patchedHistory = RealtimeListPatcher.apply<ReceiptReconcileItemModel>(
      _historyItems,
      event,
      idOf: (it) => it.id,
      fromJson: (json) => parseWithMerge(_historyItems, json),
    );

    // 2) In-place патч текущего открытого пакета (элементы всех активных пакетов сессии)
    List<ReceiptReconcileItemModel>? patchedBatch;
    if (_activeBatches.isNotEmpty) {
      final activeIds = _activeBatches.map((b) => b.id).toSet();
      patchedBatch = RealtimeListPatcher.apply<ReceiptReconcileItemModel>(
        _batchItems,
        event,
        idOf: (it) => it.id,
        fromJson: (json) => parseWithMerge(_batchItems, json),
        matchesFilter: (it) => activeIds.contains(it.batchId),
        prependOnCreate: false,
      );
    }

    if (patchedHistory == null || (_activeBatches.isNotEmpty && patchedBatch == null)) {
      return false;
    }
    setState(() {
      _historyItems = patchedHistory;
      if (patchedBatch != null) _batchItems = patchedBatch;
    });
    return true;
  }

  Future<void> _loadHistory({bool silent = false}) async {
    final perms = ref.read(permissionStateProvider);
    if (!perms.hasPermission(PermissionKey.receiptReconcileRead)) return;
    final request = ++_historyRequest;
    _refreshingHistory = true;

    if (!silent) {
      setState(() {
        _loadingHistory = true;
        _historyError = null;
      });
    }
    try {
      final service = ref.read(receiptReconcileServiceProvider);
      final resp = await service.getItems(limit: 100, offset: 0);
      if (!mounted || request != _historyRequest) return;
      setState(() {
        _historyItems = resp.items;
        _historyError = null;
        _loadingHistory = false;
      });
    } catch (e) {
      if (!mounted || request != _historyRequest) return;
      setState(() {
        _loadingHistory = false;
        if (!silent) {
          _historyError = ReceiptReconcileService.extractErrorMessage(e);
        }
      });
    } finally {
      if (request == _historyRequest) _refreshingHistory = false;
    }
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
    if (res == null || res.files.isEmpty) return null;
    final picked = <PickedReceiptFile>[];
    for (final f in res.files) {
      final bytes = f.bytes;
      if (bytes == null || bytes.isEmpty) {
        setState(() {
          _batchError = 'Не удалось прочитать байты файла «${f.name}».';
        });
        return null;
      }
      picked.add(PickedReceiptFile(bytes: bytes, filename: f.name));
    }
    return picked;
  }

  Future<void> _uploadBatchFiles() async {
    if (_uploadingBatch || _applyingBatch || _readingDroppedFiles) return;
    setState(() {
      _batchError = null;
      _batchDropNotice = null;
    });

    final picked = await _pickFiles();
    if (picked == null || picked.isEmpty || !mounted) return;
    await _scanPickedFiles(picked);
  }

  Future<void> _handleBatchDrop(DropDoneDetails details) async {
    if (mounted && _isDraggingOverBatchTab) {
      setState(() => _isDraggingOverBatchTab = false);
    }
    final perms = ref.read(permissionStateProvider);
    final canScan = perms.hasPermission(PermissionKey.receiptReconcileScan);
    if (!canScan || _uploadingBatch || _applyingBatch || _readingDroppedFiles) {
      return;
    }
    if (details.files.isEmpty) return;

    setState(() {
      _readingDroppedFiles = true;
      _batchError = null;
      _batchDropNotice = null;
    });

    try {
      final extracted = await extractReceiptFilesFromDropItems(details.files);
      if (!mounted) return;
      final notice = extracted.buildNoticeMessage();
      if (extracted.files.isEmpty) {
        setState(() {
          _readingDroppedFiles = false;
          _batchError = notice ??
              'Не найдено подходящих файлов чеков (JPG, PNG, WEBP, PDF до 25 МБ).';
        });
        return;
      }
      setState(() {
        _readingDroppedFiles = false;
        _batchDropNotice = notice;
      });
      await _scanPickedFiles(extracted.files);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _readingDroppedFiles = false;
        _batchError = 'Ошибка чтения перетащенных файлов: $e';
      });
    }
  }

  Future<void> _scanPickedFiles(List<PickedReceiptFile> picked) async {
    if (picked.isEmpty || !mounted) return;

    for (final f in picked) {
      if (f.bytes.length > kReceiptReconcileMaxFileBytes) {
        final mb = (f.bytes.length / (1024 * 1024)).toStringAsFixed(1);
        setState(() {
          _batchError =
              'Файл «${f.filename}» ($mb МБ) превышает максимальный лимит 25 МБ.';
        });
        return;
      }
    }

    final totalFiles = picked.length;
    final totalChunks =
        (totalFiles + _maxFilesPerScanRequest - 1) ~/ _maxFilesPerScanRequest;

    setState(() {
      _uploadingBatch = true;
      _uploadProgress = 0.0;
      _uploadStatusLabel = totalChunks > 1
          ? 'Распознавание пачки 1 из $totalChunks ($totalFiles чеков)...'
          : 'Распознавание пачки чеков ($totalFiles)...';
      _batchError = null;
    });

    try {
      final service = ref.read(receiptReconcileServiceProvider);
      final noteText = _batchNoteCtrl.text.trim().isEmpty
          ? null
          : _batchNoteCtrl.text.trim();
      final newBatches = <ReceiptReconcileBatchModel>[];
      final newItems = <ReceiptReconcileItemModel>[];

      for (var chunkIdx = 0; chunkIdx < totalChunks; chunkIdx++) {
        final start = chunkIdx * _maxFilesPerScanRequest;
        final end = (start + _maxFilesPerScanRequest).clamp(0, totalFiles);
        final slice = picked.sublist(start, end);

        if (mounted && totalChunks > 1) {
          setState(() {
            _uploadStatusLabel =
                'Распознавание пачки ${chunkIdx + 1} из $totalChunks '
                '(${start + 1}–$end из $totalFiles чеков)...';
          });
        }

        final resp = await service.scanReceipts(
          files: [
            for (final f in slice) (bytes: f.bytes, filename: f.filename),
          ],
          note: noteText,
          onSendProgress: (sent, total) {
            if (!mounted || total <= 0) return;
            final chunkFrac = sent / total;
            setState(() {
              _uploadProgress = (chunkIdx + chunkFrac) / totalChunks;
            });
          },
        );
        newBatches.add(resp.batch);
        newItems.addAll(resp.items);
      }

      if (!mounted) return;
      setState(() {
        ++_batchRequest;
        _refreshingBatches = false;
        _activeBatches
          ..clear()
          ..addAll(newBatches);
        _batchItems = newItems;
        _uploadingBatch = false;
        _uploadProgress = null;
        _uploadStatusLabel = null;
        // Добавляем новые элементы наверх истории без дублирования
        final existingIds = _historyItems.map((e) => e.id).toSet();
        final fresh =
            newItems.where((it) => !existingIds.contains(it.id)).toList();
        _historyItems = [...fresh, ..._historyItems];
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _uploadingBatch = false;
        _uploadProgress = null;
        _uploadStatusLabel = null;
        _batchError = ReceiptReconcileService.extractErrorMessage(e);
      });
    }
  }

  Future<void> _applyAllReadyInBatch() async {
    if (_activeBatches.isEmpty || _applyingBatch || _uploadingBatch) return;

    setState(() {
      _applyingBatch = true;
      _batchError = null;
    });

    try {
      final service = ref.read(receiptReconcileServiceProvider);
      var totalApplied = 0;
      var totalSkipped = 0;
      var totalErrors = 0;
      final updatedBatches = <ReceiptReconcileBatchModel>[];
      final refreshedItems = <ReceiptReconcileItemModel>[];

      for (final batch in _activeBatches) {
        final hasReady =
            _batchItems.any((it) => it.batchId == batch.id && it.canApply);
        if (hasReady) {
          final resp = await service.applyBatch(batch.id);
          totalApplied += resp.appliedCount;
          totalSkipped += resp.skippedCount;
          totalErrors += resp.errorCount;
          updatedBatches.add(resp.batch);
        } else {
          updatedBatches.add(batch);
        }
        final refreshed = await service.getItems(batchId: batch.id, limit: 200);
        refreshedItems.addAll(refreshed.items);
      }

      if (!mounted) return;
      setState(() {
        ++_batchRequest;
        _refreshingBatches = false;
        _activeBatches
          ..clear()
          ..addAll(updatedBatches);
        _batchItems = refreshedItems;
        _applyingBatch = false;
      });
      await _loadHistory(silent: true);
      if (!mounted) return;
      final label = updatedBatches.length == 1
          ? 'Пакет #${updatedBatches.first.id}'
          : 'Пакетов: ${updatedBatches.length}';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '$label: применено $totalApplied, '
            'пропущено $totalSkipped, ошибок $totalErrors.',
          ),
          backgroundColor: totalErrors > 0
              ? AppTheme.orange(context)
              : AppTheme.green(context),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _applyingBatch = false;
        _batchError = ReceiptReconcileService.extractErrorMessage(e);
      });
    }
  }

  Future<void> _openItemDetails(ReceiptReconcileItemModel item) async {
    final updated = await showReceiptReconcileSheet(
      context,
      accountId: item.accountId,
      accountNumber: item.effectiveAccountNumber,
      fio: item.effectivePayerName,
      initialItem: item,
    );
    if (updated != null && mounted) {
      setState(() {
        _replaceInList(_batchItems, updated);
        _replaceInList(_historyItems, updated);
      });
    }
  }

  void _replaceInList(
    List<ReceiptReconcileItemModel> list,
    ReceiptReconcileItemModel updated,
  ) {
    final idx = list.indexWhere((e) => e.id == updated.id);
    if (idx >= 0) {
      list[idx] = updated;
    }
  }

  void _openScanPreview(ReceiptReconcileItemModel item) {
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

  Future<void> _undoFromHistory(ReceiptReconcileItemModel item) async {
    if (_undoingIds.contains(item.id) || !item.canUndo) return;
    final service = ref.read(receiptReconcileServiceProvider);
    final account = item.effectiveAccountNumber;
    final total = item.effectiveTotalPaid;
    final from = item.effectivePeriodFrom;
    final to = item.effectivePeriodTo;
    final details = [
      if (account != null) 'ЛС $account' else if (item.accountId != null) 'ID ЛС ${item.accountId}',
      if (total != null) formatRub(total),
      if (from != null && to != null && from != to)
        '${formatPeriodRu(from)} — ${formatPeriodRu(to)}'
      else if (from != null || to != null)
        formatPeriodRu(from ?? to),
    ];

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('Откатить сверку чека (Undo)?'),
        content: Text([
          'Сверка #${item.id} (${item.fileOriginalName})',
          if (details.isNotEmpty) details.join(' · '),
          'Платёжные документы и кассовые операции будут восстановлены.',
        ].join('\n\n')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            key: const Key('reconcile_history_undo_confirm_btn'),
            style: FilledButton.styleFrom(backgroundColor: AppTheme.red(ctx)),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Откатить'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || _undoingIds.contains(item.id)) return;

    final matches = [..._historyItems, ..._batchItems].where((row) => row.id == item.id);
    final canUndo = ref.read(permissionStateProvider).hasPermission(PermissionKey.receiptReconcileUndo);
    if (!canUndo || !identical(service, ref.read(receiptReconcileServiceProvider)) ||
        matches.isEmpty || matches.any((row) =>
            !row.canUndo || row.updatedAt != item.updatedAt ||
            row.accountId != item.accountId || row.targetDocId != item.targetDocId)) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(canUndo
            ? 'Сверка изменилась. Проверьте актуальные данные перед откатом.'
            : 'Нет права на откат сверки.'),
      ));
      return;
    }
    setState(() => _undoingIds.add(item.id));
    try {
      final resp = await service.undoItem(
        item.id,
        ifUnmodifiedSince: item.updatedAt,
      );
      if (!mounted) return;
      setState(() {
        _undoingIds.remove(item.id);
        _replaceInList(_historyItems, resp.item);
        _replaceInList(_batchItems, resp.item);
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Сверка #${item.id} откачена.'),
          backgroundColor: AppTheme.orange(context),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _undoingIds.remove(item.id));
      final msg = ReceiptReconcileService.extractErrorMessage(e);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            ReceiptReconcileService.isConflictError(e)
                ? 'Конфликт (409): $msg'
                : 'Ошибка отката: $msg',
          ),
          backgroundColor: AppTheme.red(context),
        ),
      );
      if (ReceiptReconcileService.isConflictError(e)) {
        _loadHistory(silent: true);
      }
    }
  }

  List<ReceiptReconcileItemModel> get _filteredHistory {
    final q = _searchCtrl.text.trim().toLowerCase();
    return _historyItems.where((it) {
      if (_statusFilter != null && it.status != _statusFilter) return false;
      if (q.isEmpty) return true;
      final hay = [
        '#${it.id}',
        it.fileOriginalName,
        it.effectiveAccountNumber ?? '',
        it.effectivePayerName ?? '',
        it.effectiveNoticeNumber ?? '',
        it.handwrittenNotes ?? '',
      ].join(' ').toLowerCase();
      return hay.contains(q);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final perms = ref.watch(permissionStateProvider);
    final canRead = perms.hasPermission(PermissionKey.receiptReconcileRead);
    final canScan = perms.hasPermission(PermissionKey.receiptReconcileScan);
    final canApply = perms.hasPermission(PermissionKey.receiptReconcileApply);
    final canUndo = perms.hasPermission(PermissionKey.receiptReconcileUndo);

    return Scaffold(
      appBar: AppBar(
        titleSpacing: MediaQuery.sizeOf(context).width < 420 ? 4 : null,
        title: const FittedBox(fit: BoxFit.scaleDown, child: Text('Сверка по чекам')),
        actions: [
          if (canRead)
            IconButton(
              key: const Key('reconcile_open_diagnostics_btn'),
              tooltip: 'Диагностика аномалий базы',
              icon: const Icon(Icons.health_and_safety_outlined),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const ReceiptDiagnosticsScreen(),
                ),
              ),
            ),
          IconButton(
            tooltip: 'Обновить историю',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _loadHistory,
          ),
        ],
        bottom: TabBar(
          controller: _tabController,
          labelPadding: const EdgeInsets.symmetric(horizontal: 6),
          tabs: const [
            Tab(
              key: Key('reconcile_tab_batch'),
              icon: Icon(Icons.document_scanner_rounded, size: 18),
              child: FittedBox(fit: BoxFit.scaleDown, child: Text('Новая сверка')),
            ),
            Tab(
              key: Key('reconcile_tab_history'),
              icon: Icon(Icons.history_rounded, size: 18),
              text: 'История',
            ),
          ],
        ),
      ),
      body: (!canRead && !canScan)
          ? IosEmptyState(
              icon: Icons.lock_outline_rounded,
              iconColor: AppTheme.orange(context),
              title: 'Нет доступа к сверке по чекам',
              subtitle:
                  'Для работы с разделом требуется право «receipt_reconcile.read» или «receipt_reconcile.scan».',
            )
          : TabBarView(
              controller: _tabController,
              children: [
                _buildBatchTab(
                  context,
                  canScan: canScan,
                  canApply: canApply,
                  canUndo: canUndo,
                ),
                _buildHistoryTab(
                  context,
                  canRead: canRead,
                  canUndo: canUndo,
                ),
              ],
            ),
    );
  }

  // ── Вкладка 1: Новая сверка ─────────────────────────────────────

  Widget _buildBatchTab(
    BuildContext context, {
    required bool canScan,
    required bool canApply,
    required bool canUndo,
  }) {
    final readyCount = _batchItems.where((it) => it.canApply).length;
    final appliedCount =
        _batchItems.where((it) => it.status == ReceiptReconcileStatus.applied).length;
    final dupCount = _batchItems.where((it) => it.isDuplicate).length;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppTheme.accent(context);
    final cs = Theme.of(context).colorScheme;
    final isRouteCurrent = ModalRoute.of(context)?.isCurrent ?? true;
    final canDrop = isRouteCurrent &&
        _tabController.index == 0 &&
        canScan &&
        !_uploadingBatch &&
        !_applyingBatch &&
        !_readingDroppedFiles;
    final highlightDrop = _isDraggingOverBatchTab && canDrop;

    return DropTarget(
      key: const Key('reconcile_batch_drop_target'),
      enable: canDrop,
      onDragEntered: (_) {
        if (!canDrop) return;
        setState(() => _isDraggingOverBatchTab = true);
      },
      onDragExited: (_) {
        if (_isDraggingOverBatchTab) {
          setState(() => _isDraggingOverBatchTab = false);
        }
      },
      onDragDone: _handleBatchDrop,
      child: Stack(
        children: [
          ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: isDark ? AppTheme.secondaryDarkBackground : Colors.white,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: highlightDrop
                        ? accent
                        : cs.onSurface.withAlpha(24),
                    width: highlightDrop ? 2.0 : 1.0,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Перетащите чеки мышкой или выберите файлы',
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Поддерживаются JPG, PNG, WEBP и PDF до 25 МБ — можно перетащить сразу много файлов или целую папку (macOS / Windows / Web). '
                      'Каждый чек пройдёт QR/OCR-распознавание, математическую проверку и Diff-превью.',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: cs.onSurface.withAlpha(165),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _batchNoteCtrl,
                      enabled: canScan && !_uploadingBatch && !_readingDroppedFiles,
                      decoration: const InputDecoration(
                        labelText: 'Заметка к пакету (необязательно)',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    if (_uploadingBatch || _readingDroppedFiles) ...[
                      LinearProgressIndicator(
                        value: _readingDroppedFiles ? null : _uploadProgress,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        _readingDroppedFiles
                            ? 'Чтение перетащенных файлов...'
                            : (_uploadStatusLabel ?? 'Распознавание пачки чеков...'),
                        style: TextStyle(
                          fontSize: 12.5,
                          color: accent,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ] else if (_batchItems.isNotEmpty)
                      Row(
                        children: [
                          Expanded(
                            child: FilledButton.icon(
                              key: const Key('reconcile_batch_upload_btn'),
                              onPressed: canDrop ? _uploadBatchFiles : null,
                              icon: const Icon(Icons.upload_file_rounded, size: 18),
                              label: Text(
                                canScan
                                    ? 'Выбрать или перетащить ещё чеки'
                                    : 'Нет права «receipt_reconcile.scan»',
                              ),
                            ),
                          ),
                        ],
                      )
                    else
                      Material(
                        color: Colors.transparent,
                        child: InkWell(
                          key: const Key('reconcile_batch_drop_area'),
                          onTap: canDrop ? _uploadBatchFiles : null,
                          borderRadius: BorderRadius.circular(14),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 160),
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 18,
                            ),
                            decoration: BoxDecoration(
                              color: highlightDrop
                                  ? accent.withAlpha(isDark ? 48 : 28)
                                  : (isDark
                                      ? cs.surfaceContainerHighest.withAlpha(70)
                                      : accent.withAlpha(10)),
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: highlightDrop
                                    ? accent
                                    : (canScan
                                        ? accent.withAlpha(isDark ? 95 : 80)
                                        : cs.onSurface.withAlpha(35)),
                                width: highlightDrop ? 2.0 : 1.25,
                              ),
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  highlightDrop
                                      ? Icons.file_download_done_rounded
                                      : Icons.drive_folder_upload_rounded,
                                  size: 36,
                                  color: canScan
                                      ? accent
                                      : cs.onSurface.withAlpha(110),
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  highlightDrop
                                      ? 'Отпустите файлы, чтобы загрузить и распознать'
                                      : 'Перетащите чеки или папку сюда мышкой',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w700,
                                    color: highlightDrop
                                        ? accent
                                        : (canScan
                                            ? cs.onSurface
                                            : cs.onSurface.withAlpha(125)),
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  'Если файлов больше 50 — они автоматически разобьются на пачки',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: cs.onSurface.withAlpha(155),
                                  ),
                                ),
                                const SizedBox(height: 12),
                                FilledButton.icon(
                                  key: const Key('reconcile_batch_upload_btn'),
                                  onPressed: canDrop ? _uploadBatchFiles : null,
                                  icon: const Icon(Icons.upload_file_rounded, size: 18),
                                  label: Text(
                                    canScan
                                        ? 'Выбрать чеки (фото / PDF)'
                                        : 'Нет права «receipt_reconcile.scan»',
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              if (_batchDropNotice != null) ...[
                const SizedBox(height: 10),
                Container(
                  key: const Key('reconcile_batch_drop_notice'),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppTheme.orange(context).withAlpha(24),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: AppTheme.orange(context).withAlpha(120),
                    ),
                  ),
                  child: Text(
                    _batchDropNotice!,
                    style: TextStyle(
                      color: AppTheme.orange(context),
                      fontSize: 12.5,
                    ),
                  ),
                ),
              ],
              if (_batchError != null) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppTheme.red(context).withAlpha(24),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppTheme.red(context).withAlpha(120)),
                  ),
                  child: Text(
                    _batchError!,
                    style: TextStyle(color: AppTheme.red(context), fontSize: 13),
                  ),
                ),
              ],
              if (_activeBatch != null) ...[
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Chip(
                      label: Text(
                        _activeBatches.length == 1
                            ? 'Пакет #${_activeBatch!.id}: ${_batchItems.length} чек(ов)'
                            : 'Пакетов ${_activeBatches.length}: ${_batchItems.length} чек(ов)',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    Chip(
                      label: Text('Готово: $readyCount'),
                      backgroundColor: accent.withAlpha(28),
                    ),
                    Chip(
                      label: Text('Применено: $appliedCount'),
                      backgroundColor: AppTheme.green(context).withAlpha(28),
                    ),
                    if (dupCount > 0)
                      Chip(
                        label: Text('Дублей: $dupCount'),
                        backgroundColor: AppTheme.systemPurple.withAlpha(28),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                if (canApply && readyCount > 0)
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      key: const Key('reconcile_batch_apply_all_btn'),
                      onPressed: _applyingBatch ? null : _applyAllReadyInBatch,
                      icon: _applyingBatch
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.done_all_rounded, size: 18),
                      label: Text('Применить все готовые ($readyCount)'),
                    ),
                  ),
                const SizedBox(height: 12),
                for (final item in _batchItems)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: _buildItemCard(
                      context,
                      item,
                      canUndo: canUndo,
                    ),
                  ),
              ],
            ],
          ),
          if (highlightDrop)
            Positioned.fill(
              child: IgnorePointer(
                child: Container(
                  key: const Key('reconcile_batch_drop_overlay'),
                  margin: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: accent.withAlpha(isDark ? 55 : 35),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: accent, width: 2.5),
                  ),
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 24,
                        vertical: 16,
                      ),
                      decoration: BoxDecoration(
                        color: isDark
                            ? AppTheme.secondaryDarkBackground.withAlpha(235)
                            : Colors.white.withAlpha(240),
                        borderRadius: BorderRadius.circular(16),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withAlpha(30),
                            blurRadius: 16,
                          ),
                        ],
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.file_download_done_rounded,
                            size: 44,
                            color: accent,
                          ),
                          const SizedBox(height: 10),
                          Text(
                            'Отпустите чеки для массового распознавания',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: accent,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Поддерживаются фото (JPG, PNG, WEBP), PDF и целые папки',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: cs.onSurface.withAlpha(170),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  // ── Вкладка 2: История ────────────────────────────────────────────

  Widget _buildHistoryTab(
    BuildContext context, {
    required bool canRead,
    required bool canUndo,
  }) {
    if (!canRead) {
      return IosEmptyState(
        icon: Icons.lock_outline_rounded,
        iconColor: AppTheme.orange(context),
        title: 'Нет доступа к истории сверок',
        subtitle: 'Требуется право «receipt_reconcile.read».',
      );
    }

    final filtered = _filteredHistory;

    final header = Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: TextField(
            key: const Key('reconcile_history_search'),
            controller: _searchCtrl,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search_rounded),
              hintText: 'Поиск в истории',
              helperText: 'ЛС, ФИО, № извещения, файл, заметки или #ID',
              helperMaxLines: 3,
              isDense: true,
              border: const OutlineInputBorder(),
              suffixIcon: _searchCtrl.text.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.clear_rounded),
                      onPressed: () {
                        _searchCtrl.clear();
                        setState(() {});
                      },
                    )
                  : null,
            ),
          ),
        ),
        if (MediaQuery.sizeOf(context).width < 900)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: DropdownButton<ReceiptReconcileStatus?>(
              key: const Key('reconcile_status_menu'),
              value: _statusFilter,
              isExpanded: true,
              items: [
                DropdownMenuItem(
                  key: const Key('reconcile_filter_all'),
                  child: Text('Все статусы (${_historyItems.length})'),
                ),
                for (final status in ReceiptReconcileStatus.values)
                  DropdownMenuItem(
                    key: Key('reconcile_filter_${status.name}'),
                    value: status,
                    child: Text(status.shortLabel),
                  ),
              ],
              onChanged: (status) => setState(() => _statusFilter = status),
            ),
          )
        else
          SizedBox(
            height: 42,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              children: [
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: FilterChip(
                    key: const Key('reconcile_filter_all'),
                    selected: _statusFilter == null,
                    label: Text('Все (${_historyItems.length})'),
                    onSelected: (_) => setState(() => _statusFilter = null),
                  ),
                ),
                for (final st in ReceiptReconcileStatus.values)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: FilterChip(
                      key: Key('reconcile_filter_${st.name}'),
                      selected: _statusFilter == st,
                      label: Text(st.shortLabel),
                      onSelected: (selected) => setState(
                        () => _statusFilter = selected ? st : null,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        const SizedBox(height: 6),
      ],
    );
    final content = _loadingHistory
        ? const Center(child: CircularProgressIndicator())
        : _historyError != null
            ? IosEmptyState(
                icon: Icons.error_outline_rounded,
                iconColor: AppTheme.red(context),
                title: 'Не удалось загрузить историю',
                subtitle: _historyError!,
                action: FilledButton.icon(
                  onPressed: _loadHistory,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Повторить'),
                ),
              )
            : filtered.isEmpty
                ? IosEmptyState(
                    icon: Icons.receipt_long_outlined,
                    iconColor: AppTheme.accent(context),
                    title: 'Сверок не найдено',
                    subtitle: _historyItems.isEmpty
                        ? 'Загрузите первый скан на вкладке «Новая сверка».'
                        : 'Попробуйте сбросить фильтр или строку поиска.',
                  )
                : RefreshIndicator(
                    onRefresh: _loadHistory,
                    child: ListView.separated(
                      primary: true,
                      padding: const EdgeInsets.fromLTRB(16, 6, 16, 24),
                      itemCount: filtered.length,
                      separatorBuilder: (_, _) =>
                          const SizedBox(height: 10),
                      itemBuilder: (ctx, idx) => _buildItemCard(
                        ctx,
                        filtered[idx],
                        canUndo: canUndo,
                      ),
                    ),
                  );
    final body = content is IosEmptyState
        ? SingleChildScrollView(primary: true, child: content)
        : content;
    if (MediaQuery.sizeOf(context).height < 600) {
      return NestedScrollView(
        headerSliverBuilder: (_, _) => [SliverToBoxAdapter(child: header)],
        body: body,
      );
    }
    return Column(children: [header, Expanded(child: body)]);
  }

  Widget _buildItemCard(
    BuildContext context,
    ReceiptReconcileItemModel item, {
    required bool canUndo,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cs = Theme.of(context).colorScheme;
    final statusColor = item.status.color(context);
    final isUndoing = _undoingIds.contains(item.id);

    final metaParts = <String>[];
    if (item.effectiveAccountNumber != null) {
      metaParts.add('ЛС ${item.effectiveAccountNumber}');
    } else if (item.accountId != null) {
      metaParts.add('ID ЛС ${item.accountId}');
    } else {
      metaParts.add('ЛС не определён');
    }
    if (item.effectiveTotalPaid != null) {
      metaParts.add('${item.effectiveTotalPaid!.toStringAsFixed(2)} ₽');
    }
    if (item.effectivePaymentDate != null) {
      metaParts.add('от ${item.effectivePaymentDate}');
    }

    return InkWell(
      key: Key('reconcile_item_card_${item.id}'),
      borderRadius: BorderRadius.circular(16),
      onTap: () => _openItemDetails(item),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: isDark ? AppTheme.secondaryDarkBackground : Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: cs.onSurface.withAlpha(24)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '#${item.id} · ${item.fileOriginalName}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                  decoration: BoxDecoration(
                    color: statusColor.withAlpha(28),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(item.status.icon, size: 13, color: statusColor),
                      const SizedBox(width: 4),
                      Text(
                        item.status.shortLabel,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: statusColor,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              metaParts.join(' · '),
              style: TextStyle(
                fontSize: 12.5,
                color: cs.onSurface.withAlpha(185),
              ),
            ),
            if (item.scenario != null ||
                (item.handwrittenNotes ?? '').trim().isNotEmpty ||
                item.allWarnings.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  if (item.scenario != null)
                    _miniTag(
                      context,
                      item.scenario!.shortLabel,
                      AppTheme.accent(context),
                    ),
                  if ((item.handwrittenNotes ?? '').trim().isNotEmpty)
                    _miniTag(
                      context,
                      'Рукопись: ${item.handwrittenNotes!.trim()}',
                      AppTheme.orange(context),
                    ),
                  if (item.allWarnings.isNotEmpty)
                    _miniTag(
                      context,
                      'Предупреждений: ${item.allWarnings.length}',
                      AppTheme.red(context),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 10),
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 4,
              children: [
                if (item.hasFile)
                  TextButton.icon(
                    onPressed: () => _openScanPreview(item),
                    icon: const Icon(Icons.visibility_outlined, size: 16),
                    label: const Text('Скан'),
                  ),
                TextButton.icon(
                  onPressed: () => _openItemDetails(item),
                  icon: const Icon(Icons.open_in_new_rounded, size: 16),
                  label: const Text('Детали / Diff'),
                ),
                if (item.canUndo && canUndo)
                  OutlinedButton.icon(
                    key: Key('reconcile_history_undo_${item.id}'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppTheme.red(context),
                      side: BorderSide(
                        color: AppTheme.red(context).withAlpha(140),
                      ),
                    ),
                    onPressed: isUndoing ? null : () => _undoFromHistory(item),
                    icon: isUndoing
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.undo_rounded, size: 16),
                    label: const Text('Откатить'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _miniTag(BuildContext context, String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withAlpha(24),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}
