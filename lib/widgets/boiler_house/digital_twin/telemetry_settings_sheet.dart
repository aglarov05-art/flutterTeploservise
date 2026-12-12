/// 4-вкладочная iOS-шторка управления Цифровым двойником и телеметрией котельной:
/// 1) «Замер смены» — ручной ввод T/P/G для котельных без контроллеров;
/// 2) «Уставки» — выбор температурного графика (95/70, 105/70, 115/70), порогов давления/подпитки/КПД;
/// 3) «Контроллеры» — выпуск `X-Telemetry-Key` для ОВЕН / ЛЭРС / JSON API + готовый пример интеграции;
/// 4) «Схема 2.5D/3D» — переключение авто-мнемосхемы и кастомной 3D-подложки.
library;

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
  late final TextEditingController _minGasCtrl;
  late final TextEditingController _maxMakeupCtrl;
  late final TextEditingController _targetEffCtrl;
  late final TextEditingController _tempDevCtrl;
  late bool _autoIncident;

  // Вкладка 3: Контроллеры
  List<BoilerTelemetryDeviceModel> _devices = const [];
  bool _loadingDevices = true;
  String? _newlyCreatedKey;
  final _devNameCtrl = TextEditingController(text: 'Шкаф ОВЕН ПЛК210');
  String _devProfile = 'owen_cloud';

  // Вкладка 4: Режим схемы
  late String _visualMode;
  late final TextEditingController _customUrlCtrl;

  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 4, vsync: this, initialIndex: widget.initialTab.clamp(0, 3));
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
    _minGasCtrl = TextEditingController(text: c.minGasPressureKgf.toStringAsFixed(2));
    _maxMakeupCtrl = TextEditingController(text: c.maxMakeupFlowTH.toStringAsFixed(1));
    _targetEffCtrl = TextEditingController(text: c.targetEfficiencyPct.toStringAsFixed(0));
    _tempDevCtrl = TextEditingController(text: c.tempDeviationWarnC.toStringAsFixed(1));
    _autoIncident = c.autoCreateIncident;

    _visualMode = c.twinVisualMode;
    _customUrlCtrl = TextEditingController(text: c.customSchematicUrl ?? '');

    _loadDevices();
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
      _devNameCtrl,
      _customUrlCtrl,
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
      if (_parseNum(_minGasCtrl) != null) 'min_gas_pressure_kgf': _parseNum(_minGasCtrl),
      if (_parseNum(_maxMakeupCtrl) != null) 'max_makeup_flow_t_h': _parseNum(_maxMakeupCtrl),
      if (_parseNum(_targetEffCtrl) != null) 'target_efficiency_pct': _parseNum(_targetEffCtrl),
      if (_parseNum(_tempDevCtrl) != null) 'temp_deviation_warn_c': _parseNum(_tempDevCtrl),
      'auto_create_incident': _autoIncident,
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
}
