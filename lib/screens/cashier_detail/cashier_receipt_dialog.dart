import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../models/cashier_detail_models.dart';
import '../../providers/connectivity_provider.dart';
import '../../services/cashier_service.dart';
import '../../services/file_export_helper.dart';
import '../../services/offline_cache_store.dart';
import '../../services/print_service.dart';
import '../../services/receipt_pdf_generator.dart';
import '../../utils/app_theme.dart';
import '../../utils/error_message_mapper.dart';
import '../../utils/money_format.dart';
import '../../utils/network_errors.dart';
import '../../widgets/ios_ui.dart';
import '../../widgets/print_preview_pane.dart';
import '../../widgets/printer_selector_bar.dart';

/// Диалог выдачи и печати чека об оплате:
/// - 7 шаблонов экономии бумаги (`1/4 А4`, `1/2 А4`, `2 копии 1/2`, `2 копии А4`, `А4`, `80 мм`, `58 мм`);
/// - интерактивный выбор сектора на листе А4 (`1/2/3/4` или `1/2`) + автосдвиг сектора;
/// - линии отреза;
/// - явная детализация оплаченных месяцев, переплаты/аванса и сальдо после оплаты;
/// - выбор принтера (`PrinterSelectorBar`) + WYSIWYG-превью (`PrintPreviewPane`);
/// - прямая печать / AirPrint / браузер + «Сохранить PDF» с `busy`-локом.
class CashierReceiptDialog extends ConsumerStatefulWidget {
  final int docId;
  final String? initialTxGroupId;
  final int? initialOperationId;
  final String? latestPaymentTxGroupId;
  final int? latestPaymentOperationId;
  final ReceiptDataModel? preloadedData;
  final CashierDocumentDetails? fallbackDetails;
  final bool hasPendingOfflinePayments;

  const CashierReceiptDialog({
    super.key,
    required this.docId,
    this.initialTxGroupId,
    this.initialOperationId,
    this.latestPaymentTxGroupId,
    this.latestPaymentOperationId,
    this.preloadedData,
    this.fallbackDetails,
    this.hasPendingOfflinePayments = false,
  });

  @override
  ConsumerState<CashierReceiptDialog> createState() =>
      _CashierReceiptDialogState();
}

class _CashierReceiptDialogState extends ConsumerState<CashierReceiptDialog> {
  ReceiptDataModel? _data;
  bool _loading = true;
  String? _error;
  bool _busy = false;
  String? _busyAction; // 'print' | 'save'
  late String _scopeMode; // 'operation' | 'document'
  int _mobileTab = 0; // 0 = Чек (читаемый бланк), 1 = Настройки печати

  PrintPreferences _prefs = const PrintPreferences();
  Printer? _selectedPrinter;
  final TextEditingController _cashierCtrl = TextEditingController();

  bool get _hasExplicitOperation =>
      widget.initialTxGroupId != null || widget.initialOperationId != null;

  bool get _hasLatestPayment =>
      widget.latestPaymentTxGroupId != null || widget.latestPaymentOperationId != null;

  bool get _canSwitchScope => _hasExplicitOperation || _hasLatestPayment;

  String? get _activeTxGroupId =>
      _hasExplicitOperation ? widget.initialTxGroupId : widget.latestPaymentTxGroupId;

  int? get _activeOperationId =>
      _hasExplicitOperation ? widget.initialOperationId : widget.latestPaymentOperationId;

  ReceiptDataModel? get _effectiveData {
    final d = _data;
    if (d == null) return null;
    final localCashier = _cashierCtrl.text.trim();
    if (localCashier.isNotEmpty) {
      return d.copyWithCashierName(localCashier);
    }
    return d;
  }

  @override
  void initState() {
    super.initState();
    _scopeMode = (_hasExplicitOperation || _hasLatestPayment)
        ? 'operation'
        : 'document';
    _init();
  }

  @override
  void dispose() {
    _cashierCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadPrintPrefs() async {
    final prefs = await ref.read(printServiceProvider).loadPreferences();
    if (mounted) {
      setState(() {
        _prefs = prefs;
        _cashierCtrl.text = prefs.receiptCashierName ?? '';
      });
    }
  }

  Future<void> _init() async {
    if (widget.preloadedData != null) {
      if (mounted) {
        setState(() {
          _data = widget.preloadedData;
          _loading = false;
        });
      }
      await _loadPrintPrefs();
      return;
    }
    await Future.wait([
      _loadPrintPrefs(),
      _loadReceipt(),
    ]);
  }

  Future<ReceiptDataModel> _buildOfflineReceiptFallback({
    Map<String, dynamic>? orgOverride,
  }) async {
    Map<String, dynamic>? orgReq = orgOverride;
    if (orgReq == null) {
      try {
        orgReq = await ref.read(offlineCacheStoreProvider).getDefaultOrgRequisites();
      } catch (_) {}
    }
    return ReceiptDataModel.fromLocalDetails(
      widget.fallbackDetails!,
      orgRequisites: orgReq,
      isOfflinePending: true,
    );
  }

  Future<void> _loadReceipt() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final isOffline = ref.read(isOfflineProvider);
    final useOp = _scopeMode == 'operation' && _canSwitchScope;

    // Если офлайн или по документу есть неотправленные локальные оплаты
    // и запрашивается сводный чек — строим честный чек с локальными суммами
    // и штампом «Принято офлайн».
    if (widget.fallbackDetails != null &&
        (isOffline || (widget.hasPendingOfflinePayments && !useOp))) {
      final local = await _buildOfflineReceiptFallback();
      if (mounted) {
        setState(() {
          _data = local;
          _loading = false;
        });
      }
      return;
    }

    try {
      final data = await ref.read(cashierServiceProvider).getReceiptData(
            widget.docId,
            txGroupId: useOp ? _activeTxGroupId : null,
            operationId: useOp ? _activeOperationId : null,
          );
      if (mounted) {
        setState(() {
          _data = data;
          _loading = false;
        });
      }
    } catch (e) {
      if (isNetworkError(e) && widget.fallbackDetails != null) {
        final local = await _buildOfflineReceiptFallback();
        if (mounted) {
          setState(() {
            _data = local;
            _loading = false;
          });
        }
        return;
      }
      if (mounted) {
        setState(() {
          _error = ErrorMessageMapper.map(e);
          _loading = false;
        });
      }
    }
  }

  Future<void> _updatePrefs(PrintPreferences next) async {
    setState(() => _prefs = next);
    await ref.read(printServiceProvider).savePreferences(next);
  }

  Future<void> _handlePrint() async {
    final activeData = _effectiveData;
    if (_busy || activeData == null) return;
    setState(() {
      _busy = true;
      _busyAction = 'print';
    });
    try {
      final bytes = await ReceiptPdfGenerator.generate(
        data: activeData,
        layout: _prefs.receiptLayout,
        sector: _prefs.receiptSector,
        cutLines: _prefs.cutLines,
      );
      final safeNum =
          activeData.receiptNumber.replaceAll(RegExp(r'[^\w\-а-яА-ЯёЁ]'), '_');
      final printSvc = ref.read(printServiceProvider);
      final result = await printSvc.printPdf(
        bytes: bytes,
        jobName: 'Чек_${activeData.receiptNumber}',
        fallbackFileName: 'receipt_${safeNum}_${_prefs.receiptLayout.code}.pdf',
        printer: _selectedPrinter,
        format: ReceiptPdfGenerator.pageFormatFor(_prefs.receiptLayout),
      );
      if (!mounted) return;
      if (result.isPrinted &&
          _prefs.autoAdvanceSector &&
          _prefs.receiptLayout.maxSectors > 1) {
        final nextSector =
            (_prefs.receiptSector % _prefs.receiptLayout.maxSectors) + 1;
        await _updatePrefs(_prefs.copyWith(receiptSector: nextSector));
      }
      if (!mounted) return;
      final bgColor = switch (result.outcome) {
        PrintOutcome.printed => AppTheme.green(context),
        PrintOutcome.openedInTab ||
        PrintOutcome.savedFallback ||
        PrintOutcome.cancelled =>
          AppTheme.orange(context),
        PrintOutcome.failed => AppTheme.red(context),
      };
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(result.message),
          backgroundColor: bgColor,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            ErrorMessageMapper.map(
              e,
              fallback:
                  'Не удалось выполнить печать. Сохраните чек кнопкой «Сохранить PDF».',
            ),
          ),
          backgroundColor: AppTheme.red(context),
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _busyAction = null;
        });
      }
    }
  }

  Future<void> _handleSavePdf() async {
    final activeData = _effectiveData;
    if (_busy || activeData == null) return;
    setState(() {
      _busy = true;
      _busyAction = 'save';
    });
    try {
      final bytes = await ReceiptPdfGenerator.generate(
        data: activeData,
        layout: _prefs.receiptLayout,
        sector: _prefs.receiptSector,
        cutLines: _prefs.cutLines,
      );
      final safeNum = activeData.receiptNumber.replaceAll(RegExp(r'[^\w\-а-яА-ЯёЁ]'), '_');
      final saved = await FileExportHelper.exportBytes(
        bytes: bytes,
        fileName: 'receipt_${safeNum}_${_prefs.receiptLayout.code}.pdf',
        mimeType: 'application/pdf',
        subject: 'Чек ${activeData.receiptNumber}',
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(saved != null ? 'PDF сохранён: $saved' : 'PDF-чек сформирован'),
          backgroundColor: AppTheme.green(context),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Ошибка сохранения PDF: ${ErrorMessageMapper.map(e)}'),
          backgroundColor: AppTheme.red(context),
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _busyAction = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final isMobile = size.width < 680;
    if (isMobile) {
      return _buildMobileDialog(context);
    }

    final isWide = size.width >= 860;
    final dialogW = (size.width - 28).clamp(320.0, 1080.0);
    final dialogH = (size.height - 48).clamp(460.0, 800.0);

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 20),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      child: SizedBox(
        width: dialogW,
        height: dialogH,
        child: Column(
          children: [
            // Шапка диалога
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 10, 8),
              child: Row(
                children: [
                  IosSquircleIcon(
                    icon: Icons.receipt_long_rounded,
                    color: AppTheme.green(context),
                    size: 32,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _data != null
                              ? 'Чек ${_data!.receiptNumber}'
                              : 'Печать чека об оплате',
                          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                        ),
                        Text(
                          _prefs.receiptLayout.subtitle,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: Theme.of(context).colorScheme.onSurface.withAlpha(150),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (_canSwitchScope)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: SegmentedButton<String>(
                        key: const Key('receipt_scope_toggle'),
                        segments: [
                          ButtonSegment(
                            value: 'operation',
                            label: Text(
                              _hasExplicitOperation ? 'Оплата' : 'Последняя оплата',
                              style: const TextStyle(fontSize: 11.5),
                            ),
                          ),
                          const ButtonSegment(
                            value: 'document',
                            label: Text('Весь месяц', style: TextStyle(fontSize: 11.5)),
                          ),
                        ],
                        selected: {_scopeMode},
                        onSelectionChanged: _busy
                            ? null
                            : (s) {
                                setState(() => _scopeMode = s.first);
                                _loadReceipt();
                              },
                      ),
                    ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),

            // Содержимое
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _error != null
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(20),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(_error!, textAlign: TextAlign.center),
                                const SizedBox(height: 10),
                                FilledButton.tonal(
                                  onPressed: _loadReceipt,
                                  child: const Text('Повторить'),
                                ),
                              ],
                            ),
                          ),
                        )
                      : isWide
                          ? Row(
                              children: [
                                SizedBox(
                                  width: 400,
                                  child: SingleChildScrollView(
                                    padding: const EdgeInsets.all(14),
                                    child: _buildControlsColumn(context),
                                  ),
                                ),
                                const VerticalDivider(width: 1),
                                Expanded(
                                  child: Padding(
                                    padding: const EdgeInsets.all(14),
                                    child: _buildPreviewArea(context),
                                  ),
                                ),
                              ],
                            )
                          : SingleChildScrollView(
                              padding: const EdgeInsets.all(12),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  _buildControlsColumn(context),
                                  const SizedBox(height: 12),
                                  SizedBox(
                                    height: 360,
                                    child: _buildPreviewArea(context),
                                  ),
                                ],
                              ),
                            ),
            ),

            // Нижняя панель кнопок
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                children: [
                  OutlinedButton.icon(
                    key: const Key('receipt_save_pdf_btn'),
                    onPressed: (_busy || _data == null) ? null : _handleSavePdf,
                    icon: _busy && _busyAction == 'save'
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.download_rounded, size: 18),
                    label: const Text('Сохранить PDF'),
                  ),
                  const Spacer(),
                  FilledButton.icon(
                    key: const Key('receipt_print_btn'),
                    onPressed: (_busy || _data == null) ? null : _handlePrint,
                    style: FilledButton.styleFrom(
                      backgroundColor: AppTheme.green(context),
                      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                    ),
                    icon: _busy && _busyAction == 'print'
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                          )
                        : const Icon(Icons.print_rounded, size: 18),
                    label: const Text('Печать', style: TextStyle(fontWeight: FontWeight.w700)),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMobileDialog(BuildContext context) {
    final activeData = _effectiveData;
    final accent = AppTheme.accent(context);
    final surface = Theme.of(context).colorScheme.surface;

    return Dialog(
      key: const Key('mobile_receipt_dialog'),
      insetPadding: EdgeInsets.zero,
      shape: const RoundedRectangleBorder(),
      backgroundColor: surface,
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Шапка (строка 1): иконка + заголовок + закрыть — никогда не сжимается по 1 букве
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 6, 6),
              child: Row(
                children: [
                  IosSquircleIcon(
                    icon: Icons.receipt_long_rounded,
                    color: AppTheme.green(context),
                    size: 30,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          activeData != null
                              ? '${activeData.totalPaid >= 0.005 ? 'Чек' : 'Квитанция'} ${activeData.receiptNumber}'
                              : 'Печать чека об оплате',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                        ),
                        Text(
                          '${_prefs.receiptLayout.label}'
                          '${_prefs.receiptLayout.maxSectors > 1 ? ' · сектор ${_prefs.receiptSector}' : ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: Theme.of(context).colorScheme.onSurface.withAlpha(155),
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),

            // Строка 2 (если есть переключение оплаты / месяца) — на всю ширину
            if (_canSwitchScope)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                child: SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<String>(
                    key: const Key('receipt_scope_toggle'),
                    showSelectedIcon: false,
                    style: SegmentedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    segments: [
                      ButtonSegment(
                        value: 'operation',
                        label: Text(
                          _hasExplicitOperation ? 'Оплата' : 'Последняя оплата',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                      const ButtonSegment(
                        value: 'document',
                        label: Text(
                          'Весь месяц',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12),
                        ),
                      ),
                    ],
                    selected: {_scopeMode},
                    onSelectionChanged: _busy
                        ? null
                        : (s) {
                            setState(() => _scopeMode = s.first);
                            _loadReceipt();
                          },
                  ),
                ),
              ),

            // Строка 3: переключатель «Чек» / «Настройки печати»
            if (!_loading && _error == null && activeData != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                child: SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<int>(
                    key: const Key('mobile_receipt_tab_toggle'),
                    showSelectedIcon: false,
                    style: SegmentedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    segments: const [
                      ButtonSegment(
                        value: 0,
                        icon: Icon(Icons.receipt_outlined, size: 16),
                        label: Text('Чек', style: TextStyle(fontSize: 12.5)),
                      ),
                      ButtonSegment(
                        value: 1,
                        icon: Icon(Icons.tune_rounded, size: 16),
                        label: Text('Настройки печати', style: TextStyle(fontSize: 12.5)),
                      ),
                    ],
                    selected: {_mobileTab},
                    onSelectionChanged: (s) => setState(() => _mobileTab = s.first),
                  ),
                ),
              ),

            const Divider(height: 1),

            // Основное содержимое
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _error != null
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(20),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(_error!, textAlign: TextAlign.center),
                                const SizedBox(height: 10),
                                FilledButton.tonal(
                                  onPressed: _loadReceipt,
                                  child: const Text('Повторить'),
                                ),
                              ],
                            ),
                          ),
                        )
                      : _mobileTab == 0
                          ? SingleChildScrollView(
                              padding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  _buildMobileReadableReceiptSheet(context, activeData!),
                                  const SizedBox(height: 10),
                                  InkWell(
                                    onTap: () => setState(() => _mobileTab = 1),
                                    borderRadius: BorderRadius.circular(12),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 10,
                                      ),
                                      decoration: BoxDecoration(
                                        color: AppTheme.subtleFill(context),
                                        borderRadius: BorderRadius.circular(12),
                                        border: Border.all(
                                          color: AppTheme.glassBorder(context),
                                        ),
                                      ),
                                      child: Row(
                                        children: [
                                          Icon(Icons.tune_rounded, size: 18, color: accent),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: Text(
                                              'Формат: ${_prefs.receiptLayout.label}'
                                              '${_prefs.receiptLayout.maxSectors > 1 ? ' · сектор ${_prefs.receiptSector}' : ''}'
                                              '${(activeData.cashierName ?? '').isNotEmpty ? ' · Кассир: ${activeData.cashierName}' : ''}',
                                              style: const TextStyle(
                                                fontSize: 12.5,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                          Text(
                                            'Изменить',
                                            style: TextStyle(
                                              fontSize: 12.5,
                                              fontWeight: FontWeight.w700,
                                              color: accent,
                                            ),
                                          ),
                                          Icon(
                                            Icons.chevron_right_rounded,
                                            size: 18,
                                            color: accent,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            )
                          : SingleChildScrollView(
                              padding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  _buildControlsColumn(context),
                                  const SizedBox(height: 12),
                                  SizedBox(
                                    height: 380,
                                    child: _buildPreviewArea(context),
                                  ),
                                ],
                              ),
                            ),
            ),

            // Нижняя панель кнопок — 2 ровные крупные кнопки на всю ширину
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      key: const Key('receipt_save_pdf_btn'),
                      onPressed: (_busy || activeData == null) ? null : _handleSavePdf,
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                      ),
                      icon: _busy && _busyAction == 'save'
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.download_rounded, size: 18),
                      label: const Text(
                        'Сохранить PDF',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton.icon(
                      key: const Key('receipt_print_btn'),
                      onPressed: (_busy || activeData == null) ? null : _handlePrint,
                      style: FilledButton.styleFrom(
                        backgroundColor: AppTheme.green(context),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                      ),
                      icon: _busy && _busyAction == 'print'
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                            )
                          : const Icon(Icons.print_rounded, size: 18),
                      label: const Text(
                        'Печать',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Крупный читаемый бланк чека для смартфонов (повторяет единую структуру PDF).
  Widget _buildMobileReadableReceiptSheet(
    BuildContext context,
    ReceiptDataModel d,
  ) {
    final hasPayment = d.totalPaid >= 0.005;
    final titlePrefix = hasPayment ? 'ЧЕК' : 'КВИТАНЦИЯ';
    final cashier = (d.cashierName ?? '').trim();
    final svcs = d.services.where((s) {
      if (d.receiptScope == 'operation' && hasPayment) {
        return s.paid >= 0.005;
      }
      return s.debtStart.abs() >= 0.005 ||
          s.charged.abs() >= 0.005 ||
          s.recalc.abs() >= 0.005 ||
          s.paid.abs() >= 0.005 ||
          s.debtEnd.abs() >= 0.005;
    }).toList();
    final bankParts = <String>[
      if ((d.org['bank_name'] ?? '').trim().isNotEmpty)
        'Банк: ${d.org['bank_name']!.trim()}',
      if ((d.org['bik'] ?? '').trim().isNotEmpty) 'БИК ${d.org['bik']!.trim()}',
      if ((d.org['account_number'] ?? '').trim().isNotEmpty)
        'Р/с ${d.org['account_number']!.trim()}',
      if ((d.org['corr_account'] ?? '').trim().isNotEmpty)
        'К/с ${d.org['corr_account']!.trim()}',
    ];

    const ink = Color(0xFF14171F);
    const muted = Color(0xFF5A6270);

    return Container(
      key: const Key('mobile_receipt_sheet'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.grey.shade300),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withAlpha(18),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: DefaultTextStyle(
        style: const TextStyle(color: ink, fontSize: 13, height: 1.35),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Организация
            Text(
              d.org['name']?.isNotEmpty == true
                  ? d.org['name']!
                  : 'Управляющая организация',
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w800,
                color: ink,
              ),
            ),
            if ((d.org['inn'] ?? '').isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  'ИНН ${d.org['inn']}'
                  '${(d.org['kpp'] ?? '').isNotEmpty ? ' / КПП ${d.org['kpp']}' : ''}'
                  '${(d.org['phone'] ?? '').isNotEmpty ? ' · ${d.org['phone']}' : ''}',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 11.5, color: muted),
                ),
              ),
            const Divider(height: 16, color: Color(0xFFD9DEE7)),

            // Номер и дата
            Text(
              '$titlePrefix ${d.receiptNumber}',
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w800,
                color: ink,
              ),
            ),
            Text(
              'Дата: ${formatDateRu(d.paymentDate ?? d.periodDate)}',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 12, color: muted),
            ),
            if (d.isOfflinePending) ...[
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.orange.shade50,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: Colors.orange.shade400),
                ),
                child: Text(
                  'ПРИНЯТО ОФЛАЙН (ОЖИДАЕТ СИНХРОНИЗАЦИИ)',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: Colors.orange.shade900,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 10),

            // Абонент
            Text(
              'Л/С: ${d.accountNumber ?? '—'} · ${d.periodLabel}'
              '${d.area != null && d.area! > 0 ? ' · ${d.area!.toStringAsFixed(1)} м²' : ''}',
              style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 2),
            Text('Плательщик: ${d.fio ?? '—'}'),
            if ((d.address ?? '').isNotEmpty)
              Text('Адрес: ${d.address!}', style: const TextStyle(fontSize: 12.5, color: muted)),
            if (cashier.isNotEmpty)
              Text('Кассир: $cashier', style: const TextStyle(fontSize: 12.5, color: muted)),

            const Divider(height: 18, color: Color(0xFFD9DEE7)),

            // Услуги (крупно и без сжатия колонок)
            for (final s in svcs) ...[
              Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Expanded(
                    child: Text(
                      s.label,
                      style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
                    ),
                  ),
                  Text(
                    formatRub(s.paid >= 0.005 ? s.paid : s.debtEnd),
                    style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
                  ),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                'Нач: ${formatMoneyNumber(s.debtStart)} · Начисл: ${formatMoneyNumber(s.charged)}'
                '${s.recalc.abs() >= 0.005 ? ' · Перер: ${formatMoneyNumber(s.recalc, showSign: true)}' : ''}'
                ' · Оплач: ${formatMoneyNumber(s.paid)}'
                ' · Итого: ${formatMoneyNumber(s.debtEnd)}',
                style: const TextStyle(fontSize: 11.5, color: muted),
              ),
              const SizedBox(height: 6),
            ],

            const Divider(height: 16, thickness: 1.2, color: Color(0xFFBFC6D4)),

            // Главный итог
            Row(
              children: [
                Expanded(
                  child: Text(
                    hasPayment
                        ? 'ИТОГО ОПЛАЧЕНО:'
                        : (d.totalDebt >= 0.005 ? 'ИТОГО К ОПЛАТЕ:' : 'ЗАДОЛЖЕННОСТИ НЕТ:'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  formatRub(
                    hasPayment
                        ? d.totalPaid
                        : (d.totalDebt >= 0.005 ? d.totalDebt : 0.0),
                  ),
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w900,
                    color: hasPayment
                        ? Colors.green.shade800
                        : (d.totalDebt >= 0.005 ? Colors.red.shade800 : Colors.green.shade800),
                  ),
                ),
              ],
            ),

            // Оплаченные периоды
            if (d.paidMonthsBreakdown.isNotEmpty) ...[
              const SizedBox(height: 8),
              const Text(
                'Оплачено за периоды:',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
              ),
              for (final m in d.paidMonthsBreakdown)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    '• ${m.periodLabel} — ${formatRub(m.amount)}'
                    '${m.status == 'partial' ? ' (ост. ${formatRub(m.remaining)})' : ''}',
                    style: const TextStyle(fontSize: 12.5),
                  ),
                ),
            ],

            // Перерасчёты
            if (d.recalcLines.isNotEmpty) ...[
              const SizedBox(height: 6),
              for (final rl in d.recalcLines)
                Text(
                  '${rl['label']} ${rl['value']}'.trim(),
                  style: const TextStyle(fontSize: 12.5),
                ),
            ],

            // Переплата — ровно 1 раз
            if (d.advanceBreakdown != null) ...[
              const SizedBox(height: 8),
              Container(
                key: const Key('receipt_advance_box'),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                decoration: BoxDecoration(
                  color: const Color(0xFFEAF7F1),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: const Color(0xFF8BD0B2)),
                ),
                child: Text(
                  d.advanceBreakdown!.text,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: Colors.teal.shade900,
                  ),
                ),
              ),
            ],

            // Долг по периодам
            if (d.totalDebt >= 0.005 &&
                (d.debtBreakdown.isNotEmpty || d.debtPeriodLabel.isNotEmpty)) ...[
              const SizedBox(height: 8),
              const Text(
                'Задолженность за периоды:',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
              ),
              if (d.debtBreakdown.isNotEmpty)
                for (final b in d.debtBreakdown)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      '• ${b.displayLabel} — ${formatRub(b.amount)}',
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  )
              else
                Text(d.debtPeriodLabel, style: const TextStyle(fontSize: 12.5)),
            ],

            // Итоговое сальдо после оплаты (без дублирования переплаты)
            if (d.balanceAfterPayment != null &&
                hasPayment &&
                d.advanceBreakdown == null) ...[
              const SizedBox(height: 8),
              Text(
                d.balanceAfterPayment!.label,
                key: const Key('receipt_balance_after_text'),
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
              ),
            ],

            if (d.penaltiesTotal >= 0.005) ...[
              const SizedBox(height: 4),
              Text(
                'Неустойки/пени (справочно): ${formatRub(d.penaltiesTotal)}',
                style: const TextStyle(fontSize: 12, color: muted),
              ),
            ],

            // QR-код при наличии долга
            if (d.totalDebt >= 0.005 &&
                d.qrString != null &&
                d.qrString!.isNotEmpty) ...[
              const SizedBox(height: 12),
              Center(
                child: Column(
                  children: [
                    QrImageView(
                      data: d.qrString!,
                      size: 164,
                      padding: const EdgeInsets.all(6),
                      backgroundColor: Colors.white,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${hasPayment ? 'Остаток' : 'К оплате'}: ${formatRub(d.totalDebt)}',
                      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                    ),
                  ],
                ),
              ),
            ],

            // Банковские реквизиты
            if (bankParts.isNotEmpty) ...[
              const Divider(height: 18, color: Color(0xFFE3E7EE)),
              Text(
                bankParts.join(' · '),
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 11, color: muted),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildControlsColumn(BuildContext context) {
    final d = _data!;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // ── Блок оплаченных месяцев, переплаты и итогового сальдо ──
        Container(
          key: const Key('receipt_breakdown_card'),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: AppTheme.subtleFill(context),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppTheme.glassBorder(context)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      d.totalPaid >= 0.005
                          ? 'Оплачено: ${formatRub(d.totalPaid)}'
                          : (d.totalDebt >= 0.005
                              ? 'К оплате: ${formatRub(d.totalDebt)}'
                              : 'Оплачено: ${formatRub(d.totalPaid)}'),
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        color: d.totalPaid >= 0.005
                            ? green
                            : (d.totalDebt >= 0.005 ? AppTheme.red(context) : green),
                      ),
                    ),
                  ),
                  if (d.isOfflinePending)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: orange.withAlpha(30),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        'Офлайн',
                        style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: orange),
                      ),
                    ),
                ],
              ),
              if (d.totalDebtStart.abs() >= 0.005 ||
                  d.totalCharged.abs() >= 0.005 ||
                  d.totalRecalc.abs() >= 0.005) ...[
                const SizedBox(height: 4),
                Text(
                  'Долг нач.: ${formatRub(d.totalDebtStart)} · Начисл.: ${formatRub(d.totalCharged)}'
                  '${d.totalRecalc.abs() >= 0.005 ? ' · Перер.: ${formatRub(d.totalRecalc, showSign: true)}' : ''}',
                  style: TextStyle(
                    fontSize: 11,
                    color: Theme.of(context).colorScheme.onSurface.withAlpha(170),
                  ),
                ),
              ],
              if (d.paidMonthsBreakdown.isNotEmpty) ...[
                const SizedBox(height: 6),
                const Text(
                  'Оплаченные месяцы:',
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
                ),
                for (final m in d.paidMonthsBreakdown)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      '• ${m.periodLabel}: ${formatRub(m.amount)}'
                      '${m.status == 'partial' ? ' (частично, остаток ${formatRub(m.remaining)})' : ''}',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
              ],
              if (d.recalcLines.isNotEmpty) ...[
                const SizedBox(height: 6),
                for (final rl in d.recalcLines)
                  Text(
                    '${rl['label']} ${rl['value']}'.trim(),
                    style: const TextStyle(fontSize: 11.5),
                  ),
              ],
              if (d.advanceBreakdown != null) ...[
                const SizedBox(height: 6),
                Container(
                  key: const Key('receipt_advance_box'),
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  decoration: BoxDecoration(
                    color: AppTheme.systemMint.withAlpha(28),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: AppTheme.systemMint.withAlpha(110)),
                  ),
                  child: Text(
                    d.advanceBreakdown!.text,
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                  ),
                ),
              ],
              if (d.totalDebt >= 0.005 &&
                  (d.debtBreakdown.isNotEmpty || d.debtPeriodLabel.isNotEmpty)) ...[
                const SizedBox(height: 6),
                const Text(
                  'Задолженность за периоды:',
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
                ),
                if (d.debtBreakdown.isNotEmpty)
                  for (final b in d.debtBreakdown)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        '• ${b.displayLabel}: ${formatRub(b.amount)}',
                        style: const TextStyle(fontSize: 12),
                      ),
                    )
                else
                  Text(d.debtPeriodLabel, style: const TextStyle(fontSize: 12)),
              ],
              if (d.balanceAfterPayment != null) ...[
                const SizedBox(height: 6),
                Text(
                  d.advanceBreakdown != null
                      ? 'Задолженность: 0,00 ₽'
                      : d.balanceAfterPayment!.label,
                  key: const Key('receipt_balance_after_text'),
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),

        // ── Выбор формата / шаблона (7 вариантов) ──
        const Text(
          'Формат печати (экономия бумаги)',
          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final layout in ReceiptPrintLayout.values)
              ChoiceChip(
                key: Key('receipt_layout_${layout.code}'),
                selected: _prefs.receiptLayout == layout,
                label: Text(layout.label, style: const TextStyle(fontSize: 12)),
                visualDensity: VisualDensity.compact,
                onSelected: _busy
                    ? null
                    : (_) {
                        final clamped = _prefs.receiptSector.clamp(1, layout.maxSectors);
                        _updatePrefs(_prefs.copyWith(
                          receiptLayout: layout,
                          receiptSector: clamped,
                        ));
                      },
              ),
          ],
        ),

        // ── Интерактивный селектор сектора на листе А4 ──
        if (_prefs.receiptLayout.maxSectors > 1) ...[
          const SizedBox(height: 12),
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Сектор на листе А4',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                ),
              ),
              Text(
                'Сектор ${_prefs.receiptSector} из ${_prefs.receiptLayout.maxSectors}',
                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: accent),
              ),
            ],
          ),
          const SizedBox(height: 6),
          _buildSectorSelectorGrid(context, accent),
          SwitchListTile.adaptive(
            key: const Key('receipt_auto_advance_switch'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text(
              'Автосдвиг сектора после печати',
              style: TextStyle(fontSize: 12.5),
            ),
            subtitle: Text(
              _prefs.receiptLayout.maxSectors == 4
                  ? 'После печати переключится 1 → 2 → 3 → 4 → 1'
                  : 'После печати переключится 1 → 2 → 1',
              style: const TextStyle(fontSize: 11),
            ),
            value: _prefs.autoAdvanceSector,
            onChanged: (v) => _updatePrefs(_prefs.copyWith(autoAdvanceSector: v)),
          ),
        ],

        if (_prefs.receiptLayout.supportsCutLines)
          SwitchListTile.adaptive(
            key: const Key('receipt_cut_lines_switch'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('Пунктирные линии отреза', style: TextStyle(fontSize: 12.5)),
            value: _prefs.cutLines,
            onChanged: (v) => _updatePrefs(_prefs.copyWith(cutLines: v)),
          ),

        const SizedBox(height: 10),
        TextField(
          key: const Key('receipt_cashier_name_field'),
          controller: _cashierCtrl,
          enabled: !_busy,
          style: const TextStyle(fontSize: 12.5),
          decoration: InputDecoration(
            isDense: true,
            labelText: 'ФИО кассира в чеке (необязательно)',
            hintText: (_data?.cashierName?.isNotEmpty == true)
                ? 'Из реквизитов: ${_data!.cashierName}'
                : 'Не указывать в чеке',
            helperText: 'Редактируется здесь или в «Настройки → Реквизиты организаций»',
            helperMaxLines: 2,
            prefixIcon: const Icon(Icons.badge_outlined, size: 18),
            suffixIcon: _cashierCtrl.text.isNotEmpty
                ? IconButton(
                    icon: const Icon(Icons.clear_rounded, size: 16),
                    tooltip: 'Очистить',
                    onPressed: () {
                      _cashierCtrl.clear();
                      _updatePrefs(_prefs.copyWith(clearCashierName: true));
                    },
                  )
                : null,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
            contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          ),
          onChanged: (v) {
            final trimmed = v.trim();
            _updatePrefs(
              trimmed.isEmpty
                  ? _prefs.copyWith(clearCashierName: true)
                  : _prefs.copyWith(receiptCashierName: trimmed),
            );
          },
        ),
        const SizedBox(height: 10),
        PrinterSelectorBar(
          selectedPrinterUrl: _prefs.defaultPrinterUrl,
          onPrinterSelected: (p) {
            _selectedPrinter = p;
            _updatePrefs(
              p == null
                  ? _prefs.copyWith(clearPrinter: true)
                  : _prefs.copyWith(defaultPrinterUrl: p.url, defaultPrinterName: p.name),
            );
          },
        ),
      ],
    );
  }

  Widget _buildSectorSelectorGrid(BuildContext context, Color accent) {
    final maxS = _prefs.receiptLayout.maxSectors;
    if (maxS == 4) {
      return SizedBox(
        width: 150,
        child: GridView.count(
          crossAxisCount: 2,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 6,
          crossAxisSpacing: 6,
          childAspectRatio: 1.3,
          children: [
            for (var s = 1; s <= 4; s++) _sectorTile(s, 'Сектор $s', accent),
          ],
        ),
      );
    }
    return Row(
      children: [
        Expanded(child: _sectorTile(1, 'Верхняя 1/2 (сектор 1)', accent)),
        const SizedBox(width: 8),
        Expanded(child: _sectorTile(2, 'Нижняя 1/2 (сектор 2)', accent)),
      ],
    );
  }

  Widget _sectorTile(int sector, String label, Color accent) {
    final active = _prefs.receiptSector == sector;
    return InkWell(
      key: Key('receipt_sector_tile_$sector'),
      onTap: () => _updatePrefs(_prefs.copyWith(receiptSector: sector)),
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active ? accent.withAlpha(36) : AppTheme.subtleFill(context),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: active ? accent : AppTheme.glassBorder(context),
            width: active ? 1.5 : 0.8,
          ),
        ),
        child: Text(
          label,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: active ? FontWeight.w800 : FontWeight.w500,
            color: active ? accent : null,
          ),
        ),
      ),
    );
  }

  Widget _buildPreviewArea(BuildContext context) {
    final layout = _prefs.receiptLayout;
    final aspect = switch (layout) {
      ReceiptPrintLayout.thermal80 => 0.48,
      ReceiptPrintLayout.thermal58 => 0.40,
      _ => 210 / 297,
    };

    return PrintPreviewPane(
      aspectRatio: aspect,
      subtitle: 'Макет: ${layout.label}${layout.maxSectors > 1 ? ' · сектор ${_prefs.receiptSector}' : ''}',
      sheetChild: _buildWysiwygSheet(_effectiveData!, layout),
    );
  }

  Widget _buildWysiwygSheet(ReceiptDataModel d, ReceiptPrintLayout layout) {
    final sector = _prefs.receiptSector.clamp(1, layout.maxSectors);
    final cut = _prefs.cutLines;

    if (layout == ReceiptPrintLayout.a4Quarter) {
      return Padding(
        padding: const EdgeInsets.all(6),
        child: Stack(
          children: [
            Column(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Expanded(child: sector == 1 ? _miniReceiptCard(d, compact: true) : _emptySectorPlaceholder(1)),
                      if (cut) const DashedCutLine(axis: Axis.vertical),
                      Expanded(child: sector == 2 ? _miniReceiptCard(d, compact: true) : _emptySectorPlaceholder(2)),
                    ],
                  ),
                ),
                if (cut) const DashedCutLine(axis: Axis.horizontal),
                Expanded(
                  child: Row(
                    children: [
                      Expanded(child: sector == 3 ? _miniReceiptCard(d, compact: true) : _emptySectorPlaceholder(3)),
                      if (cut) const DashedCutLine(axis: Axis.vertical),
                      Expanded(child: sector == 4 ? _miniReceiptCard(d, compact: true) : _emptySectorPlaceholder(4)),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    }

    if (layout == ReceiptPrintLayout.a4Half) {
      return Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          children: [
            Expanded(child: sector == 1 ? _miniReceiptCard(d, compact: false) : _emptySectorPlaceholder(1)),
            if (cut) const DashedCutLine(axis: Axis.horizontal),
            Expanded(child: sector == 2 ? _miniReceiptCard(d, compact: false) : _emptySectorPlaceholder(2)),
          ],
        ),
      );
    }

    if (layout == ReceiptPrintLayout.a4TwoCopiesHalf) {
      final pair = Row(
        children: [
          Expanded(child: _miniReceiptCard(d, compact: true, badge: 'Абоненту')),
          if (cut) const DashedCutLine(axis: Axis.vertical),
          Expanded(child: _miniReceiptCard(d, compact: true, badge: 'Кассиру')),
        ],
      );
      return Padding(
        padding: const EdgeInsets.all(6),
        child: Column(
          children: [
            Expanded(child: sector == 1 ? pair : _emptySectorPlaceholder(1)),
            if (cut) const DashedCutLine(axis: Axis.horizontal),
            Expanded(child: sector == 2 ? pair : _emptySectorPlaceholder(2)),
          ],
        ),
      );
    }

    if (layout == ReceiptPrintLayout.a4TwoCopiesFull) {
      return Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          children: [
            Expanded(child: _miniReceiptCard(d, compact: false, badge: 'Абоненту')),
            if (cut) const DashedCutLine(axis: Axis.horizontal),
            Expanded(child: _miniReceiptCard(d, compact: false, badge: 'Кассиру')),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.all(10),
      child: _miniReceiptCard(d, compact: layout.isThermal),
    );
  }

  Widget _emptySectorPlaceholder(int s) {
    return Container(
      margin: const EdgeInsets.all(4),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: Colors.grey.shade50,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        'Чистая зона (сектор $s)',
        style: TextStyle(fontSize: 8, color: Colors.grey.shade400),
      ),
    );
  }

  Widget _miniReceiptCard(
    ReceiptDataModel d, {
    required bool compact,
    String? badge,
  }) {
    final fs = compact ? 7.0 : 9.0;
    return Container(
      margin: const EdgeInsets.all(3),
      padding: EdgeInsets.all(compact ? 5 : 8),
      decoration: BoxDecoration(
        border: Border.all(color: Colors.grey.shade400, width: 0.7),
        borderRadius: BorderRadius.circular(3),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  d.org['name']?.isNotEmpty == true ? d.org['name']! : 'УК',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: fs + 0.8, fontWeight: FontWeight.w800),
                ),
              ),
              Text(
                d.receiptNumber,
                style: TextStyle(fontSize: fs, fontWeight: FontWeight.w700),
              ),
            ],
          ),
          if (badge != null)
            Text(badge, style: TextStyle(fontSize: fs - 1, color: Colors.grey.shade700)),
          if (d.isOfflinePending)
            Text(
              'ПРИНЯТО ОФЛАЙН',
              style: TextStyle(fontSize: fs - 0.5, fontWeight: FontWeight.w800, color: Colors.deepOrange),
            ),
          const Divider(height: 6),
          Text('Л/С ${d.accountNumber ?? '—'} · ${d.fio ?? '—'}',
              maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: fs)),
          if ((d.address ?? '').isNotEmpty)
            Text(d.address!, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: fs - 0.5, color: Colors.black54)),
          if ((d.cashierName ?? '').trim().isNotEmpty)
            Text('Кассир: ${d.cashierName!.trim()}', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: fs - 0.6, color: Colors.black54)),
          const SizedBox(height: 3),
          Text(
            d.totalPaid >= 0.005
                ? 'ОПЛАЧЕНО: ${formatRub(d.totalPaid)}'
                : (d.totalDebt >= 0.005
                    ? 'К ОПЛАТЕ: ${formatRub(d.totalDebt)}'
                    : 'ЗАДОЛЖЕННОСТИ НЕТ'),
            style: TextStyle(
              fontSize: fs + 1,
              fontWeight: FontWeight.w800,
              color: d.totalPaid >= 0.005
                  ? Colors.green.shade800
                  : (d.totalDebt >= 0.005 ? Colors.red.shade800 : Colors.green.shade800),
            ),
          ),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (d.totalDebtStart.abs() >= 0.005 || d.totalCharged.abs() >= 0.005)
                        Text(
                          'Нач: ${formatMoneyNumber(d.totalDebtStart)} · Начисл: ${formatMoneyNumber(d.totalCharged)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: fs - 0.6, color: Colors.black54),
                        ),
                      for (final m in d.paidMonthsBreakdown.take(compact ? 3 : 6))
                        Text(
                          '• ${m.shortLabel}: ${formatRub(m.amount)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: fs - 0.5),
                        ),
                      if (d.advanceBreakdown != null)
                        Text(
                          d.advanceBreakdown!.text,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: fs - 0.3, fontWeight: FontWeight.w700, color: Colors.teal.shade800),
                        ),
                      if (d.totalDebt >= 0.005 && d.debtBreakdown.isNotEmpty)
                        for (final b in d.debtBreakdown.take(compact ? 2 : 5))
                          Text(
                            'Долг: ${b.displayLabel} — ${formatRub(b.amount)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: fs - 0.5, color: Colors.red.shade900),
                          )
                      else if (d.totalDebt >= 0.005 && d.debtPeriodLabel.isNotEmpty)
                        Text(
                          'За периоды: ${d.debtPeriodLabel}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: fs - 0.5, color: Colors.red.shade900),
                        ),
                      if (d.balanceAfterPayment != null &&
                          d.totalPaid >= 0.005 &&
                          d.advanceBreakdown == null)
                        Text(
                          d.balanceAfterPayment!.label,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: fs - 0.5, fontWeight: FontWeight.w600),
                        ),
                    ],
                  ),
                ),
                if (d.totalDebt >= 0.005 && d.qrString != null && d.qrString!.isNotEmpty)
                  QrImageView(
                    data: d.qrString!,
                    size: compact ? 38 : 58,
                    padding: const EdgeInsets.all(2),
                    backgroundColor: Colors.white,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
