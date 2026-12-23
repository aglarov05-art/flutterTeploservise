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
import '../../providers/connectivity_provider.dart';
import '../../providers/meter_providers.dart';
import '../../services/meter_service.dart';
import '../../services/resource_billing_service.dart';
import '../charge_preview_screen.dart';
import '../../services/permission_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/realtime_screen_mixin.dart';
import '../../utils/meter_number.dart';
import '../../widgets/house_selection_dialog.dart';
import '../../widgets/ios_ui.dart';
import '../../widgets/operator_shortcuts.dart';
import '../../widgets/meters/meter_help_sheet.dart';
import '../../widgets/meters/meter_reading_sheet.dart';
import '../../widgets/meters/meter_verification_badge.dart';
import '../../widgets/month_year_picker_dialog.dart';
import '../../widgets/skipped_charges_report.dart';

class MeterBulkReadingsScreen extends ConsumerStatefulWidget {
  final int? initialLocationId;
  final DateTime? initialPeriod;
  final String initialScope;
  final bool fromChargePreview;

  const MeterBulkReadingsScreen({
    super.key,
    this.initialLocationId,
    this.initialPeriod,
    this.initialScope = 'ipu',
    this.fromChargePreview = false,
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
  List<FocusNode> get focusNodes => [focusT1, focusT2, focusT3];
  String initialT1;
  String initialT2;
  String initialT3;
  MeterValueModel? initialReading;
  String? serverError;
  String? refreshWarning;
  bool justSaved = false;
  final conflicts = <int>{};

  void merge(MeterBulkSheetRow row) {
    final base = [initialT1, initialT2, initialT3];
    final next = [row.current?.valueT1 ?? '', row.current?.valueT2 ?? '', row.current?.valueT3 ?? ''];
    final editors = [t1, t2, t3];
    for (var i = 0; i < editors.length; i++) {
      final local = normalize(editors[i].text);
      final incoming = normalize(next[i]);
      final previous = normalize(base[i]);
      if (local == incoming || local == previous) {
        conflicts.remove(i);
        if (local != incoming) editors[i].text = next[i];
      } else if (incoming != previous) {
        conflicts.add(i);
      }
    }
    initialT1 = next[0];
    initialT2 = next[1];
    initialT3 = next[2];
    refreshWarning = null;
    if (initialReading != null && initialReading!.id != row.current?.id) {
      justSaved = false;
    }
    initialReading = row.current;
  }

  void acceptRemote() {
    final values = [initialT1, initialT2, initialT3];
    for (final idx in conflicts.toList()) {
      [t1, t2, t3][idx].text = values[idx];
    }
    conflicts.clear();
  }

  _BulkRowEditors({
    this.initialReading,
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

  static String normalize(String text) =>
      MeterNumber.tryParse(text)?.toApiString() ?? text.trim();

  bool get isDirty =>
      normalize(t1.text) != normalize(initialT1) ||
      normalize(t2.text) != normalize(initialT2) ||
      normalize(t3.text) != normalize(initialT3);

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
    extends ConsumerState<MeterBulkReadingsScreen>
    with RealtimeScreenMixin<MeterBulkReadingsScreen> {
  List<Map<String, dynamic>> _locations = const [];
  int? _locationId;
  late DateTime _period;
  DateTime _readingDate = DateTime.now();
  late String _scope; // ipu | odpu | all
  String _readingType = 'current';

  MeterBulkSheet? _sheet;
  final Map<int, _BulkRowEditors> _editors = {};
  bool _loadingLocations = true;
  bool _houseRemoved = false;
  int _locationsSeq = 0;
  bool _loadingSheet = false;
  bool _saving = false;
  int? _individualResourceId;
  String? _error;
  int _loadSeq = 0;
  bool _refreshQueued = false;
  bool _refreshing = false;
  bool _refreshFailed = false;
  bool _merging = false;
  final _locationField = GlobalKey<FormFieldState<int?>>();
  Size? _viewport;

  bool get _canSave =>
      !_saving && !_loadingLocations && !_loadingSheet && !_houseRemoved &&
      !_refreshFailed && !_refreshing && _error == null && _sheet != null &&
      !_editors.values.any((ed) => ed.conflicts.isNotEmpty);

  Future<void> _switchSheet({int? location, String? name, DateTime? period, String? scope}) async {
    if (_saving) return;
    if (_editors.values.any((e) => e.isDirty)) {
      final discard = await showIosConfirmDialog(
        context,
        title: 'Перейти к другой ведомости?',
        message: 'Несохранённые показания в этой ведомости будут потеряны.',
        confirmLabel: 'Перейти без сохранения',
        isDestructive: true,
      );
      if (!mounted) return;
      if (!discard) {
        if (location != null) _locationField.currentState?.reset();
        return;
      }
    }
    if (location != null) {
      _houseRemoved = false;
      _locationId = location;
      if (name != null) {
        _locationsSeq++;
        _locations = [..._locations.take(MeterService.bulkMenuLimit)];
        if (!_locations.any((row) => row['id'] == location)) _locations.add({'id': location, 'name': name});
      }
    }
    _period = period ?? _period;
    _scope = scope ?? _scope;
    await _loadSheet();
  }

  @override
  void initState() {
    super.initState();
    _locationId = widget.initialLocationId;
    final initP = widget.initialPeriod ?? DateTime.now();
    _period = DateTime(initP.year, initP.month, 1);
    _scope = widget.initialScope;
    _loadLocations();
    subscribeRealtime(
      const {'meter', 'meter_value', 'meter_settings', 'account', 'saved_location'},
      where: (event) {
        if (event.matchesEntity('saved_location')) return true;
        final ids = event.changes?['affected_location_ids'];
        if (ids is List && ids.isNotEmpty) {
          return ids.any((id) => '$id' == '$_locationId');
        }
        if (event.isBulkReload || event.locationId == null ||
            event.locationId == _locationId) {
          return true;
        }
        return _sheet?.rows.any((r) =>
            (event.entityType == 'meter' && event.affectsId(r.meterId)) ||
            (event.entityType == 'account' && r.accountId == event.entityIdInt)) ?? false;
      },
      readsFromServer: true,
      onEvents: (events) async {
        if (events.any((e) => e.matchesEntity('saved_location'))) {
          await _loadLocations(silent: true);
          if (!mounted || _houseRemoved) return;
          if (events.every((e) => e.entityType == 'saved_location' &&
              (_locationId == null || !e.affectsId(_locationId!)))) {
            return;
          }
        }
        _requestRefresh();
      },
    );
  }

  void _requestRefresh() {
    if (_saving || _loadingSheet || _loadingLocations || _refreshing) {
      _refreshQueued = true;
      return;
    }
    if (_sheet != null && !_houseRemoved) _loadSheet(merge: true);
  }

  void _flushRefresh() {
    if (!mounted || !_refreshQueued) return;
    _refreshQueued = false;
    _requestRefresh();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final size = MediaQuery.sizeOf(context);
    // При повороте iOS может прислать высоту клавиатуры следующим кадром.
    final keyboardHeight = Theme.of(context).platform == TargetPlatform.iOS
        ? MediaQuery.viewInsetsOf(context).bottom
        : 0.0;
    final viewport = Size(size.width, size.height - keyboardHeight);
    final previous = _viewport;
    _viewport = viewport;
    if (previous == null || previous == viewport) return;
    final focus = FocusManager.instance.primaryFocus;
    if (focus == null || !_editors.values.any((ed) =>
        focus == ed.focusT1 || focus == ed.focusT2 || focus == ed.focusT3)) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final field = focus.context;
      if (mounted && field != null && field.mounted && focus.hasPrimaryFocus) {
        Scrollable.ensureVisible(field, alignment: 0.2);
      }
    });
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

  Future<void> _loadLocations({bool silent = false}) async {
    final request = ++_locationsSeq;
    final keepSheet = silent && !_loadingLocations && _locationId != null;
    if (!keepSheet) {
      setState(() {
        _loadingLocations = true;
        _error = null;
      });
    }
    try {
      final list = await ref.read(meterServiceProvider).pickerLocations([?_locationId], bulk: true);
      if (!mounted || request != _locationsSeq) return;
      int? targetLoc = _locationId;
      if (targetLoc == null && list.isNotEmpty) {
        targetLoc = (list.first['id'] as num?)?.toInt();
      }
      setState(() {
        _locations = list;
        _houseRemoved = keepSheet && !list.any((row) => row['id'] == targetLoc);
        _locationId = targetLoc;
        _loadingLocations = false;
      });
      if (!keepSheet && targetLoc != null) {
        await _loadSheet();
      }
    } catch (e) {
      if (!mounted || request != _locationsSeq || keepSheet) return;
      setState(() {
        _loadingLocations = false;
        _error = extractMeterError(e).message;
      });
    }
  }

  Future<void> _loadSheet({bool merge = false}) async {
    final locId = _locationId;
    if (locId == null) return;
    final seq = ++_loadSeq;
    setState(() {
      if (!merge) _sheet = null;
      _loadingSheet = !merge;
      _refreshing = merge;
      _refreshFailed = false;
      _error = null;
    });
    if (!merge) _clearEditors();
    try {
      final sheet = await ref.read(meterServiceProvider).getBulkSheet(
            locationId: locId,
            period: _period,
            scope: _scope,
          );
      if (!mounted || seq != _loadSeq) return;
      // Сохраняем фокус и исходный ввод оператора на неизменённых ресурсах.
      final active = sheet.rows.map((r) => r.meterResourceId).toSet();
      final removed = _editors.keys.where((id) => !active.contains(id)).toList();
      for (final id in removed) {
        final editor = _editors.remove(id)!;
        if (editor.isDirty) {
          final draft = ['Ресурс №$id', editor.t1.text, editor.t2.text, editor.t3.text].join('\t');
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Ресурс №$id больше недоступен. Показания не отправлены.'),
              action: SnackBarAction(
                label: 'Копировать',
                onPressed: () => Clipboard.setData(ClipboardData(text: draft)),
              ),
            ),
          );
        }
        WidgetsBinding.instance.addPostFrameCallback((_) => editor.dispose());
      }
      _merging = true;
      for (final row in sheet.rows) {
        final previous = _editors[row.meterResourceId];
        if (previous != null) {
          previous.merge(row);
          continue;
        }
        final ed = _BulkRowEditors(
          initialReading: row.current,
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
        _refreshing = false;
        _loadingSheet = false;
      });
    } catch (e) {
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _loadingSheet = false;
        _refreshing = false;
        _refreshFailed = merge;
        if (!merge) _error = extractMeterError(e).message;
      });
    } finally {
      _merging = false;
      if (seq == _loadSeq) _flushRefresh();
    }
  }

  void _onRowEdited(int resId) {
    if (_merging) return;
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

  // На цифровой клавиатуре iPhone нет кнопки Return. Оставляем всю
  // высоту списка для показаний и помещаем навигацию в AppBar.
  Widget _buildKeyboardControls() {
    final fields = [
      for (final row in _sheet!.rows)
        if (row.meterResourceId != _individualResourceId)
          ..._editors[row.meterResourceId]!.focusNodes.take(row.tariffCount.clamp(1, 3)),
    ];
    return TextFieldTapRegion(
      child: ListenableBuilder(
        listenable: FocusManager.instance,
        builder: (context, _) {
          final index = fields.indexWhere((node) => node.hasPrimaryFocus);
          return Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                key: const Key('bulk_keyboard_previous'),
                tooltip: 'Предыдущее поле',
                onPressed: index > 0 ? fields[index - 1].requestFocus : null,
                icon: const Icon(Icons.keyboard_arrow_up_rounded),
              ),
              IconButton(
                key: const Key('bulk_keyboard_next'),
                tooltip: 'Следующее поле',
                onPressed: index >= 0 && index + 1 < fields.length
                    ? fields[index + 1].requestFocus
                    : null,
                icon: const Icon(Icons.keyboard_arrow_down_rounded),
              ),
              Flexible(
                child: TextButton(
                  key: const Key('bulk_keyboard_done'),
                  onPressed: index >= 0 ? fields[index].unfocus : null,
                  child: const Text('Готово'),
                ),
              ),
            ],
          );
        },
      ),
    );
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

  ({MeterNumber? totalDelta, String? error, bool isDecreased}) _evalRow(
    MeterBulkSheetRow row,
    _BulkRowEditors ed,
  ) {
    // Для уже проведённого перехода берём расход из ответа. Новая правка
    // требует отдельного подтверждения перехода в индивидуальной форме.
    if (ed.initialReading?.isRollover == true && !ed.isDirty) {
      return (
        totalDelta: ed.initialReading!.totalDelta,
        error: null,
        isDecreased: false,
      );
    }
    final raw1 = ed.t1.text.trim();
    final raw2Check = row.tariffCount >= 2 ? ed.t2.text.trim() : '';
    final raw3Check = row.tariffCount >= 3 ? ed.t3.text.trim() : '';
    if (raw1.isEmpty) {
      if (raw2Check.isNotEmpty || raw3Check.isNotEmpty) {
        return (totalDelta: null, error: 'Заполните Т1', isDecreased: false);
      }
      return (totalDelta: null, error: null, isDecreased: false);
    }
    final v1 = MeterNumber.tryParse(raw1);
    if (v1 == null) {
      return (totalDelta: null, error: 'Неверный формат Т1', isDecreased: false);
    }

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
        rollover: false,
        digitCapacity: row.digitCapacity,
      );
      if (d1 != null) sum = d1;

      if (row.tariffCount >= 2) {
        final raw2 = ed.t2.text.trim();
        if (raw2.isEmpty) {
          return (totalDelta: null, error: 'Заполните Т2', isDecreased: false);
        }
        final v2 = MeterNumber.tryParse(raw2);
        if (v2 == null) {
          return (
            totalDelta: null,
            error: 'Неверный формат Т2',
            isDecreased: false
          );
        }
        final d2 = MeterNumber.computeDelta(
          previous: MeterNumber.tryParse(row.previous?.valueT2),
          current: v2,
          coeff: coeff,
          volumeMode: row.autoCalcVolume,
          rollover: false,
          digitCapacity: row.digitCapacity,
        );
        if (d2 != null) sum = sum == null ? d2 : sum + d2;
      }

      if (row.tariffCount >= 3) {
        final raw3 = ed.t3.text.trim();
        if (raw3.isEmpty) {
          return (totalDelta: null, error: 'Заполните Т3', isDecreased: false);
        }
        final v3 = MeterNumber.tryParse(raw3);
        if (v3 == null) {
          return (
            totalDelta: null,
            error: 'Неверный формат Т3',
            isDecreased: false
          );
        }
        final d3 = MeterNumber.computeDelta(
          previous: MeterNumber.tryParse(row.previous?.valueT3),
          current: v3,
          coeff: coeff,
          volumeMode: row.autoCalcVolume,
          rollover: false,
          digitCapacity: row.digitCapacity,
        );
        if (d3 != null) sum = sum == null ? d3 : sum + d3;
      }
    } on MeterDeltaError catch (e) {
      return (
        totalDelta: null,
        error: e.message,
        isDecreased: e.code == MeterDeltaErrorCode.decreased,
      );
    }

    return (totalDelta: sum, error: null, isDecreased: false);
  }

  Future<void> _openIndividualReading(
    MeterBulkSheetRow row,
    _BulkRowEditors ed,
  ) async {
    if (!_canSave) return;
    setState(() {
      _saving = true;
      _individualResourceId = row.meterResourceId;
    });
    try {
      final meter = await ref.read(meterServiceProvider).getMeter(row.meterId);
      if (!mounted || _houseRemoved) return;
      final res = meter.resources
          .where((r) =>
              r.id == row.meterResourceId && r.resource == row.resource)
          .firstOrNull;
      if (meter.id != row.meterId || res == null) {
        setState(() {
          ed.refreshWarning = 'Ресурс прибора изменился. Обновите ведомость.';
          _refreshFailed = true;
        });
        return;
      }
      final previous = row.previous;
      final saved = await showMeterReadingSheet(
        context,
        meter: meter,
        initialResource: res,
        bulk: (
          period: _period,
          readingDate: _readingDate,
          readingType: _readingType,
          previous: (
            date: previous?.readingDate,
            t1: previous?.valueT1,
            t2: previous?.valueT2,
            t3: previous?.valueT3,
            delta: previous?.totalDelta,
          ),
          draft: (ed.t1.text, ed.t2.text, ed.t3.text),
        ),
        source: 'api',
      );
      if (!mounted || saved == null) return;
      if (saved.id <= 0 ||
          saved.status != 'active' ||
          saved.meterId != row.meterId ||
          saved.meterResourceId != row.meterResourceId ||
          (saved.resource != null && saved.resource != row.resource) ||
          saved.period != MeterUiHelper.toIsoDate(_period) ||
          saved.readingDate != MeterUiHelper.toIsoDate(_readingDate) ||
          saved.readingType != _readingType) {
        setState(() {
          ed.justSaved = false;
          ed.refreshWarning = 'Ответ не соответствует строке. Обновите ведомость '
              'и проверьте показание перед повторным вводом.';
          _refreshFailed = true;
        });
        return;
      }
      setState(() {
        ed.initialReading = saved;
        ed.initialT1 = saved.valueT1;
        ed.initialT2 = saved.valueT2 ?? '';
        ed.initialT3 = saved.valueT3 ?? '';
        ed.t1.text = ed.initialT1;
        ed.t2.text = ed.initialT2;
        ed.t3.text = ed.initialT3;
        ed.serverError = null;
        ed.conflicts.clear();
        ed.justSaved = true;
        _refreshQueued = true;
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(extractMeterError(e).message),
          backgroundColor: AppTheme.red(context),
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _individualResourceId = null;
          _saving = false;
        });
        _flushRefresh();
      }
    }
  }

  Future<void> _saveBulk() async {
    final sheet = _sheet;
    if (sheet == null || !_canSave) return;

    final items = <Map<String, dynamic>>[];
    final resIdsSent = <int>[];
    final sent = <int, (String, String, String)>{};
    var skippedIncomplete = 0;

    for (final row in sheet.rows) {
      final ed = _editors[row.meterResourceId];
      if (ed == null || !ed.isDirty) continue;
      if (ed.t1.text.trim().isEmpty) {
        ed.serverError = 'Заполните Т1';
        skippedIncomplete++;
        continue;
      }
      final v1 = MeterNumber.tryParse(ed.t1.text);
      if (v1 == null) {
        ed.serverError = 'Неверный формат Т1';
        skippedIncomplete++;
        continue;
      }
      final v2 = row.tariffCount >= 2 ? MeterNumber.tryParse(ed.t2.text) : null;
      final v3 = row.tariffCount >= 3 ? MeterNumber.tryParse(ed.t3.text) : null;
      if ((row.tariffCount >= 2 && v2 == null) ||
          (row.tariffCount >= 3 && v3 == null)) {
        ed.serverError = _evalRow(row, ed).error ?? 'Проверьте все тарифы';
        skippedIncomplete++;
        continue;
      }
      items.add({
        'meter_id': row.meterId,
        'meter_resource_id': row.meterResourceId,
        'resource': row.resource,
        'value_t1': v1.toApiString(),
        if (v2 != null) 'value_t2': v2.toApiString(),
        if (v3 != null) 'value_t3': v3.toApiString(),
        'is_rollover': false,
      });
      resIdsSent.add(row.meterResourceId);
      sent[row.meterResourceId] = (ed.t1.text, ed.t2.text, ed.t3.text);
    }

    if (items.isEmpty) {
      setState(() {});
      if (skippedIncomplete > 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Нет готовых строк для сохранения · не заполнены до конца: $skippedIncomplete',
            ),
            backgroundColor: AppTheme.orange(context),
          ),
        );
      }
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
        final values = sent[targetResId];
        if (ed == null || values == null) continue;
        if (itemRes.isSaved) {
          // Подтверждены отправленные значения. За время запроса оператор
          // мог уже изменить один из тарифов.
          ed.initialT1 = values.$1;
          ed.initialT2 = values.$2;
          ed.initialT3 = values.$3;
          ed.initialReading = null;
          ed.serverError = null;
          ed.justSaved = !ed.isDirty;
        } else if ((ed.t1.text, ed.t2.text, ed.t3.text) == values) {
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
      _flushRefresh();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Сохранено: ${result.savedCount}'
            '${result.errorCount > 0 ? ', ошибок: ${result.errorCount}' : ''}'
            '${skippedIncomplete > 0 ? ', пропущено неполных: $skippedIncomplete' : ''}',
          ),
          backgroundColor: (result.errorCount > 0 || skippedIncomplete > 0)
              ? AppTheme.orange(context)
              : AppTheme.green(context),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      _flushRefresh();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(extractMeterError(e).message),
          backgroundColor: AppTheme.red(context),
        ),
      );
    }
  }

  Future<void> _previewHouse() async {
    final sheet = _sheet;
    if (sheet == null || sheet.locationId != _locationId || sheet.locationId <= 0 ||
        !_canSave || _dirtyCount > 0 || ref.read(isOfflineProvider)) {
      return;
    }
    final result = await Navigator.of(context).push<BillingRow>(MaterialPageRoute(
      builder: (_) => ChargePreviewScreen(
        scope: sheet.locationName ?? 'Дом №${sheet.locationId}',
        selection: {
          ...billingSelection(month: _period, locationId: sheet.locationId),
          'resource_only': true,
        },
      ),
    ));
    if (mounted && result != null) {
      if (result['ready_only'] == true && (result['skipped_count'] ?? 0) > 0) {
        await showSkippedCharges(context, result);
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Ресурсные начисления дома обновлены')),
      );
    }
  }

  Future<void> _confirmExit() async {
    if (_saving) return;
    final canEdit = ref.read(permissionStateProvider).hasPermission(PermissionKey.meterReadings);
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('Сохранить показания?'),
        content: const Text('В ведомости есть несохранённые изменения.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Остаться'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'discard'),
            style: TextButton.styleFrom(foregroundColor: AppTheme.red(ctx)),
            child: const Text('Выйти без сохранения'),
          ),
          if (canEdit)
            FilledButton(
              onPressed: _canSave && _dirtyCount > 0
                  ? () => Navigator.pop(ctx, 'save')
                  : null,
              child: const Text('Сохранить и выйти'),
            ),
        ],
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'save') {
      if (!ref.read(permissionStateProvider).hasPermission(PermissionKey.meterReadings)) return;
      await _saveBulk();
      // После частичного сохранения или правок во время запроса остаёмся здесь.
      if (!mounted || _editors.values.any((ed) => ed.isDirty)) return;
    }
    if (ModalRoute.of(context)?.isCurrent == true) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final perms = ref.watch(permissionStateProvider);
    final canReadings = perms.hasPermission(PermissionKey.meterReadings);
    final dirty = _dirtyCount;
    final compactBar = MediaQuery.sizeOf(context).width < 560;
    final ios = Theme.of(context).platform == TargetPlatform.iOS;
    final showKeyboardControls = ios && canReadings &&
        (_sheet?.rows.isNotEmpty ?? false) &&
        MediaQuery.viewInsetsOf(context).bottom > 0;
    final save = canReadings && _canSave && dirty > 0 ? _saveBulk : null;
    final saveIcon = _saving && _individualResourceId == null
        ? const SizedBox(
            width: 15, height: 15,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : const Icon(Icons.save_rounded, size: 18);
    final page = PopScope(
      canPop: !_saving && !_editors.values.any((ed) => ed.isDirty),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _confirmExit();
      },
      child: Scaffold(
        appBar: AppBar(
          titleSpacing: showKeyboardControls ? 0 : null,
          title: showKeyboardControls
              ? _buildKeyboardControls()
              : Text(compactBar ? 'Ведомость' : 'Ведомость показаний'),
          actions: [
            if (!showKeyboardControls && !widget.fromChargePreview &&
                perms.hasPermission(PermissionKey.accountCreate) && !ref.watch(isOfflineProvider))
              IconButton(
                tooltip: dirty > 0 ? 'Сначала сохраните показания' : 'Расчёт ресурсов по дому',
                onPressed: dirty == 0 && _canSave ? _previewHouse : null,
                icon: const Icon(Icons.calculate_outlined),
              ),
            if (!showKeyboardControls)
              const MeterHelpButton(initialSection: MeterHelpSection.readings),
            if (canReadings)
              Padding(
                padding: EdgeInsets.only(right: compactBar ? 8 : 12),
                child: compactBar
                    ? IconButton.filled(
                        key: const Key('bulk_save_btn'),
                        onPressed: save,
                        tooltip: 'Сохранить показания ($dirty)',
                        icon: Badge.count(
                          count: dirty, isLabelVisible: dirty > 0, child: saveIcon,
                        ),
                      )
                    : FilledButton.icon(
                        key: const Key('bulk_save_btn'),
                        onPressed: save,
                        icon: saveIcon,
                        label: Text(dirty > 0 ? 'Сохранить ($dirty)' : 'Сохранить ведомость'),
                      ),
              ),
          ],
        ),
        body: SafeArea(
          top: false,
          bottom: false,
          child: IosAdaptiveBody(
            child: ListView(
              padding: const EdgeInsets.only(bottom: 28),
              children: [
                _buildToolbar(),
                if (_refreshing) const LinearProgressIndicator(),
                if (_houseRemoved)
                  Text('Дом больше недоступен. Черновик показаний не отправлен.',
                      style: TextStyle(color: AppTheme.red(context))),
                if (_refreshFailed)
                  TextButton.icon(
                    icon: const Icon(Icons.refresh),
                    label: const Text('Ведомость изменилась. Повторить загрузку'),
                    onPressed: _requestRefresh,
                  ),
                if (_loadingLocations || _loadingSheet)
                  const Center(child: CircularProgressIndicator())
                else if (_error != null)
                  IosEmptyState(
                    icon: Icons.error_outline_rounded,
                    iconColor: AppTheme.red(context),
                    title: 'Не удалось загрузить ведомость',
                    subtitle: _error!,
                    action: FilledButton(
                      onPressed: _locations.isEmpty ? _loadLocations : _loadSheet,
                      child: const Text('Повторить'),
                    ),
                  )
                else if (_sheet == null || _sheet!.rows.isEmpty)
                  const IosEmptyState(
                    icon: Icons.speed_rounded,
                    iconColor: Colors.blueGrey,
                    title: 'Нет приборов учёта',
                    subtitle: 'По выбранному дому и режиму активные приборы не найдены',
                  )
                else ...[
                  if (canReadings)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                      child: MeterFieldHint(
                        ios
                            ? 'Стрелки вверху переключают тарифы и квартиры. «Готово» скрывает клавиатуру. Чтобы записать показания, нажмите «Сохранить».'
                            : 'Клавиатура: Enter или Tab — следующий тариф, после последнего — следующая квартира. Стрелки вверх и вниз — переход по квартирам.',
                        padding: EdgeInsets.zero,
                      ),
                    ),
                  if (_sheet!.balance.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                      child: _buildBalanceCard(_sheet!.balance),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                    child: _buildRowsCard(_sheet!.rows, canReadings),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
    return SubmitShortcut(onSubmit: save, child: page);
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
              key: const Key('bulk_location_dropdown'),
              width: 360,
              child: _locations.length >= MeterService.bulkMenuLimit
                  ? HousePickerButton(
                      label: _locations.where((r) => r['id'] == _locationId).firstOrNull?['name']?.toString()
                          ?? 'Выбрать дом',
                      onSelected: _saving ? null : (house) {
                        if (house.id != _locationId) _switchSheet(location: house.id, name: house.name);
                      },
                    )
                  : DropdownButtonFormField<int?>(
                key: _locationField,
                isExpanded: true,
                initialValue: _locations.any(
                  (l) => (l['id'] as num?)?.toInt() == _locationId,
                )
                    ? _locationId
                    : null,
                isDense: false,
                itemHeight: null,
                style: Theme.of(context).textTheme.bodyMedium,
                decoration: const InputDecoration(
                  labelText: 'Дом',
                  border: OutlineInputBorder(),
                  isDense: true,
                  contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                ),
                items: [
                  for (final l in _locations)
                    if (l['id'] != null)
                      DropdownMenuItem<int?>(
                        value: (l['id'] as num).toInt(),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Text(l['name']?.toString() ?? 'Дом #${l['id']}'),
                        ),
                      ),
                ],
                onChanged: _saving ? null : (v) {
                  if (v != null && v != _locationId) _switchSheet(location: v);
                },
              ),
            ),
            OutlinedButton.icon(
              key: const Key('bulk_period_btn'),
              onPressed: _saving ? null : () async {
                final picked = await showMonthYearPickerDialog(
                  context: context,
                  initialDate: _period,
                  title: 'Месяц ведомости',
                );
                if (mounted && picked != null && picked != _period) {
                  await _switchSheet(period: picked);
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
              onSelectionChanged: _saving ? null : (s) {
                if (s.first != _scope) _switchSheet(scope: s.first);
              },
            ),
            OutlinedButton.icon(
              onPressed: _saving ? null : () async {
                final d = await showDatePicker(
                  context: context,
                  initialDate: _readingDate,
                  firstDate: DateTime(2015),
                  lastDate: DateTime.now().add(const Duration(days: 31)),
                );
                if (mounted && d != null) setState(() => _readingDate = d);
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
              onChanged: _saving ? null : (v) {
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
    final inputStyle = Theme.of(context).textTheme.bodyLarge!;
    final scaler = MediaQuery.textScalerOf(context);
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
              final errText = ed.refreshWarning ?? ed.serverError ?? eval.error;
              final unit = MeterUiHelper.unitLabel(row.resource, row.unitCode);

              return Focus(
                skipTraversal: true,
                includeSemantics: false,
                onKeyEvent: (_, ev) => _handleKeyEvent(i, ev),
                child: Padding(
                  key: Key('bulk_row_${row.meterResourceId}'),
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      LayoutBuilder(builder: (ctx, constraints) {
                        final width = constraints.maxWidth;
                        final compact = width < 610;
                        final count = row.tariffCount.clamp(1, 3);
                        final columns = (width / 112).floor().clamp(1, count);
                        final fieldWidth = compact
                            ? (width - 8 * (columns - 1)) / columns
                            : ((width - 320) / count).clamp(112.0, 160.0);
                        final controllers = [ed.t1, ed.t2, ed.t3];
                        final focusNodes = ed.focusNodes;
                        const horizontalPadding = 10.0;
                        // Однострочный редактор может скрыть старшие разряды,
                        // даже когда курсор уже перешёл к другому тарифу.
                        bool needsFullValue(String value) {
                          const cursorSpace = 6.0;
                          final space = fieldWidth - 2 * horizontalPadding - cursorSpace;
                          if (value.length * scaler.scale(inputStyle.fontSize!) <= space) {
                            return false;
                          }
                          return TextPainter.computeWidth(
                            text: TextSpan(text: value, style: inputStyle),
                            textDirection: Directionality.of(ctx),
                            textScaler: scaler,
                          ) > space;
                        }

                        final details = Column(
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
                            for (int i = 0; i < count; i++)
                              if (needsFullValue(controllers[i].text))
                                Text(
                                  'Т${i + 1} ${controllers[i].text}',
                                  key: Key('bulk_full_t${i + 1}_${row.meterResourceId}'),
                                  style: const TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                          ],
                        );
                        final status = Column(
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
                        );
                        final fields = <Widget>[
                          for (var tariff = 1; tariff <= count; tariff++)
                            TextField(
                              key: Key('bulk_input_t${tariff}_${row.meterResourceId}'),
                              controller: controllers[tariff - 1],
                              focusNode: focusNodes[tariff - 1],
                              enabled: canReadings &&
                                  _individualResourceId != row.meterResourceId,
                              // При показе клавиатуры оставляем видимыми квартиру,
                              // прошлое показание и начало следующей строки.
                              scrollPadding: EdgeInsets.fromLTRB(
                                20, compact ? 90 : 24, 20, compact ? 172 : 96,
                              ),
                              keyboardType: const TextInputType.numberWithOptions(decimal: true),
                              textInputAction: tariff < row.tariffCount
                                  ? TextInputAction.next
                                  : TextInputAction.done,
                              onSubmitted: (_) {
                                if (tariff < row.tariffCount && tariff < 3) {
                                  focusNodes[tariff].requestFocus();
                                } else {
                                  _focusRow(i + 1);
                                }
                              },
                              decoration: InputDecoration(
                                labelText: row.tariffCount > 1 ? 'Т$tariff' : 'Показание',
                                isDense: true,
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: horizontalPadding,
                                  vertical: 10,
                                ),
                                border: const OutlineInputBorder(),
                              ),
                            ),
                        ];
                        // При повороте меняем ось, сохраняя поля и фокус ввода.
                        return Flex(
                          direction: compact ? Axis.vertical : Axis.horizontal,
                          crossAxisAlignment: compact
                              ? CrossAxisAlignment.stretch
                              : CrossAxisAlignment.center,
                          children: [
                            // Если заменить Expanded на Column и одновременно
                            // убрать статус, Flutter пересоздаст и соседние
                            // поля. В Web это разрывает ввод через экранный диктор.
                            Expanded(flex: compact ? 0 : 1, child: details),
                            const SizedBox(width: 8, height: 10),
                            Wrap(spacing: 8, runSpacing: 10, children: [
                              for (final field in fields)
                                SizedBox(width: fieldWidth, child: field),
                            ]),
                            if (!compact || ed.justSaved || eval.totalDelta != null)
                              Padding(
                                padding: compact
                                    ? const EdgeInsets.only(top: 6)
                                    : const EdgeInsets.only(left: 8),
                                child: SizedBox(width: compact ? null : 90, child: status),
                              ),
                          ],
                        );
                      }),
                      if (ed.conflicts.isNotEmpty)
                        Wrap(
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text('Новые показания: ${ed.conflicts.map((i) => 'Т${i + 1} = ${[ed.initialT1, ed.initialT2, ed.initialT3][i]}').join(', ')}',
                                style: TextStyle(color: orange)),
                            TextButton(
                              onPressed: () => setState(ed.acceptRemote),
                              child: const Text('Принять с сервера'),
                            ),
                            TextButton(
                              onPressed: () => setState(ed.conflicts.clear),
                              child: const Text('Оставить мой ввод'),
                            ),
                          ],
                        ),
                      if (errText != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                errText,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: red,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              if (canReadings &&
                                  (eval.isDecreased ||
                                      errText.toLowerCase().contains('меньше')))
                                TextButton.icon(
                                  key: Key(
                                      'bulk_rollover_btn_${row.meterResourceId}'),
                                  onPressed: _canSave
                                      ? () => _openIndividualReading(row, ed)
                                      : null,
                                  style: TextButton.styleFrom(
                                    visualDensity: VisualDensity.compact,
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 8, vertical: 2),
                                    minimumSize: Size.zero,
                                    tapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                  ),
                                  icon: const Icon(Icons.replay_rounded,
                                      size: 14),
                                  label: const Text(
                                    'Переход через 0 → ввод вручную',
                                    style: TextStyle(fontSize: 11.5),
                                  ),
                                ),
                            ],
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
