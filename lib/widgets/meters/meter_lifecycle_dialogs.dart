/// Диалоги быстрого жизненного цикла ПУ из кассы и реестра:
/// - [showQuickCreateMeterSheet] — быстрое добавление ИПУ лицевого счёта;
/// - [showVerifyMeterDialog] — фиксация поверки (+ опционально поверочное показание);
/// - [showReplaceMeterDialog] — атомарная 1-шаговая замена ПУ.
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
import 'meter_help_sheet.dart';

// ─────────────────────────── Быстрое создание ИПУ для ЛС ───────────────────────────

Future<MeterModel?> showQuickCreateMeterSheet(
  BuildContext context, {
  required int accountId,
  int? locationId,
  String? accountNumber,
}) {
  return showModalBottomSheet<MeterModel>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Theme.of(context).colorScheme.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(
        top: Radius.circular(AppTheme.sheetCornerRadius),
      ),
    ),
    builder: (_) => _QuickCreateMeterSheet(
      accountId: accountId,
      locationId: locationId,
      accountNumber: accountNumber,
    ),
  );
}

class _QuickCreateMeterSheet extends ConsumerStatefulWidget {
  final int accountId;
  final int? locationId;
  final String? accountNumber;

  const _QuickCreateMeterSheet({
    required this.accountId,
    this.locationId,
    this.accountNumber,
  });

  @override
  ConsumerState<_QuickCreateMeterSheet> createState() =>
      _QuickCreateMeterSheetState();
}

class _QuickCreateMeterSheetState
    extends ConsumerState<_QuickCreateMeterSheet> {
  String _resource = 'cold_water';
  int _tariffCount = 1;
  final _serialCtrl = TextEditingController();
  final _brandCtrl = TextEditingController();
  final _modelCtrl = TextEditingController();
  final _intervalCtrl = TextEditingController(text: '6');
  final _baseT1Ctrl = TextEditingController();
  final _baseT2Ctrl = TextEditingController();
  final _baseT3Ctrl = TextEditingController();

  DateTime _commissioningDate = DateTime.now();
  DateTime? _lastVerificationDate;
  bool _submitting = false;
  String? _error;

  @override
  void dispose() {
    _serialCtrl.dispose();
    _brandCtrl.dispose();
    _modelCtrl.dispose();
    _intervalCtrl.dispose();
    _baseT1Ctrl.dispose();
    _baseT2Ctrl.dispose();
    _baseT3Ctrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final serial = _serialCtrl.text.trim();
    final brand = _brandCtrl.text.trim();
    final model = _modelCtrl.text.trim();
    if (serial.isEmpty || brand.isEmpty || model.isEmpty) {
      setState(() => _error = 'Заполните заводской номер, марку и модель ПУ');
      return;
    }

    MeterNumber? baseT1;
    MeterNumber? baseT2;
    MeterNumber? baseT3;
    if (_baseT1Ctrl.text.trim().isNotEmpty) {
      baseT1 = MeterNumber.tryParse(_baseT1Ctrl.text);
      if (baseT1 == null) {
        setState(() => _error = 'Неверный формат базового показания Т1');
        return;
      }
    }
    if (_resource == 'electricity' && _tariffCount >= 2 && _baseT2Ctrl.text.trim().isNotEmpty) {
      baseT2 = MeterNumber.tryParse(_baseT2Ctrl.text);
      if (baseT2 == null) {
        setState(() => _error = 'Неверный формат базового показания Т2');
        return;
      }
    }
    if (_resource == 'electricity' && _tariffCount >= 3 && _baseT3Ctrl.text.trim().isNotEmpty) {
      baseT3 = MeterNumber.tryParse(_baseT3Ctrl.text);
      if (baseT3 == null) {
        setState(() => _error = 'Неверный формат базового показания Т3');
        return;
      }
    }

    setState(() {
      _submitting = true;
      _error = null;
    });

    try {
      final interval = int.tryParse(_intervalCtrl.text.trim());
      final service = ref.read(meterServiceProvider);
      final created = await service.createMeter({
        'meter_kind': 'individual',
        'location_id': ?widget.locationId,
        'serial_number': serial,
        'brand': brand,
        'model': model,
        'tariff_count': _resource == 'electricity' ? _tariffCount : 1,
        'commissioning_date': MeterUiHelper.toIsoDate(_commissioningDate),
        if (_lastVerificationDate != null)
          'last_verification_date':
              MeterUiHelper.toIsoDate(_lastVerificationDate!),
        if (interval != null && interval >= 1 && interval <= 20)
          'verification_interval_years': interval,
        'resources': [
          {
            'resource': _resource,
            'is_primary': true,
            if (baseT1 != null) 'base_value_t1': baseT1.toApiString(),
            if (baseT2 != null) 'base_value_t2': baseT2.toApiString(),
            if (baseT3 != null) 'base_value_t3': baseT3.toApiString(),
            if (baseT1 != null)
              'base_reading_date': MeterUiHelper.toIsoDate(_commissioningDate),
          },
        ],
        'accounts': [
          {'account_id': widget.accountId, 'is_primary': true},
        ],
      });
      if (mounted) Navigator.of(context).pop(created);
    } catch (e) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _error = extractMeterError(e).message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final red = AppTheme.red(context);
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(18, 14, 18, 22),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    widget.accountNumber != null
                        ? 'Новый ИПУ · Л/С ${widget.accountNumber}'
                        : 'Новый индивидуальный ПУ',
                    style: const TextStyle(
                      fontSize: 16.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const MeterHelpButton(
                  initialSection: MeterHelpSection.meters,
                  compact: true,
                ),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              isExpanded: true,
              initialValue: _resource,
              decoration: InputDecoration(
                labelText: 'Коммунальный ресурс *',
                helperText: 'Какую услугу считает прибор (для электроэнергии откроется выбор тарифов)',
                helperMaxLines: 2,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              items: [
                for (final code in MeterUiHelper.resourceCodes)
                  DropdownMenuItem(
                    value: code,
                    child: Text(MeterUiHelper.resourceLabel(code)),
                  ),
              ],
              onChanged: (v) {
                if (v != null) {
                  setState(() {
                    _resource = v;
                    if (_resource != 'electricity') _tariffCount = 1;
                  });
                }
              },
            ),
            if (_resource == 'electricity') ...[
              const SizedBox(height: 10),
              SegmentedButton<int>(
                segments: const [
                  ButtonSegment(value: 1, label: Text('1 тариф')),
                  ButtonSegment(value: 2, label: Text('2 тарифа')),
                  ButtonSegment(value: 3, label: Text('3 тарифа')),
                ],
                selected: {_tariffCount},
                onSelectionChanged: (s) =>
                    setState(() => _tariffCount = s.first),
              ),
            ],
            const SizedBox(height: 10),
            TextField(
              key: const Key('quick_meter_serial_field'),
              controller: _serialCtrl,
              decoration: InputDecoration(
                labelText: 'Заводской номер *',
                helperText: 'Точно как в паспорте прибора, без лишних пробелов',
                helperMaxLines: 2,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const Key('quick_meter_brand_field'),
                    controller: _brandCtrl,
                    decoration: InputDecoration(
                      labelText: 'Марка *',
                      hintText: 'Напр. Бетар',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    key: const Key('quick_meter_model_field'),
                    controller: _modelCtrl,
                    decoration: InputDecoration(
                      labelText: 'Модель *',
                      hintText: 'Напр. СГВ-15',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const MeterFieldHint(
              'Марка и модель из паспорта прибора — обязательны для выгрузки в ГИС ЖКХ',
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: InkWell(
                    onTap: () async {
                      final d = await showDatePicker(
                        context: context,
                        initialDate: _lastVerificationDate ?? DateTime.now(),
                        firstDate: DateTime(2000),
                        lastDate: DateTime.now().add(const Duration(days: 365)),
                      );
                      if (d != null && mounted) {
                        setState(() => _lastVerificationDate = d);
                      }
                    },
                    child: InputDecorator(
                      decoration: InputDecoration(
                        labelText: 'Дата поверки',
                        isDense: true,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: Text(
                        _lastVerificationDate != null
                            ? MeterUiHelper.formatIsoDateRu(
                                MeterUiHelper.toIsoDate(_lastVerificationDate!),
                              )
                            : 'Не указана',
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                SizedBox(
                  width: 120,
                  child: TextField(
                    controller: _intervalCtrl,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: 'МПИ (лет)',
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
              'Дата поверки и МПИ (лет) нужны, чтобы программа вовремя предупредила об окончании срока поверки',
            ),
            const SizedBox(height: 10),
            InkWell(
              onTap: () async {
                final d = await showDatePicker(
                  context: context,
                  initialDate: _commissioningDate,
                  firstDate: DateTime(2000),
                  lastDate: DateTime.now().add(const Duration(days: 365)),
                );
                if (d != null && mounted) {
                  setState(() => _commissioningDate = d);
                }
              },
              child: InputDecorator(
                decoration: InputDecoration(
                  labelText: 'Дата ввода в эксплуатацию',
                  isDense: true,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: Text(
                  MeterUiHelper.formatIsoDateRu(
                    MeterUiHelper.toIsoDate(_commissioningDate),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _baseT1Ctrl,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                labelText: _tariffCount > 1
                    ? 'Базовое показание Т1 (необяз.)'
                    : 'Базовое показание (необяз.)',
                isDense: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
            if (_resource == 'electricity' && _tariffCount >= 2) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _baseT2Ctrl,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      decoration: InputDecoration(
                        labelText: 'Базовое Т2',
                        isDense: true,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                  ),
                  if (_tariffCount >= 3) ...[
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _baseT3Ctrl,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: InputDecoration(
                          labelText: 'Базовое Т3',
                          isDense: true,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(
                _error!,
                style: TextStyle(
                  color: red,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
            const SizedBox(height: 14),
            FilledButton.icon(
              key: const Key('quick_meter_submit_btn'),
              onPressed: _submitting ? null : _submit,
              icon: _submitting
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.add_rounded, size: 18),
              label: Text(_submitting ? 'Создание…' : 'Добавить ПУ'),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(44),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
            const MeterActionHint(
              'Добавит квартирный счётчик и сразу привяжет его к текущему лицевому счёту',
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────── Диалог поверки ПУ ───────────────────────────

Future<MeterVerifyResult?> showVerifyMeterDialog(
  BuildContext context, {
  required MeterModel meter,
}) {
  return showDialog<MeterVerifyResult>(
    context: context,
    builder: (_) => _VerifyMeterDialog(meter: meter),
  );
}

class _VerifyMeterDialog extends ConsumerStatefulWidget {
  final MeterModel meter;

  const _VerifyMeterDialog({required this.meter});

  @override
  ConsumerState<_VerifyMeterDialog> createState() => _VerifyMeterDialogState();
}

/// Поверка и замена опираются на состояние старого ПУ. При смене прибора
/// или последнего показания нужно ещё раз проверить введённые значения.
abstract class _MeterOperationState<T extends ConsumerStatefulWidget>
    extends ConsumerState<T> with RealtimeScreenMixin<T> {
  late MeterModel _meter;
  int _revision = 0;
  bool _busy = false;
  bool _unavailable = false;
  bool _review = false;
  String? _warning;

  bool get _blocked => _busy || _warning != null || _review || !_meter.isActive;

  void _watchMeter(MeterModel initial) {
    _meter = initial;
    subscribeRealtime(
      const {'meter', 'meter_value'},
      where: (event) => affectsMeter(event, _meter.id),
      readsFromServer: true,
      onEvents: (events) {
        if (_unavailable) return;
        if (events.any((event) =>
            event.entityType == 'meter' && event.action == RealtimeAction.delete &&
            event.affectsId(_meter.id))) {
          ++_revision;
          setState(() {
            _unavailable = true;
            _busy = false;
            _warning = 'Прибор удалён. Операция недоступна.';
          });
          return;
        }
        _refresh();
      },
    );
  }

  Object _inputs(MeterModel meter) {
    final res = meter.primaryResource;
    return (
      meter.serialNumber, meter.brand, meter.model, meter.status,
      meter.locationId, meter.lastVerificationDate,
      meter.verificationIntervalYears, meter.tariffCount,
      res?.id, res?.resource, res?.lastKnownDate,
      res?.lastKnownT1, res?.lastKnownT2, res?.lastKnownT3,
    );
  }

  void _mergeDefaults(MeterModel next);

  void _mergeText(TextEditingController controller, String before, String after) {
    if (before != after && controller.text == before) controller.text = after;
  }

  Future<void> _refresh() async {
    final revision = ++_revision;
    setState(() => _busy = true);
    try {
      final next = await ref.read(meterServiceProvider).getMeter(_meter.id);
      if (!mounted || revision != _revision) return;
      setState(() {
        if (_inputs(_meter) != _inputs(next)) {
          _mergeDefaults(next);
          _review = true;
        }
        _meter = next;
        _warning = null;
        _busy = false;
      });
    } catch (error) {
      if (!mounted || revision != _revision) return;
      final reason = extractMeterError(error);
      setState(() {
        _busy = false;
        _unavailable = reason.statusCode == 404 || reason.statusCode == 410;
        _warning = _unavailable ? 'Прибор больше недоступен.' : reason.message;
      });
    }
  }

  Widget _reviewBanner() {
    if (_busy) return const LinearProgressIndicator();
    if (_warning != null || !_meter.isActive) {
      return Column(children: [
        Text(_warning ?? 'Прибор переведён в архив.',
            style: TextStyle(color: AppTheme.red(context))),
        if (!_unavailable && _warning != null)
          TextButton(onPressed: _refresh, child: const Text('Обновить прибор')),
      ]);
    }
    final resource = _meter.primaryResource;
    final values = [resource?.lastKnownT1, resource?.lastKnownT2,
        resource?.lastKnownT3].whereType<String>().join(' / ');
    return Column(children: [
      const Text('Данные прибора изменились. Проверьте введённые значения.'),
      if (values.isNotEmpty) Text('Последние показания — $values'),
      TextButton(
        onPressed: () => setState(() => _review = false),
        child: const Text('Данные проверены'),
      ),
    ]);
  }
}

class _VerifyMeterDialogState extends _MeterOperationState<_VerifyMeterDialog> {
  DateTime _verificationDate = DateTime.now();
  late final TextEditingController _intervalCtrl;
  final _valueT1Ctrl = TextEditingController();
  final _valueT2Ctrl = TextEditingController();
  final _valueT3Ctrl = TextEditingController();
  final _noteCtrl = TextEditingController();
  bool _submitting = false;
  String? _error;

  int get _tariffCount {
    final res = _meter.primaryResource;
    return res != null ? _meter.effectiveTariffCountFor(res) : 1;
  }

  @override
  void _mergeDefaults(MeterModel next) {
    _mergeText(_intervalCtrl, (_meter.verificationIntervalYears ?? 6).toString(),
        (next.verificationIntervalYears ?? 6).toString());
  }

  @override
  void initState() {
    super.initState();
    _watchMeter(widget.meter);
    _intervalCtrl = TextEditingController(
      text: (_meter.verificationIntervalYears ?? 6).toString(),
    );
  }

  @override
  void dispose() {
    _intervalCtrl.dispose();
    _valueT1Ctrl.dispose();
    _valueT2Ctrl.dispose();
    _valueT3Ctrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_blocked) return;
    final interval = int.tryParse(_intervalCtrl.text.trim());
    if (interval == null || interval < 1 || interval > 20) {
      setState(() => _error = 'МПИ должен быть от 1 до 20 лет');
      return;
    }

    List<Map<String, dynamic>>? values;
    final rawVal = _valueT1Ctrl.text.trim();
    if (rawVal.isNotEmpty) {
      final parsed = MeterNumber.tryParse(rawVal);
      if (parsed == null) {
        setState(() => _error = 'Некорректное поверочное показание Т1');
        return;
      }
      MeterNumber? parsedT2;
      MeterNumber? parsedT3;
      if (_tariffCount >= 2) {
        parsedT2 = MeterNumber.tryParse(_valueT2Ctrl.text);
        if (parsedT2 == null) {
          setState(() => _error = 'Укажите корректное поверочное показание Т2');
          return;
        }
      }
      if (_tariffCount >= 3) {
        parsedT3 = MeterNumber.tryParse(_valueT3Ctrl.text);
        if (parsedT3 == null) {
          setState(() => _error = 'Укажите корректное поверочное показание Т3');
          return;
        }
      }
      final res = _meter.primaryResource;
      values = [
        {
          if (res != null && res.id > 0) 'meter_resource_id': res.id,
          'reading_date': MeterUiHelper.toIsoDate(_verificationDate),
          'reading_type': 'verification',
          'value_t1': parsed.toApiString(),
          if (parsedT2 != null) 'value_t2': parsedT2.toApiString(),
          if (parsedT3 != null) 'value_t3': parsedT3.toApiString(),
          'source': 'cashier',
        },
      ];
    }

    setState(() {
      _submitting = true;
      _error = null;
    });

    try {
      final res = await ref.read(meterServiceProvider).verifyMeter(
            _meter.id,
            verificationDate: _verificationDate,
            verificationIntervalYears: interval,
            values: values,
            note: _noteCtrl.text,
          );
      if (mounted) Navigator.of(context).pop(res);
    } catch (e) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _error = extractMeterError(e).message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final red = AppTheme.red(context);
    return AlertDialog(
      title: Row(
        children: [
          Expanded(
            child: Text('Поверка ПУ № ${_meter.serialNumber}'),
          ),
          const MeterHelpButton(
            initialSection: MeterHelpSection.meters,
            compact: true,
          ),
        ],
      ),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_blocked) _reviewBanner(),
              InkWell(
                onTap: () async {
                  final d = await showDatePicker(
                    context: context,
                    initialDate: _verificationDate,
                    firstDate: DateTime(2000),
                    lastDate: DateTime.now().add(const Duration(days: 31)),
                  );
                  if (d != null && mounted) {
                    setState(() => _verificationDate = d);
                  }
                },
                child: InputDecorator(
                  decoration: const InputDecoration(
                    labelText: 'Дата поверки *',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  child: Text(
                    MeterUiHelper.formatIsoDateRu(
                      MeterUiHelper.toIsoDate(_verificationDate),
                    ),
                  ),
                ),
              ),
              const MeterFieldHint(
                'Дата проведения поверки из свидетельства — от неё пересчитается срок следующей поверки',
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _intervalCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'Межповерочный интервал (лет) *',
                  helperText: 'Сколько лет действует поверка (напр. 6 для воды, 16 для э/э)',
                  helperMaxLines: 2,
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _valueT1Ctrl,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: _tariffCount > 1
                      ? 'Поверочное показание Т1 (необяз.)'
                      : 'Поверочное показание (необяз.)',
                  helperText: _tariffCount > 1
                      ? 'Цифры с табло на момент поверки (для многотарифного заполните также Т2/Т3)'
                      : 'Цифра на счётчике из акта поверки — запишется в историю показаний',
                  helperMaxLines: 2,
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              if (_tariffCount >= 2) ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const Key('verify_value_t2_field'),
                        controller: _valueT2Ctrl,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: const InputDecoration(
                          labelText: 'Поверочное Т2',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    if (_tariffCount >= 3) ...[
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          key: const Key('verify_value_t3_field'),
                          controller: _valueT3Ctrl,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          decoration: const InputDecoration(
                            labelText: 'Поверочное Т3',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
              const SizedBox(height: 10),
              TextField(
                controller: _noteCtrl,
                decoration: const InputDecoration(
                  labelText: 'Примечание / № свидетельства',
                  helperText: 'Например, номер свидетельства о поверке или записи в ФГИС «Аршин»',
                  helperMaxLines: 2,
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const MeterActionHint(
                'Кнопка «Зафиксировать» обновит дату следующей поверки и при заполнении показания запишет его в историю',
                padding: EdgeInsets.only(top: 8),
              ),
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(
                  _error!,
                  style: TextStyle(color: red, fontSize: 12.5),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: _submitting || _blocked ? null : _submit,
          child: Text(_submitting ? 'Сохранение…' : 'Зафиксировать'),
        ),
      ],
    );
  }
}

// ─────────────────────────── Диалог 1-шаговой замены ПУ ───────────────────────────

Future<MeterReplaceResult?> showReplaceMeterDialog(
  BuildContext context, {
  required MeterModel meter,
}) {
  return showDialog<MeterReplaceResult>(
    context: context,
    builder: (_) => _ReplaceMeterDialog(meter: meter),
  );
}

class _ReplaceMeterDialog extends ConsumerStatefulWidget {
  final MeterModel meter;

  const _ReplaceMeterDialog({required this.meter});

  @override
  ConsumerState<_ReplaceMeterDialog> createState() =>
      _ReplaceMeterDialogState();
}

class _ReplaceMeterDialogState extends _MeterOperationState<_ReplaceMeterDialog> {
  DateTime _replaceDate = DateTime.now();
  String _reason = 'replacement';
  final _finalT1Ctrl = TextEditingController();
  final _finalT2Ctrl = TextEditingController();
  final _finalT3Ctrl = TextEditingController();
  final _newSerialCtrl = TextEditingController();
  late final TextEditingController _newBrandCtrl;
  late final TextEditingController _newModelCtrl;
  late final TextEditingController _newIntervalCtrl;
  final _initT1Ctrl = TextEditingController(text: '0');
  final _initT2Ctrl = TextEditingController(text: '0');
  final _initT3Ctrl = TextEditingController(text: '0');
  bool _submitting = false;
  String? _error;

  int get _tariffCount {
    final res = _meter.primaryResource;
    return res != null ? _meter.effectiveTariffCountFor(res) : 1;
  }

  @override
  void _mergeDefaults(MeterModel next) {
    _mergeText(_newBrandCtrl, _meter.brand, next.brand);
    _mergeText(_newModelCtrl, _meter.model, next.model);
    _mergeText(_newIntervalCtrl, (_meter.verificationIntervalYears ?? 6).toString(),
        (next.verificationIntervalYears ?? 6).toString());
  }

  @override
  void initState() {
    super.initState();
    _watchMeter(widget.meter);
    _newBrandCtrl = TextEditingController(text: _meter.brand);
    _newModelCtrl = TextEditingController(text: _meter.model);
    _newIntervalCtrl = TextEditingController(
      text: (_meter.verificationIntervalYears ?? 6).toString(),
    );
  }

  @override
  void dispose() {
    _finalT1Ctrl.dispose();
    _finalT2Ctrl.dispose();
    _finalT3Ctrl.dispose();
    _newSerialCtrl.dispose();
    _newBrandCtrl.dispose();
    _newModelCtrl.dispose();
    _newIntervalCtrl.dispose();
    _initT1Ctrl.dispose();
    _initT2Ctrl.dispose();
    _initT3Ctrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_blocked) return;
    final serial = _newSerialCtrl.text.trim();
    final brand = _newBrandCtrl.text.trim();
    final model = _newModelCtrl.text.trim();
    if (serial.isEmpty || brand.isEmpty || model.isEmpty) {
      setState(
        () => _error = 'Укажите заводской номер, марку и модель нового ПУ',
      );
      return;
    }

    final primaryRes = _meter.primaryResource;
    final dateIso = MeterUiHelper.toIsoDate(_replaceDate);

    List<Map<String, dynamic>>? finalVals;
    if (_finalT1Ctrl.text.trim().isNotEmpty) {
      final parsed = MeterNumber.tryParse(_finalT1Ctrl.text);
      if (parsed == null) {
        setState(() => _error = 'Некорректное финальное показание Т1');
        return;
      }
      MeterNumber? finalT2;
      MeterNumber? finalT3;
      if (_tariffCount >= 2) {
        finalT2 = MeterNumber.tryParse(_finalT2Ctrl.text);
        if (finalT2 == null) {
          setState(() => _error = 'Укажите корректное финальное показание Т2');
          return;
        }
      }
      if (_tariffCount >= 3) {
        finalT3 = MeterNumber.tryParse(_finalT3Ctrl.text);
        if (finalT3 == null) {
          setState(() => _error = 'Укажите корректное финальное показание Т3');
          return;
        }
      }
      finalVals = [
        {
          if (primaryRes != null && primaryRes.id > 0)
            'meter_resource_id': primaryRes.id,
          'reading_date': dateIso,
          'reading_type': 'current',
          'value_t1': parsed.toApiString(),
          if (finalT2 != null) 'value_t2': finalT2.toApiString(),
          if (finalT3 != null) 'value_t3': finalT3.toApiString(),
          'source': 'cashier',
        },
      ];
    }

    List<Map<String, dynamic>>? initVals;
    if (_initT1Ctrl.text.trim().isNotEmpty) {
      final parsed = MeterNumber.tryParse(_initT1Ctrl.text);
      if (parsed == null) {
        setState(() => _error = 'Некорректное начальное показание Т1');
        return;
      }
      MeterNumber? initT2;
      MeterNumber? initT3;
      if (_tariffCount >= 2) {
        initT2 = MeterNumber.tryParse(_initT2Ctrl.text);
        if (initT2 == null) {
          setState(() => _error = 'Укажите корректное начальное показание Т2');
          return;
        }
      }
      if (_tariffCount >= 3) {
        initT3 = MeterNumber.tryParse(_initT3Ctrl.text);
        if (initT3 == null) {
          setState(() => _error = 'Укажите корректное начальное показание Т3');
          return;
        }
      }
      initVals = [
        {
          if (primaryRes != null) 'resource': primaryRes.resource,
          'reading_date': dateIso,
          'reading_type': 'base',
          'value_t1': parsed.toApiString(),
          if (initT2 != null) 'value_t2': initT2.toApiString(),
          if (initT3 != null) 'value_t3': initT3.toApiString(),
          'source': 'cashier',
        },
      ];
    }

    setState(() {
      _submitting = true;
      _error = null;
    });

    try {
      final interval = int.tryParse(_newIntervalCtrl.text.trim());
      final res = await ref.read(meterServiceProvider).replaceMeter(
        _meter.id,
        {
          'replace_date': dateIso,
          'archive_reason': _reason,
          'final_values': ?finalVals,
          'new_serial_number': serial,
          'new_brand': brand,
          'new_model': model,
          'new_commissioning_date': dateIso,
          'new_last_verification_date': dateIso,
          if (interval != null && interval >= 1 && interval <= 20)
            'new_verification_interval_years': interval,
          'initial_values': ?initVals,
        },
      );
      if (mounted) Navigator.of(context).pop(res);
    } catch (e) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _error = extractMeterError(e).message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final red = AppTheme.red(context);
    return AlertDialog(
      title: Row(
        children: [
          Expanded(
            child: Text('Замена ПУ № ${_meter.serialNumber}'),
          ),
          const MeterHelpButton(
            initialSection: MeterHelpSection.meters,
            compact: true,
          ),
        ],
      ),
      content: SizedBox(
        width: 410,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_blocked) _reviewBanner(),
              Row(
                children: [
                  Expanded(
                    child: InkWell(
                      onTap: () async {
                        final d = await showDatePicker(
                          context: context,
                          initialDate: _replaceDate,
                          firstDate: DateTime(2000),
                          lastDate: DateTime.now().add(const Duration(days: 31)),
                        );
                        if (d != null && mounted) {
                          setState(() => _replaceDate = d);
                        }
                      },
                      child: InputDecorator(
                        decoration: const InputDecoration(
                          labelText: 'Дата замены',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                        child: Text(
                          MeterUiHelper.formatIsoDateRu(
                            MeterUiHelper.toIsoDate(_replaceDate),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      isExpanded: true,
                      initialValue: _reason,
                      isDense: true,
                      decoration: const InputDecoration(
                        labelText: 'Причина',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      items: [
                        for (final code in MeterUiHelper.archiveReasonCodes)
                          DropdownMenuItem(
                            value: code,
                            child: Text(
                              MeterUiHelper.archiveReasonLabel(code),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: (v) {
                        if (v != null) setState(() => _reason = v);
                      },
                    ),
                  ),
                ],
              ),
              const MeterFieldHint(
                'Дата акта замены и причина снятия старого прибора (старый ПУ автоматически уйдёт в архив)',
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _finalT1Ctrl,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: _tariffCount > 1
                      ? 'Финальное показание Т1 старого ПУ'
                      : 'Финальное показание старого ПУ',
                  hintText: _meter.primaryResource?.lastKnownT1 != null
                      ? 'Прошлое: ${MeterUiHelper.displayNumber(_meter.primaryResource!.lastKnownT1)}'
                      : null,
                  helperText: 'Конечная цифра снятого счётчика из акта демонтажа',
                  helperMaxLines: 2,
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              if (_tariffCount >= 2) ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const Key('replace_final_t2_field'),
                        controller: _finalT2Ctrl,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: InputDecoration(
                          labelText: 'Финальное Т2',
                          hintText:
                              _meter.primaryResource?.lastKnownT2 != null
                                  ? MeterUiHelper.displayNumber(
                                      _meter.primaryResource!.lastKnownT2,
                                    )
                                  : null,
                          border: const OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    if (_tariffCount >= 3) ...[
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          key: const Key('replace_final_t3_field'),
                          controller: _finalT3Ctrl,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          decoration: InputDecoration(
                            labelText: 'Финальное Т3',
                            hintText: widget
                                        .meter.primaryResource?.lastKnownT3 !=
                                    null
                                ? MeterUiHelper.displayNumber(
                                    _meter.primaryResource!.lastKnownT3,
                                  )
                                : null,
                            border: const OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
              const SizedBox(height: 12),
              const Text(
                'Новый прибор учёта',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _newSerialCtrl,
                decoration: const InputDecoration(
                  labelText: 'Заводской номер нового ПУ *',
                  helperText: 'Номер нового счётчика из паспорта — привяжется к той же квартире и ресурсу',
                  helperMaxLines: 2,
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _newBrandCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Марка *',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _newModelCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Модель *',
                        border: OutlineInputBorder(),
                        isDense: true,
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
                      controller: _initT1Ctrl,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      decoration: InputDecoration(
                        labelText: _tariffCount > 1
                            ? 'Начальное Т1'
                            : 'Начальное показание',
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 110,
                    child: TextField(
                      controller: _newIntervalCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'МПИ (лет)',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                ],
              ),
              if (_tariffCount >= 2) ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const Key('replace_init_t2_field'),
                        controller: _initT2Ctrl,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: const InputDecoration(
                          labelText: 'Начальное Т2',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    if (_tariffCount >= 3) ...[
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          key: const Key('replace_init_t3_field'),
                          controller: _initT3Ctrl,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          decoration: const InputDecoration(
                            labelText: 'Начальное Т3',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
              const MeterFieldHint(
                'Начальные показания нового счётчика (обычно 0 или цифра из акта опломбирования) и его МПИ в годах',
              ),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: AppTheme.orange(context).withAlpha(20),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: AppTheme.orange(context).withAlpha(90),
                  ),
                ),
                child: Text(
                  'Памятка по ГИС ЖКХ: кнопка «Заменить ПУ» закроет старый счётчик и создаст новый. '
                  'Если у старого счётчика был номер ГИС, не забудьте затем вручную архивировать его в ЛК ГИС ЖКХ (появится во вкладке «ГИС: действия»).',
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.32,
                    color: AppTheme.orange(context),
                  ),
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(
                  _error!,
                  style: TextStyle(color: red, fontSize: 12.5),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: _submitting || _blocked ? null : _submit,
          child: Text(_submitting ? 'Замена…' : 'Заменить ПУ'),
        ),
      ],
    );
  }
}
