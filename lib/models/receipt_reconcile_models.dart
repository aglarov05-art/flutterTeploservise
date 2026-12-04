import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../utils/app_theme.dart';

/// Максимальный размер файла скана чека (25 МБ — зеркалирует backend).
const int kReceiptReconcileMaxFileBytes = 25 * 1024 * 1024;

/// Разрешённые расширения файлов скана чека.
const List<String> kReceiptReconcileAllowedExtensions = [
  'jpg',
  'jpeg',
  'png',
  'webp',
  'pdf',
];

/// Человекочитаемая русская подпись кода услуги ЖКХ.
String receiptServiceLabelRu(String code) {
  switch (code.trim().toLowerCase()) {
    case 'maintenance':
      return 'Техобслуживание';
    case 'odn_electricity':
      return 'ОДН Электричество';
    case 'heating':
      return 'Отопление';
    case 'hot_water':
      return 'Горячая вода';
    case 'cold_water':
      return 'Холодная вода';
    case 'wastewater':
      return 'Водоотведение';
    case 'electricity':
      return 'Электроэнергия';
    case 'gas':
      return 'Газ';
    case 'garbage':
      return 'Вывоз ТКО';
    case 'capital_repair':
      return 'Капремонт';
    case 'intercom':
      return 'Домофон';
    case 'extra':
      return 'Доп. услуги';
    default:
      return code;
  }
}

/// Статус элемента сверки по чеку (зеркалирует `app/models/receipt_reconcile.py` + дубль).
enum ReceiptReconcileStatus {
  scanned('needs_review', 'Требует проверки', 'На проверке'),
  previewed('ready', 'Готов к применению', 'Готов'),
  applied('applied', 'Применено', 'Применено'),
  undone('undone', 'Откачено', 'Откачено'),
  duplicate('needs_review', 'Дубль', 'Дубль'),
  error('error', 'Ошибка', 'Ошибка');

  /// Значение query-фильтра `status` для `GET /api/v1/receipt-reconcile/items`.
  final String apiValue;
  final String label;
  final String shortLabel;

  const ReceiptReconcileStatus(this.apiValue, this.label, this.shortLabel);

  /// Нормализует серверный `status` (и `scenario`) в типизированный enum.
  static ReceiptReconcileStatus fromApi(String? raw, {String? scenario}) {
    final normalized = (raw ?? '').trim().toLowerCase();
    final scen = (scenario ?? '').trim().toLowerCase();
    if (normalized == 'applied') return ReceiptReconcileStatus.applied;
    if (normalized == 'undone') return ReceiptReconcileStatus.undone;
    if (normalized == 'error') return ReceiptReconcileStatus.error;
    if (normalized == 'duplicate' || scen == 'duplicate') {
      return ReceiptReconcileStatus.duplicate;
    }
    if (normalized == 'ready' || normalized == 'previewed') {
      return ReceiptReconcileStatus.previewed;
    }
    // pending / parsed / needs_review / skipped / scanned
    return ReceiptReconcileStatus.scanned;
  }

  Color color(BuildContext context) {
    switch (this) {
      case ReceiptReconcileStatus.scanned:
        return AppTheme.orange(context);
      case ReceiptReconcileStatus.previewed:
        return AppTheme.accent(context);
      case ReceiptReconcileStatus.applied:
        return AppTheme.green(context);
      case ReceiptReconcileStatus.undone:
        return AppTheme.systemIndigo;
      case ReceiptReconcileStatus.duplicate:
        return AppTheme.systemPurple;
      case ReceiptReconcileStatus.error:
        return AppTheme.red(context);
    }
  }

  IconData get icon {
    switch (this) {
      case ReceiptReconcileStatus.scanned:
        return Icons.document_scanner_rounded;
      case ReceiptReconcileStatus.previewed:
        return Icons.fact_check_rounded;
      case ReceiptReconcileStatus.applied:
        return Icons.check_circle_rounded;
      case ReceiptReconcileStatus.undone:
        return Icons.undo_rounded;
      case ReceiptReconcileStatus.duplicate:
        return Icons.content_copy_rounded;
      case ReceiptReconcileStatus.error:
        return Icons.error_outline_rounded;
    }
  }
}

/// Сценарий корректировки базы по чеку (зеркалирует `app/services/receipt_reconcile_service.py`).
enum ReceiptReconcileScenario {
  periodShiftOrGap(
    'period_shift_or_gap',
    'Сдвиг периода / пропуск месяцев',
    'Сдвиг периода / разрыв',
  ),
  newPaymentOrAdvance(
    'new_payment_or_advance',
    'Новая оплата / распределение аванса',
    'Новая оплата / аванс',
  ),
  roundingAdjustment(
    'rounding_adjustment',
    'Корректировка копеек округления',
    'Округление копеек',
  ),
  duplicate(
    'duplicate',
    'Дубль (уже учтён в базе)',
    'Дубль',
  ),
  unmatched(
    'unmatched_account',
    'Лицевой счёт не определён',
    'ЛС не найден',
  );

  final String apiValue;
  final String label;
  final String shortLabel;

  const ReceiptReconcileScenario(this.apiValue, this.label, this.shortLabel);

  static ReceiptReconcileScenario fromApi(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    switch (normalized) {
      case 'period_shift_or_gap':
      case 'period_shift':
      case 'historical_tariff_gap':
      case 'advance_redistribute':
        return ReceiptReconcileScenario.periodShiftOrGap;
      case 'new_payment_or_advance':
      case 'missing_payment':
      case 'exact_match':
      case 'amount_mismatch':
      case 'manual_override':
        return ReceiptReconcileScenario.newPaymentOrAdvance;
      case 'rounding_adjustment':
        return ReceiptReconcileScenario.roundingAdjustment;
      case 'duplicate':
        return ReceiptReconcileScenario.duplicate;
      case 'unmatched_account':
      case 'unmatched':
      default:
        return ReceiptReconcileScenario.unmatched;
    }
  }
}

/// Режим обработки копеек округления при сверке.
enum ReceiptRoundingMode {
  advance(
    'advance',
    'В аванс следующего месяца',
    'Оставить в аванс следующего месяца',
  ),
  writeoff(
    'writeoff',
    'Списать копейки в 0,00 ₽',
    'Списать копейки округления в 0,00 ₽',
  );

  final String apiValue;
  final String shortLabel;
  final String label;

  const ReceiptRoundingMode(this.apiValue, this.shortLabel, this.label);

  static ReceiptRoundingMode fromApi(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    if (normalized == 'writeoff') return ReceiptRoundingMode.writeoff;
    return ReceiptRoundingMode.advance;
  }
}

int? _parseInt(dynamic v) {
  if (v == null) return null;
  if (v is int) return v;
  if (v is num) return v.toInt();
  return int.tryParse(v.toString().trim());
}

double? _parseDouble(dynamic v) {
  if (v == null) return null;
  if (v is num) return v.toDouble();
  final s = v.toString().trim().replaceAll(' ', '').replaceAll(',', '.');
  if (s.isEmpty) return null;
  return double.tryParse(s);
}

Map<String, dynamic> _asMap(dynamic v) {
  if (v is Map<String, dynamic>) return v;
  if (v is Map) return Map<String, dynamic>.from(v);
  return const {};
}

List<dynamic> _asList(dynamic v) {
  if (v is List) return v;
  return const [];
}

/// Строка услуги на чеке (`maintenance`, `odn_electricity` и др.).
class ReceiptServiceLine {
  final String service;
  final String label;
  final double? rate;
  final double? monthlyCharge;
  final double paidAmount;

  const ReceiptServiceLine({
    required this.service,
    required this.label,
    this.rate,
    this.monthlyCharge,
    required this.paidAmount,
  });

  factory ReceiptServiceLine.fromJson(Map<String, dynamic> json) {
    final svc = (json['service'] ?? '').toString().trim();
    final rawLabel = (json['label'] ?? '').toString().trim();
    return ReceiptServiceLine(
      service: svc,
      label: rawLabel.isNotEmpty ? rawLabel : receiptServiceLabelRu(svc),
      rate: _parseDouble(json['rate']),
      monthlyCharge: _parseDouble(json['monthly_charge']),
      paidAmount: _parseDouble(json['paid_amount']) ?? 0.0,
    );
  }

  Map<String, dynamic> toJson() => {
        'service': service,
        'label': label,
        if (rate != null) 'rate': rate,
        if (monthlyCharge != null) 'monthly_charge': monthlyCharge,
        'paid_amount': paidAmount,
      };

  ReceiptServiceLine copyWith({
    String? service,
    String? label,
    double? rate,
    double? monthlyCharge,
    double? paidAmount,
  }) {
    return ReceiptServiceLine(
      service: service ?? this.service,
      label: label ?? this.label,
      rate: rate ?? this.rate,
      monthlyCharge: monthlyCharge ?? this.monthlyCharge,
      paidAmount: paidAmount ?? this.paidAmount,
    );
  }
}

/// Автоматическое исправление математического валидатора (напр. обрезанной цифры).
class ReceiptMathCorrection {
  final String field;
  final String? service;
  final String? ocrRaw;
  final double? restoredValue;
  final String? formula;
  final String? message;

  const ReceiptMathCorrection({
    required this.field,
    this.service,
    this.ocrRaw,
    this.restoredValue,
    this.formula,
    this.message,
  });

  factory ReceiptMathCorrection.fromJson(Map<String, dynamic> json) {
    return ReceiptMathCorrection(
      field: (json['field'] ?? '').toString(),
      service: json['service']?.toString(),
      ocrRaw: json['ocr_raw']?.toString(),
      restoredValue: _parseDouble(json['restored_value'] ?? json['restored']),
      formula: json['formula']?.toString(),
      message: json['message']?.toString() ?? json['reason']?.toString(),
    );
  }

  String get displaySummary {
    if (message != null && message!.isNotEmpty) return message!;
    final prefix = service != null && service!.isNotEmpty
        ? '${receiptServiceLabelRu(service!)} ($field)'
        : field;
    final raw = ocrRaw ?? '—';
    final restored =
        restoredValue != null ? restoredValue!.toStringAsFixed(2) : '—';
    return '$prefix: $raw → $restored ₽';
  }
}

/// Предупреждение OCR / математического валидатора / Diff-движка.
class ReceiptWarningItem {
  final String code;
  final String message;
  final String severity; // info | warning | error
  final Map<String, dynamic>? details;

  const ReceiptWarningItem({
    required this.code,
    required this.message,
    this.severity = 'warning',
    this.details,
  });

  bool get isError => severity.toLowerCase() == 'error';
  bool get isInfo => severity.toLowerCase() == 'info';

  factory ReceiptWarningItem.fromJson(Map<String, dynamic> json) {
    final rawDetails = json['details'];
    return ReceiptWarningItem(
      code: (json['code'] ?? 'WARNING').toString(),
      message: (json['message'] ?? '').toString(),
      severity: (json['severity'] ?? 'warning').toString().toLowerCase(),
      details: rawDetails is Map ? Map<String, dynamic>.from(rawDetails) : null,
    );
  }

  Map<String, dynamic> toJson() => {
        'code': code,
        'message': message,
        'severity': severity,
        if (details != null) 'details': details,
      };
}

/// Результат математической валидации скана (`math_validation_json`).
class ReceiptMathValidation {
  final bool valid;
  final int correctionsCount;
  final List<ReceiptMathCorrection> corrections;
  final double? sumServicesMonthly;
  final double? sumServicesPaid;
  final bool? totalPaidMatchesSum;
  final bool? qrSumMatches;
  final bool? allPeriodMultiplesOk;

  const ReceiptMathValidation({
    required this.valid,
    this.correctionsCount = 0,
    this.corrections = const [],
    this.sumServicesMonthly,
    this.sumServicesPaid,
    this.totalPaidMatchesSum,
    this.qrSumMatches,
    this.allPeriodMultiplesOk,
  });

  factory ReceiptMathValidation.fromJson(Map<String, dynamic> json) {
    final rawCorrections = _asList(json['corrections']);
    final corrections = <ReceiptMathCorrection>[
      for (final c in rawCorrections)
        if (c is Map) ReceiptMathCorrection.fromJson(Map<String, dynamic>.from(c)),
    ];
    return ReceiptMathValidation(
      valid: json['valid'] == true,
      correctionsCount: _parseInt(json['corrections_count']) ?? corrections.length,
      corrections: corrections,
      sumServicesMonthly: _parseDouble(json['sum_services_monthly']),
      sumServicesPaid: _parseDouble(json['sum_services_paid']),
      totalPaidMatchesSum: json['total_paid_matches_sum'] is bool
          ? json['total_paid_matches_sum'] as bool
          : null,
      qrSumMatches:
          json['qr_sum_matches'] is bool ? json['qr_sum_matches'] as bool : null,
      allPeriodMultiplesOk: json['all_period_multiples_ok'] is bool
          ? json['all_period_multiples_ok'] as bool
          : null,
    );
  }
}

/// Срез баланса по одной услуге в `before` / `after` Diff-превью.
class ReceiptDiffServiceBalance {
  final String service;
  final double debtStart;
  final double charged;
  final double paid;
  final double recalc;
  final double debtEnd;

  const ReceiptDiffServiceBalance({
    required this.service,
    required this.debtStart,
    required this.charged,
    required this.paid,
    required this.recalc,
    required this.debtEnd,
  });

  String get label => receiptServiceLabelRu(service);

  factory ReceiptDiffServiceBalance.fromJson(
    String service,
    Map<String, dynamic> json,
  ) {
    return ReceiptDiffServiceBalance(
      service: service,
      debtStart: _parseDouble(json['debt_start']) ?? 0.0,
      charged: _parseDouble(json['charged']) ?? 0.0,
      paid: _parseDouble(json['paid']) ?? 0.0,
      recalc: _parseDouble(json['recalc']) ?? 0.0,
      debtEnd: _parseDouble(json['debt_end']) ?? 0.0,
    );
  }
}

/// Состояние базы «Сейчас» (`before`) или «Станет» (`after`) в Diff-превью.
class ReceiptDiffSnapshot {
  final Map<String, ReceiptDiffServiceBalance> services;
  final Map<String, double> totals;
  final String? closedPeriodLabel;
  final double advanceAmount;
  final double roundingResidual;
  final List<Map<String, dynamic>> affectedOperations;

  const ReceiptDiffSnapshot({
    this.services = const {},
    this.totals = const {},
    this.closedPeriodLabel,
    this.advanceAmount = 0.0,
    this.roundingResidual = 0.0,
    this.affectedOperations = const [],
  });

  double get debtStart => totals['debt_start'] ?? 0.0;
  double get charged => totals['charged'] ?? 0.0;
  double get paid => totals['paid'] ?? 0.0;
  double get recalc => totals['recalc'] ?? 0.0;
  double get debtEnd => totals['debt_end'] ?? 0.0;

  factory ReceiptDiffSnapshot.fromJson(Map<String, dynamic> json) {
    final rawServices = _asMap(json['services']);
    final services = <String, ReceiptDiffServiceBalance>{};
    rawServices.forEach((key, val) {
      if (val is Map) {
        services[key] = ReceiptDiffServiceBalance.fromJson(
          key,
          Map<String, dynamic>.from(val),
        );
      }
    });

    final rawTotals = _asMap(json['totals']);
    final totals = <String, double>{};
    rawTotals.forEach((key, val) {
      final d = _parseDouble(val);
      if (d != null) totals[key] = d;
    });

    final ops = <Map<String, dynamic>>[
      for (final o in _asList(json['affected_operations']))
        if (o is Map) Map<String, dynamic>.from(o),
    ];

    return ReceiptDiffSnapshot(
      services: services,
      totals: totals,
      closedPeriodLabel: json['closed_period_label']?.toString(),
      advanceAmount: _parseDouble(json['advance_amount']) ?? 0.0,
      roundingResidual: _parseDouble(json['rounding_residual']) ?? 0.0,
      affectedOperations: ops,
    );
  }
}

/// Один планируемый шаг применения сверки (`planned_steps`).
class ReceiptPlannedStep {
  final String stepType;
  final String description;
  final Map<String, dynamic> details;

  const ReceiptPlannedStep({
    required this.stepType,
    required this.description,
    this.details = const {},
  });

  factory ReceiptPlannedStep.fromJson(dynamic raw) {
    if (raw is String) {
      return ReceiptPlannedStep(stepType: 'step', description: raw);
    }
    final map = _asMap(raw);
    return ReceiptPlannedStep(
      stepType: (map['step_type'] ?? map['type'] ?? 'step').toString(),
      description: (map['description'] ?? map['title'] ?? '').toString(),
      details: _asMap(map['details']),
    );
  }
}

/// Полный Diff «Сейчас в базе → Станет после сверки» (`diff_preview_json`).
class ReceiptDiffState {
  final ReceiptReconcileScenario scenario;
  final String rawScenario;
  final bool canApply;
  final ReceiptRoundingMode roundingMode;
  final int? accountId;
  final String? accountNumber;
  final int? targetDocId;
  final String? targetPeriodDate;
  final Map<String, dynamic> effectivePayload;
  final ReceiptDiffSnapshot before;
  final ReceiptDiffSnapshot after;
  final List<ReceiptPlannedStep> plannedSteps;
  final List<String> explanations;
  final List<ReceiptWarningItem> warnings;
  final List<Map<String, dynamic>> duplicates;
  final Map<String, double> debtStartAdjustments;
  final Map<String, double> paymentByService;
  final Map<String, double> roundingWriteoffByService;
  final bool skipPostingPayment;
  final bool rebuildBackfill;

  const ReceiptDiffState({
    required this.scenario,
    required this.rawScenario,
    required this.canApply,
    this.roundingMode = ReceiptRoundingMode.advance,
    this.accountId,
    this.accountNumber,
    this.targetDocId,
    this.targetPeriodDate,
    this.effectivePayload = const {},
    required this.before,
    required this.after,
    this.plannedSteps = const [],
    this.explanations = const [],
    this.warnings = const [],
    this.duplicates = const [],
    this.debtStartAdjustments = const {},
    this.paymentByService = const {},
    this.roundingWriteoffByService = const {},
    this.skipPostingPayment = false,
    this.rebuildBackfill = false,
  });

  bool get isDuplicate => scenario == ReceiptReconcileScenario.duplicate;
  bool get hasRoundingResidual =>
      after.roundingResidual.abs() >= 0.005 ||
      roundingWriteoffByService.isNotEmpty;

  factory ReceiptDiffState.fromJson(Map<String, dynamic> json) {
    final rawScen = (json['scenario'] ?? '').toString();
    final steps = <ReceiptPlannedStep>[
      for (final s in _asList(json['planned_steps']))
        ReceiptPlannedStep.fromJson(s),
    ];
    final explanations = <String>[
      for (final e in _asList(json['explanations']))
        if (e != null && e.toString().trim().isNotEmpty) e.toString(),
    ];
    final warnings = <ReceiptWarningItem>[
      for (final w in _asList(json['warnings']))
        if (w is Map) ReceiptWarningItem.fromJson(Map<String, dynamic>.from(w)),
    ];
    final duplicates = <Map<String, dynamic>>[
      for (final d in _asList(json['duplicates']))
        if (d is Map) Map<String, dynamic>.from(d),
    ];

    Map<String, double> parseDoubleMap(dynamic raw) {
      final out = <String, double>{};
      _asMap(raw).forEach((k, v) {
        final d = _parseDouble(v);
        if (d != null) out[k] = d;
      });
      return out;
    }

    return ReceiptDiffState(
      scenario: ReceiptReconcileScenario.fromApi(rawScen),
      rawScenario: rawScen,
      canApply: json['can_apply'] == true,
      roundingMode: ReceiptRoundingMode.fromApi(json['rounding_mode']?.toString()),
      accountId: _parseInt(json['account_id']),
      accountNumber: json['account_number']?.toString(),
      targetDocId: _parseInt(json['target_doc_id']),
      targetPeriodDate: json['target_period_date']?.toString(),
      effectivePayload: _asMap(json['effective_payload']),
      before: ReceiptDiffSnapshot.fromJson(_asMap(json['before'])),
      after: ReceiptDiffSnapshot.fromJson(_asMap(json['after'])),
      plannedSteps: steps,
      explanations: explanations,
      warnings: warnings,
      duplicates: duplicates,
      debtStartAdjustments: parseDoubleMap(json['debt_start_adjustments']),
      paymentByService: parseDoubleMap(json['payment_by_service']),
      roundingWriteoffByService:
          parseDoubleMap(json['rounding_writeoff_by_service']),
      skipPostingPayment: json['skip_posting_payment'] == true,
      rebuildBackfill: json['rebuild_backfill'] == true,
    );
  }
}

/// Карточка одного элемента сверки по чеку (`GET /items/{id}`, `POST /scan`, WS v2).
class ReceiptReconcileItemModel {
  final int id;
  final int? organizationId;
  final int batchId;
  final int? accountId;
  final int? targetDocId;
  final bool hasFile;
  final String fileOriginalName;
  final String fileMimeType;
  final int fileSizeBytes;
  final String? fileSha256;
  final String? fileUrl;
  final String? noticeNumber;
  final String? paymentDate;
  final String? periodFrom;
  final String? periodTo;
  final double? recognizedTotalPaid;
  final String? ocrEngine;
  final double? confidence;
  final Map<String, dynamic>? qrPayload;
  final Map<String, dynamic>? ocrParsed;
  final Map<String, dynamic>? editedPayload;
  final String? handwrittenNotes;
  final ReceiptMathValidation? mathValidation;
  final List<ReceiptWarningItem> warnings;
  final ReceiptReconcileScenario? scenario;
  final String? rawScenario;
  final ReceiptRoundingMode roundingMode;
  final ReceiptDiffState? diffPreview;
  final List<String> appliedTxGroupIds;
  final List<int> appliedDocIds;
  final ReceiptReconcileStatus status;
  final String rawStatus;
  final String? errorMessage;
  final int? appliedById;
  final String? appliedAt;
  final int? undoneById;
  final String? undoneAt;
  final String? createdAt;
  final String? updatedAt;

  const ReceiptReconcileItemModel({
    required this.id,
    this.organizationId,
    required this.batchId,
    this.accountId,
    this.targetDocId,
    this.hasFile = true,
    required this.fileOriginalName,
    this.fileMimeType = 'image/jpeg',
    this.fileSizeBytes = 0,
    this.fileSha256,
    this.fileUrl,
    this.noticeNumber,
    this.paymentDate,
    this.periodFrom,
    this.periodTo,
    this.recognizedTotalPaid,
    this.ocrEngine,
    this.confidence,
    this.qrPayload,
    this.ocrParsed,
    this.editedPayload,
    this.handwrittenNotes,
    this.mathValidation,
    this.warnings = const [],
    this.scenario,
    this.rawScenario,
    this.roundingMode = ReceiptRoundingMode.advance,
    this.diffPreview,
    this.appliedTxGroupIds = const [],
    this.appliedDocIds = const [],
    required this.status,
    required this.rawStatus,
    this.errorMessage,
    this.appliedById,
    this.appliedAt,
    this.undoneById,
    this.undoneAt,
    this.createdAt,
    this.updatedAt,
  });

  /// Признак дубля (блокирует применение).
  bool get isDuplicate =>
      status == ReceiptReconcileStatus.duplicate ||
      scenario == ReceiptReconcileScenario.duplicate ||
      (diffPreview?.isDuplicate ?? false);

  /// Можно ли сейчас применить сверку (не дубль, не применено, Diff готов).
  bool get canApply =>
      !isDuplicate &&
      status != ReceiptReconcileStatus.applied &&
      (diffPreview?.canApply ?? false);

  /// Можно ли откатить сверку (Undo).
  bool get canUndo => status == ReceiptReconcileStatus.applied;

  /// Эффективный номер ЛС (Diff → правки оператора → OCR).
  String? get effectiveAccountNumber {
    final fromDiff = diffPreview?.accountNumber;
    if (fromDiff != null && fromDiff.trim().isNotEmpty) return fromDiff.trim();
    final fromEdit = editedPayload?['account_number']?.toString();
    if (fromEdit != null && fromEdit.trim().isNotEmpty) return fromEdit.trim();
    final fromOcr = ocrParsed?['account_number']?.toString();
    if (fromOcr != null && fromOcr.trim().isNotEmpty) return fromOcr.trim();
    return null;
  }

  String? get effectivePayerName {
    final fromEdit = editedPayload?['payer_name']?.toString();
    if (fromEdit != null && fromEdit.trim().isNotEmpty) return fromEdit.trim();
    final fromOcr = ocrParsed?['payer_name']?.toString();
    if (fromOcr != null && fromOcr.trim().isNotEmpty) return fromOcr.trim();
    return null;
  }

  String? get effectiveAddress {
    final fromEdit = editedPayload?['address']?.toString();
    if (fromEdit != null && fromEdit.trim().isNotEmpty) return fromEdit.trim();
    final fromOcr = ocrParsed?['address']?.toString();
    if (fromOcr != null && fromOcr.trim().isNotEmpty) return fromOcr.trim();
    return null;
  }

  /// Эффективная дата оплаты (`YYYY-MM-DD`).
  String? get effectivePaymentDate =>
      diffPreview?.effectivePayload['payment_date']?.toString() ??
      editedPayload?['payment_date']?.toString() ??
      paymentDate ??
      ocrParsed?['payment_date']?.toString();

  String? get effectivePeriodFrom =>
      diffPreview?.effectivePayload['period_from']?.toString() ??
      editedPayload?['period_from']?.toString() ??
      periodFrom ??
      ocrParsed?['period_from']?.toString();

  String? get effectivePeriodTo =>
      diffPreview?.effectivePayload['period_to']?.toString() ??
      editedPayload?['period_to']?.toString() ??
      periodTo ??
      ocrParsed?['period_to']?.toString();

  String? get effectiveNoticeNumber =>
      diffPreview?.effectivePayload['notice_number']?.toString() ??
      editedPayload?['notice_number']?.toString() ??
      noticeNumber ??
      ocrParsed?['notice_number']?.toString();

  double? get effectiveTotalPaid =>
      _parseDouble(diffPreview?.effectivePayload['total_paid']) ??
      _parseDouble(editedPayload?['total_paid']) ??
      recognizedTotalPaid ??
      _parseDouble(ocrParsed?['total_paid']);

  /// Список строк услуг (эффективный Diff → правки оператора → OCR).
  List<ReceiptServiceLine> get effectiveServices {
    final raw = _asList(diffPreview?.effectivePayload['services']).isNotEmpty
        ? _asList(diffPreview?.effectivePayload['services'])
        : (_asList(editedPayload?['services']).isNotEmpty
            ? _asList(editedPayload?['services'])
            : _asList(ocrParsed?['services']));
    return [
      for (final s in raw)
        if (s is Map) ReceiptServiceLine.fromJson(Map<String, dynamic>.from(s)),
    ];
  }

  /// Объединённый дедуплицированный список предупреждений OCR + Diff.
  List<ReceiptWarningItem> get allWarnings {
    final seen = <String>{};
    final out = <ReceiptWarningItem>[];
    void addAll(List<ReceiptWarningItem> src) {
      for (final w in src) {
        final key = '${w.code}|${w.message}';
        if (seen.add(key)) out.add(w);
      }
    }

    addAll(warnings);
    if (diffPreview != null) {
      addAll(diffPreview!.warnings);
    }
    return out;
  }

  factory ReceiptReconcileItemModel.fromJson(Map<String, dynamic> json) {
    final rawStatus = (json['status'] ?? 'needs_review').toString();
    final rawScenario = json['scenario']?.toString();
    final diffMap = json['diff_preview_json'] is Map
        ? Map<String, dynamic>.from(json['diff_preview_json'] as Map)
        : (json['diff_preview'] is Map
            ? Map<String, dynamic>.from(json['diff_preview'] as Map)
            : null);
    final diff = diffMap != null ? ReceiptDiffState.fromJson(diffMap) : null;
    final effectiveRawScenario = rawScenario ?? diff?.rawScenario;
    final parsedScenario =
        effectiveRawScenario != null && effectiveRawScenario.isNotEmpty
            ? ReceiptReconcileScenario.fromApi(effectiveRawScenario)
            : null;

    final rawMath = json['math_validation_json'] ?? json['math_validation'];
    final mathValidation = rawMath is Map
        ? ReceiptMathValidation.fromJson(Map<String, dynamic>.from(rawMath))
        : null;

    final rawWarnings = _asList(json['warnings_json'] ?? json['warnings']);
    final warnings = <ReceiptWarningItem>[
      for (final w in rawWarnings)
        if (w is Map) ReceiptWarningItem.fromJson(Map<String, dynamic>.from(w)),
    ];

    final rawTx = _asList(json['applied_tx_group_ids_json']);
    final rawDocIds = _asList(json['applied_doc_ids_json']);

    return ReceiptReconcileItemModel(
      id: _parseInt(json['id']) ?? 0,
      organizationId: _parseInt(json['organization_id']),
      batchId: _parseInt(json['batch_id']) ?? 0,
      accountId: _parseInt(json['account_id']),
      targetDocId: _parseInt(json['target_doc_id']),
      hasFile: json['has_file'] != false,
      fileOriginalName:
          (json['file_original_name'] ?? 'receipt.jpg').toString(),
      fileMimeType: (json['file_mime_type'] ?? 'image/jpeg').toString(),
      fileSizeBytes: _parseInt(json['file_size_bytes']) ?? 0,
      fileSha256: json['file_sha256']?.toString(),
      fileUrl: json['file_url']?.toString(),
      noticeNumber: json['notice_number']?.toString(),
      paymentDate: json['payment_date']?.toString(),
      periodFrom: json['period_from']?.toString(),
      periodTo: json['period_to']?.toString(),
      recognizedTotalPaid: _parseDouble(json['recognized_total_paid']),
      ocrEngine: json['ocr_engine']?.toString(),
      confidence: _parseDouble(json['confidence']),
      qrPayload: json['qr_payload_json'] is Map
          ? Map<String, dynamic>.from(json['qr_payload_json'] as Map)
          : null,
      ocrParsed: (json['ocr_parsed_json'] ?? json['ocr_parsed']) is Map
          ? Map<String, dynamic>.from(
              (json['ocr_parsed_json'] ?? json['ocr_parsed']) as Map,
            )
          : null,
      editedPayload:
          (json['edited_payload_json'] ?? json['edited_payload']) is Map
              ? Map<String, dynamic>.from(
                  (json['edited_payload_json'] ?? json['edited_payload'])
                      as Map,
                )
              : null,
      handwrittenNotes: json['handwritten_notes']?.toString(),
      mathValidation: mathValidation,
      warnings: warnings,
      scenario: parsedScenario,
      rawScenario: effectiveRawScenario,
      roundingMode: ReceiptRoundingMode.fromApi(
        json['rounding_mode']?.toString() ?? diff?.roundingMode.apiValue,
      ),
      diffPreview: diff,
      appliedTxGroupIds: [for (final t in rawTx) t.toString()],
      appliedDocIds: [
        for (final d in rawDocIds)
          if (_parseInt(d) != null) _parseInt(d)!,
      ],
      status: ReceiptReconcileStatus.fromApi(
        rawStatus,
        scenario: effectiveRawScenario,
      ),
      rawStatus: rawStatus,
      errorMessage: json['error_message']?.toString(),
      appliedById: _parseInt(json['applied_by_id']),
      appliedAt: json['applied_at']?.toString(),
      undoneById: _parseInt(json['undone_by_id']),
      undoneAt: json['undone_at']?.toString(),
      createdAt: json['created_at']?.toString(),
      updatedAt: json['updated_at']?.toString(),
    );
  }

  /// Безопасное слияние summary из WS-события поверх уже загруженной детальной карточки,
  /// чтобы не терять `diffPreview` / `ocrParsed` / `editedPayload`, если WS принёс только summary.
  ReceiptReconcileItemModel mergeWsSummary(ReceiptReconcileItemModel incoming) {
    return ReceiptReconcileItemModel(
      id: incoming.id != 0 ? incoming.id : id,
      organizationId: incoming.organizationId ?? organizationId,
      batchId: incoming.batchId != 0 ? incoming.batchId : batchId,
      accountId: incoming.accountId ?? accountId,
      targetDocId: incoming.targetDocId ?? targetDocId,
      hasFile: incoming.hasFile,
      fileOriginalName: incoming.fileOriginalName.isNotEmpty
          ? incoming.fileOriginalName
          : fileOriginalName,
      fileMimeType:
          incoming.fileMimeType.isNotEmpty ? incoming.fileMimeType : fileMimeType,
      fileSizeBytes:
          incoming.fileSizeBytes > 0 ? incoming.fileSizeBytes : fileSizeBytes,
      fileSha256: incoming.fileSha256 ?? fileSha256,
      fileUrl: incoming.fileUrl ?? fileUrl,
      noticeNumber: incoming.noticeNumber ?? noticeNumber,
      paymentDate: incoming.paymentDate ?? paymentDate,
      periodFrom: incoming.periodFrom ?? periodFrom,
      periodTo: incoming.periodTo ?? periodTo,
      recognizedTotalPaid: incoming.recognizedTotalPaid ?? recognizedTotalPaid,
      ocrEngine: incoming.ocrEngine ?? ocrEngine,
      confidence: incoming.confidence ?? confidence,
      qrPayload: incoming.qrPayload ?? qrPayload,
      ocrParsed: incoming.ocrParsed ?? ocrParsed,
      editedPayload: incoming.editedPayload ?? editedPayload,
      handwrittenNotes: incoming.handwrittenNotes ?? handwrittenNotes,
      mathValidation: incoming.mathValidation ?? mathValidation,
      warnings: incoming.warnings.isNotEmpty ? incoming.warnings : warnings,
      scenario: incoming.scenario ?? scenario,
      rawScenario: incoming.rawScenario ?? rawScenario,
      roundingMode: incoming.roundingMode,
      diffPreview: incoming.diffPreview ?? diffPreview,
      appliedTxGroupIds: incoming.appliedTxGroupIds.isNotEmpty
          ? incoming.appliedTxGroupIds
          : appliedTxGroupIds,
      appliedDocIds: incoming.appliedDocIds.isNotEmpty
          ? incoming.appliedDocIds
          : appliedDocIds,
      status: incoming.status,
      rawStatus: incoming.rawStatus,
      errorMessage: incoming.errorMessage,
      appliedById: incoming.appliedById ?? appliedById,
      appliedAt: incoming.appliedAt ?? appliedAt,
      undoneById: incoming.undoneById ?? undoneById,
      undoneAt: incoming.undoneAt ?? undoneAt,
      createdAt: incoming.createdAt ?? createdAt,
      updatedAt: incoming.updatedAt ?? updatedAt,
    );
  }
}

/// Пакет загруженных сканов чеков (`ReceiptReconcileBatch`).
class ReceiptReconcileBatchModel {
  final int id;
  final int? organizationId;
  final int? createdById;
  final String status;
  final int totalFiles;
  final int appliedCount;
  final String? note;
  final List<ReceiptReconcileItemModel> items;
  final String? createdAt;
  final String? updatedAt;

  const ReceiptReconcileBatchModel({
    required this.id,
    this.organizationId,
    this.createdById,
    required this.status,
    required this.totalFiles,
    required this.appliedCount,
    this.note,
    this.items = const [],
    this.createdAt,
    this.updatedAt,
  });

  String get statusLabel {
    switch (status.toLowerCase()) {
      case 'processing':
        return 'Распознавание';
      case 'ready':
        return 'Готов к проверке';
      case 'partially_applied':
        return 'Частично применён';
      case 'applied':
        return 'Полностью применён';
      case 'undone':
        return 'Откачен';
      default:
        return status;
    }
  }

  factory ReceiptReconcileBatchModel.fromJson(
    Map<String, dynamic> json, {
    List<ReceiptReconcileItemModel>? overrideItems,
  }) {
    final parsedItems = overrideItems ??
        <ReceiptReconcileItemModel>[
          for (final it in _asList(json['items']))
            if (it is Map)
              ReceiptReconcileItemModel.fromJson(Map<String, dynamic>.from(it)),
        ];
    return ReceiptReconcileBatchModel(
      id: _parseInt(json['id']) ?? 0,
      organizationId: _parseInt(json['organization_id']),
      createdById: _parseInt(json['created_by_id']),
      status: (json['status'] ?? 'ready').toString(),
      totalFiles: _parseInt(json['total_files']) ?? parsedItems.length,
      appliedCount: _parseInt(json['applied_count']) ?? 0,
      note: json['note']?.toString(),
      items: parsedItems,
      createdAt: json['created_at']?.toString(),
      updatedAt: json['updated_at']?.toString(),
    );
  }
}

/// Ответ `POST /api/v1/receipt-reconcile/scan`.
class ReceiptScanResponse {
  final ReceiptReconcileBatchModel batch;
  final List<ReceiptReconcileItemModel> items;

  const ReceiptScanResponse({required this.batch, required this.items});

  factory ReceiptScanResponse.fromJson(Map<String, dynamic> json) {
    final items = <ReceiptReconcileItemModel>[
      for (final it in _asList(json['items']))
        if (it is Map)
          ReceiptReconcileItemModel.fromJson(Map<String, dynamic>.from(it)),
    ];
    final batch = ReceiptReconcileBatchModel.fromJson(
      _asMap(json['batch']),
      overrideItems: items,
    );
    return ReceiptScanResponse(batch: batch, items: items);
  }
}

/// Постраничный ответ `GET /api/v1/receipt-reconcile/batches`.
class ReceiptReconcileBatchListResponse {
  final int total;
  final int limit;
  final int offset;
  final List<ReceiptReconcileBatchModel> items;

  const ReceiptReconcileBatchListResponse({
    required this.total,
    required this.limit,
    required this.offset,
    required this.items,
  });

  factory ReceiptReconcileBatchListResponse.fromJson(
    Map<String, dynamic> json,
  ) {
    final items = <ReceiptReconcileBatchModel>[
      for (final b in _asList(json['items']))
        if (b is Map)
          ReceiptReconcileBatchModel.fromJson(Map<String, dynamic>.from(b)),
    ];
    return ReceiptReconcileBatchListResponse(
      total: _parseInt(json['total']) ?? items.length,
      limit: _parseInt(json['limit']) ?? 30,
      offset: _parseInt(json['offset']) ?? 0,
      items: items,
    );
  }
}

/// Постраничный ответ `GET /api/v1/receipt-reconcile/items`.
class ReceiptReconcileItemListResponse {
  final int total;
  final int limit;
  final int offset;
  final List<ReceiptReconcileItemModel> items;

  const ReceiptReconcileItemListResponse({
    required this.total,
    required this.limit,
    required this.offset,
    required this.items,
  });

  factory ReceiptReconcileItemListResponse.fromJson(Map<String, dynamic> json) {
    final items = <ReceiptReconcileItemModel>[
      for (final it in _asList(json['items']))
        if (it is Map)
          ReceiptReconcileItemModel.fromJson(Map<String, dynamic>.from(it)),
    ];
    return ReceiptReconcileItemListResponse(
      total: _parseInt(json['total']) ?? items.length,
      limit: _parseInt(json['limit']) ?? 50,
      offset: _parseInt(json['offset']) ?? 0,
      items: items,
    );
  }
}

/// Ответ `POST /api/v1/receipt-reconcile/items/{id}/preview`.
class ReceiptPreviewResponse {
  final ReceiptReconcileItemModel item;
  final ReceiptDiffState preview;

  const ReceiptPreviewResponse({required this.item, required this.preview});

  factory ReceiptPreviewResponse.fromJson(Map<String, dynamic> json) {
    final preview = ReceiptDiffState.fromJson(_asMap(json['preview']));
    final itemMap = Map<String, dynamic>.from(_asMap(json['item']));
    itemMap['diff_preview_json'] ??= _asMap(json['preview']);
    final item = ReceiptReconcileItemModel.fromJson(itemMap);
    return ReceiptPreviewResponse(item: item, preview: preview);
  }
}

/// Ответ `POST /api/v1/receipt-reconcile/items/{id}/apply`.
class ReceiptApplyResponse {
  final String status;
  final ReceiptReconcileItemModel item;
  final List<int> affectedDocIds;
  final List<int> createdOpIds;

  const ReceiptApplyResponse({
    required this.status,
    required this.item,
    this.affectedDocIds = const [],
    this.createdOpIds = const [],
  });

  factory ReceiptApplyResponse.fromJson(Map<String, dynamic> json) {
    return ReceiptApplyResponse(
      status: (json['status'] ?? 'applied').toString(),
      item: ReceiptReconcileItemModel.fromJson(_asMap(json['item'])),
      affectedDocIds: [
        for (final d in _asList(json['affected_doc_ids']))
          if (_parseInt(d) != null) _parseInt(d)!,
      ],
      createdOpIds: [
        for (final o in _asList(json['created_op_ids']))
          if (_parseInt(o) != null) _parseInt(o)!,
      ],
    );
  }
}

/// Итог по одному элементу в ответе `POST /batches/{id}/apply`.
class ReceiptBatchApplyItemResult {
  final int itemId;
  final String status;
  final String? scenario;
  final String? detail;
  final List<int> affectedDocIds;

  const ReceiptBatchApplyItemResult({
    required this.itemId,
    required this.status,
    this.scenario,
    this.detail,
    this.affectedDocIds = const [],
  });

  factory ReceiptBatchApplyItemResult.fromJson(Map<String, dynamic> json) {
    return ReceiptBatchApplyItemResult(
      itemId: _parseInt(json['item_id']) ?? 0,
      status: (json['status'] ?? '').toString(),
      scenario: json['scenario']?.toString(),
      detail: json['detail']?.toString(),
      affectedDocIds: [
        for (final d in _asList(json['affected_doc_ids']))
          if (_parseInt(d) != null) _parseInt(d)!,
      ],
    );
  }
}

/// Ответ `POST /api/v1/receipt-reconcile/batches/{id}/apply`.
class ReceiptBatchApplyResponse {
  final ReceiptReconcileBatchModel batch;
  final int totalItems;
  final int appliedCount;
  final int skippedCount;
  final int errorCount;
  final List<ReceiptBatchApplyItemResult> results;

  const ReceiptBatchApplyResponse({
    required this.batch,
    required this.totalItems,
    required this.appliedCount,
    required this.skippedCount,
    required this.errorCount,
    this.results = const [],
  });

  factory ReceiptBatchApplyResponse.fromJson(Map<String, dynamic> json) {
    return ReceiptBatchApplyResponse(
      batch: ReceiptReconcileBatchModel.fromJson(_asMap(json['batch'])),
      totalItems: _parseInt(json['total_items']) ?? 0,
      appliedCount: _parseInt(json['applied_count']) ?? 0,
      skippedCount: _parseInt(json['skipped_count']) ?? 0,
      errorCount: _parseInt(json['error_count']) ?? 0,
      results: [
        for (final r in _asList(json['results']))
          if (r is Map)
            ReceiptBatchApplyItemResult.fromJson(Map<String, dynamic>.from(r)),
      ],
    );
  }
}

/// Ответ `POST /api/v1/receipt-reconcile/items/{id}/undo`.
class ReceiptUndoResponse {
  final String status;
  final ReceiptReconcileItemModel item;
  final List<int> restoredDocIds;

  const ReceiptUndoResponse({
    required this.status,
    required this.item,
    this.restoredDocIds = const [],
  });

  factory ReceiptUndoResponse.fromJson(Map<String, dynamic> json) {
    return ReceiptUndoResponse(
      status: (json['status'] ?? 'undone').toString(),
      item: ReceiptReconcileItemModel.fromJson(_asMap(json['item'])),
      restoredDocIds: [
        for (final d in _asList(json['restored_doc_ids']))
          if (_parseInt(d) != null) _parseInt(d)!,
      ],
    );
  }
}

/// Скачанный в памяти приватный файл скана чека (100% Web-safe, строго в памяти `Uint8List`).
class ReceiptFileDownload {
  final Uint8List bytes;
  final String filename;
  final String mimeType;

  const ReceiptFileDownload({
    required this.bytes,
    required this.filename,
    required this.mimeType,
  });
}

// =============================================================================
// Диагностика аномалий организации и Org Period Shift (для Фазы 6)
// =============================================================================

/// Одна обнаруженная аномалия из `GET /api/v1/receipt-reconcile/diagnostics`.
class OrgAnomalyItem {
  final String anomalyType;
  final String label;
  final String severity;
  final String? subReason;
  final int? accountId;
  final String? accountNumber;
  final String? fio;
  final String? address;
  final double? area;
  final int? locationId;
  final String? locationName;
  final int? paymentDocumentId;
  final String? periodDate;
  final Map<String, dynamic> details;
  final String explanation;

  const OrgAnomalyItem({
    required this.anomalyType,
    required this.label,
    required this.severity,
    this.subReason,
    this.accountId,
    this.accountNumber,
    this.fio,
    this.address,
    this.area,
    this.locationId,
    this.locationName,
    this.paymentDocumentId,
    this.periodDate,
    this.details = const {},
    required this.explanation,
  });

  factory OrgAnomalyItem.fromJson(Map<String, dynamic> json) {
    return OrgAnomalyItem(
      anomalyType: (json['anomaly_type'] ?? '').toString(),
      label: (json['label'] ?? json['anomaly_type'] ?? '').toString(),
      severity: (json['severity'] ?? 'medium').toString().toLowerCase(),
      subReason: json['sub_reason']?.toString(),
      accountId: _parseInt(json['account_id']),
      accountNumber: json['account_number']?.toString(),
      fio: json['fio']?.toString(),
      address: json['address']?.toString(),
      area: _parseDouble(json['area']),
      locationId: _parseInt(json['location_id']),
      locationName: json['location_name']?.toString(),
      paymentDocumentId: _parseInt(json['payment_document_id']),
      periodDate: json['period_date']?.toString(),
      details: _asMap(json['details']),
      explanation: (json['explanation'] ?? '').toString(),
    );
  }
}

/// Отчёт диагностики аномалий базы (`GET /api/v1/receipt-reconcile/diagnostics`).
class OrgDiagnosticsReport {
  final int organizationId;
  final Map<String, dynamic> filters;
  final int checkedAccountsCount;
  final int checkedDocumentsCount;
  final int totalAnomalies;
  final int totalAllAnomalies;
  final int affectedAccountsCount;
  final Map<String, int> summary;
  final List<Map<String, dynamic>> tariffAnomalies;
  final List<OrgAnomalyItem> items;

  const OrgDiagnosticsReport({
    required this.organizationId,
    this.filters = const {},
    this.checkedAccountsCount = 0,
    this.checkedDocumentsCount = 0,
    this.totalAnomalies = 0,
    this.totalAllAnomalies = 0,
    this.affectedAccountsCount = 0,
    this.summary = const {},
    this.tariffAnomalies = const [],
    this.items = const [],
  });

  factory OrgDiagnosticsReport.fromJson(Map<String, dynamic> json) {
    final summary = <String, int>{};
    _asMap(json['summary']).forEach((k, v) {
      summary[k] = _parseInt(v) ?? 0;
    });

    return OrgDiagnosticsReport(
      organizationId: _parseInt(json['organization_id']) ?? 0,
      filters: _asMap(json['filters']),
      checkedAccountsCount: _parseInt(json['checked_accounts_count']) ?? 0,
      checkedDocumentsCount: _parseInt(json['checked_documents_count']) ?? 0,
      totalAnomalies: _parseInt(json['total_anomalies']) ?? 0,
      totalAllAnomalies: _parseInt(json['total_all_anomalies']) ??
          (_parseInt(json['total_anomalies']) ?? 0),
      affectedAccountsCount: _parseInt(json['affected_accounts_count']) ?? 0,
      summary: summary,
      tariffAnomalies: [
        for (final t in _asList(json['tariff_anomalies']))
          if (t is Map) Map<String, dynamic>.from(t),
      ],
      items: [
        for (final it in _asList(json['items']))
          if (it is Map) OrgAnomalyItem.fromJson(Map<String, dynamic>.from(it)),
      ],
    );
  }
}

/// Предпросмотр массового сдвига периода организации (`POST /org-period-shift/preview`).
class OrgPeriodShiftPreview {
  final int organizationId;
  final int? locationId;
  final String fromPeriodDate;
  final String toPeriodDate;
  final String fromPeriodLabel;
  final String toPeriodLabel;
  final bool canApply;
  final int sourceDocsCount;
  final int affectedAccountsCount;
  final int conflictsCount;
  final List<int> conflictAccountIds;
  final int backfillDocsToRemoveCount;
  final int xlsDetailsToShiftCount;
  final int cashierOpsCount;
  final List<Map<String, dynamic>> bundledTariffs;
  final List<int> bundledTariffIds;
  final bool deactivateBundledTariffs;
  final bool rebuildBackfill;
  final String? confirmToken;
  final List<ReceiptWarningItem> warnings;

  const OrgPeriodShiftPreview({
    required this.organizationId,
    this.locationId,
    required this.fromPeriodDate,
    required this.toPeriodDate,
    required this.fromPeriodLabel,
    required this.toPeriodLabel,
    required this.canApply,
    this.sourceDocsCount = 0,
    this.affectedAccountsCount = 0,
    this.conflictsCount = 0,
    this.conflictAccountIds = const [],
    this.backfillDocsToRemoveCount = 0,
    this.xlsDetailsToShiftCount = 0,
    this.cashierOpsCount = 0,
    this.bundledTariffs = const [],
    this.bundledTariffIds = const [],
    this.deactivateBundledTariffs = false,
    this.rebuildBackfill = true,
    this.confirmToken,
    this.warnings = const [],
  });

  factory OrgPeriodShiftPreview.fromJson(Map<String, dynamic> json) {
    return OrgPeriodShiftPreview(
      organizationId: _parseInt(json['organization_id']) ?? 0,
      locationId: _parseInt(json['location_id']),
      fromPeriodDate: (json['from_period_date'] ?? '').toString(),
      toPeriodDate: (json['to_period_date'] ?? '').toString(),
      fromPeriodLabel: (json['from_period_label'] ?? '').toString(),
      toPeriodLabel: (json['to_period_label'] ?? '').toString(),
      canApply: json['can_apply'] == true,
      sourceDocsCount: _parseInt(json['source_docs_count']) ?? 0,
      affectedAccountsCount: _parseInt(json['affected_accounts_count']) ?? 0,
      conflictsCount: _parseInt(json['conflicts_count']) ?? 0,
      conflictAccountIds: [
        for (final id in _asList(json['conflict_account_ids']))
          if (_parseInt(id) != null) _parseInt(id)!,
      ],
      backfillDocsToRemoveCount:
          _parseInt(json['backfill_docs_to_remove_count']) ?? 0,
      xlsDetailsToShiftCount: _parseInt(json['xls_details_to_shift_count']) ?? 0,
      cashierOpsCount: _parseInt(json['cashier_ops_count']) ?? 0,
      bundledTariffs: [
        for (final t in _asList(json['bundled_tariffs']))
          if (t is Map) Map<String, dynamic>.from(t),
      ],
      bundledTariffIds: [
        for (final id in _asList(json['bundled_tariff_ids']))
          if (_parseInt(id) != null) _parseInt(id)!,
      ],
      deactivateBundledTariffs: json['deactivate_bundled_tariffs'] == true,
      rebuildBackfill: json['rebuild_backfill'] != false,
      confirmToken: json['confirm_token']?.toString(),
      warnings: [
        for (final w in _asList(json['warnings']))
          if (w is Map) ReceiptWarningItem.fromJson(Map<String, dynamic>.from(w)),
      ],
    );
  }
}

/// Результат применения массового сдвига периода (`POST /org-period-shift/apply`).
class OrgPeriodShiftResult {
  final String status;
  final int organizationId;
  final int? locationId;
  final String fromPeriodDate;
  final String toPeriodDate;
  final int shiftedDocsCount;
  final int affectedAccountsCount;
  final int deletedOldBackfillCount;
  final int xlsShiftedCount;
  final List<int> deactivatedTariffIds;
  final Map<String, dynamic>? backfillRebuilt;

  const OrgPeriodShiftResult({
    required this.status,
    required this.organizationId,
    this.locationId,
    required this.fromPeriodDate,
    required this.toPeriodDate,
    this.shiftedDocsCount = 0,
    this.affectedAccountsCount = 0,
    this.deletedOldBackfillCount = 0,
    this.xlsShiftedCount = 0,
    this.deactivatedTariffIds = const [],
    this.backfillRebuilt,
  });

  factory OrgPeriodShiftResult.fromJson(Map<String, dynamic> json) {
    final rawBackfill = json['backfill_rebuilt'];
    return OrgPeriodShiftResult(
      status: (json['status'] ?? 'applied').toString(),
      organizationId: _parseInt(json['organization_id']) ?? 0,
      locationId: _parseInt(json['location_id']),
      fromPeriodDate: (json['from_period_date'] ?? '').toString(),
      toPeriodDate: (json['to_period_date'] ?? '').toString(),
      shiftedDocsCount: _parseInt(json['shifted_docs_count']) ?? 0,
      affectedAccountsCount: _parseInt(json['affected_accounts_count']) ?? 0,
      deletedOldBackfillCount:
          _parseInt(json['deleted_old_backfill_count']) ?? 0,
      xlsShiftedCount: _parseInt(json['xls_shifted_count']) ?? 0,
      deactivatedTariffIds: [
        for (final id in _asList(json['deactivated_tariff_ids']))
          if (_parseInt(id) != null) _parseInt(id)!,
      ],
      backfillRebuilt: rawBackfill is Map
          ? Map<String, dynamic>.from(rawBackfill)
          : null,
    );
  }
}
