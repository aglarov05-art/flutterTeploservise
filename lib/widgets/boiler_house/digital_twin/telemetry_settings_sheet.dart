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
import '../../../services/equipment_service.dart';
import '../../../utils/realtime_screen_mixin.dart';
import '../../live_conflict_guard.dart';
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
    with SingleTickerProviderStateMixin, RealtimeScreenMixin<TelemetrySettingsSheet> {
  late final LiveConflictController _settings;
  int _devicesRequest = 0;
  int _qualityRequest = 0;
  int _commissioningRequest = 0;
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
  late final TextEditingController _offlineSecCtrl;
  late final TextEditingController _escalationMinCtrl;
  late final TextEditingController _autoIncidentMinCtrl;
  late Set<String> _escalationRoles;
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
    _offlineSecCtrl = TextEditingController(text: c.offlineTimeoutSeconds.toString());
    _escalationMinCtrl =
        TextEditingController(text: (c.escalationDelaySec / 60.0).round().clamp(1, 120).toString());
    _autoIncidentMinCtrl = TextEditingController(
        text: (c.autoCreateIncidentDelaySec / 60.0).round().clamp(1, 120).toString());
    _escalationRoles = c.escalationRoleIds.isNotEmpty
        ? c.escalationRoleIds.map((r) => r == 'MANAGER' ? 'SITE_MANAGER' : r).toSet()
        : <String>{'ADMIN', 'SITE_MANAGER'};
    _autoIncident = c.autoCreateIncident;
    _pushOnAlarm = c.pushOnAlarm;
    _pushOnCritical = c.pushOnCritical;

    _visualMode = c.twinVisualMode;
    _customUrlCtrl = TextEditingController(text: c.customSchematicUrl ?? '');

    _settings = LiveConflictController(
      entityType: 'telemetry_config',
      initialVersion: c.updatedAt,
      entityId: widget.boilerHouseId,
      detectChanges: true,
      readCurrentValues: _readDraft,
      onCleanPatch: _applyPatch,
    )..addListener(() { if (mounted) setState(() {}); });
    _settings.resetDirty();
    ref.listenManual(boilerDigitalTwinProvider(widget.boilerHouseId).select(
      (state) => state.twin?.config,
    ), (previous, next) {
      if (mounted && next != null) _settings.applySnapshot(_readConfig(next), version: next.updatedAt);
    });
    subscribeRealtime(
      const {'telemetry_device', 'telemetry_commissioning', 'telemetry_config'},
      where: (event) => affectsBoilerHouse(event, widget.boilerHouseId),
      readsFromServer: true,
      onEvents: (events) {
        if (events.any((e) => e.matchesEntity('telemetry_device'))) _loadDevices();
        if (events.any((e) => e.matchesEntity('telemetry_commissioning'))) _loadCommissioning();
        _loadDataQuality();
      },
    );
    _loadDevices();
    _loadCommissioning();
    _loadDataQuality();
  }

  Map<String, TextEditingController> get _settingsEditors => {
    'min_gas_pressure_kgf': _minGasCtrl,
    'max_makeup_flow_t_h': _maxMakeupCtrl,
    'target_efficiency_pct': _targetEffCtrl,
    'temp_deviation_warn_c': _tempDevCtrl,
    'offline_timeout_seconds': _offlineSecCtrl,
    'escalation_minutes': _escalationMinCtrl,
    'auto_incident_minutes': _autoIncidentMinCtrl,
    'custom_schematic_url': _customUrlCtrl,
    'hardware_spec_notes': _commNotesCtrl,
  };

  Map<String, dynamic> _readDraft() => {
    for (final e in _settingsEditors.entries) e.key: e.value.text.trim(),
    'temp_curve_code': _curveCode,
    'pressure_unit': _pressureUnit,
    'escalation_role_ids': _escalationRoles.toList()..sort(),
    'auto_create_incident': _autoIncident,
    'push_on_alarm': _pushOnAlarm,
    'push_on_critical': _pushOnCritical,
    'twin_visual_mode': _visualMode,
    'current_stage': _commStage,
    'points': [for (final p in _commPoints) p.toJson()],
  };

  Map<String, dynamic> _readConfig(BoilerTelemetryConfigModel config) => {
    'temp_curve_code': config.tempCurveCode,
    'pressure_unit': config.pressureUnit,
    'min_gas_pressure_kgf': config.minGasPressureKgf.toStringAsFixed(2),
    'max_makeup_flow_t_h': config.maxMakeupFlowTH.toStringAsFixed(1),
    'target_efficiency_pct': config.targetEfficiencyPct.toStringAsFixed(0),
    'temp_deviation_warn_c': config.tempDeviationWarnC.toStringAsFixed(1),
    'offline_timeout_seconds': config.offlineTimeoutSeconds.toString(),
    'escalation_minutes': (config.escalationDelaySec / 60).round().clamp(1, 120).toString(),
    'auto_incident_minutes': (config.autoCreateIncidentDelaySec / 60).round().clamp(1, 120).toString(),
    'escalation_role_ids': config.escalationRoleIds.isEmpty ? ['ADMIN', 'SITE_MANAGER']
        : (config.escalationRoleIds.map((r) => r == 'MANAGER' ? 'SITE_MANAGER' : r).toSet().toList()..sort()),
    'auto_create_incident': config.autoCreateIncident,
    'push_on_alarm': config.pushOnAlarm,
    'push_on_critical': config.pushOnCritical,
    'twin_visual_mode': config.twinVisualMode,
    'custom_schematic_url': config.customSchematicUrl ?? '',
  };

  void _applyPatch(Map<String, dynamic> fields) {
    for (final e in _settingsEditors.entries) {
      if (fields.containsKey(e.key)) e.value.text = fields[e.key].toString();
    }
    _curveCode = fields['temp_curve_code'] ?? _curveCode;
    _pressureUnit = fields['pressure_unit'] ?? _pressureUnit;
    _autoIncident = fields['auto_create_incident'] ?? _autoIncident;
    _pushOnAlarm = fields['push_on_alarm'] ?? _pushOnAlarm;
    _pushOnCritical = fields['push_on_critical'] ?? _pushOnCritical;
    _visualMode = fields['twin_visual_mode'] ?? _visualMode;
    _commStage = fields['current_stage'] ?? _commStage;
    if (fields.containsKey('escalation_role_ids')) {
      _escalationRoles = (fields['escalation_role_ids'] as List).cast<String>().toSet();
    }
    if (fields.containsKey('points')) {
      _commPoints = (fields['points'] as List).cast<Map<String, dynamic>>()
          .map(CommissioningPointModel.fromJson).toList();
    }
  }

  void _applyCommissioning(BoilerTelemetryCommissioningModel model) {
    _commissioning = model;
    _settings.applySnapshot({
      'current_stage': model.currentStage,
      'points': [for (final point in model.points) point.toJson()],
      'hardware_spec_notes': model.hardwareSpecNotes ?? '',
    });
  }

  @override
  void dispose() {
    _settings.dispose();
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
      _offlineSecCtrl,
      _escalationMinCtrl,
      _autoIncidentMinCtrl,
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
    final request = ++_devicesRequest;
    try {
      final list = await ref
          .read(telemetryServiceProvider)
          .fetchDevices(widget.boilerHouseId);
      if (mounted && request == _devicesRequest) {
        setState(() {
          _devices = list;
          _loadingDevices = false;
        });
      }
    } catch (_) {
      if (mounted && request == _devicesRequest) setState(() => _loadingDevices = false);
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
      if (_parseNum(_offlineSecCtrl) != null)
        'offline_timeout_seconds': _parseNum(_offlineSecCtrl)!.round().clamp(15, 3600),
      if (_parseNum(_escalationMinCtrl) != null)
        'escalation_delay_sec': ((_parseNum(_escalationMinCtrl)! * 60).round()).clamp(30, 7200),
      if (_parseNum(_autoIncidentMinCtrl) != null)
        'auto_create_incident_delay_sec':
            ((_parseNum(_autoIncidentMinCtrl)! * 60).round()).clamp(30, 7200),
      'escalation_role_ids': _escalationRoles.toList(),
      'auto_create_incident': _autoIncident,
      'push_on_alarm': _pushOnAlarm,
      'push_on_critical': _pushOnCritical,
    }, ifUnmodifiedSince: _settings.baseVersion);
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
    }, ifUnmodifiedSince: _settings.baseVersion);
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
            IosSheetHeader(
              title: 'Настройки телеметрии и схемы',
              subtitle: widget.twin.boilerHouseAddress.isNotEmpty
                  ? widget.twin.boilerHouseAddress
                  : 'Котельная #${widget.boilerHouseId}',
              icon: Icons.tune_rounded,
              iconColor: accent,
            ),
            LiveConflictBanner(controller: _settings, entityLabel: 'Настройки телеметрии'),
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
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const IosSectionHeader('Температурный график и единицы'),
        IosGlassCard(
          padding: const EdgeInsets.all(13),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'График подачи / обратки (°C)',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: onSurface.withValues(alpha: 0.65),
                ),
              ),
              const SizedBox(height: 6),
              IosSegmentedControl<String>(
                segments: const {
                  '95_70': '95 / 70',
                  '105_70': '105 / 70',
                  '115_70': '115 / 70',
                },
                selected: const {'95_70', '105_70', '115_70'}.contains(_curveCode)
                    ? _curveCode
                    : '95_70',
                onChanged: (v) {
                  HapticFeedback.selectionClick();
                  setState(() => _curveCode = v);
                },
              ),
              const SizedBox(height: 12),
              Text(
                'Единицы отображения давления',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: onSurface.withValues(alpha: 0.65),
                ),
              ),
              const SizedBox(height: 6),
              IosSegmentedControl<String>(
                key: const ValueKey('settings_pressure_unit_dropdown'),
                segments: const {
                  'kgf': 'кгс/см²',
                  'bar': 'бар',
                  'mpa': 'МПа',
                },
                selected: const {'kgf', 'bar', 'mpa'}.contains(_pressureUnit)
                    ? _pressureUnit
                    : 'kgf',
                onChanged: (v) {
                  HapticFeedback.selectionClick();
                  setState(() => _pressureUnit = v);
                },
              ),
              const SizedBox(height: 12),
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
            ],
          ),
        ),
        const SizedBox(height: 14),
        const IosSectionHeader('Оповещения, SLA-эскалация и автоинциденты'),
        IosGlassCard(
          padding: const EdgeInsets.all(13),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(child: _numField(_escalationMinCtrl, 'SLA-эскалация', 'мин')),
                  const SizedBox(width: 8),
                  Expanded(child: _numField(_offlineSecCtrl, 'Таймаут офлайн', 'сек')),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                'Кому отправлять SLA-эскалацию (роли):',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: onSurface.withValues(alpha: 0.65),
                ),
              ),
              const SizedBox(height: 7),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final r in const [
                    ('SITE_MANAGER', 'Начальник участка'),
                    ('ADMIN', 'Администратор'),
                    ('DISPATCHER', 'Диспетчер'),
                  ])
                    GestureDetector(
                      key: ValueKey('settings_esc_role_${r.$1}'),
                      onTap: () {
                        HapticFeedback.selectionClick();
                        setState(() {
                          if (_escalationRoles.contains(r.$1)) {
                            _escalationRoles.remove(r.$1);
                          } else {
                            _escalationRoles.add(r.$1);
                          }
                        });
                      },
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 140),
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: _escalationRoles.contains(r.$1)
                              ? accent
                              : onSurface.withValues(alpha: isDark ? 0.08 : 0.05),
                          borderRadius: BorderRadius.circular(AppTheme.pillCornerRadius),
                          border: Border.all(
                            color: _escalationRoles.contains(r.$1)
                                ? accent
                                : AppTheme.glassBorder(context),
                            width: 0.75,
                          ),
                        ),
                        child: Text(
                          r.$2,
                          style: TextStyle(
                            fontSize: 11.8,
                            fontWeight: FontWeight.w600,
                            color: _escalationRoles.contains(r.$1)
                                ? Colors.white
                                : onSurface.withValues(alpha: 0.8),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Divider(height: 0.75, color: onSurface.withValues(alpha: 0.08)),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text(
                  'Push при Аварии (останов котла / давление / утечка)',
                  style: TextStyle(fontSize: 12.6, fontWeight: FontWeight.w600),
                ),
                value: _pushOnAlarm,
                onChanged: (v) => setState(() => _pushOnAlarm = v),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text(
                  'Push при Критической (загазованность / обесточивание)',
                  style: TextStyle(fontSize: 12.6, fontWeight: FontWeight.w600),
                ),
                value: _pushOnCritical,
                onChanged: (v) => setState(() => _pushOnCritical = v),
              ),
              Divider(height: 0.75, color: onSurface.withValues(alpha: 0.08)),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Автосоздание инцидента при длительной аварии',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
                subtitle: const Text(
                  'По умолчанию показывается рекомендация и кнопка «Создать инцидент в 1 тап»',
                  style: TextStyle(fontSize: 11.5),
                ),
                value: _autoIncident,
                onChanged: (v) => setState(() => _autoIncident = v),
              ),
              if (_autoIncident) ...[
                const SizedBox(height: 6),
                _numField(_autoIncidentMinCtrl, 'Задержка автосоздания инцидента', 'мин'),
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
            onPressed: _saving || _settings.hasWarning ? null : _saveThresholds,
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
              IosSegmentedControl<String>(
                segments: const {
                  'auto_25d': 'Авто 3D-разрез',
                  'custom_image': 'Свой 3D-рендер (URL)',
                },
                selected: _visualMode,
                onChanged: (v) {
                  HapticFeedback.selectionClick();
                  setState(() => _visualMode = v);
                },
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
            onPressed: _saving || _settings.hasWarning ? null : _saveVisualMode,
            icon: const Icon(Icons.check_rounded),
            label: const Text('Применить режим схемы', style: TextStyle(fontWeight: FontWeight.w600)),
          ),
        ),
      ],
    );
  }

  Future<void> _loadCommissioning() async {
    final request = ++_commissioningRequest;
    try {
      final c = await ref.read(telemetryServiceProvider).fetchCommissioning(widget.boilerHouseId);
      if (mounted && request == _commissioningRequest) {
        setState(() {
          _applyCommissioning(c);
          _loadingComm = false;
        });
      }
    } catch (_) {
      if (mounted && request == _commissioningRequest) setState(() => _loadingComm = false);
    }
  }

  Future<void> _saveCommissioning() async {
    setState(() => _saving = true);
    try {
      final updated = await ref.read(telemetryServiceProvider).updateCommissioning(
            widget.boilerHouseId,
            ifUnmodifiedSince: _commissioning?.updatedAt,
            currentStage: _commStage,
            points: _commPoints,
            hardwareSpecNotes: _commNotesCtrl.text.trim(),
          );
      if (mounted) {
        setState(() {
          ++_commissioningRequest;
          _applyCommissioning(updated);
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
    final request = ++_qualityRequest;
    try {
      final dq = await ref.read(telemetryServiceProvider).fetchDataQuality(widget.boilerHouseId);
      if (mounted && request == _qualityRequest) {
        setState(() {
          _dataQuality = dq;
          _loadingDq = false;
        });
      }
    } catch (_) {
      if (mounted && request == _qualityRequest) setState(() => _loadingDq = false);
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
          const SnackBar(content: Text('Тестовый пакет проверен без записи в историю и изменения показаний')),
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

  String _gatewayPreviewTab = 'owen'; // owen | lers | curl | python

  Widget _buildCommissioningTab(Color accent, Color onSurface) {
    if (_loadingComm) {
      return const Center(child: CircularProgressIndicator.adaptive());
    }
    const stages = <(int, String, String)>[
      (1, '01', 'Обследование'),
      (2, '02', 'Подбор'),
      (3, '03', 'Монтаж'),
      (4, '04', 'Подключена'),
    ];
    final totalPts = _commPoints.length;
    final installedPts =
        _commPoints.where((p) => p.status == 'installed' || p.status == 'verified').length;
    final verifiedPts = _commPoints.where((p) => p.status == 'verified').length;
    final liveReadiness = totalPts > 0
        ? (((installedPts * 0.5) + (verifiedPts * 0.5)) / totalPts) * 100.0
        : (_commissioning?.readinessPct ?? 0.0);
    final green = AppTheme.green(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const IosSectionHeader('4 этапа дооснащения котельной'),
        IosGlassCard(
          padding: const EdgeInsets.all(13),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              LayoutBuilder(
                builder: (ctx, box) {
                  final compact = box.maxWidth < 460;
                  Widget stageTile(int num, String code, String title) {
                    final active = _commStage == num;
                    final passed = _commStage > num;
                    final col = passed ? green : (active ? accent : onSurface.withValues(alpha: 0.45));
                    return Material(
                      color: active
                          ? col.withAlpha(isDark ? 44 : 24)
                          : (passed
                              ? green.withAlpha(isDark ? 24 : 16)
                              : (isDark ? Colors.white.withAlpha(10) : Colors.black.withAlpha(7))),
                      borderRadius: BorderRadius.circular(14),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: () {
                          HapticFeedback.selectionClick();
                          setState(() => _commStage = num);
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: active ? col.withAlpha(130) : AppTheme.glassBorder(context),
                              width: active ? 1.1 : 0.7,
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(
                                    code,
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w900,
                                      color: col,
                                      fontFeatures: const [FontFeature.tabularFigures()],
                                    ),
                                  ),
                                  if (passed)
                                    Icon(Icons.check_circle_rounded, size: 14, color: green)
                                  else if (active)
                                    Container(
                                      width: 7,
                                      height: 7,
                                      decoration: BoxDecoration(color: col, shape: BoxShape.circle),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 3),
                              Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                                  color: active || passed ? onSurface : onSurface.withValues(alpha: 0.65),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  }

                  if (compact) {
                    return Column(
                      children: [
                        Row(
                          children: [
                            Expanded(child: stageTile(stages[0].$1, stages[0].$2, stages[0].$3)),
                            const SizedBox(width: 8),
                            Expanded(child: stageTile(stages[1].$1, stages[1].$2, stages[1].$3)),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(child: stageTile(stages[2].$1, stages[2].$2, stages[2].$3)),
                            const SizedBox(width: 8),
                            Expanded(child: stageTile(stages[3].$1, stages[3].$2, stages[3].$3)),
                          ],
                        ),
                      ],
                    );
                  }
                  return Row(
                    children: [
                      for (int i = 0; i < stages.length; i++) ...[
                        if (i > 0) const SizedBox(width: 8),
                        Expanded(child: stageTile(stages[i].$1, stages[i].$2, stages[i].$3)),
                      ],
                    ],
                  );
                },
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      'Готовность точек (смонт. $installedPts · пров. $verifiedPts из $totalPts)',
                      style: TextStyle(fontSize: 12, color: onSurface.withValues(alpha: 0.7)),
                    ),
                  ),
                  Text(
                    '${TelemetryFormat.numRu(liveReadiness)}%',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w900,
                      color: liveReadiness >= 85 ? green : accent,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(
                  minHeight: 7,
                  value: (liveReadiness / 100.0).clamp(0.0, 1.0),
                  backgroundColor: isDark
                      ? Colors.white.withValues(alpha: 0.08)
                      : Colors.black.withValues(alpha: 0.07),
                  valueColor: AlwaysStoppedAnimation(liveReadiness >= 85 ? green : accent),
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
                      title: Text(
                        pt.label,
                        style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                      ),
                      subtitle: Text(
                        pt.sensorModel != null && pt.sensorModel!.isNotEmpty
                            ? '${pt.group} · ${pt.sensorModel}'
                            : pt.group,
                        style: TextStyle(fontSize: 11, color: onSurface.withValues(alpha: 0.55)),
                      ),
                      trailing: IosStatusPill(label: stLabel, color: stCol, showDot: true),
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
            onPressed: _saving || _settings.hasWarning ? null : _saveCommissioning,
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
    final gradeLabel = switch (dq?.grade) {
      'excellent' => 'Отлично',
      'good' => 'Хорошо',
      'degraded' => 'Требует проверки',
      _ => 'Нет данных',
    };
    final owenJson = dq != null && dq.gatewayConfigs['owen_plc210'] != null
        ? const JsonEncoder.withIndent('  ').convert(dq.gatewayConfigs['owen_plc210'])
        : '';
    final peJson = dq?.gatewayConfigs['owen_pe210'] == null
        ? ''
        : const JsonEncoder.withIndent('  ').convert(dq!.gatewayConfigs['owen_pe210']);
    final lersJson = dq != null && dq.gatewayConfigs['lers_uchet'] != null
        ? const JsonEncoder.withIndent('  ').convert(dq.gatewayConfigs['lers_uchet'])
        : '';
    final curlCmd = dq?.gatewayConfigs['curl_example']?.toString() ?? '';
    final pyCmd = dq?.gatewayConfigs['python_example']?.toString() ?? '';

    final activeSnippet = switch (_gatewayPreviewTab) {
      'pe' => peJson,
      'lers' => lersJson,
      'curl' => curlCmd,
      'python' => pyCmd,
      _ => owenJson,
    };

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
                  Container(
                    width: 62,
                    height: 62,
                    decoration: BoxDecoration(
                      color: scoreColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: scoreColor.withValues(alpha: 0.45), width: 1.4),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      '$score%',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w900,
                        color: scoreColor,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        IosStatusPill(label: gradeLabel, color: scoreColor, showDot: true),
                        const SizedBox(height: 5),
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
              if (dq != null && dq.samples24h > 0) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    IosStatusPill(
                      label: dq.flatlineChannels.isEmpty
                          ? 'Залипаний нет'
                          : 'Залипание: ${dq.flatlineChannels.length} кан.',
                      color: dq.flatlineChannels.isEmpty ? green : orange,
                      showDot: true,
                    ),
                    IosStatusPill(
                      label: dq.flowImbalanceDetected
                          ? 'Невязка расхода'
                          : 'Баланс расхода OK',
                      color: dq.flowImbalanceDetected ? orange : green,
                      showDot: true,
                    ),
                    IosStatusPill(
                      label: dq.efficiencyAnomalyDetected
                          ? 'Аномалия КПД'
                          : 'Теплобаланс OK',
                      color: dq.efficiencyAnomalyDetected ? red : green,
                      showDot: true,
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 12),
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
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  IosSquircleIcon(
                    icon: iss.severity == 'critical'
                        ? Icons.error_outline_rounded
                        : Icons.warning_amber_rounded,
                    color: iss.severity == 'critical' ? red : orange,
                    size: 28,
                    iconSize: 15,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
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
                ],
              ),
            ),
            const SizedBox(height: 8),
          ],
        ] else if (dq != null && dq.samples24h > 0) ...[
          const SizedBox(height: 12),
          IosGlassCard(
            child: IosEmptyState(
              icon: Icons.verified_rounded,
              iconColor: green,
              title: 'Замечаний по датчикам нет',
              subtitle: 'Все каналы телеметрии в физических пределах, залипаний и невязок не выявлено.',
            ),
          ),
        ],
        if (owenJson.isNotEmpty || peJson.isNotEmpty || lersJson.isNotEmpty || curlCmd.isNotEmpty || pyCmd.isNotEmpty) ...[
          const SizedBox(height: 12),
          const IosSectionHeader('Шаблоны интеграции ОВЕН и ЛЭРС'),
          IosGlassCard(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                IosSegmentedControl<String>(
                  segments: {
                    'owen': 'ПЛК210',
                    if (peJson.isNotEmpty) 'pe': 'ПЭ210',
                    'lers': 'ЛЭРС',
                    'curl': 'curl',
                    'python': 'Python',
                  },
                  selected: _gatewayPreviewTab,
                  onChanged: (v) {
                    HapticFeedback.selectionClick();
                    setState(() => _gatewayPreviewTab = v);
                  },
                ),
                const SizedBox(height: 10),
                if (activeSnippet.isNotEmpty) ...[
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Theme.of(context).brightness == Brightness.dark
                          ? Colors.white.withValues(alpha: 0.05)
                          : Colors.black.withValues(alpha: 0.035),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: SelectableText(
                      activeSnippet,
                      style: const TextStyle(fontSize: 11, fontFamily: 'monospace', height: 1.35),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerRight,
                    child: OutlinedButton.icon(
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: activeSnippet));
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Шаблон конфигурации скопирован')),
                        );
                      },
                      icon: const Icon(Icons.copy_rounded, size: 14),
                      label: const Text('Копировать шаблон', style: TextStyle(fontSize: 12)),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }
}
