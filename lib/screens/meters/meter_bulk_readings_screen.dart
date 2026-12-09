/// Ведомость показаний по дому и месяцу (Excel-подобный быстрый ввод).
///
/// Поддерживает:
/// - выбор дома, месяца ([showMonthYearPickerDialog]), режима ИПУ / ОДПУ / Все;
/// - навигацию с клавиатуры: `Enter` / `↓` — следующая строка, `↑` — предыдущая,
///   `Tab` — следующий тариф;
/// - живой расчёт расхода Δ через [MeterNumber], подсветку аномалий, просрочки
///   и несохранённых изменений;
/// - массовое сохранение (`POST /meters/values/bulk` с `Idempotency-Key`)
///   с построчным отображением частичных ошибок;
/// - сводку дома ОДПУ vs Σ ИПУ (`balance`).
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/meter_models.dart';
import '../../models/permission_key.dart';
import '../../providers/meter_providers.dart';
import '../../services/base_api_service.dart';
import '../../services/meter_service.dart';
import '../../services/permission_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/meter_number.dart';
import '../../widgets/ios_ui.dart';
import '../../widgets/meters/meter_help_sheet.dart';
import '../../widgets/meters/meter_verification_badge.dart';
import '../../widgets/month_year_picker_dialog.dart';

class MeterBulkReadingsScreen extends ConsumerStatefulWidget {
  final int? initialLocationId;
  final DateTime? initialPeriod;
  final String initialScope;

  const MeterBulkReadingsScreen({
    super.key,
    this.initialLocationId,
    this.initialPeriod,
    this.initialScope = 'ipu',
  });

  @override
  ConsumerState<MeterBulkReadingsScreen> createState() =>
      _MeterBulkReadingsScreenState();
}

class _BulkRowEditors {
  final TextEditingController t1;
  final TextEditingController t2;
  final TextEditingController t3;
  final FocusNode focusT1;
  final FocusNode focusT2;
  final FocusNode focusT3;
  String initialT1;
  String initialT2;
  String initialT3;
  bool isRollover = false;
  String? serverError;
  bool justSaved = false;

  _BulkRowEditors({
    String? curT1,
    String? curT2,
    String? curT3,
  })  : initialT1 = curT1 ?? '',
        initialT2 = curT2 ?? '',
        initialT3 = curT3 ?? '',
        t1 = TextEditingController(text: curT1 ?? ''),
        t2 = TextEditingController(text: curT2 ?? ''),
        t3 = TextEditingController(text: curT3 ?? ''),
        focusT1 = FocusNode(),
        focusT2 = FocusNode(),
        focusT3 = FocusNode();

  bool get isDirty =>
      t1.text.trim() != initialT1.trim() ||
      t2.text.trim() != initialT2.trim() ||
      t3.text.trim() != initialT3.trim();

  void dispose() {
    t1.dispose();
    t2.dispose();
    t3.dispose();
    focusT1.dispose();
    focusT2.dispose();
    focusT3.dispose();
  }
}

class _MeterBulkReadingsScreenState
    extends ConsumerState<MeterBulkReadingsScreen> {
  List<Map<String, dynamic>> _locations = const [];
  int? _locationId;
  late DateTime _period;
  DateTime _readingDate = DateTime.now();
  late String _scope; // ipu | odpu | all
  String _readingType = 'current';

  MeterBulkSheet? _sheet;
  final Map<int, _BulkRowEditors> _editors = {};
  bool _loadingLocations = true;
  bool _loadingSheet = false;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _locationId = widget.initialLocationId;
    final initP = widget.initialPeriod ?? DateTime.now();
    _period = DateTime(initP.year, initP.month, 1);
    _scope = widget.initialScope;
    _loadLocations();
  }

  @override
  void dispose() {
    _clearEditors();
    super.dispose();
  }

  void _clearEditors() {
    for (final e in _editors.values) {
      e.dispose();
    }
    _editors.clear();
  }

  Future<void> _loadLocations() async {
    setState(() {
      _loadingLocations = true;
      _error = null;
    });
    try {
      final resp = await ref.read(dioProvider).get<dynamic>('/locations/');
      final raw = resp.data;
      final list = (raw is List ? raw : const [])
          .whereType<Map>()
          .map((m) => Map<String, dynamic>.from(m))
          .toList();
      if (!mounted) return;
      int? targetLoc = _locationId;
      if (targetLoc == null && list.isNotEmpty) {
        targetLoc = (list.first['id'] as num?)?.toInt();
      }
      setState(() {
        _locations = list;
        _locationId = targetLoc;
        _loadingLocations = false;
      });
      if (targetLoc != null) {
        await _loadSheet();
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingLocations = false;
        _error = extractMeterError(e).message;
      });
    }
  }

  Future<void> _loadSheet() async {
    final locId = _locationId;
    if (locId == null) return;
    setState(() {
      _loadingSheet = true;
      _error = null;
    });
    try {
      final sheet = await ref.read(meterServiceProvider).getBulkSheet(
            locationId: locId,
            period: _period,
            scope: _scope,
          );
      if (!mounted) return;
      _clearEditors();
      for (final row in sheet.rows) {
        final ed = _BulkRowEditors(
          curT1: row.current?.valueT1,
          curT2: row.current?.valueT2,
          curT3: row.current?.valueT3,
        );
        ed.t1.addListener(() => _onRowEdited(row.meterResourceId));
        ed.t2.addListener(() => _onRowEdited(row.meterResourceId));
        ed.t3.addListener(() => _onRowEdited(row.meterResourceId));
        _editors[row.meterResourceId] = ed;
      }
      setState(() {
        _sheet = sheet;
        _loadingSheet = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingSheet = false;
        _error = extractMeterError(e).message;
      });
    }
  }

  void _onRowEdited(int resId) {
    final ed = _editors[resId];
    if (ed != null) {
      ed.serverError = null;
      ed.justSaved = false;
    }
    if (mounted) setState(() {});
  }

  int get _dirtyCount =>
      _editors.values.where((e) => e.isDirty && e.t1.text.trim().isNotEmpty).length;

  void _focusRow(int nextRowIdx) {
    final rows = _sheet?.rows ?? const [];
    if (nextRowIdx < 0 || nextRowIdx >= rows.length) return;
    final nextResId = rows[nextRowIdx].meterResourceId;
    _editors[nextResId]?.focusT1.requestFocus();
  }

  KeyEventResult _handleKeyEvent(int rowIdx, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      _focusRow(rowIdx + 1);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      _focusRow(rowIdx - 1);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  ({MeterNumber? totalDelta, String? error}) _evalRow(
    MeterBulkSheetRow row,
    _BulkRowEditors ed,
  ) {
    final raw1 = ed.t1.text.trim();
    if (raw1.isEmpty) return (totalDelta: null, error: null);
    final v1 = MeterNumber.tryParse(raw1);
    if (v1 == null) return (totalDelta: null, error: 'Неверный формат Т1');

    final coeff = row.resource == 'electricity'
        ? MeterNumber.tryParse(row.transformationCoeff, maxFrac: 2)
        : null;

    MeterNumber? sum;
    try {
      final d1 = MeterNumber.computeDelta(
        previous: MeterNumber.tryParse(row.previous?.valueT1),
        current: v1,
        coeff: coeff,
        volumeMode: row.autoCalcVolume,
        rollover: ed.isRollover,
        digitCapacity: row.digitCapacity,
      );
      if (d1 != null) sum = d1;

      if (row.tariffCount >= 2) {
        final raw2 = ed.t2.text.trim();
        if (raw2.isEmpty) return (totalDelta: null, error: 'Заполните Т2');
        final v2 = MeterNumber.tryParse(raw2);
        if (v2 == null) return (totalDelta: null, error: 'Неверный формат Т2');
        final d2 = MeterNumber.computeDelta(
          previous: MeterNumber.tryParse(row.previous?.valueT2),
          current: v2,
          coeff: coeff,
          volumeMode: row.autoCalcVolume,
          rollover: ed.isRollover,
          digitCapacity: row.digitCapacity,
        );
        if (d2 != null) sum = sum == null ? d2 : sum + d2;
      }

      if (row.tariffCount >= 3) {
        final raw3 = ed.t3.text.trim();
        if (raw3.isEmpty) return (totalDelta: null, error: 'Заполните Т3');
        final v3 = MeterNumber.tryParse(raw3);
        if (v3 == null) return (totalDelta: null, error: 'Неверный формат Т3');
        final d3 = MeterNumber.computeDelta(
          previous: MeterNumber.tryParse(row.previous?.valueT3),
          current: v3,
          coeff: coeff,
          volumeMode: row.autoCalcVolume,
          rollover: ed.isRollover,
          digitCapacity: row.digitCapacity,
        );
        if (d3 != null) sum = sum == null ? d3 : sum + d3;
      }
    } on MeterDeltaError catch (e) {
      return (totalDelta: null, error: e.message);
    }

    return (totalDelta: sum, error: null);
  }

  Future<void> _saveBulk() async {
    final sheet = _sheet;
    if (sheet == null || _saving) return;

    final items = <Map<String, dynamic>>[];
    final resIdsSent = <int>[];

    for (final row in sheet.rows) {
      final ed = _editors[row.meterResourceId];
      if (ed == null || !ed.isDirty || ed.t1.text.trim().isEmpty) continue;
      final v1 = MeterNumber.tryParse(ed.t1.text);
      if (v1 == null) {
        ed.serverError = 'Неверный формат Т1';
        continue;
      }
      final v2 = row.tariffCount >= 2 ? MeterNumber.tryParse(ed.t2.text) : null;
      final v3 = row.tariffCount >= 3 ? MeterNumber.tryParse(ed.t3.text) : null;
      items.add({
        'meter_id': row.meterId,
        'meter_resource_id': row.meterResourceId,
        'resource': row.resource,
        'value_t1': v1.toApiString(),
        if (v2 != null) 'value_t2': v2.toApiString(),
        if (v3 != null) 'value_t3': v3.toApiString(),
        'is_rollover': ed.isRollover,
        if (ed.isRollover && row.digitCapacity != null)
          'digit_capacity': row.digitCapacity,
      });
      resIdsSent.add(row.meterResourceId);
    }

    if (items.isEmpty) {
      setState(() {});
      return;
    }

    setState(() => _saving = true);
    try {
      final result = await ref.read(meterServiceProvider).saveBulkValues(
            period: _period,
            readingDate: _readingDate,
            readingType: _readingType,
            source: 'bulk',
            items: items,
          );
      if (!mounted) return;

      for (final itemRes in result.results) {
        final targetResId = itemRes.meterResourceId ??
            (itemRes.index >= 0 && itemRes.index < resIdsSent.length
                ? resIdsSent[itemRes.index]
                : null);
        final ed = targetResId != null ? _editors[targetResId] : null;
        if (ed == null) continue;
        if (itemRes.isSaved) {
          ed.initialT1 = ed.t1.text;
          ed.initialT2 = ed.t2.text;
          ed.initialT3 = ed.t3.text;
          ed.serverError = null;
          ed.justSaved = true;
        } else {
          ed.serverError = itemRes.message ?? itemRes.code ?? 'Ошибка сохранения';
          ed.justSaved = false;
        }
      }

      // Обновляем сводку дома (ОДПУ vs Σ ИПУ), сохраняя несохранённые ошибки строк.
      if (result.savedCount > 0 && _locationId != null) {
        try {
          final balance = await ref.read(meterServiceProvider).getBalance(
                locationId: _locationId!,
                period: _period,
              );
          if (mounted && _sheet != null) {
            _sheet = MeterBulkSheet(
              locationId: _sheet!.locationId,
              locationName: _sheet!.locationName,
              period: _sheet!.period,
              scope: _sheet!.scope,
              rowsCount: _sheet!.rowsCount,
              rows: _sheet!.rows,
              balance: balance.resources,
            );
          }
        } catch (_) {}
      }

      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Сохранено: ${result.savedCount}'
            '${result.errorCount > 0 ? ', с ошибками: ${result.errorCount}' : ''}',
          ),
          backgroundColor: result.errorCount > 0
              ? AppTheme.orange(context)
              : AppTheme.green(context),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(extractMeterError(e).message),
          backgroundColor: AppTheme.red(context),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final perms = ref.watch(permissionStateProvider);
    final canReadings = perms.hasPermission(PermissionKey.meterReadings);
    final dirty = _dirtyCount;

    final compactBar = MediaQuery.sizeOf(context).width < 480;

    return Scaffold(
      appBar: AppBar(
        title: Text(
          compactBar ? 'Ведомость' : 'Ведомость показаний',
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          const MeterHelpButton(initialSection: MeterHelpSection.readings),
          if (canReadings)
            Padding(
              padding: EdgeInsets.only(right: compactBar ? 8 : 12),
              child: FilledButton.icon(
                key: const Key('bulk_save_btn'),
                onPressed: (!_saving && dirty > 0) ? _saveBulk : null,
                icon: _saving
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.save_rounded, size: 17),
                label: Text(
                  dirty > 0
                      ? 'Сохранить ($dirty)'
                      : (compactBar ? 'Сохранить' : 'Сохранить ведомость'),
                ),
              ),
            ),
        ],
      ),
      body: Center(
        child: IosAdaptiveBody(
          child: Column(
            children: [
              _buildToolbar(),
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, 6),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: MeterFieldHint(
                    'Клавиатура: Tab — следующий тариф · Enter или ↓ — следующая квартира · ↑ — вверх · Кнопка «Сохранить» запишет только изменённые строки (с оранжевой точкой), а ошибочные строки останутся подсвечены для исправления.',
                    padding: EdgeInsets.zero,
                  ),
                ),
              ),
              Expanded(
                child: _loadingLocations || _loadingSheet
                    ? const Center(child: CircularProgressIndicator())
                    : _error != null
                        ? IosEmptyState(
                            icon: Icons.error_outline_rounded,
                            iconColor: AppTheme.red(context),
                            title: 'Не удалось загрузить ведомость',
                            subtitle: _error!,
                            action: FilledButton(
                              onPressed: _loadSheet,
                              child: const Text('Повторить'),
                            ),
                          )
                        : _sheet == null || _sheet!.rows.isEmpty
                            ? const IosEmptyState(
                                icon: Icons.speed_rounded,
                                iconColor: Colors.blueGrey,
                                title: 'Нет приборов учёта',
                                subtitle:
                                    'По выбранному дому и режиму активные приборы не найдены',
                              )
                            : ListView(
                                padding:
                                    const EdgeInsets.fromLTRB(16, 4, 16, 28),
                                children: [
                                  if (_sheet!.balance.isNotEmpty) ...[
                                    _buildBalanceCard(_sheet!.balance),
                                    const SizedBox(height: 12),
                                  ],
                                  _buildRowsCard(_sheet!.rows, canReadings),
                                ],
                              ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildToolbar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
      child: IosGlassCard(
        padding: const EdgeInsets.all(12),
        child: Wrap(
          spacing: 10,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(
              width: 240,
              child: DropdownButtonFormField<int?>(
                key: const Key('bulk_location_dropdown'),
                isExpanded: true,
                initialValue: _locations.any(
                  (l) => (l['id'] as num?)?.toInt() == _locationId,
                )
                    ? _locationId
                    : null,
                isDense: true,
                decoration: const InputDecoration(
                  labelText: 'Дом',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                items: [
                  for (final l in _locations)
                    if (l['id'] != null)
                      DropdownMenuItem<int?>(
                        value: (l['id'] as num).toInt(),
                        child: Text(
                          l['name']?.toString() ?? 'Дом #${l['id']}',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                ],
                onChanged: (v) {
                  setState(() => _locationId = v);
                  _loadSheet();
                },
              ),
            ),
            OutlinedButton.icon(
              key: const Key('bulk_period_btn'),
              onPressed: () async {
                final picked = await showMonthYearPickerDialog(
                  context: context,
                  initialDate: _period,
                  title: 'Месяц ведомости',
                );
                if (picked != null) {
                  setState(() => _period = picked);
                  _loadSheet();
                }
              },
              icon: const Icon(Icons.calendar_month_rounded, size: 16),
              label: Text(formatMonthYearRu(_period)),
            ),
            SegmentedButton<String>(
              key: const Key('bulk_scope_selector'),
              segments: const [
                ButtonSegment(value: 'ipu', label: Text('ИПУ')),
                ButtonSegment(value: 'odpu', label: Text('ОДПУ')),
                ButtonSegment(value: 'all', label: Text('Все')),
              ],
              selected: {_scope},
              onSelectionChanged: (s) {
                setState(() => _scope = s.first);
                _loadSheet();
              },
            ),
            OutlinedButton.icon(
              onPressed: () async {
                final d = await showDatePicker(
                  context: context,
                  initialDate: _readingDate,
                  firstDate: DateTime(2015),
                  lastDate: DateTime.now().add(const Duration(days: 31)),
                );
                if (d != null) setState(() => _readingDate = d);
              },
              icon: const Icon(Icons.today_rounded, size: 16),
              label: Text(
                'Дата: ${MeterUiHelper.formatIsoDateRu(MeterUiHelper.toIsoDate(_readingDate))}',
              ),
            ),
            DropdownButton<String>(
              value: _readingType,
              underline: const SizedBox.shrink(),
              items: const [
                DropdownMenuItem(value: 'current', child: Text('Текущие')),
                DropdownMenuItem(value: 'control', child: Text('Контрольные')),
              ],
              onChanged: (v) {
                if (v != null) setState(() => _readingType = v);
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBalanceCard(List<MeterBalanceResource> balance) {
    final orange = AppTheme.orange(context);
    final green = AppTheme.green(context);
    return IosGlassCard(
      key: const Key('bulk_balance_card'),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Сводка дома: ОДПУ vs Σ ИПУ',
            style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
          ),
          const MeterFieldHint(
            'Разница между общедомовым счётчиком и суммой квартирных (ориентир по ОДН). Оранжевая отрицательная разница часто указывает на лишний ноль в одной из квартир.',
            padding: EdgeInsets.only(top: 2, bottom: 8),
          ),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              for (final b in balance)
                Container(
                  width: 260,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppTheme.subtleFill(context),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            MeterUiHelper.resourceIcon(b.resource),
                            size: 16,
                            color: MeterUiHelper.resourceColor(b.resource),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              '${b.resourceLabel} (${b.defaultUnitLabel})',
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'ОДПУ: ${MeterUiHelper.displayNumber(b.odpuDelta)} · '
                        'Σ ИПУ: ${MeterUiHelper.displayNumber(b.ipuDelta)}',
                        style: const TextStyle(fontSize: 12),
                      ),
                      if (b.diff != null)
                        Text(
                          'Разница: ${MeterUiHelper.displayNumber(b.diff)}'
                          '${b.diffPct != null ? ' (${MeterUiHelper.displayNumber(b.diffPct)}%)' : ''}',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: b.diff!.startsWith('-') ? orange : green,
                          ),
                        ),
                      if (b.ipuMissing > 0)
                        Text(
                          'Без показаний ИПУ: ${b.ipuMissing} из ${b.ipuCount}',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: orange,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildRowsCard(List<MeterBulkSheetRow> rows, bool canReadings) {
    final cs = Theme.of(context).colorScheme;
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);

    return IosGlassCard(
      padding: const EdgeInsets.all(12),
      child: Column(
        children: [
          for (int i = 0; i < rows.length; i++) ...[
            Builder(builder: (_) {
              final row = rows[i];
              final ed = _editors[row.meterResourceId]!;
              final eval = _evalRow(row, ed);
              final errText = ed.serverError ?? eval.error;
              final unit = MeterUiHelper.defaultUnitLabel(row.resource);

              return Focus(
                onKeyEvent: (_, ev) => _handleKeyEvent(i, ev),
                child: Padding(
                  key: Key('bulk_row_${row.meterResourceId}'),
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          // ── Левая колонка: кв / ЛС / ПУ / прошлое ──
                          Expanded(
                            flex: 3,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 2,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    if (ed.isDirty)
                                      Container(
                                        width: 8,
                                        height: 8,
                                        decoration: BoxDecoration(
                                          color: orange,
                                          shape: BoxShape.circle,
                                        ),
                                      ),
                                    Text(
                                      row.apartment != null
                                          ? 'кв. ${row.apartment}'
                                          : (row.meterKind == 'collective'
                                              ? 'ОДПУ'
                                              : 'Л/С ${row.accountNumber ?? '—'}'),
                                      style: const TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    Text(
                                      '${MeterUiHelper.resourceShortLabel(row.resource)} № ${row.serialNumber}',
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        color: MeterUiHelper.resourceColor(
                                          row.resource,
                                        ),
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    if (row.verificationStatus == 'expired' ||
                                        row.verificationStatus == 'expiring')
                                      MeterVerificationBadge(
                                        status: row.verificationStatus,
                                        daysLeft: row.daysUntilVerification,
                                        compact: true,
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  row.previous != null
                                      ? 'Прошлое: ${row.previous!.formatValuesSummary(tariffCount: row.tariffCount)} $unit'
                                      : 'Прошлого нет',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: cs.onSurface.withAlpha(150),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),

                          // ── Поля ввода Т1 / Т2 / Т3 ──
                          SizedBox(
                            width: row.tariffCount > 1 ? 95 : 120,
                            child: TextField(
                              key: Key('bulk_input_t1_${row.meterResourceId}'),
                              controller: ed.t1,
                              focusNode: ed.focusT1,
                              enabled: canReadings,
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                decimal: true,
                              ),
                              textInputAction: row.tariffCount > 1
                                  ? TextInputAction.next
                                  : TextInputAction.done,
                              onSubmitted: (_) {
                                if (row.tariffCount >= 2) {
                                  ed.focusT2.requestFocus();
                                } else {
                                  _focusRow(i + 1);
                                }
                              },
                              decoration: InputDecoration(
                                labelText: row.tariffCount > 1 ? 'Т1' : 'Показание',
                                isDense: true,
                                border: const OutlineInputBorder(),
                              ),
                            ),
                          ),
                          if (row.tariffCount >= 2) ...[
                            const SizedBox(width: 6),
                            SizedBox(
                              width: 90,
                              child: TextField(
                                key: Key('bulk_input_t2_${row.meterResourceId}'),
                                controller: ed.t2,
                                focusNode: ed.focusT2,
                                enabled: canReadings,
                                keyboardType:
                                    const TextInputType.numberWithOptions(
                                  decimal: true,
                                ),
                                onSubmitted: (_) {
                                  if (row.tariffCount >= 3) {
                                    ed.focusT3.requestFocus();
                                  } else {
                                    _focusRow(i + 1);
                                  }
                                },
                                decoration: const InputDecoration(
                                  labelText: 'Т2',
                                  isDense: true,
                                  border: OutlineInputBorder(),
                                ),
                              ),
                            ),
                          ],
                          if (row.tariffCount >= 3) ...[
                            const SizedBox(width: 6),
                            SizedBox(
                              width: 90,
                              child: TextField(
                                key: Key('bulk_input_t3_${row.meterResourceId}'),
                                controller: ed.t3,
                                focusNode: ed.focusT3,
                                enabled: canReadings,
                                keyboardType:
                                    const TextInputType.numberWithOptions(
                                  decimal: true,
                                ),
                                onSubmitted: (_) => _focusRow(i + 1),
                                decoration: const InputDecoration(
                                  labelText: 'Т3',
                                  isDense: true,
                                  border: OutlineInputBorder(),
                                ),
                              ),
                            ),
                          ],

                          // ── Живой Δ / статус ──
                          const SizedBox(width: 8),
                          SizedBox(
                            width: 86,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                if (eval.totalDelta != null && errText == null)
                                  Text(
                                    'Δ ${eval.totalDelta!.toDisplayString()}',
                                    key: Key('bulk_delta_${row.meterResourceId}'),
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w700,
                                      color: green,
                                    ),
                                  ),
                                if (ed.justSaved)
                                  Text(
                                    '✓ Сохранено',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      color: green,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      if (errText != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            errText,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: red,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              );
            }),
            if (i < rows.length - 1)
              Divider(
                height: 8,
                thickness: 0.75,
                color: cs.onSurface.withAlpha(18),
              ),
          ],
        ],
      ),
    );
  }
}
