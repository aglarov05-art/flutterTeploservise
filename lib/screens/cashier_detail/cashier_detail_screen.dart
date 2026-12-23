import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../database/database.dart';
import '../../models/cashier_detail_models.dart';
import '../../models/meter_models.dart';
import '../../models/permission_key.dart';
import '../../services/resource_billing_service.dart';
import '../../widgets/charge_breakdown.dart';
import '../charge_preview_screen.dart';
import '../../providers/connectivity_provider.dart';
import '../../repositories/offline_outbox_repository.dart';
import '../../services/cashier_service.dart';
import '../../services/file_export_helper.dart';
import '../../services/legal_case_service.dart';
import '../../services/offline_cache_store.dart';
import '../../services/outbox_sync_service.dart';
import '../../services/receipt_pdf_generator.dart';
import '../../services/permission_service.dart';
import '../../services/realtime_event_bus.dart';
import '../../services/receipt_reconcile_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/error_message_mapper.dart';
import '../../utils/money_format.dart';
import '../../utils/network_errors.dart';
import '../../utils/realtime_screen_mixin.dart';
import '../../widgets/account_phone_dialog.dart';
import '../../widgets/debt_backfill_dialog.dart';
import '../../widgets/ios_ui.dart';
import '../../widgets/isolated_scroll_area.dart';
import '../../widgets/legal_case_sheet.dart';
import '../../widgets/private_document_viewer.dart';
import '../../widgets/receipt_reconcile_sheet.dart';
import '../../widgets/resilient_ui.dart';
import '../../widgets/sync_center_sheet.dart';
import '../account_dossier_360_screen.dart';
import '../accountant_help_screen.dart';
import '../announcement_editor_screen.dart';
import '../cashier_help_screen.dart';
import '../pd_extra_screen.dart';
import '../resident_dossier_screen.dart';
import 'cashier_header_kpi.dart';
import 'cashier_meters_card.dart';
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
  bool _downloadingPdf = false;
  bool _deletingDocument = false;
  bool _deleteDialogOpen = false;
  bool _receiptDialogOpen = false;

  String? _selectedServiceKey;
  CashierPanelMode _desktopPanelMode = CashierPanelMode.pay;
  CashierPaySubMode _desktopPaySubMode = CashierPaySubMode.smart;
  bool _historyExpanded = false;

  final ScrollController _leftOuterScrollCtrl = ScrollController();
  final ScrollController _rightPanelScrollCtrl = ScrollController();
  final ValueNotifier<AccountMetersChipSummary?> _metersChipNotifier =
      ValueNotifier<AccountMetersChipSummary?>(null);
  final ValueNotifier<int> _metersExpandTrigger = ValueNotifier<int>(0);
  final GlobalKey _metersCardKey = GlobalKey();

  ProviderSubscription<AsyncValue<OutboxSyncActivity>>? _outboxSyncSub;
  String? _remoteUpdateBanner;
  Timer? _remoteBannerTimer;
  final _panelRevision = ValueNotifier<int>(0);
  ModalRoute<dynamic>? _paymentSheet;
  int _detailsRequest = 0;
  int _historyRequest = 0;
  bool _needHistory = false;
  bool _refreshRequired = false;
  bool _refreshFailed = false;
  bool _deletedRemotely = false;
  bool _closedOnDelete = false;

  void _handleRemoteDocumentDeleted() {
    if (!mounted) return;
    setState(() {
      _deletedRemotely = true;
      _remoteUpdateBanner = 'Документ удалён на другом устройстве';
    });
    ++_detailsRequest;
    ++_historyRequest;
    _panelRevision.value++;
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
      final sheet = _paymentSheet;
      if (sheet != null && sheet.isActive) nav.removeRoute(sheet);
      final route = ModalRoute.of(context);
      if (route != null && route.isActive && !route.isFirst) {
        if (route.isCurrent) {
          nav.pop();
        } else {
          nav.removeRoute(route);
        }
      }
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
        'cashier_shift',
        'billing_period',
        'tariff',
        'saved_location',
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
        'resident',
        'resident_profile',
        'legal_case',
        'receipt_reconcile',
      },
      readsFromServer: true,
      where: (e) {
        final doc = widget.docId;
        final account = _details?.accountId;
        if (e.isSystemReload) return true;
        if (e.isBulkReload) {
          return account == null || e.parentType != 'account' ||
              e.parentId == null || e.parentId == account;
        }
        if (e.entityType == 'payment_document') return e.affectsId(doc);
        if (e.entityType == 'account') return account == null || e.affectsId(account);
        if (const {'extra_service', 'billing_period', 'tariff', 'cashier_shift'}
            .contains(e.entityType)) {
          return true;
        }
        if (e.entityType == 'saved_location') {
          final id = _details?.raw['location_id'];
          return id == null || e.affectsId(id);
        }
        final data = e.entityData;
        final docId = data?['payment_document_id'] ?? data?['document_id'] ??
            (e.parentType == 'payment_document' ? e.parentId : null);
        if (docId != null) return docId.toString() == '$doc';
        if (e.parentType == null && e.parentId != null &&
            (e.entityType.startsWith('gis_pd_') || e.entityType == 'cashier_operation')) {
          return e.parentId == doc;
        }
        final owner = data?['account_id'] ?? e.changes?['account_id'] ??
            (e.parentType == 'account' ? e.parentId : null);
        if (account == null) return true;
        if (owner != null) return owner.toString() == '$account';
        if (e.entityType == 'legal_case') return e.affectsId(account);
        // Инвалидация без родителя требует проверки текущего снимка.
        return e.entityData == null || e.entityType == 'resident';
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
        _loadDetails(
          silent: true,
          remote: true,
          history: events.any((e) =>
              e.entityType == 'cashier_operation' ||
              e.entityType == 'receipt_reconcile'),
        );
      },
    );
  }

  @override
  void dispose() {
    _panelRevision.dispose();
    _remoteBannerTimer?.cancel();
    _outboxSyncSub?.close();
    _leftOuterScrollCtrl.dispose();
    _rightPanelScrollCtrl.dispose();
    _metersChipNotifier.dispose();
    _metersExpandTrigger.dispose();
    super.dispose();
  }

  void _scrollToMetersCard() {
    _metersExpandTrigger.value++;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _metersCardKey.currentContext;
      if (ctx != null && mounted) {
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
          alignment: 0.15,
        );
      }
    });
  }

  void _refreshAfterSuccess() {
    if (mounted) _loadDetails(silent: true, ownOperation: true, history: true);
  }

  void _refreshAfterOperation() {
    if (mounted) _loadDetails(silent: true, remote: true, history: true);
  }

  Future<void> _loadDetails({
    bool silent = false,
    bool remote = false,
    bool ownOperation = false,
    bool history = false,
  }) async {
    if (!mounted || _deletedRemotely) return;
    final request = ++_detailsRequest;
    _needHistory |= history || _operationsPage != null || _operationsLoading;
    ++_historyRequest;
    // Свою запись тоже сверяем с сервером и до ответа блокируем кассу.
    // Если параллельно пришли чужие изменения, сохраняем предупреждение.
    final ownRefreshOnly = ownOperation && !_refreshRequired;
    if (remote || ownOperation || _refreshRequired) {
      _remoteBannerTimer?.cancel();
      setState(() {
        _refreshRequired = true;
        _refreshFailed = false;
        _remoteUpdateBanner = 'Проверяем изменения документа…';
      });
      _panelRevision.value++;
    }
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
      if (!mounted || request != _detailsRequest) return;
      final needsFresh = _refreshRequired;
      setState(() {
        if (!needsFresh || !res.servedFromCache || _details == null) {
          _details = res.details;
          _servedFromCache = res.servedFromCache;
          _cachedAt = res.cachedAt;
        }
        _error = null;
        _isNetworkError = false;
        _isLoading = false;
        _refreshRequired = _refreshFailed = needsFresh && res.servedFromCache;
        if (needsFresh) {
          _remoteUpdateBanner = _refreshFailed
              ? 'Есть изменения. Пока доступна только сохранённая версия.'
              : ownRefreshOnly ? null : 'Документ обновлён. Проверьте сумму перед подтверждением.';
        }
      });
      _panelRevision.value++;
      if (_refreshFailed) return;
      if (needsFresh && !ownRefreshOnly) {
        _remoteBannerTimer = Timer(const Duration(seconds: 5), () {
          if (mounted && !_deletedRemotely) setState(() => _remoteUpdateBanner = null);
        });
      }
      _loadXlsDetails();
      if (_needHistory) {
        _needHistory = false;
        _loadOperations(limit: _operationsPage?.limit ?? 200, silent: true);
      }
    } catch (e) {
      if (!mounted || request != _detailsRequest) return;
      if (e is DioException && e.response?.statusCode == 404 && _details != null) {
        _handleRemoteDocumentDeleted();
        return;
      }
      setState(() {
        if (_refreshRequired) {
          _refreshFailed = true;
          _remoteUpdateBanner = 'Не удалось обновить документ. Повторите загрузку.';
        }
        if (!silent || _details == null) {
          _error = ErrorMessageMapper.map(e);
          _isNetworkError = isNetworkError(e);
        }
        _operationsLoading = false;
        _isLoading = false;
      });
      _panelRevision.value++;
    }
  }

  Future<void> _loadXlsDetails() async {
    final request = _detailsRequest;
    final accountId = _details?.accountId;
    if (accountId == null) return;
    try {
      final rows = await ref.read(cashierServiceProvider).getXlsDetails(accountId);
      if (mounted && request == _detailsRequest) setState(() => _xlsDetails = rows);
    } catch (_) {
      // Необязательный блок — молча скрываем при отсутствии данных/прав.
    }
  }

  Future<void> _loadOperations({int limit = 200, bool silent = false}) async {
    if (_operationsLoading && !silent) return;
    final request = ++_historyRequest;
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
      if (!mounted || request != _historyRequest) return;
      setState(() {
        _operationsPage = page;
        _operationsError = null;
        _operationsLoading = false;
      });
    } catch (e) {
      if (!mounted || request != _historyRequest) return;
      if (silent && _operationsPage != null) return;
      setState(() {
        _operationsError = ErrorMessageMapper.map(e);
        _operationsLoading = false;
      });
    }
  }

  Future<void> _downloadReceiptPreview() async {
    final details = _details;
    if (_downloadingPdf || details == null ||
        !ref.read(permissionStateProvider).hasPermission(PermissionKey.accountRead)) {
      return;
    }
    setState(() => _downloadingPdf = true);
    try {
      final pending = (ref.read(outboxDocItemsProvider(widget.docId)).value ??
              const <OfflineOutboxDb>[])
          .where((r) => r.status == OutboxStatus.pending || r.status == OutboxStatus.syncing)
          .toList();
      Uint8List? bytes;
      if (!ref.read(isOfflineProvider) && pending.isEmpty && !_servedFromCache) {
        try {
          bytes = await ref.read(cashierServiceProvider).downloadServerReceiptPdf(widget.docId);
        } catch (e) {
          if (!isNetworkError(e)) rethrow;
        }
      }
      if (!mounted) return;
      final local = bytes == null;
      if (bytes == null) {
        final org = await ref.read(offlineCacheStoreProvider).getDefaultOrgRequisites();
        bytes = await ReceiptPdfGenerator.generateLocalInvoice(
          details.withPendingOutbox(pending),
          orgRequisites: org,
          hasPendingPayment: _pendingPaymentSum(pending) > 0.004,
        );
      }
      if (!mounted || !ref.read(permissionStateProvider).hasPermission(PermissionKey.accountRead)) {
        return;
      }
      final savedPath = await FileExportHelper.exportBytes(
        bytes: bytes,
        fileName: 'receipt_${widget.docId}${local ? '_local' : ''}.pdf',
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
      if (mounted) setState(() => _downloadingPdf = false);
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
    if (!ref.read(permissionStateProvider).hasPermission(PermissionKey.accountRead)) return;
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
          initialDocument: d.raw,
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

  Future<void> _editAccountPhone() async {
    final d = _details;
    final accId = d?.accountId;
    if (d == null || accId == null) return;
    final res = await showAccountPhoneDialog(
      context: context,
      ref: ref,
      accountId: accId,
      currentPhone: d.phone,
      accountLabel: [
        if (d.accountNumber != null && d.accountNumber!.isNotEmpty)
          'Л/С ${d.accountNumber}',
        if (d.fio != null && d.fio!.isNotEmpty) d.fio!,
      ].join(' · '),
    );
    if (res == null || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          res.phone != null && res.phone!.isNotEmpty
              ? 'Телефон сохранён: ${res.phoneDisplay ?? res.phone}'
              : 'Телефон удалён из лицевого счёта',
        ),
        backgroundColor: AppTheme.green(context),
      ),
    );
    await _loadDetails(silent: true);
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
        _paymentSheet = ModalRoute.of<void>(sheetCtx);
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
                      child: ValueListenableBuilder<int>(
                        valueListenable: _panelRevision,
                        builder: (_, revision, child) => Consumer(
                          builder: (context, ref, _) {
                            final perms = ref.watch(permissionStateProvider);
                            final pending = ref.watch(outboxDocItemsProvider(widget.docId)).value ??
                                const <OfflineOutboxDb>[];
                            return CashierOperationPanel(
                              details: _details!.withPendingOutbox(pending),
                              initialMode: mode,
                              initialPaySubMode: paySubMode,
                              selectedServiceKey: serviceKey ?? _selectedServiceKey,
                              canCreate: perms.hasPermission(PermissionKey.accountCreate),
                              canUpdate: perms.hasPermission(PermissionKey.accountUpdate),
                              inBottomSheet: true,
                              isDocumentDeleted: _deletedRemotely,
                              refreshRequired: _refreshRequired,
                              retryRefresh: _refreshFailed ? _refreshAfterOperation : null,
                              onOperationSuccess: _refreshAfterSuccess,
                              onConflictReload: _refreshAfterOperation,
                              onOpenReceipt: _openReceiptDialog,
                            );
                          },
                        ),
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
      await _loadDetails(silent: true, remote: true, history: true);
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
    final canReadAccount = perms.hasPermission(PermissionKey.accountRead);
    final canCreate = perms.hasPermission(PermissionKey.accountCreate);
    final canUpdate = perms.hasPermission(PermissionKey.accountUpdate);
    final canDelete = perms.hasPermission(PermissionKey.accountDelete);
    final canReadLegal = perms.hasPermission(PermissionKey.legalCaseRead);
    final canReadReconcile =
        perms.hasPermission(PermissionKey.receiptReconcileRead);
    final canScanReconcile =
        perms.hasPermission(PermissionKey.receiptReconcileScan);
    final canReadMeters = perms.hasPermission(PermissionKey.meterRead);
    final canWriteMeters = perms.hasPermission(PermissionKey.meterWrite);
    final canAddMeterReadings =
        perms.hasPermission(PermissionKey.meterReadings);
    final isOffline = ref.watch(isOfflineProvider);

    final pendingOps =
        ref.watch(outboxDocItemsProvider(widget.docId)).value ?? const <OfflineOutboxDb>[];
    // A failed manual refresh may leave cached details in memory. Do not
    // offer payment or a PDF for data the cashier can no longer see.
    final effectiveDetails = _isLoading || _error != null || _deletedRemotely
        ? null
        : _details?.withPendingOutbox(pendingOps);
    final pendingPaidSum = _pendingPaymentSum(pendingOps);
    final offlineMutedColor = Theme.of(context).colorScheme.onSurface.withAlpha(90);

    return LayoutBuilder(builder: (context, constraints) {
      final isSplit = constraints.maxWidth >= 960;
      final isWideHeader = constraints.maxWidth >= 720;

      return Scaffold(
        appBar: AppBar(
          centerTitle: isWideHeader,
          titleSpacing: isWideHeader ? null : 0,
          title: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  constraints.maxWidth < 360 ? 'Документ' : 'Карточка документа',
                  semanticsLabel: 'Карточка документа',
                  maxLines: 1,
                  style: isWideHeader
                      ? null
                      : const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                ),
              ),
              // На телефоне очередь и кнопки в одной строке перекрывают «Назад».
              if (!isWideHeader)
                const FittedBox(fit: BoxFit.scaleDown, child: CashierOutboxHeaderChip()),
            ],
          ),
          actions: _buildAppBarActions(
            context,
            isWideHeader: isWideHeader,
            canReadAccount: canReadAccount,
            isOffline: isOffline,
            offlineMutedColor: offlineMutedColor,
            canDelete: canDelete,
            canReadLegal: canReadLegal,
            canReadReconcile: canReadReconcile,
            canScanReconcile: canScanReconcile,
            effectiveDetails: effectiveDetails,
          ),
        ),
        body: _deletedRemotely
            ? const Center(child: Text('Документ удалён на другом устройстве'))
            : _isLoading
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
                    viewportWidth: constraints.maxWidth,
                    viewportHeight: constraints.maxHeight,
                    canCreate: canCreate,
                    canUpdate: canUpdate,
                    canReadLegal: canReadLegal,
                    canReadReconcile: canReadReconcile,
                    canReadMeters: canReadMeters,
                    canWriteMeters: canWriteMeters,
                    canAddMeterReadings: canAddMeterReadings,
                  ),
        bottomNavigationBar: (!isSplit &&
                effectiveDetails != null &&
                (canCreate || canUpdate))
            ? _buildMobileStickyBar(
                context,
                canCreate: canCreate,
                canUpdate: canUpdate,
              )
            : null,
      );
    });
  }

  void _openResidentDossier() {
    final d = _details;
    final accId = d?.accountId;
    if (d == null || accId == null) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ResidentDossierScreen(
          accountId: accId,
          accountTitle: d.accountNumber != null ? 'ЛС ${d.accountNumber}' : null,
        ),
      ),
    );
  }

  void _openDossier360() {
    final d = _details;
    final accId = d?.accountId;
    if (d == null || accId == null) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => AccountDossier360Screen(
          accountId: accId,
          accountTitle:
              d.accountNumber != null ? 'Л/С ${d.accountNumber}' : null,
        ),
      ),
    );
  }

  void _openResidentAnnouncement() {
    final d = _details;
    final accId = d?.accountId;
    if (d == null || accId == null) return;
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
  }

  List<Widget> _buildAppBarActions(
    BuildContext context, {
    required bool isWideHeader,
    required bool isOffline,
    required Color offlineMutedColor,
    required bool canReadAccount,
    required bool canDelete,
    required bool canReadLegal,
    required bool canReadReconcile,
    required bool canScanReconcile,
    required CashierDocumentDetails? effectiveDetails,
  }) {
    final guideButton = IosCircleIconButton(
      key: const ValueKey('accountant_help_button'),
      icon: Icons.help_outline_rounded,
      size: 34,
      iconSize: 18,
      tooltip: 'Инструкция бухгалтера',
      onPressed: () => openAccountantHelp(context, topic: AccountantTopic.account),
    );
    final pdfButton = _downloadingPdf
        ? const Padding(
            padding: EdgeInsets.symmetric(horizontal: 8),
            child: SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          )
        : IosCircleIconButton(
            key: const Key('cashier_appbar_pdf_btn'),
            icon: Icons.picture_as_pdf_rounded,
            size: 34,
            iconSize: 18,
            tooltip: isOffline || _servedFromCache
                ? 'Квитанция PDF по данным устройства'
                : 'Квитанция PDF',
            onPressed: !canReadAccount || effectiveDetails == null ? null : _downloadReceiptPreview,
          );

    if (!isWideHeader) {
      return [
        guideButton,
        const SizedBox(width: 6),
        pdfButton,
        const SizedBox(width: 6),
        IosCircleIconButton(
          icon: Icons.refresh_rounded,
          size: 34,
          iconSize: 18,
          tooltip: 'Обновить',
          onPressed: () => _loadDetails(),
        ),
        const SizedBox(width: 6),
        _buildMobileOverflowMenu(
          context,
          isOffline: isOffline,
          offlineMutedColor: offlineMutedColor,
          canReadAccount: canReadAccount,
          canDelete: canDelete,
          canReadLegal: canReadLegal,
          canReadReconcile: canReadReconcile,
          canScanReconcile: canScanReconcile,
          effectiveDetails: effectiveDetails,
        ),
        const SizedBox(width: 12),
      ];
    }

    return [
      const CashierOutboxHeaderChip(),
      pdfButton,
      const SizedBox(width: 5),
      IosCircleIconButton(
        key: const Key('cashier_appbar_receipt_btn'),
        icon: Icons.receipt_long_rounded,
        size: 34,
        iconSize: 18,
        tooltip: 'Выдать чек',
        onPressed: effectiveDetails == null ? null : () => _openReceiptDialog(),
      ),
      const SizedBox(width: 5),
      IosCircleIconButton(
        key: const Key('cashier_appbar_gis_btn'),
        icon: Icons.playlist_add_rounded,
        size: 34,
        iconSize: 18,
        tooltip: 'Сведения для ГИС ЖКХ',
        onPressed: !canReadAccount || effectiveDetails == null ? null : _openGisExtras,
      ),
      const SizedBox(width: 5),
      guideButton,
      const SizedBox(width: 5),
      IosCircleIconButton(
        icon: Icons.menu_book_rounded,
        size: 34,
        iconSize: 18,
        tooltip: 'Инструкция',
        onPressed: () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const CashierHelpScreen()),
        ),
      ),
      if (canDelete) ...[
        const SizedBox(width: 5),
        if (_deletingDocument)
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 8),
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
            size: 34,
            iconSize: 18,
            tooltip: isOffline
                ? 'Удалить документ (недоступно офлайн)'
                : 'Удалить документ',
            onPressed: isOffline || effectiveDetails == null ? null : _deleteDocument,
          ),
      ],
      if (effectiveDetails != null && effectiveDetails.accountId != null) ...[
        if (canScanReconcile || canReadReconcile) ...[
          const SizedBox(width: 5),
          IosCircleIconButton(
            key: const Key('cashier_appbar_reconcile_btn'),
            icon: Icons.document_scanner_rounded,
            iconColor:
                isOffline ? offlineMutedColor : AppTheme.accent(context),
            size: 34,
            iconSize: 18,
            tooltip: isOffline
                ? 'Сверить по чеку (недоступно офлайн)'
                : 'Сверить по чеку',
            onPressed: isOffline ? null : _openReceiptReconcileSheet,
          ),
        ],
        if (canReadLegal) ...[
          const SizedBox(width: 5),
          IosCircleIconButton(
            key: const Key('cashier_appbar_legal_btn'),
            icon: Icons.gavel_rounded,
            iconColor: effectiveDetails.isActiveCourtDecision == true
                ? AppTheme.red(context)
                : AppTheme.systemPurple,
            size: 34,
            iconSize: 18,
            tooltip: 'Судебно-претензионная работа',
            onPressed: _openLegalCaseSheet,
          ),
        ],
        const SizedBox(width: 5),
        IosCircleIconButton(
          key: const Key('cashier_appbar_dossier360_btn'),
          icon: Icons.person_search_rounded,
          iconColor: AppTheme.systemPurple,
          size: 34,
          iconSize: 18,
          tooltip: 'Досье 360° (жалобы и оплаты)',
          onPressed: _openDossier360,
        ),
        const SizedBox(width: 5),
        IosCircleIconButton(
          icon: Icons.badge_rounded,
          iconColor: AppTheme.accent(context),
          size: 34,
          iconSize: 18,
          tooltip: 'Досье и документы жильца',
          onPressed: _openResidentDossier,
        ),
        const SizedBox(width: 5),
        IosCircleIconButton(
          icon: Icons.campaign_rounded,
          iconColor: AppTheme.orange(context),
          size: 34,
          iconSize: 18,
          tooltip: 'Отправить объявление жильцу',
          onPressed: _openResidentAnnouncement,
        ),
      ],
      const SizedBox(width: 5),
      if (_remoteUpdateBanner != null)
        Padding(
          padding: const EdgeInsets.only(right: 5),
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
                  Icon(Icons.bolt_rounded,
                      size: 15, color: AppTheme.accent(context)),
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
        size: 34,
        iconSize: 18,
        tooltip: 'Обновить',
        onPressed: () => _loadDetails(),
      ),
      const SizedBox(width: 12),
    ];
  }

  Widget _buildMobileOverflowMenu(
    BuildContext context, {
    required bool isOffline,
    required Color offlineMutedColor,
    required bool canReadAccount,
    required bool canDelete,
    required bool canReadLegal,
    required bool canReadReconcile,
    required bool canScanReconcile,
    required CashierDocumentDetails? effectiveDetails,
  }) {
    final hasAccount = effectiveDetails?.accountId != null;
    final cs = Theme.of(context).colorScheme;

    Widget menuRow({
      required IconData icon,
      required Color iconColor,
      required String label,
      Color? textColor,
      bool muted = false,
    }) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IosSquircleIcon(
            icon: icon,
            color: muted ? offlineMutedColor : iconColor,
            size: 28,
          ),
          const SizedBox(width: 10),
          Flexible(
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w500,
                color: muted ? cs.onSurface.withAlpha(120) : textColor,
              ),
            ),
          ),
        ],
      );
    }

    return IosCirclePopupMenuButton<String>(
      key: const Key('cashier_appbar_more_btn'),
      icon: Icons.more_horiz_rounded,
      tooltip: 'Ещё',
      size: 34,
      iconSize: 18,
      isLoading: _deletingDocument,
      onSelected: (action) {
        if (action != 'help' && (_isLoading || _error != null || _deletedRemotely)) return;
        switch (action) {
          case 'receipt':
            if (effectiveDetails != null) _openReceiptDialog();
          case 'gis':
            if (effectiveDetails != null) _openGisExtras();
          case 'reconcile':
            if (!isOffline) _openReceiptReconcileSheet();
          case 'legal':
            _openLegalCaseSheet();
          case 'dossier360':
            _openDossier360();
          case 'dossier':
            _openResidentDossier();
          case 'announcement':
            _openResidentAnnouncement();
          case 'help':
            Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const CashierHelpScreen()),
            );
          case 'delete':
            if (effectiveDetails != null) _deleteDocument();
        }
      },
      itemBuilder: (ctx) => [
        PopupMenuItem<String>(
          value: 'receipt',
          enabled: effectiveDetails != null,
          child: menuRow(
            icon: Icons.receipt_long_rounded,
            iconColor: AppTheme.green(ctx),
            label: 'Выдать чек',
          ),
        ),
        PopupMenuItem<String>(
          value: 'gis',
          enabled: canReadAccount && effectiveDetails != null,
          child: menuRow(
            icon: Icons.playlist_add_rounded,
            iconColor: AppTheme.systemIndigo,
            label: 'Сведения для ГИС ЖКХ',
          ),
        ),
        if (hasAccount) ...[
          const PopupMenuDivider(),
          if (canScanReconcile || canReadReconcile)
            PopupMenuItem<String>(
              value: 'reconcile',
              enabled: !isOffline,
              child: menuRow(
                icon: Icons.document_scanner_rounded,
                iconColor: AppTheme.accent(ctx),
                label: isOffline
                    ? 'Сверить по чеку (офлайн)'
                    : 'Сверить по чеку',
                muted: isOffline,
              ),
            ),
          if (canReadLegal)
            PopupMenuItem<String>(
              value: 'legal',
              child: menuRow(
                icon: Icons.gavel_rounded,
                iconColor: effectiveDetails?.isActiveCourtDecision == true
                    ? AppTheme.red(ctx)
                    : AppTheme.systemPurple,
                label: 'Судебно-претензионная работа',
              ),
            ),
          PopupMenuItem<String>(
            value: 'dossier360',
            child: menuRow(
              icon: Icons.person_search_rounded,
              iconColor: AppTheme.systemPurple,
              label: 'Досье 360° (жалобы и оплаты)',
            ),
          ),
          PopupMenuItem<String>(
            value: 'dossier',
            child: menuRow(
              icon: Icons.badge_rounded,
              iconColor: AppTheme.accent(ctx),
              label: 'Досье и документы жильца',
            ),
          ),
          PopupMenuItem<String>(
            value: 'announcement',
            child: menuRow(
              icon: Icons.campaign_rounded,
              iconColor: AppTheme.orange(ctx),
              label: 'Отправить объявление жильцу',
            ),
          ),
        ],
        const PopupMenuDivider(),
        PopupMenuItem<String>(
          value: 'help',
          child: menuRow(
            icon: Icons.help_outline_rounded,
            iconColor: AppTheme.systemTeal,
            label: 'Инструкция',
          ),
        ),
        if (canDelete) ...[
          const PopupMenuDivider(),
          PopupMenuItem<String>(
            value: 'delete',
            enabled: !isOffline && effectiveDetails != null && !_deletingDocument,
            child: menuRow(
              icon: Icons.delete_outline_rounded,
              iconColor: AppTheme.red(ctx),
              textColor: AppTheme.red(ctx),
              label: isOffline
                  ? 'Удалить документ (офлайн)'
                  : 'Удалить документ',
              muted: isOffline,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildLoadedBody(
    BuildContext context,
    CashierDocumentDetails effectiveDetails,
    List<OfflineOutboxDb> pendingOps,
    double pendingPaidSum, {
    required bool isSplit,
    required bool isWideHeader,
    required double viewportWidth,
    required double viewportHeight,
    required bool canCreate,
    required bool canUpdate,
    required bool canReadLegal,
    required bool canReadReconcile,
    required bool canReadMeters,
    required bool canWriteMeters,
    required bool canAddMeterReadings,
  }) {
    final freshnessCard = _servedFromCache
        ? OfflineFreshnessBadge(cachedAt: _cachedAt, onRefresh: _loadDetails)
        : null;
    final pendingCard =
        pendingOps.isNotEmpty ? _buildPendingOutboxCard(context, pendingOps) : null;

    final stored = effectiveDetails.raw['charge_breakdown'];
    // В формуле сохранён только автоматический зачёт. В кассе нужен итог
    // строки ПД с ручными корректировками за тот же месяц.
    final snapshot = stored is Map
        ? {
            for (final row in effectiveDetails.services)
              if (stored[row.key] is Map)
                row.key: {...stored[row.key] as Map, 'recalc': row.recalc.toString()},
          }
        : null;
    final chargeModes = billingDetails(snapshot).map((key, line) => MapEntry(key, chargeMode(line)));

    void showCalculation([String? service]) => showChargeBreakdown(
      context, ref, documentId: effectiveDetails.id, snapshot: snapshot,
      service: service, pending: pendingOps.isNotEmpty,
    );

    Future<void> previewAfterReading(MeterValueModel value) async {
      final month = DateTime.tryParse(value.period ?? value.readingDate ?? '');
      final docMonth = DateTime.tryParse(effectiveDetails.periodDate ?? '');
      final accountId = effectiveDetails.accountId;
      final resource = value.resource;
      if (value.id <= 0 || value.status != 'active' ||
          resource == null || !MeterUiHelper.resourceCodes.contains(resource) ||
          month == null || docMonth == null || month.year != docMonth.year ||
          month.month != docMonth.month || accountId == null ||
          _refreshRequired || ref.read(isOfflineProvider) ||
          !ref.read(permissionStateProvider).hasPermission(PermissionKey.accountCreate)) {
        return;
      }
      final result = await Navigator.of(context).push<BillingRow>(MaterialPageRoute(
        builder: (_) => ChargePreviewScreen(
          selection: billingSelection(month: month, accountId: accountId, resource: resource),
          scope: 'ЛС ${effectiveDetails.accountNumber ?? accountId} · ${MeterUiHelper.resourceLabel(resource)}',
        ),
      ));
      if (mounted && result != null) _refreshAfterSuccess();
    }

    void handleServiceTap(CashierServiceRow row) {
      setState(() {
        _selectedServiceKey = row.key;
        _desktopPanelMode = CashierPanelMode.pay;
        _desktopPaySubMode = CashierPaySubMode.byService;
      });
      if (!isSplit) {
        _openMobileOperationSheet(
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
          onChargeTap: showCalculation,
          onOpenLegalCase: (canReadLegal && effectiveDetails.accountId != null)
              ? _openLegalCaseSheet
              : null,
          onPreviewDecisionFile: (canReadLegal &&
                  effectiveDetails.accountId != null &&
                  effectiveDetails.legalCase?.hasDecisionFile == true)
              ? _previewDecisionFile
              : null,
          metersSummaryListenable:
              (canReadMeters && effectiveDetails.accountId != null)
                  ? _metersChipNotifier
                  : null,
          onOpenMeters:
              (canReadMeters && effectiveDetails.accountId != null)
                  ? _scrollToMetersCard
                  : null,
          onEditPhone: (ref
                      .watch(permissionStateProvider)
                      .hasPermission(PermissionKey.accountUpdate) &&
                  effectiveDetails.accountId != null)
              ? _editAccountPhone
              : null,
        );

    Widget buildMetersCard({required bool initiallyExpanded}) =>
        CashierMetersCard(
          key: _metersCardKey,
          accountId: effectiveDetails.accountId!,
          accountNumber: effectiveDetails.accountNumber,
          canWrite: canWriteMeters,
          canAddReadings: canAddMeterReadings,
          initiallyExpanded: initiallyExpanded,
          expandTrigger: _metersExpandTrigger,
          onReadingSaved: canCreate && pendingOps.isEmpty && !effectiveDetails.isOffBalance &&
                  !_servedFromCache && effectiveDetails.raw['is_closed'] != true
              ? previewAfterReading : null,
          onSummaryChanged: (summary) {
            if (_metersChipNotifier.value != summary) {
              _metersChipNotifier.value = summary;
            }
          },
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
          chargeModes: chargeModes,
          onChargeTap: showCalculation,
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
          isExpanded: isSplit && _historyExpanded,
          onToggleExpand: isSplit
              ? () => setState(() => _historyExpanded = !_historyExpanded)
              : null,
          onLoadOperations: () => _loadOperations(),
          onJournalRoute: (route) => _paymentSheet = route,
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
      // На Desktop / Web левая колонка всегда фиксирована без внешнего скролла:
      // блок услуг и блок «Финансовая история и журнал» прокручиваются
      // независимо внутри собственных IsolatedScrollArea, а при необходимости
      // историю можно развернуть на всю высоту кнопкой «Развернуть».
      // Аварийный внешний скролл включается только при экстремально низкой
      // высоте окна, когда верхние карточки физически не помещаются по высоте,
      // чтобы исключить RenderFlex overflow. На телефонах (< 960px) сохраняется
      // обычный вертикальный скролл всей страницы.
      final hasHeaderChips = effectiveDetails.penaltiesSummary.count > 0 ||
          effectiveDetails.advance.available > 0.005 ||
          effectiveDetails.advance.appliedNow > 0.005 ||
          effectiveDetails.legalCase?.hasDecisionFile == true;
      final extraBannersH = (freshnessCard != null ? 56.0 : 0.0) +
          (pendingCard != null ? 72.0 : 0.0) +
          (!effectiveDetails.isLatestPeriod ? 52.0 : 0.0) +
          (effectiveDetails.isOffBalance ? 52.0 : 0.0) +
          (effectiveDetails.resident != null ? 76.0 : 0.0) +
          (hasHeaderChips ? 34.0 : 0.0);

      final effectiveHeight = viewportHeight - extraBannersH;
      final sectionGap = viewportHeight >= 860 ? 12.0 : 8.0;
      final servicesMaxRowsHeight = effectiveHeight >= 900
          ? 190.0
          : (effectiveHeight >= 760
              ? 135.0
              : (effectiveHeight >= 660 ? 100.0 : 76.0));

      final leftPaneWidth = (viewportWidth - 440.0 - 44.0).clamp(320.0, 2000.0);
      final servicesInnerWidth = leftPaneWidth - 28.0;
      final servicesChromeH = servicesInnerWidth >= 620.0 ? 116.0 : 58.0;
      final xlsCardH = _xlsDetails.isNotEmpty ? 60.0 : 0.0;
      final bodyAvailH =
          viewportHeight - 56.0 - (viewportHeight >= 820 ? 28.0 : 20.0);
      final minFixedColumnH = 160.0 +
          extraBannersH +
          servicesChromeH +
          servicesMaxRowsHeight +
          (sectionGap * 2) +
          xlsCardH +
          100.0;
      final useFixedLeftSplit = bodyAvailH >= minFixedColumnH;
      final scrollableHistoryMaxHeight =
          (viewportHeight - 220.0).clamp(280.0, 520.0);

      final Widget leftPane;
      if (_historyExpanded) {
        leftPane = Column(
          key: const Key('cashier_expanded_history_column'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: buildUnifiedHistory(
                isolateScroll: true,
                fillHeight: true,
              ),
            ),
          ],
        );
      } else if (useFixedLeftSplit) {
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
                  maxListHeight: scrollableHistoryMaxHeight,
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
                  refreshRequired: _refreshRequired,
                  retryRefresh: _refreshFailed ? _refreshAfterOperation : null,
                  onOperationSuccess: _refreshAfterSuccess,
                  onConflictReload: _refreshAfterOperation,
                  onOpenReceipt: _openReceiptDialog,
                ),
                if (canReadMeters && effectiveDetails.accountId != null) ...[
                  const SizedBox(height: 12),
                  buildMetersCard(initiallyExpanded: true),
                ],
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
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 48),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!isWideHeader && _remoteUpdateBanner != null) ...[
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: AppTheme.accent(context).withAlpha(24),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppTheme.accent(context).withAlpha(90)),
                ),
                child: Row(
                  children: [
                    Icon(Icons.bolt_rounded, size: 16, color: AppTheme.accent(context)),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _remoteUpdateBanner!,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: AppTheme.accent(context),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
            ],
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
            if (canReadMeters && effectiveDetails.accountId != null) ...[
              buildMetersCard(initiallyExpanded: false),
              const SizedBox(height: 12),
            ],
            buildUnifiedHistory(isolateScroll: false, fillHeight: false),
          ],
        ),
      ),
    );
  }

  Widget _buildMobileStickyBar(
    BuildContext context, {
    required bool canCreate,
    required bool canUpdate,
  }) {
    final width = MediaQuery.sizeOf(context).width;
    final scaledSize = MediaQuery.textScalerOf(context).scale(13);
    final compact = width < 440 || scaledSize > 15;
    final stackButtons = width < 400 && scaledSize > 15;
    final padding = compact ? const EdgeInsets.symmetric(horizontal: 4, vertical: 8) : null;
    final labelStyle = compact ? const TextStyle(fontSize: 13, fontWeight: FontWeight.w600) : null;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final paymentButtons = [
      FilledButton.icon(
        onPressed: () => _openMobileOperationSheet(
          mode: CashierPanelMode.pay,
          paySubMode: CashierPaySubMode.smart,
        ),
        style: FilledButton.styleFrom(
          backgroundColor: dark ? AppTheme.green(context) : const Color(0xFF007436),
          foregroundColor: dark ? Colors.black : Colors.white,
          padding: padding,
        ),
        icon: compact ? null : const Icon(Icons.payments_rounded, size: 18),
        label: Text('Принять оплату', textAlign: TextAlign.center, style: labelStyle),
      ),
      OutlinedButton(
        onPressed: () => _openMobileOperationSheet(
          mode: CashierPanelMode.pay,
          paySubMode: CashierPaySubMode.byService,
        ),
        style: OutlinedButton.styleFrom(
          padding: padding,
          foregroundColor: dark ? const Color(0xFF70B7FF) : const Color(0xFF005CBF),
        ),
        child: Text('Оплата по услуге', textAlign: TextAlign.center, style: labelStyle),
      ),
    ];
    final colors = Theme.of(context).colorScheme;
    return DecoratedBox(
      key: const Key('cashier_mobile_bottom_bar'),
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(top: BorderSide(color: colors.onSurface.withAlpha(dark ? 65 : 42))),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withAlpha(dark ? 48 : 14),
            blurRadius: 10,
            offset: const Offset(0, -3),
          ),
        ],
      ),
      child: SafeArea(
        top: false,
        minimum: const EdgeInsets.fromLTRB(12, 10, 12, 8),
        child: Row(
          children: [
            if (canCreate)
              Expanded(
                child: stackButtons
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: 4,
                        children: paymentButtons,
                      )
                    : Row(
                        spacing: 8,
                        children: [for (final button in paymentButtons) Expanded(child: button)],
                      ),
              )
            else if (canUpdate)
              Expanded(
                child: FilledButton.tonalIcon(
                  onPressed: () => _openMobileOperationSheet(
                    mode: CashierPanelMode.correct,
                  ),
                  icon: const Icon(Icons.edit_note_rounded, size: 18),
                  label: const Text('Корректировка'),
                ),
              ),
            const SizedBox(width: 6),
            Tooltip(
              message: 'Выдать чек об оплате',
              child: TextButton(
                key: const Key('cashier_mobile_receipt_btn'),
                style: TextButton.styleFrom(
                  minimumSize: const Size(48, 48),
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                  foregroundColor: colors.onSurfaceVariant,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                onPressed: () => _openReceiptDialog(),
                child: const Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.receipt_long_outlined, size: 20),
                    Text('Чек', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                  ],
                ),
              ),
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
