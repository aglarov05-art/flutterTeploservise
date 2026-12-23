import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../models/cashier_detail_models.dart';
import '../../providers/connectivity_provider.dart';
import '../../repositories/offline_outbox_repository.dart';
import '../../services/cashier_service.dart';
import '../../providers/offline_edit_permission.dart';
import '../../utils/offline_write.dart';
import '../../utils/app_theme.dart';
import '../../utils/error_message_mapper.dart';
import '../../utils/money_format.dart';
import '../../utils/network_errors.dart';
import '../../utils/delivery_retry.dart';
import '../../widgets/ios_ui.dart';
import '../../widgets/operator_shortcuts.dart';
import 'cashier_payment_period.dart';
import 'cashier_preview_diff_box.dart';

enum CashierPanelMode { pay, recalc, charge, correct, undoRedo }

enum CashierPaySubMode { smart, byService, manual }

/// Панель кассовых операций с живым предпросмотром «Было → Стало».
///
/// Работает и в sticky-колонке Desktop (`>= 960px`), и внутри
/// `DraggableScrollableSheet` на Mobile (`< 960px`).
class CashierOperationPanel extends ConsumerStatefulWidget {
  final CashierDocumentDetails details;
  final CashierPanelMode initialMode;
  final CashierPaySubMode initialPaySubMode;
  final String? selectedServiceKey;
  final bool canCreate;
  final bool canUpdate;
  final bool inBottomSheet;
  final bool isDocumentDeleted;
  final bool refreshRequired;
  final VoidCallback? retryRefresh;
  final VoidCallback onOperationSuccess;
  final VoidCallback? onConflictReload;
  final void Function({String? txGroupId, int? operationId})? onOpenReceipt;

  const CashierOperationPanel({
    super.key,
    required this.details,
    this.initialMode = CashierPanelMode.pay,
    this.initialPaySubMode = CashierPaySubMode.smart,
    this.selectedServiceKey,
    required this.canCreate,
    required this.canUpdate,
    this.inBottomSheet = false,
    this.isDocumentDeleted = false,
    this.refreshRequired = false,
    this.retryRefresh,
    required this.onOperationSuccess,
    this.onConflictReload,
    this.onOpenReceipt,
  });

  @override
  ConsumerState<CashierOperationPanel> createState() =>
      _CashierOperationPanelState();
}

class _CashierOperationPanelState extends ConsumerState<CashierOperationPanel> {
  static const _uuid = Uuid();

  // Не преобразуем опечатку «1 2» в 12 рублей и не округляем введённые
  // доли копеек незаметно. Допустимы точка, запятая и пробелы по разрядам.
  static final _rubles = RegExp(
    r'^[+−-]?(?:\d+|\d{1,3}(?:[ \u00a0\u202f]\d{3})+)(?:[.,]\d{1,2})?$',
  );

  double? _cashierAmount(String input) {
    final text = input.trim();
    if (!_rubles.hasMatch(text)) return null;
    return parseMoneyInput(text.replaceAll('\u202f', ''));
  }

  static const _amountHint = 'Введите сумму в рублях и копейках, например 123,45';

  late CashierPanelMode _mode;
  late CashierPaySubMode _paySubMode;
  late String _selectedService;
  String _correctField = 'debt_end';
  String _undoRedoTarget = 'undo'; // 'undo' | 'redo'
  bool _capToDebt = false;
  DateTimeRange? _paymentPeriod;
  bool _amountFromChip = false;
  bool _autoWriteoffRounding = false;
  bool _recalcIsMinus = true;
  String _paymentMethod = 'cashier'; // 'cashier' (Касса) | 'bank' (Банк)
  DateTime _paymentDate = DateTime.now();

  final TextEditingController _smartAmountCtrl = TextEditingController();
  final TextEditingController _serviceAmountCtrl = TextEditingController();
  final TextEditingController _recalcAmountCtrl = TextEditingController();
  final TextEditingController _chargeAmountCtrl = TextEditingController();
  final TextEditingController _correctValueCtrl = TextEditingController();
  final _reversalReasonCtrl = TextEditingController();
  final TextEditingController _noteCtrl = TextEditingController();
  final Map<String, TextEditingController> _manualCtrls = {};

  OperationPreviewResult? _preview;
  bool _previewLoading = false;
  String? _previewError;
  String? _validationError;
  String? _amountFieldError;
  String? _noteFieldError;
  bool _busy = false;
  String? _busyUndoRedoAction; // 'undo' | 'redo'
  Timer? _debounce;
  CancelToken? _previewCancel;

  @override
  void initState() {
    super.initState();
    _mode = widget.initialMode;
    if (_mode != CashierPanelMode.correct && !widget.canCreate && widget.canUpdate) {
      _mode = CashierPanelMode.correct;
    }
    _paySubMode = widget.initialPaySubMode;
    _selectedService = _resolveInitialService(widget.selectedServiceKey);
    _syncManualControllers();
    _syncCorrectFieldValue();
    if (_mode == CashierPanelMode.undoRedo) {
      _schedulePreview(immediate: true);
    }
  }

  @override
  void didUpdateWidget(covariant CashierOperationPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    final docSwitched = widget.details.id != oldWidget.details.id ||
        widget.details.accountId != oldWidget.details.accountId ||
        widget.details.periodDate != oldWidget.details.periodDate;
    if (docSwitched) {
      _debounce?.cancel();
      _previewCancel?.cancel();
      _preview = null;
      _previewLoading = false;
      _previewError = _validationError = _amountFieldError = _noteFieldError = null;
      _resetPaymentOptions();
      _paymentDate = DateTime.now();
      _paymentMethod = 'cashier';
      _capToDebt = false;
      _selectedService = _resolveInitialService(widget.selectedServiceKey);
      _smartAmountCtrl.clear();
      _serviceAmountCtrl.clear();
      _chargeAmountCtrl.clear();
      _recalcAmountCtrl.clear();
      _noteCtrl.clear();
      _reversalReasonCtrl.clear();
      _syncManualControllers();
      for (final controller in _manualCtrls.values) {
        controller.clear();
      }
      _syncCorrectFieldValue();
    }
    if (widget.refreshRequired || widget.isDocumentDeleted) {
      _debounce?.cancel();
      _previewCancel?.cancel();
      _preview = null;
      _previewLoading = false;
      return;
    }
    if (_mode == CashierPanelMode.correct && !widget.canUpdate && widget.canCreate) {
      _mode = CashierPanelMode.pay;
    } else if (_mode != CashierPanelMode.correct && !widget.canCreate && widget.canUpdate) {
      _mode = CashierPanelMode.correct;
    }
    final servicesChanged =
        widget.details.services.length != oldWidget.details.services.length ||
        widget.details.services.any((s) => !_manualCtrls.containsKey(s.key));
    if (servicesChanged && !docSwitched) {
      _resetPaymentOptions();
      _syncManualControllers();
      if (!widget.details.services.any((s) => s.key == _selectedService)) {
        _selectedService = _resolveInitialService(widget.selectedServiceKey);
        _serviceAmountCtrl.clear();
        _recalcAmountCtrl.clear();
        _chargeAmountCtrl.clear();
        _syncCorrectFieldValue();
        _validationError = 'Состав услуг изменился. Проверьте выбранную услугу.';
      }
    }
    if (widget.selectedServiceKey != null &&
        widget.selectedServiceKey != oldWidget.selectedServiceKey &&
        widget.details.services.any((s) => s.key == widget.selectedServiceKey)) {
      _resetPaymentOptions();
      _selectedService = widget.selectedServiceKey!;
      if (_mode == CashierPanelMode.pay && _paySubMode == CashierPaySubMode.smart) {
        _paySubMode = CashierPaySubMode.byService;
      }
      _syncCorrectFieldValue();
      _schedulePreview(immediate: true);
      return;
    }

    // Бесшовный пересчёт превью «Было → Стало» при изменении баланса на соседней кассе.
    final balanceOrVersionChanged = oldWidget.refreshRequired || docSwitched ||
        servicesChanged ||
        widget.details.updatedAt != oldWidget.details.updatedAt ||
        (widget.details.totals.debtEnd - oldWidget.details.totals.debtEnd).abs() > 0.004 ||
        (widget.details.totals.paid - oldWidget.details.totals.paid).abs() > 0.004 ||
        (widget.details.totals.charged - oldWidget.details.totals.charged).abs() > 0.004 ||
        (widget.details.totals.recalc - oldWidget.details.totals.recalc).abs() > 0.004 ||
        widget.details.undoAvailable != oldWidget.details.undoAvailable ||
        widget.details.redoAvailable != oldWidget.details.redoAvailable;

    if (balanceOrVersionChanged && !widget.isDocumentDeleted) {
      if (_mode != CashierPanelMode.correct) {
        _syncCorrectFieldValue();
      }
      if (_buildPreviewBody() != null) {
        _schedulePreview(immediate: true);
      }
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _previewCancel?.cancel();
    _smartAmountCtrl.dispose();
    _serviceAmountCtrl.dispose();
    _recalcAmountCtrl.dispose();
    _chargeAmountCtrl.dispose();
    _correctValueCtrl.dispose();
    _noteCtrl.dispose();
    _reversalReasonCtrl.dispose();
    for (final c in _manualCtrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  String _resolveInitialService(String? preferred) {
    final svcs = widget.details.services;
    if (svcs.isEmpty) return 'maintenance';
    if (preferred != null && svcs.any((s) => s.key == preferred)) {
      return preferred;
    }
    final withDebt = svcs.where((s) => s.hasDebt);
    if (withDebt.isNotEmpty) return withDebt.first.key;
    return svcs.first.key;
  }

  void _syncManualControllers() {
    final activeKeys = widget.details.services.map((s) => s.key).toSet();
    final staleKeys = _manualCtrls.keys.where((k) => !activeKeys.contains(k)).toList();
    for (final k in staleKeys) {
      _manualCtrls.remove(k)?.dispose();
    }
    for (final s in widget.details.services) {
      _manualCtrls.putIfAbsent(s.key, TextEditingController.new);
    }
  }

  CashierServiceRow? get _currentServiceRow {
    for (final s in widget.details.services) {
      if (s.key == _selectedService) return s;
    }
    return widget.details.services.isNotEmpty ? widget.details.services.first : null;
  }

  void _syncCorrectFieldValue() {
    final row = _currentServiceRow;
    if (row == null) return;
    if (_mode == CashierPanelMode.correct) _amountFieldError = null;
    final val = switch (_correctField) {
      'debt_start' => row.debtStart,
      'charged' => row.charged,
      'paid' => row.paid,
      'recalc' => row.recalc,
      _ => row.debtEnd,
    };
    _correctValueCtrl.text = val.toStringAsFixed(2);
  }

  void _resetPaymentOptions() {
    _paymentPeriod = null;
    _amountFromChip = false;
    _autoWriteoffRounding = false;
  }

  // Только ручной выбор является заявленным периодом. В «Авто» сервер
  // рассчитывает срок на актуальном балансе, в том числе при офлайн-повторе.
  Map<String, dynamic> get _paymentOptions => {
    if (_paymentPeriod != null) ...{
      'period_from': _isoDate(_paymentPeriod!.start),
      'period_to': _isoDate(_paymentPeriod!.end),
    },
    'auto_writeoff_rounding': _autoWriteoffRounding,
  };

  void _selectPeriod(DateTimeRange? range, double? amount) {
    setState(() {
      _paymentPeriod = range;
      if (_paySubMode == CashierPaySubMode.smart &&
          amount != null &&
          (_smartAmountCtrl.text.trim().isEmpty || _amountFromChip)) {
        _smartAmountCtrl.text = amount.toStringAsFixed(2);
        _amountFromChip = true;
        _amountFieldError = null;
      }
    });
    _schedulePreview(immediate: true);
  }

  void _schedulePreview({bool immediate = false, bool togglingRounding = false}) {
    _debounce?.cancel();
    _previewCancel?.cancel();
    // Отменяем сразу, иначе ответ на старую сумму может прийти во время debounce.
    if (_mode == CashierPanelMode.pay && !togglingRounding) {
      setState(() {
        _preview = null;
        _previewError = null;
        _autoWriteoffRounding = false;
      });
    }
    if (immediate) {
      _fetchPreview();
    } else {
      _debounce = Timer(const Duration(milliseconds: 280), _fetchPreview);
    }
  }

  // Для предпросмотра и записи проверяем весь набор услуг целиком.
  ({Map<String, double> amounts, String? error}) _manualPayment() {
    final amounts = <String, double>{};
    for (final row in widget.details.services) {
      final text = _manualCtrls[row.key]?.text.trim() ?? '';
      if (text.isEmpty) continue;
      final value = _cashierAmount(text);
      if (value == null) return (amounts: amounts, error: '«${row.label}». $_amountHint');
      if (value < 0) {
        return (amounts: amounts, error: 'Отрицательные суммы в оплате запрещены');
      }
      if (value > 0) amounts[row.key] = value;
    }
    return (
      amounts: amounts,
      error: amounts.isEmpty ? 'Укажите сумму хотя бы по одной услуге' : null,
    );
  }

  Map<String, dynamic>? _buildPreviewBody() {
    switch (_mode) {
      case CashierPanelMode.pay:
        if (_paySubMode == CashierPaySubMode.smart) {
          final amt = _cashierAmount(_smartAmountCtrl.text);
          if (amt == null || amt < 0.005) return null;
          return {
            'operation': 'pay_smart',
            'amount': amt,
            'overpayment_mode': _capToDebt ? 'cap_to_debt' : 'advance',
            ..._paymentOptions,
          };
        }
        if (_paySubMode == CashierPaySubMode.byService) {
          final amt = _cashierAmount(_serviceAmountCtrl.text);
          if (amt == null || amt < 0.005) return null;
          return {
            'operation': 'pay',
            'service': _selectedService,
            'amount': amt,
            ..._paymentOptions,
          };
        }
        final manual = _manualPayment();
        if (manual.error != null) return null;
        return {'operation': 'pay', 'amounts_by_service': manual.amounts, ..._paymentOptions};

      case CashierPanelMode.recalc:
        final raw = _cashierAmount(_recalcAmountCtrl.text);
        if (raw == null || raw.abs() < 0.005) return null;
        final signed = _recalcIsMinus ? -raw.abs() : raw.abs();
        return {
          'operation': 'recalc',
          'service': _selectedService,
          'amount': signed,
        };

      case CashierPanelMode.charge:
        final amt = _cashierAmount(_chargeAmountCtrl.text);
        if (amt == null || amt < 0.005) return null;
        return {
          'operation': 'charge',
          'service': _selectedService,
          'amount': amt,
        };

      case CashierPanelMode.correct:
        final val = _cashierAmount(_correctValueCtrl.text);
        if (val == null) return null;
        return {
          'operation': 'correct',
          'service': _selectedService,
          'field': _correctField,
          'value': val,
        };

      case CashierPanelMode.undoRedo:
        if (_undoRedoTarget == 'redo' && widget.details.redoAvailable) {
          return {'operation': 'redo'};
        }
        if (_undoRedoTarget == 'undo' && widget.details.undoAvailable) {
          return {'operation': 'undo'};
        }
        if (widget.details.undoAvailable) {
          return {'operation': 'undo'};
        }
        if (widget.details.redoAvailable) {
          return {'operation': 'redo'};
        }
        return {'operation': _undoRedoTarget};
    }
  }

  Future<void> _fetchPreview() async {
    if (widget.isDocumentDeleted || widget.refreshRequired) return;
    _previewCancel?.cancel();
    final body = _buildPreviewBody();
    if (body == null) {
      if (mounted) {
        setState(() {
          _preview = null;
          _previewLoading = false;
          _previewError = null;
        });
      }
      return;
    }

    final token = CancelToken();
    _previewCancel = token;
    setState(() {
      _previewLoading = true;
      _previewError = null;
    });

    try {
      final svc = ref.read(cashierServiceProvider);
      final res = await svc.previewOperation(
        widget.details.id,
        body,
        cancelToken: token,
      );
      if (!mounted || token.isCancelled) return;
      if (_autoWriteoffRounding && res.roundingDelta == null) {
        // Баланс мог измениться между предпросмотром и включением тумблера.
        // Убираем устаревшее согласие и обновляем обычный расчёт.
        _validationError = 'Остаток изменился. Списание отключено, проверьте сумму.';
        _schedulePreview(immediate: true);
        return;
      }
      setState(() {
        _preview = res;
        _previewLoading = false;
        _previewError = null;
      });
    } catch (e) {
      if (!mounted || token.isCancelled) return;
      setState(() {
        _previewLoading = false;
        _previewError = isNetworkError(e)
            ? 'Офлайн-режим: предпросмотр недоступен, платёж попадёт в очередь отправки'
            : ErrorMessageMapper.map(e);
      });
    }
  }

  String _isoDate(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  Future<void> _pickPaymentDate() async {
    final first = DateTime(2000);
    final last = DateTime.now().add(const Duration(days: 365));
    var initial = _paymentDate;
    if (initial.isBefore(first)) initial = first;
    if (initial.isAfter(last)) initial = last;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: first,
      lastDate: last,
    );
    if (picked != null && mounted) {
      setState(() => _paymentDate = picked);
    }
  }

  /// Выполняет выбранную операцию с защитой от двойного клика, синхронной
  /// валидацией и честным офлайн-фолбэком в `offline_outbox`.
  Future<void> _submit({String? overrideUndoRedo}) async {
    if (_busy || widget.refreshRequired || widget.isDocumentDeleted) return;
    if (_mode == CashierPanelMode.correct ? !widget.canUpdate : !widget.canCreate) return;
    _debounce?.cancel();
    _previewCancel?.cancel();
    setState(() {
      _previewLoading = false;
      _validationError = null;
      _amountFieldError = null;
      _noteFieldError = null;
    });

    final svc = ref.read(cashierServiceProvider);
    final docId = widget.details.id;
    final txId = _uuid.v4();
    final createdAtUtc = DateTime.now().toUtc();
    final note = _noteCtrl.text.trim();
    final payDateIso = _isoDate(_paymentDate);

    // ── Валидация с привязкой errorText к конкретному полю ──
    if (_mode == CashierPanelMode.correct) {
      String? valErr;
      String? noteErr;
      if (_cashierAmount(_correctValueCtrl.text) == null) {
        valErr = _correctValueCtrl.text.trim().isEmpty
            ? 'Введите корректное числовое значение' : _amountHint;
      }
      if (note.length < 3) {
        noteErr = 'Укажите причину корректировки (минимум 3 символа)';
      }
      if (valErr != null || noteErr != null) {
        setState(() {
          _amountFieldError = valErr;
          _noteFieldError = noteErr;
        });
        return;
      }
    }

    if (widget.isDocumentDeleted) {
      setState(() {
        _validationError = 'Документ удалён на другом устройстве — кассовые операции заблокированы';
      });
      return;
    }

    final ifUnmodifiedSince = widget.details.updatedAt;
    setState(() {
      _busy = true;
      _busyUndoRedoAction = _mode == CashierPanelMode.undoRedo
          ? (overrideUndoRedo ?? (widget.details.undoAvailable ? 'undo' : 'redo'))
          : null;
    });
    try {
      String successMsg = 'Операция выполнена';
      String? receiptTxGroupId;

      if (_mode == CashierPanelMode.pay) {
        if (_paySubMode == CashierPaySubMode.smart) {
          final amt = _cashierAmount(_smartAmountCtrl.text);
          if (amt == null || amt < 0.005) {
            setState(() {
              _amountFieldError = amt == null && _smartAmountCtrl.text.trim().isNotEmpty
                  ? _amountHint : 'Введите сумму оплаты больше 0';
              _busy = false;
            });
            return;
          }
          final methodLabel = _paymentMethod == 'bank' ? 'Банк' : 'Касса';
          final payload = <String, dynamic>{
            'total_amount': amt,
            'overpayment_mode': _capToDebt ? 'cap_to_debt' : 'advance',
            'payment_date': payDateIso,
            'payment_method': _paymentMethod,
            ..._paymentOptions,
            if (note.isNotEmpty) 'note': note,
            'client_tx_id': txId,
            'client_created_at': createdAtUtc.toIso8601String(),
          };
          final res = await _executeOrEnqueue(
            endpoint: '/payment-documents/$docId/pay-auto',
            opType: OutboxOperationType.cashierPayAuto,
            title: 'Оплата ($methodLabel) · ${formatLegacyCompactRub(amt)} · л/с ${widget.details.accountNumber ?? docId}',
            amount: amt,
            payload: payload,
            onlineCall: () => svc.payAuto(
              docId,
              payload,
              ifUnmodifiedSince: ifUnmodifiedSince,
            ),
          );
          receiptTxGroupId = res?['tx_group_id']?.toString();
          final paid = (res?['total_paid'] as num?)?.toDouble() ?? amt;
          final excess = (res?['capped_excess'] as num?)?.toDouble() ?? 0;
          successMsg = res == null
              ? 'Оплата ${formatRubForUi(amt)} ($methodLabel) ожидает подтверждения сервера'
              : 'Оплата ${formatRubForUi(paid)} ($methodLabel) принята'
                  '${excess > 0 ? ". Не зачислено сверх долга ${formatRubForUi(excess)}" : ""}';
          _smartAmountCtrl.clear();
        } else if (_paySubMode == CashierPaySubMode.byService) {
          final amt = _cashierAmount(_serviceAmountCtrl.text);
          if (amt == null || amt < 0.005) {
            setState(() {
              _amountFieldError = amt == null && _serviceAmountCtrl.text.trim().isNotEmpty
                  ? _amountHint : 'Введите сумму оплаты по услуге больше 0';
              _busy = false;
            });
            return;
          }
          final methodLabel = _paymentMethod == 'bank' ? 'Банк' : 'Касса';
          final svcLabel = _currentServiceRow?.label ?? _selectedService;
          final payload = <String, dynamic>{
            'paid_$_selectedService': amt,
            'payment_date': payDateIso,
            'payment_method': _paymentMethod,
            ..._paymentOptions,
            if (note.isNotEmpty) 'note': note,
            'client_tx_id': txId,
            'client_created_at': createdAtUtc.toIso8601String(),
          };
          final res = await _executeOrEnqueue(
            endpoint: '/payment-documents/$docId/pay',
            opType: OutboxOperationType.cashierPayment,
            title: 'Оплата ($svcLabel · $methodLabel) · ${formatLegacyCompactRub(amt)} · л/с ${widget.details.accountNumber ?? docId}',
            amount: amt,
            payload: payload,
            onlineCall: () => svc.pay(
              docId,
              payload,
              ifUnmodifiedSince: ifUnmodifiedSince,
            ),
          );
          receiptTxGroupId = res?['tx_group_id']?.toString();
          successMsg = res == null
              ? 'Оплата ${formatRubForUi(amt)} ($methodLabel) ожидает подтверждения сервера'
              : 'Оплата по услуге «$svcLabel» ($methodLabel) принята';
          _serviceAmountCtrl.clear();
        } else {
          final methodLabel = _paymentMethod == 'bank' ? 'Банк' : 'Касса';
          final payload = <String, dynamic>{
            'payment_date': payDateIso,
            'payment_method': _paymentMethod,
            ..._paymentOptions,
            if (note.isNotEmpty) 'note': note,
            'client_tx_id': txId,
            'client_created_at': createdAtUtc.toIso8601String(),
          };
          final manual = _manualPayment();
          if (manual.error != null) {
            setState(() => _amountFieldError = manual.error);
            return;
          }
          var kopecks = 0;
          for (final entry in manual.amounts.entries) {
            payload['paid_${entry.key}'] = entry.value;
            kopecks += (entry.value * 100).round();
          }
          final total = kopecks / 100;
          final res = await _executeOrEnqueue(
            endpoint: '/payment-documents/$docId/pay',
            opType: OutboxOperationType.cashierPayment,
            title: 'Оплата (вручную · $methodLabel) · ${formatLegacyCompactRub(total)} · л/с ${widget.details.accountNumber ?? docId}',
            amount: total,
            payload: payload,
            onlineCall: () => svc.pay(
              docId,
              payload,
              ifUnmodifiedSince: ifUnmodifiedSince,
            ),
          );
          receiptTxGroupId = res?['tx_group_id']?.toString();
          successMsg = res == null
              ? 'Оплата ${formatRubForUi(total)} ($methodLabel) ожидает подтверждения сервера'
              : 'Оплата ${formatRubForUi(total)} ($methodLabel) принята';
          for (final c in _manualCtrls.values) {
            c.clear();
          }
        }
      } else if (_mode == CashierPanelMode.recalc) {
        final raw = _cashierAmount(_recalcAmountCtrl.text);
        if (raw == null || raw.abs() < 0.005) {
          setState(() {
            _amountFieldError = raw == null && _recalcAmountCtrl.text.trim().isNotEmpty
                  ? _amountHint : 'Сумма перерасчёта должна отличаться от 0';
            _busy = false;
          });
          return;
        }
        final signed = _recalcIsMinus ? -raw.abs() : raw.abs();
        final svcLabel = _currentServiceRow?.label ?? _selectedService;
        final payload = <String, dynamic>{
          'service': _selectedService,
          'amount': signed,
          'payment_date': payDateIso,
          if (note.isNotEmpty) 'note': note,
          'client_tx_id': txId,
          'client_created_at': createdAtUtc.toIso8601String(),
        };
        final res = await _executeOrEnqueue(
          endpoint: '/payment-documents/$docId/recalc',
          opType: OutboxOperationType.cashierRecalc,
          title: 'Перерасчёт ($svcLabel) · ${formatRubForUi(signed, showSign: true)}',
          amount: signed,
          payload: payload,
          onlineCall: () => svc.recalc(
            docId,
            payload,
            ifUnmodifiedSince: ifUnmodifiedSince,
          ),
        );
        successMsg = res == null
            ? 'Перерасчёт сохранён в офлайн-очередь'
            : 'Перерасчёт по «$svcLabel» выполнен';
        _recalcAmountCtrl.clear();
      } else if (_mode == CashierPanelMode.charge) {
        final amt = _cashierAmount(_chargeAmountCtrl.text);
        if (amt == null || amt < 0.005) {
          setState(() {
            _amountFieldError = amt == null && _chargeAmountCtrl.text.trim().isNotEmpty
                  ? _amountHint : 'Сумма начисления должна быть больше 0';
            _busy = false;
          });
          return;
        }
        final svcLabel = _currentServiceRow?.label ?? _selectedService;
        final payload = <String, dynamic>{
          'service': _selectedService,
          'amount': amt,
          'payment_date': payDateIso,
          if (note.isNotEmpty) 'note': note,
          'client_tx_id': txId,
          'client_created_at': createdAtUtc.toIso8601String(),
        };
        final res = await _executeOrEnqueue(
          endpoint: '/payment-documents/$docId/charge',
          opType: OutboxOperationType.cashierCharge,
          title: 'Начисление ($svcLabel) · +${formatRubForUi(amt)}',
          amount: amt,
          payload: payload,
          onlineCall: () => svc.charge(
            docId,
            payload,
            ifUnmodifiedSince: ifUnmodifiedSince,
          ),
        );
        successMsg = res == null
            ? 'Начисление ожидает подтверждения сервера'
            : 'Начисление по «$svcLabel» выполнено';
        _chargeAmountCtrl.clear();
      } else if (_mode == CashierPanelMode.correct) {
        final val = _cashierAmount(_correctValueCtrl.text)!;
        final svcLabel = _currentServiceRow?.label ?? _selectedService;
        final payload = <String, dynamic>{
          'service': _selectedService,
          'field': _correctField,
          'value': val,
          'payment_date': payDateIso,
          'note': note,
          'client_tx_id': txId,
          'client_created_at': createdAtUtc.toIso8601String(),
        };
        final res = await _executeOrEnqueue(
          endpoint: '/payment-documents/$docId/correct',
          opType: OutboxOperationType.cashierCorrection,
          title: 'Корректировка ($svcLabel) · ${formatRubForUi(val)}',
          amount: val,
          payload: payload,
          onlineCall: () => svc.correct(
            docId,
            payload,
            ifUnmodifiedSince: ifUnmodifiedSince,
          ),
        );
        successMsg = res == null
            ? 'Корректировка ожидает подтверждения сервера'
            : 'Корректировка применена';
      } else if (_mode == CashierPanelMode.undoRedo) {
        final action = overrideUndoRedo ??
            (widget.details.undoAvailable ? 'undo' : 'redo');
        final reason = _reversalReasonCtrl.text.trim();
        if (action == 'undo') {
          await svc.undo(docId, ifUnmodifiedSince: ifUnmodifiedSince, reason: reason);
          successMsg = 'Последняя операция отменена';
        } else {
          await svc.redo(docId, ifUnmodifiedSince: ifUnmodifiedSince, reason: reason);
          successMsg = 'Отменённая операция восстановлена';
        }
      }

      if (!mounted) return;
      _noteCtrl.clear();
      _reversalReasonCtrl.clear();
      setState(() {
        _resetPaymentOptions();
        _preview = null;
        _previewError = null;
      });
      widget.onOperationSuccess();
      if (widget.inBottomSheet && Navigator.of(context).canPop()) {
        Navigator.of(context).pop();
      }

      final messenger = ScaffoldMessenger.maybeOf(context);
      messenger?.showSnackBar(
        SnackBar(
          content: Text(successMsg),
          backgroundColor: AppTheme.green(context),
          action: (receiptTxGroupId != null && widget.onOpenReceipt != null)
              ? SnackBarAction(
                  label: 'Чек',
                  textColor: Colors.white,
                  onPressed: () =>
                      widget.onOpenReceipt!(txGroupId: receiptTxGroupId),
                )
              : null,
        ),
      );
    } on DioException catch (e) {
      if (!mounted) return;
      if (e.response?.statusCode == 409) {
        setState(() {
          _autoWriteoffRounding = false;
          _preview = null;
          _previewError = null;
          _validationError =
              'Документ только что изменил другой кассир. Обновляем баланс. '
              'Проверьте предпросмотр «Было → Стало» и подтвердите операцию повторно.';
        });
        (widget.onConflictReload ?? widget.onOperationSuccess)();
      } else {
        setState(() => _validationError = ErrorMessageMapper.map(e));
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _validationError = ErrorMessageMapper.map(e));
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _busyUndoRedoAction = null;
        });
      }
    }
  }

  /// Перед отправкой фиксирует платёж и его исходный ключ в одной транзакции.
  /// Возвращает ответ сервера, или `null` если операция ушла в офлайн-очередь.
  Future<Map<String, dynamic>?> _executeOrEnqueue({
    required String endpoint,
    required String opType,
    required String title,
    required double amount,
    required Map<String, dynamic> payload,
    required Future<Map<String, dynamic>> Function() onlineCall,
  }) async {
    final scope = ref.read(outboxActorScopeProvider);
    final details = widget.details;
    final online = !ref.read(isOfflineProvider);
    if (!ref.read(canEditOfflineProvider) || scope.userId <= 0 || scope.organizationId <= 0) {
      if (!online) throw const OfflineWriteNotPermitted();
      return onlineCall();
    }
    final repo = ref.read(offlineOutboxRepositoryProvider);
    final command = await repo.transaction(() async {
      final item = await repo.enqueue(
        organizationId: scope.organizationId,
        userId: scope.userId,
        idempotencyKey: payload['client_tx_id']?.toString(),
        operationType: opType,
        title: title,
        endpoint: endpoint,
        payload: {
          ...payload,
          '_cashier_version': ?details.updatedAt,
          '_cashier_base': {
            'debt_end': details.totals.debtEnd,
            'paid': details.totals.paid,
            'charged': details.totals.charged,
            'recalc': details.totals.recalc,
          },
        },
        docId: details.id,
        amount: amount,
        accountNumber: details.accountNumber,
      );
      if (!online || await repo.isBlocked(item) || !await repo.claim(item.id)) return null;
      return item;
    });
    if (command == null) return null;
    if (!mounted || repo != ref.read(offlineOutboxRepositoryProvider) ||
        ref.read(outboxActorScopeProvider).userId != scope.userId ||
        ref.read(outboxActorScopeProvider).organizationId != scope.organizationId) {
      await repo.markPendingRetry(command.id, retryCount: 0);
      return null;
    }
    try {
      // Only a confirmed server response can be used to print a receipt.
      final response = await asOfflineReplay(onlineCall);
      await repo.transaction(() async {
        final version = response['updated_at']?.toString();
        if (version != null && details.updatedAt != null) {
          await repo.rebaseCashier(command, details.updatedAt!, version);
        }
        await repo.markSynced(command.id);
      });
      return response;
    } catch (error) {
      final status = error is DioException ? error.response?.statusCode : null;
      if (isNetworkError(error) || status == null || status >= 500 ||
          status == 408 || status == 429 || retryAfter(error) != null) {
        await repo.markPendingRetry(command.id, retryCount: 0,
            lastErrorRu: 'Платёжная операция ожидает подтверждения сервера',
            nextRetryAt: DateTime.now().toUtc().add(retryAfter(error) ?? retryPause(2)));
        return null;
      }
      // A definitive refusal must not be sent later after the cashier
      // has reviewed the new balance and submitted a different command.
      await repo.discardRefused(command);
      rethrow;
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);
    final isOffline = ref.watch(isOfflineProvider);
    // Ошибки полей исчезают при правке соответствующего поля. Сообщения о
    // конфликте, сбое сети или записи остаются до следующей попытки.
    final visibleError = _validationError ?? _amountFieldError ?? _noteFieldError;

    if (!widget.canCreate && !widget.canUpdate) {
      return IosGlassCard(
        key: const Key('cashier_readonly_panel'),
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Icon(Icons.lock_outline_rounded, color: cs.onSurface.withAlpha(140)),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Режим просмотра: у вашей роли нет прав на проведение кассовых операций.',
                style: TextStyle(fontSize: 13, color: cs.onSurface.withAlpha(180)),
              ),
            ),
          ],
        ),
      );
    }

    final availableModes = <(CashierPanelMode, String, IconData)>[
      if (widget.canCreate) (CashierPanelMode.pay, 'Оплата', Icons.payments_rounded),
      if (widget.canCreate) (CashierPanelMode.recalc, 'Перерасчёт', Icons.tune_rounded),
      if (widget.canCreate) (CashierPanelMode.charge, 'Начисление', Icons.add_chart_rounded),
      if (widget.canUpdate) (CashierPanelMode.correct, 'Корректировка', Icons.edit_note_rounded),
      if (widget.canCreate) (CashierPanelMode.undoRedo, 'Отмена / Повтор', Icons.history_rounded),
    ];

    final VoidCallback? submit = _mode == CashierPanelMode.undoRedo ||
            _busy || widget.isDocumentDeleted || widget.refreshRequired ||
            (_preview != null && !_preview!.canApply)
        ? null
        : () => _submit();
    final panel = IosGlassCard(
      key: const Key('cashier_operation_panel'),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.refreshRequired && !widget.isDocumentDeleted)
            if (widget.retryRefresh != null)
              TextButton.icon(
                onPressed: widget.retryRefresh,
                icon: const Icon(Icons.refresh),
                label: const Text('Документ изменился. Повторить загрузку'),
              )
            else
              const LinearProgressIndicator(key: Key('cashier_refreshing')),
          if (widget.isDocumentDeleted) ...[
            Container(
              key: const Key('cashier_doc_deleted_banner'),
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: red.withAlpha(26),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: red.withAlpha(140)),
              ),
              child: Row(
                children: [
                  Icon(Icons.delete_forever_rounded, size: 18, color: red),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Документ удалён на другом устройстве — кассовые операции заблокированы.',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: red,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          Row(
            children: [
              IosSquircleIcon(
                icon: Icons.point_of_sale_rounded,
                color: accent,
                size: 30,
              ),
              const SizedBox(width: 10),
              const Expanded(
                child: Text(
                  'Действия кассира',
                  style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700),
                ),
              ),
              if (widget.onOpenReceipt != null)
                TextButton.icon(
                  key: const Key('cashier_panel_receipt_btn'),
                  onPressed: (_busy || widget.isDocumentDeleted || widget.refreshRequired)
                      ? null
                      : () => widget.onOpenReceipt!(),
                  icon: const Icon(Icons.receipt_rounded, size: 17),
                  label: const Text('Чек'),
                ),
            ],
          ),
          const SizedBox(height: 10),

          // Переключатель режима операции: Wrap вместо горизонтального скролла —
          // все 5 кнопок сразу видны и кликабельны в правой колонке 440px на Desktop/Web.
          Wrap(
            key: const Key('cashier_mode_selector'),
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final (m, lbl, ic) in availableModes)
                ChoiceChip(
                  key: Key('cashier_mode_${m.name}'),
                  selected: _mode == m,
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  avatar: Icon(ic, size: 15),
                  label: Text(lbl, style: const TextStyle(fontSize: 12)),
                  onSelected: (_busy || widget.isDocumentDeleted)
                      ? null
                      : (_) {
                          setState(() {
                            if (_mode != m) _resetPaymentOptions();
                            if (_mode != m) _reversalReasonCtrl.clear();
                            _mode = m;
                            _validationError = null;
                            _amountFieldError = null;
                            _noteFieldError = null;
                            _preview = null;
                            _previewError = null;
                            if (m == CashierPanelMode.correct) {
                              _syncCorrectFieldValue();
                            }
                          });
                          _schedulePreview(immediate: true);
                        },
                ),
            ],
          ),
          const SizedBox(height: 12),

          // Тело выбранной операции
          if (_mode == CashierPanelMode.pay) _buildPayForm(context, accent, green, orange, isOffline),
          if (_mode == CashierPanelMode.recalc) _buildRecalcForm(context, green, orange),
          if (_mode == CashierPanelMode.charge) _buildChargeForm(context),
          if (_mode == CashierPanelMode.correct) _buildCorrectForm(context, orange),
          if (_mode == CashierPanelMode.undoRedo) _buildUndoRedoForm(context, orange, accent, isOffline),

          // Общие поля (примечание + дата платежа/операции) кроме Undo/Redo
          if (_mode != CashierPanelMode.undoRedo) ...[
            const SizedBox(height: 10),
            TextField(
              key: const Key('cashier_note_field'),
              controller: _noteCtrl,
              enabled: !_busy,
              onChanged: (_) {
                if (_noteFieldError != null) {
                  setState(() => _noteFieldError = null);
                }
              },
              decoration: InputDecoration(
                labelText: _mode == CashierPanelMode.correct
                    ? 'Причина корректировки (обязательно, ≥ 3 симв.)'
                    : 'Примечание (необязательно)',
                errorText: _noteFieldError,
                isDense: true,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
            const SizedBox(height: 8),
            InkWell(
              key: const Key('cashier_operation_date_btn'),
              onTap: _busy ? null : _pickPaymentDate,
              borderRadius: BorderRadius.circular(12),
              child: InputDecorator(
                decoration: InputDecoration(
                  labelText: _mode == CashierPanelMode.pay
                      ? 'Дата платежа'
                      : 'Дата операции',
                  prefixIcon: const Icon(Icons.calendar_today_rounded, size: 16),
                  isDense: true,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
                child: Text(
                  formatDateRu(_isoDate(_paymentDate)),
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
              ),
            ),
          ],

          // Живой предпросмотр «Было → Стало»
          const SizedBox(height: 12),
          CashierPreviewDiffBox(
            preview: _preview,
            loading: _previewLoading,
            error: _previewError,
          ),

          // Inline-ошибка валидации
          if (visibleError != null) ...[
            const SizedBox(height: 8),
            Container(
              key: const Key('cashier_validation_error'),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: red.withAlpha(22),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: red.withAlpha(110)),
              ),
              child: Text(
                visibleError,
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: red),
              ),
            ),
          ],

          // Кнопка отправки (кроме Undo/Redo — там 2 отдельные кнопки)
          if (_mode != CashierPanelMode.undoRedo) ...[
            const SizedBox(height: 12),
            FilledButton.icon(
              key: const Key('cashier_sheet_submit_btn'),
              onPressed: submit,
              style: FilledButton.styleFrom(
                backgroundColor: _mode == CashierPanelMode.pay
                    ? green
                    : (_mode == CashierPanelMode.correct ? orange : accent),
                padding: const EdgeInsets.symmetric(vertical: 13),
              ),
              icon: _busy
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : Icon(_submitIcon(), size: 18),
              label: Text(
                _submitLabel(),
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ],
      ),
    );
    return SubmitShortcut(onSubmit: submit, child: panel);
  }

  ButtonStyle _segmentStyle(BuildContext context) => SegmentedButton.styleFrom(
        selectedBackgroundColor: Theme.of(context).colorScheme.secondary,
        selectedForegroundColor: Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
      );

  Widget _buildPayForm(
    BuildContext context,
    Color accent,
    Color green,
    Color orange,
    bool isOffline,
  ) {
    final debt = widget.details.totals.debtEnd;
    final charged = widget.details.totals.charged;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SegmentedButton<CashierPaySubMode>(
          style: _segmentStyle(context),
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(
              value: CashierPaySubMode.smart,
              label: Text('Одной суммой', textAlign: TextAlign.center, style: TextStyle(fontSize: 12)),
            ),
            ButtonSegment(
              value: CashierPaySubMode.byService,
              label: Text('По услуге', textAlign: TextAlign.center, style: TextStyle(fontSize: 12)),
            ),
            ButtonSegment(
              value: CashierPaySubMode.manual,
              label: Text('Вручную', style: TextStyle(fontSize: 12)),
            ),
          ],
          selected: {_paySubMode},
          onSelectionChanged: _busy
              ? null
              : (s) {
                  setState(() {
                    if (_paySubMode != s.first) _resetPaymentOptions();
                    _paySubMode = s.first;
                    _validationError = null;
                    _amountFieldError = null;
                    _preview = null;
                  });
                  _schedulePreview(immediate: true);
                },
        ),
        const SizedBox(height: 10),
        // Способ оплаты: Касса / Банк (iOS 26 Segmented Control)
        Row(
          key: const Key('cashier_payment_method_selector'),
          children: [
            Text(
              'Способ оплаты:',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: Theme.of(context).colorScheme.onSurface.withAlpha(165),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: IgnorePointer(
                ignoring: _busy,
                child: IosSegmentedControl<String>(
                  segments: const {
                    'cashier': 'Касса',
                    'bank': 'Банк',
                  },
                  selected: _paymentMethod,
                  onChanged: (v) => setState(() => _paymentMethod = v),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (_paySubMode == CashierPaySubMode.smart) ...[
          if (isOffline)
            Container(
              key: const Key('cashier_smart_offline_banner'),
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.all(9),
              decoration: BoxDecoration(
                color: orange.withAlpha(24),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: orange.withAlpha(110)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.cloud_off_rounded, size: 15, color: orange),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      'Офлайн-режим: предпросмотр распределения «Одной суммой» недоступен. Платёж будет сохранён в очередь отправки.',
                      style: TextStyle(fontSize: 11.5, color: orange, fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ),
          TextField(
            key: const Key('cashier_smart_amount_field'),
            controller: _smartAmountCtrl,
            enabled: !_busy,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: 'Сумма оплаты (₽)',
              hintText: formatMoneyNumberForUi(debt > 0 ? debt : 0),
              suffixText: '₽',
              errorText: _amountFieldError,
              isDense: true,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
            ),
            onChanged: (_) {
              _amountFromChip = false;
              if (_amountFieldError != null) {
                setState(() => _amountFieldError = null);
              }
              _schedulePreview();
            },
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              if (debt >= 0.005)
                ActionChip(
                  label: Text('Весь долг (${formatRubForUi(debt)})', style: const TextStyle(fontSize: 11.5)),
                  visualDensity: VisualDensity.compact,
                  onPressed: _busy
                      ? null
                      : () {
                          _smartAmountCtrl.text = debt.toStringAsFixed(2);
                          _amountFieldError = null;
                          _amountFromChip = false;
                          _schedulePreview(immediate: true);
                        },
                ),
              if (charged >= 0.005)
                ActionChip(
                  label: Text('Начислено (${formatRubForUi(charged)})', style: const TextStyle(fontSize: 11.5)),
                  visualDensity: VisualDensity.compact,
                  onPressed: _busy
                      ? null
                      : () {
                          _smartAmountCtrl.text = charged.toStringAsFixed(2);
                          _amountFieldError = null;
                          _amountFromChip = false;
                          _schedulePreview(immediate: true);
                        },
                ),
            ],
          ),
          const SizedBox(height: 4),
          SwitchListTile.adaptive(
            key: const Key('cashier_cap_to_debt_switch'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('Ограничить суммой долга', style: TextStyle(fontSize: 12.5)),
            subtitle: Text(
              _capToDebt
                  ? 'Излишек сверх долга не будет зачислен'
                  : 'Остаток сверх долга пойдёт в аванс на следующий месяц',
              style: const TextStyle(fontSize: 11),
            ),
            value: _capToDebt,
            onChanged: _busy
                ? null
                : (v) {
                    setState(() => _capToDebt = v);
                    _schedulePreview(immediate: true);
                  },
          ),
        ] else if (_paySubMode == CashierPaySubMode.byService) ...[
          _serviceDropdown(),
          const SizedBox(height: 8),
          TextField(
            key: const Key('cashier_service_amount_field'),
            controller: _serviceAmountCtrl,
            enabled: !_busy,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: 'Сумма оплаты по услуге',
              suffixText: '₽',
              errorText: _amountFieldError,
              isDense: true,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
            ),
            onChanged: (_) {
              if (_amountFieldError != null) {
                setState(() => _amountFieldError = null);
              }
              _schedulePreview();
            },
          ),
          if (_currentServiceRow != null && _currentServiceRow!.hasDebt) ...[
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerLeft,
              child: ActionChip(
                label: Text(
                  'Закрыть долг по услуге (${formatRubForUi(_currentServiceRow!.debtEnd)})',
                  style: const TextStyle(fontSize: 11.5),
                ),
                visualDensity: VisualDensity.compact,
                onPressed: _busy
                    ? null
                    : () {
                        _serviceAmountCtrl.text =
                            _currentServiceRow!.debtEnd.toStringAsFixed(2);
                          _amountFieldError = null;
                        _schedulePreview(immediate: true);
                      },
              ),
            ),
          ],
        ] else ...[
          for (final s in widget.details.services)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  Expanded(
                    flex: 5,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(s.label, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                        Text(
                          s.isOverpaid
                              ? 'Аванс ${formatRubForUi(s.debtEnd.abs())}'
                              : 'Долг ${formatRubForUi(s.debtEnd)}',
                          style: TextStyle(
                            fontSize: 11,
                            color: s.hasDebt ? AppTheme.red(context) : green,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 4,
                    child: TextField(
                      controller: _manualCtrls[s.key],
                      enabled: !_busy,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: InputDecoration(
                        hintText: '0.00',
                        suffixText: '₽',
                        isDense: true,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      onChanged: (_) {
                        if (_amountFieldError != null) {
                          setState(() => _amountFieldError = null);
                        }
                        _schedulePreview();
                      },
                    ),
                  ),
                ],
              ),
            ),
        ],
        const SizedBox(height: 6),
        CashierPaymentPeriod(
          key: ValueKey(widget.details.id),
          details: widget.details,
          preview: _preview,
          smart: _paySubMode == CashierPaySubMode.smart,
          enabled: !_busy && !widget.isDocumentDeleted,
          selection: _paymentPeriod,
          onSelect: _selectPeriod,
          writeoff: _autoWriteoffRounding,
          onWriteoff: (value) {
            setState(() => _autoWriteoffRounding = value);
            _schedulePreview(immediate: true, togglingRounding: true);
          },
        ),
      ],
    );
  }

  Widget _buildRecalcForm(BuildContext context, Color green, Color orange) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _serviceDropdown(),
        const SizedBox(height: 8),
        SegmentedButton<bool>(
          style: _segmentStyle(context),
          segments: const [
            ButtonSegment(value: true, label: Text('− Списание', style: TextStyle(fontSize: 12))),
            ButtonSegment(value: false, label: Text('+ Доначисление', style: TextStyle(fontSize: 12))),
          ],
          selected: {_recalcIsMinus},
          onSelectionChanged: _busy
              ? null
              : (s) {
                  setState(() => _recalcIsMinus = s.first);
                  _schedulePreview(immediate: true);
                },
        ),
        const SizedBox(height: 8),
        TextField(
          key: const Key('cashier_recalc_amount_field'),
          controller: _recalcAmountCtrl,
          enabled: !_busy,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(
            labelText: _recalcIsMinus ? 'Сумма списания (₽)' : 'Сумма доначисления (₽)',
            prefixText: _recalcIsMinus ? '− ' : '+ ',
            suffixText: '₽',
            errorText: _amountFieldError,
            isDense: true,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
          onChanged: (_) {
            if (_amountFieldError != null) {
              setState(() => _amountFieldError = null);
            }
            _schedulePreview();
          },
        ),
      ],
    );
  }

  Widget _buildChargeForm(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _serviceDropdown(),
        const SizedBox(height: 8),
        TextField(
          key: const Key('cashier_charge_amount_field'),
          controller: _chargeAmountCtrl,
          enabled: !_busy,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(
            labelText: 'Сумма дополнительного начисления (> 0)',
            suffixText: '₽',
            errorText: _amountFieldError,
            isDense: true,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
          onChanged: (_) {
            if (_amountFieldError != null) {
              setState(() => _amountFieldError = null);
            }
            _schedulePreview();
          },
        ),
      ],
    );
  }

  Widget _buildCorrectForm(BuildContext context, Color orange) {
    const fieldOptions = [
      ('debt_start', 'Долг на начало'),
      ('charged', 'Начислено'),
      ('paid', 'Оплачено'),
      ('recalc', 'Перерасчёт'),
      ('debt_end', 'Долг на конец (прямая правка)'),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _serviceDropdown(onChanged: _syncCorrectFieldValue),
        const SizedBox(height: 8),
        DropdownButtonFormField<String>(
          key: ValueKey('cashier_correct_field_dropdown_$_correctField'),
          initialValue: _correctField,
          isExpanded: true,
          decoration: InputDecoration(
            labelText: 'Корректируемое поле',
            isDense: true,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
          items: [
            for (final (k, lbl) in fieldOptions)
              DropdownMenuItem(value: k, child: Text(lbl, style: const TextStyle(fontSize: 13))),
          ],
          onChanged: _busy
              ? null
              : (v) {
                  if (v == null) return;
                  setState(() => _correctField = v);
                  _syncCorrectFieldValue();
                  _schedulePreview(immediate: true);
                },
        ),
        const SizedBox(height: 8),
        TextField(
          key: const Key('cashier_correct_value_field'),
          controller: _correctValueCtrl,
          enabled: !_busy,
          keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
          decoration: InputDecoration(
            labelText: 'Новое значение поля (₽)',
            suffixText: '₽',
            errorText: _amountFieldError,
            isDense: true,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
          onChanged: (_) {
            if (_amountFieldError != null) {
              setState(() => _amountFieldError = null);
            }
            _schedulePreview();
          },
        ),
      ],
    );
  }

  Widget _buildUndoRedoForm(
    BuildContext context,
    Color orange,
    Color accent,
    bool isOffline,
  ) {
    final canUndo = widget.details.undoAvailable && !isOffline && !widget.isDocumentDeleted && !widget.refreshRequired;
    final canRedo = widget.details.redoAvailable && !isOffline && !widget.isDocumentDeleted && !widget.refreshRequired;
    final activeTarget =
        (_undoRedoTarget == 'redo' && widget.details.redoAvailable) ||
                !widget.details.undoAvailable && widget.details.redoAvailable
            ? 'redo'
            : 'undo';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (isOffline)
          Container(
            padding: const EdgeInsets.all(10),
            margin: const EdgeInsets.only(bottom: 8),
            decoration: BoxDecoration(
              color: orange.withAlpha(24),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              'Отмена и восстановление серверных операций доступны только при наличии связи.',
              style: TextStyle(fontSize: 12, color: orange, fontWeight: FontWeight.w600),
            ),
          ),
        SegmentedButton<String>(
          key: const Key('cashier_undo_redo_target_toggle'),
          style: _segmentStyle(context),
          segments: const [
            ButtonSegment(value: 'undo', label: Text('Предпросмотр Undo', style: TextStyle(fontSize: 11.5))),
            ButtonSegment(value: 'redo', label: Text('Предпросмотр Redo', style: TextStyle(fontSize: 11.5))),
          ],
          selected: {activeTarget},
          onSelectionChanged: _busy
              ? null
              : (s) {
                  setState(() {
                    _undoRedoTarget = s.first;
                    _preview = null;
                    _previewError = null;
                  });
                  _schedulePreview(immediate: true);
                },
        ),
        const SizedBox(height: 8),
        if (widget.details.lastUndoableSummary != null)
          Text(
            'Последняя активная: ${widget.details.lastUndoableSummary!.typeLabel} · '
            '${formatRubForUi(widget.details.lastUndoableSummary!.totalAmount)}'
            '${widget.details.lastUndoableSummary!.servicesCount > 1 ? ' (${pluralRu(widget.details.lastUndoableSummary!.servicesCount, 'услуга', 'услуги', 'услуг')})' : ''}',
            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
          ),
        if (widget.details.lastRedoableSummary != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              'Доступно восстановление: ${widget.details.lastRedoableSummary!.typeLabel} · '
              '${formatRubForUi(widget.details.lastRedoableSummary!.totalAmount)}'
              '${widget.details.lastRedoableSummary!.servicesCount > 1 ? ' (${pluralRu(widget.details.lastRedoableSummary!.servicesCount, 'услуга', 'услуги', 'услуг')})' : ''}',
              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: accent),
            ),
          ),
        const SizedBox(height: 10),
        TextField(
          key: const Key('cashier_reversal_reason'),
          controller: _reversalReasonCtrl,
          enabled: !_busy && (canUndo || canRedo),
          maxLength: 500,
          minLines: 1,
          maxLines: 3,
          decoration: const InputDecoration(
            labelText: 'Причина отмены или восстановления',
            hintText: 'Необязательно',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: FilledButton.tonalIcon(
                key: const Key('cashier_undo_btn'),
                onPressed: (_busy || !canUndo) ? null : () => _submit(overrideUndoRedo: 'undo'),
                icon: _busy && _busyUndoRedoAction == 'undo'
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.undo_rounded, size: 17),
                label: const Text('Отменить'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: FilledButton.tonalIcon(
                key: const Key('cashier_redo_btn'),
                onPressed: (_busy || !canRedo) ? null : () => _submit(overrideUndoRedo: 'redo'),
                icon: _busy && _busyUndoRedoAction == 'redo'
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.redo_rounded, size: 17),
                label: const Text('Повторить'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _serviceDropdown({VoidCallback? onChanged}) {
    final svcs = widget.details.services;
    if (svcs.isEmpty) {
      return const Text('Нет услуг в документе', style: TextStyle(fontSize: 12.5));
    }
    final validKey = svcs.any((s) => s.key == _selectedService)
        ? _selectedService
        : svcs.first.key;
    return DropdownButtonFormField<String>(
      key: ValueKey('cashier_service_dropdown_$validKey'),
      initialValue: validKey,
      isExpanded: true,
      decoration: InputDecoration(
        labelText: 'Услуга',
        isDense: true,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
      ),
      items: [
        for (final s in svcs)
          DropdownMenuItem(
            value: s.key,
            child: Text(
              '${s.label}${s.isExtra ? ' (Доп.)' : ''} · ${s.isOverpaid ? 'аванс ${formatRubForUi(s.debtEnd.abs())}' : formatRubForUi(s.debtEnd)}',
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13),
            ),
          ),
      ],
      onChanged: _busy
          ? null
          : (v) {
              if (v == null) return;
              setState(() {
                if (_selectedService != v) _resetPaymentOptions();
                _selectedService = v;
              });
              onChanged?.call();
              _schedulePreview(immediate: true);
            },
    );
  }

  IconData _submitIcon() => switch (_mode) {
        CashierPanelMode.pay => Icons.check_circle_rounded,
        CashierPanelMode.recalc => Icons.tune_rounded,
        CashierPanelMode.charge => Icons.add_circle_outline_rounded,
        CashierPanelMode.correct => Icons.save_rounded,
        CashierPanelMode.undoRedo => Icons.history_rounded,
      };

  String _submitLabel() => switch (_mode) {
        CashierPanelMode.pay => 'Принять оплату',
        CashierPanelMode.recalc => 'Применить перерасчёт',
        CashierPanelMode.charge => 'Провести начисление',
        CashierPanelMode.correct => 'Сохранить корректировку',
        CashierPanelMode.undoRedo => 'Выполнить',
      };
}
