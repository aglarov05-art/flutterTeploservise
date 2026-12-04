import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../database/database.dart';
import '../../models/cashier_detail_models.dart';
import '../../models/legal_case_models.dart';
import '../../models/permission_key.dart';
import '../../providers/connectivity_provider.dart';
import '../../repositories/offline_outbox_repository.dart';
import '../../services/cashier_service.dart';
import '../../services/file_export_helper.dart';
import '../../services/legal_case_service.dart';
import '../../services/outbox_sync_service.dart';
import '../../services/permission_service.dart';
import '../../services/realtime_event_bus.dart';
import '../../services/receipt_reconcile_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/error_message_mapper.dart';
import '../../utils/money_format.dart';
import '../../utils/network_errors.dart';
import '../../utils/realtime_screen_mixin.dart';
import '../../widgets/debt_backfill_dialog.dart';
import '../../widgets/ios_ui.dart';
import '../../widgets/isolated_scroll_area.dart';
import '../../widgets/legal_case_sheet.dart';
import '../../widgets/private_document_viewer.dart';
import '../../widgets/receipt_reconcile_sheet.dart';
import '../../widgets/resilient_ui.dart';
import '../../widgets/sync_center_sheet.dart';
import '../announcement_editor_screen.dart';
import '../cashier_help_screen.dart';
import '../pd_extra_screen.dart';
import '../resident_dossier_screen.dart';
import 'cashier_header_kpi.dart';
import 'cashier_operation_panel.dart';
import 'cashier_receipt_dialog.dart';
import 'cashier_services_table.dart';
import 'cashier_unified_history.dart';

/// Экран «Карточка документа» — модульное рабочее место кассира.
///
/// - Desktop (`>= 960px`): Split View (слева шапка, KPI, услуги, история;
///   справа sticky-панель операций `440px` с живым «Было → Стало»).
/// - Mobile (`< 960px`): 1 колонка + sticky нижняя панель действий +
///   `DraggableScrollableSheet` для операций.
class CashierDetailScreen extends ConsumerStatefulWidget {
  final int docId;

  const CashierDetailScreen({super.key, required this.docId});

  @override
  ConsumerState<CashierDetailScreen> createState() => _CashierDetailScreenState();
}

class _CashierDetailScreenState extends ConsumerState<CashierDetailScreen>
    with RealtimeScreenMixin<CashierDetailScreen> {
  CashierDocumentDetails? _details;
  List<Map<String, dynamic>> _xlsDetails = const [];
  CashierOperationsPage? _operationsPage;
  bool _operationsLoading = false;
  String? _operationsError;

  bool _isLoading = true;
  String? _error;
  bool _isNetworkError = false;
  bool _servedFromCache = false;
  DateTime? _cachedAt;
  bool _downloadingServerPdf = false;
  bool _deletingDocument = false;
  bool _deleteDialogOpen = false;
  bool _receiptDialogOpen = false;

  String? _selectedServiceKey;
  CashierPanelMode _desktopPanelMode = CashierPanelMode.pay;
  CashierPaySubMode _desktopPaySubMode = CashierPaySubMode.smart;

  final ScrollController _leftOuterScrollCtrl = ScrollController();
  final ScrollController _rightPanelScrollCtrl = ScrollController();

  ProviderSubscription<AsyncValue<OutboxSyncActivity>>? _outboxSyncSub;
  String? _remoteUpdateBanner;
  Timer? _remoteBannerTimer;
  bool _deletedRemotely = false;
  bool _closedOnDelete = false;

  void _handleRemoteDocumentDeleted() {
    if (!mounted) return;
    setState(() {
      _deletedRemotely = true;
      _remoteUpdateBanner = 'Документ удалён на другом устройстве';
    });
    if (_closedOnDelete) return;
    _closedOnDelete = true;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Платёжный документ удалён на другом устройстве'),
        backgroundColor: Colors.red,
      ),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final nav = Navigator.of(context);
      if (nav.canPop()) nav.pop();
    });
  }

  @override
  void initState() {
    super.initState();
    _loadDetails();
    _outboxSyncSub = ref.listenManual<AsyncValue<OutboxSyncActivity>>(
      outboxSyncActivityProvider,
      (prev, next) {
        final act = next.value;
        if (act != null && !act.isSyncing && act.lastSyncedCount > 0 && mounted) {
          _loadDetails(silent: true);
        }
      },
    );

    // CashierRealtimeGuard: мгновенный тихий пересчёт баланса и «Было → Стало»
    // без сброса скролла, плюс блокировка панели и закрытие при удалении документа.
    subscribeRealtime(
      const {
        'payment_document',
        'cashier_operation',
        'gis_pd_penalty',
        'gis_pd_debt',
        'gis_pd_energy',
        'gis_pd_requisite',
        'gis_pd_service_status',
        'gis_pd_payment_notice',
        'subsidy',
        'benefit',
        'extra_service',
        'account_extra_service',
        'extra_service_subscriber',
        'account',
        'legal_case',
        'receipt_reconcile',
      },
      window: const Duration(milliseconds: 120),
      where: (e) {
        if (e.isBulkReload) return true;
        if (e.affectsId(widget.docId) || e.parentId == widget.docId) return true;
        final docIdFromData = e.entityData?['payment_document_id'] ?? e.entityData?['document_id'];
        if (docIdFromData == widget.docId || docIdFromData?.toString() == '${widget.docId}') {
          return true;
        }
        final accId = _details?.accountId;
        if (accId != null) {
          if (e.affectsId(accId) || e.parentId == accId) return true;
          final accFromData = e.entityData?['account_id'];
          if (accFromData == accId || accFromData?.toString() == '$accId') {
            return true;
          }
        }
        return e.entityType == 'extra_service';
      },
      onEvents: (events) {
        final deleted = events.any(
          (e) =>
              e.entityType == 'payment_document' &&
              e.action == RealtimeAction.delete &&
              e.affectsId(widget.docId),
        );
        if (deleted) {
          _handleRemoteDocumentDeleted();
          return;
        }
        // Мгновенно применяем свежий снимок legal_case до завершения silent GET,
        // чтобы бейдж «Есть судебное решение» снялся за 0 мс при авто-взыскании.
        final legalEvents = events
            .where((e) => e.entityType == 'legal_case' && e.entityData != null)
            .toList();
        if (legalEvents.isNotEmpty && _details != null) {
          final latestLegal = LegalCaseSummary.fromJson(
            legalEvents.last.entityData!,
          );
          setState(() {
            _details = _details!.copyWithLegalCase(latestLegal);
          });
        }
        _loadDetails(silent: true);
        if (_operationsPage != null ||
            events.any((e) =>
                e.entityType == 'cashier_operation' ||
                e.entityType == 'receipt_reconcile')) {
          _loadOperations(
            limit: _operationsPage?.limit ?? 200,
            silent: true,
          );
        }
        final actor = events
            .map((e) => e.actorName)
            .whereType<String>()
            .firstWhere((s) => s.trim().isNotEmpty, orElse: () => '');
        _remoteBannerTimer?.cancel();
        setState(() {
          _remoteUpdateBanner = actor.isNotEmpty
              ? 'Обновлено ($actor) — балансы и предпросмотр «Было → Стало» актуальны'
              : 'Данные документа обновлены в реальном времени';
        });
        _remoteBannerTimer = Timer(const Duration(seconds: 5), () {
          if (mounted) setState(() => _remoteUpdateBanner = null);
        });
      },
    );
  }

  @override
  void dispose() {
    _remoteBannerTimer?.cancel();
    _outboxSyncSub?.close();
    _leftOuterScrollCtrl.dispose();
    _rightPanelScrollCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadDetails({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _isLoading = true;
        _error = null;
        _isNetworkError = false;
      });
    }
    try {
      final svc = ref.read(cashierServiceProvider);
      final res = await svc.getDetails(widget.docId);
      if (!mounted) return;
      setState(() {
        _details = res.details;
        _servedFromCache = res.servedFromCache;
        _cachedAt = res.cachedAt;
        _error = null;
        _isNetworkError = false;
        _isLoading = false;
      });
      _loadXlsDetails();
      if (_operationsPage != null) {
        _loadOperations(limit: _operationsPage!.limit, silent: true);
      }
    } catch (e) {
      if (!mounted) return;
      if (e is DioException && e.response?.statusCode == 404 && _details != null) {
        _handleRemoteDocumentDeleted();
        return;
      }
      if (silent && _details != null) return;
      setState(() {
        _error = ErrorMessageMapper.map(e);
        _isNetworkError = isNetworkError(e);
        _isLoading = false;
      });
    }
  }

  Future<void> _loadXlsDetails() async {
    final accountId = _details?.accountId;
    if (accountId == null) return;
    try {
      final rows = await ref.read(cashierServiceProvider).getXlsDetails(accountId);
      if (mounted) setState(() => _xlsDetails = rows);
    } catch (_) {
      // Необязательный блок — молча скрываем при отсутствии данных/прав.
    }
  }

  Future<void> _loadOperations({int limit = 200, bool silent = false}) async {
    if (_operationsLoading && !silent) return;
    if (!silent) {
      setState(() {
        _operationsLoading = true;
        _operationsError = null;
      });
    }
    try {
      final page = await ref
          .read(cashierServiceProvider)
          .getOperations(widget.docId, limit: limit);
      if (!mounted) return;
      setState(() {
        _operationsPage = page;
        _operationsError = null;
        _operationsLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      if (silent && _operationsPage != null) return;
      setState(() {
        _operationsError = ErrorMessageMapper.map(e);
        _operationsLoading = false;
      });
    }
  }

  Future<void> _downloadServerReceiptPreview() async {
    if (_downloadingServerPdf) return;
    if (ref.read(isOfflineProvider)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Серверная квитанция PDF недоступна без интернета'),
          backgroundColor: AppTheme.orange(context),
        ),
      );
      return;
    }
    setState(() => _downloadingServerPdf = true);
    try {
      final bytes = await ref
          .read(cashierServiceProvider)
          .downloadServerReceiptPdf(widget.docId);
      final savedPath = await FileExportHelper.exportBytes(
        bytes: bytes,
        fileName: 'receipt_${widget.docId}.pdf',
        mimeType: 'application/pdf',
        subject: 'Квитанция №${widget.docId}',
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(savedPath != null ? 'Сохранено: $savedPath' : 'Квитанция PDF готова'),
          backgroundColor: AppTheme.green(context),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Не удалось сформировать квитанцию: ${ErrorMessageMapper.map(e)}'),
          backgroundColor: AppTheme.red(context),
        ),
      );
    } finally {
      if (mounted) setState(() => _downloadingServerPdf = false);
    }
  }

  Future<void> _deleteDocument() async {
    if (_deletingDocument || _deleteDialogOpen) return;
    if (ref.read(isOfflineProvider)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Удаление документа недоступно без интернета'),
          backgroundColor: AppTheme.orange(context),
        ),
      );
      return;
    }
    final d = _details;
    final accNum = d?.accountNumber ?? '';
    final period = d?.periodDate ?? '';
    _deleteDialogOpen = true;
    final bool ok;
    try {
      ok = await showIosConfirmDialog(
        context,
        title: 'Удалить платёжный документ?',
        message: 'Документ №${widget.docId}'
            '${accNum.isNotEmpty ? ' (Л/С $accNum' : ''}'
            '${period.isNotEmpty ? ', период $period)' : (accNum.isNotEmpty ? ')' : '')} '
            'будет удалён безвозвратно.',
        confirmLabel: 'Удалить',
        isDestructive: true,
        icon: Icons.delete_outline_rounded,
      );
    } finally {
      _deleteDialogOpen = false;
    }
    if (!ok || !mounted) return;
    setState(() => _deletingDocument = true);
    try {
      await ref.read(cashierServiceProvider).deleteDocument(widget.docId);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Документ удалён'),
          backgroundColor: AppTheme.green(context),
        ),
      );
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Не удалось удалить документ: ${ErrorMessageMapper.map(e)}'),
          backgroundColor: AppTheme.red(context),
        ),
      );
    } finally {
      if (mounted) setState(() => _deletingDocument = false);
    }
  }

  void _openGisExtras() {
    if (ref.read(isOfflineProvider)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Сведения ГИС ЖКХ недоступны без интернета'),
          backgroundColor: AppTheme.orange(context),
        ),
      );
      return;
    }
    final d = _details;
    if (d == null) return;
    final title = [
      if (d.accountNumber != null && d.accountNumber!.isNotEmpty) d.accountNumber!,
      if (d.periodDate != null && d.periodDate!.isNotEmpty) formatPeriodRu(d.periodDate),
    ].join(' · ');
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PdExtraScreen(
          documentId: widget.docId,
          documentTitle: title,
          pdType: d.gisPdType,
        ),
      ),
    ).then((_) {
      if (mounted) _loadDetails(silent: true);
    });
  }

  void _openPeriodDoc(int targetDocId) {
    if (targetDocId == widget.docId) return;
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => CashierDetailScreen(docId: targetDocId)),
    );
  }

  Future<void> _openLegalCaseSheet() async {
    final d = _details;
    final accId = d?.accountId;
    if (d == null || accId == null) return;
    final updated = await showLegalCaseSheet(
      context,
      accountId: accId,
      accountNumber: d.accountNumber,
      fio: d.fio,
      address: d.address ?? d.locationName,
      initialSummary: d.legalCase,
    );
    if (!mounted || updated == null) return;
    setState(() {
      if (_details != null) {
        _details = _details!.copyWithLegalCase(updated.summary);
      }
    });
  }

  Future<void> _previewDecisionFile() async {
    final d = _details;
    final accId = d?.accountId;
    final lc = d?.legalCase;
    if (d == null || accId == null || lc == null || !lc.hasDecisionFile) return;
    if (ref.read(isOfflineProvider)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Файл решения суда недоступен без интернета'),
          backgroundColor: AppTheme.orange(context),
        ),
      );
      return;
    }
    final service = ref.read(legalCaseServiceProvider);
    final filename = lc.decisionFileOriginalName ?? 'court_decision.pdf';
    final mime = lc.decisionFileMimeType ?? 'application/pdf';
    if (lc.canPreviewDecisionFile) {
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => PrivateDocumentViewerScreen(
            title: 'Решение суда',
            filename: filename,
            mimeType: mime,
            loadBytes: () async {
              final dl = await service.downloadDecisionFile(
                accId,
                inline: true,
                fallbackFilename: filename,
                fallbackMimeType: mime,
              );
              return dl.bytes;
            },
          ),
        ),
      );
      return;
    }
    try {
      final dl = await service.downloadDecisionFile(
        accId,
        inline: false,
        fallbackFilename: filename,
        fallbackMimeType: mime,
      );
      final saved = await FileExportHelper.exportBytes(
        bytes: dl.bytes,
        fileName: dl.filename,
        mimeType: dl.mimeType,
        subject: 'Решение суда · Л/С ${d.accountNumber ?? accId}',
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(saved != null ? 'Сохранено: $saved' : 'Файл готов: ${dl.filename}'),
          backgroundColor: AppTheme.green(context),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Не удалось открыть файл: ${ErrorMessageMapper.map(e)}'),
          backgroundColor: AppTheme.red(context),
        ),
      );
    }
  }

  /// Открывает диалог печати чека (7 шаблонов + выбор сектора + принтер + WYSIWYG-превью).
  Future<void> _openReceiptDialog({String? txGroupId, int? operationId}) async {
    if (_receiptDialogOpen) return;
    final d = _details;
    if (d == null) return;
    _receiptDialogOpen = true;
    try {
      final pendingOps =
          ref.read(outboxDocItemsProvider(widget.docId)).value ?? const <OfflineOutboxDb>[];
      final effective = d.withPendingOutbox(pendingOps);
      final hasPendingPay = _pendingPaymentSum(pendingOps) > 0.004;

      // Если чек открывается из шапки документа (без явной операции из журнала),
      // находим последнюю активную оплату этого документа, чтобы кассир мог
      // переключиться между «Последняя оплата» и «Весь месяц».
      String? latestPayTx;
      int? latestPayOpId;
      if (txGroupId == null && operationId == null) {
        final ops = _operationsPage?.operations ?? const <CashierOperationItem>[];
        for (final op in ops) {
          if (op.operationType == 'payment' && !op.isUndone) {
            latestPayTx = op.txGroupId;
            latestPayOpId = op.id;
            break;
          }
        }
        if (latestPayTx == null &&
            latestPayOpId == null &&
            d.lastUndoableSummary?.operationType == 'payment') {
          latestPayTx = d.lastUndoableSummary!.txGroupId;
          latestPayOpId = d.lastUndoableSummary!.operationId;
        }
        if (latestPayTx == null && latestPayOpId == null) {
          for (final ev in d.ledger.reversed) {
            if (ev.kind == 'payment' &&
                ev.docId == widget.docId &&
                !ev.isPendingLocal &&
                (ev.txGroupId != null || ev.operationId != null)) {
              latestPayTx = ev.txGroupId;
              latestPayOpId = ev.operationId;
              break;
            }
          }
        }
      }

      await showDialog<void>(
        context: context,
        builder: (ctx) => CashierReceiptDialog(
          docId: widget.docId,
          initialTxGroupId: txGroupId,
          initialOperationId: operationId,
          latestPaymentTxGroupId: latestPayTx,
          latestPaymentOperationId: latestPayOpId,
          fallbackDetails: effective,
          hasPendingOfflinePayments: hasPendingPay,
        ),
      );
    } finally {
      _receiptDialogOpen = false;
    }
  }

  void _openMobileOperationSheet({
    required CashierDocumentDetails effectiveDetails,
    required bool canCreate,
    required bool canUpdate,
    CashierPanelMode mode = CashierPanelMode.pay,
    CashierPaySubMode paySubMode = CashierPaySubMode.smart,
    String? serviceKey,
  }) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) {
        return DraggableScrollableSheet(
          initialChildSize: 0.82,
          minChildSize: 0.45,
          maxChildSize: 0.96,
          expand: false,
          builder: (ctx, scrollCtrl) {
            return Container(
              decoration: BoxDecoration(
                color: Theme.of(ctx).scaffoldBackgroundColor,
                borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
              ),
              child: Column(
                children: [
                  const SizedBox(height: 8),
                  Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: Theme.of(ctx).colorScheme.onSurface.withAlpha(60),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  Expanded(
                    child: SingleChildScrollView(
                      controller: scrollCtrl,
                      padding: EdgeInsets.fromLTRB(
                        12,
                        10,
                        12,
                        MediaQuery.viewInsetsOf(ctx).bottom + 20,
                      ),
                      child: CashierOperationPanel(
                        details: effectiveDetails,
                        initialMode: mode,
                        initialPaySubMode: paySubMode,
                        selectedServiceKey: serviceKey ?? _selectedServiceKey,
                        canCreate: canCreate,
                        canUpdate: canUpdate,
                        inBottomSheet: true,
                        isDocumentDeleted: _deletedRemotely,
                        onOperationSuccess: () {
                          _loadDetails(silent: true);
                          _loadOperations(
                            limit: _operationsPage?.limit ?? 200,
                            silent: true,
                          );
                        },
                        onConflictReload: () {
                          _loadDetails(silent: true);
                          _loadOperations(
                            limit: _operationsPage?.limit ?? 200,
                            silent: true,
                          );
                        },
                        onOpenReceipt: _openReceiptDialog,
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _openReceiptReconcileSheet() async {
    final d = _details;
    if (d == null || d.accountId == null) return;
    final res = await showReceiptReconcileSheet(
      context,
      accountId: d.accountId,
      accountNumber: d.accountNumber,
      fio: d.fio,
      address: d.address,
    );
    if (res != null && mounted) {
      await _loadDetails(silent: true);
      if (_operationsPage != null) {
        await _loadOperations(
          limit: _operationsPage!.limit,
          silent: true,
        );
      }
    }
  }

  void _openReceiptScanViewer(int reconcileItemId) {
    final svc = ref.read(receiptReconcileServiceProvider);
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PrivateDocumentViewerScreen(
          title: 'Скан чека #$reconcileItemId',
          filename: 'receipt_$reconcileItemId.jpg',
          mimeType: 'image/jpeg',
          loadBytes: () async {
            final dl = await svc.downloadItemFile(
              reconcileItemId,
              inline: true,
              fallbackFilename: 'receipt_$reconcileItemId.jpg',
              fallbackMimeType: 'image/jpeg',
            );
            return dl.bytes;
          },
        ),
      ),
    );
  }

  double _pendingPaymentSum(List<OfflineOutboxDb> ops) {
    var sum = 0.0;
    for (final op in ops) {
      if (op.operationType == OutboxOperationType.cashierPayment ||
          op.operationType == OutboxOperationType.cashierPayAuto) {
        sum += (op.amount ?? 0.0);
      }
    }
    return sum;
  }

  @override
  Widget build(BuildContext context) {
    final perms = ref.watch(permissionStateProvider);
    final canCreate = perms.hasPermission(PermissionKey.accountCreate);
    final canUpdate = perms.hasPermission(PermissionKey.accountUpdate);
    final canDelete = perms.hasPermission(PermissionKey.accountDelete);
    final canReadLegal = perms.hasPermission(PermissionKey.legalCaseRead);
    final canReadReconcile =
        perms.hasPermission(PermissionKey.receiptReconcileRead);
    final canScanReconcile =
        perms.hasPermission(PermissionKey.receiptReconcileScan);
    final isOffline = ref.watch(isOfflineProvider);

    final pendingOps =
        ref.watch(outboxDocItemsProvider(widget.docId)).value ?? const <OfflineOutboxDb>[];
    final effectiveDetails = _details?.withPendingOutbox(pendingOps);
    final pendingPaidSum = _pendingPaymentSum(pendingOps);
    final offlineMutedColor = Theme.of(context).colorScheme.onSurface.withAlpha(90);

    return LayoutBuilder(builder: (context, constraints) {
      final isSplit = constraints.maxWidth >= 960;
      final isWideHeader = constraints.maxWidth >= 720;

      return Scaffold(
        appBar: AppBar(
          title: const Text('Карточка документа'),
          actions: [
            const CashierOutboxHeaderChip(),
            if (_downloadingServerPdf)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 10),
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            else
              IosCircleIconButton(
                key: const Key('cashier_appbar_pdf_btn'),
                icon: isOffline
                    ? Icons.cloud_off_rounded
                    : Icons.picture_as_pdf_rounded,
                iconColor: isOffline ? offlineMutedColor : null,
                tooltip: isOffline
                    ? 'Квитанция PDF (недоступно офлайн)'
                    : 'Квитанция PDF',
                onPressed: _details == null ? null : _downloadServerReceiptPreview,
              ),
            const SizedBox(width: 6),
            IosCircleIconButton(
              key: const Key('cashier_appbar_receipt_btn'),
              icon: Icons.receipt_long_rounded,
              tooltip: 'Выдать чек',
              onPressed: _details == null ? null : () => _openReceiptDialog(),
            ),
            const SizedBox(width: 6),
            IosCircleIconButton(
              key: const Key('cashier_appbar_gis_btn'),
              icon: Icons.playlist_add_rounded,
              iconColor: isOffline ? offlineMutedColor : null,
              tooltip: isOffline
                  ? 'Сведения для ГИС ЖКХ (недоступно офлайн)'
                  : 'Сведения для ГИС ЖКХ',
              onPressed: _details == null ? null : _openGisExtras,
            ),
            const SizedBox(width: 6),
            IosCircleIconButton(
              icon: Icons.help_outline_rounded,
              tooltip: 'Инструкция',
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const CashierHelpScreen()),
              ),
            ),
            if (canDelete) ...[
              const SizedBox(width: 6),
              if (_deletingDocument)
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 10),
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              else
                IosCircleIconButton(
                  key: const Key('cashier_appbar_delete_btn'),
                  icon: Icons.delete_outline_rounded,
                  iconColor: isOffline ? offlineMutedColor : AppTheme.red(context),
                  tooltip: isOffline
                      ? 'Удалить документ (недоступно офлайн)'
                      : 'Удалить документ',
                  onPressed: _details == null ? null : _deleteDocument,
                ),
            ],
            if (_details != null && _details!.accountId != null) ...[
              if (canScanReconcile || canReadReconcile) ...[
                const SizedBox(width: 6),
                IosCircleIconButton(
                  key: const Key('cashier_appbar_reconcile_btn'),
                  icon: Icons.document_scanner_rounded,
                  iconColor: isOffline
                      ? offlineMutedColor
                      : AppTheme.accent(context),
                  tooltip: isOffline
                      ? 'Сверить по чеку (недоступно офлайн)'
                      : 'Сверить по чеку',
                  onPressed: isOffline ? null : _openReceiptReconcileSheet,
                ),
              ],
              if (canReadLegal) ...[
                const SizedBox(width: 6),
                IosCircleIconButton(
                  key: const Key('cashier_appbar_legal_btn'),
                  icon: Icons.gavel_rounded,
                  iconColor: effectiveDetails?.isActiveCourtDecision == true
                      ? AppTheme.red(context)
                      : AppTheme.systemPurple,
                  tooltip: 'Судебно-претензионная работа',
                  onPressed: _openLegalCaseSheet,
                ),
              ],
              const SizedBox(width: 6),
              IosCircleIconButton(
                icon: Icons.badge_rounded,
                iconColor: AppTheme.accent(context),
                tooltip: 'Досье и документы жильца',
                onPressed: () {
                  final d = _details!;
                  final accId = d.accountId!;
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => ResidentDossierScreen(
                        accountId: accId,
                        accountTitle: d.accountNumber != null
                            ? 'ЛС ${d.accountNumber}'
                            : null,
                      ),
                    ),
                  );
                },
              ),
              const SizedBox(width: 6),
              IosCircleIconButton(
                icon: Icons.campaign_rounded,
                iconColor: AppTheme.orange(context),
                tooltip: 'Отправить объявление жильцу',
                onPressed: () {
                  final d = _details!;
                  final accId = d.accountId!;
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => AnnouncementEditorScreen(
                        initialTargetType: 'account',
                        initialAccountId: accId,
                        initialAccountLabel:
                            'ЛС ${d.accountNumber ?? accId}${d.fio != null ? ' · ${d.fio}' : ''}',
                      ),
                    ),
                  );
                },
              ),
            ],
            const SizedBox(width: 6),
            if (_remoteUpdateBanner != null)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: Tooltip(
                  message: _remoteUpdateBanner!,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: AppTheme.accent(context).withAlpha(28),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.bolt_rounded, size: 15, color: AppTheme.accent(context)),
                        const SizedBox(width: 4),
                        Text(
                          'Обновлено',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: AppTheme.accent(context),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            IosCircleIconButton(
              icon: Icons.refresh_rounded,
              tooltip: 'Обновить',
              onPressed: () => _loadDetails(),
            ),
            const SizedBox(width: 12),
          ],
        ),
        body: _isLoading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
                ? (_isNetworkError
                    ? OfflineEmptyStateCard(message: _error, onRetry: _loadDetails)
                    : IosEmptyState(
                        icon: Icons.error_outline_rounded,
                        iconColor: AppTheme.red(context),
                        title: 'Не удалось загрузить документ',
                        subtitle: _error!,
                        action: FilledButton.icon(
                          onPressed: _loadDetails,
                          icon: const Icon(Icons.refresh_rounded, size: 18),
                          label: const Text('Повторить'),
                        ),
                      ))
                : _buildLoadedBody(
                    context,
                    effectiveDetails!,
                    pendingOps,
                    pendingPaidSum,
                    isSplit: isSplit,
                    isWideHeader: isWideHeader,
                    viewportHeight: constraints.maxHeight,
                    canCreate: canCreate,
                    canUpdate: canUpdate,
                    canReadLegal: canReadLegal,
                    canReadReconcile: canReadReconcile,
                  ),
        bottomNavigationBar: (!isSplit &&
                effectiveDetails != null &&
                (canCreate || canUpdate))
            ? _buildMobileStickyBar(
                context,
                effectiveDetails,
                canCreate: canCreate,
                canUpdate: canUpdate,
              )
            : null,
      );
    });
  }

  Widget _buildLoadedBody(
    BuildContext context,
    CashierDocumentDetails effectiveDetails,
    List<OfflineOutboxDb> pendingOps,
    double pendingPaidSum, {
    required bool isSplit,
    required bool isWideHeader,
    required double viewportHeight,
    required bool canCreate,
    required bool canUpdate,
    required bool canReadLegal,
    required bool canReadReconcile,
  }) {
    final freshnessCard = _servedFromCache
        ? OfflineFreshnessBadge(cachedAt: _cachedAt, onRefresh: _loadDetails)
        : null;
    final pendingCard =
        pendingOps.isNotEmpty ? _buildPendingOutboxCard(context, pendingOps) : null;

    void handleServiceTap(CashierServiceRow row) {
      setState(() {
        _selectedServiceKey = row.key;
        _desktopPanelMode = CashierPanelMode.pay;
        _desktopPaySubMode = CashierPaySubMode.byService;
      });
      if (!isSplit) {
        _openMobileOperationSheet(
          effectiveDetails: effectiveDetails,
          canCreate: canCreate,
          canUpdate: canUpdate,
          mode: CashierPanelMode.pay,
          paySubMode: CashierPaySubMode.byService,
          serviceKey: row.key,
        );
      }
    }

    Widget buildHeaderKpi({bool compact = false}) => CashierHeaderKpi(
          details: effectiveDetails,
          isWide: isWideHeader,
          compact: compact,
          pendingPaidSum: pendingPaidSum,
          onOpenLatestPeriod: effectiveDetails.isLatestPeriod
              ? null
              : () => _openPeriodDoc(effectiveDetails.latestDocId),
          onOpenPenalties: _openGisExtras,
          onOpenLegalCase: (canReadLegal && effectiveDetails.accountId != null)
              ? _openLegalCaseSheet
              : null,
          onPreviewDecisionFile: (canReadLegal &&
                  effectiveDetails.accountId != null &&
                  effectiveDetails.legalCase?.hasDecisionFile == true)
              ? _previewDecisionFile
              : null,
        );

    Widget buildServicesTable({
      required bool isolateScroll,
      bool compact = false,
      double? maxRowsHeight,
    }) =>
        CashierServicesTable(
          services: effectiveDetails.services,
          totals: effectiveDetails.totals,
          selectedServiceKey: _selectedServiceKey,
          isolateScroll: isolateScroll,
          compact: compact,
          maxRowsHeight: maxRowsHeight,
          onServiceTap: (canCreate || canUpdate) ? handleServiceTap : null,
        );

    Widget buildUnifiedHistory({
      required bool isolateScroll,
      required bool fillHeight,
      double maxListHeight = 460.0,
    }) =>
        CashierUnifiedHistory(
          details: effectiveDetails,
          operationsPage: _operationsPage,
          operationsLoading: _operationsLoading,
          operationsError: _operationsError,
          xlsDetails: _xlsDetails,
          isolateScroll: isolateScroll,
          fillHeight: fillHeight,
          maxListHeight: maxListHeight,
          onLoadOperations: () => _loadOperations(),
          onLoadMoreOperations: (_operationsPage?.truncated == true)
              ? () => _loadOperations(
                    limit: (_operationsPage!.limit + 200).clamp(200, 1000),
                  )
              : null,
          onOpenPeriodDoc: _openPeriodDoc,
          onOpenReceipt: _openReceiptDialog,
          canReadReceiptScan: canReadReconcile,
          onOpenReceiptScan: canReadReconcile ? _openReceiptScanViewer : null,
          onBackfillOpeningDebt: (canCreate &&
                  effectiveDetails.accountId != null &&
                  !ref.watch(isOfflineProvider))
              ? () async {
                  final messenger = ScaffoldMessenger.of(context);
                  final greenColor = AppTheme.green(context);
                  final rawPeriod =
                      effectiveDetails.accountingStart?['period_date']
                              ?.toString() ??
                          effectiveDetails.periodDate;
                  final anchorDt = DateTime.tryParse(rawPeriod ?? '') ??
                      DateTime(DateTime.now().year, DateTime.now().month, 1);
                  final res = await showDebtBackfillDialog(
                    context,
                    anchorPeriod: anchorDt,
                    accountId: effectiveDetails.accountId,
                    accountLabel:
                        'Л/С ${effectiveDetails.accountNumber ?? effectiveDetails.accountId}',
                  );
                  if (res != null && mounted) {
                    final docs = (res['months_created'] as num?)?.toInt() ?? 0;
                    messenger.showSnackBar(
                      SnackBar(
                        content: Text(
                          'Входящий долг распределён: создано $docs расчётных ПД',
                        ),
                        backgroundColor: greenColor,
                      ),
                    );
                    await _loadDetails(silent: true);
                  }
                }
              : null,
        );

    if (isSplit) {
      // На стандартных экранах (height >= 720px) убираем общий внешний скролл
      // левой колонки: верх (шапка/KPI + ограниченная таблица услуг) фиксирован,
      // а «Финансовая история и журнал» занимает Expanded со своим ListView.
      // На низких окнах (< 720px) остаётся внешний скролл левой колонки, но оба
      // внутренних блока изолированы через IsolatedScrollArea и не отдают скролл.
      final hasTopBanners = freshnessCard != null ||
          pendingCard != null ||
          !effectiveDetails.isLatestPeriod;
      final useFixedLeftSplit = viewportHeight >= (hasTopBanners ? 780.0 : 720.0);
      final sectionGap = viewportHeight >= 820 ? 12.0 : 8.0;
      final servicesMaxRowsHeight = viewportHeight >= 860
          ? 220.0
          : (viewportHeight >= 780
              ? 165.0
              : 120.0);

      final Widget leftPane;
      if (useFixedLeftSplit) {
        leftPane = Column(
          key: const Key('cashier_fixed_left_column'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (freshnessCard != null) ...[
              freshnessCard,
              SizedBox(height: sectionGap),
            ],
            if (pendingCard != null) ...[
              pendingCard,
              SizedBox(height: sectionGap),
            ],
            buildHeaderKpi(compact: true),
            SizedBox(height: sectionGap),
            buildServicesTable(
              isolateScroll: true,
              compact: true,
              maxRowsHeight: servicesMaxRowsHeight,
            ),
            SizedBox(height: sectionGap),
            Expanded(
              child: buildUnifiedHistory(
                isolateScroll: true,
                fillHeight: true,
              ),
            ),
          ],
        );
      } else {
        leftPane = Scrollbar(
          controller: _leftOuterScrollCtrl,
          thumbVisibility: true,
          interactive: true,
          child: SingleChildScrollView(
            key: const Key('cashier_left_outer_scroll'),
            controller: _leftOuterScrollCtrl,
            primary: false,
            physics: const ClampingScrollPhysics(),
            padding: const EdgeInsets.only(right: 10, bottom: 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (freshnessCard != null) ...[
                  freshnessCard,
                  const SizedBox(height: 10),
                ],
                if (pendingCard != null) ...[
                  pendingCard,
                  const SizedBox(height: 10),
                ],
                buildHeaderKpi(compact: true),
                const SizedBox(height: 10),
                buildServicesTable(
                  isolateScroll: true,
                  compact: true,
                  maxRowsHeight: 160.0,
                ),
                const SizedBox(height: 10),
                buildUnifiedHistory(
                  isolateScroll: true,
                  fillHeight: false,
                  maxListHeight: 340.0,
                ),
              ],
            ),
          ),
        );
      }

      final rightPane = SizedBox(
        width: 440,
        child: IsolatedScrollArea(
          key: const Key('cashier_right_panel_scroll_area'),
          controller: _rightPanelScrollCtrl,
          isolate: true,
          showScrollbar: true,
          showFocusOutline: true,
          borderRadius: BorderRadius.circular(16),
          builder: (ctx, ctrl, physics) => SingleChildScrollView(
            key: const Key('cashier_right_panel_scroll'),
            controller: ctrl,
            primary: false,
            physics: physics,
            padding: const EdgeInsets.only(right: 10, bottom: 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (canCreate)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () => setState(() {
                              _desktopPanelMode = CashierPanelMode.pay;
                              _desktopPaySubMode = CashierPaySubMode.byService;
                            }),
                            icon: const Icon(Icons.list_alt_rounded, size: 16),
                            label: const Text('Оплата по услуге'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton.icon(
                          onPressed: _openReceiptDialog,
                          icon: const Icon(Icons.receipt_long_rounded, size: 16),
                          label: const Text('Выдать чек'),
                        ),
                      ],
                    ),
                  ),
                CashierOperationPanel(
                  key: ValueKey(
                    'desktop_panel_${_desktopPanelMode.name}_${_desktopPaySubMode.name}_$_selectedServiceKey',
                  ),
                  details: effectiveDetails,
                  initialMode: _desktopPanelMode,
                  initialPaySubMode: _desktopPaySubMode,
                  selectedServiceKey: _selectedServiceKey,
                  canCreate: canCreate,
                  canUpdate: canUpdate,
                  isDocumentDeleted: _deletedRemotely,
                  onOperationSuccess: () {
                    _loadDetails(silent: true);
                    _loadOperations(
                      limit: _operationsPage?.limit ?? 200,
                      silent: true,
                    );
                  },
                  onConflictReload: () {
                    _loadDetails(silent: true);
                    _loadOperations(
                      limit: _operationsPage?.limit ?? 200,
                      silent: true,
                    );
                  },
                  onOpenReceipt: _openReceiptDialog,
                ),
              ],
            ),
          ),
        ),
      );

      return Padding(
        padding: EdgeInsets.symmetric(
          horizontal: 20,
          vertical: viewportHeight >= 820 ? 14 : 10,
        ),
        child: Row(
          key: const Key('cashier_split_view'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: leftPane),
            const SizedBox(width: 18),
            rightPane,
          ],
        ),
      );
    }

    // Мобильная версия (< 960px): единый естественный тач-скролл без застревания
    // пальца в маленьких вложенных окнах.
    return RefreshIndicator(
      onRefresh: () => _loadDetails(),
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (freshnessCard != null) ...[
              freshnessCard,
              const SizedBox(height: 10),
            ],
            if (pendingCard != null) ...[
              pendingCard,
              const SizedBox(height: 10),
            ],
            buildHeaderKpi(),
            const SizedBox(height: 12),
            buildServicesTable(isolateScroll: false),
            const SizedBox(height: 12),
            buildUnifiedHistory(isolateScroll: false, fillHeight: false),
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }

  Widget _buildMobileStickyBar(
    BuildContext context,
    CashierDocumentDetails effectiveDetails, {
    required bool canCreate,
    required bool canUpdate,
  }) {
    final green = AppTheme.green(context);
    return SafeArea(
      top: false,
      child: Container(
        key: const Key('cashier_mobile_bottom_bar'),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          border: Border(top: BorderSide(color: AppTheme.glassBorder(context))),
        ),
        child: Row(
          children: [
            if (canCreate) ...[
              Expanded(
                flex: 3,
                child: FilledButton.icon(
                  onPressed: () => _openMobileOperationSheet(
                    effectiveDetails: effectiveDetails,
                    canCreate: canCreate,
                    canUpdate: canUpdate,
                    mode: CashierPanelMode.pay,
                    paySubMode: CashierPaySubMode.smart,
                  ),
                  style: FilledButton.styleFrom(backgroundColor: green),
                  icon: const Icon(Icons.payments_rounded, size: 18),
                  label: const Text('Принять оплату'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 3,
                child: OutlinedButton(
                  onPressed: () => _openMobileOperationSheet(
                    effectiveDetails: effectiveDetails,
                    canCreate: canCreate,
                    canUpdate: canUpdate,
                    mode: CashierPanelMode.pay,
                    paySubMode: CashierPaySubMode.byService,
                  ),
                  child: const Text('Оплата по услуге', overflow: TextOverflow.ellipsis),
                ),
              ),
            ] else if (canUpdate)
              Expanded(
                child: FilledButton.tonalIcon(
                  onPressed: () => _openMobileOperationSheet(
                    effectiveDetails: effectiveDetails,
                    canCreate: canCreate,
                    canUpdate: canUpdate,
                    mode: CashierPanelMode.correct,
                  ),
                  icon: const Icon(Icons.edit_note_rounded, size: 18),
                  label: const Text('Корректировка'),
                ),
              ),
            const SizedBox(width: 6),
            IconButton.filledTonal(
              tooltip: 'Чек',
              onPressed: () => _openReceiptDialog(),
              icon: const Icon(Icons.receipt_long_rounded, size: 20),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPendingOutboxCard(BuildContext context, List<OfflineOutboxDb> ops) {
    final cs = Theme.of(context).colorScheme;
    final hasError = ops.any((o) => o.status == OutboxStatus.failedNeedsReview);
    final accentColor = hasError ? AppTheme.red(context) : AppTheme.orange(context);

    return InkWell(
      key: const Key('doc_pending_outbox_card'),
      onTap: () => showSyncCenterSheet(context),
      borderRadius: BorderRadius.circular(AppTheme.cardCornerRadius),
      child: IosGlassCard(
        tintColor: accentColor,
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                IosSquircleIcon(
                  icon: hasError ? Icons.sync_problem_rounded : Icons.schedule_rounded,
                  color: accentColor,
                  size: 30,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    hasError
                        ? 'Операции требуют внимания (${ops.length})'
                        : 'Ожидает отправки (${ops.length})',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: cs.onSurface,
                    ),
                  ),
                ),
                IosStatusPill(
                  label: hasError ? 'Ошибка отправки' : 'Ожидает отправки',
                  color: accentColor,
                ),
              ],
            ),
            const SizedBox(height: 8),
            for (final op in ops)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Row(
                  children: [
                    Icon(
                      op.status == OutboxStatus.failedNeedsReview
                          ? Icons.error_outline_rounded
                          : (op.status == OutboxStatus.syncing
                              ? Icons.sync_rounded
                              : Icons.schedule_rounded),
                      size: 14,
                      color: op.status == OutboxStatus.failedNeedsReview
                          ? AppTheme.red(context)
                          : (op.status == OutboxStatus.syncing
                              ? AppTheme.accent(context)
                              : AppTheme.orange(context)),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            op.title,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                              color: cs.onSurface.withAlpha(220),
                            ),
                          ),
                          Text(
                            op.status == OutboxStatus.syncing
                                ? 'Отправляется · ${formatDateTimeRu(op.clientCreatedAt.toLocal().toIso8601String())}'
                                : formatDateTimeRu(op.clientCreatedAt.toLocal().toIso8601String()),
                            style: TextStyle(
                              fontSize: 10.5,
                              color: cs.onSurface.withAlpha(140),
                            ),
                          ),
                        ],
                      ),
                    ),
                    TextButton(
                      key: Key('cancel_pending_outbox_${op.id}'),
                      onPressed: () => _confirmCancelLocalOutboxOp(op),
                      style: TextButton.styleFrom(
                        foregroundColor: AppTheme.red(context),
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: const Text(
                        'Отменить',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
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

  Future<void> _confirmCancelLocalOutboxOp(OfflineOutboxDb op) async {
    final isSyncing = op.status == OutboxStatus.syncing;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Отменить платёж в очереди?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(op.title, style: const TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            Text(
              isSyncing
                  ? 'Запись сейчас отправляется на сервер. Локальное удаление уберёт её из очереди.'
                  : 'Запись ещё не подтверждена сервером и будет удалена локально из очереди отправки.',
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Назад'),
          ),
          FilledButton(
            key: const Key('confirm_cancel_local_outbox_btn'),
            style: FilledButton.styleFrom(backgroundColor: AppTheme.red(ctx)),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Удалить из очереди'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await ref.read(offlineOutboxRepositoryProvider).deleteItem(op.id);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text('Платёж удалён из локальной очереди'),
        backgroundColor: AppTheme.orange(context),
      ),
    );
  }
}
