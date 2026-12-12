/// 4-вкладочная iOS-шторка управления Цифровым двойником и телеметрией котельной:
/// 1) «Замер смены» — ручной ввод T/P/G для котельных без контроллеров;
/// 2) «Уставки» — выбор температурного графика (95/70, 105/70, 115/70), порогов давления/подпитки/КПД;
/// 3) «Контроллеры» — выпуск `X-Telemetry-Key` для ОВЕН / ЛЭРС / JSON API + готовый пример интеграции;
/// 4) «Схема 2.5D/3D» — переключение авто-мнемосхемы и кастомной 3D-подложки.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../models/telemetry_models.dart';
import '../../../providers/boiler_digital_twin_provider.dart';
import '../../../services/telemetry_service.dart';
import '../../../utils/app_theme.dart';
import '../../ios_ui.dart';

Future<void> showTelemetrySettingsSheet(
  BuildContext context, {
  required int boilerHouseId,
  required BoilerDigitalTwinModel twin,
  int initialTab = 0,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    constraints: const BoxConstraints(maxWidth: 720),
    builder: (_) => TelemetrySettingsSheet(
      boilerHouseId: boilerHouseId,
      twin: twin,
      initialTab: initialTab,
    ),
  );
}

class TelemetrySettingsSheet extends ConsumerStatefulWidget {
  final int boilerHouseId;
  final BoilerDigitalTwinModel twin;
  final int initialTab;

  const TelemetrySettingsSheet({
    super.key,
    required this.boilerHouseId,
    required this.twin,
    this.initialTab = 0,
  });

  @override
  ConsumerState<TelemetrySettingsSheet> createState() => _TelemetrySettingsSheetState();
}

class _TelemetrySettingsSheetState extends ConsumerState<TelemetrySettingsSheet>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;

  // Вкладка 1: Замер смены
  late final TextEditingController _tSupCtrl;
  late final TextEditingController _pSupCtrl;
  late final TextEditingController _gSupCtrl;
  late final TextEditingController _tRetCtrl;
  late final TextEditingController _pRetCtrl;
  late final TextEditingController _gRetCtrl;
  late final TextEditingController _pGasCtrl;
  late final TextEditingController _gGasCtrl;
  late final TextEditingController _tOutCtrl;

  // Вкладка 2: Уставки и график
  late String _curveCode;
  late String _pressureUnit;
  late final TextEditingController _minGasCtrl;
  late final TextEditingController _maxMakeupCtrl;
  late final TextEditingController _targetEffCtrl;
  late final TextEditingController _tempDevCtrl;
  late final TextEditingController _escalationMinCtrl;
  late bool _autoIncident;
  late bool _pushOnAlarm;
  late bool _pushOnCritical;

  // Вкладка 3: Контроллеры
  List<BoilerTelemetryDeviceModel> _devices = const [];
  bool _loadingDevices = true;
  String? _newlyCreatedKey;
  final _devNameCtrl = TextEditingController(text: 'Шкаф ОВЕН ПЛК210');
  String _devProfile = 'owen_cloud';

  // Вкладка 4: Режим схемы
  late String _visualMode;
  late final TextEditingController _customUrlCtrl;

  // Вкладка 5: Дооснащение (4 этапа)
  BoilerTelemetryCommissioningModel? _commissioning;
  int _commStage = 1;
  List<CommissioningPointModel> _commPoints = const [];
  final _commNotesCtrl = TextEditingController();
  bool _loadingComm = true;

  // Вкладка 6: Качество данных (Data Quality)
  TelemetryDataQualityModel? _dataQuality;
  bool _loadingDq = true;
  bool _sendingTestPacket = false;

  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 6, vsync: this, initialIndex: widget.initialTab.clamp(0, 5));
    final l = widget.twin.latest;
    final c = widget.twin.config;

    _tSupCtrl = TextEditingController(text: l?.supplyTempC?.toStringAsFixed(1) ?? '65.0');
    _pSupCtrl = TextEditingController(text: l?.supplyPressureKgf?.toStringAsFixed(2) ?? '6.20');
    _gSupCtrl = TextEditingController(text: l?.supplyFlowTH?.toStringAsFixed(1) ?? '230.0');
    _tRetCtrl = TextEditingController(text: l?.returnTempC?.toStringAsFixed(1) ?? '50.0');
    _pRetCtrl = TextEditingController(text: l?.returnPressureKgf?.toStringAsFixed(2) ?? '4.80');
    _gRetCtrl = TextEditingController(text: l?.returnFlowTH?.toStringAsFixed(1) ?? '228.5');
    _pGasCtrl = TextEditingController(text: l?.gasPressureKgf?.toStringAsFixed(2) ?? '1.85');
    _gGasCtrl = TextEditingController(text: l?.gasFlowM3H?.toStringAsFixed(1) ?? '335.0');
    _tOutCtrl = TextEditingController(text: l?.outdoorTempC?.toStringAsFixed(1) ?? '5.0');

    _curveCode = c.tempCurveCode;
    _pressureUnit = c.pressureUnit;
    _minGasCtrl = TextEditingController(text: c.minGasPressureKgf.toStringAsFixed(2));
    _maxMakeupCtrl = TextEditingController(text: c.maxMakeupFlowTH.toStringAsFixed(1));
    _targetEffCtrl = TextEditingController(text: c.targetEfficiencyPct.toStringAsFixed(0));
    _tempDevCtrl = TextEditingController(text: c.tempDeviationWarnC.toStringAsFixed(1));
    _escalationMinCtrl =
        TextEditingController(text: (c.escalationDelaySec / 60.0).round().clamp(1, 120).toString());
    _autoIncident = c.autoCreateIncident;
    _pushOnAlarm = c.pushOnAlarm;
    _pushOnCritical = c.pushOnCritical;

    _visualMode = c.twinVisualMode;
    _customUrlCtrl = TextEditingController(text: c.customSchematicUrl ?? '');

    _loadDevices();
    _loadCommissioning();
    _loadDataQuality();
  }

  @override
  void dispose() {
    _tabs.dispose();
    for (final ctrl in [
      _tSupCtrl,
      _pSupCtrl,
      _gSupCtrl,
      _tRetCtrl,
      _pRetCtrl,
      _gRetCtrl,
      _pGasCtrl,
      _gGasCtrl,
      _tOutCtrl,
      _minGasCtrl,
      _maxMakeupCtrl,
      _targetEffCtrl,
      _tempDevCtrl,
      _escalationMinCtrl,
      _devNameCtrl,
      _customUrlCtrl,
      _commNotesCtrl,
    ]) {
      ctrl.dispose();
    }
    super.dispose();
  }

  double? _parseNum(TextEditingController c) =>
      double.tryParse(c.text.trim().replaceAll(',', '.'));

  Future<void> _loadDevices() async {
    try {
      final list = await ref
          .read(telemetryServiceProvider)
          .fetchDevices(widget.boilerHouseId);
      if (mounted) {
        setState(() {
          _devices = list;
          _loadingDevices = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loadingDevices = false);
    }
  }

  Future<void> _saveManual() async {
    setState(() => _saving = true);
    final ok = await ref
        .read(boilerDigitalTwinProvider(widget.boilerHouseId).notifier)
        .submitManualMeasurement({
      if (_parseNum(_tSupCtrl) != null) 'supply_temp_c': _parseNum(_tSupCtrl),
      if (_parseNum(_pSupCtrl) != null) 'supply_pressure_kgf': _parseNum(_pSupCtrl),
      if (_parseNum(_gSupCtrl) != null) 'supply_flow_t_h': _parseNum(_gSupCtrl),
      if (_parseNum(_tRetCtrl) != null) 'return_temp_c': _parseNum(_tRetCtrl),
      if (_parseNum(_pRetCtrl) != null) 'return_pressure_kgf': _parseNum(_pRetCtrl),
      if (_parseNum(_gRetCtrl) != null) 'return_flow_t_h': _parseNum(_gRetCtrl),
      if (_parseNum(_pGasCtrl) != null) 'gas_pressure_kgf': _parseNum(_pGasCtrl),
      if (_parseNum(_gGasCtrl) != null) 'gas_flow_m3_h': _parseNum(_gGasCtrl),
      if (_parseNum(_tOutCtrl) != null) 'outdoor_temp_c': _parseNum(_tOutCtrl),
    });
    if (mounted) {
      setState(() => _saving = false);
      if (ok) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Замер смены сохранён и обновлён на схеме')),
        );
        Navigator.of(context).pop();
      }
    }
  }

  Future<void> _saveThresholds() async {
    setState(() => _saving = true);
    final ok = await ref
        .read(boilerDigitalTwinProvider(widget.boilerHouseId).notifier)
        .updateConfig({
      'temp_curve_code': _curveCode,
      'pressure_unit': _pressureUnit,
      if (_parseNum(_minGasCtrl) != null) 'min_gas_pressure_kgf': _parseNum(_minGasCtrl),
      if (_parseNum(_maxMakeupCtrl) != null) 'max_makeup_flow_t_h': _parseNum(_maxMakeupCtrl),
      if (_parseNum(_targetEffCtrl) != null) 'target_efficiency_pct': _parseNum(_targetEffCtrl),
      if (_parseNum(_tempDevCtrl) != null) 'temp_deviation_warn_c': _parseNum(_tempDevCtrl),
      if (_parseNum(_escalationMinCtrl) != null)
        'escalation_delay_sec': ((_parseNum(_escalationMinCtrl)! * 60).round()).clamp(30, 7200),
      'auto_create_incident': _autoIncident,
      'push_on_alarm': _pushOnAlarm,
      'push_on_critical': _pushOnCritical,
    });
    if (mounted) {
      setState(() => _saving = false);
      if (ok) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Уставки и температурный график сохранены')),
        );
      }
    }
  }

  Future<void> _saveVisualMode() async {
    setState(() => _saving = true);
    final ok = await ref
        .read(boilerDigitalTwinProvider(widget.boilerHouseId).notifier)
        .updateConfig({
      'twin_visual_mode': _visualMode,
      'custom_schematic_url': _customUrlCtrl.text.trim().isEmpty ? null : _customUrlCtrl.text.trim(),
    });
    if (mounted) {
      setState(() => _saving = false);
      if (ok) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Режим визуализации сохранён')),
        );
      }
    }
  }

  Future<void> _createDevice() async {
    final name = _devNameCtrl.text.trim();
    if (name.length < 2) return;
    setState(() => _saving = true);
    try {
      final created = await ref.read(telemetryServiceProvider).createDevice(
            widget.boilerHouseId,
            name: name,
            protocolProfile: _devProfile,
          );
      if (mounted) {
        setState(() {
          _newlyCreatedKey = created.plainApiKey;
          _saving = false;
        });
        await _loadDevices();
      }
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка создания контроллера: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final onSurface = theme.colorScheme.onSurface;
    final accent = AppTheme.accent(context);

    return Container(
      key: const ValueKey('telemetry_settings_sheet'),
      height: MediaQuery.sizeOf(context).height * 0.84,
      decoration: BoxDecoration(
        color: theme.scaffoldBackgroundColor,
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(AppTheme.sheetCornerRadius),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 10, bottom: 4),
              child: Container(
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                  color: onSurface.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 12, 8),
              child: Row(
                children: [
                  IosSquircleIcon(
                    icon: Icons.tune_rounded,
                    color: accent,
                    size: 34,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Настройки телеметрии и схемы',
                      style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                    ),
                  ),
                  IosCircleIconButton(
                    icon: Icons.close_rounded,
                    tooltip: 'Закрыть',
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            TabBar(
              controller: _tabs,
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              labelStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
              tabs: const [
                Tab(text: 'Замер смены'),
                Tab(text: 'Уставки и график'),
                Tab(text: 'Контроллеры (API)'),
                Tab(text: 'Схема 2.5D/3D'),
                Tab(text: 'Дооснащение (4 этапа)'),
                Tab(text: 'Качество данных'),
              ],
            ),
            Expanded(
              child: TabBarView(
                controller: _tabs,
                children: [
                  _buildManualTab(accent),
                  _buildThresholdsTab(accent),
                  _buildDevicesTab(accent, onSurface),
                  _buildVisualTab(accent, onSurface),
                  _buildCommissioningTab(accent, onSurface),
                  _buildDataQualityTab(accent, onSurface),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _numField(TextEditingController ctrl, String label, String unit) {
    return TextField(
      controller: ctrl,
      keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
      decoration: InputDecoration(
        labelText: '$label ($unit)',
        isDense: true,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );
  }

  Widget _buildManualTab(Color accent) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const IosSectionHeader('Подача и обратка'),
        IosGlassCard(
          padding: const EdgeInsets.all(12),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(child: _numField(_tSupCtrl, 'T подачи', '°C')),
                  const SizedBox(width: 8),
                  Expanded(child: _numField(_tRetCtrl, 'T обратки', '°C')),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(child: _numField(_pSupCtrl, 'P подачи', 'кгс/см²')),
                  const SizedBox(width: 8),
                  Expanded(child: _numField(_pRetCtrl, 'P обратки', 'кгс/см²')),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(child: _numField(_gSupCtrl, 'G подачи', 'т/ч')),
                  const SizedBox(width: 8),
                  Expanded(child: _numField(_gRetCtrl, 'G обратки', 'т/ч')),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        const IosSectionHeader('Газ и погода'),
        IosGlassCard(
          padding: const EdgeInsets.all(12),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(child: _numField(_pGasCtrl, 'P газа', 'кгс/см²')),
                  const SizedBox(width: 8),
                  Expanded(child: _numField(_gGasCtrl, 'Расход газа', 'м³/ч')),
                ],
              ),
              const SizedBox(height: 10),
              _numField(_tOutCtrl, 'Наружная температура', '°C'),
            ],
          ),
        ),
        const SizedBox(height: 16),
        SizedBox(
          height: 46,
          child: FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: accent,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            ),
            onPressed: _saving ? null : _saveManual,
            icon: const Icon(Icons.check_rounded),
            label: const Text('Сохранить замер смены', style: TextStyle(fontWeight: FontWeight.w600)),
          ),
        ),
      ],
    );
  }

  Widget _buildThresholdsTab(Color accent) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const IosSectionHeader('Температурный график котельной'),
        IosGlassCard(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DropdownButtonFormField<String>(
                initialValue: _curveCode,
                decoration: InputDecoration(
                  labelText: 'График подачи / обратки',
                  isDense: true,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
                items: const [
                  DropdownMenuItem(value: '95_70', child: Text('95 / 70 °C (стандартный)')),
                  DropdownMenuItem(value: '105_70', child: Text('105 / 70 °C')),
                  DropdownMenuItem(value: '115_70', child: Text('115 / 70 °C (высокотемпературный)')),
                ],
                onChanged: (v) {
                  if (v != null) setState(() => _curveCode = v);
                },
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                key: const ValueKey('settings_pressure_unit_dropdown'),
                initialValue: _pressureUnit,
                decoration: InputDecoration(
                  labelText: 'Единицы отображения давления',
                  isDense: true,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
                items: const [
                  DropdownMenuItem(value: 'kgf', child: Text('кгс/см² (по умолчанию РСО)')),
                  DropdownMenuItem(value: 'bar', child: Text('бар (1 кгс/см² = 0,981 бар)')),
                  DropdownMenuItem(value: 'mpa', child: Text('МПа (1 кгс/см² = 0,098 МПа)')),
                ],
                onChanged: (v) {
                  if (v != null) setState(() => _pressureUnit = v);
                },
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(child: _numField(_tempDevCtrl, 'Допуск T подачи', '±°C')),
                  const SizedBox(width: 8),
                  Expanded(child: _numField(_targetEffCtrl, 'Целевой КПД', '%')),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(child: _numField(_maxMakeupCtrl, 'Макс. подпитка', 'т/ч')),
                  const SizedBox(width: 8),
                  Expanded(child: _numField(_minGasCtrl, 'Мин. давление газа', 'кгс/см²')),
                ],
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Автосоздание инцидента при длительной аварии',
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                ),
                subtitle: const Text(
                  'По умолчанию показывается рекомендация и кнопка «Создать инцидент в 1 тап»',
                  style: TextStyle(fontSize: 11.5),
                ),
                value: _autoIncident,
                onChanged: (v) => setState(() => _autoIncident = v),
              ),
              const SizedBox(height: 8),
              _numField(_escalationMinCtrl, 'SLA-эскалация без квитирования', 'мин'),
              const SizedBox(height: 4),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text(
                  'Push-уведомления при Аварии (останов котла / утечка)',
                  style: TextStyle(fontSize: 12.6, fontWeight: FontWeight.w600),
                ),
                value: _pushOnAlarm,
                onChanged: (v) => setState(() => _pushOnAlarm = v),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text(
                  'Push-уведомления при Критической (загазованность / питание)',
                  style: TextStyle(fontSize: 12.6, fontWeight: FontWeight.w600),
                ),
                value: _pushOnCritical,
                onChanged: (v) => setState(() => _pushOnCritical = v),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        SizedBox(
          height: 46,
          child: FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: accent,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            ),
            onPressed: _saving ? null : _saveThresholds,
            icon: const Icon(Icons.save_rounded),
            label: const Text('Сохранить уставки', style: TextStyle(fontWeight: FontWeight.w600)),
          ),
        ),
      ],
    );
  }

  Widget _buildDevicesTab(Color accent, Color onSurface) {
    final ingestUrl = ref.read(telemetryServiceProvider).ingestEndpointAbsoluteUrl;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const IosSectionHeader('Подключить контроллер / шлюз АСУ ТП'),
        IosGlassCard(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _devNameCtrl,
                decoration: InputDecoration(
                  labelText: 'Название шкафа / шлюза',
                  isDense: true,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                initialValue: _devProfile,
                decoration: InputDecoration(
                  labelText: 'Профиль протокола',
                  isDense: true,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
                items: const [
                  DropdownMenuItem(value: 'owen_cloud', child: Text('ОВЕН / OwenCloud (теги T1/T2/P1/P2/G1/Pg)')),
                  DropdownMenuItem(value: 'lers', child: Text('ЛЭРС УЧЁТ / ВКТ-7 (t1/t2/p1/m1/q)')),
                  DropdownMenuItem(value: 'json_standard', child: Text('Универсальный JSON API (MQTT/Modbus-bridge)')),
                ],
                onChanged: (v) {
                  if (v != null) setState(() => _devProfile = v);
                },
              ),
              const SizedBox(height: 10),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: accent,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                onPressed: _saving ? null : _createDevice,
                icon: const Icon(Icons.vpn_key_rounded, size: 17),
                label: const Text('Выпустить X-Telemetry-Key'),
              ),
              if (_newlyCreatedKey != null) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppTheme.green(context).withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppTheme.green(context).withValues(alpha: 0.4)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Сохраните ключ сейчас (показывается 1 раз):',
                        style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 4),
                      SelectableText(
                        _newlyCreatedKey!,
                        style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'POST $ingestUrl\nHeader: X-Telemetry-Key: $_newlyCreatedKey',
                        style: TextStyle(fontSize: 10.5, color: onSurface.withValues(alpha: 0.7)),
                      ),
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton.icon(
                          onPressed: () {
                            Clipboard.setData(ClipboardData(text: _newlyCreatedKey!));
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('API-ключ скопирован')),
                            );
                          },
                          icon: const Icon(Icons.copy_rounded, size: 15),
                          label: const Text('Копировать ключ'),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 14),
        IosSectionHeader('Активные шлюзы (${_devices.length})'),
        if (_loadingDevices)
          const Center(child: Padding(padding: EdgeInsets.all(16), child: CircularProgressIndicator(strokeWidth: 2)))
        else if (_devices.isEmpty)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              'Контроллеры ещё не добавлены. Выпустите ключ выше для онлайн-передачи данных.',
              style: TextStyle(fontSize: 12.5, color: onSurface.withValues(alpha: 0.6)),
            ),
          )
        else
          IosGroupedSection(
            dividerIndent: 16,
            children: [
              for (final d in _devices)
                ListTile(
                  dense: true,
                  title: Text(d.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text(
                    '${d.protocolProfile} • ${d.apiKeyPrefix}… • пакетов: ${d.packetsReceived}${d.isActive ? '' : ' • отозван'}',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                  trailing: d.isActive
                      ? IconButton(
                          tooltip: 'Отозвать ключ',
                          icon: Icon(Icons.block_rounded, color: AppTheme.red(context), size: 18),
                          onPressed: () async {
                            await ref
                                .read(telemetryServiceProvider)
                                .revokeDevice(widget.boilerHouseId, d.id);
                            await _loadDevices();
                          },
                        )
                      : null,
                ),
            ],
          ),
      ],
    );
  }

  Widget _buildVisualTab(Color accent, Color onSurface) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const IosSectionHeader('Визуализация технологической схемы'),
        IosGlassCard(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'auto_25d', label: Text('Авто 3D-разрез')),
                  ButtonSegment(value: 'custom_image', label: Text('Свой 3D-рендер (URL)')),
                ],
                selected: {_visualMode},
                onSelectionChanged: (s) => setState(() => _visualMode = s.first),
              ),
              const SizedBox(height: 10),
              Text(
                _visualMode == 'auto_25d'
                    ? 'Встроенный фотореалистичный 3D-разрез котельной автоматически подбирается под реальное число котлов (1, 2, 3 или 4+) и узлов (Н, П, Г, Э).'
                    : 'Укажите URL собственного 3D-рендера котельной — поверх него будут отображаться те же живые пины и поповеры.',
                style: TextStyle(fontSize: 12, color: onSurface.withValues(alpha: 0.68)),
              ),
              if (_visualMode == 'custom_image') ...[
                const SizedBox(height: 10),
                TextField(
                  controller: _customUrlCtrl,
                  decoration: InputDecoration(
                    labelText: 'URL 3D-иллюстрации котельной (PNG/JPG/WEBP)',
                    isDense: true,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 16),
        SizedBox(
          height: 46,
          child: FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: accent,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            ),
            onPressed: _saving ? null : _saveVisualMode,
            icon: const Icon(Icons.check_rounded),
            label: const Text('Применить режим схемы', style: TextStyle(fontWeight: FontWeight.w600)),
          ),
        ),
      ],
    );
  }

  Future<void> _loadCommissioning() async {
    try {
      final c = await ref.read(telemetryServiceProvider).fetchCommissioning(widget.boilerHouseId);
      if (mounted) {
        setState(() {
          _commissioning = c;
          _commStage = c.currentStage;
          _commPoints = c.points;
          _commNotesCtrl.text = c.hardwareSpecNotes ?? '';
          _loadingComm = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loadingComm = false);
    }
  }

  Future<void> _saveCommissioning() async {
    setState(() => _saving = true);
    try {
      final updated = await ref.read(telemetryServiceProvider).updateCommissioning(
            widget.boilerHouseId,
            currentStage: _commStage,
            points: _commPoints,
            hardwareSpecNotes: _commNotesCtrl.text.trim(),
          );
      if (mounted) {
        setState(() {
          _commissioning = updated;
          _commStage = updated.currentStage;
          _commPoints = updated.points;
          _saving = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Паспорт дооснащения сохранён')),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка сохранения дооснащения: $e')),
        );
      }
    }
  }

  Future<void> _loadDataQuality() async {
    try {
      final dq = await ref.read(telemetryServiceProvider).fetchDataQuality(widget.boilerHouseId);
      if (mounted) {
        setState(() {
          _dataQuality = dq;
          _loadingDq = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loadingDq = false);
    }
  }

  Future<void> _sendTestPacket() async {
    if (_sendingTestPacket) return;
    setState(() => _sendingTestPacket = true);
    try {
      await ref.read(telemetryServiceProvider).sendTestPacket(widget.boilerHouseId);
      await ref.read(boilerDigitalTwinProvider(widget.boilerHouseId).notifier).refresh();
      await _loadDataQuality();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Тестовый пакет успешно принят и обработан')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка отправки тестового пакета: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _sendingTestPacket = false);
    }
  }

  String _nextPointStatus(String current) {
    switch (current) {
      case 'missing':
        return 'planned';
      case 'planned':
        return 'installed';
      case 'installed':
        return 'verified';
      default:
        return 'missing';
    }
  }

  (String, Color) _pointStatusMeta(BuildContext ctx, String st) {
    switch (st) {
      case 'verified':
        return ('Проверен', AppTheme.green(ctx));
      case 'installed':
        return ('Смонтирован', AppTheme.accent(ctx));
      case 'planned':
        return ('В плане', AppTheme.orange(ctx));
      default:
        return ('Нет датчика', Theme.of(ctx).colorScheme.onSurface.withValues(alpha: 0.45));
    }
  }

  Widget _buildCommissioningTab(Color accent, Color onSurface) {
    if (_loadingComm) {
      return const Center(child: CircularProgressIndicator.adaptive());
    }
    const stages = <(int, String)>[
      (1, '01 Обследование'),
      (2, '02 Подбор'),
      (3, '03 Монтаж'),
      (4, '04 Подключена'),
    ];
    final readiness = _commissioning?.readinessPct ?? 0.0;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const IosSectionHeader('4 этапа дооснащения котельной'),
        IosGlassCard(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final (num, title) in stages)
                    ChoiceChip(
                      label: Text(title, style: const TextStyle(fontSize: 11.5)),
                      selected: _commStage == num,
                      onSelected: (_) => setState(() => _commStage = num),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Готовность точек измерения',
                    style: TextStyle(fontSize: 12, color: onSurface.withValues(alpha: 0.7)),
                  ),
                  Text(
                    '${TelemetryFormat.numRu(readiness)}%',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: accent),
                  ),
                ],
              ),
              const SizedBox(height: 5),
              ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(
                  minHeight: 7,
                  value: (readiness / 100.0).clamp(0.0, 1.0),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        const IosSectionHeader('Чек-лист точек измерения (тап — сменить статус)'),
        IosGlassCard(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Column(
            children: [
              for (int i = 0; i < _commPoints.length; i++) ...[
                if (i > 0) Divider(height: 1, color: onSurface.withValues(alpha: 0.08)),
                Builder(
                  builder: (ctx) {
                    final pt = _commPoints[i];
                    final (stLabel, stCol) = _pointStatusMeta(ctx, pt.status);
                    return ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(pt.label, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                      subtitle: Text(pt.group, style: TextStyle(fontSize: 11, color: onSurface.withValues(alpha: 0.55))),
                      trailing: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: stCol.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          stLabel,
                          style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: stCol),
                        ),
                      ),
                      onTap: () {
                        HapticFeedback.selectionClick();
                        setState(() {
                          final next = List<CommissioningPointModel>.from(_commPoints);
                          next[i] = pt.copyWith(status: _nextPointStatus(pt.status));
                          _commPoints = next;
                        });
                      },
                    );
                  },
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _commNotesCtrl,
          maxLines: 3,
          decoration: InputDecoration(
            labelText: 'Спецификация шкафа, датчиков и линии связи',
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
        const SizedBox(height: 14),
        SizedBox(
          height: 46,
          child: FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: accent,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            ),
            onPressed: _saving ? null : _saveCommissioning,
            icon: const Icon(Icons.save_rounded),
            label: const Text('Сохранить паспорт дооснащения', style: TextStyle(fontWeight: FontWeight.w600)),
          ),
        ),
      ],
    );
  }

  Widget _buildDataQualityTab(Color accent, Color onSurface) {
    if (_loadingDq) {
      return const Center(child: CircularProgressIndicator.adaptive());
    }
    final dq = _dataQuality;
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);
    final score = dq?.score ?? 0;
    final scoreColor = score >= 85 ? green : (score >= 65 ? orange : red);
    final owenJson = dq != null && dq.gatewayConfigs['owen_plc210'] != null
        ? const JsonEncoder.withIndent('  ').convert(dq.gatewayConfigs['owen_plc210'])
        : '';
    final curlCmd = dq?.gatewayConfigs['curl_example']?.toString() ?? '';

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const IosSectionHeader('Индекс достоверности телеметрии (24 ч)'),
        IosGlassCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    '$score%',
                    style: TextStyle(
                      fontSize: 30,
                      fontWeight: FontWeight.w900,
                      color: scoreColor,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Аптайм пакетов: ${TelemetryFormat.numRu(dq?.packetsUptimePct ?? 0)}%',
                          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                        ),
                        Text(
                          'Реальных точек за 24 ч: ${dq?.samples24h ?? 0}',
                          style: TextStyle(fontSize: 11.5, color: onSurface.withValues(alpha: 0.65)),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: _sendingTestPacket ? null : _sendTestPacket,
                    icon: _sendingTestPacket
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.send_rounded, size: 15),
                    label: const Text('Отправить тестовый пакет', style: TextStyle(fontSize: 12)),
                  ),
                  OutlinedButton.icon(
                    onPressed: _loadDataQuality,
                    icon: const Icon(Icons.refresh_rounded, size: 15),
                    label: const Text('Пересчитать', style: TextStyle(fontSize: 12)),
                  ),
                ],
              ),
            ],
          ),
        ),
        if (dq != null && dq.issues.isNotEmpty) ...[
          const SizedBox(height: 12),
          const IosSectionHeader('Выявленные замечания по датчикам'),
          for (final iss in dq.issues) ...[
            IosGlassCard(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    iss.message,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: iss.severity == 'critical' ? red : orange,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    iss.recommendation,
                    style: TextStyle(fontSize: 11.5, color: onSurface.withValues(alpha: 0.7)),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
          ],
        ],
        if (owenJson.isNotEmpty || curlCmd.isNotEmpty) ...[
          const SizedBox(height: 12),
          const IosSectionHeader('Готовый шаблон интеграции ОВЕН ПЛК210 / ЛЭРС'),
          IosGlassCard(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (owenJson.isNotEmpty) ...[
                  SelectableText(
                    owenJson,
                    style: const TextStyle(fontSize: 11, fontFamily: 'monospace'),
                  ),
                  const SizedBox(height: 8),
                ],
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    if (owenJson.isNotEmpty)
                      OutlinedButton.icon(
                        onPressed: () {
                          Clipboard.setData(ClipboardData(text: owenJson));
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('JSON-маппинг ОВЕН скопирован')),
                          );
                        },
                        icon: const Icon(Icons.copy_rounded, size: 14),
                        label: const Text('Копировать ОВЕН JSON', style: TextStyle(fontSize: 11.5)),
                      ),
                    if (curlCmd.isNotEmpty)
                      OutlinedButton.icon(
                        onPressed: () {
                          Clipboard.setData(ClipboardData(text: curlCmd));
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('curl-пример скопирован')),
                          );
                        },
                        icon: const Icon(Icons.terminal_rounded, size: 14),
                        label: const Text('Копировать curl', style: TextStyle(fontSize: 11.5)),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
