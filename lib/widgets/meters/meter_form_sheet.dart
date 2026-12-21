/// Динамическая форма создания и редактирования прибора учёта (ИПУ / ОДПУ).
///
/// Адаптирует поля по правилам ГИС ЖКХ (§5.3):
/// - вид ПУ (`individual`, `collective`, `common_flat`, `room`) меняет привязку
///   к дому/ЛС/комнатам, дату опломбирования, телеметрию и датчики ОДПУ;
/// - электроэнергия открывает тарифность (1–3) и коэффициент трансформации;
/// - `auto_calc_volume` скрывает базовые показания;
/// - ЕИ фильтруются строго по таблице КР2ЕИ для каждого ресурса;
/// - поддерживает доп. ресурсы, ЛС, комнаты, связи ПУ, GIS-lock и мини-валидацию.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/meter_models.dart';
import '../../providers/meter_providers.dart';
import '../../services/meter_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/meter_number.dart';
import '../../utils/realtime_screen_mixin.dart';
import '../../services/realtime_event_bus.dart';
import '../house_selection_dialog.dart';
import '../live_conflict_guard.dart';
import 'meter_help_sheet.dart';

/// Допустимые ЕИ ОКЕИ по коммунальным ресурсам (точное зеркало скрытого листа КР2ЕИ).
const Map<String, List<({String code, String label})>> kMeterUnitsByResource = {
  'cold_water': [
    (code: '113', label: 'Кубический метр (м³)'),
    (code: '112', label: 'Литр (л)'),
  ],
  'hot_water': [
    (code: '113', label: 'Кубический метр (м³)'),
    (code: '112', label: 'Литр (л)'),
  ],
  'electricity': [
    (code: '245', label: 'Киловатт-час (кВт·ч)'),
  ],
  'gas': [
    (code: '113', label: 'Кубический метр (м³)'),
  ],
  'heat': [
    (code: '233', label: 'Гигакалория (Гкал)'),
    (code: 'A056', label: 'Гигаджоуль (ГДж)'),
    (code: '271', label: 'Джоуль (Дж)'),
    (code: '245', label: 'Киловатт-час (кВт·ч)'),
    (code: '246', label: 'Мегаватт-час (МВт·ч)'),
    (code: 'A058', label: 'Мегаджоуль (МДж)'),
  ],
  'wastewater': [
    (code: '113', label: 'Кубический метр (м³)'),
    (code: '112', label: 'Литр (л)'),
  ],
};

Future<MeterModel?> showMeterFormSheet(
  BuildContext context, {
  MeterModel? existing,
  int? defaultLocationId,
  int? defaultAccountId,
  String? defaultMeterKind,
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
    builder: (_) => FractionallySizedBox(
      heightFactor: 0.92,
      child: MeterFormSheet(
        existing: existing,
        defaultLocationId: defaultLocationId,
        defaultAccountId: defaultAccountId,
        defaultMeterKind: defaultMeterKind,
      ),
    ),
  );
}

class MeterFormSheet extends ConsumerStatefulWidget {
  final MeterModel? existing;
  final int? defaultLocationId;
  final int? defaultAccountId;
  final String? defaultMeterKind;

  const MeterFormSheet({
    super.key,
    this.existing,
    this.defaultLocationId,
    this.defaultAccountId,
    this.defaultMeterKind,
  });

  @override
  ConsumerState<MeterFormSheet> createState() => _MeterFormSheetState();
}

class _ResourceDraft {
  String resource;
  String unitCode;
  final TextEditingController baseT1;
  final TextEditingController baseT2;
  final TextEditingController baseT3;
  DateTime? baseDate;

  _ResourceDraft({
    required this.resource,
    String? unitCode,
    String? baseT1,
    String? baseT2,
    String? baseT3,
    this.baseDate,
  })  : unitCode = unitCode ?? _defaultUnitFor(resource),
        baseT1 = TextEditingController(text: baseT1 ?? ''),
        baseT2 = TextEditingController(text: baseT2 ?? ''),
        baseT3 = TextEditingController(text: baseT3 ?? '');

  static String _defaultUnitFor(String resource) {
    final list = kMeterUnitsByResource[resource];
    if (list != null && list.isNotEmpty) return list.first.code;
    return '113';
  }

  void dispose() {
    baseT1.dispose();
    baseT2.dispose();
    baseT3.dispose();
  }
}

class _RoomDraft {
  final TextEditingController number;
  final TextEditingController gisUniqueNumber;

  _RoomDraft({String? number, String? gisUniqueNumber})
      : number = TextEditingController(text: number ?? ''),
        gisUniqueNumber = TextEditingController(text: gisUniqueNumber ?? '');

  void dispose() {
    number.dispose();
    gisUniqueNumber.dispose();
  }
}

class _LinkDraft {
  final TextEditingController gisMeterNumber;

  _LinkDraft({String? gisMeterNumber})
      : gisMeterNumber = TextEditingController(text: gisMeterNumber ?? '');

  void dispose() => gisMeterNumber.dispose();
}

class _MeterFormSheetState extends ConsumerState<MeterFormSheet>
    with RealtimeScreenMixin<MeterFormSheet> {
  int _meterRequest = 0;
  int _locationsRequest = 0;
  int _accountsRequest = 0;
  MeterModel? _existing;
  LiveConflictController? _conflict;
  bool _checking = false;
  bool _failedRefresh = false;
  late String _meterKind;
  int? _locationId;
  final List<int> _accountIds = [];
  final Map<int, String> _accountLabels = {};
  List<Map<String, dynamic>> _locations = const [];
  List<Map<String, dynamic>> _locationAccounts = const [];
  bool _loadingRefs = false;

  late final TextEditingController _serialCtrl;
  late final TextEditingController _brandCtrl;
  late final TextEditingController _modelCtrl;
  late final TextEditingController _gisNumCtrl;
  late final TextEditingController _coeffCtrl;
  late final TextEditingController _digitsCtrl;
  late final TextEditingController _intervalCtrl;
  late final TextEditingController _remoteInfoCtrl;
  late final TextEditingController _tempInfoCtrl;
  late final TextEditingController _pressureInfoCtrl;
  late final TextEditingController _notesCtrl;

  int _tariffCount = 1;
  bool _autoCalcVolume = false;
  bool _remoteReading = false;
  bool _multiMeterVolume = false;
  String? _installPlace;
  bool _hasTempSensor = false;
  bool _hasPressureSensor = false;
  bool _confirmGisKeyChange = false;

  DateTime? _installDate;
  DateTime? _commissioningDate;
  DateTime? _lastVerificationDate;
  DateTime? _factorySealDate;

  final List<_ResourceDraft> _resources = [];
  final List<_RoomDraft> _rooms = [];
  final List<_LinkDraft> _links = [];

  bool _submitting = false;
  String? _error;

  bool get _isEdit => _existing != null;
  bool get _isOdpu => _meterKind == 'collective';
  bool get _isRoom => _meterKind == 'room';
  bool get _hasElectricity =>
      _resources.any((r) => r.resource == 'electricity');

  bool get _gisKeyModified {
    final ex = _existing;
    if (ex == null || !ex.gisReadingsLocked) return false;
    final oldResources = ex.resources.map((r) => r.resource).toSet();
    final newResources = _resources.map((r) => r.resource).toSet();
    final resourcesChanged = oldResources.length != newResources.length ||
        !oldResources.containsAll(newResources);
    return ex.serialNumber != _serialCtrl.text.trim() ||
        ex.meterKind != _meterKind ||
        resourcesChanged;
  }

  @override
  void initState() {
    super.initState();
    _existing = widget.existing;
    final ex = _existing;
    _meterKind = ex?.meterKind ?? widget.defaultMeterKind ?? 'individual';
    _locationId = ex?.locationId ?? widget.defaultLocationId;
    _tariffCount = ex?.tariffCount ?? 1;
    _autoCalcVolume = ex?.autoCalcVolume ?? false;
    _remoteReading = ex?.remoteReading ?? false;
    _multiMeterVolume = ex?.multiMeterVolume ?? false;
    _installPlace = switch (ex?.installPlace) {
      'inlet' || 'outlet' => ex!.installPlace,
      'supply' => 'inlet',
      'return' => 'outlet',
      _ => null,
    };
    _hasTempSensor = ex?.hasTempSensor ?? false;
    _hasPressureSensor = ex?.hasPressureSensor ?? false;

    _serialCtrl = TextEditingController(text: ex?.serialNumber ?? '');
    _brandCtrl = TextEditingController(text: ex?.brand ?? '');
    _modelCtrl = TextEditingController(text: ex?.model ?? '');
    _gisNumCtrl = TextEditingController(text: ex?.gisMeterNumber ?? '');
    _coeffCtrl = TextEditingController(text: ex?.transformationCoeff ?? '');
    _digitsCtrl = TextEditingController(
      text: ex?.digitCapacity?.toString() ?? '',
    );
    _intervalCtrl = TextEditingController(
      text: ex?.verificationIntervalYears?.toString() ?? '6',
    );
    _remoteInfoCtrl = TextEditingController(text: ex?.remoteSystemInfo ?? '');
    _tempInfoCtrl = TextEditingController(text: ex?.tempSensorInfo ?? '');
    _pressureInfoCtrl =
        TextEditingController(text: ex?.pressureSensorInfo ?? '');
    _notesCtrl = TextEditingController(text: ex?.notes ?? '');

    _installDate = _parseIso(ex?.installDate);
    _commissioningDate = _parseIso(ex?.commissioningDate) ?? DateTime.now();
    _lastVerificationDate = _parseIso(ex?.lastVerificationDate);
    _factorySealDate = _parseIso(ex?.factorySealDate);

    if (ex != null && ex.resources.isNotEmpty) {
      for (final r in ex.resources) {
        _resources.add(_ResourceDraft(
          resource: r.resource,
          unitCode: r.effectiveUnitCode ?? r.unitCode,
          baseT1: r.baseValueT1,
          baseT2: r.baseValueT2,
          baseT3: r.baseValueT3,
          baseDate: _parseIso(r.baseReadingDate),
        ));
      }
    } else {
      _resources.add(_ResourceDraft(resource: 'cold_water'));
    }

    if (ex != null) {
      for (final a in ex.accounts) {
        _accountIds.add(a.accountId);
        _accountLabels[a.accountId] = _formatAccountLabel(
          number: a.accountNumber,
          fio: a.fio,
          apt: a.apartment,
          id: a.accountId,
        );
      }
      for (final rm in ex.rooms) {
        _rooms.add(_RoomDraft(
          number: rm.roomNumber,
          gisUniqueNumber: rm.gisRoomUniqueNumber,
        ));
      }
      for (final lk in ex.links) {
        _links.add(_LinkDraft(gisMeterNumber: lk.linkedGisMeterNumber));
      }
    } else if (widget.defaultAccountId != null) {
      _accountIds.add(widget.defaultAccountId!);
      _accountLabels[widget.defaultAccountId!] =
          'Л/С #${widget.defaultAccountId}';
    }

    for (final c in [
      _serialCtrl,
      _brandCtrl,
      _modelCtrl,
      _remoteInfoCtrl,
      _tempInfoCtrl,
      _pressureInfoCtrl,
    ]) {
      c.addListener(_refreshState);
    }

    if (ex != null) {
      _conflict = LiveConflictController(
        entityType: 'meter',
        entityId: ex.id,
        initialVersion: ex.updatedAt,
        detectChanges: true,
        readCurrentValues: _readDraft,
        onCleanPatch: _patchDraft,
      )..addListener(_refreshState);
      _conflict!.resetDirty();
      subscribeRealtime(
        const {'meter'},
        where: (e) => affectsMeter(e, ex.id),
        readsFromServer: true,
        onEvents: (events) {
          final removed = events.where((e) => e.entityType == 'meter' &&
              e.action == RealtimeAction.delete && e.affectsId(ex.id)).firstOrNull;
          if (removed != null) {
            ++_meterRequest;
            _checking = false;
            _conflict!.handleRemoteEvent(removed);
          } else {
            _refreshMeter();
          }
        },
      );
    }
    subscribeRealtime(
      const {'account', 'saved_location', 'gis_room'},
      readsFromServer: true,
      onEvents: (events) {
        if (events.any((e) => e.matchesEntity('saved_location'))) {
          _loadReferences();
        } else if (_locationId != null) {
          _loadAccountsForLocation(_locationId!);
        }
      },
    );
    _loadReferences();
  }

  Map<String, TextEditingController> get _editors => {
    'serial_number': _serialCtrl,
    'brand': _brandCtrl,
    'model': _modelCtrl,
    'gis_meter_number': _gisNumCtrl,
    'transformation_coeff': _coeffCtrl,
    'digit_capacity': _digitsCtrl,
    'verification_interval_years': _intervalCtrl,
    'remote_system_info': _remoteInfoCtrl,
    'temp_sensor_info': _tempInfoCtrl,
    'pressure_sensor_info': _pressureInfoCtrl,
    'notes': _notesCtrl,
  };

  String? _iso(DateTime? date) => date == null ? null : MeterUiHelper.toIsoDate(date);

  Map<String, dynamic> _readDraft() => {
    for (final entry in _editors.entries) entry.key: entry.value.text.trim(),
    'meter_kind': _meterKind,
    'location_id': _locationId,
    'tariff_count': _tariffCount,
    'auto_calc_volume': _autoCalcVolume,
    'remote_reading': _remoteReading,
    'multi_meter_volume': _multiMeterVolume,
    'install_place': _installPlace,
    'has_temp_sensor': _hasTempSensor,
    'has_pressure_sensor': _hasPressureSensor,
    'install_date': _iso(_installDate),
    'commissioning_date': _iso(_commissioningDate),
    'last_verification_date': _iso(_lastVerificationDate),
    'factory_seal_date': _iso(_factorySealDate),
    'resources': [for (final r in _resources) [
      r.resource, r.unitCode, r.baseT1.text.trim(), r.baseT2.text.trim(),
      r.baseT3.text.trim(), _iso(r.baseDate),
    ]],
    'accounts': List<int>.of(_accountIds),
    'rooms': [for (final r in _rooms) [r.number.text.trim(), r.gisUniqueNumber.text.trim()]],
    'links': [for (final l in _links) l.gisMeterNumber.text.trim()],
  };

  Map<String, dynamic> _readMeter(MeterModel m) => {
    'serial_number': m.serialNumber,
    'brand': m.brand,
    'model': m.model,
    'gis_meter_number': m.gisMeterNumber,
    'transformation_coeff': m.transformationCoeff,
    'digit_capacity': m.digitCapacity,
    'remote_system_info': m.remoteSystemInfo,
    'temp_sensor_info': m.tempSensorInfo,
    'pressure_sensor_info': m.pressureSensorInfo,
    'notes': m.notes,
    'meter_kind': m.meterKind,
    'location_id': m.locationId,
    'tariff_count': m.tariffCount,
    'auto_calc_volume': m.autoCalcVolume,
    'remote_reading': m.remoteReading,
    'multi_meter_volume': m.multiMeterVolume,
    'has_temp_sensor': m.hasTempSensor,
    'has_pressure_sensor': m.hasPressureSensor,
    'install_date': m.installDate,
    'commissioning_date': m.commissioningDate,
    'last_verification_date': m.lastVerificationDate,
    'factory_seal_date': m.factorySealDate,
    'verification_interval_years': m.verificationIntervalYears ?? 6,
    'install_place': switch (m.installPlace) {
      'supply' => 'inlet', 'return' => 'outlet', _ => m.installPlace,
    },
    'resources': [for (final r in m.resources) [
      r.resource, r.effectiveUnitCode ?? r.unitCode ?? _ResourceDraft._defaultUnitFor(r.resource),
      r.baseValueT1, r.baseValueT2, r.baseValueT3, r.baseReadingDate,
    ]],
    'accounts': [for (final a in m.accounts) a.accountId],
    'rooms': [for (final r in m.rooms) [r.roomNumber, r.gisRoomUniqueNumber]],
    'links': [for (final l in m.links) l.linkedGisMeterNumber],
  };

  void _patchDraft(Map<String, dynamic> patch) {
    for (final entry in _editors.entries) {
      if (patch.containsKey(entry.key)) entry.value.text = patch[entry.key]?.toString() ?? '';
    }
    if (patch.containsKey('meter_kind')) _meterKind = patch['meter_kind'];
    if (patch.containsKey('location_id')) _locationId = patch['location_id'];
    if (patch.containsKey('tariff_count')) _tariffCount = patch['tariff_count'];
    if (patch.containsKey('auto_calc_volume')) _autoCalcVolume = patch['auto_calc_volume'];
    if (patch.containsKey('remote_reading')) _remoteReading = patch['remote_reading'];
    if (patch.containsKey('multi_meter_volume')) _multiMeterVolume = patch['multi_meter_volume'];
    if (patch.containsKey('install_place')) _installPlace = patch['install_place'];
    if (patch.containsKey('has_temp_sensor')) _hasTempSensor = patch['has_temp_sensor'];
    if (patch.containsKey('has_pressure_sensor')) _hasPressureSensor = patch['has_pressure_sensor'];
    if (patch.containsKey('install_date')) _installDate = _parseIso(patch['install_date']);
    if (patch.containsKey('commissioning_date')) _commissioningDate = _parseIso(patch['commissioning_date']);
    if (patch.containsKey('last_verification_date')) _lastVerificationDate = _parseIso(patch['last_verification_date']);
    if (patch.containsKey('factory_seal_date')) _factorySealDate = _parseIso(patch['factory_seal_date']);
    if (patch.containsKey('accounts')) {
      _accountIds..clear()..addAll((patch['accounts'] as List).cast<int>());
    }
    if (patch.containsKey('resources')) {
      for (final draft in _resources) { draft.dispose(); }
      _resources.clear();
      for (final row in patch['resources'] as List) {
        _resources.add(_ResourceDraft(resource: row[0], unitCode: row[1], baseT1: row[2],
          baseT2: row[3], baseT3: row[4], baseDate: _parseIso(row[5])));
      }
    }
    if (patch.containsKey('rooms')) {
      for (final room in _rooms) { room.dispose(); }
      _rooms.clear();
      for (final row in patch['rooms'] as List) {
        _rooms.add(_RoomDraft(number: row[0], gisUniqueNumber: row[1]));
      }
    }
    if (patch.containsKey('links')) {
      for (final link in _links) { link.dispose(); }
      _links.clear();
      for (final number in patch['links'] as List) {
        _links.add(_LinkDraft(gisMeterNumber: number));
      }
    }
    if ((patch.containsKey('location_id') || patch.containsKey('accounts')) && _locationId != null) {
      _loadAccountsForLocation(_locationId!);
    }
  }

  Future<void> _refreshMeter() async {
    final request = ++_meterRequest;
    final id = _existing!.id;
    setState(() => _checking = true);
    try {
      final fresh = await ref.read(meterServiceProvider).getMeter(id);
      if (!mounted || request != _meterRequest) return;
      _existing = fresh;
      _failedRefresh = false;
      _conflict!.applySnapshot(_readMeter(fresh), version: fresh.updatedAt);
    } catch (error) {
      if (!mounted || request != _meterRequest) return;
      final parsed = extractMeterError(error);
      if (parsed.statusCode == 404) {
        _conflict!.handleRemoteEvent(RealtimeDomainEvent.fromActionMap({
          'entity_type': 'meter', 'entity_id': id, 'action_type': 'delete',
        }));
      } else {
        _failedRefresh = true;
        _error = parsed.message;
      }
    } finally {
      if (mounted && request == _meterRequest) setState(() => _checking = false);
    }
  }

  DateTime? _parseIso(String? iso) =>
      iso != null && iso.isNotEmpty ? DateTime.tryParse(iso) : null;

  void _refreshState() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _conflict?.dispose();
    _serialCtrl.dispose();
    _brandCtrl.dispose();
    _modelCtrl.dispose();
    _gisNumCtrl.dispose();
    _coeffCtrl.dispose();
    _digitsCtrl.dispose();
    _intervalCtrl.dispose();
    _remoteInfoCtrl.dispose();
    _tempInfoCtrl.dispose();
    _pressureInfoCtrl.dispose();
    _notesCtrl.dispose();
    for (final r in _resources) {
      r.dispose();
    }
    for (final rm in _rooms) {
      rm.dispose();
    }
    for (final lk in _links) {
      lk.dispose();
    }
    super.dispose();
  }

  String _formatAccountLabel({
    String? number,
    String? fio,
    String? apt,
    required int id,
  }) {
    final parts = <String>[
      if (apt != null && apt.isNotEmpty) 'кв. $apt',
      if (number != null && number.isNotEmpty) 'Л/С $number' else 'Л/С #$id',
      if (fio != null && fio.isNotEmpty) fio,
    ];
    return parts.join(' · ');
  }

  void _selectLocation(int? id, {String? name}) {
    if (id == _locationId) return;
    setState(() {
      _locationId = id;
      if (name != null) {
        _locations = [..._locations.take(MeterService.locationMenuLimit)];
        if (!_locations.any((row) => row['id'] == id)) _locations.add({'id': id, 'name': name});
      }
      _accountIds.clear();
      _accountLabels.clear();
      _locationAccounts = const [];
    });
    if (id != null) _loadAccountsForLocation(id);
  }

  Future<void> _loadReferences() async {
    final request = ++_locationsRequest;
    setState(() => _loadingRefs = true);
    try {
      final locs = await ref.read(meterServiceProvider).pickerLocations([?_locationId]);
      if (!mounted || request != _locationsRequest) return;
      setState(() {
        _locations = locs;
        if (_locationId == null && locs.length == 1) {
          _locationId = (locs.first['id'] as num?)?.toInt();
        }
      });
      if (_locationId != null) {
        await _loadAccountsForLocation(_locationId!);
      }
    } catch (_) {
      // Справочники домов/ЛС опциональны (например в изолированных виджет-тестах).
    } finally {
      if (mounted && request == _locationsRequest) setState(() => _loadingRefs = false);
    }
  }

  Future<void> _loadAccountsForLocation(int locationId) async {
    final request = ++_accountsRequest;
    try {
      final list = await ref.read(meterServiceProvider).listLocationAccounts(locationId);
      if (!mounted || request != _accountsRequest || locationId != _locationId) return;
      setState(() {
        _locationAccounts = list;
        for (final a in list) {
          final id = (a['id'] as num?)?.toInt();
          if (id != null && _accountIds.contains(id)) {
            _accountLabels[id] = _formatAccountLabel(
              number: a['account_number']?.toString(),
              fio: a['fio']?.toString(),
              apt: a['gis_premises_number']?.toString(),
              id: id,
            );
          }
        }
      });
    } catch (_) {}
  }

  /// Встроенная клиентская мини-валидация готовности к выгрузке в ГИС ЖКХ.
  List<String> _gisReadinessWarnings() {
    final issues = <String>[];
    if (_locationId == null) issues.add('Не выбран дом (МКД/ЖД)');
    if (!_isOdpu && _accountIds.isEmpty) {
      issues.add('Не привязан лицевой счёт');
    }
    if (_isRoom && _rooms.isEmpty) {
      issues.add('Для комнатного ПУ укажите хотя бы одну комнату');
    }
    if (_serialCtrl.text.trim().isEmpty) issues.add('Пустой заводской номер');
    if (_brandCtrl.text.trim().isEmpty) issues.add('Пустая марка ПУ');
    if (_modelCtrl.text.trim().isEmpty) issues.add('Пустая модель ПУ');
    if (_commissioningDate == null) {
      issues.add('Не указана дата ввода в эксплуатацию');
    }
    if (_isOdpu && _factorySealDate == null) {
      issues.add('Для ОДПУ в ГИС требуется дата опломбирования изготовителем');
    }
    if (_remoteReading && _isOdpu && _remoteInfoCtrl.text.trim().isEmpty) {
      issues.add('Укажите сведения о системе удалённого сбора (телеметрии)');
    }
    if (_multiMeterVolume && (_installPlace == null || _installPlace!.isEmpty)) {
      issues.add('Выберите место установки при признаке «несколько ПУ»');
    }
    if (_isOdpu && _hasTempSensor && _tempInfoCtrl.text.trim().isEmpty) {
      issues.add('Укажите сведения о датчике температуры');
    }
    if (_isOdpu && _hasPressureSensor && _pressureInfoCtrl.text.trim().isEmpty) {
      issues.add('Укажите сведения о датчике давления');
    }
    if (!_autoCalcVolume) {
      for (final r in _resources) {
        if (r.baseT1.text.trim().isEmpty) {
          issues.add(
            'Нет базового показания для «${MeterUiHelper.resourceShortLabel(r.resource)}»',
          );
        }
      }
    }
    return issues;
  }

  Future<DateTime?> _pickDate(DateTime? initial) {
    return showDatePicker(
      context: context,
      initialDate: initial ?? DateTime.now(),
      firstDate: DateTime(1990),
      lastDate: DateTime.now().add(const Duration(days: 365 * 2)),
    );
  }

  Future<void> _pickAccountDialog() async {
    final locationId = _locationId;
    if (_locationAccounts.isEmpty && locationId != null) {
      await _loadAccountsForLocation(locationId);
    }
    if (!mounted || locationId != _locationId) return;

    var filtered = List<Map<String, dynamic>>.from(_locationAccounts);

    await showDialog<void>(
      context: context,
      builder: (dlgCtx) => StatefulBuilder(
        builder: (dlgCtx, ss) => AlertDialog(
          title: const Text('Привязать лицевой счёт'),
          content: SizedBox(
            width: 400,
            height: 360,
            child: Column(
              children: [
                TextField(
                  decoration: const InputDecoration(
                    hintText: 'Поиск по кв., Л/С, ФИО…',
                    prefixIcon: Icon(Icons.search_rounded),
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (q) {
                    final needle = q.trim().toLowerCase();
                    ss(() {
                      filtered = _locationAccounts.where((a) {
                        final hay =
                            '${a['gis_premises_number'] ?? ''} ${a['account_number'] ?? ''} ${a['fio'] ?? ''} ${a['address'] ?? ''}'
                                .toLowerCase();
                        return hay.contains(needle);
                      }).toList();
                    });
                  },
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: filtered.isEmpty
                      ? const Center(
                          child: Text(
                            'Лицевые счета не найдены. Выберите дом выше.',
                            textAlign: TextAlign.center,
                          ),
                        )
                      : ListView.builder(
                          itemCount: filtered.length,
                          itemBuilder: (_, i) {
                            final a = filtered[i];
                            final id = (a['id'] as num?)?.toInt();
                            if (id == null) return const SizedBox.shrink();
                            final selected = _accountIds.contains(id);
                            final label = _formatAccountLabel(
                              number: a['account_number']?.toString(),
                              fio: a['fio']?.toString(),
                              apt: a['gis_premises_number']?.toString(),
                              id: id,
                            );
                            return CheckboxListTile(
                              dense: true,
                              value: selected,
                              title: Text(label, style: const TextStyle(fontSize: 13)),
                              onChanged: (v) {
                                ss(() {
                                  if (v == true) {
                                    if (!_accountIds.contains(id)) {
                                      _accountIds.add(id);
                                    }
                                    _accountLabels[id] = label;
                                  } else {
                                    _accountIds.remove(id);
                                  }
                                });
                                setState(() {});
                              },
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(dlgCtx),
              child: const Text('Готово'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _submit() async {
    if (_checking || _failedRefresh || _conflict?.hasWarning == true) return;
    final serial = _serialCtrl.text.trim();
    final brand = _brandCtrl.text.trim();
    final model = _modelCtrl.text.trim();
    if (serial.isEmpty || brand.isEmpty || model.isEmpty) {
      setState(() => _error = 'Заполните заводской номер, марку и модель ПУ');
      return;
    }
    if (_resources.isEmpty) {
      setState(() => _error = 'Добавьте хотя бы один коммунальный ресурс');
      return;
    }
    final seenResources = <String>{};
    for (final r in _resources) {
      if (!seenResources.add(r.resource)) {
        setState(
          () => _error =
              'Ресурс «${MeterUiHelper.resourceLabel(r.resource)}» указан дважды',
        );
        return;
      }
    }

    MeterNumber? coeff;
    if (_hasElectricity && _coeffCtrl.text.trim().isNotEmpty) {
      coeff = MeterNumber.tryParse(_coeffCtrl.text, maxFrac: 2);
      if (coeff == null || !coeff.isPositive) {
        setState(() => _error = 'Коэффициент трансформации должен быть > 0 (до 2 знаков)');
        return;
      }
    }

    int? digits;
    if (_digitsCtrl.text.trim().isNotEmpty) {
      digits = int.tryParse(_digitsCtrl.text.trim());
      if (digits == null || digits < 1 || digits > 15) {
        setState(() => _error = 'Разрядность должна быть от 1 до 15');
        return;
      }
    }

    int? interval;
    if (_intervalCtrl.text.trim().isNotEmpty) {
      interval = int.tryParse(_intervalCtrl.text.trim());
      if (interval == null || interval < 1 || interval > 20) {
        setState(() => _error = 'Межповерочный интервал должен быть от 1 до 20 лет');
        return;
      }
    }

    if (_gisKeyModified && !_confirmGisKeyChange) {
      setState(
        () => _error =
            'Подтвердите изменение ключевых реквизитов ПУ с переданными показаниями в ГИС',
      );
      return;
    }

    final resourcesPayload = <Map<String, dynamic>>[];
    for (int i = 0; i < _resources.length; i++) {
      final r = _resources[i];
      String? b1;
      String? b2;
      String? b3;
      if (!_autoCalcVolume) {
        if (r.baseT1.text.trim().isNotEmpty) {
          final p = MeterNumber.tryParse(r.baseT1.text);
          if (p == null) {
            setState(() => _error = 'Неверное базовое Т1 у «${MeterUiHelper.resourceShortLabel(r.resource)}»');
            return;
          }
          b1 = p.toApiString();
        }
        if (r.resource == 'electricity' && _tariffCount >= 2 && r.baseT2.text.trim().isNotEmpty) {
          final p = MeterNumber.tryParse(r.baseT2.text);
          if (p == null) {
            setState(() => _error = 'Неверное базовое Т2');
            return;
          }
          b2 = p.toApiString();
        }
        if (r.resource == 'electricity' && _tariffCount >= 3 && r.baseT3.text.trim().isNotEmpty) {
          final p = MeterNumber.tryParse(r.baseT3.text);
          if (p == null) {
            setState(() => _error = 'Неверное базовое Т3');
            return;
          }
          b3 = p.toApiString();
        }
      }
      resourcesPayload.add({
        'resource': r.resource,
        'unit_code': r.unitCode,
        'is_primary': i == 0,
        'sort_order': i,
        'base_value_t1': ?b1,
        'base_value_t2': ?b2,
        'base_value_t3': ?b3,
        if (!_autoCalcVolume && (r.baseDate != null || b1 != null))
          'base_reading_date': MeterUiHelper.toIsoDate(
            r.baseDate ?? _commissioningDate ?? DateTime.now(),
          ),
      });
    }

    final accountsPayload = _isOdpu
        ? const <Map<String, dynamic>>[]
        : [
            for (int i = 0; i < _accountIds.length; i++)
              {'account_id': _accountIds[i], 'is_primary': i == 0},
          ];

    final roomsPayload = _isRoom
        ? [
            for (int i = 0; i < _rooms.length; i++)
              if (_rooms[i].number.text.trim().isNotEmpty ||
                  _rooms[i].gisUniqueNumber.text.trim().isNotEmpty)
                {
                  if (_rooms[i].number.text.trim().isNotEmpty)
                    'room_number': _rooms[i].number.text.trim(),
                  if (_rooms[i].gisUniqueNumber.text.trim().isNotEmpty)
                    'gis_room_unique_number':
                        _rooms[i].gisUniqueNumber.text.trim(),
                  'is_primary': i == 0,
                },
          ]
        : const <Map<String, dynamic>>[];

    final linksPayload = _multiMeterVolume
        ? [
            for (int i = 0; i < _links.length; i++)
              if (_links[i].gisMeterNumber.text.trim().isNotEmpty)
                {
                  'linked_gis_meter_number':
                      _links[i].gisMeterNumber.text.trim(),
                  'is_primary': i == 0,
                },
          ]
        : const <Map<String, dynamic>>[];

    final payload = <String, dynamic>{
      'meter_kind': _meterKind,
      if (_isEdit || _locationId != null) 'location_id': _locationId,
      'serial_number': serial,
      'brand': brand,
      'model': model,
      if (_gisNumCtrl.text.trim().isNotEmpty)
        'gis_meter_number': _gisNumCtrl.text.trim(),
      'tariff_count': _hasElectricity ? _tariffCount : 1,
      if (_hasElectricity && coeff != null)
        'transformation_coeff': coeff.toApiString(),
      'digit_capacity': ?digits,
      'remote_reading': _remoteReading,
      if (_remoteReading && _remoteInfoCtrl.text.trim().isNotEmpty)
        'remote_system_info': _remoteInfoCtrl.text.trim(),
      'multi_meter_volume': _multiMeterVolume,
      if (_multiMeterVolume && _installPlace != null)
        'install_place': _installPlace,
      'has_temp_sensor': _isOdpu ? _hasTempSensor : false,
      if (_isOdpu && _hasTempSensor && _tempInfoCtrl.text.trim().isNotEmpty)
        'temp_sensor_info': _tempInfoCtrl.text.trim(),
      'has_pressure_sensor': _isOdpu ? _hasPressureSensor : false,
      if (_isOdpu &&
          _hasPressureSensor &&
          _pressureInfoCtrl.text.trim().isNotEmpty)
        'pressure_sensor_info': _pressureInfoCtrl.text.trim(),
      'auto_calc_volume': _autoCalcVolume,
      if (_installDate != null)
        'install_date': MeterUiHelper.toIsoDate(_installDate!),
      if (_commissioningDate != null)
        'commissioning_date': MeterUiHelper.toIsoDate(_commissioningDate!),
      if (_lastVerificationDate != null)
        'last_verification_date':
            MeterUiHelper.toIsoDate(_lastVerificationDate!),
      if (_isOdpu && _factorySealDate != null)
        'factory_seal_date': MeterUiHelper.toIsoDate(_factorySealDate!),
      'verification_interval_years': ?interval,
      if (_notesCtrl.text.trim().isNotEmpty) 'notes': _notesCtrl.text.trim(),
      'resources': resourcesPayload,
      'accounts': accountsPayload,
      'rooms': roomsPayload,
      'links': linksPayload,
      if (_isEdit && _confirmGisKeyChange) 'confirm_gis_key_change': true,
    };

    setState(() {
      _submitting = true;
      _error = null;
    });

    try {
      final service = ref.read(meterServiceProvider);
      final saved = _isEdit
          ? await service.updateMeter(
              _existing!.id,
              payload,
              ifUnmodifiedSince: _conflict?.baseVersion,
            )
          : await service.createMeter(payload);
      if (mounted) Navigator.of(context).pop(saved);
    } catch (e) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _error = extractMeterError(e).message;
        });
        if (_isEdit && extractMeterError(e).statusCode == 409) _refreshMeter();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);
    final readinessIssues = _gisReadinessWarnings();

    return Column(
      children: [
        // ── Шапка ──
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 12, 10, 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  _isEdit
                      ? 'Редактирование ПУ № ${_existing!.serialNumber}'
                      : 'Новый прибор учёта',
                  style: const TextStyle(
                    fontSize: 17,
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
        ),
        const Divider(height: 1),

        if (_conflict != null)
          LiveConflictBanner(
            controller: _conflict!,
            entityLabel: 'Прибор учёта',
            onCloseDeleted: () => Navigator.of(context).pop(),
          ),
        if (_checking) const LinearProgressIndicator(),
        if (_failedRefresh)
          TextButton(onPressed: _checking ? null : _refreshMeter, child: const Text('Повторить обновление прибора')),

        // ── Тело формы ──
        Expanded(
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              18,
              14,
              18,
              24 + MediaQuery.of(context).viewInsets.bottom,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // ── Баннер GIS-lock ──
                if (_existing?.gisReadingsLocked == true) ...[
                  Container(
                    key: const Key('meter_form_gis_lock_banner'),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: orange.withAlpha(24),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: orange.withAlpha(110)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.lock_outline_rounded, color: orange, size: 18),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'По ПУ уже переданы показания в ГИС ЖКХ. Изменение заводского номера, вида ПУ или состава ресурсов может вызвать отказ/дубль в ГИС.',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: orange,
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (_gisKeyModified)
                          CheckboxListTile(
                            key: const Key('meter_form_gis_lock_confirm'),
                            value: _confirmGisKeyChange,
                            onChanged: (v) =>
                                setState(() => _confirmGisKeyChange = v ?? false),
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            controlAffinity: ListTileControlAffinity.leading,
                            title: const Text(
                              'Подтверждаю изменение ключевых реквизитов ГИС',
                              style: TextStyle(fontSize: 12.5),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                ],

                // ── Вид ПУ ──
                DropdownButtonFormField<String>(
                  key: const Key('meter_form_kind_dropdown'),
                  isExpanded: true,
                  initialValue: _meterKind,
                  decoration: const InputDecoration(
                    labelText: 'Вид прибора учёта *',
                    helperText:
                        'ИПУ — квартирный; ОДПУ — общедомовой; Общий/Комнатный — для коммунальной квартиры',
                    helperMaxLines: 3,
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: [
                    for (final k in MeterUiHelper.meterKindCodes)
                      DropdownMenuItem(
                        value: k,
                        child: Text(MeterUiHelper.meterKindLabel(k)),
                      ),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => _meterKind = v);
                  },
                ),
                const SizedBox(height: 12),

                // ── Дом (МКД/ЖД) ──
                if (_locations.length >= MeterService.locationMenuLimit)
                  HousePickerButton(
                    key: const Key('meter_form_location_dropdown'),
                    label: _locations.where((r) => r['id'] == _locationId).firstOrNull?['name']?.toString()
                        ?? (_isOdpu ? 'Выбрать дом (МКД) *' : 'Выбрать дом'),
                    onSelected: (house) => _selectLocation(house.id, name: house.name),
                    onClear: _locationId == null ? null : () => _selectLocation(null),
                  )
                else if (_locations.isNotEmpty)
                  DropdownButtonFormField<int?>(
                    key: const Key('meter_form_location_dropdown'),
                    isExpanded: true,
                    initialValue: _locations.any(
                      (l) => (l['id'] as num?)?.toInt() == _locationId,
                    )
                        ? _locationId
                        : null,
                    decoration: InputDecoration(
                      labelText: _isOdpu ? 'Дом (МКД) *' : 'Дом',
                      helperText: _isOdpu
                          ? 'Обязательно для общедомового счётчика — по дому подставится уникальный номер из ГИС ЖКХ'
                          : 'Выберите дом, чтобы подобрать квартиру и лицевой счёт ниже',
                      helperMaxLines: 3,
                      border: const OutlineInputBorder(),
                      isDense: true,
                      suffixIcon: _loadingRefs
                          ? const Padding(
                              padding: EdgeInsets.all(10),
                              child: SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              ),
                            )
                          : null,
                    ),
                    items: [
                      const DropdownMenuItem<int?>(
                        value: null,
                        child: Text('Не выбран'),
                      ),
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
                    onChanged: _selectLocation,
                  ),

                // ── Лицевые счета (только для не-ОДПУ) ──
                if (!_isOdpu) ...[
                  const SizedBox(height: 12),
                  Container(
                    key: const Key('meter_form_accounts_section'),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppTheme.subtleFill(context),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Expanded(
                              child: Text(
                                'Лицевые счета (основной и доп. ЛС)',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            TextButton.icon(
                              onPressed: _pickAccountDialog,
                              icon: const Icon(Icons.add_rounded, size: 16),
                              label: const Text('Выбрать Л/С'),
                            ),
                          ],
                        ),
                        const MeterActionHint(
                          'Нажмите «Выбрать Л/С», чтобы найти квартиру по номеру, ФИО или лицевому счёту — это свяжет счётчик с кассой и кабинетом жильца',
                          padding: EdgeInsets.only(bottom: 6),
                        ),
                        if (_accountIds.isEmpty)
                          Text(
                            'Л/С не привязан',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: cs.onSurface.withAlpha(140),
                            ),
                          )
                        else
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (final id in _accountIds)
                                InputChip(
                                  label: Text(
                                    _accountLabels[id] ?? 'Л/С #$id',
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                  onDeleted: () =>
                                      setState(() => _accountIds.remove(id)),
                                ),
                            ],
                          ),
                      ],
                    ),
                  ),
                ],

                // ── Комнаты (только для комнатного ПУ) ──
                if (_isRoom) ...[
                  const SizedBox(height: 12),
                  Container(
                    key: const Key('meter_form_rooms_section'),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppTheme.subtleFill(context),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Expanded(
                              child: Text(
                                'Комнаты (для комнатного ПУ)',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            TextButton.icon(
                              onPressed: () =>
                                  setState(() => _rooms.add(_RoomDraft())),
                              icon: const Icon(Icons.add_rounded, size: 16),
                              label: const Text('Комната'),
                            ),
                          ],
                        ),
                        const MeterFieldHint(
                          'Укажите номер комнаты и её уникальный номер из ГИС ЖКХ (заполняется автоматически после загрузки «Экспорт объектов ЖФ»)',
                          padding: EdgeInsets.only(bottom: 6),
                        ),
                        for (int i = 0; i < _rooms.length; i++) ...[
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _rooms[i].number,
                                  decoration: const InputDecoration(
                                    labelText: '№ комнаты',
                                    isDense: true,
                                    border: OutlineInputBorder(),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                flex: 2,
                                child: TextField(
                                  controller: _rooms[i].gisUniqueNumber,
                                  decoration: const InputDecoration(
                                    labelText: 'Уникальный № комнаты ГИС',
                                    isDense: true,
                                    border: OutlineInputBorder(),
                                  ),
                                ),
                              ),
                              IconButton(
                                icon: const Icon(Icons.delete_outline_rounded, size: 18),
                                onPressed: () => setState(() {
                                  _rooms[i].dispose();
                                  _rooms.removeAt(i);
                                }),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                        ],
                      ],
                    ),
                  ),
                ],

                const SizedBox(height: 12),

                // ── Заводской номер, марка, модель, номер ГИС ──
                TextField(
                  key: const Key('meter_form_serial_field'),
                  controller: _serialCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Заводской номер *',
                    helperText: 'Точно как в паспорте прибора, без лишних пробелов',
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
                        key: const Key('meter_form_brand_field'),
                        controller: _brandCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Марка *',
                          hintText: 'Напр. Бетар',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        key: const Key('meter_form_model_field'),
                        controller: _modelCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Модель *',
                          hintText: 'Напр. СХВ-15',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                  ],
                ),
                const MeterFieldHint(
                  'Марка (производитель) и модель из паспорта прибора — обязательны для выгрузки в ГИС ЖКХ',
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _gisNumCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Номер ПУ в ГИС ЖКХ (если уже размещён)',
                    helperText:
                        'Для нового счётчика оставьте пустым — заполнится сам после выгрузки в ГИС и загрузки ответа',
                    helperMaxLines: 3,
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 12),

                // ── Переключатель авторасчёта объёма ──
                SwitchListTile(
                  key: const Key('meter_form_auto_calc_switch'),
                  value: _autoCalcVolume,
                  onChanged: (v) => setState(() => _autoCalcVolume = v),
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Объём ресурса определяется автоматически',
                    style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                  ),
                  subtitle: const Text(
                    'Включайте только для приборов, сразу показывающих расход за месяц; для обычных счётчиков оставьте выключенным',
                    style: TextStyle(fontSize: 12),
                  ),
                ),

                // ── Ресурсы и КР2ЕИ ──
                const SizedBox(height: 6),
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Коммунальные ресурсы и ЕИ (КР2ЕИ)',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    TextButton.icon(
                      key: const Key('meter_form_add_resource_btn'),
                      onPressed: () {
                        final used = _resources.map((r) => r.resource).toSet();
                        final next = MeterUiHelper.resourceCodes.firstWhere(
                          (c) => !used.contains(c),
                          orElse: () => 'hot_water',
                        );
                        setState(() => _resources.add(_ResourceDraft(resource: next)));
                      },
                      icon: const Icon(Icons.add_rounded, size: 16),
                      label: const Text('Доп. ресурс'),
                    ),
                  ],
                ),
                const MeterActionHint(
                  'Нажмите «Доп. ресурс», только если один прибор одновременно учитывает два ресурса (например, ГВС и тепло)',
                  padding: EdgeInsets.only(bottom: 8),
                ),
                for (int i = 0; i < _resources.length; i++)
                  _buildResourceCard(i),

                // ── Электроэнергия: тарифность и K_transf ──
                if (_hasElectricity) ...[
                  const SizedBox(height: 10),
                  Container(
                    key: const Key('meter_form_electricity_section'),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppTheme.subtleFill(context),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text(
                          'Параметры электроэнергии',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 8),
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
                        const MeterFieldHint(
                          'Сколько тарифов показывает электросчётчик на табло (1 — единый, 2 — день/ночь, 3 — пик/полупик/ночь)',
                        ),
                        const SizedBox(height: 10),
                        TextField(
                          key: const Key('meter_form_coeff_field'),
                          controller: _coeffCtrl,
                          keyboardType:
                              const TextInputType.numberWithOptions(decimal: true),
                          decoration: const InputDecoration(
                            labelText: 'Коэффициент трансформации (необяз.)',
                            hintText: 'Например, 40',
                            helperText:
                                'Только если есть трансформатор тока; для обычной квартиры оставьте пустым',
                            helperMaxLines: 2,
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],

                // ── Даты, поверка и разрядность ──
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: _dateTile(
                        label: 'Дата ввода *',
                        value: _commissioningDate,
                        onTap: () async {
                          final d = await _pickDate(_commissioningDate);
                          if (mounted && d != null) setState(() => _commissioningDate = d);
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _dateTile(
                        label: 'Дата установки',
                        value: _installDate,
                        onTap: () async {
                          final d = await _pickDate(_installDate);
                          if (mounted && d != null) setState(() => _installDate = d);
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                const MeterFieldHint(
                  'Дата ввода — по акту ввода в эксплуатацию (обязательна для ГИС ЖКХ); дата установки — день монтажа, если отличается',
                  padding: EdgeInsets.only(bottom: 8),
                ),
                Row(
                  children: [
                    Expanded(
                      child: _dateTile(
                        label: 'Последняя поверка',
                        value: _lastVerificationDate,
                        onTap: () async {
                          final d = await _pickDate(_lastVerificationDate);
                          if (mounted && d != null) {
                            setState(() => _lastVerificationDate = d);
                          }
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(
                      width: 100,
                      child: TextField(
                        controller: _intervalCtrl,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: 'МПИ (лет)',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(
                      width: 105,
                      child: TextField(
                        controller: _digitsCtrl,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: 'Разрядн.',
                          hintText: '5–8',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                  ],
                ),
                const MeterFieldHint(
                  'Последняя поверка + МПИ (сколько лет между поверками: напр. 6 для воды, 16 для э/э) рассчитают срок следующей поверки. Разрядность — число целых цифр до запятой на барабане (нужна при переходе через 0)',
                ),

                // ── Блок ОДПУ: опломбирование и датчики ──
                if (_isOdpu) ...[
                  const SizedBox(height: 12),
                  Container(
                    key: const Key('meter_form_odpu_section'),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppTheme.subtleFill(context),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text(
                          'Параметры общедомового ПУ (ОДПУ)',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 8),
                        _dateTile(
                          key: const Key('meter_form_factory_seal_field'),
                          label: 'Дата опломбирования изготовителем',
                          value: _factorySealDate,
                          onTap: () async {
                            final d = await _pickDate(_factorySealDate);
                            if (mounted && d != null) setState(() => _factorySealDate = d);
                          },
                        ),
                        const MeterFieldHint(
                          'Обязательно для ОДПУ в ГИС ЖКХ — указана в заводском паспорте счётчика',
                        ),
                        SwitchListTile(
                          value: _hasTempSensor,
                          onChanged: (v) => setState(() => _hasTempSensor = v),
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: const Text(
                            'Датчики температуры',
                            style: TextStyle(fontSize: 13),
                          ),
                          subtitle: const Text(
                            'Включите, если на общедомовом узле установлены датчики температуры',
                            style: TextStyle(fontSize: 11.5),
                          ),
                        ),
                        if (_hasTempSensor) ...[
                          TextField(
                            controller: _tempInfoCtrl,
                            decoration: const InputDecoration(
                              labelText: 'Сведения о датчиках температуры',
                              helperText: 'Укажите марку или тип датчиков температуры',
                              helperMaxLines: 2,
                              border: OutlineInputBorder(),
                              isDense: true,
                            ),
                          ),
                          const SizedBox(height: 6),
                        ],
                        SwitchListTile(
                          value: _hasPressureSensor,
                          onChanged: (v) =>
                              setState(() => _hasPressureSensor = v),
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: const Text(
                            'Датчики давления',
                            style: TextStyle(fontSize: 13),
                          ),
                          subtitle: const Text(
                            'Включите, если на узле учёта есть датчики давления',
                            style: TextStyle(fontSize: 11.5),
                          ),
                        ),
                        if (_hasPressureSensor)
                          TextField(
                            controller: _pressureInfoCtrl,
                            decoration: const InputDecoration(
                              labelText: 'Сведения о датчиках давления',
                              helperText: 'Укажите марку или тип датчиков давления',
                              helperMaxLines: 2,
                              border: OutlineInputBorder(),
                              isDense: true,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],

                // ── Несколько ПУ на одном ресурсе / подача-обратка / связи ПУ (M/N/O) ──
                SwitchListTile(
                  key: const Key('meter_form_multi_meter_switch'),
                  value: _multiMeterVolume,
                  onChanged: (v) => setState(() => _multiMeterVolume = v),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Объём определяется несколькими ПУ',
                    style: TextStyle(fontSize: 13),
                  ),
                  subtitle: const Text(
                    'Например, два счётчика на подающем и обратном трубопроводе',
                    style: TextStyle(fontSize: 11.5),
                  ),
                ),
                if (_multiMeterVolume) ...[
                  DropdownButtonFormField<String>(
                    key: const Key('meter_form_install_place_dropdown'),
                    isExpanded: true,
                    initialValue: (_installPlace == 'inlet' ||
                            _installPlace == 'outlet')
                        ? _installPlace
                        : null,
                    decoration: const InputDecoration(
                      labelText: 'Место установки (подача/обратка)',
                      helperText:
                          'Обязательно для ГИС ЖКХ, если объём считается несколькими счётчиками',
                      helperMaxLines: 2,
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    items: const [
                      DropdownMenuItem(
                        value: 'inlet',
                        child: Text('На входе / на подающем трубопроводе'),
                      ),
                      DropdownMenuItem(
                        value: 'outlet',
                        child: Text('На выходе / на обратном трубопроводе'),
                      ),
                    ],
                    onChanged: (v) => setState(() => _installPlace = v),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'Связанные ПУ (номера ГИС)',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: () =>
                            setState(() => _links.add(_LinkDraft())),
                        icon: const Icon(Icons.add_rounded, size: 16),
                        label: const Text('Связь'),
                      ),
                    ],
                  ),
                  const MeterActionHint(
                    'Нажмите «Связь» и впишите номер парного счётчика из ГИС ЖКХ (например, на обратном трубопроводе)',
                    padding: EdgeInsets.only(bottom: 6),
                  ),
                  for (int i = 0; i < _links.length; i++) ...[
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _links[i].gisMeterNumber,
                            decoration: const InputDecoration(
                              labelText: 'Номер связанного ПУ в ГИС',
                              isDense: true,
                              border: OutlineInputBorder(),
                            ),
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.delete_outline_rounded, size: 18),
                          onPressed: () => setState(() {
                            _links[i].dispose();
                            _links.removeAt(i);
                          }),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                  ],
                ],

                // ── Удалённый сбор показаний (телеметрия) ──
                SwitchListTile(
                  value: _remoteReading,
                  onChanged: (v) => setState(() => _remoteReading = v),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Дистанционное снятие показаний (телеметрия)',
                    style: TextStyle(fontSize: 13),
                  ),
                  subtitle: const Text(
                    'Включите, если показания передаются автоматически по модему или системе АСКУЭ',
                    style: TextStyle(fontSize: 11.5),
                  ),
                ),
                if (_remoteReading) ...[
                  TextField(
                    controller: _remoteInfoCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Сведения о системе телеметрии *',
                      helperText: 'Укажите название или модель системы дистанционного сбора',
                      helperMaxLines: 2,
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 10),
                ],

                TextField(
                  controller: _notesCtrl,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    labelText: 'Примечание',
                    helperText: 'Внутренняя заметка для сотрудников (в ГИС ЖКХ не выгружается)',
                    helperMaxLines: 2,
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),

                // ── Мини-валидация готовности к ГИС ──
                const SizedBox(height: 12),
                Container(
                  key: const Key('meter_form_gis_readiness'),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: (readinessIssues.isEmpty ? green : orange)
                        .withAlpha(20),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: (readinessIssues.isEmpty ? green : orange)
                          .withAlpha(90),
                    ),
                  ),
                  child: readinessIssues.isEmpty
                      ? Row(
                          children: [
                            Icon(Icons.cloud_done_rounded, color: green, size: 18),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Готов к выгрузке в ГИС ЖКХ',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                  color: green,
                                ),
                              ),
                            ),
                          ],
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(Icons.info_outline_rounded, color: orange, size: 17),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    'Для выгрузки в ГИС ЖКХ нужно заполнить (${readinessIssues.length}):',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: orange,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            for (final msg in readinessIssues.take(4))
                              Text(
                                '• $msg',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: cs.onSurface.withAlpha(190),
                                ),
                              ),
                          ],
                        ),
                ),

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
              ],
            ),
          ),
        ),

        // ── Кнопка сохранения ──
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 10, 18, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FilledButton.icon(
                key: const Key('meter_form_submit_btn'),
                onPressed: _submitting || _checking || _failedRefresh || _conflict?.hasWarning == true ? null : _submit,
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
                  _submitting
                      ? 'Сохранение…'
                      : (_isEdit ? 'Сохранить изменения' : 'Создать прибор учёта'),
                ),
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(46),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
              ),
              MeterActionHint(
                _isEdit
                    ? 'Обновит паспорт счётчика в программе; для отправки изменений в ГИС ЖКХ используйте «Мастер обмена»'
                    : 'Сохранит счётчик в реестре и привяжет к квартире/дому; начисления и чеки при этом не меняются',
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildResourceCard(int idx) {
    final draft = _resources[idx];
    final allowedUnits =
        kMeterUnitsByResource[draft.resource] ?? kMeterUnitsByResource['cold_water']!;
    if (!allowedUnits.any((u) => u.code == draft.unitCode)) {
      draft.unitCode = allowedUnits.first.code;
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.glassBorder(context)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: DropdownButtonFormField<String>(
                  key: Key('meter_form_res_dropdown_$idx'),
                  isExpanded: true,
                  initialValue: draft.resource,
                  isDense: true,
                  decoration: InputDecoration(
                    labelText: idx == 0 ? 'Основной ресурс *' : 'Доп. ресурс',
                    border: const OutlineInputBorder(),
                    isDense: true,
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
                        draft.resource = v;
                        draft.unitCode = _ResourceDraft._defaultUnitFor(v);
                        if (!_hasElectricity) _tariffCount = 1;
                      });
                    }
                  },
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: DropdownButtonFormField<String>(
                  key: Key('meter_form_unit_dropdown_$idx'),
                  isExpanded: true,
                  initialValue: draft.unitCode,
                  isDense: true,
                  decoration: const InputDecoration(
                    labelText: 'Ед. изм. (КР2ЕИ)',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: [
                    for (final u in allowedUnits)
                      DropdownMenuItem(
                        value: u.code,
                        child: Text(u.label, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => draft.unitCode = v);
                  },
                ),
              ),
              if (_resources.length > 1)
                IconButton(
                  icon: const Icon(Icons.delete_outline_rounded, size: 18),
                  onPressed: () => setState(() {
                    _resources[idx].dispose();
                    _resources.removeAt(idx);
                  }),
                ),
            ],
          ),
          const MeterFieldHint(
            'Ед. изм. (КР2ЕИ) меняется, только если прибор действительно считает не в стандартных единицах (например, в литрах или ГДж)',
          ),
          if (!_autoCalcVolume) ...[
            const SizedBox(height: 8),
            Row(
              key: Key('meter_form_base_values_$idx'),
              children: [
                Expanded(
                  child: TextField(
                    controller: draft.baseT1,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      labelText: draft.resource == 'electricity' && _tariffCount > 1
                          ? 'Базовое Т1'
                          : 'Базовое показание',
                      isDense: true,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
                if (draft.resource == 'electricity' && _tariffCount >= 2) ...[
                  const SizedBox(width: 6),
                  Expanded(
                    child: TextField(
                      controller: draft.baseT2,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(
                        labelText: 'Базовое Т2',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                ],
                if (draft.resource == 'electricity' && _tariffCount >= 3) ...[
                  const SizedBox(width: 6),
                  Expanded(
                    child: TextField(
                      controller: draft.baseT3,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(
                        labelText: 'Базовое Т3',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                ],
              ],
            ),
            const MeterFieldHint(
              'Стартовая цифра из акта ввода в эксплуатацию (от неё считается первый расход)',
            ),
          ],
        ],
      ),
    );
  }

  Widget _dateTile({
    Key? key,
    required String label,
    required DateTime? value,
    required VoidCallback onTap,
  }) {
    return InkWell(
      key: key,
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          border: const OutlineInputBorder(),
          isDense: true,
        ),
        child: Row(
          children: [
            const Icon(Icons.calendar_today_rounded, size: 14),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                value != null
                    ? MeterUiHelper.formatIsoDateRu(MeterUiHelper.toIsoDate(value))
                    : 'Не указана',
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
