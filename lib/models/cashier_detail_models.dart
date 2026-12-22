import 'dart:convert';

import '../database/database.dart';
import '../utils/api_json.dart';
import '../repositories/offline_outbox_repository.dart';
import '../utils/gost_qr_builder.dart';
import '../utils/meter_number.dart';
import '../utils/money_format.dart';
import 'legal_case_models.dart';

double _toDouble(dynamic v) => asDoubleOrNull(v) ?? 0.0;

int _toInt(dynamic v, [int fallback = 0]) => asIntOrNull(v) ?? fallback;

double _round2(double v) => (v * 100).roundToDouble() / 100.0;

/// Строка услуги в платёжном документе (базовая или дополнительная).
class CashierServiceRow {
  final String key;
  final String label;
  final double debtStart;
  final double charged;
  final double paid;
  final double recalc;
  final double debtEnd;
  final bool isExtra;
  final String? gisStatus;

  const CashierServiceRow({
    required this.key,
    required this.label,
    required this.debtStart,
    required this.charged,
    required this.paid,
    required this.recalc,
    required this.debtEnd,
    this.isExtra = false,
    this.gisStatus,
  });

  bool get isAllZero =>
      debtStart.abs() < 0.005 &&
      charged.abs() < 0.005 &&
      paid.abs() < 0.005 &&
      recalc.abs() < 0.005 &&
      debtEnd.abs() < 0.005;

  bool get isOverpaid => debtEnd <= -0.005;
  bool get hasDebt => debtEnd >= 0.005;

  factory CashierServiceRow.fromJson(Map<String, dynamic> j) => CashierServiceRow(
        key: (j['key'] ?? '').toString(),
        label: (j['label'] ?? j['key'] ?? '').toString(),
        debtStart: _toDouble(j['debt_start']),
        charged: _toDouble(j['charged']),
        paid: _toDouble(j['paid']),
        recalc: _toDouble(j['recalc']),
        debtEnd: _toDouble(j['debt_end']),
        isExtra: j['is_extra'] == true,
        gisStatus: j['gis_status']?.toString(),
      );

  CashierServiceRow copyWith({
    double? debtStart,
    double? charged,
    double? paid,
    double? recalc,
    double? debtEnd,
  }) {
    return CashierServiceRow(
      key: key,
      label: label,
      debtStart: debtStart ?? this.debtStart,
      charged: charged ?? this.charged,
      paid: paid ?? this.paid,
      recalc: recalc ?? this.recalc,
      debtEnd: debtEnd ?? this.debtEnd,
      isExtra: isExtra,
      gisStatus: gisStatus,
    );
  }
}

/// Итоговые суммы по документу.
class CashierTotals {
  final double debtStart;
  final double charged;
  final double paid;
  final double recalc;
  final double debtEnd;

  const CashierTotals({
    required this.debtStart,
    required this.charged,
    required this.paid,
    required this.recalc,
    required this.debtEnd,
  });

  factory CashierTotals.fromJson(Map<String, dynamic>? j) {
    final m = j ?? const {};
    return CashierTotals(
      debtStart: _toDouble(m['debt_start']),
      charged: _toDouble(m['charged']),
      paid: _toDouble(m['paid']),
      recalc: _toDouble(m['recalc']),
      debtEnd: _toDouble(m['debt_end']),
    );
  }

  CashierTotals copyWith({
    double? debtStart,
    double? charged,
    double? paid,
    double? recalc,
    double? debtEnd,
  }) =>
      CashierTotals(
        debtStart: debtStart ?? this.debtStart,
        charged: charged ?? this.charged,
        paid: paid ?? this.paid,
        recalc: recalc ?? this.recalc,
        debtEnd: debtEnd ?? this.debtEnd,
      );
}

class CashierPenaltyItem {
  final int id;
  final String kind;
  final String? reason;
  final double amount;

  const CashierPenaltyItem({
    required this.id,
    required this.kind,
    this.reason,
    required this.amount,
  });

  factory CashierPenaltyItem.fromJson(Map<String, dynamic> j) =>
      CashierPenaltyItem(
        id: _toInt(j['id']),
        kind: (j['kind'] ?? 'Пени').toString(),
        reason: j['reason']?.toString(),
        amount: _toDouble(j['amount']),
      );
}

class CashierPenaltiesSummary {
  final int count;
  final double total;
  final List<CashierPenaltyItem> items;

  const CashierPenaltiesSummary({
    this.count = 0,
    this.total = 0.0,
    this.items = const [],
  });

  factory CashierPenaltiesSummary.fromJson(Map<String, dynamic>? j) {
    if (j == null) return const CashierPenaltiesSummary();
    final rawItems = (j['items'] as List?) ?? const [];
    return CashierPenaltiesSummary(
      count: _toInt(j['count'], rawItems.length),
      total: _toDouble(j['total']),
      items: rawItems
          .whereType<Map>()
          .map((e) => CashierPenaltyItem.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
    );
  }
}

class CashierUndoSummary {
  final int? operationId;
  final String? txGroupId;
  final String operationType;
  final String typeLabel;
  final double totalAmount;
  final int servicesCount;
  final String? createdAt;
  final String? description;

  const CashierUndoSummary({
    this.operationId,
    this.txGroupId,
    required this.operationType,
    required this.typeLabel,
    required this.totalAmount,
    required this.servicesCount,
    this.createdAt,
    this.description,
  });

  factory CashierUndoSummary.fromJson(Map<String, dynamic> j) {
    int? opId = j['operation_id'] != null ? _toInt(j['operation_id']) : null;
    final svcsRaw = j['services'];
    if (opId == null && svcsRaw is List && svcsRaw.isNotEmpty) {
      final first = svcsRaw.first;
      if (first is Map && first['id'] != null) {
        opId = _toInt(first['id']);
      }
    }
    final rawLabel = j['operation_label'] ?? j['type_label'] ?? j['operation_type'] ?? '';
    final rawCount = j['items_count'] ??
        j['services_count'] ??
        (svcsRaw is List && svcsRaw.isNotEmpty ? svcsRaw.length : 1);
    return CashierUndoSummary(
      operationId: opId,
      txGroupId: j['tx_group_id']?.toString(),
      operationType: (j['operation_type'] ?? '').toString(),
      typeLabel: rawLabel.toString(),
      totalAmount: _toDouble(j['total_amount'] ?? j['amount']),
      servicesCount: _toInt(rawCount, 1),
      createdAt: j['created_at']?.toString(),
      description: (j['description'] ?? j['note'])?.toString(),
    );
  }
}

class CashierAdvanceState {
  final double available;
  final double appliedNow;

  const CashierAdvanceState({this.available = 0.0, this.appliedNow = 0.0});

  factory CashierAdvanceState.fromJson(Map<String, dynamic>? j) {
    if (j == null) return const CashierAdvanceState();
    return CashierAdvanceState(
      available: _toDouble(j['available']),
      appliedNow: _toDouble(j['applied_now']),
    );
  }
}

class CashierPeriodRow {
  final int id;
  final String? periodDate;
  final double charged;
  final double paid;
  final double recalc;
  final double prevBalance;
  final double balance;
  final double computedBalance;
  final bool isDebt;
  final bool isOverpayment;
  final bool isCurrent;
  final bool isFirst;

  const CashierPeriodRow({
    required this.id,
    this.periodDate,
    required this.charged,
    required this.paid,
    required this.recalc,
    required this.prevBalance,
    required this.balance,
    required this.computedBalance,
    required this.isDebt,
    required this.isOverpayment,
    required this.isCurrent,
    required this.isFirst,
  });

  factory CashierPeriodRow.fromJson(Map<String, dynamic> j) => CashierPeriodRow(
        id: _toInt(j['id']),
        periodDate: j['period_date']?.toString(),
        charged: _toDouble(j['charged']),
        paid: _toDouble(j['paid']),
        recalc: _toDouble(j['recalc']),
        prevBalance: _toDouble(j['prev_balance']),
        balance: _toDouble(j['balance'] ?? j['debt_end']),
        computedBalance: _toDouble(j['computed_balance'] ?? j['balance']),
        isDebt: j['is_debt'] == true,
        isOverpayment: j['is_overpayment'] == true,
        isCurrent: j['is_current'] == true,
        isFirst: j['is_first'] == true,
      );
}

class CashierLedgerEvent {
  final String kind;
  final String? date;
  final String label;
  final String detail;
  final double amount;
  final double balanceAfter;
  final int? docId;
  final String? periodDate;
  final String? periodLabel;
  final String? source;
  final int? operationId;
  final String? txGroupId;
  final int? reconcileItemId;
  final bool hasReceiptScan;
  final bool isPendingLocal;

  const CashierLedgerEvent({
    required this.kind,
    this.date,
    required this.label,
    required this.detail,
    required this.amount,
    required this.balanceAfter,
    this.docId,
    this.periodDate,
    this.periodLabel,
    this.source,
    this.operationId,
    this.txGroupId,
    this.reconcileItemId,
    this.hasReceiptScan = false,
    this.isPendingLocal = false,
  });

  factory CashierLedgerEvent.fromJson(Map<String, dynamic> j) {
    final recId =
        j['reconcile_item_id'] != null ? _toInt(j['reconcile_item_id']) : null;
    return CashierLedgerEvent(
      kind: (j['kind'] ?? '').toString(),
      date: j['date']?.toString(),
      label: (j['label'] ?? '').toString(),
      detail: (j['detail'] ?? '').toString(),
      amount: _toDouble(j['amount']),
      balanceAfter: _toDouble(j['balance_after']),
      docId: j['doc_id'] != null ? _toInt(j['doc_id']) : null,
      periodDate: j['period_date']?.toString(),
      periodLabel: j['period_label']?.toString(),
      source: j['source']?.toString(),
      operationId: j['operation_id'] != null ? _toInt(j['operation_id']) : null,
      txGroupId: j['tx_group_id']?.toString(),
      reconcileItemId: recId,
      hasReceiptScan: j['has_receipt_scan'] == true || recId != null,
    );
  }
}

class CashierOperationItem {
  final int id;
  final String operationType;
  final String operationLabel;
  final String? service;
  final String serviceLabel;
  final String? fieldName;
  final String? txGroupId;
  final double amount;
  final double? oldValue;
  final double? newValue;
  final double? oldDebtEnd;
  final double? newDebtEnd;
  final bool isUndone;
  final String? note;
  final int? createdBy;
  final String? createdByName;
  final String? paymentDate;
  final String? paymentMethod;
  final String? periodFrom;
  final String? periodTo;
  final String? createdAt;
  final String? clientCreatedAt;
  final String? clientTxId;
  final int? reconcileItemId;
  final bool hasReceiptScan;

  const CashierOperationItem({
    required this.id,
    required this.operationType,
    required this.operationLabel,
    this.service,
    required this.serviceLabel,
    this.fieldName,
    this.txGroupId,
    required this.amount,
    this.oldValue,
    this.newValue,
    this.oldDebtEnd,
    this.newDebtEnd,
    required this.isUndone,
    this.note,
    this.createdBy,
    this.createdByName,
    this.paymentDate,
    this.paymentMethod,
    this.periodFrom,
    this.periodTo,
    this.createdAt,
    this.clientCreatedAt,
    this.clientTxId,
    this.reconcileItemId,
    this.hasReceiptScan = false,
  });

  factory CashierOperationItem.fromJson(Map<String, dynamic> j) {
    final recId =
        j['reconcile_item_id'] != null ? _toInt(j['reconcile_item_id']) : null;
    return CashierOperationItem(
      id: _toInt(j['id']),
      operationType: (j['operation_type'] ?? '').toString(),
      operationLabel: (j['operation_label'] ?? j['operation_type'] ?? '').toString(),
      service: j['service']?.toString(),
      serviceLabel: (j['service_label'] ?? j['service'] ?? '—').toString(),
      fieldName: j['field_name']?.toString(),
      txGroupId: j['tx_group_id']?.toString(),
      amount: _toDouble(j['amount']),
      oldValue: j['old_value'] != null ? _toDouble(j['old_value']) : null,
      newValue: j['new_value'] != null ? _toDouble(j['new_value']) : null,
      oldDebtEnd: j['old_debt_end'] != null ? _toDouble(j['old_debt_end']) : null,
      newDebtEnd: j['new_debt_end'] != null ? _toDouble(j['new_debt_end']) : null,
      isUndone: j['is_undone'] == true,
      note: j['note']?.toString(),
      createdBy: j['created_by'] != null ? _toInt(j['created_by']) : null,
      createdByName: j['created_by_name']?.toString(),
      paymentDate: j['payment_date']?.toString(),
      paymentMethod: j['payment_method']?.toString(),
      periodFrom: j['period_from']?.toString(),
      periodTo: j['period_to']?.toString(),
      createdAt: j['created_at']?.toString(),
      clientCreatedAt: j['client_created_at']?.toString(),
      clientTxId: j['client_tx_id']?.toString(),
      reconcileItemId: recId,
      hasReceiptScan: j['has_receipt_scan'] == true || recId != null,
    );
  }
}

class CashierOperationsPage {
  final int docId;
  final int count;
  final int total;
  final int limit;
  final int offset;
  final bool truncated;
  final List<CashierOperationItem> operations;

  const CashierOperationsPage({
    required this.docId,
    required this.count,
    required this.total,
    required this.limit,
    required this.offset,
    required this.truncated,
    required this.operations,
  });

  factory CashierOperationsPage.fromJson(Map<String, dynamic> j) {
    final ops = ((j['operations'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => CashierOperationItem.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    return CashierOperationsPage(
      docId: _toInt(j['doc_id']),
      count: _toInt(j['count'], ops.length),
      total: _toInt(j['total'], ops.length),
      limit: _toInt(j['limit'], 200),
      offset: _toInt(j['offset'], 0),
      truncated: j['truncated'] == true,
      operations: ops,
    );
  }
}

/// Полная модель карточки платёжного документа (`GET /payment-documents/{id}/details`).
class CashierDocumentDetails {
  // Локальная кассовая корректировка могла изменить начисленную сумму
  // после последней синхронизации, не изменяя серверный снимок формулы.
  Map<String, dynamic>? receiptBreakdown(CashierServiceRow row) {
    final snapshots = raw['charge_breakdown'];
    if (snapshots is! Map) return null;
    final line = snapshots[row.key];
    if (line is! Map) return null;
    final saved = MeterNumber.tryParse(line['amount']?.toString());
    if (saved == null || saved != MeterNumber.tryParse(row.charged.toString())) {
      return null;
    }
    return Map<String, dynamic>.from(line);
  }

  final int id;
  final int? accountId;
  final String? accountNumber;
  final String? updatedAt;
  final String? fio;
  final String? phone;
  final String? address;
  final String? locationName;
  final double? area;
  final String? cadastralNumber;
  final int? roomsCount;
  final String? periodDate;
  final String? gisPdType;
  final String documentStatus; // paid | partial | debt | overpaid
  final bool isLatestPeriod;
  final int latestDocId;
  final String? latestPeriodDate;
  final CashierPenaltiesSummary penaltiesSummary;
  final bool undoAvailable;
  final bool redoAvailable;
  final CashierUndoSummary? lastUndoableSummary;
  final CashierUndoSummary? lastRedoableSummary;
  final List<CashierServiceRow> services;
  final CashierTotals totals;
  final Map<String, dynamic>? resident;
  final CashierAdvanceState advance;
  final List<CashierPeriodRow> periodHistory;
  final List<CashierLedgerEvent> ledger;
  final Map<String, dynamic>? accountingStart;
  final String? estimatedPeriodFrom;
  final List<ReceiptDebtItem> debtBreakdown;
  final LegalCaseSummary? legalCase;
  final bool hasCourtDecision;
  final Map<String, dynamic> raw;

  bool get isActiveCourtDecision =>
      (legalCase?.isActiveCourtDecision ?? false) ||
      (legalCase == null && hasCourtDecision);

  bool get isOffBalance => raw['is_off_balance'] == true;
  String? get offBalanceReason => raw['off_balance_reason']?.toString();
  String? get accountQrInviteToken {
    final tok = (raw['account_qr_invite_token'] ?? raw['qr_invite_token'] ?? '')
        .toString()
        .trim();
    return tok.isNotEmpty ? tok : null;
  }

  const CashierDocumentDetails({
    required this.id,
    this.accountId,
    this.accountNumber,
    this.updatedAt,
    this.fio,
    this.phone,
    this.address,
    this.locationName,
    this.area,
    this.cadastralNumber,
    this.roomsCount,
    this.periodDate,
    this.gisPdType,
    required this.documentStatus,
    required this.isLatestPeriod,
    required this.latestDocId,
    this.latestPeriodDate,
    required this.penaltiesSummary,
    required this.undoAvailable,
    required this.redoAvailable,
    this.lastUndoableSummary,
    this.lastRedoableSummary,
    required this.services,
    required this.totals,
    this.resident,
    required this.advance,
    required this.periodHistory,
    required this.ledger,
    this.accountingStart,
    this.estimatedPeriodFrom,
    this.debtBreakdown = const [],
    this.legalCase,
    this.hasCourtDecision = false,
    required this.raw,
  });

  factory CashierDocumentDetails.fromJson(Map<String, dynamic> j) {
    final services = ((j['services'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => CashierServiceRow.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    final totals = CashierTotals.fromJson(
      j['totals'] is Map ? Map<String, dynamic>.from(j['totals'] as Map) : null,
    );
    final derivedStatus = totals.debtEnd <= -0.005
        ? 'overpaid'
        : (totals.debtEnd >= 0.005
            ? (totals.paid >= 0.005 ? 'partial' : 'debt')
            : 'paid');
    final parsedLegalCase = LegalCaseSummary.tryFromDynamic(j['legal_case']);
    final parsedHasCourtDecision =
        (parsedLegalCase?.isActiveCourtDecision ?? false) ||
        (parsedLegalCase == null && j['has_court_decision'] == true);

    return CashierDocumentDetails(
      id: _toInt(j['id']),
      accountId: j['account_id'] != null ? _toInt(j['account_id']) : null,
      accountNumber: j['account_number']?.toString(),
      updatedAt: j['updated_at']?.toString(),
      fio: j['fio']?.toString(),
      phone: j['phone']?.toString(),
      address: j['address']?.toString(),
      locationName: j['location_name']?.toString(),
      area: j['area'] != null ? _toDouble(j['area']) : null,
      cadastralNumber: j['cadastral_number']?.toString(),
      roomsCount: j['rooms_count'] != null ? _toInt(j['rooms_count']) : null,
      periodDate: j['period_date']?.toString(),
      gisPdType: j['gis_pd_type']?.toString(),
      documentStatus: (j['document_status']?.toString().isNotEmpty == true)
          ? j['document_status'].toString()
          : derivedStatus,
      isLatestPeriod: j['is_latest_period'] != false,
      latestDocId: _toInt(j['latest_doc_id'], _toInt(j['id'])),
      latestPeriodDate: j['latest_period_date']?.toString(),
      penaltiesSummary: CashierPenaltiesSummary.fromJson(
        j['penalties_summary'] is Map
            ? Map<String, dynamic>.from(j['penalties_summary'] as Map)
            : null,
      ),
      undoAvailable: j['undo_available'] == true,
      redoAvailable: j['redo_available'] == true,
      lastUndoableSummary: j['last_undoable_summary'] is Map
          ? CashierUndoSummary.fromJson(
              Map<String, dynamic>.from(j['last_undoable_summary'] as Map),
            )
          : null,
      lastRedoableSummary: j['last_redoable_summary'] is Map
          ? CashierUndoSummary.fromJson(
              Map<String, dynamic>.from(j['last_redoable_summary'] as Map),
            )
          : null,
      services: services,
      totals: totals,
      resident: j['resident'] is Map
          ? Map<String, dynamic>.from(j['resident'] as Map)
          : null,
      advance: CashierAdvanceState.fromJson(
        j['advance'] is Map ? Map<String, dynamic>.from(j['advance'] as Map) : null,
      ),
      periodHistory: ((j['period_history'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => CashierPeriodRow.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      ledger: ((j['ledger'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => CashierLedgerEvent.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      accountingStart: j['accounting_start'] is Map
          ? Map<String, dynamic>.from(j['accounting_start'] as Map)
          : null,
      estimatedPeriodFrom: j['estimated_period_from']?.toString(),
      debtBreakdown: ((j['debt_breakdown'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => ReceiptDebtItem.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      legalCase: parsedLegalCase,
      hasCourtDecision: parsedHasCourtDecision,
      raw: Map<String, dynamic>.from(j),
    );
  }

  /// Возвращает копию с обновлённой проекцией судебно-претензионного дела.
  CashierDocumentDetails copyWithLegalCase(LegalCaseSummary? nextLegalCase) {
    final nextHasDecision = nextLegalCase?.isActiveCourtDecision ?? false;
    final nextRaw = Map<String, dynamic>.from(raw)
      ..['legal_case'] = nextLegalCase?.toJson()
      ..['has_court_decision'] = nextHasDecision;
    return CashierDocumentDetails(
      id: id,
      accountId: accountId,
      accountNumber: accountNumber,
      updatedAt: updatedAt,
      fio: fio,
      phone: phone,
      address: address,
      locationName: locationName,
      area: area,
      cadastralNumber: cadastralNumber,
      roomsCount: roomsCount,
      periodDate: periodDate,
      gisPdType: gisPdType,
      documentStatus: documentStatus,
      isLatestPeriod: isLatestPeriod,
      latestDocId: latestDocId,
      latestPeriodDate: latestPeriodDate,
      penaltiesSummary: penaltiesSummary,
      undoAvailable: undoAvailable,
      redoAvailable: redoAvailable,
      lastUndoableSummary: lastUndoableSummary,
      lastRedoableSummary: lastRedoableSummary,
      services: services,
      totals: totals,
      resident: resident,
      advance: advance,
      periodHistory: periodHistory,
      ledger: ledger,
      accountingStart: accountingStart,
      estimatedPeriodFrom: estimatedPeriodFrom,
      debtBreakdown: debtBreakdown,
      legalCase: nextLegalCase,
      hasCourtDecision: nextHasDecision,
      raw: nextRaw,
    );
  }

  /// Честный Optimistic UI: применяет все локально ожидающие операции из
  /// `offline_outbox` к строкам `services`, итогам `totals` и ленте `ledger`
  /// для `pay`, `pay_auto`, `recalc`, `charge` и `correct`.
  CashierDocumentDetails withPendingOutbox(List<OfflineOutboxDb> pendingOps) {
    if (pendingOps.isEmpty) return this;

    final updatedServices = List<CashierServiceRow>.from(services);
    var tDebtStart = totals.debtStart;
    var tCharged = totals.charged;
    var tPaid = totals.paid;
    var tRecalc = totals.recalc;
    var tDebtEnd = totals.debtEnd;
    final optimisticEvents = <CashierLedgerEvent>[];

    int findSvcIdx(String key) => updatedServices.indexWhere((s) => s.key == key);

    for (final op in pendingOps) {
      Map<String, dynamic> payload = const {};
      try {
        final decoded = jsonDecode(op.payloadJson);
        if (decoded is Map) {
          payload = Map<String, dynamic>.from(decoded);
        }
      } catch (_) {}

      final opDateIso =
          payload['payment_date']?.toString() ?? op.clientCreatedAt.toLocal().toIso8601String();

      if (op.operationType == OutboxOperationType.cashierPayment) {
        var opSum = 0.0;
        payload.forEach((k, v) {
          if (k.startsWith('paid_')) {
            final amt = _toDouble(v);
            if (amt > 0.004) {
              opSum += amt;
              final svcKey = k.substring('paid_'.length);
              final idx = findSvcIdx(svcKey);
              if (idx >= 0) {
                final s = updatedServices[idx];
                updatedServices[idx] = s.copyWith(
                  paid: _round2(s.paid + amt),
                  debtEnd: _round2(s.debtEnd - amt),
                );
              }
            }
          }
        });
        if (opSum <= 0.004 && (op.amount ?? 0) > 0) {
          opSum = op.amount!;
        }
        tPaid = _round2(tPaid + opSum);
        tDebtEnd = _round2(tDebtEnd - opSum);
        optimisticEvents.add(CashierLedgerEvent(
          kind: 'payment',
          date: opDateIso,
          label: 'Оплата (ожидает отправки)',
          detail: op.title,
          amount: -_round2(opSum),
          balanceAfter: tDebtEnd,
          docId: id,
          periodDate: periodDate,
          source: 'offline_outbox',
          isPendingLocal: true,
        ));
      } else if (op.operationType == OutboxOperationType.cashierPayAuto) {
        final amt = _toDouble(payload['total_amount'] ?? op.amount);
        if (amt > 0.004) {
          // Пропорционально раскладываем по положительным долгам строк
          final positiveDebt = updatedServices
              .where((s) => s.debtEnd > 0.004)
              .fold<double>(0.0, (a, b) => a + b.debtEnd);
          if (positiveDebt > 0.004) {
            var rem = amt;
            for (var i = 0; i < updatedServices.length; i++) {
              final s = updatedServices[i];
              if (s.debtEnd <= 0.004) continue;
              final share = _round2((amt * (s.debtEnd / positiveDebt)).clamp(0.0, rem));
              updatedServices[i] = s.copyWith(
                paid: _round2(s.paid + share),
                debtEnd: _round2(s.debtEnd - share),
              );
              rem = _round2(rem - share);
            }
            if (rem > 0.004 && updatedServices.isNotEmpty) {
              final s = updatedServices[0];
              updatedServices[0] = s.copyWith(
                paid: _round2(s.paid + rem),
                debtEnd: _round2(s.debtEnd - rem),
              );
            }
          }
          tPaid = _round2(tPaid + amt);
          tDebtEnd = _round2(tDebtEnd - amt);
          optimisticEvents.add(CashierLedgerEvent(
            kind: 'payment',
            date: opDateIso,
            label: 'Оплата (ожидает отправки)',
            detail: op.title,
            amount: -_round2(amt),
            balanceAfter: tDebtEnd,
            docId: id,
            periodDate: periodDate,
            source: 'offline_outbox',
            isPendingLocal: true,
          ));
        }
      } else if (op.operationType == OutboxOperationType.cashierRecalc) {
        final svc = payload['service']?.toString() ?? '';
        final amt = _toDouble(payload['amount'] ?? op.amount);
        final idx = findSvcIdx(svc);
        if (idx >= 0) {
          final s = updatedServices[idx];
          updatedServices[idx] = s.copyWith(
            recalc: _round2(s.recalc + amt),
            debtEnd: _round2(s.debtEnd + amt),
          );
        }
        tRecalc = _round2(tRecalc + amt);
        tDebtEnd = _round2(tDebtEnd + amt);
        optimisticEvents.add(CashierLedgerEvent(
          kind: 'recalc',
          date: opDateIso,
          label: 'Перерасчёт (ожидает отправки)',
          detail: op.title,
          amount: _round2(amt),
          balanceAfter: tDebtEnd,
          docId: id,
          periodDate: periodDate,
          source: 'offline_outbox',
          isPendingLocal: true,
        ));
      } else if (op.operationType == OutboxOperationType.cashierCharge) {
        final svc = payload['service']?.toString() ?? '';
        final amt = _toDouble(payload['amount'] ?? op.amount);
        final idx = findSvcIdx(svc);
        if (idx >= 0) {
          final s = updatedServices[idx];
          updatedServices[idx] = s.copyWith(
            charged: _round2(s.charged + amt),
            debtEnd: _round2(s.debtEnd + amt),
          );
        }
        tCharged = _round2(tCharged + amt);
        tDebtEnd = _round2(tDebtEnd + amt);
        optimisticEvents.add(CashierLedgerEvent(
          kind: 'charge',
          date: opDateIso,
          label: 'Начисление (ожидает отправки)',
          detail: op.title,
          amount: _round2(amt),
          balanceAfter: tDebtEnd,
          docId: id,
          periodDate: periodDate,
          source: 'offline_outbox',
          isPendingLocal: true,
        ));
      } else if (op.operationType == OutboxOperationType.cashierCorrection) {
        final svc = payload['service']?.toString() ?? '';
        final field = payload['field']?.toString() ?? '';
        final val = _toDouble(payload['value'] ?? op.amount);
        final idx = findSvcIdx(svc);
        if (idx >= 0) {
          final s = updatedServices[idx];
          final ds = field == 'debt_start' ? val : s.debtStart;
          final ch = field == 'charged' ? val : s.charged;
          final pd = field == 'paid' ? val : s.paid;
          final rc = field == 'recalc' ? val : s.recalc;
          final de = field == 'debt_end' ? val : _round2(ds + ch - pd + rc);
          tDebtStart = _round2(tDebtStart + (ds - s.debtStart));
          tCharged = _round2(tCharged + (ch - s.charged));
          tPaid = _round2(tPaid + (pd - s.paid));
          tRecalc = _round2(tRecalc + (rc - s.recalc));
          tDebtEnd = _round2(tDebtEnd + (de - s.debtEnd));
          updatedServices[idx] = s.copyWith(
            debtStart: ds,
            charged: ch,
            paid: pd,
            recalc: rc,
            debtEnd: de,
          );
        }
        optimisticEvents.add(CashierLedgerEvent(
          kind: 'adjustment',
          date: opDateIso,
          label: 'Корректировка (ожидает отправки)',
          detail: op.title,
          amount: 0.0,
          balanceAfter: tDebtEnd,
          docId: id,
          periodDate: periodDate,
          source: 'offline_outbox',
          isPendingLocal: true,
        ));
      }
    }

    final newStatus = tDebtEnd <= -0.005
        ? 'overpaid'
        : (tDebtEnd >= 0.005 ? (tPaid >= 0.005 ? 'partial' : 'debt') : 'paid');

    return CashierDocumentDetails(
      id: id,
      accountId: accountId,
      accountNumber: accountNumber,
      updatedAt: updatedAt,
      fio: fio,
      phone: phone,
      address: address,
      locationName: locationName,
      area: area,
      cadastralNumber: cadastralNumber,
      roomsCount: roomsCount,
      periodDate: periodDate,
      gisPdType: gisPdType,
      documentStatus: newStatus,
      isLatestPeriod: isLatestPeriod,
      latestDocId: latestDocId,
      latestPeriodDate: latestPeriodDate,
      penaltiesSummary: penaltiesSummary,
      undoAvailable: undoAvailable,
      redoAvailable: redoAvailable,
      lastUndoableSummary: lastUndoableSummary,
      lastRedoableSummary: lastRedoableSummary,
      services: updatedServices,
      totals: CashierTotals(
        debtStart: tDebtStart,
        charged: tCharged,
        paid: tPaid,
        recalc: tRecalc,
        debtEnd: tDebtEnd,
      ),
      resident: resident,
      advance: advance,
      periodHistory: periodHistory,
      ledger: [...ledger, ...optimisticEvents],
      accountingStart: accountingStart,
      // Остатки по месяцам устарели до подтверждения локальных платежей.
      estimatedPeriodFrom: optimisticEvents.isEmpty ? estimatedPeriodFrom : null,
      debtBreakdown: optimisticEvents.isEmpty ? debtBreakdown : const [],
      legalCase: legalCase,
      hasCourtDecision: hasCourtDecision,
      raw: raw,
    );
  }
}

// ═══ Модели предпросмотра «Было → Стало» (POST /{doc_id}/preview-operation) ═══

class ServiceDiffRow {
  final String service;
  final String label;
  final bool isExtra;
  final String field;
  final String fieldLabel;
  final double oldValue;
  final double newValue;
  final double oldDebtEnd;
  final double newDebtEnd;
  final double delta;
  final double allocatedAmount;

  const ServiceDiffRow({
    required this.service,
    required this.label,
    required this.isExtra,
    required this.field,
    required this.fieldLabel,
    required this.oldValue,
    required this.newValue,
    required this.oldDebtEnd,
    required this.newDebtEnd,
    required this.delta,
    required this.allocatedAmount,
  });

  factory ServiceDiffRow.fromJson(Map<String, dynamic> j) => ServiceDiffRow(
        service: (j['service'] ?? '').toString(),
        label: (j['label'] ?? j['service'] ?? '').toString(),
        isExtra: j['is_extra'] == true,
        field: (j['field'] ?? '').toString(),
        fieldLabel: (j['field_label'] ?? j['field'] ?? '').toString(),
        oldValue: _toDouble(j['old_value']),
        newValue: _toDouble(j['new_value']),
        oldDebtEnd: _toDouble(j['old_debt_end']),
        newDebtEnd: _toDouble(j['new_debt_end']),
        delta: _toDouble(j['delta']),
        allocatedAmount: _toDouble(j['allocated_amount']),
      );
}

class AffectedFuturePeriod {
  final int docId;
  final String? periodDate;
  final String periodLabel;
  final double oldDebtEnd;
  final double newDebtEnd;
  final double delta;

  const AffectedFuturePeriod({
    required this.docId,
    this.periodDate,
    required this.periodLabel,
    required this.oldDebtEnd,
    required this.newDebtEnd,
    required this.delta,
  });

  factory AffectedFuturePeriod.fromJson(Map<String, dynamic> j) =>
      AffectedFuturePeriod(
        docId: _toInt(j['doc_id']),
        periodDate: j['period_date']?.toString(),
        periodLabel: (j['period_label'] ?? j['period_date'] ?? '—').toString(),
        oldDebtEnd: _toDouble(j['old_debt_end']),
        newDebtEnd: _toDouble(j['new_debt_end']),
        delta: _toDouble(j['delta']),
      );
}

class OperationPreviewResult {
  final String operation;
  final int docId;
  final String? periodDate;
  final String periodLabel;
  final bool isArchivedPeriod;
  final int latestDocId;
  final String latestPeriodLabel;
  final bool canApply;
  final String? blockReason;
  final List<ServiceDiffRow> servicesDiff;
  final double oldDebtEnd;
  final double newDebtEnd;
  final double deltaDebtEnd;
  final double oldPaid;
  final double newPaid;
  final double totalApplied;
  final double overpaymentAmount;
  final double cappedExcess;
  final List<Map<String, dynamic>> coveredPeriods;
  final String? periodFrom;
  final String? periodTo;
  final String? periodDisplayHeader;
  final double? roundingDelta;
  final Map<String, double> distribution;
  final List<AffectedFuturePeriod> affectedFuturePeriods;
  final CashierUndoSummary? targetOperation;
  final List<String> warnings;

  const OperationPreviewResult({
    required this.operation,
    required this.docId,
    this.periodDate,
    required this.periodLabel,
    required this.isArchivedPeriod,
    required this.latestDocId,
    required this.latestPeriodLabel,
    required this.canApply,
    this.blockReason,
    required this.servicesDiff,
    required this.oldDebtEnd,
    required this.newDebtEnd,
    required this.deltaDebtEnd,
    required this.oldPaid,
    required this.newPaid,
    required this.totalApplied,
    required this.overpaymentAmount,
    required this.cappedExcess,
    required this.coveredPeriods,
    this.periodFrom,
    this.periodTo,
    this.periodDisplayHeader,
    this.roundingDelta,
    required this.distribution,
    required this.affectedFuturePeriods,
    this.targetOperation,
    required this.warnings,
  });

  factory OperationPreviewResult.fromJson(Map<String, dynamic> j) {
    final td = j['totals_diff'] is Map
        ? Map<String, dynamic>.from(j['totals_diff'] as Map)
        : const <String, dynamic>{};
    final distRaw = j['distribution'] is Map
        ? Map<String, dynamic>.from(j['distribution'] as Map)
        : const <String, dynamic>{};
    return OperationPreviewResult(
      operation: (j['operation'] ?? '').toString(),
      docId: _toInt(j['doc_id']),
      periodDate: j['period_date']?.toString(),
      periodLabel: (j['period_label'] ?? '').toString(),
      isArchivedPeriod: j['is_archived_period'] == true,
      latestDocId: _toInt(j['latest_doc_id'], _toInt(j['doc_id'])),
      latestPeriodLabel: (j['latest_period_label'] ?? '—').toString(),
      canApply: j['can_apply'] != false,
      blockReason: j['block_reason']?.toString(),
      servicesDiff: ((j['services_diff'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => ServiceDiffRow.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      oldDebtEnd: _toDouble(td['old_debt_end']),
      newDebtEnd: _toDouble(td['new_debt_end']),
      deltaDebtEnd: _toDouble(td['delta_debt_end']),
      oldPaid: _toDouble(td['old_paid']),
      newPaid: _toDouble(td['new_paid']),
      totalApplied: _toDouble(td['total_applied']),
      overpaymentAmount: _toDouble(td['overpayment_amount']),
      cappedExcess: _toDouble(td['capped_excess']),
      coveredPeriods: ((j['covered_periods'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList(),
      periodFrom: j['period_from']?.toString(),
      periodTo: j['period_to']?.toString(),
      periodDisplayHeader: j['period_display_header']?.toString(),
      roundingDelta: j['rounding_delta'] == null ? null : _toDouble(j['rounding_delta']),
      distribution: distRaw.map((k, v) => MapEntry(k, _toDouble(v))),
      affectedFuturePeriods: ((j['affected_future_periods'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => AffectedFuturePeriod.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      targetOperation: j['target_operation'] is Map
          ? CashierUndoSummary.fromJson(
              Map<String, dynamic>.from(j['target_operation'] as Map),
            )
          : null,
      warnings: ((j['warnings'] as List?) ?? const [])
          .map((e) => e.toString())
          .where((s) => s.isNotEmpty)
          .toList(),
    );
  }
}

// ═══ Модели чека об оплате (GET /{doc_id}/receipt-data) ═══

class PaidMonthBreakdown {
  final String? periodDate;
  final String periodLabel;
  final String shortLabel;
  final double amount;
  final String status; // closed | partial | prior
  final double remaining;

  const PaidMonthBreakdown({
    this.periodDate,
    required this.periodLabel,
    required this.shortLabel,
    required this.amount,
    required this.status,
    this.remaining = 0.0,
  });

  factory PaidMonthBreakdown.fromJson(Map<String, dynamic> j) =>
      PaidMonthBreakdown(
        periodDate: j['period_date']?.toString(),
        periodLabel: (j['period_label'] ?? '—').toString(),
        shortLabel: (j['short_label'] ?? j['period_label'] ?? '—').toString(),
        amount: _toDouble(j['amount']),
        status: (j['status'] ?? 'closed').toString(),
        remaining: _toDouble(j['remaining']),
      );
}

class AdvanceCoveredMonth {
  final String? periodDate;
  final String periodLabel;
  final double amount;
  final bool isFull;

  const AdvanceCoveredMonth({
    this.periodDate,
    required this.periodLabel,
    required this.amount,
    this.isFull = true,
  });

  factory AdvanceCoveredMonth.fromJson(Map<String, dynamic> j) =>
      AdvanceCoveredMonth(
        periodDate: j['period_date']?.toString(),
        periodLabel: (j['period_label'] ?? '—').toString(),
        amount: _toDouble(j['amount']),
        isFull: j['is_full'] != false,
      );
}

class AdvanceBreakdown {
  final double amount;
  final double monthlyCharge;
  final int fullMonthsCount;
  final double remainder;
  final String? remainderPeriodDate;
  final String? remainderPeriodLabel;
  final String? remainderText;
  final String? targetPeriodDate;
  final String? targetPeriodLabel;
  final String? monthsLabel;
  final List<AdvanceCoveredMonth> coveredMonths;
  final String text;

  const AdvanceBreakdown({
    required this.amount,
    this.monthlyCharge = 0.0,
    this.fullMonthsCount = 0,
    this.remainder = 0.0,
    this.remainderPeriodDate,
    this.remainderPeriodLabel,
    this.remainderText,
    this.targetPeriodDate,
    this.targetPeriodLabel,
    this.monthsLabel,
    this.coveredMonths = const [],
    required this.text,
  });

  factory AdvanceBreakdown.fromJson(Map<String, dynamic> j) => AdvanceBreakdown(
        amount: _toDouble(j['amount']),
        monthlyCharge: _toDouble(j['monthly_charge']),
        fullMonthsCount: _toInt(j['full_months_count']),
        remainder: _toDouble(j['remainder']),
        remainderPeriodDate: j['remainder_period_date']?.toString(),
        remainderPeriodLabel: j['remainder_period_label']?.toString(),
        remainderText: j['remainder_text']?.toString(),
        targetPeriodDate: j['target_period_date']?.toString(),
        targetPeriodLabel: j['target_period_label']?.toString(),
        monthsLabel: j['months_label']?.toString(),
        coveredMonths: ((j['covered_months'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => AdvanceCoveredMonth.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        text: (j['text'] ?? '').toString(),
      );
}

class PaymentPeriodDisplayItem {
  final String? periodDate;
  final String periodLabel;
  final String displayLabel;
  final String shortLabel;
  final double amount;
  final String status; // prior | closed | partial | advance
  final bool isAdvance;
  final double remaining;
  final String note;

  const PaymentPeriodDisplayItem({
    this.periodDate,
    required this.periodLabel,
    required this.displayLabel,
    required this.shortLabel,
    required this.amount,
    required this.status,
    this.isAdvance = false,
    this.remaining = 0.0,
    this.note = '',
  });

  factory PaymentPeriodDisplayItem.fromJson(Map<String, dynamic> j) {
    final pLbl = (j['period_label'] ?? '—').toString();
    final st = (j['status'] ?? 'closed').toString();
    return PaymentPeriodDisplayItem(
      periodDate: j['period_date']?.toString(),
      periodLabel: pLbl,
      displayLabel: (j['display_label'] ?? pLbl).toString(),
      shortLabel: (j['short_label'] ?? pLbl).toString(),
      amount: _toDouble(j['amount']),
      status: st,
      isAdvance: j['is_advance'] == true || st == 'advance',
      remaining: _toDouble(j['remaining']),
      note: (j['note'] ?? '').toString(),
    );
  }
}

class PaymentPeriodDisplay {
  final String header;
  final String? fromShort;
  final String? toShort;
  final bool allSameYear;
  final List<PaymentPeriodDisplayItem> items;
  final String? overpaymentPeriodDate;
  final String? overpaymentPeriodLabel;
  final double overpaymentAmount;
  final String? overpaymentText;

  const PaymentPeriodDisplay({
    required this.header,
    this.fromShort,
    this.toShort,
    this.allSameYear = false,
    required this.items,
    this.overpaymentPeriodDate,
    this.overpaymentPeriodLabel,
    this.overpaymentAmount = 0.0,
    this.overpaymentText,
  });

  bool get hasOverpayment =>
      overpaymentAmount >= 0.01 &&
      overpaymentText != null &&
      overpaymentText!.isNotEmpty;

  factory PaymentPeriodDisplay.fromJson(Map<String, dynamic> j) =>
      PaymentPeriodDisplay(
        header: (j['header'] ?? '').toString(),
        fromShort: j['from_short']?.toString(),
        toShort: j['to_short']?.toString(),
        allSameYear: j['all_same_year'] == true,
        items: ((j['items'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => PaymentPeriodDisplayItem.fromJson(
                  Map<String, dynamic>.from(e),
                ))
            .toList(),
        overpaymentPeriodDate: j['overpayment_period_date']?.toString(),
        overpaymentPeriodLabel: j['overpayment_period_label']?.toString(),
        overpaymentAmount: _toDouble(j['overpayment_amount']),
        overpaymentText: j['overpayment_text']?.toString(),
      );

  /// Fallback-построитель (для офлайн-чеков, тестов и старых сборок сервера).
  static PaymentPeriodDisplay? fromFallback({
    required List<PaidMonthBreakdown> paidMonths,
    required AdvanceBreakdown? advance,
    required double totalPaid,
  }) {
    String mmYy(DateTime d) =>
        '${d.month.toString().padLeft(2, '0')}.${d.year.toString().padLeft(4, '0')}';

    DateTime? parseIso(String? raw) {
      if (raw == null || raw.isEmpty) return null;
      final dt = DateTime.tryParse(raw.length >= 10 ? raw.substring(0, 10) : raw);
      return dt != null ? DateTime(dt.year, dt.month, 1) : null;
    }

    DateTime nextMonth(DateTime d) => DateTime(d.year, d.month + 1, 1);

    final rawItems = <({
      String? periodDate,
      String periodLabel,
      String monthName,
      String shortLabel,
      int? year,
      double amount,
      String status,
      bool isAdvance,
      double remaining,
      String note,
    })>[];
    final seenDates = <String>{};

    for (final m in paidMonths) {
      if (m.amount < 0.005) continue;
      final dt = parseIso(m.periodDate);
      if (m.periodDate != null) seenDates.add(m.periodDate!);
      final isAdv = m.status == 'advance';
      rawItems.add((
        periodDate: m.periodDate,
        periodLabel: m.periodLabel,
        monthName: dt != null ? monthsRu[dt.month] : m.periodLabel,
        shortLabel: m.shortLabel,
        year: dt?.year,
        amount: m.amount,
        status: m.status,
        isAdvance: isAdv,
        remaining: m.remaining,
        note: m.status == 'partial' && m.remaining >= 0.005
            ? 'частично, ост. ${formatRub(m.remaining)}'
            : (isAdv ? 'авансом' : ''),
      ));
    }

    if (advance != null) {
      for (final cm in advance.coveredMonths) {
        if (!cm.isFull || cm.amount < 0.005) continue;
        if (cm.periodDate != null && seenDates.contains(cm.periodDate!)) {
          continue;
        }
        final dt = parseIso(cm.periodDate);
        if (cm.periodDate != null) seenDates.add(cm.periodDate!);
        rawItems.add((
          periodDate: cm.periodDate,
          periodLabel: cm.periodLabel,
          monthName: dt != null ? monthsRu[dt.month] : cm.periodLabel,
          shortLabel: formatShortPeriodRu(cm.periodDate),
          year: dt?.year,
          amount: cm.amount,
          status: 'advance',
          isAdvance: true,
          remaining: 0.0,
          note: 'авансом',
        ));
      }
    }

    rawItems.sort((a, b) {
      final pa = a.status == 'prior' ? 0 : 1;
      final pb = b.status == 'prior' ? 0 : 1;
      if (pa != pb) return pa.compareTo(pb);
      return (a.periodDate ?? '').compareTo(b.periodDate ?? '');
    });

    final years = {for (final x in rawItems) if (x.year != null) x.year!};
    final datedCount = rawItems.where((x) => x.year != null).length;
    final useShortMonth = years.length == 1 && datedCount >= 2;

    final items = [
      for (final x in rawItems)
        PaymentPeriodDisplayItem(
          periodDate: x.periodDate,
          periodLabel: x.periodLabel,
          displayLabel: x.status == 'prior'
              ? 'Входящая задолженность'
              : (useShortMonth && x.year != null ? x.monthName : x.periodLabel),
          shortLabel: x.shortLabel,
          amount: x.amount,
          status: x.status,
          isAdvance: x.isAdvance,
          remaining: x.remaining,
          note: x.note,
        ),
    ];

    final fullDates = <DateTime>[];
    for (final x in rawItems) {
      if (x.status != 'closed' && x.status != 'advance') continue;
      final d = parseIso(x.periodDate);
      if (d != null && !fullDates.contains(d)) fullDates.add(d);
    }
    fullDates.sort();

    final runs = <(DateTime, DateTime)>[];
    for (final d in fullDates) {
      if (runs.isEmpty) {
        runs.add((d, d));
      } else {
        final prev = runs.last;
        if (nextMonth(prev.$2) == d) {
          runs[runs.length - 1] = (prev.$1, d);
        } else {
          runs.add((d, d));
        }
      }
    }

    final partialDates = <DateTime>[
      for (final x in rawItems)
        if (x.status == 'partial' && parseIso(x.periodDate) != null)
          parseIso(x.periodDate)!,
    ];
    final hasPrior = rawItems.any((x) => x.status == 'prior');
    final allAdvance = rawItems.isNotEmpty && rawItems.every((x) => x.isAdvance);
    final isAdvOnlyStmt = totalPaid < 0.005 && allAdvance;

    var header = '';
    if (runs.length == 1) {
      final (s, e) = runs.first;
      if (s == e) {
        final prefix = isAdvOnlyStmt ? 'Оплачено авансом за' : 'Оплачено за';
        final sfx = (allAdvance && !isAdvOnlyStmt) ? ', авансом' : '';
        header = '$prefix ${monthsRu[s.month]} ${s.year} (${mmYy(s)}$sfx)';
      } else {
        final prefix = isAdvOnlyStmt ? 'Оплачено авансом' : 'Оплачено';
        final sfx = (allAdvance && !isAdvOnlyStmt) ? ' (авансом)' : '';
        header = '$prefix от ${mmYy(s)} по ${mmYy(e)} включительно$sfx';
      }
    } else if (runs.length > 1) {
      final parts = [
        for (final (s, e) in runs)
          s == e ? mmYy(s) : 'от ${mmYy(s)} по ${mmYy(e)} включительно',
      ];
      final prefix = isAdvOnlyStmt ? 'Оплачено авансом:' : 'Оплачено:';
      header = '$prefix ${parts.join(', ')}';
    } else if (partialDates.isNotEmpty) {
      final p0 = partialDates.first;
      header = partialDates.length == 1
          ? 'Частичная оплата за ${monthsRu[p0.month]} ${p0.year} (${mmYy(p0)})'
          : 'Частичная оплата: ${partialDates.map(mmYy).join(', ')}';
    } else if (hasPrior) {
      header = 'Погашение входящей задолженности';
    }

    if (header.isNotEmpty && fullDates.isNotEmpty && partialDates.isNotEmpty) {
      header = '$header, частично ${partialDates.map(mmYy).join(', ')}';
    }
    if (header.isNotEmpty && fullDates.isNotEmpty && hasPrior) {
      header = '$header (+ входящий долг)';
    }

    var overpayAmt = 0.0;
    String? overpayDate;
    String? overpayLabel;
    String? overpayText;
    if (advance != null) {
      final remVal = _round2(advance.remainder);
      final hasCharge = advance.monthlyCharge >= 0.005;
      if (remVal >= 0.01) {
        overpayAmt = remVal;
        overpayDate = advance.remainderPeriodDate ?? advance.targetPeriodDate;
        overpayLabel = advance.remainderPeriodLabel;
        if (overpayLabel == null || overpayLabel.isEmpty) {
          final partialCm = advance.coveredMonths.where((c) => !c.isFull).toList();
          if (partialCm.isNotEmpty) {
            overpayLabel = partialCm.first.periodLabel;
            overpayDate ??= partialCm.first.periodDate;
          } else {
            overpayLabel = advance.targetPeriodLabel;
          }
        }
        final overpayDt = parseIso(overpayDate);
        final conflictsWithFull =
            overpayDt != null && fullDates.isNotEmpty && !overpayDt.isAfter(fullDates.last);
        final genLabel = formatPeriodGenitiveRu(overpayDt, fallbackLabel: overpayLabel);
        if (conflictsWithFull || genLabel == null || genLabel.isEmpty) {
          overpayText = 'Аванс на счёте: ${formatRub(remVal)} (в счёт будущих начислений)';
        } else {
          final partSfx = hasCharge ? ' (частично)' : '';
          overpayText = (advance.remainderText != null && advance.remainderText!.isNotEmpty)
              ? advance.remainderText
              : 'Аванс в счёт $genLabel$partSfx: ${formatRub(remVal)}';
        }
      } else if (advance.fullMonthsCount == 0 && advance.amount >= 0.01) {
        overpayAmt = advance.amount;
        overpayDate = advance.targetPeriodDate;
        overpayLabel = advance.targetPeriodLabel;
        final overpayDt = parseIso(overpayDate);
        final conflictsWithFull =
            overpayDt != null && fullDates.isNotEmpty && !overpayDt.isAfter(fullDates.last);
        final genLabel = formatPeriodGenitiveRu(overpayDt, fallbackLabel: overpayLabel);
        if (conflictsWithFull || genLabel == null || genLabel.isEmpty) {
          overpayText = 'Аванс на счёте: ${formatRub(overpayAmt)} (в счёт будущих начислений)';
        } else {
          final partSfx = hasCharge ? ' (частично)' : '';
          overpayText = (advance.remainderText != null && advance.remainderText!.isNotEmpty)
              ? advance.remainderText
              : 'Аванс в счёт $genLabel$partSfx: ${formatRub(overpayAmt)}';
        }
      }
    }

    if (items.isEmpty && (overpayText == null || overpayText.isEmpty)) {
      return null;
    }

    return PaymentPeriodDisplay(
      header: header,
      fromShort: fullDates.isNotEmpty ? mmYy(fullDates.first) : null,
      toShort: fullDates.isNotEmpty ? mmYy(fullDates.last) : null,
      allSameYear: useShortMonth,
      items: items,
      overpaymentPeriodDate: overpayDate,
      overpaymentPeriodLabel: overpayLabel,
      overpaymentAmount: overpayAmt,
      overpaymentText: overpayText,
    );
  }
}

String _formatAdvanceMonthsLabelRu(List<DateTime> months) {
  if (months.isEmpty) return '';
  if (months.length == 1) {
    final m = months.first;
    return '${monthsRu[m.month]} ${m.year}';
  }
  if (months.length <= 3) {
    final groups = <String>[];
    var i = 0;
    while (i < months.length) {
      final yr = months[i].year;
      final sameYear = <String>[];
      while (i < months.length && months[i].year == yr) {
        sameYear.add(monthsRu[months[i].month]);
        i++;
      }
      groups.add('${sameYear.join(', ')} $yr');
    }
    return groups.join(', ');
  }
  final first = months.first;
  final last = months.last;
  if (first.year == last.year) {
    return '${monthsRu[first.month]} — ${monthsRu[last.month]} ${last.year}';
  }
  return '${monthsRu[first.month]} ${first.year} — ${monthsRu[last.month]} ${last.year}';
}

AdvanceBreakdown _buildLocalAdvanceBreakdown(
  DateTime? docPeriod,
  double overpayment,
  double monthlyCharge,
) {
  final amt = _round2(overpayment);
  final charge = _round2(monthlyCharge);
  final nxt = docPeriod != null ? DateTime(docPeriod.year, docPeriod.month + 1, 1) : null;
  final nxtIso = nxt != null
      ? '${nxt.year.toString().padLeft(4, '0')}-${nxt.month.toString().padLeft(2, '0')}-01'
      : '';
  final nxtLabel = nxt != null ? '${monthsRu[nxt.month]} ${nxt.year}' : null;

  if (nxt != null && charge >= 0.005) {
    final fullCount = ((amt + 0.005) ~/ charge);
    var remainder = _round2(amt - fullCount * charge);
    if (remainder < 0.01) remainder = 0.0;

    final fullDates = <DateTime>[];
    var cur = nxt;
    final cap = fullCount > 60 ? 60 : fullCount;
    for (var i = 0; i < cap; i++) {
      fullDates.add(cur);
      cur = DateTime(cur.year, cur.month + 1, 1);
    }
    final partialDate = remainder >= 0.01 ? cur : null;

    final covered = <AdvanceCoveredMonth>[
      for (final d in fullDates.take(24))
        AdvanceCoveredMonth(
          periodDate:
              '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-01',
          periodLabel: '${monthsRu[d.month]} ${d.year}',
          amount: charge,
          isFull: true,
        ),
    ];
    if (partialDate != null && covered.length < 24) {
      covered.add(
        AdvanceCoveredMonth(
          periodDate:
              '${partialDate.year.toString().padLeft(4, '0')}-${partialDate.month.toString().padLeft(2, '0')}-01',
          periodLabel: '${monthsRu[partialDate.month]} ${partialDate.year}',
          amount: remainder,
          isFull: false,
        ),
      );
    }

    String monthsLabel;
    String text;
    final nxtGen = formatPeriodGenitiveRu(nxt, fallbackLabel: nxtLabel);
    if (fullCount >= 1 && remainder < 0.01) {
      monthsLabel = fullCount > fullDates.length
          ? 'с $nxtLabel ($fullCount мес.)'
          : _formatAdvanceMonthsLabelRu(fullDates);
      text = 'Аванс за $monthsLabel: ${formatRub(amt)}';
    } else if (fullCount >= 1 && partialDate != null) {
      final fullLbl = fullCount > fullDates.length
          ? 'с $nxtLabel ($fullCount мес.)'
          : _formatAdvanceMonthsLabelRu(fullDates);
      final partLbl = '${monthsRu[partialDate.month]} ${partialDate.year}';
      monthsLabel = '$fullLbl и частично $partLbl';
      text = 'Аванс за $monthsLabel: ${formatRub(amt)}';
    } else {
      monthsLabel = '$nxtLabel (частично)';
      text = 'Аванс в счёт ${nxtGen ?? nxtLabel} (частично): ${formatRub(amt)}';
    }

    final remIso = partialDate != null
        ? '${partialDate.year.toString().padLeft(4, '0')}-${partialDate.month.toString().padLeft(2, '0')}-01'
        : null;
    final remLabel = partialDate != null
        ? '${monthsRu[partialDate.month]} ${partialDate.year}'
        : null;
    final remGen = formatPeriodGenitiveRu(partialDate, fallbackLabel: remLabel);
    final remText = (remainder >= 0.01 && remGen != null)
        ? 'Аванс в счёт $remGen (частично): ${formatRub(remainder)}'
        : null;

    return AdvanceBreakdown(
      amount: amt,
      monthlyCharge: charge,
      fullMonthsCount: fullCount,
      remainder: remainder,
      remainderPeriodDate: remIso,
      remainderPeriodLabel: remLabel,
      remainderText: remText,
      targetPeriodDate: nxtIso,
      targetPeriodLabel: nxtLabel,
      monthsLabel: monthsLabel,
      coveredMonths: covered,
      text: text,
    );
  }

  final nxtGen = formatPeriodGenitiveRu(nxt, fallbackLabel: nxtLabel);
  return AdvanceBreakdown(
    amount: amt,
    monthlyCharge: charge,
    fullMonthsCount: 0,
    remainder: amt,
    remainderPeriodDate: nxtIso.isNotEmpty ? nxtIso : null,
    remainderPeriodLabel: nxtLabel,
    remainderText: nxtGen != null
        ? 'Аванс на счёте: ${formatRub(amt)} (в счёт $nxtGen)'
        : 'Аванс на счёте: ${formatRub(amt)} (в счёт будущих начислений)',
    targetPeriodDate: nxtIso,
    targetPeriodLabel: nxtLabel ?? 'будущие периоды',
    monthsLabel: nxtLabel,
    coveredMonths: const [],
    text: nxtGen != null
        ? 'Аванс в счёт $nxtGen: ${formatRub(amt)}'
        : 'Аванс на счёте: ${formatRub(amt)} (в счёт будущих начислений)',
  );
}

class ReceiptDebtItem {
  final String kind; // period | prior | adjustment
  final String? periodDate;
  final String periodLabel;
  final double amount;
  final double obligation;
  final bool isFullPeriod;

  const ReceiptDebtItem({
    required this.kind,
    this.periodDate,
    required this.periodLabel,
    required this.amount,
    this.obligation = 0.0,
    this.isFullPeriod = true,
  });

  String get displayLabel {
    if (kind == 'prior') return 'Входящая задолженность (до начала учёта)';
    if (kind == 'adjustment') return 'Корректировка ($periodLabel)';
    return periodLabel;
  }

  factory ReceiptDebtItem.fromJson(Map<String, dynamic> j) => ReceiptDebtItem(
        kind: (j['kind'] ?? 'period').toString(),
        periodDate: j['period_date']?.toString(),
        periodLabel: (j['period_label'] ?? '—').toString(),
        amount: _toDouble(j['amount']),
        obligation: _toDouble(j['obligation']),
        isFullPeriod: j['is_full_period'] != false,
      );
}

class BalanceAfterPayment {
  final double debtBefore;
  final double paidAmount;
  final double balanceAfter;
  final String status; // debt | paid | overpaid
  final String label;

  const BalanceAfterPayment({
    required this.debtBefore,
    required this.paidAmount,
    required this.balanceAfter,
    required this.status,
    required this.label,
  });

  factory BalanceAfterPayment.fromJson(Map<String, dynamic> j) =>
      BalanceAfterPayment(
        debtBefore: _toDouble(j['debt_before']),
        paidAmount: _toDouble(j['paid_amount']),
        balanceAfter: _toDouble(j['balance_after']),
        status: (j['status'] ?? 'paid').toString(),
        label: (j['label'] ?? '').toString(),
      );
}

class ReceiptServiceLine {
  final String key;
  final String label;
  final Map<String, dynamic>? breakdown;

  String get summary => breakdown?['summary']?.toString() ?? '';
  String get formula => breakdown?['formula']?.toString() ?? '';
  String get readings => breakdown?['reading_summary']?.toString() ?? '';
  final double debtStart;
  final double charged;
  final double recalc;
  final double paid;
  final double debtEnd;

  const ReceiptServiceLine({
    required this.key,
    required this.label,
    this.breakdown,
    this.debtStart = 0.0,
    required this.charged,
    this.recalc = 0.0,
    required this.paid,
    required this.debtEnd,
  });

  factory ReceiptServiceLine.fromJson(Map<String, dynamic> j) =>
      ReceiptServiceLine(
        breakdown: j['breakdown'] is Map
            ? Map<String, dynamic>.from(j['breakdown'] as Map)
            : null,
        key: (j['key'] ?? '').toString(),
        label: (j['label'] ?? j['key'] ?? '').toString(),
        debtStart: _toDouble(j['debt_start']),
        charged: _toDouble(j['charged']),
        recalc: _toDouble(j['recalc']),
        paid: _toDouble(j['paid']),
        debtEnd: _toDouble(j['debt_end']),
      );
}

class ReceiptInfoQr {
  final String key;
  final String title;
  final String url;

  const ReceiptInfoQr({
    required this.key,
    required this.title,
    required this.url,
  });

  factory ReceiptInfoQr.fromJson(Map<String, dynamic> j) => ReceiptInfoQr(
        key: (j['key'] ?? '').toString(),
        title: (j['title'] ?? j['label'] ?? '').toString(),
        url: (j['url'] ?? '').toString(),
      );
}

List<ReceiptInfoQr> _buildFallbackInfoQrs(
  Map<String, String> org, {
  String? accountQrInviteToken,
}) {
  final items = <ReceiptInfoQr>[];
  final rawJkhUrl = (org['jkh_portal_url'] ?? '').trim();
  final resolvedToken =
      (accountQrInviteToken ?? org['account_qr_invite_token'] ?? '').trim();
  final String jkhUrl;
  if (rawJkhUrl.contains('?r=')) {
    jkhUrl = rawJkhUrl;
  } else if (resolvedToken.isNotEmpty) {
    jkhUrl = ReceiptDataModel.buildJkhPortalUrl(resolvedToken);
  } else if (rawJkhUrl.isNotEmpty) {
    jkhUrl = rawJkhUrl;
  } else {
    jkhUrl = ReceiptDataModel.defaultJkhPortalUrl;
  }
  items.add(
    ReceiptInfoQr(
      key: 'jkh_portal',
      title: 'Кабинет жильца',
      url: jkhUrl,
    ),
  );

  final channelUrl = (org['channel_url'] ?? '').trim();
  final lowerChannel = channelUrl.toLowerCase();
  if (channelUrl.isNotEmpty &&
      (lowerChannel.startsWith('https://') ||
          lowerChannel.startsWith('http://'))) {
    final channelName = (org['channel_name'] ?? '').trim();
    items.add(
      ReceiptInfoQr(
        key: 'org_channel',
        title: channelName.isNotEmpty ? channelName : 'Канал УК',
        url: channelUrl,
      ),
    );
  }

  var reqUrl = (org['public_requisites_url'] ?? '').trim();
  if (reqUrl.isEmpty) {
    final slug = (org['public_slug'] ?? '').trim();
    if (slug.isNotEmpty) {
      reqUrl = 'https://standart.teploservis05.ru/$slug';
    }
  }
  if (reqUrl.isNotEmpty) {
    items.add(
      ReceiptInfoQr(
        key: 'org_requisites',
        title: 'Реквизиты УК',
        url: reqUrl,
      ),
    );
  }
  return items;
}

class ReceiptDataModel {
  static const String defaultJkhPortalUrl =
      'https://standart.teploservis05.ru/jkh';

  /// Строит персональную ссылку QR 1 («Кабинет жильца») для конкретного Л/С.
  static String buildJkhPortalUrl([String? qrInviteToken]) {
    final tok = (qrInviteToken ?? '').trim();
    if (tok.isNotEmpty) {
      return '$defaultJkhPortalUrl/?r=$tok';
    }
    return defaultJkhPortalUrl;
  }

  final int docId;
  final String receiptScope; // operation | document
  final String receiptNumber;
  final String? txGroupId;
  final String? paymentDate;
  final String? cashierName;
  final String? accountNumber;
  final String? accountQrInviteToken;
  final String? fio;
  final String? phone;
  final String? address;
  final double? area;
  final String? periodDate;
  final String periodLabel;
  final List<ReceiptServiceLine> services;
  final double totalDebtStart;
  final double totalPaid;
  final double? documentTotalPaid;
  final double totalCharged;
  final double totalRecalc;
  final double totalDebt;
  final double overpayment;
  final double penaltiesTotal;
  final List<PaidMonthBreakdown> paidMonthsBreakdown;
  final AdvanceBreakdown? advanceBreakdown;
  final PaymentPeriodDisplay? paymentPeriodDisplay;
  final BalanceAfterPayment? balanceAfterPayment;
  final List<Map<String, String>> paymentPeriodLines;
  final List<Map<String, String>> recalcLines;
  final String debtPeriodLabel;
  final List<ReceiptDebtItem> debtBreakdown;
  final String? qrString;
  final String? qrBytesBase64;
  final double qrAmount;
  final String? qrError;
  final List<ReceiptInfoQr> infoQrs;
  final Map<String, String> org;
  final bool isOfflinePending;
  final bool targetedPayment;

  const ReceiptDataModel({
    required this.docId,
    required this.receiptScope,
    required this.receiptNumber,
    this.txGroupId,
    this.paymentDate,
    this.cashierName,
    this.accountNumber,
    this.accountQrInviteToken,
    this.fio,
    this.phone,
    this.address,
    this.area,
    this.periodDate,
    required this.periodLabel,
    required this.services,
    this.totalDebtStart = 0.0,
    required this.totalPaid,
    this.documentTotalPaid,
    required this.totalCharged,
    this.totalRecalc = 0.0,
    required this.totalDebt,
    required this.overpayment,
    this.penaltiesTotal = 0.0,
    required this.paidMonthsBreakdown,
    this.advanceBreakdown,
    this.paymentPeriodDisplay,
    this.balanceAfterPayment,
    required this.paymentPeriodLines,
    required this.recalcLines,
    required this.debtPeriodLabel,
    this.debtBreakdown = const [],
    this.qrString,
    this.qrBytesBase64,
    required this.qrAmount,
    this.qrError,
    this.infoQrs = const [],
    required this.org,
    this.isOfflinePending = false,
    this.targetedPayment = false,
  });

  static bool _isSafeHttpUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return false;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasAuthority || uri.host.isEmpty) return false;
    final s = uri.scheme.toLowerCase();
    return s == 'https' || s == 'http';
  }

  /// Всегда возвращает список информационных QR (с сервера или собранный из реквизитов).
  /// Если у Л/С известен персональный `accountQrInviteToken`, гарантирует `?r={token}` в QR 1.
  List<ReceiptInfoQr> get effectiveInfoQrs {
    final baseList = infoQrs.isEmpty
        ? _buildFallbackInfoQrs(
            org,
            accountQrInviteToken: accountQrInviteToken,
          )
        : infoQrs;
    final safeList = baseList.where((e) => _isSafeHttpUrl(e.url)).toList();
    final tok = (accountQrInviteToken ?? org['account_qr_invite_token'] ?? '').trim();
    if (tok.isEmpty) return safeList;
    final personalUrl = buildJkhPortalUrl(tok);
    return safeList.map((item) {
      if (item.key == 'jkh_portal' &&
          !item.url.contains('?r=') &&
          !item.url.contains('&r=')) {
        return ReceiptInfoQr(
          key: item.key,
          title: item.title,
          url: personalUrl,
        );
      }
      return item;
    }).toList();
  }

  factory ReceiptDataModel.fromJson(
    Map<String, dynamic> j, {
    bool isOfflinePending = false,
  }) {
    // В batch-data итоги лежат в totals. У чека по операции приоритет
    // имеют его собственные суммы, даже если операция нулевая.
    final totals = j['totals'] is Map ? j['totals'] as Map : const {};
    final orgRaw = j['org'] is Map
        ? Map<String, dynamic>.from(j['org'] as Map)
        : const <String, dynamic>{};
    final orgStrings = orgRaw.map((k, v) => MapEntry(k, (v ?? '').toString()));
    final rawToken = (j['account_qr_invite_token'] ??
            orgStrings['account_qr_invite_token'] ??
            '')
        .toString()
        .trim();
    final topJkhUrl = (j['jkh_portal_url'] ?? '').toString().trim();
    if (topJkhUrl.isNotEmpty &&
        (!(orgStrings['jkh_portal_url'] ?? '').contains('?r=') ||
            (orgStrings['jkh_portal_url'] ?? '').trim().isEmpty)) {
      orgStrings['jkh_portal_url'] = topJkhUrl;
    }
    if (rawToken.isNotEmpty &&
        (orgStrings['account_qr_invite_token'] ?? '').trim().isEmpty) {
      orgStrings['account_qr_invite_token'] = rawToken;
    }
    return ReceiptDataModel(
      docId: _toInt(j['doc_id']),
      receiptScope: (j['receipt_scope'] ?? 'document').toString(),
      receiptNumber: (j['receipt_number'] ?? 'Ч-${j['doc_id'] ?? 0}').toString(),
      txGroupId: j['tx_group_id']?.toString(),
      paymentDate: j['payment_date']?.toString(),
      cashierName: j['cashier_name']?.toString(),
      accountNumber: j['account_number']?.toString(),
      accountQrInviteToken: rawToken.isNotEmpty ? rawToken : null,
      fio: j['fio']?.toString(),
      phone: j['phone']?.toString(),
      address: j['address']?.toString(),
      area: j['area'] != null ? _toDouble(j['area']) : null,
      periodDate: j['period_date']?.toString(),
      periodLabel: (j['period_label'] ?? '—').toString(),
      services: ((j['services'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => ReceiptServiceLine.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      totalDebtStart: _toDouble(j['total_debt_start'] ?? totals['debt_start']),
      totalPaid: _toDouble(j['total_paid'] ?? totals['paid']),
      documentTotalPaid: j['document_total_paid'] != null
          ? _toDouble(j['document_total_paid'])
          : null,
      totalCharged: _toDouble(j['total_charged'] ?? totals['charged']),
      totalRecalc: _toDouble(j['total_recalc'] ?? totals['recalc']),
      totalDebt: _toDouble(j['total_debt']),
      overpayment: _toDouble(j['overpayment']),
      penaltiesTotal: _toDouble(j['penalties_total']),
      paidMonthsBreakdown: ((j['paid_months_breakdown'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => PaidMonthBreakdown.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      advanceBreakdown: j['advance_breakdown'] is Map
          ? AdvanceBreakdown.fromJson(
              Map<String, dynamic>.from(j['advance_breakdown'] as Map),
            )
          : null,
      paymentPeriodDisplay: j['payment_period_display'] is Map
          ? PaymentPeriodDisplay.fromJson(
              Map<String, dynamic>.from(j['payment_period_display'] as Map),
            )
          : null,
      balanceAfterPayment: j['balance_after_payment'] is Map
          ? BalanceAfterPayment.fromJson(
              Map<String, dynamic>.from(j['balance_after_payment'] as Map),
            )
          : null,
      paymentPeriodLines: ((j['payment_period_lines'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => {
                'label': (e['label'] ?? '').toString(),
                'value': (e['value'] ?? '').toString(),
              })
          .toList(),
      recalcLines: ((j['recalc_lines'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => {
                'label': (e['label'] ?? '').toString(),
                'value': (e['value'] ?? '').toString(),
              })
          .toList(),
      debtPeriodLabel: (j['debt_period_label'] ?? '').toString(),
      debtBreakdown: ((j['debt_breakdown'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => ReceiptDebtItem.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      qrString: j['qr_string']?.toString(),
      qrBytesBase64: j['qr_bytes']?.toString(),
      qrAmount: _toDouble(j['qr_amount'] ?? j['total_debt']),
      qrError: j['qr_error']?.toString(),
      infoQrs: (((j['info_qrs'] ?? j['info_qr_codes']) as List?) ?? const [])
          .whereType<Map>()
          .map((e) => ReceiptInfoQr.fromJson(Map<String, dynamic>.from(e)))
          .where((e) => e.url.trim().isNotEmpty)
          .toList(),
      org: orgStrings,
      isOfflinePending: isOfflinePending || j['is_offline_pending'] == true,
      targetedPayment: j['targeted_payment'] == true,
    );
  }

  /// Собирает чек локально из карточки документа (офлайн-режим или
  /// при наличии локальных платежей в очереди отправки `offline_outbox`).
  factory ReceiptDataModel.fromLocalDetails(
    CashierDocumentDetails details, {
    Map<String, dynamic>? orgRequisites,
    bool isOfflinePending = true,
    String? receiptNumber,
  }) {
    final periodLabel = formatPeriodRu(details.periodDate);
    final totalDebtStart = _round2(details.totals.debtStart);
    final totalPaid = _round2(details.totals.paid);
    final totalCharged = _round2(details.totals.charged);
    final totalRecalc = _round2(details.totals.recalc);
    final rawDebtEnd = _round2(details.totals.debtEnd);
    final totalDebt = rawDebtEnd > 0.004 ? rawDebtEnd : 0.0;
    final overpayment = rawDebtEnd < -0.004 ? _round2(-rawDebtEnd) : 0.0;
    final debtBefore = _round2(rawDebtEnd + totalPaid);

    final paidMonths = <PaidMonthBreakdown>[];
    final appliedToDebt = _round2(
      (totalPaid - overpayment).clamp(0.0, totalPaid),
    );
    if (appliedToDebt > 0.004 && details.periodDate != null) {
      paidMonths.add(
        PaidMonthBreakdown(
          periodDate: details.periodDate!,
          periodLabel: periodLabel,
          shortLabel: formatShortPeriodRu(details.periodDate),
          amount: appliedToDebt,
          status: totalDebt > 0.004 ? 'partial' : 'closed',
          remaining: totalDebt,
        ),
      );
    }

    AdvanceBreakdown? adv;
    if (overpayment > 0.004) {
      final dt = DateTime.tryParse(details.periodDate ?? '');
      adv = _buildLocalAdvanceBreakdown(dt, overpayment, totalCharged);
    }

    final balanceAfter = BalanceAfterPayment(
      debtBefore: debtBefore,
      paidAmount: totalPaid,
      balanceAfter: rawDebtEnd,
      status: rawDebtEnd < -0.004
          ? 'overpaid'
          : (rawDebtEnd > 0.004 ? 'debt' : 'paid'),
      label: rawDebtEnd < -0.004
          ? (totalPaid < 0.005
              ? 'Переплата (аванс): ${formatRub(overpayment)}'
              : 'Переплата (аванс) после оплаты: ${formatRub(overpayment)}')
          : (rawDebtEnd > 0.004
              ? (totalPaid < 0.005
                  ? 'Итого к оплате (долг): ${formatRub(totalDebt)}'
                  : 'Остаток долга после оплаты: ${formatRub(totalDebt)}')
              : 'Задолженность полностью погашена (0,00 ₽)'),
    );

    final lines = <ReceiptServiceLine>[
      for (final s in details.services)
        if (details.receiptBreakdown(s) != null ||
            s.debtStart.abs() > 0.004 ||
            s.charged.abs() > 0.004 ||
            s.recalc.abs() > 0.004 ||
            s.paid.abs() > 0.004 ||
            s.debtEnd.abs() > 0.004)
          ReceiptServiceLine(
            key: s.key,
            label: s.label,
            breakdown: details.receiptBreakdown(s),
            debtStart: s.debtStart,
            charged: s.charged,
            recalc: s.recalc,
            paid: s.paid,
            debtEnd: s.debtEnd,
          ),
    ];

    final localDebtBreakdown = <ReceiptDebtItem>[];
    if (totalDebt >= 0.005 && details.periodDate != null) {
      final priorPart = _round2(totalDebt - totalCharged);
      if (priorPart >= 0.005 && totalCharged >= 0.005) {
        localDebtBreakdown.add(
          ReceiptDebtItem(
            kind: 'prior',
            periodDate: null,
            periodLabel: 'предыдущие периоды',
            amount: priorPart,
            obligation: priorPart,
            isFullPeriod: true,
          ),
        );
        localDebtBreakdown.add(
          ReceiptDebtItem(
            kind: 'period',
            periodDate: details.periodDate,
            periodLabel: periodLabel,
            amount: totalCharged,
            obligation: totalCharged,
            isFullPeriod: true,
          ),
        );
      } else {
        localDebtBreakdown.add(
          ReceiptDebtItem(
            kind: 'period',
            periodDate: details.periodDate,
            periodLabel: periodLabel,
            amount: totalDebt,
            obligation: totalCharged > 0.004 ? totalCharged : totalDebt,
            isFullPeriod: totalDebt + 0.01 >= totalCharged,
          ),
        );
      }
    }

    final orgMap = <String, String>{};
    String? configuredCashier;
    if (orgRequisites != null) {
      orgMap['name'] =
          (orgRequisites['org_name'] ?? orgRequisites['name'] ?? '').toString();
      orgMap['inn'] = (orgRequisites['inn'] ?? '').toString();
      orgMap['kpp'] = (orgRequisites['kpp'] ?? '').toString();
      orgMap['bank_name'] = (orgRequisites['bank_name'] ?? '').toString();
      orgMap['bik'] = (orgRequisites['bik'] ?? '').toString();
      orgMap['account_number'] =
          (orgRequisites['account_number'] ?? '').toString();
      orgMap['corr_account'] = (orgRequisites['corr_account'] ?? '').toString();
      orgMap['phone'] = (orgRequisites['phone'] ?? '').toString();
      orgMap['address'] = (orgRequisites['address'] ?? '').toString();
      final rawCashier = (orgRequisites['cashier_name'] ?? '').toString().trim();
      orgMap['cashier_name'] = rawCashier;
      if (rawCashier.isNotEmpty) configuredCashier = rawCashier;
      orgMap['channel_name'] = (orgRequisites['channel_name'] ?? '').toString();
      orgMap['channel_url'] = (orgRequisites['channel_url'] ?? '').toString();
      orgMap['public_slug'] = (orgRequisites['public_slug'] ?? '').toString();
      orgMap['public_requisites_url'] =
          (orgRequisites['public_requisites_url'] ?? '').toString();
      orgMap['jkh_portal_url'] =
          (orgRequisites['jkh_portal_url'] ?? '').toString();
    }

    final resolvedAccountToken = (details.accountQrInviteToken ??
            (orgRequisites?['account_qr_invite_token'] ?? '').toString())
        .trim();
    if (resolvedAccountToken.isNotEmpty) {
      orgMap['account_qr_invite_token'] = resolvedAccountToken;
      orgMap['jkh_portal_url'] =
          ReceiptDataModel.buildJkhPortalUrl(resolvedAccountToken);
    }

    OfflineQrResult? qr;
    if (totalDebt >= 0.005) {
      qr = GostQrBuilder.build(
        orgRequisites: orgRequisites,
        accountNumber: details.accountNumber ?? '',
        amountRub: totalDebt,
        periodDateIso: details.periodDate,
      );
    }

    final nowIso = DateTime.now().toIso8601String().split('T').first;
    return ReceiptDataModel(
      docId: details.id,
      receiptScope: 'document',
      receiptNumber: receiptNumber ?? 'Ч-${details.id}${isOfflinePending ? '-ОФЛ' : ''}',
      paymentDate: nowIso,
      cashierName: configuredCashier,
      accountNumber: details.accountNumber,
      accountQrInviteToken:
          resolvedAccountToken.isNotEmpty ? resolvedAccountToken : null,
      fio: details.fio,
      address: details.address,
      area: details.area,
      periodDate: details.periodDate,
      periodLabel: periodLabel,
      services: lines,
      totalDebtStart: totalDebtStart,
      totalPaid: totalPaid,
      documentTotalPaid: totalPaid,
      totalCharged: totalCharged,
      totalRecalc: totalRecalc,
      totalDebt: totalDebt,
      overpayment: overpayment,
      penaltiesTotal: details.penaltiesSummary.total,
      paidMonthsBreakdown: paidMonths,
      advanceBreakdown: adv,
      paymentPeriodDisplay: PaymentPeriodDisplay.fromFallback(
        paidMonths: paidMonths,
        advance: adv,
        totalPaid: totalPaid,
      ),
      balanceAfterPayment: balanceAfter,
      paymentPeriodLines: const [],
      recalcLines: const [],
      debtPeriodLabel: totalDebt >= 0.005 ? periodLabel : '',
      debtBreakdown: localDebtBreakdown,
      qrString: qr?.qrString,
      qrBytesBase64: qr?.qrBytesBase64,
      qrAmount: totalDebt,
      qrError: qr?.error,
      infoQrs: _buildFallbackInfoQrs(
        orgMap,
        accountQrInviteToken:
            resolvedAccountToken.isNotEmpty ? resolvedAccountToken : null,
      ),
      org: orgMap,
      isOfflinePending: isOfflinePending,
    );
  }

  /// Единый блок «Период оплаты» + «Переплата за <Месяц>» (с сервера или fallback).
  PaymentPeriodDisplay? get effectivePaymentPeriodDisplay =>
      paymentPeriodDisplay ??
      PaymentPeriodDisplay.fromFallback(
        paidMonths: paidMonthsBreakdown,
        advance: advanceBreakdown,
        totalPaid: totalPaid,
      );

  /// Возвращает копию с переопределённым ФИО кассира (null / пустая строка скрывают строку).
  ReceiptDataModel copyWithCashierName(String? nextCashierName) {
    final cleaned = nextCashierName?.trim();
    return ReceiptDataModel(
      docId: docId,
      receiptScope: receiptScope,
      receiptNumber: receiptNumber,
      txGroupId: txGroupId,
      paymentDate: paymentDate,
      cashierName: (cleaned != null && cleaned.isNotEmpty) ? cleaned : null,
      accountNumber: accountNumber,
      accountQrInviteToken: accountQrInviteToken,
      fio: fio,
      phone: phone,
      address: address,
      area: area,
      periodDate: periodDate,
      periodLabel: periodLabel,
      services: services,
      totalDebtStart: totalDebtStart,
      totalPaid: totalPaid,
      documentTotalPaid: documentTotalPaid,
      totalCharged: totalCharged,
      totalRecalc: totalRecalc,
      totalDebt: totalDebt,
      overpayment: overpayment,
      penaltiesTotal: penaltiesTotal,
      paidMonthsBreakdown: paidMonthsBreakdown,
      advanceBreakdown: advanceBreakdown,
      paymentPeriodDisplay: paymentPeriodDisplay,
      balanceAfterPayment: balanceAfterPayment,
      paymentPeriodLines: paymentPeriodLines,
      recalcLines: recalcLines,
      debtPeriodLabel: debtPeriodLabel,
      debtBreakdown: debtBreakdown,
      qrString: qrString,
      qrBytesBase64: qrBytesBase64,
      qrAmount: qrAmount,
      qrError: qrError,
      infoQrs: infoQrs,
      org: org,
      isOfflinePending: isOfflinePending,
      targetedPayment: targetedPayment,
    );
  }
}
