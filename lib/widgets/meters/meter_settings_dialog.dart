/// Диалог настроек модуля приборов учёта (`GET/PUT /api/v1/meters/settings`).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/meter_models.dart';
import '../../providers/meter_providers.dart';
import '../../services/meter_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/meter_number.dart';
import '../../utils/realtime_screen_mixin.dart';
import '../live_conflict_guard.dart';
import 'meter_help_sheet.dart';

Future<MeterSettingsModel?> showMeterSettingsDialog(BuildContext context) {
  return showDialog<MeterSettingsModel>(
    context: context,
    builder: (_) => const _MeterSettingsDialog(),
  );
}

class _MeterSettingsDialog extends ConsumerStatefulWidget {
  const _MeterSettingsDialog();

  @override
  ConsumerState<_MeterSettingsDialog> createState() =>
      _MeterSettingsDialogState();
}

class _MeterSettingsDialogState extends ConsumerState<_MeterSettingsDialog>
    with RealtimeScreenMixin<_MeterSettingsDialog> {
  int _request = 0;
  bool _refreshing = false;
  late final LiveConflictController _conflict;
  final _warnDaysCtrl = TextEditingController(text: '60');
  final _spikeMultCtrl = TextEditingController(text: '3');
  final _historyMonthsCtrl = TextEditingController(text: '6');
  final _winStartCtrl = TextEditingController(text: '15');
  final _winEndCtrl = TextEditingController(text: '25');
  final Map<String, TextEditingController> _absLimitCtrls = {
    'cold_water': TextEditingController(text: '100'),
    'hot_water': TextEditingController(text: '100'),
    'electricity': TextEditingController(text: '2000'),
    'gas': TextEditingController(text: '500'),
    'heat': TextEditingController(text: '10'),
    'wastewater': TextEditingController(text: '100'),
  };

  bool _residentEnabled = true;
  bool _blockExpired = false;
  bool _loading = true;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _conflict = LiveConflictController(
      entityType: 'meter_settings',
      entityId: 0,
      detectChanges: true,
      readCurrentValues: () => {
        for (final entry in _editors.entries) entry.key: entry.value.text.trim(),
        'resident_submission_enabled': _residentEnabled,
        'block_resident_on_expired_verification': _blockExpired,
      },
      onCleanPatch: (patch) {
        for (final entry in _editors.entries) {
          if (patch.containsKey(entry.key)) entry.value.text = patch[entry.key].toString();
        }
        _residentEnabled = patch['resident_submission_enabled'] ?? _residentEnabled;
        _blockExpired = patch['block_resident_on_expired_verification'] ?? _blockExpired;
      },
    )..addListener(() { if (mounted) setState(() {}); });
    _conflict.resetDirty();
    subscribeRealtime(
      const {'meter_settings'},
      readsFromServer: true,
      onEvents: (_) => _load(),
    );
    _load();
  }

  Map<String, TextEditingController> get _editors => {
    'verification_warn_days': _warnDaysCtrl,
    'spike_multiplier': _spikeMultCtrl,
    'spike_history_months': _historyMonthsCtrl,
    'resident_window_start_day': _winStartCtrl,
    'resident_window_end_day': _winEndCtrl,
    ..._absLimitCtrls,
  };

  @override
  void dispose() {
    _conflict.dispose();
    _warnDaysCtrl.dispose();
    _spikeMultCtrl.dispose();
    _historyMonthsCtrl.dispose();
    _winStartCtrl.dispose();
    _winEndCtrl.dispose();
    for (final c in _absLimitCtrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    final request = ++_request;
    setState(() => _refreshing = true);
    try {
      final settings = await ref.read(meterServiceProvider).getSettings();
      if (!mounted || request != _request) return;
      _conflict.applySnapshot({
        'verification_warn_days': settings.verificationWarnDays.toString(),
        'spike_multiplier': settings.spikeMultiplier,
        'spike_history_months': settings.spikeHistoryMonths.toString(),
        'resident_window_start_day': settings.residentWindowStartDay.toString(),
        'resident_window_end_day': settings.residentWindowEndDay.toString(),
        'resident_submission_enabled': settings.residentSubmissionEnabled,
        'block_resident_on_expired_verification': settings.blockResidentOnExpiredVerification,
        ...settings.absLimits,
      }, version: settings.updatedAt);
      _error = null;
    } catch (e) {
      if (mounted && request == _request) _error = extractMeterError(e).message;
    } finally {
      if (mounted && request == _request) {
        setState(() {
          _refreshing = false;
          _loading = false;
        });
      }
    }
  }

  Future<void> _save() async {
    if (_refreshing || _conflict.hasWarning) return;
    final warnDays = int.tryParse(_warnDaysCtrl.text.trim());
    final spike = MeterNumber.tryParse(_spikeMultCtrl.text, maxFrac: 2);
    final hist = int.tryParse(_historyMonthsCtrl.text.trim());
    final startDay = int.tryParse(_winStartCtrl.text.trim());
    final endDay = int.tryParse(_winEndCtrl.text.trim());

    if (warnDays == null || warnDays < 1 || warnDays > 365) {
      setState(() => _error = 'Порог поверки: от 1 до 365 дней');
      return;
    }
    if (spike == null || !spike.isPositive) {
      setState(() => _error = 'Множитель скачка должен быть > 0');
      return;
    }
    if (hist == null || hist < 1 || hist > 24) {
      setState(() => _error = 'Глубина истории: от 1 до 24 мес.');
      return;
    }
    if (startDay == null ||
        endDay == null ||
        startDay < 1 ||
        startDay > 31 ||
        endDay < 1 ||
        endDay > 31) {
      setState(() => _error = 'Окно передачи жильцом: числа от 1 до 31');
      return;
    }

    final absLimitsPayload = <String, String>{};
    for (final entry in _absLimitCtrls.entries) {
      final parsed = MeterNumber.tryParse(entry.value.text);
      if (parsed == null || !parsed.isPositive) {
        setState(
          () => _error =
              'Предельный расход (${MeterUiHelper.resourceShortLabel(entry.key)}) должен быть > 0',
        );
        return;
      }
      absLimitsPayload[entry.key] = parsed.toApiString();
    }

    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      final updated = await ref.read(meterServiceProvider).updateSettings({
        'verification_warn_days': warnDays,
        'spike_multiplier': spike.toApiString(),
        'spike_history_months': hist,
        'abs_limits': absLimitsPayload,
        'resident_window_start_day': startDay,
        'resident_window_end_day': endDay,
        'resident_submission_enabled': _residentEnabled,
        'block_resident_on_expired_verification': _blockExpired,
      }, ifUnmodifiedSince: _conflict.baseVersion);
      if (mounted) Navigator.of(context).pop(updated);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = extractMeterError(e).message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final red = AppTheme.red(context);
    return AlertDialog(
      title: const Row(
        children: [
          Expanded(child: Text('Настройки приборов учёта')),
          MeterHelpButton(
            initialSection: MeterHelpSection.setup,
            compact: true,
          ),
        ],
      ),
      content: SizedBox(
        width: 400,
        child: _loading
            ? const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              )
            : SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    LiveConflictBanner(controller: _conflict, entityLabel: 'Настройки ПУ'),
                    TextField(
                      controller: _warnDaysCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Предупреждать о поверке за (дней)',
                        helperText:
                            'По умолчанию 60 дней — за этот срок счётчик станет оранжевым и попадёт во вкладку «Поверка»',
                        helperMaxLines: 2,
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _spikeMultCtrl,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            decoration: const InputDecoration(
                              labelText: 'Порог скачка (×)',
                              border: OutlineInputBorder(),
                              isDense: true,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            controller: _historyMonthsCtrl,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(
                              labelText: 'История (мес.)',
                              border: OutlineInputBorder(),
                              isDense: true,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const MeterFieldHint(
                      'Если расход за месяц выше среднего за указанные месяцы более чем в N раз (напр. 3× за 6 мес.), появится жёлтое предупреждение',
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'Кабинет жильца (/jkh)',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                    ),
                    SwitchListTile(
                      value: _residentEnabled,
                      onChanged: (v) => setState(() => _residentEnabled = v),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Разрешить передачу показаний жильцам'),
                      subtitle: const Text(
                        'Включает или временно приостанавливает приём показаний через сайт /jkh',
                        style: TextStyle(fontSize: 11.5),
                      ),
                    ),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _winStartCtrl,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(
                              labelText: 'С числа месяца',
                              border: OutlineInputBorder(),
                              isDense: true,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            controller: _winEndCtrl,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(
                              labelText: 'По число месяца',
                              border: OutlineInputBorder(),
                              isDense: true,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const MeterFieldHint(
                      'Например: 15–25 (обычное окно), 25–5 (переход через конец месяца) или 1–31 (весь месяц)',
                    ),
                    SwitchListTile(
                      value: _blockExpired,
                      onChanged: (v) => setState(() => _blockExpired = v),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Блокировать при просроченной поверке'),
                      subtitle: const Text(
                        'Если включено, жилец не сможет сдать показания по просроченному счётчику и увидит просьбу обратиться в УК',
                        style: TextStyle(fontSize: 11.5),
                      ),
                    ),
                    const SizedBox(height: 6),
                    ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      childrenPadding: const EdgeInsets.only(top: 6, bottom: 4),
                      title: const Text(
                        'Пороги абсолютного расхода (ИПУ)',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      subtitle: const Text(
                        'Верхняя граница расхода за месяц на одну квартиру, выше которой показывается предупреждение',
                        style: TextStyle(fontSize: 11.5),
                      ),
                      children: [
                        for (final code in MeterUiHelper.resourceCodes)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: TextField(
                              controller: _absLimitCtrls[code],
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                decimal: true,
                              ),
                              decoration: InputDecoration(
                                labelText:
                                    '${MeterUiHelper.resourceLabel(code)} (${MeterUiHelper.defaultUnitLabel(code)})',
                                border: const OutlineInputBorder(),
                                isDense: true,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const MeterActionHint(
                      'Кнопка «Сохранить» применит правила для всех сотрудников и кабинета жильца вашей организации',
                      padding: EdgeInsets.only(top: 6),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 8),
                      Text(_error!, style: TextStyle(color: red, fontSize: 12.5)),
                    ],
                  ],
                ),
              ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: (_loading || _saving || _refreshing || _conflict.hasWarning) ? null : _save,
          child: Text(_saving ? 'Сохранение…' : 'Сохранить'),
        ),
      ],
    );
  }
}
