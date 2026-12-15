/// Модальный лист ввода показаний прибора учёта (Т1/Т2/Т3) с живым расчётом Δ
/// на [MeterNumber] (без `double`), защитой от снижения, поддержкой «перехода через 0»
/// и подтверждением при просроченной поверке.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/meter_models.dart';
import '../../providers/meter_providers.dart';
import '../../services/meter_service.dart';
import '../../services/realtime_event_bus.dart';
import '../../utils/realtime_screen_mixin.dart';
import '../../utils/app_theme.dart';
import '../../utils/meter_number.dart';
import '../month_year_picker_dialog.dart';
import 'meter_help_sheet.dart';
import 'meter_verification_badge.dart';

/// Расчётный месяц ведомости не обязательно совпадает с датой снятия.
typedef BulkReadingContext = ({
  DateTime period,
  DateTime readingDate,
  String readingType,
  MeterPreviousReading previous,
  (String, String, String) draft,
});

Future<MeterValueModel?> showMeterReadingSheet(
  BuildContext context, {
  required MeterModel meter,
  MeterResourceModel? initialResource,
  BulkReadingContext? bulk,
  String source = 'cashier',
}) {
  return showModalBottomSheet<MeterValueModel>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Theme.of(context).colorScheme.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(
        top: Radius.circular(AppTheme.sheetCornerRadius),
      ),
    ),
    builder: (_) => MeterReadingSheet(
      meter: meter,
      initialResource: initialResource,
      bulk: bulk,
      source: source,
    ),
  );
}

class MeterReadingSheet extends ConsumerStatefulWidget {
  final MeterModel meter;
  final MeterResourceModel? initialResource;
  final BulkReadingContext? bulk;
  final String source;

  const MeterReadingSheet({
    super.key,
    required this.meter,
    this.initialResource,
    this.bulk,
    this.source = 'cashier',
  });

  @override
  ConsumerState<MeterReadingSheet> createState() => _MeterReadingSheetState();
}

class _MeterReadingSheetState extends ConsumerState<MeterReadingSheet>
    with RealtimeScreenMixin<MeterReadingSheet> {
  late MeterModel _meter;
  int _generation = 0;
  bool _refreshing = false;
  bool _removed = false;
  String? _remoteWarning;
  bool _resourceChanged = false;
  late MeterResourceModel _selectedResource;
  final _t1Ctrl = TextEditingController();
  final _t2Ctrl = TextEditingController();
  final _t3Ctrl = TextEditingController();
  final _digitsCtrl = TextEditingController();
  final _rolloverNoteCtrl = TextEditingController();
  final _noteCtrl = TextEditingController();

  DateTime _readingDate = DateTime.now();
  List<MeterValueModel>? _history;
  bool _loadingHistory = false;
  String _readingType = 'current';
  bool _isRollover = false;
  bool _confirmExpired = false;
  bool _submitting = false;
  String? _submitError;

  @override
  void initState() {
    super.initState();
    _meter = widget.meter;
    if (widget.bulk case final bulk?) {
      _readingDate = bulk.readingDate;
      _readingType = bulk.readingType;
      _t1Ctrl.text = bulk.draft.$1;
      _t2Ctrl.text = bulk.draft.$2;
      _t3Ctrl.text = bulk.draft.$3;
    }
    _selectedResource = widget.initialResource ??
        _meter.primaryResource ??
        const MeterResourceModel(
          id: 0,
          resource: 'cold_water',
          resourceLabel: 'Холодная вода',
        );
    if (_meter.digitCapacity != null) {
      _digitsCtrl.text = _meter.digitCapacity.toString();
    }
    _t1Ctrl.addListener(_onInputChanged);
    _t2Ctrl.addListener(_onInputChanged);
    _t3Ctrl.addListener(_onInputChanged);
    _digitsCtrl.addListener(_onInputChanged);
    subscribeRealtime(
      const {'meter', 'meter_value', 'meter_settings'},
      where: (e) => e.entityType == 'meter_settings' || affectsMeter(e, _meter.id),
      readsFromServer: true,
      onEvents: (events) {
        if (events.any((e) => e.entityType == 'meter' &&
            e.action == RealtimeAction.delete && e.affectsId(_meter.id))) {
          ++_generation;
          setState(() {
            _removed = true;
            _resourceChanged = false;
            _refreshing = false;
            _remoteWarning = 'Прибор удалён. Передача показания недоступна.';
          });
        } else if (!_removed) {
          _refresh();
        }
      },
    );
  }

  Future<List<MeterValueModel>> _readHistory() async {
    final service = ref.read(meterServiceProvider);
    final values = <MeterValueModel>[];
    const limit = 500;
    while (mounted) {
      final page = await service.listValues(_meter.id, limit: limit, offset: values.length);
      values.addAll(page);
      if (page.length < limit) break;
    }
    return values;
  }

  Future<void> _refresh() async {
    final generation = ++_generation;
    setState(() => _refreshing = true);
    try {
      final meter = await ref.read(meterServiceProvider).getMeter(_meter.id);
      if (!mounted || generation != _generation) return;
      final history = _history == null && !_loadingHistory ? null : await _readHistory();
      if (!mounted || generation != _generation) return;
      final selected = meter.resources.where((r) => r.id == _selectedResource.id &&
          r.resource == _selectedResource.resource).firstOrNull;
      setState(() {
        final digits = _meter.digitCapacity?.toString() ?? '';
        if (_digitsCtrl.text == digits) _digitsCtrl.text = meter.digitCapacity?.toString() ?? '';
        _meter = meter;
        _history = history;
        _refreshing = false;
        _confirmExpired = false;
        if (selected != null) _selectedResource = selected;
        _resourceChanged = selected == null && meter.isActive;
        _remoteWarning = !meter.isActive ? 'Прибор переведён в архив.' :
            selected == null ? 'Состав ресурсов прибора изменён. Проверьте выбранный ресурс.' : null;
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _refreshing = false;
        final failure = extractMeterError(error);
        _resourceChanged = false;
        _removed = failure.statusCode == 404 || failure.statusCode == 410;
        _remoteWarning = _removed ? 'Прибор больше недоступен.' : failure.message;
      });
    }
  }

  @override
  void dispose() {
    _t1Ctrl.dispose();
    _t2Ctrl.dispose();
    _t3Ctrl.dispose();
    _digitsCtrl.dispose();
    _rolloverNoteCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  void _onInputChanged() {
    if (mounted) {
      setState(() {
        _submitError = null;
      });
    }
  }

  int get _tariffCount => _meter.effectiveTariffCountFor(_selectedResource);

  MeterNumber? get _coeff =>
      _selectedResource.resource == 'electricity'
          ? MeterNumber.tryParse(_meter.transformationCoeff, maxFrac: 2)
          : null;

  int? get _digitCapacity => int.tryParse(_digitsCtrl.text.trim());

  _TariffEval _evaluateTariff({
    required String raw,
    required String? prevRaw,
    required bool requiredField,
    required String label,
  }) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return _TariffEval(
        empty: true,
        error: requiredField ? null : null,
      );
    }
    final parsed = MeterNumber.tryParse(trimmed);
    if (parsed == null) {
      return _TariffEval(
        error: '$label: неверный формат числа (до 15 целых и 7 дробных знаков)',
      );
    }
    final prev = MeterNumber.tryParse(prevRaw);
    try {
      final delta = MeterNumber.computeDelta(
        previous: prev,
        current: parsed,
        coeff: _coeff,
        volumeMode: _meter.autoCalcVolume,
        rollover: _isRollover,
        digitCapacity: _digitCapacity,
      );
      return _TariffEval(parsed: parsed, delta: delta);
    } on MeterDeltaError catch (e) {
      return _TariffEval(
        parsed: parsed,
        error: '$label: ${e.message}',
        isDecreaseError: e.code == MeterDeltaErrorCode.decreased,
      );
    }
  }

  _LiveComputation _compute(MeterPreviousReading previous) {
    final e1 = _evaluateTariff(
      raw: _t1Ctrl.text,
      prevRaw: previous.t1,
      requiredField: true,
      label: _tariffCount > 1 ? 'Т1' : 'Показание',
    );
    final e2 = _tariffCount >= 2
        ? _evaluateTariff(
            raw: _t2Ctrl.text,
            prevRaw: previous.t2,
            requiredField: true,
            label: 'Т2',
          )
        : const _TariffEval();
    final e3 = _tariffCount >= 3
        ? _evaluateTariff(
            raw: _t3Ctrl.text,
            prevRaw: previous.t3,
            requiredField: true,
            label: 'Т3',
          )
        : const _TariffEval();

    final errors = <String>[
      if (e1.error != null) e1.error!,
      if (e2.error != null) e2.error!,
      if (e3.error != null) e3.error!,
    ];

    final hasDecrease =
        e1.isDecreaseError || e2.isDecreaseError || e3.isDecreaseError;

    final missingRequired = e1.empty ||
        (_tariffCount >= 2 && e2.empty) ||
        (_tariffCount >= 3 && e3.empty);

    MeterNumber? totalDelta;
    for (final d in [e1.delta, e2.delta, e3.delta]) {
      if (d != null) {
        totalDelta = totalDelta == null ? d : totalDelta + d;
      }
    }

    // Проверка подозрительного скачка (если в прошлом месяце была известна дельта > 0).
    String? spikeWarning;
    final prevDelta = previous.delta;
    if (totalDelta != null &&
        prevDelta != null &&
        prevDelta.isPositive &&
        totalDelta > prevDelta.multiply(MeterNumber.fromInt(3))) {
      spikeWarning =
          'Расход (${totalDelta.toDisplayString()}) более чем в 3 раза выше предыдущего '
          '(${prevDelta.toDisplayString()}). Проверьте правильность ввода.';
    }

    final expiredBlocked = _meter.isVerificationExpired && !_confirmExpired;
    final canSubmit = !_submitting && !_loadingHistory && !_refreshing &&
        _remoteWarning == null && _meter.isActive &&
        !missingRequired &&
        errors.isEmpty &&
        !expiredBlocked;

    return _LiveComputation(
      t1: e1,
      t2: e2,
      t3: e3,
      errors: errors,
      hasDecrease: hasDecrease,
      totalDelta: totalDelta,
      spikeWarning: spikeWarning,
      canSubmit: canSubmit,
    );
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _readingDate,
      firstDate: DateTime(2010),
      lastDate: DateTime.now().add(const Duration(days: 31)),
    );
    if (!mounted || picked == null) return;
    if (!DateUtils.isSameMonth(picked, _readingDate) &&
        _history == null && !_meter.autoCalcVolume) {
      setState(() => _loadingHistory = true);
      try {
        final generation = _generation;
        final history = await _readHistory();
        if (!mounted) return;
        if (generation == _generation) _history = history;
      } catch (e) {
        if (mounted) {
          setState(() {
            _loadingHistory = false;
            _submitError = 'Дата не изменена. ${extractMeterError(e).message}';
          });
        }
        return;
      }
    }
    setState(() {
      _loadingHistory = false;
      _readingDate = picked;
      _submitError = null;
    });
  }

  Future<void> _submit(_LiveComputation calc) async {
    if (!calc.canSubmit || calc.t1.parsed == null || _refreshing || _remoteWarning != null) return;
    setState(() {
      _submitting = true;
      _submitError = null;
    });
    try {
      final service = ref.read(meterServiceProvider);
      final saved = await service.addValue(
        _meter.id,
        meterResourceId: _selectedResource.id > 0 ? _selectedResource.id : null,
        resource: _selectedResource.resource,
        period: widget.bulk?.period,
        readingDate: _readingDate,
        readingType: _readingType,
        valueT1: calc.t1.parsed!.toApiString(),
        valueT2: calc.t2.parsed?.toApiString(),
        valueT3: calc.t3.parsed?.toApiString(),
        isRollover: _isRollover,
        rolloverNote: _isRollover ? _rolloverNoteCtrl.text : null,
        digitCapacity: _isRollover ? _digitCapacity : null,
        source: widget.source,
        note: _noteCtrl.text,
      );
      if (mounted) {
        Navigator.of(context).pop(saved);
      }
    } catch (e) {
      if (mounted) {
        final parsed = extractMeterError(e);
        setState(() {
          _submitting = false;
          _submitError = parsed.message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);
    final previous = widget.bulk?.previous ??
        _selectedResource.previousReading(
          _readingDate,
          history: _history ?? const [],
        );
    final calc = _compute(previous);
    final unit = _selectedResource.shortUnit;
    final resColor = MeterUiHelper.resourceColor(_selectedResource.resource);

    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(18, 12, 18, 22),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 38,
                height: 4,
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: cs.onSurface.withAlpha(45),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),

            // ── Заголовок ──
            Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: resColor.withAlpha(28),
                    borderRadius: BorderRadius.circular(11),
                  ),
                  child: Icon(
                    MeterUiHelper.resourceIcon(_selectedResource.resource),
                    color: resColor,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Внести показания · ${_selectedResource.resourceLabel}',
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        '№ ${_meter.serialNumber} (${_meter.brand} ${_meter.model})',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: cs.onSurface.withAlpha(155),
                        ),
                      ),
                    ],
                  ),
                ),
                const MeterHelpButton(
                  initialSection: MeterHelpSection.readings,
                  compact: true,
                ),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),

            // ── Выбор ресурса для мульти-ресурсного ПУ ──
            if (widget.bulk case final bulk?) ...[
              const SizedBox(height: 10),
              Text(
                'Ведомость · ${formatMonthYearRu(bulk.period)}\n'
                '${_selectedResource.resourceLabel} · '
                '${MeterUiHelper.formatIsoDateRu(MeterUiHelper.toIsoDate(_readingDate))} · '
                '${_readingType == 'control' ? 'Контрольное' : 'Текущее'}',
              ),
            ] else if (_meter.resources.length > 1 || _resourceChanged) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final r in _meter.resources)
                    ChoiceChip(
                      label: Text(MeterUiHelper.resourceShortLabel(r.resource)),
                      selected: !_resourceChanged && r.id == _selectedResource.id,
                      onSelected: (_) {
                        setState(() {
                          _selectedResource = r;
                          if (_resourceChanged) _remoteWarning = null;
                          _resourceChanged = false;
                          _submitError = null;
                        });
                      },
                    ),
                ],
              ),
            ],

            const SizedBox(height: 10),

            // ── Справочная плашка: предыдущее показание и статус поверки ──
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppTheme.subtleFill(context),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      MeterVerificationBadge(
                        status: _meter.verificationStatus,
                        daysLeft: _meter.daysUntilVerification,
                        nextVerificationDate: _meter.nextVerificationDate,
                      ),
                      if (_meter.autoCalcVolume)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: accent.withAlpha(24),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            'Авторасчёт объёма',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: accent,
                            ),
                          ),
                        ),
                      if (_coeff != null)
                        Text(
                          'K трансф. = ${MeterUiHelper.displayNumber(_meter.transformationCoeff)}',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: cs.onSurface.withAlpha(170),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (_meter.autoCalcVolume)
                    Text(
                      'Вводится непосредственно объём потребления за период ($unit).',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: cs.onSurface.withAlpha(175),
                      ),
                    )
                  else if (previous.t1 != null)
                    Text(
                      _tariffCount > 1
                          ? 'Предыдущее (${MeterUiHelper.formatIsoDateRu(previous.date)}): '
                              'Т1 ${MeterUiHelper.displayNumber(previous.t1)}'
                              '${previous.t2 != null ? ' · Т2 ${MeterUiHelper.displayNumber(previous.t2)}' : ''}'
                              '${_tariffCount >= 3 && previous.t3 != null ? ' · Т3 ${MeterUiHelper.displayNumber(previous.t3)}' : ''}'
                              ' $unit'
                          : 'Предыдущее (${MeterUiHelper.formatIsoDateRu(previous.date)}): '
                              '${MeterUiHelper.displayNumber(previous.t1)} $unit',
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    )
                  else
                    Text(
                      'Предыдущих показаний ещё нет — будет зафиксировано стартовое значение.',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: cs.onSurface.withAlpha(165),
                      ),
                    ),
                ],
              ),
            ),

            // ── Баннер просроченной поверки + подтверждение ──
            if (_meter.isVerificationExpired) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: red.withAlpha(22),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: red.withAlpha(100)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.warning_amber_rounded, color: red, size: 18),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Срок поверки истёк (${MeterUiHelper.formatIsoDateRu(_meter.nextVerificationDate)}). '
                            'Показание будет отмечено флагом просроченной поверки.',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: red,
                            ),
                          ),
                        ),
                      ],
                    ),
                    CheckboxListTile(
                      key: const Key('meter_reading_expired_confirm'),
                      value: _confirmExpired,
                      onChanged: (v) =>
                          setState(() => _confirmExpired = v ?? false),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      title: const Text(
                        'Подтверждаю внесение показания при просроченной поверке',
                        style: TextStyle(fontSize: 12.5),
                      ),
                      subtitle: const Text(
                        'Без этой отметки показание по просроченному счётчику сохранить нельзя',
                        style: TextStyle(fontSize: 11.5),
                      ),
                    ),
                  ],
                ),
              ),
            ],

            const SizedBox(height: 14),

            // ── Поля ввода Т1 / Т2 / Т3 ──
            TextField(
              key: const Key('meter_reading_t1_field'),
              controller: _t1Ctrl,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              autofocus: true,
              decoration: InputDecoration(
                labelText: _meter.autoCalcVolume
                    ? 'Объём ($unit)'
                    : (_tariffCount > 1
                        ? 'Показание Т1 (день), $unit'
                        : 'Новое показание ($unit)'),
                hintText: previous.t1 != null
                    ? 'Не меньше ${MeterUiHelper.displayNumber(previous.t1)}'
                    : 'Например, 124,5',
                helperText: _tariffCount == 1
                    ? 'Можно через запятую или точку (до 7 знаков после запятой); расход Δ посчитается сразу ниже'
                    : 'Дневной тариф Т1 (запятая или точка)',
                helperMaxLines: 2,
                suffixText: unit,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(AppTheme.fieldCornerRadius),
                ),
              ),
            ),

            if (_tariffCount >= 2) ...[
              const SizedBox(height: 10),
              TextField(
                key: const Key('meter_reading_t2_field'),
                controller: _t2Ctrl,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: 'Показание Т2 (ночь), $unit',
                  hintText: previous.t2 != null
                      ? 'Не меньше ${MeterUiHelper.displayNumber(previous.t2)}'
                      : 'Обязательно для $_tariffCount-тарифного ПУ',
                  helperText: 'Ночной тариф Т2 — обязателен для многотарифного счётчика',
                  helperMaxLines: 2,
                  suffixText: unit,
                  border: OutlineInputBorder(
                    borderRadius:
                        BorderRadius.circular(AppTheme.fieldCornerRadius),
                  ),
                ),
              ),
            ],

            if (_tariffCount >= 3) ...[
              const SizedBox(height: 10),
              TextField(
                key: const Key('meter_reading_t3_field'),
                controller: _t3Ctrl,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: 'Показание Т3 (полупик), $unit',
                  hintText: previous.t3 != null
                      ? 'Не меньше ${MeterUiHelper.displayNumber(previous.t3)}'
                      : 'Обязательно для 3-тарифного ПУ',
                  helperText: 'Полупиковый тариф Т3 — обязателен для 3-тарифного счётчика',
                  helperMaxLines: 2,
                  suffixText: unit,
                  border: OutlineInputBorder(
                    borderRadius:
                        BorderRadius.circular(AppTheme.fieldCornerRadius),
                  ),
                ),
              ),
            ],

            // ── Живой расчёт Δ ──
            if (calc.totalDelta != null && calc.errors.isEmpty) ...[
              const SizedBox(height: 10),
              Container(
                key: const Key('meter_reading_delta_box'),
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                decoration: BoxDecoration(
                  color: green.withAlpha(22),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: green.withAlpha(90)),
                ),
                child: Row(
                  children: [
                    Icon(Icons.trending_up_rounded, color: green, size: 18),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _buildDeltaSummaryText(calc, unit),
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: green,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],

            // ── Предупреждение о скачке ──
            if (calc.spikeWarning != null && calc.errors.isEmpty) ...[
              const SizedBox(height: 8),
              Container(
                key: const Key('meter_reading_spike_banner'),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: orange.withAlpha(24),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: orange.withAlpha(110)),
                ),
                child: Row(
                  children: [
                    Icon(Icons.bolt_rounded, color: orange, size: 18),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        calc.spikeWarning!,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: orange,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],

            // ── Ошибки валидации (в т.ч. снижение меньше предыдущего) ──
            if (calc.errors.isNotEmpty) ...[
              const SizedBox(height: 8),
              Container(
                key: const Key('meter_reading_error_banner'),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: red.withAlpha(22),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: red.withAlpha(110)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final err in calc.errors)
                      Text(
                        err,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: red,
                        ),
                      ),
                    if (calc.hasDecrease && !_meter.autoCalcVolume)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          'Если барабан счётчика обнулился, отметьте «Переход через 0» ниже и укажите разрядность.',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: cs.onSurface.withAlpha(175),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],

            // ── Переход через 0 (rollover для сотрудников) ──
            if (!_meter.autoCalcVolume) ...[
              const SizedBox(height: 6),
              CheckboxListTile(
                key: const Key('meter_reading_rollover_checkbox'),
                value: _isRollover,
                onChanged: (v) => setState(() => _isRollover = v ?? false),
                dense: true,
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: const Text(
                  'Переход через 0 (обнуление барабана счётчика)',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                ),
                subtitle: const Text(
                  'Ставьте только если барабан счётчика сделал полный круг (напр. 99999 → 00005)',
                  style: TextStyle(fontSize: 11.5),
                ),
              ),
              if (_isRollover) ...[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 145,
                      child: TextField(
                        key: const Key('meter_reading_digits_field'),
                        controller: _digitsCtrl,
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(
                          labelText: 'Разрядность *',
                          hintText: 'Напр. 5',
                          isDense: true,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: _rolloverNoteCtrl,
                        decoration: InputDecoration(
                          labelText: 'Основание / акт',
                          hintText: 'Напр. фото счётчика',
                          isDense: true,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const MeterFieldHint(
                  'Разрядность — число целых цифр до запятой (для 99999 укажите 5); основание поможет проверить расчёт позже',
                ),
              ],
            ],

            const SizedBox(height: 10),

            // ── Дата снятия и тип показания ──
            if (widget.bulk == null) ...[
              Row(
                children: [
                  Expanded(
                    child: InkWell(
                      onTap: _loadingHistory || _submitting ? null : _pickDate,
                      borderRadius: BorderRadius.circular(12),
                      child: InputDecorator(
                        decoration: InputDecoration(
                          labelText: 'Дата снятия',
                          isDense: true,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        child: Row(
                          children: [
                            if (_loadingHistory)
                              const SizedBox.square(
                                dimension: 15,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            else
                              const Icon(Icons.calendar_today_rounded, size: 15),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                MeterUiHelper.formatIsoDateRu(
                                  MeterUiHelper.toIsoDate(_readingDate),
                                ),
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 13),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      isExpanded: true,
                      initialValue: _readingType,
                      isDense: true,
                      decoration: InputDecoration(
                        labelText: 'Тип',
                        isDense: true,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      items: const [
                        DropdownMenuItem(
                          value: 'current',
                          child: Text('Текущее'),
                        ),
                        DropdownMenuItem(
                          value: 'control',
                          child: Text('Контрольное'),
                        ),
                        DropdownMenuItem(
                          value: 'verification',
                          child: Text('Поверочное'),
                        ),
                      ],
                      onChanged: (v) {
                        if (v != null) setState(() => _readingType = v);
                      },
                    ),
                  ),
                ],
              ),
              const MeterFieldHint(
                'Дата фактического снятия. Тип: «Текущее» — обычная сдача; «Контрольное» — обход сотрудника или правка показания, уже ушедшего в ГИС ЖКХ',
              ),
            ],

            const SizedBox(height: 10),

            TextField(
              controller: _noteCtrl,
              decoration: InputDecoration(
                labelText: 'Примечание (необязательно)',
                helperText: 'Комментарий к записи (например, передано по телефону или по фото)',
                helperMaxLines: 2,
                isDense: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),

            if (_refreshing) const LinearProgressIndicator(),
            if (_remoteWarning != null) ...[
              Text(_remoteWarning!, style: TextStyle(color: red)),
              if (!_removed)
                TextButton(onPressed: _refreshing ? null : _refresh, child: const Text('Обновить прибор')),
            ],
            if (_submitError != null) ...[
              const SizedBox(height: 10),
              Text(
                _submitError!,
                style: TextStyle(
                  color: red,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],

            const SizedBox(height: 16),

            FilledButton.icon(
              key: const Key('meter_reading_submit_btn'),
              onPressed: calc.canSubmit ? () => _submit(calc) : null,
              icon: _submitting
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.check_rounded, size: 18),
              label: Text(
                _submitting ? 'Сохранение…' : 'Сохранить показание',
              ),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(46),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
            const MeterActionHint(
              'Сохранит показание в историю и рассчитает расход; суммы в кассе и чеках не меняет',
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  String _buildDeltaSummaryText(_LiveComputation calc, String unit) {
    if (_tariffCount <= 1) {
      final d = calc.t1.delta;
      return 'Расход (Δ): ${d != null ? d.toDisplayString() : '—'} $unit';
    }
    final parts = <String>[];
    if (calc.t1.delta != null) parts.add('Т1: ${calc.t1.delta!.toDisplayString()}');
    if (calc.t2.delta != null) parts.add('Т2: ${calc.t2.delta!.toDisplayString()}');
    if (calc.t3.delta != null) parts.add('Т3: ${calc.t3.delta!.toDisplayString()}');
    return 'Расход (Δ): ${calc.totalDelta!.toDisplayString()} $unit (${parts.join(' · ')})';
  }
}

class _TariffEval {
  final bool empty;
  final MeterNumber? parsed;
  final MeterNumber? delta;
  final String? error;
  final bool isDecreaseError;

  const _TariffEval({
    this.empty = false,
    this.parsed,
    this.delta,
    this.error,
    this.isDecreaseError = false,
  });
}

class _LiveComputation {
  final _TariffEval t1;
  final _TariffEval t2;
  final _TariffEval t3;
  final List<String> errors;
  final bool hasDecrease;
  final MeterNumber? totalDelta;
  final String? spikeWarning;
  final bool canSubmit;

  const _LiveComputation({
    required this.t1,
    required this.t2,
    required this.t3,
    required this.errors,
    required this.hasDecrease,
    required this.totalDelta,
    required this.spikeWarning,
    required this.canSubmit,
  });
}
