import 'dart:async';
import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import '../models/location_models.dart';
import '../services/base_api_service.dart';
import '../services/month_readiness.dart';
import '../services/resource_billing_service.dart';
import '../services/tenant_service.dart';
import 'accountant_help_screen.dart';
import 'charge_preview_screen.dart';
import 'month_readiness_screen.dart';
import '../providers/connectivity_provider.dart';
import 'offline_billing_dialog.dart';
import '../utils/app_theme.dart';
import '../utils/error_message_mapper.dart';
import '../utils/realtime_screen_mixin.dart';
import '../widgets/cashier_financial_guard.dart';
import '../widgets/debt_backfill_dialog.dart';
import '../widgets/house_selection_dialog.dart';
import '../widgets/house_kind_filter.dart';
import '../widgets/controlled_dialog.dart';
import '../widgets/ios_ui.dart';
import '../widgets/month_year_picker_dialog.dart';
import '../widgets/skipped_charges_report.dart';
import '../utils/house_row_search.dart';

// После закрытия предпросмотра не удерживаем в памяти формулы всех ЛС.
typedef _PreviewSummary = ({
  String scope, String readinessText, String? chargeChange, int session, BillingRow? command,
});

enum _CloseAction { review, confirm }

/// Экран массового начисления — аналог nachtm.prg / NACHIK.PRG из FoxPro.
/// Позволяет выбрать период, дом и услуги, запустить массовое начисление
/// и просмотреть результат.
class BillingScreen extends ConsumerStatefulWidget {
  const BillingScreen({super.key});

  @override
  ConsumerState<BillingScreen> createState() => _BillingScreenState();
}

class _BillingScreenState extends ConsumerState<BillingScreen>
    with RealtimeScreenMixin<BillingScreen> {
  // Параметры начисления
  DateTime _selectedDate =
      DateTime(DateTime.now().year, DateTime.now().month, 1);
  int? _selectedLocationId;
  String _selectedLocationName = 'Все дома';
  final Set<String> _selectedServices = {};
  bool _selectAll = true;
  bool _copyPrevious = false; // Копировать начисления из прошлого месяца

  // Результат
  bool _isCharging = false;
  bool _checkingCharge = false;
  bool _isUndoing = false;
  bool _isClosingPeriod = false;
  bool _checkingPeriod = false;
  bool _isUndoingClose = false;
  bool _isDeletingPeriods = false;
  bool _isUndoingBackfill = false;
  bool _showBackfillPeriods = false;
  Map<String, dynamic>? _result;
  Map<String, dynamic>? _undoResult;
  Map<String, dynamic>? _closePeriodResult;
  Map<String, dynamic>? _undoCloseResult;
  Map<String, dynamic>? _deletePeriodsResult;
  Map<String, dynamic>? _backfillResult;
  Map<String, dynamic>? _undoBackfillResult;
  String? _error;

  // Режим массового удаления выбранных периодов
  bool _isDeleteMode = false;
  final Set<String> _periodsToDelete = {};

  // История начислений (последние)
  List<Map<String, dynamic>> _recentPeriods = [];
  bool _loadingPeriods = true;

  Map<String, dynamic>? get _selectedPeriodInfo {
    for (final p in _recentPeriods) {
      final dt = DateTime.tryParse(p['period']?.toString() ?? '');
      if (dt != null &&
          dt.year == _selectedDate.year &&
          dt.month == _selectedDate.month) {
        return p;
      }
    }
    return null;
  }

  Map<String, String> serviceLabels = basicBillingServices;
  _PreviewSummary? _preview;
  String? _readingsChangedFor;
  int _catalogRequest = 0;

  BillingRow get _selection => billingSelection(
        month: _selectedDate, locationId: _selectedLocationId,
        services: _selectAll ? null : _selectedServices,
        copyPrevious: _copyPrevious,
      );

  _PreviewSummary? get _currentPreview =>
      _preview?.scope == jsonEncode(_selection)
          ? _preview : null;

  Future<void> _loadServiceLabels() async {
    final request = ++_catalogRequest;
    final session = TenantService.sessionGeneration;
    try {
      final extra = await ResourceBillingService(ref.read(dioProvider)).extraServices();
      if (!mounted || request != _catalogRequest || session != TenantService.sessionGeneration) return;
      setState(() {
        serviceLabels = {...basicBillingServices, ...extra};
        _selectedServices.removeWhere((s) => !serviceLabels.containsKey(s));
      });
    } catch (_) {
      // Список встроенных услуг доступен и без справочника доп. услуг.
    }
  }

  Future<void> _openPreview() async {
    final selection = _selection;
    final result = await Navigator.of(context).push<BillingRow>(MaterialPageRoute(
      builder: (_) => ChargePreviewScreen(
        scope: _selectedLocationName,
        selection: selection,
        onLoaded: (preview) {
          if (mounted && !preview.readyOnly) {
            setState(() {
              _preview = (
                scope: jsonEncode(preview.selection),
                readinessText: preview.readinessText,
                chargeChange: preview.chargeChange,
                session: preview.session,
                command: preview.canApply ? preview.toCommand() : null,
              );
              _readingsChangedFor = null;
            });
          }
        },
      ),
    ));
    if (result == null || !mounted) return;
    setState(() {
      _result = result;
      _error = null;
      _preview = null;
    });
    await _loadRecentPeriods();
  }

  static const Map<String, IconData> serviceIcons = {
    'heating': Icons.whatshot_rounded,
    'hot_water': Icons.water_drop_rounded,
    'maintenance': Icons.build_circle_rounded,
    'waste': Icons.delete_sweep_rounded,
    'odn_electricity': Icons.electrical_services_rounded,
    'odn_water': Icons.water_rounded,
  };

  static const Map<String, Color> serviceColors = {
    'heating': Colors.deepOrange,
    'hot_water': AppTheme.primaryBlue,
    'maintenance': Colors.teal,
    'waste': Colors.brown,
    'odn_electricity': Colors.amber,
    'odn_water': Colors.cyan,
  };

  @override
  void initState() {
    super.initState();
    _loadRecentPeriods();
    _loadServiceLabels();
    subscribeRealtime(
      const {'meter', 'meter_value'},
      readsFromServer: true,
      where: (e) {
        final period = e.entityData?['period'] ?? e.changes?['period'];
        return (_selectedLocationId == null || e.locationId == null ||
                e.locationId == _selectedLocationId) &&
            (period == null || period.toString().startsWith(billingDate(_selectedDate).substring(0, 7)));
      },
      onEvents: (_) => setState(() => _readingsChangedFor = jsonEncode(_selection)),
    );
    subscribeRealtime(
      const {
        'tariff',
        'payment_document',
        'cashier_operation',
        'saved_location',
        'extra_service',
        'benefit',
        'subsidy',
      },
      readsFromServer: true,
      onEvents: (events) {
        if (events.any((e) => e.entityType == 'extra_service' || e.isSystemReload)) {
          _loadServiceLabels();
        }
        _loadRecentPeriods(silent: true);
      },
    );
  }

  int _periodRequest = 0;
  bool _totalsUnavailable = false;

  void _changeHouse(int? id, String label) {
    if (id == _selectedLocationId) return;
    setState(() {
      _selectedLocationId = id;
      _selectedLocationName = label;
      _isDeleteMode = false;
      _periodsToDelete.clear();
      _recentPeriods = [];
      _deletePeriodsResult = null;
    });
    _loadRecentPeriods();
  }

  Future<void> _loadRecentPeriods({bool silent = false}) async {
    if (!mounted) return;
    final request = ++_periodRequest;
    final location = _selectedLocationId;
    if (!silent) setState(() => _loadingPeriods = true);
    final dio = ref.read(dioProvider);
    List<Map<String, dynamic>> periods = [];
    var unavailable = true;
    try {
      final resp = await dio.get(
        '/tariffs/billing-periods',
        queryParameters: {
          'limit': _showBackfillPeriods ? 200 : 24,
          'include_backfill': _showBackfillPeriods,
          'location_id': ?location,
        },
      );
      periods = (resp.data as List)
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
      unavailable = periods.any(
        (p) =>
            DateTime.tryParse(p['period']?.toString() ?? '') == null ||
            p['docs_count'] is! num ||
            p['total_charged'] is! num ||
            p['total_paid'] is! num,
      );
      if (unavailable) {
        // Неполные итоги блокируют удаление. Статус закрытия и признаки
        // расчётных периодов по-прежнему определяют доступные операции.
        periods.removeWhere((p) => p['period'] == null);
        for (final period in periods) {
          for (final key in ['docs_count', 'total_charged', 'total_paid']) {
            if (period[key] is! num) period.remove(key);
          }
        }
      }
    } catch (_) {
      // The legacy dates endpoint is unscoped and has no financial totals.
      if (location == null && mounted && request == _periodRequest) {
        try {
          final resp = await dio.get('/payment-documents/periods');
          periods = (resp.data as List)
              .map((e) => <String, dynamic>{'period': e.toString()})
              .toList();
        } catch (_) {
          // Keep the retry action even when the dates are unavailable.
        }
      }
    }
    if (!mounted || request != _periodRequest) return;
    setState(() {
      _recentPeriods = periods;
      _loadingPeriods = false;
      _totalsUnavailable = unavailable;
      if (unavailable || periods.isEmpty) {
        _periodsToDelete.clear();
        _isDeleteMode = false;
      } else {
        _periodsToDelete.retainAll(periods.map((p) => p['period'].toString()));
      }
    });
  }

  Future<void> _planOffline({required bool closing}) async {
    setState(() => _isCharging = true);
    try {
      await showOfflineBillingDialog(context, ref,
        month: _selectedDate, location: _selectedLocationId, locationName: _selectedLocationName,
        serviceLabels: serviceLabels, selected: _selectAll ? null : Set.of(_selectedServices),
        copyPrevious: _copyPrevious, closing: closing,
      );
    } finally {
      if (mounted) setState(() => _isCharging = false);
    }
  }

  Future<void> _runMassCharge() async {
    final selection = _selection;
    final session = TenantService.sessionGeneration;

    if (!_selectAll && _selectedServices.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Выберите хотя бы одну услугу'),
          backgroundColor: AppTheme.red(context),
        ),
      );
      return;
    }

    if (ref.read(isOfflineProvider)) return _planOffline(closing: false);
    if (_checkingCharge) return;
    final preview = _currentPreview;
    if (preview != null && (preview.command == null || preview.session != session) ||
        _readingsChangedFor == jsonEncode(selection)) {
      return _openPreview();
    }
    var change = preview?.chargeChange;
    var command = preview?.command;
    if (preview == null) {
      setState(() => _checkingCharge = true);
      ChargePreview? summary;
      Object? failure;
      try {
        summary = await ResourceBillingService(ref.read(dioProvider)).summary(selection);
      } catch (e) {
        failure = e;
      } finally {
        if (mounted) setState(() => _checkingCharge = false);
      }
      if (!mounted || ModalRoute.isCurrentOf(context) != true ||
          session != TenantService.sessionGeneration || jsonEncode(selection) != jsonEncode(_selection)) {
        return;
      }
      if (summary != null) {
        if (!summary.canApply) return _openPreview();
        change = summary.chargeChange;
        command = summary.toCommand();
      } else if (failure is! DioException ||
          (failure.type != DioExceptionType.connectionError &&
              !const {404, 405}.contains(failure.response?.statusCode))) {
        setState(() => _error = ErrorMessageMapper.map(failure ?? const FormatException()));
        return;
      }
    }
    if (!mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        icon: IosSquircleIcon(
          icon: Icons.calculate_rounded,
          color: AppTheme.accent(ctx),
          size: 48,
        ),
        title: const Text('Запуск начисления'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _infoRow(
                ctx, Icons.calendar_today_rounded, 'Период', _formatPeriod(_selectedDate)),
            const SizedBox(height: 8),
            _infoRow(ctx, Icons.home_rounded, 'Дом', _selectedLocationName),
            const SizedBox(height: 8),
            _infoRow(
              ctx,
              Icons.category_rounded,
              'Услуги',
              _selectAll
                  ? 'Все (${serviceLabels.length})'
                  : _selectedServices
                      .map((s) => serviceLabels[s] ?? s)
                      .join(', '),
            ),
            const SizedBox(height: 8),
            _infoRow(
              ctx,
              Icons.content_copy_rounded,
              'Режим',
              _copyPrevious ? 'Копия прошлого месяца' : 'Расчёт по тарифам',
            ),
            const SizedBox(height: 8),
            Text(change ?? 'Сверка сумм недоступна. Начисление пройдёт без сравнения.'),
            const SizedBox(height: 14),
            _warningBox(
              ctx,
              AppTheme.orange(ctx),
              _copyPrevious
                  ? 'Копирование доступно для услуг с плоской ставкой. '
                      'Расход ресурсов за текущий месяц нужно рассчитать отдельно.'
                  : 'Суммы выбранных услуг будут заменены в документах этого периода. '
                      'Убедитесь, что тарифы и показания проверены.',
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')),
          FilledButton.icon(
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.play_arrow_rounded, size: 18),
            label: const Text('Начислить'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _isCharging = true;
      _result = null;
      _error = null;
    });

    try {
      if (session != TenantService.sessionGeneration || jsonEncode(selection) != jsonEncode(_selection)) {
        throw const FormatException();
      }
      final result = await ResourceBillingService(ref.read(dioProvider))
          .apply(command ?? selection);
      if (mounted) {
        setState(() {
          _result = result;
          _preview = null;
        });
        _loadRecentPeriods();
      }
    } catch (e) {
      if (mounted) setState(() => _error = ErrorMessageMapper.map(e));
    }
    if (mounted) setState(() => _isCharging = false);
  }

  Future<void> _undoMassCharge() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        icon: IosSquircleIcon(
          icon: Icons.undo_rounded,
          color: AppTheme.red(ctx),
          size: 48,
        ),
        title: const Text('Отмена начислений'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _infoRow(
                ctx, Icons.calendar_today_rounded, 'Период', _formatPeriod(_selectedDate)),
            const SizedBox(height: 8),
            _infoRow(ctx, Icons.home_rounded, 'Дом', _selectedLocationName),
            const SizedBox(height: 14),
            _warningBox(
              ctx,
              AppTheme.red(ctx),
              'Будут отменены все начисления из последнего массового начисления за выбранный период.',
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Нет')),
          FilledButton.icon(
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.undo_rounded, size: 18),
            label: const Text('Отменить начисления'),
            style: FilledButton.styleFrom(backgroundColor: AppTheme.red(ctx)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _isUndoing = true;
      _undoResult = null;
      _error = null;
    });

    try {
      final dio = ref.read(dioProvider);
      final body = <String, dynamic>{
        'period_date': _selectedDate.toIso8601String().substring(0, 10),
      };
      if (_selectedLocationId != null) {
        body['location_id'] = _selectedLocationId;
      }

      final resp = await dio.post(
        '/tariffs/mass-charge/undo',
        data: body,
        options: Options(
          sendTimeout: const Duration(seconds: 180),
          receiveTimeout: const Duration(seconds: 180),
        ),
      );
      if (resp.statusCode == 200 && mounted) {
        setState(() => _undoResult = resp.data as Map<String, dynamic>);
        _loadRecentPeriods();
      }
    } catch (e) {
      if (mounted) setState(() => _error = ErrorMessageMapper.map(e));
    }
    if (mounted) setState(() => _isUndoing = false);
  }

  Future<void> _openReadiness() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => MonthReadinessScreen(
        month: _selectedDate,
        locationId: _selectedLocationId,
        scope: _selectedLocationName,
      ),
    ));
    if (mounted) await _loadRecentPeriods(silent: true);
  }

  /// Закрытие текущего периода переносит долг в документы следующего месяца.
  Future<void> _closePeriod() async {
    if (ref.read(isOfflineProvider)) return _planOffline(closing: true);
    if (_checkingPeriod) return;
    final session = TenantService.sessionGeneration;
    final month = _selectedDate;
    final location = _selectedLocationId;
    bool sameScope() => mounted && session == TenantService.sessionGeneration &&
        month == _selectedDate && location == _selectedLocationId;
    // Финансовый предохранитель кассы: нельзя закрывать смену/период, пока
    // в локальной очереди есть неотправленные платежи.
    setState(() => _checkingPeriod = true);
    MonthReadiness? report;
    String? failure;
    try {
      final allowed = await CashierFinancialGuard.checkBeforeShiftClose(context, ref);
      if (!allowed || !sameScope()) return;
      try {
        report = await MonthReadiness.load(
            ref.read(dioProvider), month, location, summary: true);
      } catch (e) {
        failure = ErrorMessageMapper.map(e);
      }
    } finally {
      if (mounted) setState(() => _checkingPeriod = false);
    }
    if (!mounted || !sameScope() || ModalRoute.of(context)?.isCurrent != true) return;

    final nextMonth = DateTime(_selectedDate.year, _selectedDate.month + 1, 1);
    final caution = report == null || report.errors > 0;
    final action = await showDialog<_CloseAction>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        icon: const IosSquircleIcon(
          icon: Icons.event_available_rounded,
          color: AppTheme.systemMint,
          size: 48,
        ),
        title: const Text('Закрыть период'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _infoRow(ctx, Icons.calendar_today_rounded, 'Текущий период',
                _formatPeriod(_selectedDate)),
            const SizedBox(height: 8),
            _infoRow(ctx, Icons.arrow_forward_rounded, 'Следующий период',
                _formatPeriod(nextMonth)),
            const SizedBox(height: 8),
            _infoRow(ctx, Icons.home_rounded, 'Дом', _selectedLocationName),
            const SizedBox(height: 14),
            if (report != null) ...[
              Text(report.projection),
              const SizedBox(height: 8),
              Text(report.counts, style: const TextStyle(fontWeight: FontWeight.w600)),
              if (!report.metersChecked) const Text('Проверка ПУ недоступна с текущими правами'),
            ] else
              Text('Сверка недоступна. $failure'),
            TextButton.icon(
              onPressed: () => Navigator.pop(ctx, _CloseAction.review),
              icon: const Icon(Icons.fact_check_outlined),
              label: const Text('Открыть проверку'),
            ),
            _warningBox(
              ctx,
              AppTheme.systemMint,
              'Создаст недостающие ПД на следующий месяц с переносом долгов и '
              'переплат по базовым и дополнительным услугам. В следующих '
              'месяцах обновит остатки до первого импортированного ПД. '
              'Импортированные документы сохранят исходное сальдо.',
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Отмена')),
          FilledButton.icon(
            onPressed: () => Navigator.pop(ctx, _CloseAction.confirm),
            icon: const Icon(Icons.lock_clock, size: 18),
            label: Text(report == null ? 'Закрыть без сверки'
                : caution ? 'Закрыть с ошибками' : 'Закрыть период'),
            style: FilledButton.styleFrom(
                backgroundColor: caution ? AppTheme.orange(ctx) : AppTheme.systemMint),
          ),
        ],
      ),
    );
    if (!mounted || !sameScope() || action == null) return;
    if (action == _CloseAction.review) return _openReadiness();

    setState(() {
      _isClosingPeriod = true;
      _closePeriodResult = null;
      _undoCloseResult = null;
      _error = null;
    });

    try {
      final dio = ref.read(dioProvider);
      final body = <String, dynamic>{
        'current_period': _selectedDate.toIso8601String().substring(0, 10),
      };
      if (_selectedLocationId != null) {
        body['location_id'] = _selectedLocationId;
      }
      final resp = await dio.post(
        '/payment-documents/period/close',
        data: body,
        options: Options(
          headers: {'Idempotency-Key': const Uuid().v4()},
          sendTimeout: const Duration(seconds: 180),
          receiveTimeout: const Duration(seconds: 180),
        ),
      );
      if (resp.statusCode == 200 && sameScope()) {
        setState(() =>
            _closePeriodResult = Map<String, dynamic>.from(resp.data as Map));
        _loadRecentPeriods();
      }
    } catch (e) {
      if (sameScope()) setState(() => _error = ErrorMessageMapper.map(e));
    }
    if (mounted) setState(() => _isClosingPeriod = false);
  }

  /// Отмена случайного закрытия периода (POST /payment-documents/period/close/undo):
  /// удаляет пустые ПД следующего месяца, созданные при закрытии выбранного периода.
  Future<void> _undoClosePeriod() async {
    final nextMonth = DateTime(_selectedDate.year, _selectedDate.month + 1, 1);
    final info = _selectedPeriodInfo;
    final isClosed = info?['is_closed'] == true;
    final canUndoClose = info?['can_undo_close'] == true;
    final blockReason = info?['undo_close_block_reason']?.toString();
    final closedDocsCount = (info?['closed_docs_count'] as num?)?.toInt() ?? 0;

    if (isClosed && !canUndoClose && blockReason != null && blockReason.isNotEmpty) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          icon: IosSquircleIcon(
            icon: Icons.lock_rounded,
            color: AppTheme.orange(ctx),
            size: 48,
          ),
          title: const Text('Нельзя отменить закрытие'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _infoRow(ctx, Icons.calendar_today_rounded, 'Период',
                  _formatPeriod(_selectedDate)),
              const SizedBox(height: 8),
              _infoRow(ctx, Icons.arrow_forward_rounded, 'Следующий период',
                  _formatPeriod(nextMonth)),
              const SizedBox(height: 14),
              _warningBox(ctx, AppTheme.orange(ctx), blockReason),
            ],
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Понятно'),
            ),
          ],
        ),
      );
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: IosSquircleIcon(
          icon: Icons.lock_open_rounded,
          color: AppTheme.orange(ctx),
          size: 48,
        ),
        title: const Text('Отменить закрытие периода'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _infoRow(ctx, Icons.calendar_today_rounded, 'Открываемый период',
                _formatPeriod(_selectedDate)),
            const SizedBox(height: 8),
            _infoRow(
              ctx,
              Icons.delete_outline_rounded,
              'Удаляемый период',
              closedDocsCount > 0
                  ? '${_formatPeriod(nextMonth)} ($closedDocsCount ПД)'
                  : _formatPeriod(nextMonth),
            ),
            const SizedBox(height: 8),
            _infoRow(ctx, Icons.home_rounded, 'Дом', _selectedLocationName),
            const SizedBox(height: 14),
            _warningBox(
              ctx,
              AppTheme.orange(ctx),
              'Будут удалены пустые платёжные документы за ${_formatPeriod(nextMonth)}, '
              'созданные при закрытии ${_formatPeriod(_selectedDate)}. '
              'Период ${_formatPeriod(_selectedDate)} снова станет открытым.',
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.lock_open_rounded, size: 18),
            label: const Text('Отменить закрытие'),
            style: FilledButton.styleFrom(backgroundColor: AppTheme.orange(ctx)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _isUndoingClose = true;
      _undoCloseResult = null;
      _closePeriodResult = null;
      _error = null;
    });

    try {
      final dio = ref.read(dioProvider);
      final body = <String, dynamic>{
        'current_period': _selectedDate.toIso8601String().substring(0, 10),
      };
      if (_selectedLocationId != null) {
        body['location_id'] = _selectedLocationId;
      }
      final resp = await dio.post(
        '/payment-documents/period/close/undo',
        data: body,
        options: Options(
          sendTimeout: const Duration(seconds: 180),
          receiveTimeout: const Duration(seconds: 180),
        ),
      );
      if (resp.statusCode == 200 && mounted) {
        setState(() =>
            _undoCloseResult = Map<String, dynamic>.from(resp.data as Map));
        _loadRecentPeriods();
      }
    } catch (e) {
      if (mounted) setState(() => _error = ErrorMessageMapper.map(e));
    }
    if (mounted) setState(() => _isUndoingClose = false);
  }

  /// Полное удаление выбранных месяцев (POST /payment-documents/periods/delete).
  Future<void> _deleteSelectedPeriods() async {
    if (_periodsToDelete.isEmpty || _totalsUnavailable || _loadingPeriods) {
      return;
    }
    final location = _selectedLocationId;
    final periods = _recentPeriods;

    final selectedItems = _recentPeriods
        .where((p) => _periodsToDelete.contains(p['period']?.toString()))
        .toList();
    if (selectedItems.length != _periodsToDelete.length) return;
    final periodKeys = _periodsToDelete.toList()..sort();
    final labels = periodKeys.map((s) {
      final dt = DateTime.tryParse(s);
      return dt != null ? _formatPeriod(dt) : s;
    }).toList();

    int totalDocs = 0;
    double totalCharged = 0;
    double totalPaid = 0;
    for (final p in selectedItems) {
      totalDocs += (p['docs_count'] as num).toInt();
      totalCharged += (p['total_charged'] as num).toDouble();
      totalPaid += (p['total_paid'] as num).toDouble();
    }
    final hasPayments = selectedItems.any(
      (p) => (p['total_paid'] as num).abs() > 0.005,
    );
    final periodsPreview = labels.length <= 6
        ? labels.join(', ')
        : '${labels.take(5).join(', ')} и ещё ${labels.length - 5}';

    bool confirmPayments = !hasPayments;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final red = AppTheme.red(ctx);
          return AlertDialog(
            icon: IosSquircleIcon(
              icon: Icons.delete_forever_rounded,
              color: red,
              size: 48,
            ),
            title: const Text('Удалить выбранные месяцы'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _infoRow(
                    ctx,
                    Icons.calendar_month_rounded,
                    'Месяцы (${labels.length})',
                    periodsPreview,
                  ),
                  const SizedBox(height: 8),
                  _infoRow(
                    ctx,
                    Icons.description_outlined,
                    'Документов',
                    'Было $totalDocs ПД → Станет 0 ПД',
                  ),
                  const SizedBox(height: 8),
                  _infoRow(
                    ctx,
                    Icons.calculate_outlined,
                    'Начислено',
                    '${_formatMoney(totalCharged)} ₽ → 0,00 ₽',
                  ),
                  if (hasPayments) ...[
                    const SizedBox(height: 8),
                    _infoRow(
                      ctx,
                      Icons.payments_outlined,
                      'Оплачено',
                      '${_formatMoney(totalPaid)} ₽ → 0,00 ₽',
                    ),
                  ],
                  const SizedBox(height: 8),
                  _infoRow(
                    ctx,
                    Icons.home_rounded,
                    'Дом',
                    _selectedLocationName,
                  ),
                  const SizedBox(height: 14),
                  _warningBox(
                    ctx,
                    red,
                    hasPayments
                        ? 'В выбранных месяцах есть оплаты! Платёжные документы и '
                            'все связанные кассовые операции будут удалены без '
                            'возможности восстановления.'
                        : 'Платёжные документы и связанные операции за выбранные '
                            'месяцы будут удалены без возможности восстановления.',
                  ),
                  if (hasPayments) ...[
                    const SizedBox(height: 8),
                    CheckboxListTile(
                      value: confirmPayments,
                      onChanged: (v) =>
                          setDialogState(() => confirmPayments = v == true),
                      title: const Text(
                        'Подтверждаю удаление периодов с оплатами',
                        style: TextStyle(fontSize: 13),
                      ),
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      activeColor: red,
                      dense: true,
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Отмена'),
              ),
              FilledButton.icon(
                onPressed: confirmPayments
                    ? () => Navigator.pop(ctx, true)
                    : null,
                icon: const Icon(Icons.delete_forever_rounded, size: 18),
                label: const Text('Удалить навсегда'),
                style: FilledButton.styleFrom(backgroundColor: red),
              ),
            ],
          );
        },
      ),
    );
    if (confirmed != true || !mounted) return;

    if (location != _selectedLocationId ||
        !identical(periods, _recentPeriods) ||
        _loadingPeriods ||
        _totalsUnavailable) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Периоды обновились. Проверьте выбор и итоги ещё раз.'),
        ),
      );
      return;
    }

    setState(() {
      _isDeletingPeriods = true;
      _deletePeriodsResult = null;
      _result = null;
      _undoResult = null;
      _closePeriodResult = null;
      _undoCloseResult = null;
      _error = null;
    });

    try {
      final dio = ref.read(dioProvider);
      final body = <String, dynamic>{
        'periods': periodKeys,
        'force_with_payments': hasPayments,
        'location_id': ?location,
      };
      final resp = await dio.post(
        '/payment-documents/periods/delete',
        data: body,
        options: Options(
          sendTimeout: const Duration(seconds: 180),
          receiveTimeout: const Duration(seconds: 180),
        ),
      );
      if (resp.statusCode == 200 && mounted) {
        setState(() {
          _deletePeriodsResult = Map<String, dynamic>.from(resp.data as Map);
          _isDeleteMode = false;
          _periodsToDelete.clear();
        });
        await _loadRecentPeriods();
        if (mounted && _recentPeriods.isNotEmpty && _selectedPeriodInfo == null) {
          final firstDt =
              DateTime.tryParse(_recentPeriods.first['period'].toString());
          if (firstDt != null) {
            setState(() =>
                _selectedDate = DateTime(firstDt.year, firstDt.month, 1));
          }
        }
      }
    } catch (e) {
      if (mounted) setState(() => _error = ErrorMessageMapper.map(e));
    }
    if (mounted) setState(() => _isDeletingPeriods = false);
  }

  /// Открывает диалог предпросмотра и запуска математического распределения
  /// входящей задолженности по месяцам для выбранного периода.
  Future<void> _openDebtBackfillDialog() async {
    final services = _selectAll ? null : _selectedServices.toList();
    final earliestAnchor = pickDefaultDebtBackfillAnchor(_recentPeriods);
    final res = await showDebtBackfillDialog(
      context,
      anchorPeriod: _selectedDate,
      suggestedEarliestPeriod: earliestAnchor,
      locationId: _selectedLocationId,
      locationName: _selectedLocationName,
      services: services,
    );
    if (res != null && mounted) {
      setState(() {
        _backfillResult = res;
        _undoBackfillResult = null;
        _error = null;
      });
      await _loadRecentPeriods();
    }
  }

  /// Откат расчётной разбивки долга (`POST /payment-documents/period/backfill-debt/undo`).
  Future<void> _undoDebtBackfill() async {
    final info = _selectedPeriodInfo;
    final canUndo = info?['can_undo_debt_backfill'] == true;
    final blockReason = info?['undo_debt_backfill_block_reason']?.toString();
    final bfDocsCount = (info?['debt_backfill_docs_count'] as num?)?.toInt() ?? 0;
    final bfPeriodsCount =
        (info?['debt_backfill_periods_count'] as num?)?.toInt() ?? 0;

    if (!canUndo && blockReason != null && blockReason.isNotEmpty) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          icon: IosSquircleIcon(
            icon: Icons.lock_rounded,
            color: AppTheme.orange(ctx),
            size: 48,
          ),
          title: const Text('Нельзя отменить разбивку'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _infoRow(ctx, Icons.calendar_today_rounded, 'Опорный период',
                  _formatPeriod(_selectedDate)),
              const SizedBox(height: 12),
              _warningBox(ctx, AppTheme.orange(ctx), blockReason),
            ],
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Понятно'),
            ),
          ],
        ),
      );
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: IosSquircleIcon(
          icon: Icons.history_rounded,
          color: AppTheme.orange(ctx),
          size: 48,
        ),
        title: const Text('Отменить разбивку долга'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _infoRow(ctx, Icons.calendar_today_rounded, 'Опорный период',
                _formatPeriod(_selectedDate)),
            const SizedBox(height: 8),
            _infoRow(ctx, Icons.home_rounded, 'Дом', _selectedLocationName),
            if (bfDocsCount > 0) ...[
              const SizedBox(height: 8),
              _infoRow(ctx, Icons.description_outlined, 'Будет удалено',
                  '$bfDocsCount расчётных ПД ($bfPeriodsCount мес.)'),
            ],
            const SizedBox(height: 12),
            _warningBox(
              ctx,
              AppTheme.orange(ctx),
              'Будут удалены только расчётные прошлые месяцы, созданные от '
              '${_formatPeriod(_selectedDate)}. Сам период ${_formatPeriod(_selectedDate)} '
              'и все оплаты останутся без изменений.',
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.history_rounded, size: 18),
            label: const Text('Отменить разбивку'),
            style: FilledButton.styleFrom(backgroundColor: AppTheme.orange(ctx)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _isUndoingBackfill = true;
      _undoBackfillResult = null;
      _backfillResult = null;
      _error = null;
    });

    try {
      final dio = ref.read(dioProvider);
      final body = <String, dynamic>{
        'anchor_period': _selectedDate.toIso8601String().substring(0, 10),
      };
      if (_selectedLocationId != null) {
        body['location_id'] = _selectedLocationId;
      }
      final resp = await dio.post(
        '/payment-documents/period/backfill-debt/undo',
        data: body,
        options: Options(
          sendTimeout: const Duration(seconds: 180),
          receiveTimeout: const Duration(seconds: 180),
        ),
      );
      if (resp.statusCode == 200 && mounted) {
        setState(() => _undoBackfillResult =
            Map<String, dynamic>.from(resp.data as Map));
        await _loadRecentPeriods();
      }
    } catch (e) {
      if (mounted) setState(() => _error = ErrorMessageMapper.map(e));
    }
    if (mounted) setState(() => _isUndoingBackfill = false);
  }

  String _formatPeriod(DateTime d) {
    const months = [
      '',
      'Январь',
      'Февраль',
      'Март',
      'Апрель',
      'Май',
      'Июнь',
      'Июль',
      'Август',
      'Сентябрь',
      'Октябрь',
      'Ноябрь',
      'Декабрь',
    ];
    return '${months[d.month]} ${d.year}';
  }

  Widget _infoRow(
      BuildContext ctx, IconData icon, String label, String value) {
    final cs = Theme.of(ctx).colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 17, color: cs.onSurface.withAlpha(135)),
        const SizedBox(width: 8),
        Flexible(
          child: Text('$label: ',
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5)),
        ),
        Expanded(child: Text(value, style: const TextStyle(fontSize: 13.5))),
      ],
    );
  }

  Widget _warningBox(BuildContext ctx, Color color, String text) {
    final isDark = Theme.of(ctx).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withAlpha(isDark ? 34 : 20),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withAlpha(isDark ? 80 : 60), width: 0.8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline_rounded, color: color, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 12.5,
                height: 1.4,
                color: Theme.of(ctx).colorScheme.onSurface.withAlpha(220),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final red = AppTheme.red(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Начисления'),
        actions: const [AccountantHelpButton(AccountantTopic.billing)],
      ),
      body: Center(
        child: IosAdaptiveBody(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const IosSectionHeader('Параметры начисления'),
                _buildParamsCard(context),
                const SizedBox(height: 20),
                const IosSectionHeader('Услуги для начисления'),
                _buildServicesCard(context),
                const SizedBox(height: 22),

                // Кнопка запуска
                ...(() {
                  final busy = _isCharging ||
                      _checkingCharge ||
                      _isUndoing ||
                      _checkingPeriod ||
                      _isClosingPeriod ||
                      _isUndoingClose ||
                      _isDeletingPeriods ||
                      _isUndoingBackfill;
                  final offline = ref.watch(isOfflineProvider);
                  final selectedInfo = _selectedPeriodInfo;
                  final isSelectedClosed = selectedInfo?['is_closed'] == true;
                  final isSelectedBackfillOnly =
                      selectedInfo?['is_backfill_only'] == true;
                  final hasDebtBackfill =
                      selectedInfo?['has_debt_backfill'] == true;
                  final bfDocsCount =
                      (selectedInfo?['debt_backfill_docs_count'] as num?)
                              ?.toInt() ??
                          0;
                  final openingDebtAccs =
                      (selectedInfo?['accounts_with_opening_debt'] as num?)
                              ?.toInt() ??
                          0;
                  final docsCount =
                      (selectedInfo?['docs_count'] as num?)?.toInt() ?? 0;
                  final closedDocsCount =
                      (selectedInfo?['closed_docs_count'] as num?)?.toInt() ??
                          0;
                  final isFullyClosed = isSelectedClosed &&
                      (docsCount == 0 || closedDocsCount >= docsCount);
                  final orange = AppTheme.orange(context);
                  final indigo = AppTheme.systemIndigo;

                  return <Widget>[
                    if (!offline) ...[
                      IosGlassCard(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const Text('Готовность приборов учёта',
                                style: TextStyle(fontWeight: FontWeight.w600)),
                            const SizedBox(height: 4),
                            Text(_readingsChangedFor == jsonEncode(_selection)
                                ? (_currentPreview != null || docsCount > 0
                                    ? 'Показания изменились после расчёта. Обновите предпросмотр.'
                                    : 'Данные приборов обновлены. Проверьте расчёт.')
                                : _currentPreview?.readinessText ??
                                    'Проверьте заполнение ИПУ и ОДПУ до записи в документы.'),
                            const SizedBox(height: 8),
                            OutlinedButton.icon(
                              onPressed: busy ? null : _openReadiness,
                              icon: const Icon(Icons.fact_check_outlined),
                              label: const Text('Готовность месяца'),
                            ),
                            OutlinedButton.icon(
                              onPressed: busy || (!_selectAll && _selectedServices.isEmpty)
                                  ? null : _openPreview,
                              icon: const Icon(Icons.preview_outlined),
                              label: const Text('Предпросмотр расчёта'),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                    SizedBox(
                      width: double.infinity,
                      height: 52,
                      child: FilledButton.icon(
                        onPressed: busy ? null : _runMassCharge,
                        icon: _isCharging || _checkingCharge
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                    strokeWidth: 2, color: Colors.white),
                              )
                            : const Icon(Icons.calculate_rounded, size: 22),
                        label: Text(
                          _isCharging
                              ? 'Начисление...'
                              : _checkingCharge ? 'Сверка сумм…'
                              : offline ? 'Предпросмотр начисления без сети'
                              : 'Запустить начисление (${_formatPeriod(_selectedDate)})',
                          style: const TextStyle(
                              fontSize: 15.5, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                    if (!isFullyClosed) ...[
                      const SizedBox(height: 10),
                      SizedBox(
                        width: double.infinity,
                        height: 48,
                        child: OutlinedButton.icon(
                          onPressed: busy ? null : _closePeriod,
                          icon: _isClosingPeriod || _checkingPeriod
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2),
                                )
                              : const Icon(Icons.lock_clock, size: 20),
                          label: Text(
                            _checkingPeriod ? 'Сверка периода...' : _isClosingPeriod
                                ? 'Закрытие периода...'
                                : offline ? 'Запланировать закрытие периода'
                                : 'Закрыть период (${_formatPeriod(_selectedDate)})',
                            style: const TextStyle(
                                fontSize: 14, fontWeight: FontWeight.w600),
                          ),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: AppTheme.systemMint,
                            side: BorderSide(
                                color: AppTheme.systemMint.withAlpha(150)),
                          ),
                        ),
                      ),
                    ],
                    if (isSelectedClosed) ...[
                      const SizedBox(height: 10),
                      SizedBox(
                        width: double.infinity,
                        height: 48,
                        child: OutlinedButton.icon(
                          onPressed: busy ? null : _undoClosePeriod,
                          icon: _isUndoingClose
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2),
                                )
                              : const Icon(Icons.lock_open_rounded, size: 20),
                          label: Text(
                            _isUndoingClose
                                ? 'Отмена закрытия...'
                                : 'Отменить закрытие периода (${_formatPeriod(_selectedDate)})',
                            style: const TextStyle(
                                fontSize: 14, fontWeight: FontWeight.w600),
                          ),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: orange,
                            side: BorderSide(color: orange.withAlpha(160)),
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      height: 48,
                      child: OutlinedButton.icon(
                        onPressed: busy ? null : _undoMassCharge,
                        icon: _isUndoing
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.undo_rounded, size: 20),
                        label: Text(
                          _isUndoing
                              ? 'Отмена...'
                              : 'Отменить начисление (${_formatPeriod(_selectedDate)})',
                          style: const TextStyle(
                              fontSize: 14, fontWeight: FontWeight.w600),
                        ),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: red,
                          side: BorderSide(color: red.withAlpha(150)),
                        ),
                      ),
                    ),
                    if (!isSelectedBackfillOnly) ...[
                      const SizedBox(height: 10),
                      SizedBox(
                        width: double.infinity,
                        height: 48,
                        child: OutlinedButton.icon(
                          key: const Key('billing_backfill_debt_btn'),
                          onPressed: busy ? null : _openDebtBackfillDialog,
                          icon: const Icon(Icons.auto_fix_high_rounded, size: 20),
                          label: Text(
                            openingDebtAccs > 0
                                ? 'Распределить долг по месяцам (${_formatPeriod(_selectedDate)} · $openingDebtAccs ЛС)'
                                : 'Распределить входящий долг по месяцам (${_formatPeriod(_selectedDate)})',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontSize: 13.5, fontWeight: FontWeight.w600),
                          ),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: indigo,
                            side: BorderSide(color: indigo.withAlpha(155)),
                          ),
                        ),
                      ),
                    ],
                    if (hasDebtBackfill) ...[
                      const SizedBox(height: 10),
                      SizedBox(
                        width: double.infinity,
                        height: 46,
                        child: OutlinedButton.icon(
                          key: const Key('billing_undo_backfill_btn'),
                          onPressed: busy ? null : _undoDebtBackfill,
                          icon: _isUndoingBackfill
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2),
                                )
                              : const Icon(Icons.history_rounded, size: 20),
                          label: Text(
                            _isUndoingBackfill
                                ? 'Отмена разбивки...'
                                : 'Отменить разбивку долга ($bfDocsCount расч. ПД)',
                            style: const TextStyle(
                                fontSize: 13.5, fontWeight: FontWeight.w600),
                          ),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: orange,
                            side: BorderSide(color: orange.withAlpha(155)),
                          ),
                        ),
                      ),
                    ],
                  ];
                })(),

                if (_result != null) ...[
                  const SizedBox(height: 20),
                  _buildResultCard(context),
                ],
                if (_backfillResult != null) ...[
                  const SizedBox(height: 20),
                  _buildBackfillResultCard(context),
                ],
                if (_undoBackfillResult != null) ...[
                  const SizedBox(height: 20),
                  _buildUndoBackfillResultCard(context),
                ],
                if (_closePeriodResult != null) ...[
                  const SizedBox(height: 20),
                  _buildClosePeriodResultCard(context),
                ],
                if (_undoCloseResult != null) ...[
                  const SizedBox(height: 20),
                  _buildUndoCloseResultCard(context),
                ],
                if (_undoResult != null) ...[
                  const SizedBox(height: 20),
                  _buildUndoResultCard(context),
                ],
                if (_deletePeriodsResult != null) ...[
                  const SizedBox(height: 20),
                  _buildDeletePeriodsResultCard(context),
                ],
                if (_error != null) ...[
                  const SizedBox(height: 20),
                  _buildErrorCard(context),
                ],

                const SizedBox(height: 24),
                _buildPeriodsHeader(context),
                if (_isDeleteMode) ...[
                  const SizedBox(height: 8),
                  _buildDeleteModeBar(context),
                  const SizedBox(height: 10),
                ],
                if (!_loadingPeriods && _totalsUnavailable)
                  ListTile(
                    title: const Text('Итоги недоступны'),
                    subtitle: const Text(
                      'Чтобы удалять месяцы, обновите данные.',
                    ),
                    trailing: IconButton(
                      tooltip: 'Повторить',
                      onPressed: _loadRecentPeriods,
                      icon: const Icon(Icons.refresh_rounded),
                    ),
                  ),
                if (_loadingPeriods ||
                    !_totalsUnavailable ||
                    _recentPeriods.isNotEmpty)
                  _buildPeriodsCard(context),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildParamsCard(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return IosGlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(AppTheme.fieldCornerRadius),
            onTap: _pickMonthYear,
            child: InputDecorator(
              decoration: const InputDecoration(
                labelText: 'Период начисления',
                isDense: true,
                prefixIcon: Icon(Icons.calendar_month_rounded, size: 20),
                suffixIcon: Icon(Icons.chevron_right_rounded, size: 20),
              ),
              child: Text(
                _formatPeriod(_selectedDate),
                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500),
              ),
            ),
          ),
          const SizedBox(height: 14),
          InkWell(
            borderRadius: BorderRadius.circular(AppTheme.fieldCornerRadius),
            onTap: _isDeletingPeriods ? null : _selectLocation,
            child: InputDecorator(
              decoration: InputDecoration(
                labelText: 'Дом',
                isDense: true,
                prefixIcon: const Icon(Icons.home_outlined, size: 20),
                suffixIcon: IconButton(
                  tooltip: 'Найти адрес в том числе без котельной',
                  onPressed: _isDeletingPeriods ? null : () => showPagedHouseFilter(
                    context, selectedId: _selectedLocationId, onSelect: _changeHouse,
                  ),
                  icon: const Icon(Icons.travel_explore_outlined, size: 20),
                ),
              ),
              child: Text(
                _selectedLocationName,
                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500),
              ),
            ),
          ),
          const SizedBox(height: 14),
          Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: _copyPrevious
                    ? AppTheme.systemPurple.withAlpha(isDark ? 110 : 90)
                    : AppTheme.glassBorder(context),
                width: 0.8,
              ),
              color: _copyPrevious
                  ? AppTheme.systemPurple.withAlpha(isDark ? 30 : 18)
                  : AppTheme.subtleFill(context),
            ),
            child: SwitchListTile.adaptive(
              title: Text(
                _copyPrevious ? 'Как прошлый месяц' : 'По тарифам',
                style:
                    const TextStyle(fontWeight: FontWeight.w600, fontSize: 14.5),
              ),
              subtitle: Text(
                _copyPrevious
                    ? 'Копирование только услуг с плоской ставкой'
                    : 'Показания, нормативы и действующие тарифы',
                style: TextStyle(fontSize: 12, color: cs.onSurface.withAlpha(140)),
              ),
              secondary: IosSquircleIcon(
                icon: _copyPrevious
                    ? Icons.content_copy_rounded
                    : Icons.calculate_rounded,
                color: _copyPrevious ? AppTheme.systemPurple : accent,
                size: 32,
              ),
              value: _copyPrevious,
              onChanged: (v) => setState(() => _copyPrevious = v),
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildServicesCard(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return IosGlassCard(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: Column(
        children: [
          SwitchListTile.adaptive(
            title: const Text('Все услуги',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
            subtitle: Text(
              _selectAll
                  ? 'Начисление по всем ${serviceLabels.length} услугам'
                  : 'Выберите конкретные услуги',
              style: TextStyle(fontSize: 12.5, color: cs.onSurface.withAlpha(140)),
            ),
            value: _selectAll,
            onChanged: (v) => setState(() {
              _selectAll = v;
              if (v) _selectedServices.clear();
            }),
          ),
          if (!_selectAll) ...[
            Divider(
              height: 0.75,
              thickness: 0.75,
              color: AppTheme.glassBorder(context),
              indent: 14,
              endIndent: 14,
            ),
            ...serviceLabels.entries.map((entry) {
              final isChecked = _selectedServices.contains(entry.key);
              final color = serviceColors[entry.key] ?? Colors.grey;
              return SwitchListTile.adaptive(
                value: isChecked,
                onChanged: (v) {
                  setState(() {
                    if (v) {
                      _selectedServices.add(entry.key);
                    } else {
                      _selectedServices.remove(entry.key);
                    }
                  });
                },
                secondary: IosSquircleIcon(
                  icon: serviceIcons[entry.key] ?? Icons.category_rounded,
                  color: color,
                  size: 28,
                ),
                title: Text(entry.value, style: const TextStyle(fontSize: 14.5)),
                activeTrackColor: color,
                dense: true,
              );
            }),
          ],
        ],
      ),
    );
  }

  Widget _buildResultCard(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final green = AppTheme.green(context);
    final result = _result!;
    final details = (result['details'] as Map<String, dynamic>?) ?? {};
    final totalCharged = result['total_exact'] ?? result['total_charged'] ?? 0;
    final chargesMade = result['charges_made'] as int? ?? 0;
    final docsProcessed = result['docs_processed'] as int? ?? 0;

    return IosGlassCard(
      tintColor: green,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IosSquircleIcon(
                icon: Icons.check_circle_rounded,
                color: green,
                size: 38,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      result['ready_only'] == true ? 'Готовые ЛС проведены' : 'Начисление завершено',
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w700,
                        color: green,
                      ),
                    ),
                    Text(
                      '$chargesMade начислений по $docsProcessed документам',
                      style: TextStyle(
                          fontSize: 12.5, color: cs.onSurface.withAlpha(150)),
                    ),
                  ],
                ),
              ),
              Flexible(child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  billingNumber(totalCharged, money: true),
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: green,
                  ),
                ),
              )),
            ],
          ),
          SkippedChargesReport(result),
          if (result['recalc_exact'] != null)
            Text('Перерасчёт ${billingNumber(result['recalc_exact'], money: true)}'
                '${result['payable_exact'] != null ? ' · Итого ${billingNumber(result['payable_exact'], money: true)}' : ''}'),
          if (details.isNotEmpty) ...[
            Divider(
              height: 22,
              thickness: 0.75,
              color: AppTheme.glassBorder(context),
            ),
            Text(
              'Детализация по услугам',
              style: TextStyle(
                fontWeight: FontWeight.w600,
                fontSize: 13,
                color: cs.onSurface.withAlpha(180),
              ),
            ),
            const SizedBox(height: 8),
            ...details.entries.map((entry) {
              final svc = entry.key;
              final data = entry.value as Map<String, dynamic>;
              final color = serviceColors[svc] ?? Colors.grey;
              final icon = serviceIcons[svc] ?? Icons.monetization_on_rounded;
              return Padding(
                padding: const EdgeInsets.only(bottom: 7),
                child: Row(
                  children: [
                    Icon(icon, size: 17, color: color),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(data['label'] ?? svc,
                          style: const TextStyle(fontSize: 13.5)),
                    ),
                    Text(
                      '${data['count']} шт.',
                      style: TextStyle(
                          fontSize: 12, color: cs.onSurface.withAlpha(140)),
                    ),
                    const SizedBox(width: 12),
                    Text(
                      billingNumber(data['total_exact'] ?? data['total'], money: true),
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: color),
                    ),
                  ],
                ),
              );
            }),
          ],
        ],
      ),
    );
  }

  Widget _buildBackfillResultCard(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final indigo = AppTheme.systemIndigo;
    final r = _backfillResult!;
    final accs = (r['accounts_processed'] as num?)?.toInt() ?? 0;
    final created = (r['months_created'] as num?)?.toInt() ?? 0;
    final periods = (r['distinct_periods_count'] as num?)?.toInt() ?? 0;
    final dist = (r['total_debt_distributed'] as num?)?.toDouble() ?? 0;
    final earliest = r['earliest_label']?.toString();
    final latest = r['latest_label']?.toString();
    final range = (earliest != null && latest != null)
        ? (earliest == latest ? earliest : '$earliest — $latest')
        : '';

    return IosGlassCard(
      tintColor: indigo,
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          IosSquircleIcon(
            icon: Icons.auto_fix_high_rounded,
            color: indigo,
            size: 38,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Долг распределён по месяцам',
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                    color: indigo,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '$accs ЛС · $created расчётных ПД ($periods мес.${range.isNotEmpty ? ': $range' : ''}) · ${_formatMoney(dist)} ₽',
                  style: TextStyle(
                      fontSize: 12.5, color: cs.onSurface.withAlpha(170)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildUndoBackfillResultCard(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final orange = AppTheme.orange(context);
    final r = _undoBackfillResult!;
    final deleted = (r['deleted_documents'] as num?)?.toInt() ?? 0;
    final accs = (r['affected_accounts'] as num?)?.toInt() ?? 0;
    final anchorLabel = r['anchor_label']?.toString() ?? '';

    return IosGlassCard(
      tintColor: orange,
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          IosSquircleIcon(
            icon: Icons.history_rounded,
            color: orange,
            size: 38,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Разбивка долга отменена',
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                    color: orange,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Удалено $deleted расчётных ПД ($accs ЛС) для $anchorLabel',
                  style: TextStyle(
                      fontSize: 12.5, color: cs.onSurface.withAlpha(170)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildClosePeriodResultCard(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final r = _closePeriodResult!;
    final created = (r['created'] as num?)?.toInt() ?? 0;
    final synced = (r['synced'] as num?)?.toInt() ?? 0;
    final cascaded = (r['cascaded'] as num?)?.toInt() ?? 0;
    final skipped = (r['skipped'] as num?)?.toInt() ?? 0;
    final overpayments = (r['overpayments_carried'] as num?)?.toInt() ?? 0;
    final nextPeriod = r['next_period']?.toString() ?? '';

    final parts = <String>[
      'создано $created',
      if (synced > 0) 'сверено остатков $synced',
      if (cascaded > 0) 'протянуто будущих ПД $cascaded',
      if (overpayments > 0) 'перенесено переплат $overpayments',
      if (skipped > 0) 'без изменений $skipped',
    ];

    return IosGlassCard(
      tintColor: AppTheme.systemMint,
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          const IosSquircleIcon(
            icon: Icons.event_available_rounded,
            color: AppTheme.systemMint,
            size: 38,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Период закрыт',
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                    color: AppTheme.systemMint,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Следующий период: $nextPeriod · ${parts.join(', ')}',
                  style: TextStyle(
                      fontSize: 13, color: cs.onSurface.withAlpha(160)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildUndoCloseResultCard(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final orange = AppTheme.orange(context);
    final r = _undoCloseResult!;
    final deleted = r['deleted'] ?? 0;
    final curPeriod = r['current_period']?.toString() ?? '';
    final nextPeriod = r['next_period']?.toString() ?? '';

    return IosGlassCard(
      tintColor: orange,
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          IosSquircleIcon(
            icon: Icons.lock_open_rounded,
            color: orange,
            size: 38,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Закрытие периода отменено',
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                    color: orange,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Удалено $deleted ПД за $nextPeriod · период $curPeriod снова открыт',
                  style: TextStyle(
                      fontSize: 13, color: cs.onSurface.withAlpha(160)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDeletePeriodsResultCard(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final red = AppTheme.red(context);
    final r = _deletePeriodsResult!;
    final deletedDocs = (r['deleted_documents'] as num?)?.toInt() ?? 0;
    final deletedOps = (r['deleted_operations'] as num?)?.toInt() ?? 0;
    final resynced = (r['resynced_documents'] as num?)?.toInt() ?? 0;
    final periodsCount = (r['periods'] as List?)?.length ?? 0;

    final details = <String>[
      'удалено $deletedDocs ПД',
      if (deletedOps > 0) '$deletedOps операций',
      if (resynced > 0) 'пересчитано будущих ПД: $resynced',
    ];

    return IosGlassCard(
      tintColor: red,
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          IosSquircleIcon(
            icon: Icons.delete_sweep_rounded,
            color: red,
            size: 38,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Удалено периодов: $periodsCount',
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                    color: red,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  details.join(' · '),
                  style: TextStyle(
                      fontSize: 13, color: cs.onSurface.withAlpha(160)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildUndoResultCard(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final orange = AppTheme.orange(context);
    final r = _undoResult!;
    final undoneCount = r['undone_count'] as int? ?? 0;
    final totalUndone = (r['total_undone'] as num?)?.toDouble() ?? 0;

    return IosGlassCard(
      tintColor: orange,
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          IosSquircleIcon(icon: Icons.undo_rounded, color: orange, size: 38),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Начисления отменены',
                  style: TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w700,
                      color: orange),
                ),
                Text(
                  '$undoneCount операций отменено',
                  style: TextStyle(
                      fontSize: 13, color: cs.onSurface.withAlpha(150)),
                ),
              ],
            ),
          ),
          Text(
            '-${totalUndone.toStringAsFixed(2)} ₽',
            style: TextStyle(
                fontSize: 18, fontWeight: FontWeight.w800, color: orange),
          ),
        ],
      ),
    );
  }

  Widget _buildErrorCard(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final red = AppTheme.red(context);
    return IosGlassCard(
      tintColor: red,
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          IosSquircleIcon(
              icon: Icons.error_outline_rounded, color: red, size: 38),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Ошибка начисления',
                    style:
                        TextStyle(fontWeight: FontWeight.w700, color: red)),
                const SizedBox(height: 3),
                Text(_error!,
                    style: TextStyle(
                        fontSize: 12.5, color: cs.onSurface.withAlpha(180))),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _pickMonthYear() async {
    final picked = await showMonthYearPickerDialog(
      context: context,
      initialDate: _selectedDate,
      firstYear: 2020,
      lastYear: 2100,
      title: 'Расчётный период',
    );
    if (picked != null && mounted) {
      setState(() {
        _selectedDate = picked;
        _error = null;
      });
    }
  }

  String _formatMoney(double value) {
    final fixed = value.toStringAsFixed(2);
    final parts = fixed.split('.');
    final intPart = parts[0];
    final buf = StringBuffer();
    for (int i = 0; i < intPart.length; i++) {
      if (i > 0 && (intPart.length - i) % 3 == 0 && intPart[i - 1] != '-') {
        buf.write(' ');
      }
      buf.write(intPart[i]);
    }
    return '${buf.toString()},${parts[1]}';
  }

  Widget _buildPeriodsHeader(BuildContext context) {
    final red = AppTheme.red(context);
    final indigo = AppTheme.systemIndigo;
    final busy = _isCharging ||
        _isUndoing ||
        _isClosingPeriod ||
        _isUndoingClose ||
        _isDeletingPeriods ||
        _isUndoingBackfill;
    final hiddenBackfillCount = _recentPeriods.isNotEmpty
        ? ((_recentPeriods.first['hidden_backfill_periods_count'] as num?)
                ?.toInt() ??
            0)
        : 0;
    final visibleLimit = _showBackfillPeriods ? 200 : 24;

    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      runSpacing: 6,
      children: [
        const IosSectionHeader('Доступные периоды'),
        if ((hiddenBackfillCount > 0 || _showBackfillPeriods) && !_isDeleteMode)
          TextButton.icon(
            key: const Key('billing_toggle_backfill_periods_btn'),
            onPressed: busy
                ? null
                : () {
                    setState(() => _showBackfillPeriods = !_showBackfillPeriods);
                    _loadRecentPeriods();
                  },
            icon: Icon(
              _showBackfillPeriods
                  ? Icons.visibility_off_outlined
                  : Icons.auto_fix_high_rounded,
              size: 16,
              color: indigo,
            ),
            label: Text(
              _showBackfillPeriods
                  ? 'Скрыть расчётные'
                  : 'Расчётные ($hiddenBackfillCount)',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: indigo,
              ),
            ),
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ),
        if (!_loadingPeriods &&
            !_totalsUnavailable &&
            _recentPeriods.isNotEmpty &&
            !_isDeleteMode)
          TextButton.icon(
            onPressed: busy
                ? null
                : () => setState(() {
                      _isDeleteMode = true;
                      _periodsToDelete.clear();
                    }),
            icon: Icon(Icons.delete_outline_rounded, size: 17, color: red),
            label: Text(
              'Удалить месяцы',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: red,
              ),
            ),
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ),
        if (_isDeleteMode) ...[
          TextButton(
            onPressed: _isDeletingPeriods
                ? null
                : () => setState(() {
                      final allKeys = _recentPeriods
                          .take(visibleLimit)
                          .map((p) => p['period'].toString())
                          .toSet();
                      if (_periodsToDelete.length == allKeys.length) {
                        _periodsToDelete.clear();
                      } else {
                        _periodsToDelete
                          ..clear()
                          ..addAll(allKeys);
                      }
                    }),
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text(
              _periodsToDelete.length ==
                      _recentPeriods.take(visibleLimit).length
                  ? 'Снять все'
                  : 'Выбрать все',
              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
            ),
          ),
          TextButton(
            onPressed: _isDeletingPeriods
                ? null
                : () => setState(() {
                      _isDeleteMode = false;
                      _periodsToDelete.clear();
                    }),
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text(
              'Отмена',
              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildDeleteModeBar(BuildContext context) {
    final red = AppTheme.red(context);
    final count = _periodsToDelete.length;
    return SizedBox(
      width: double.infinity,
      height: 46,
      child: FilledButton.icon(
        onPressed: (count == 0 || _isDeletingPeriods)
            ? null
            : _deleteSelectedPeriods,
        icon: _isDeletingPeriods
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: Colors.white),
              )
            : const Icon(Icons.delete_forever_rounded, size: 20),
        label: Text(
          _isDeletingPeriods
              ? 'Удаление выбранных месяцев...'
              : count == 0
                  ? 'Отметьте месяцы для удаления'
                  : 'Удалить выбранные месяцы ($count)',
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
        style: FilledButton.styleFrom(
          backgroundColor: red,
          disabledBackgroundColor: red.withAlpha(70),
        ),
      ),
    );
  }

  Widget _buildPeriodsCard(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);
    if (_loadingPeriods) {
      return const IosGlassCard(
        padding: EdgeInsets.all(24),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (_recentPeriods.isEmpty) {
      return IosGlassCard(
        padding: const EdgeInsets.all(24),
        child: Center(
          child: Text(
            'Нет данных о периодах',
            style: TextStyle(color: cs.onSurface.withAlpha(130)),
          ),
        ),
      );
    }
    final items = _recentPeriods.take(_showBackfillPeriods ? 200 : 24).toList();
    final indigo = AppTheme.systemIndigo;
    return IosGroupedSection(
      dividerIndent: 56,
      children: items.map((p) {
        final periodStr = p['period'].toString();
        final dt = DateTime.tryParse(periodStr);
        final label = dt != null ? _formatPeriod(dt) : periodStr;
        final isSelected = dt != null &&
            dt.year == _selectedDate.year &&
            dt.month == _selectedDate.month;
        final isMarkedDelete =
            _isDeleteMode && _periodsToDelete.contains(periodStr);
        final docsCount = (p['docs_count'] as num?)?.toInt();
        final totalCharged = (p['total_charged'] as num?)?.toDouble();
        final hasCharge = totalCharged != null && totalCharged > 0.005;
        final hasClosedFlag = p.containsKey('is_closed');
        final isClosed = p['is_closed'] == true;
        final isBackfillOnly = p['is_backfill_only'] == true;
        final closedDocsCount = (p['closed_docs_count'] as num?)?.toInt() ?? 0;
        final isPartiallyClosed =
            isClosed && docsCount != null && closedDocsCount < docsCount;

        String? subtitle;
        if (docsCount != null && totalCharged != null) {
          subtitle = isBackfillOnly
              ? 'Расчётный долг ${_formatMoney(totalCharged)} ₽ · $docsCount ПД'
              : (hasCharge
                  ? 'Начислено ${_formatMoney(totalCharged)} ₽ · $docsCount ПД'
                  : 'Не начислен (0 ₽) · $docsCount ПД');
        }

        final iconColor = isMarkedDelete
            ? red
            : (!_isDeleteMode && isSelected
                ? accent
                : (isBackfillOnly
                    ? indigo
                    : (totalCharged == null
                        ? Colors.blueGrey
                        : (hasCharge ? green : orange))));

        Widget? statusBadge;
        if (isBackfillOnly) {
          statusBadge = Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
            decoration: BoxDecoration(
              color: indigo.withAlpha(26),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: indigo.withAlpha(110),
                width: 0.8,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.auto_fix_high_rounded, size: 12.5, color: indigo),
                const SizedBox(width: 4),
                Text(
                  'Расчётный',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: indigo,
                  ),
                ),
              ],
            ),
          );
        } else if (hasClosedFlag) {
          final badgeColor = isClosed ? AppTheme.systemMint : orange;
          final badgeText = isPartiallyClosed
              ? 'Закрыт ($closedDocsCount/$docsCount)'
              : (isClosed ? 'Закрыт' : 'Открыт');
          statusBadge = Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
            decoration: BoxDecoration(
              color: badgeColor.withAlpha(28),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: badgeColor.withAlpha(110),
                width: 0.8,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  isClosed ? Icons.lock_rounded : Icons.lock_open_rounded,
                  size: 12.5,
                  color: badgeColor,
                ),
                const SizedBox(width: 4),
                Text(
                  badgeText,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: badgeColor,
                  ),
                ),
              ],
            ),
          );
        }

        final trailing = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ?statusBadge,
            if (_isDeleteMode) ...[
              if (statusBadge != null) const SizedBox(width: 8),
              Icon(
                isMarkedDelete
                    ? Icons.check_box_rounded
                    : Icons.check_box_outline_blank_rounded,
                color: isMarkedDelete ? red : cs.onSurface.withAlpha(120),
                size: 22,
              ),
            ] else if (isSelected) ...[
              if (statusBadge != null) const SizedBox(width: 8),
              Icon(Icons.check_circle_rounded, color: accent, size: 20),
            ],
          ],
        );

        return IosNavTile(
          icon: isMarkedDelete
              ? Icons.delete_outline_rounded
              : (hasCharge
                  ? Icons.check_circle_outline_rounded
                  : Icons.date_range_rounded),
          iconColor: iconColor,
          title: label,
          subtitle: subtitle,
          trailing: (_isDeleteMode || statusBadge != null || isSelected)
              ? trailing
              : null,
          showChevron: !_isDeleteMode && !isSelected,
          onTap: () {
            if (_isDeleteMode) {
              if (_isDeletingPeriods) return;
              setState(() {
                if (_periodsToDelete.contains(periodStr)) {
                  _periodsToDelete.remove(periodStr);
                } else {
                  _periodsToDelete.add(periodStr);
                }
              });
              return;
            }
            if (dt != null) {
              setState(() {
                _selectedDate = DateTime(dt.year, dt.month, 1);
                _error = null;
              });
            }
          },
        );
      }).toList(),
    );
  }

  Future<void> _selectLocation() async {
    try {
      final dio = ref.read(dioProvider);
      final locations = await firstHouseMenuPage(dio, assignedOnly: true);
      if (!mounted) return;
      if (locations.length >= billingHouseMenuLimit) {
        return showPagedHouseFilter(
          context,
          selectedId: _selectedLocationId,
          onSelect: _changeHouse,
          assignedOnly: true,
        );
      }
      final searchCtrl = TextEditingController();
      final search = HouseRowSearch(locations);
      HouseBuildingKind? kind;
      var filtered = locations;
      await showControlledDialog(
        controllers: [searchCtrl],
        context: context,
        builder: (ctx) {
          return StatefulBuilder(
            builder: (ctx, setDialogState) => AlertDialog(
              insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              title: const Text('Выбор дома', maxLines: 1, overflow: TextOverflow.ellipsis),
              contentPadding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              content: SizedBox(
                width: 400,
                height: 420,
                child: Column(
                  children: [
                    IosSearchBar(
                      controller: searchCtrl,
                      hintText: 'Поиск по адресу...',
                      onChanged: (q) => setDialogState(() => filtered = search.search(q, kind)),
                    ),
                    HouseKindFilter(
                      kinds: search.kinds,
                      value: kind,
                      padding: const EdgeInsets.only(top: 8),
                      onChanged: (value) => setDialogState(() {
                        kind = value;
                        filtered = search.search(searchCtrl.text, kind);
                      }),
                    ),
                    const SizedBox(height: 10),
                    Expanded(
                      child: ListView(
                        key: ValueKey((searchCtrl.text.trim(), kind)),
                        children: [
                          if (filtered.isEmpty &&
                              searchCtrl.text.trim().isNotEmpty)
                            const ListTile(title: Text('Дома не найдены')),
                          if (searchCtrl.text.trim().isEmpty && kind == null) ...[
                            ListTile(
                              leading: IosSquircleIcon(
                                icon: Icons.public_rounded,
                                color: AppTheme.accent(ctx),
                                size: 28,
                              ),
                              title: const Text(
                                'Все дома',
                                style: TextStyle(fontWeight: FontWeight.w600),
                              ),
                              trailing: _selectedLocationId == null
                                  ? Icon(
                                      Icons.check_rounded,
                                      color: AppTheme.accent(ctx),
                                    )
                                  : null,
                              onTap: () {
                                _changeHouse(null, 'Все дома');
                                Navigator.pop(ctx);
                              },
                            ),
                            Divider(
                              height: 1,
                              thickness: 0.75,
                              color: AppTheme.glassBorder(ctx),
                            ),
                          ],
                          ...filtered.map(
                            (l) => ListTile(
                              leading: IosSquircleIcon(
                                icon: Icons.apartment_rounded,
                                color: AppTheme.accent(ctx),
                                size: 28,
                              ),
                              subtitle: switch (directoryHouseSubtitle(l, query: searchCtrl.text)) {
                                final String text => Text(text),
                                _ => null,
                              },
                              title: directoryHouseTitle(l, query: searchCtrl.text),
                              trailing: l['id'] == _selectedLocationId
                                  ? Icon(
                                      Icons.check_rounded,
                                      color: AppTheme.accent(ctx),
                                    )
                                  : null,
                              dense: true,
                              onTap: () {
                                _changeHouse(
                                  l['id'] as int,
                                  l['name'] ?? l['address'] ?? 'ID: ${l['id']}',
                                );
                                Navigator.pop(ctx);
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Закрыть'),
                ),
              ],
            ),
          );
        },
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Не удалось загрузить список домов. Повторите попытку.',
          ),
        ),
      );
    }
  }
}
