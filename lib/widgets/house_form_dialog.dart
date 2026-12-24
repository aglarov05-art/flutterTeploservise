import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';
import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import '../models/gis_details_models.dart';
import '../models/location_models.dart';
import '../models/permission_key.dart';
import '../models/user_role.dart';
import '../services/gis_details_service.dart';
import '../services/location_service.dart';
import '../services/permission_service.dart';
import '../services/realtime_event_bus.dart';
import '../services/tenant_service.dart';
import '../services/user_service.dart';
import '../services/base_api_service.dart';
import '../utils/app_theme.dart';
import '../utils/gis_validators.dart';
import '../utils/gis_dictionaries.dart';
import '../utils/heating_network_geometry.dart';
import '../utils/realtime_screen_mixin.dart';
import '../providers/offline_edit_permission.dart';
import '../screens/gis_params_screen.dart';
import '../screens/house_structure_screen.dart';
import 'controlled_dialog.dart';
import 'house_document_upload_dialog.dart';
import 'house_selection_dialog.dart';
import 'management_company_selection_dialog.dart';
import 'house_works_screen.dart';
import 'house_work_plans_screen.dart';
import 'house_work_reports_screen.dart';
import 'ios_ui.dart';
import 'live_conflict_guard.dart';
import '../repositories/sync_repository.dart';
import '../providers/connectivity_provider.dart';
import '../utils/offline_write.dart';

class HouseFormDialog extends ConsumerStatefulWidget {
  final LatLng position;
  final int boilerHouseId;
  final SavedLocationResponse? initialLocation;
  final Map<String, dynamic>? initialAdditionalData;
  final int? initialFloors;
  final HouseBuildingKind? initialHouseKind;
  final bool pickHouseKindOnOpen;

  const HouseFormDialog({
    super.key,
    required this.position,
    required this.boilerHouseId,
    this.initialLocation,
    this.initialAdditionalData,
    this.initialFloors,
    this.initialHouseKind,
    this.pickHouseKindOnOpen = false,
  });

  @override
  ConsumerState<HouseFormDialog> createState() => _HouseFormDialogState();
}

class _HouseFormDialogState extends ConsumerState<HouseFormDialog>
    with RealtimeScreenMixin<HouseFormDialog> {
  final _formKey = GlobalKey<FormState>();
  LiveConflictController? _conflictCtrl;
  Map<String, dynamic> _baselineValues = const {};
  /// Снимок полей на момент открытия — см. `_snapshot`.
  String _initialSnapshot = '';
  /// Реактивный флаг наличия несохранённых правок — обновляет шапку без
  /// перерисовки всей формы на каждое нажатие клавиши.
  final ValueNotifier<bool> _dirtyNotifier = ValueNotifier<bool>(false);
  late final List<TextEditingController> _allControllers;
  bool _lastHasGisIssues = false;
  late final TextEditingController _nameController;
  late final TextEditingController _notesController;
  Map<String, dynamic>? _houseData;
  late final TextEditingController _floorsController;
  late final TextEditingController _residentsController;
  late final TextEditingController _areaController;
  late final TextEditingController _yearController;
  late final TextEditingController _roomsController;
  late final TextEditingController _latController;
  late final TextEditingController _lngController;
  late final TextEditingController _fiasHouseController;
  late final TextEditingController _fiasAOController;
  late final TextEditingController _cadastralController;
  late final TextEditingController _commissioningDateController;
  late final TextEditingController _entrancesController;
  // Нежилые помещения: в поле «Квартир» они не входят.
  late final TextEditingController _nonlivingCountController;
  late final TextEditingController _nonlivingAreaController;
  late final TextEditingController _heatLoadHeatingController;
  late final TextEditingController _heatLoadDhwController;
  String? _stoveType;
  String? _housingType;
  late HouseBuildingKind _selectedHouseKind;
  String? _registryNumber;
  HouseBuildingKind _storedHouseKind = HouseBuildingKind.unknown;
  bool get _clearHouseKind =>
      _selectedHouseKind == HouseBuildingKind.unknown &&
      _storedHouseKind != HouseBuildingKind.unknown;

  // ─── ГИС ЖКХ: лист «Характеристики МКД» шаблона импорта сведений о МКД ───
  late final TextEditingController _gisOktmoController;
  late final TextEditingController _gisStateController;
  late final TextEditingController _gisLifecycleController;
  late final TextEditingController _gisUndergroundController;
  late final TextEditingController _gisTimezoneController;
  late final TextEditingController _gisHostelTypeController;
  // Трёхзначные: null — «не указано», портал отличает это от «Нет».
  bool? _gisCulturalHeritage;
  bool? _gisFederalProperty;
  bool? _gisMunicipalProperty;
  String? _gisStatus;
  
  bool _providesHeating = false;
  bool _providesHotWater = false;
  bool _isOffBalance = false;
  bool _isSaving = false;
  int _activeTab = 0; // 0 = Основное, 1 = ГИС ЖКХ, 2 = Файлы и работы
  String? _selectedSiteManager;
  String? _selectedManagementCompanyId;
  String? _selectedManagementCompanyName;
  List<Map<String, dynamic>> _documents = [];
  bool _isUploadingDoc = false;

  // «Копировать из» → запоминаем источник для переноса ЛС после сохранения.
  SavedLocationResponse? _copySource;
  int? get _copySourceId => _copySource?.id;
  String? get _copySourceVersion => _copySource?.updatedAt ?? _copySource?.createdAt;

  String get _writePermission =>
      widget.initialLocation == null && _copySource == null
          ? PermissionKey.savedLocationCreate
          : PermissionKey.savedLocationUpdate;

  static String _notesOf(Map<String, dynamic>? data) {
    final notes = data?['notes'];
    return notes is String ? notes : '';
  }

  /// Сводка заполненности разделов «Сведения для ГИС ЖКХ».
  ///
  /// Считается на сервере: каталог параметров живёт там, и считать
  /// заполненность на клиенте значило бы повторять подсчёт в двух
  /// местах. null в результате — сводка недоступна, карточка работает
  /// без счётчиков.
  Future<GisHouseSummary?>? _gisSummary;

  /// Что уже размещено в доме: подъезды, помещения, площади.
  ///
  /// «Подъездов», «Квартир», «Нежилых помещений» и «Площадь нежилых»
  /// приложение умеет посчитать само — по заведённым подъездам и
  /// лицевым счетам. Руками там появлялись и опечатки, и расхождения с
  /// выгрузкой: портал сверяет количество помещений с их списком.
  /// Поля остаются редактируемыми: пока помещения не заведены, число
  /// приходится вписывать руками.
  Map<String, dynamic>? _computed;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialLocation;
    _nameController = TextEditingController(text: initial?.name ?? '');
    _houseData = initial?.additionalData ?? widget.initialAdditionalData;
    _notesController = TextEditingController(text: _notesOf(_houseData));
    _floorsController = TextEditingController(text: (initial?.floors ?? widget.initialFloors)?.toString() ?? '');
    _residentsController = TextEditingController(text: initial?.residentsCount?.toString() ?? '');
    _areaController = TextEditingController(text: initial?.totalArea?.toString() ?? '');
    _yearController = TextEditingController(text: initial?.yearBuilt?.toString() ?? '');
    _roomsController = TextEditingController(text: initial?.rooms?.toString() ?? '');
    _latController = TextEditingController(text: initial != null ? initial.latitude.toStringAsFixed(12) : widget.position.latitude.toStringAsFixed(12));
    _lngController = TextEditingController(text: initial != null ? initial.longitude.toStringAsFixed(12) : widget.position.longitude.toStringAsFixed(12));
    _fiasHouseController = TextEditingController(text: initial?.fiasHouseGuid ?? '');
    _fiasAOController = TextEditingController(text: initial?.fiasAOGuid ?? '');
    _cadastralController = TextEditingController(text: initial?.cadastralNumber ?? '');
    _commissioningDateController = TextEditingController(text: initial?.commissioningDate ?? '');
    _entrancesController = TextEditingController(text: initial?.entrancesCount?.toString() ?? '');
    _nonlivingCountController =
        TextEditingController(text: initial?.nonlivingCount?.toString() ?? '');
    _nonlivingAreaController =
        TextEditingController(text: initial?.nonlivingArea?.toString() ?? '');
    _heatLoadHeatingController =
        TextEditingController(text: initial?.heatLoadHeatingGcalH?.toString() ?? '');
    _heatLoadDhwController =
        TextEditingController(text: initial?.heatLoadDhwGcalH?.toString() ?? '');
    _gisOktmoController = TextEditingController(text: initial?.gisOktmo ?? '');
    _gisStateController = TextEditingController(text: initial?.gisState ?? '');
    _gisLifecycleController = TextEditingController(text: initial?.gisLifecycleStage ?? '');
    _gisUndergroundController =
        TextEditingController(text: initial?.undergroundFloors?.toString() ?? '');
    _gisTimezoneController = TextEditingController(text: initial?.gisTimezone ?? '');
    _gisHostelTypeController = TextEditingController(text: initial?.gisHostelType ?? '');
    _gisCulturalHeritage = initial?.gisCulturalHeritage;
    _gisFederalProperty = initial?.gisFederalProperty;
    _gisMunicipalProperty = initial?.gisMunicipalProperty;
    _gisStatus = initial?.gisStatus;
    _stoveType = initial?.stoveType;
    _housingType = initial?.housingType;
    _registryNumber = initial?.gisUniqueNumber;
    _storedHouseKind = HouseBuildingKind.fromGis(initial?.gisHouseKind);
    _selectedHouseKind = widget.initialHouseKind ?? _storedHouseKind;
    if (widget.pickHouseKindOnOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _selectedHouseKind == HouseBuildingKind.unknown) {
          _pickHouseKind();
        }
      });
    }
    // Счётчик «заполнено N из M» в заголовке секции ГИС должен
    // меняться сразу при вводе. Пикеры вызывают setState сами, а поля
    // с клавиатуры — нет, поэтому слушаем их контроллеры.
    for (final controller in [_gisOktmoController, _gisUndergroundController]) {
      controller.addListener(_onGisFieldChanged);
    }
    for (final controller in [_fiasHouseController, _fiasAOController]) {
      controller.addListener(_onFiasFieldChanged);
    }
    _allControllers = [
      _nameController,
      _notesController,
      _floorsController,
      _residentsController,
      _areaController,
      _yearController,
      _roomsController,
      _latController,
      _lngController,
      _fiasHouseController,
      _fiasAOController,
      _cadastralController,
      _commissioningDateController,
      _entrancesController,
      _nonlivingCountController,
      _nonlivingAreaController,
      _heatLoadHeatingController,
      _heatLoadDhwController,
      _gisOktmoController,
      _gisStateController,
      _gisLifecycleController,
      _gisUndergroundController,
      _gisTimezoneController,
      _gisHostelTypeController,
    ];
    for (final controller in _allControllers) {
      controller.addListener(_syncDirtyState);
    }
    _providesHeating = initial?.providesHeating ?? false;
    _providesHotWater = initial?.providesHotWater ?? false;
    _isOffBalance = initial?.isOffBalance ?? false;
    _selectedManagementCompanyId = initial?.managementCompanyId;
    _selectedManagementCompanyName = initial?.managementCompanyName;
    // Снимок всех полей сразу после заполнения — с ним сравниваем при
    // выходе, чтобы не спрашивать подтверждение, когда ничего не менялось.
    _initialSnapshot = _snapshot();
    _lastHasGisIssues = _computeHasGisIssues();
    if (initial != null) {
      _baselineValues = _readCurrentValuesRaw();
      _conflictCtrl = LiveConflictController(
        entityType: 'saved_location',
        entityId: initial.id,
        initialVersion: initial.updatedAt ?? initial.createdAt,
        readCurrentValues: _readCurrentAndSyncDirty,
        onSilentPatchCleanField: _applySilentPatchField,
        onAcceptServerData: _applyFullServerData,
      )..attach(ref.read(realtimeEventBusProvider), ref: ref, initialValues: _baselineValues);
      _loadDocuments(initial.id);
      _loadComputed(initial.id);
      // ref.read в initState допустим: провайдер здесь только читается.
      _gisSummary = ref
          .read(gisDetailsServiceProvider)
          .getHouseSummary(initial.id)
          .then<GisHouseSummary?>((value) => value)
          .catchError((_) => null);
      subscribeRealtime(
        {'house_document'},
        onEvents: (_) => _loadDocuments(initial.id),
        where: (e) =>
            e.action == RealtimeAction.reload ||
            e.locationId == initial.id ||
            e.parentId == initial.id,
      );
      subscribeRealtime(
        {'gis_entrance', 'gis_lift', 'gis_parameter'},
        onEvents: (_) {
          _reloadGisSummary();
          _loadComputed(initial.id);
        },
        where: (e) =>
            e.action == RealtimeAction.reload ||
            e.locationId == initial.id ||
            e.parentId == initial.id,
      );
    }
  }

  Map<String, dynamic> _readCurrentValuesRaw() => {
        'name': _nameController.text,
        'additional_data': _withNotes(_houseData),
        'floors': int.tryParse(_floorsController.text),
        'residents_count': int.tryParse(_residentsController.text),
        'total_area': parseGisDecimal(_areaController.text),
        'year_built': int.tryParse(_yearController.text),
        'rooms': int.tryParse(_roomsController.text),
        'latitude': double.tryParse(_latController.text),
        'longitude': double.tryParse(_lngController.text),
        'fias_house_guid': _textOrNull(_fiasHouseController),
        'fias_ao_guid': _textOrNull(_fiasAOController),
        'cadastral_number': _textOrNull(_cadastralController),
        'commissioning_date': _textOrNull(_commissioningDateController),
        'entrances_count': int.tryParse(_entrancesController.text),
        'nonliving_count': int.tryParse(_nonlivingCountController.text),
        'nonliving_area': double.tryParse(_nonlivingAreaController.text.replaceAll(',', '.')),
        'heat_load_heating_gcal_h':
            double.tryParse(_heatLoadHeatingController.text.replaceAll(',', '.')),
        'heat_load_dhw_gcal_h':
            double.tryParse(_heatLoadDhwController.text.replaceAll(',', '.')),
        'gis_oktmo': _textOrNull(_gisOktmoController),
        'gis_house_kind': _selectedHouseKind.gisCode,
        'gis_state': _textOrNull(_gisStateController),
        'gis_lifecycle_stage': _textOrNull(_gisLifecycleController),
        'underground_floors': int.tryParse(_gisUndergroundController.text),
        'gis_timezone': _textOrNull(_gisTimezoneController),
        'gis_hostel_type': _textOrNull(_gisHostelTypeController),
        'gis_cultural_heritage': _gisCulturalHeritage,
        'gis_federal_property': _gisFederalProperty,
        'gis_municipal_property': _gisMunicipalProperty,
        'gis_status': _gisStatus,
        'stove_type': _stoveType,
        'housing_type': _housingType,
        'provides_heating': _providesHeating,
        'provides_hot_water': _providesHotWater,
        'is_off_balance': _isOffBalance,
        'management_company_id': _selectedManagementCompanyId,
      };

  static bool _valsEq(dynamic a, dynamic b) {
    if (a == b) return true;
    if (a == null || b == null) return false;
    return a.toString().trim() == b.toString().trim();
  }

  Map<String, dynamic> _readCurrentAndSyncDirty() {
    final current = _readCurrentValuesRaw();
    final ctrl = _conflictCtrl;
    if (ctrl != null) {
      for (final entry in current.entries) {
        if (!_valsEq(entry.value, _baselineValues[entry.key])) {
          ctrl.markDirty(entry.key);
        } else if (entry.key == 'additional_data') {
          ctrl.markClean(entry.key);
        }
      }
    }
    return current;
  }

  void _applySilentPatchField(String key, dynamic val) {
    if (!mounted) return;
    if (key == 'additional_data' && _copySource != null) return;
    final wasCleanForm = !_isDirty;
    void setText(TextEditingController c, dynamic v) {
      c.text = v == null ? '' : v.toString();
    }
    setState(() {
      switch (key) {
        case 'name':
          setText(_nameController, val);
          break;
        case 'additional_data':
          _houseData = val is Map ? Map<String, dynamic>.from(val) : null;
          final notes = _notesOf(_houseData);
          if (notes != _notesController.text) _notesController.text = notes;
          break;
        case 'floors':
          setText(_floorsController, val);
          break;
        case 'residents_count':
          setText(_residentsController, val);
          break;
        case 'total_area':
          setText(_areaController, val);
          break;
        case 'year_built':
          setText(_yearController, val);
          break;
        case 'rooms':
          setText(_roomsController, val);
          break;
        case 'latitude':
          final d = val is num ? val.toDouble() : double.tryParse('${val ?? ''}');
          if (d != null) _latController.text = d.toStringAsFixed(12);
          break;
        case 'longitude':
          final d = val is num ? val.toDouble() : double.tryParse('${val ?? ''}');
          if (d != null) _lngController.text = d.toStringAsFixed(12);
          break;
        case 'fias_house_guid':
          setText(_fiasHouseController, val);
          break;
        case 'fias_ao_guid':
          setText(_fiasAOController, val);
          break;
        case 'cadastral_number':
          setText(_cadastralController, val);
          break;
        case 'commissioning_date':
          setText(_commissioningDateController, val);
          break;
        case 'entrances_count':
          setText(_entrancesController, val);
          break;
        case 'nonliving_count':
          setText(_nonlivingCountController, val);
          break;
        case 'nonliving_area':
          setText(_nonlivingAreaController, val);
          break;
        case 'heat_load_heating_gcal_h':
          setText(_heatLoadHeatingController, val);
          break;
        case 'heat_load_dhw_gcal_h':
          setText(_heatLoadDhwController, val);
          break;
        case 'gis_oktmo':
          setText(_gisOktmoController, val);
          break;
        case 'gis_house_kind':
          _storedHouseKind = HouseBuildingKind.fromGis(val);
          _selectedHouseKind = _storedHouseKind;
          break;
        case 'gis_state':
          setText(_gisStateController, val);
          break;
        case 'gis_lifecycle_stage':
          setText(_gisLifecycleController, val);
          break;
        case 'underground_floors':
          setText(_gisUndergroundController, val);
          break;
        case 'gis_timezone':
          setText(_gisTimezoneController, val);
          break;
        case 'gis_hostel_type':
          setText(_gisHostelTypeController, val);
          break;
        case 'gis_cultural_heritage':
          _gisCulturalHeritage = val is bool ? val : null;
          break;
        case 'gis_federal_property':
          _gisFederalProperty = val is bool ? val : null;
          break;
        case 'gis_municipal_property':
          _gisMunicipalProperty = val is bool ? val : null;
          break;
        case 'gis_status':
          _gisStatus = val?.toString();
          break;
        case 'stove_type':
          _stoveType = val?.toString();
          break;
        case 'housing_type':
          _housingType = val?.toString();
          break;
        case 'provides_heating':
          if (val is bool) _providesHeating = val;
          break;
        case 'provides_hot_water':
          if (val is bool) _providesHotWater = val;
          break;
        case 'is_off_balance':
          if (val is bool) _isOffBalance = val;
          break;
        case 'management_company_id':
          _selectedManagementCompanyId = val?.toString();
          break;
        case 'management_company_name':
          _selectedManagementCompanyName = val?.toString();
          break;
      }
      _baselineValues[key] = _readCurrentValuesRaw()[key];
      if (wasCleanForm) {
        _initialSnapshot = _snapshot();
        _syncDirtyState();
      }
    });
  }

  void _applyFullServerData(Map<String, dynamic> data) {
    for (final entry in data.entries) {
      _applySilentPatchField(entry.key, entry.value);
    }
    _baselineValues = _readCurrentValuesRaw();
    _initialSnapshot = _snapshot();
    _syncDirtyState();
  }

  Future<void> _pickCommissioningDate() async {
    DateTime initialDate = DateTime.now();
    if (_commissioningDateController.text.isNotEmpty) {
      try {
        initialDate = DateTime.parse(_commissioningDateController.text);
      } catch (_) {}
    }
    final picked = await showDatePicker(
      context: context,
      initialDate: initialDate,
      firstDate: DateTime(1900),
      lastDate: DateTime(2100),
      locale: const Locale('ru'),
      builder: (context, child) {
        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: Theme.of(context).colorScheme.copyWith(
              primary: AppTheme.accent(context),
            ),
          ),
          child: child!,
        );
      },
    );
    if (mounted && picked != null) {
      setState(() {
        _commissioningDateController.text = '${picked.year}-${picked.month.toString().padLeft(2, '0')}-${picked.day.toString().padLeft(2, '0')}';
      });
    }
  }

  /// Числа по размещённому. Ошибку глушим: подсказки не критичны.
  Future<void> _loadComputed(int locationId) async {
    try {
      final response = await ref
          .read(dioProvider)
          .get('/locations/$locationId/computed-stats');
      if (!mounted) return;
      setState(() => _computed = (response.data as Map).cast<String, dynamic>());
    } catch (_) {
      // подсказок не будет
    }
  }

  /// Строка «по размещённым: N» с подстановкой по нажатию.
  ///
  /// Не подставляем молча: у дома, где помещения ещё не заведены, ноль
  /// затёр бы введённое оператором. Решение остаётся за ним.
  Widget _computedHint(String key, TextEditingController controller,
      {String? unit}) {
    final value = _computed?[key];
    if (value == null) return const SizedBox.shrink();
    final text = value is num
        ? (value % 1 == 0 ? value.toInt().toString() : value.toString())
        : value.toString();
    if (text.isEmpty || text == '0') return const SizedBox.shrink();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);

    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: controller,
      builder: (context, textValue, _) {
        final same = textValue.text.trim() == text;
        return Padding(
          padding: const EdgeInsets.fromLTRB(54, 0, 14, 10),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: same
                  ? green.withAlpha(isDark ? 24 : 16)
                  : AppTheme.subtleFill(context),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: same
                    ? green.withAlpha(isDark ? 65 : 48)
                    : AppTheme.glassBorder(context),
                width: 0.75,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  same
                      ? Icons.check_circle_rounded
                      : Icons.calculate_rounded,
                  size: 14,
                  color: same ? green : accent,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    same
                        ? 'Совпадает с размещённым ($text${unit ?? ''})'
                        : 'По размещённым: $text${unit ?? ''}',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: same ? FontWeight.w600 : FontWeight.w500,
                      color: same ? green : cs.onSurface.withAlpha(170),
                    ),
                  ),
                ),
                if (!same) ...[
                  const SizedBox(width: 8),
                  Material(
                    color: accent.withAlpha(isDark ? 38 : 22),
                    borderRadius: BorderRadius.circular(14),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: () => setState(() => controller.text = text),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: accent.withAlpha(isDark ? 85 : 65),
                            width: 0.75,
                          ),
                        ),
                        child: Text(
                          'Подставить $text',
                          style: TextStyle(
                            color: accent,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _copyCoordinates() async {
    final lat = _latController.text.trim();
    final lng = _lngController.text.trim();
    if (lat.isEmpty || lng.isEmpty) return;
    final coords = '$lat, $lng';
    await Clipboard.setData(ClipboardData(text: coords));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Координаты скопированы: $coords'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Future<void> _loadDocuments(int locationId) async {
    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.get('/house-documents/by-location/$locationId');
      if (mounted) {
        setState(() {
          _documents = List<Map<String, dynamic>>.from(resp.data);
        });
      }
    } catch (_) {}
  }

  Future<void> _uploadDocument() async {
    final locationId = widget.initialLocation?.id;
    if (locationId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Сначала сохраните дом, затем загрузите документ'),
          backgroundColor: AppTheme.orange(context),
        ),
      );
      return;
    }

    final result = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf', 'doc', 'docx', 'jpg', 'jpeg', 'png', 'xls', 'xlsx'],
      withData: kIsWeb,
    );
    if (result == null || result.files.isEmpty) return;

    final file = result.files.first;
    if ((kIsWeb ? file.bytes == null : file.path == null) || !mounted) return;

    final dio = ref.read(dioProvider);
    final meta = await showHouseDocumentUploadDialog(
      context,
      dio,
      initialTitle: file.name,
    );
    if (meta == null || !mounted) return;

    setState(() => _isUploadingDoc = true);

    try {
      final formMap = <String, dynamic>{
        'location_id': locationId,
        'document_type': meta['document_type'] ?? 'other',
        'title': meta['title'] ?? file.name,
        'file': kIsWeb
            ? MultipartFile.fromBytes(file.bytes!, filename: file.name)
            : await MultipartFile.fromFile(file.path!, filename: file.name),
      };
      if ((meta['description'] ?? '').isNotEmpty) {
        formMap['description'] = meta['description'];
      }
      final formData = FormData.fromMap(formMap);
      final saved = await dio.post('/house-documents/upload', data: formData);
      await _loadDocuments(locationId);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(saved.extra['offline_queued'] == true
                ? 'Документ сохранён и будет отправлен при появлении связи'
                : 'Документ загружен'),
            backgroundColor: AppTheme.green(context),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка загрузки: $e'),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isUploadingDoc = false);
    }
  }

  Future<void> _confirmAndDeleteDocument(Map<String, dynamic> doc) async {
    final docId = doc['id'];
    if (docId is! int) return;
    final docName = (doc['title'] ?? doc['filename'] ?? 'Документ').toString();
    final confirmed = await showIosConfirmDialog(
      context,
      title: 'Удалить документ?',
      message: 'Документ «$docName» будет удалён без возможности восстановления.',
      cancelLabel: 'Отмена',
      confirmLabel: 'Удалить',
      isDestructive: true,
      icon: Icons.delete_outline_rounded,
    );
    if (!confirmed || !mounted) return;
    await _deleteDocument(docId);
  }

  Future<void> _deleteDocument(int docId) async {
    try {
      final dio = ref.read(dioProvider);
      await dio.delete('/house-documents/$docId');
      final locId = widget.initialLocation?.id;
      if (locId != null) await _loadDocuments(locId);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Документ удалён'),
            backgroundColor: AppTheme.green(context),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка удаления: $e'),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
    }
  }

  @override
  void dispose() {
    _conflictCtrl?.dispose();
    for (final controller in [_gisOktmoController, _gisUndergroundController]) {
      controller.removeListener(_onGisFieldChanged);
    }
    for (final controller in [_fiasHouseController, _fiasAOController]) {
      controller.removeListener(_onFiasFieldChanged);
    }
    for (final controller in _allControllers) {
      controller.removeListener(_syncDirtyState);
    }
    _dirtyNotifier.dispose();
    _nameController.dispose();
    _notesController.dispose();
    _floorsController.dispose();
    _residentsController.dispose();
    _areaController.dispose();
    _yearController.dispose();
    _roomsController.dispose();
    _latController.dispose();
    _lngController.dispose();
    _fiasHouseController.dispose();
    _fiasAOController.dispose();
    _cadastralController.dispose();
    _gisOktmoController.dispose();
    _gisStateController.dispose();
    _gisLifecycleController.dispose();
    _gisUndergroundController.dispose();
    _gisTimezoneController.dispose();
    _gisHostelTypeController.dispose();
    _commissioningDateController.dispose();
    // _entrancesController не освобождался — утечка, видная только при
    // многократном открытии карточки. Заодно и новые поля.
    _entrancesController.dispose();
    _nonlivingCountController.dispose();
    _nonlivingAreaController.dispose();
    _heatLoadHeatingController.dispose();
    _heatLoadDhwController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!ref.read(permissionStateProvider).hasPermission(_writePermission)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Нет прав на сохранение дома')),
      );
      return;
    }
    if (!_formKey.currentState!.validate()) {
      final hasGisErr = gisGuidError(_fiasHouseController.text) != null ||
          gisGuidError(_fiasAOController.text) != null ||
          gisOktmoError(_gisOktmoController.text) != null ||
          gisIntError(_gisUndergroundController.text, maxDigits: 2) != null;
      final targetTab = hasGisErr ? 1 : 0;
      if (_activeTab != targetTab) {
        setState(() => _activeTab = targetTab);
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            hasGisErr
                ? 'Проверьте поля на вкладке «ГИС ЖКХ»'
                : 'Проверьте выделенные поля на вкладке «Основное»',
          ),
          backgroundColor: AppTheme.orange(context),
        ),
      );
      return;
    }

    final canWrite = ref.read(writeAccessProvider);
    if (!canWrite) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Нет интернета и у вас нет прав на редактирование без сети'),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
      return;
    }

    // OFFLINE: без сети доступна только правка карточки дома. Создание,
    // «Копировать из» и объединение домов меняют связи на сервере (счета,
    // тарифы, котельная) — их по локальной копии не решить.
    final isPlainEdit = widget.initialLocation != null && _copySourceId == null;
    if (ref.read(isOfflineProvider) && !isPlainEdit) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Создание и объединение домов доступно только при связи с сервером'),
            backgroundColor: AppTheme.orange(context),
          ),
        );
      }
      return;
    }

    setState(() => _isSaving = true);

    try {
      final isEditing = widget.initialLocation != null;
      final mergedAdditionalData = _buildMergedAdditionalData();
      dynamic result;

      if (isEditing && _copySourceId != null) {
        // EDIT + «Копировать из»: MERGE.
        // source = текущий дом (будет удалён)
        // target = дом из справочника (останется)
        // Сначала обновляем target данными из формы,
        // затем merge переносит ЛС/тарифы и удаляет source.
        final update = SavedLocationUpdate(
          clearHouseKind: _clearHouseKind,
          name: _nameController.text,
          latitude: double.parse(_latController.text),
          longitude: double.parse(_lngController.text),
          boilerHouseId: widget.boilerHouseId == 0 ? null : widget.boilerHouseId,
          floors: int.tryParse(_floorsController.text),
          residentsCount: int.tryParse(_residentsController.text),
          totalArea: parseGisDecimal(_areaController.text),
          yearBuilt: int.tryParse(_yearController.text),
          rooms: int.tryParse(_roomsController.text),
          providesHeating: _providesHeating,
          providesHotWater: _providesHotWater,
          heatLoadHeatingGcalH:
              double.tryParse(_heatLoadHeatingController.text.replaceAll(',', '.')),
          heatLoadDhwGcalH:
              double.tryParse(_heatLoadDhwController.text.replaceAll(',', '.')),
          fiasHouseGuid: _fiasHouseController.text.isNotEmpty ? _fiasHouseController.text : null,
          fiasAOGuid: _fiasAOController.text.isNotEmpty ? _fiasAOController.text : null,
          managementCompanyId: _selectedManagementCompanyId,
          cadastralNumber: _cadastralController.text.isNotEmpty ? _cadastralController.text : null,
          commissioningDate: _commissioningDateController.text.isNotEmpty ? _commissioningDateController.text : null,
          stoveType: _stoveType,
          housingType: _housingType,
          entrancesCount: int.tryParse(_entrancesController.text),
          nonlivingCount: int.tryParse(_nonlivingCountController.text),
          nonlivingArea: double.tryParse(
              _nonlivingAreaController.text.replaceAll(',', '.')),
          gisOktmo: _textOrNull(_gisOktmoController),
          gisState: _textOrNull(_gisStateController),
          gisLifecycleStage: _textOrNull(_gisLifecycleController),
          undergroundFloors: int.tryParse(_gisUndergroundController.text),
          gisTimezone: _textOrNull(_gisTimezoneController),
          gisCulturalHeritage: _gisCulturalHeritage,
          gisFederalProperty: _gisFederalProperty,
          gisMunicipalProperty: _gisMunicipalProperty,
          gisHostelType: _textOrNull(_gisHostelTypeController),
          gisStatus: _gisStatus,
          gisHouseKind: _selectedHouseKind.gisCode,
          additionalData: mergedAdditionalData,
        );
        // Обновляем target (дом справочника) данными из формы.
        await ref.read(locationServiceProvider).updateSavedLocation(
          _copySourceId!, update,
          ifUnmodifiedSince: _copySourceVersion,
        );
        // Merge: переносим ЛС/тарифы из source в target, удаляем source.
        final mergeResult = await ref.read(locationServiceProvider).mergeLocations(
          sourceId: widget.initialLocation!.id,
          targetId: _copySourceId!,
          deviceId: 'merge-${DateTime.now().millisecondsSinceEpoch}',
        );
        // Возвращаем target как результат — карта покажет его.
        result = await ref.read(locationServiceProvider).getSavedLocation(_copySourceId!);

        if (mounted) {
          final moved = mergeResult['accounts_moved'] ?? 0;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Дома объединены. ЛС: $moved, старый дом удалён.',
              ),
              backgroundColor: AppTheme.green(context),
              duration: const Duration(seconds: 4),
            ),
          );
        }
      } else if (isEditing) {
        final update = SavedLocationUpdate(
          clearHouseKind: _clearHouseKind,
          name: _nameController.text,
          latitude: double.parse(_latController.text),
          longitude: double.parse(_lngController.text),
          boilerHouseId: widget.boilerHouseId == 0 ? null : widget.boilerHouseId,
          floors: int.tryParse(_floorsController.text),
          residentsCount: int.tryParse(_residentsController.text),
          totalArea: parseGisDecimal(_areaController.text),
          yearBuilt: int.tryParse(_yearController.text),
          rooms: int.tryParse(_roomsController.text),
          providesHeating: _providesHeating,
          providesHotWater: _providesHotWater,
          heatLoadHeatingGcalH:
              double.tryParse(_heatLoadHeatingController.text.replaceAll(',', '.')),
          heatLoadDhwGcalH:
              double.tryParse(_heatLoadDhwController.text.replaceAll(',', '.')),
          fiasHouseGuid: _fiasHouseController.text.isNotEmpty ? _fiasHouseController.text : null,
          fiasAOGuid: _fiasAOController.text.isNotEmpty ? _fiasAOController.text : null,
          managementCompanyId: _selectedManagementCompanyId,
          cadastralNumber: _cadastralController.text.isNotEmpty ? _cadastralController.text : null,
          commissioningDate: _commissioningDateController.text.isNotEmpty ? _commissioningDateController.text : null,
          stoveType: _stoveType,
          housingType: _housingType,
          entrancesCount: int.tryParse(_entrancesController.text),
          nonlivingCount: int.tryParse(_nonlivingCountController.text),
          nonlivingArea: double.tryParse(
              _nonlivingAreaController.text.replaceAll(',', '.')),
          gisOktmo: _textOrNull(_gisOktmoController),
          gisState: _textOrNull(_gisStateController),
          gisLifecycleStage: _textOrNull(_gisLifecycleController),
          undergroundFloors: int.tryParse(_gisUndergroundController.text),
          gisTimezone: _textOrNull(_gisTimezoneController),
          gisCulturalHeritage: _gisCulturalHeritage,
          gisFederalProperty: _gisFederalProperty,
          gisMunicipalProperty: _gisMunicipalProperty,
          gisHostelType: _textOrNull(_gisHostelTypeController),
          gisStatus: _gisStatus,
          gisHouseKind: _selectedHouseKind.gisCode,
          additionalData: mergedAdditionalData,
          isOffBalance: _isOffBalance != (widget.initialLocation?.isOffBalance ?? false)
              ? _isOffBalance
              : null,
        );
        final outcome = await offlineAwareWrite(
          preferQueue: true,
          isOffline: ref.read(isOfflineProvider),
          canEditOffline: ref.read(canEditOfflineProvider),
          online: () async => result = await ref
              .read(locationServiceProvider)
              .updateSavedLocation(
                widget.initialLocation!.id,
                update,
                ifUnmodifiedSince: _conflictCtrl?.baseVersion,
              ),
          offline: () async => result = await _saveEditOffline(update),
        );
        if (outcome == WriteOutcome.queued && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: const Text(offlineSavedMessage), backgroundColor: AppTheme.orange(context)),
          );
        }
      } else if (_copySourceId != null) {
        // «Копировать из» — НЕ создаём новый дом, а привязываем
        // существующий к котельной. Тот же ID, те же ЛС и тарифы.
        // Обновляем boiler_house_id + координаты с карты + изменённые поля.
        final update = SavedLocationUpdate(
          clearHouseKind: _clearHouseKind,
          name: _nameController.text,
          latitude: double.parse(_latController.text),
          longitude: double.parse(_lngController.text),
          boilerHouseId: widget.boilerHouseId == 0 ? null : widget.boilerHouseId,
          floors: int.tryParse(_floorsController.text),
          residentsCount: int.tryParse(_residentsController.text),
          totalArea: parseGisDecimal(_areaController.text),
          yearBuilt: int.tryParse(_yearController.text),
          rooms: int.tryParse(_roomsController.text),
          providesHeating: _providesHeating,
          providesHotWater: _providesHotWater,
          heatLoadHeatingGcalH:
              double.tryParse(_heatLoadHeatingController.text.replaceAll(',', '.')),
          heatLoadDhwGcalH:
              double.tryParse(_heatLoadDhwController.text.replaceAll(',', '.')),
          fiasHouseGuid: _fiasHouseController.text.isNotEmpty ? _fiasHouseController.text : null,
          fiasAOGuid: _fiasAOController.text.isNotEmpty ? _fiasAOController.text : null,
          managementCompanyId: _selectedManagementCompanyId,
          cadastralNumber: _cadastralController.text.isNotEmpty ? _cadastralController.text : null,
          commissioningDate: _commissioningDateController.text.isNotEmpty ? _commissioningDateController.text : null,
          stoveType: _stoveType,
          housingType: _housingType,
          entrancesCount: int.tryParse(_entrancesController.text),
          nonlivingCount: int.tryParse(_nonlivingCountController.text),
          nonlivingArea: double.tryParse(
              _nonlivingAreaController.text.replaceAll(',', '.')),
          gisOktmo: _textOrNull(_gisOktmoController),
          gisState: _textOrNull(_gisStateController),
          gisLifecycleStage: _textOrNull(_gisLifecycleController),
          undergroundFloors: int.tryParse(_gisUndergroundController.text),
          gisTimezone: _textOrNull(_gisTimezoneController),
          gisCulturalHeritage: _gisCulturalHeritage,
          gisFederalProperty: _gisFederalProperty,
          gisMunicipalProperty: _gisMunicipalProperty,
          gisHostelType: _textOrNull(_gisHostelTypeController),
          gisStatus: _gisStatus,
          gisHouseKind: _selectedHouseKind.gisCode,
          additionalData: mergedAdditionalData,
        );
        result = await ref.read(locationServiceProvider).updateSavedLocation(
          _copySourceId!, update,
          ifUnmodifiedSince: _copySourceVersion,
        );
      } else {
        final location = SavedLocationCreate(
          name: _nameController.text,
          latitude: double.parse(_latController.text),
          longitude: double.parse(_lngController.text),
          boilerHouseId: widget.boilerHouseId == 0 ? null : widget.boilerHouseId,
          floors: int.tryParse(_floorsController.text),
          residentsCount: int.tryParse(_residentsController.text),
          totalArea: parseGisDecimal(_areaController.text),
          yearBuilt: int.tryParse(_yearController.text),
          rooms: int.tryParse(_roomsController.text),
          providesHeating: _providesHeating,
          providesHotWater: _providesHotWater,
          heatLoadHeatingGcalH:
              double.tryParse(_heatLoadHeatingController.text.replaceAll(',', '.')),
          heatLoadDhwGcalH:
              double.tryParse(_heatLoadDhwController.text.replaceAll(',', '.')),
          fiasHouseGuid: _fiasHouseController.text.isNotEmpty ? _fiasHouseController.text : null,
          fiasAOGuid: _fiasAOController.text.isNotEmpty ? _fiasAOController.text : null,
          managementCompanyId: _selectedManagementCompanyId,
          cadastralNumber: _cadastralController.text.isNotEmpty ? _cadastralController.text : null,
          commissioningDate: _commissioningDateController.text.isNotEmpty ? _commissioningDateController.text : null,
          stoveType: _stoveType,
          housingType: _housingType,
          entrancesCount: int.tryParse(_entrancesController.text),
          nonlivingCount: int.tryParse(_nonlivingCountController.text),
          nonlivingArea: double.tryParse(
              _nonlivingAreaController.text.replaceAll(',', '.')),
          gisOktmo: _textOrNull(_gisOktmoController),
          gisState: _textOrNull(_gisStateController),
          gisLifecycleStage: _textOrNull(_gisLifecycleController),
          undergroundFloors: int.tryParse(_gisUndergroundController.text),
          gisTimezone: _textOrNull(_gisTimezoneController),
          gisCulturalHeritage: _gisCulturalHeritage,
          gisFederalProperty: _gisFederalProperty,
          gisMunicipalProperty: _gisMunicipalProperty,
          gisHostelType: _textOrNull(_gisHostelTypeController),
          gisStatus: _gisStatus,
          gisHouseKind: _selectedHouseKind.gisCode,
          additionalData: mergedAdditionalData,
          isOffBalance: _isOffBalance ? true : null,
        );
        result = await ref.read(locationServiceProvider).createSavedLocation(location);
      }

      if (mounted) {
        Navigator.of(context).pop(result);
      }
    } catch (e) {
      if (_conflictCtrl?.handleHttpConflict(e) == true) {
        return;
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка сохранения: $e'),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isSaving = false);
      }
    }
  }

  /// OFFLINE: правка дома в очередь + сразу в локальную БД, чтобы карта и
  /// карточка показывали новое. Возвращает дом с применённой правкой.
  Future<SavedLocationResponse> _saveEditOffline(SavedLocationUpdate update) async {
    final initial = widget.initialLocation!;
    final syncRepo = ref.read(syncRepositoryProvider);
    final payload = update.toJson();
    final merged = {
      ...initial.toJson(),
      ...payload,
      'photos': initial.photos?.map((photo) => photo.toJson()).toList(),
      'accounts': initial.accounts?.map((account) => account.toJson()).toList(),
    };
    // В ответе сервера id УК — строка, в правке — число.
    final mc = merged['management_company_id'];
    if (mc != null && mc is! String) merged['management_company_id'] = '$mc';
    final local = SavedLocationResponse.fromJson(merged);
    await syncRepo.saveLocationEditOffline(
      local: local,
      payload: payload,
      baseVersion: _conflictCtrl?.baseVersion ?? initial.updatedAt,
    );
    return local;
  }

  Future<void> _selectManagementCompany() async {
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (context) => const ManagementCompanySelectionDialog(),
    );

    if (mounted && result != null) {
      setState(() {
        _selectedManagementCompanyId = result['id'];
        _selectedManagementCompanyName = result['name'];
      });
    }
  }

  Future<void> _selectFromDatabase() async {
    // Показываем только справочник (дома без котельной).
    // «Копировать из» = «из справочника в объект котельной».
    final result = await showDialog<SavedLocationResponse>(
      context: context,
      builder: (context) => const HouseSelectionDialog(unassignedOnly: true),
    );

    if (result == null || !mounted) return;

    setState(() {
      // Привязываем существующий адрес, сохраняя его ID и лицевые счета.
      _copySource = result;
      _houseData = result.additionalData;
      _notesController.text = _notesOf(_houseData);
      _registryNumber = result.gisUniqueNumber;
      _storedHouseKind = resolveHouseBuildingKind(result);
      _selectedHouseKind = _storedHouseKind;
      _nameController.text = result.name;
      _areaController.text = result.totalArea?.toString() ?? '';
      _floorsController.text = result.floors?.toString() ?? '';
      _yearController.text = result.yearBuilt?.toString() ?? '';
      _roomsController.text = result.rooms?.toString() ?? '';
      _residentsController.text = result.residentsCount?.toString() ?? '';
      _providesHeating = result.providesHeating ?? false;
      _providesHotWater = result.providesHotWater ?? false;
      // Только предварительный показ. При привязке сервер сам снимает
      // автоматическое ограничение, остальные причины остаются.
      _isOffBalance = houseBalance(
        isRsoOnly: ref.read(currentOrganizationFunctionProvider).isRsoOnly,
        boilerHouseId: widget.boilerHouseId,
        isOffBalance: result.isOffBalance,
        manual: result.offBalanceManual,
        reason: result.offBalanceReason,
        since: result.offBalanceSince,
      ).off;
      _selectedManagementCompanyId = result.managementCompanyId;
      _selectedManagementCompanyName = result.managementCompanyName;
      _entrancesController.text = result.entrancesCount?.toString() ?? '';
      _nonlivingCountController.text = result.nonlivingCount?.toString() ?? '';
      _nonlivingAreaController.text = result.nonlivingArea?.toString() ?? '';
      _heatLoadHeatingController.text = result.heatLoadHeatingGcalH?.toString() ?? '';
      _heatLoadDhwController.text = result.heatLoadDhwGcalH?.toString() ?? '';
      _stoveType = result.stoveType;
      _housingType = result.housingType;
      _commissioningDateController.text = result.commissioningDate ?? '';

      // ФИАС, кадастровый, ОКТМО — копируем
      _fiasHouseController.text = result.fiasHouseGuid ?? '';
      _fiasAOController.text = result.fiasAOGuid ?? '';
      _cadastralController.text = result.cadastralNumber ?? '';
      _gisOktmoController.text = result.gisOktmo ?? '';
      _gisTimezoneController.text = result.gisTimezone ?? '';

      // ГИС-характеристики
      _gisStateController.text = result.gisState ?? '';
      _gisLifecycleController.text = result.gisLifecycleStage ?? '';
      _gisUndergroundController.text = result.undergroundFloors?.toString() ?? '';
      _gisHostelTypeController.text = result.gisHostelType ?? '';
      _gisCulturalHeritage = result.gisCulturalHeritage;
      _gisFederalProperty = result.gisFederalProperty;
      _gisMunicipalProperty = result.gisMunicipalProperty;

      // Координаты НЕ копируем — берём точку долгого нажатия на карте.
      // У всех домов из ГИС координаты одинаковые (в шаблонах ГИС
      // координат нет), и копирование сложило бы их в одну точку.
      // Оставляем те, что уже стоят (из widget.position).
    });

    if (!mounted) return;

    if (result.accountsCount != null && result.accountsCount! > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Данные скопированы. У дома ${result.accountsCount} ЛС — '
            'дом будет привязан к котельной после сохранения.',
          ),
          duration: const Duration(seconds: 5),
          backgroundColor: AppTheme.orange(context),
        ),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Данные скопированы из справочника. Координаты взяты '
            'из точки на карте.',
          ),
          duration: Duration(seconds: 4),
        ),
      );
    }
  }

  /// Состояние всех полей одной строкой — для сравнения при выходе.
  ///
  /// Строкой, а не поэлементно: полей больше тридцати, и перечислять их
  /// в проверке пришлось бы дважды — в снимке и в сравнении.
  String _snapshot() => [
        _nameController.text,
        _notesController.text,
        _floorsController.text,
        _residentsController.text,
        _areaController.text,
        _yearController.text,
        _roomsController.text,
        _latController.text,
        _lngController.text,
        _fiasHouseController.text,
        _fiasAOController.text,
        _cadastralController.text,
        _commissioningDateController.text,
        _entrancesController.text,
        _nonlivingCountController.text,
        _nonlivingAreaController.text,
        _heatLoadHeatingController.text,
        _heatLoadDhwController.text,
        _gisOktmoController.text,
        _gisStateController.text,
        _gisLifecycleController.text,
        _gisUndergroundController.text,
        _gisTimezoneController.text,
        _gisHostelTypeController.text,
        '$_gisCulturalHeritage',
        '$_gisFederalProperty',
        '$_gisMunicipalProperty',
        '$_gisStatus',
        '$_stoveType',
        '$_housingType',
        _selectedHouseKind.additionalDataKey,
        '$_providesHeating',
        '$_providesHotWater',
        '$_isOffBalance',
        '$_selectedManagementCompanyId',
      ].join('\u0001');

  Map<String, dynamic>? _withNotes(Map<String, dynamic>? data) {
    final text = _notesController.text;
    final previous = _notesOf(data);
    if (text == previous || (previous.isEmpty && text.trim().isEmpty)) {
      return data;
    }
    // При отсутствии ключа старый текст сохраняется на сервере.
    // Явная пустая строка означает, что пользователь очистил поле.
    return {...?data, 'notes': text.trim()};
  }

  Map<String, dynamic>? _buildMergedAdditionalData() {
    final initial = _copySource ?? widget.initialLocation;
    // После «Оставить мой ввод» остальные ключи берём из новой версии.
    final remote = _copySource == null ? _conflictCtrl?.lastServerData : null;
    final existing = remote != null && remote.containsKey('additional_data')
        ? remote['additional_data']
        : _houseData;
    final incoming = widget.initialAdditionalData;
    final merged = <String, dynamic>{
      if (existing is Map) ...existing.cast<String, dynamic>(),
      if (incoming != null) ...incoming,
      if (_selectedHouseKind != HouseBuildingKind.unknown)
        kHouseBuildingKindKey: _selectedHouseKind.additionalDataKey,
    };
    if (_clearHouseKind || incoming != null && _selectedHouseKind == HouseBuildingKind.unknown) {
      merged.remove(kHouseBuildingKindKey);
    }

    final hasExplicitIncomingPoly =
        incoming != null && incoming.containsKey(kBoilerBuildingPolygonKey);
    final floors = int.tryParse(_floorsController.text);
    final initialFloors = initial?.floors ?? widget.initialFloors;
    if (merged.containsKey(kBoilerBuildingPolygonKey) && floors != null &&
        floors > 0 && floors <= 25 && floors != initialFloors) {
      merged[kBoilerBuildingHeightMKey] = floors * 3.0;
    }
    if (initial != null && !hasExplicitIncomingPoly) {
      final newLat = double.tryParse(_latController.text.trim().replaceAll(',', '.'));
      final newLon = double.tryParse(_lngController.text.trim().replaceAll(',', '.'));
      if (newLat != null && newLon != null) {
        final newPos = LatLng(newLat, newLon);
        final movedM = haversineDistanceM(
          LatLng(initial.latitude, initial.longitude),
          newPos,
        );
        final poly = parseBoilerBuildingPolygon(merged);
        final isDetached =
            poly != null && minDistanceToGeoRingM(newPos, poly) > 20.0;
        if (movedM >= 1.0 || isDetached) {
          if (poly != null) {
            final source = (merged['building_footprint_source'] ?? '').toString();
            if (source == 'osm_map_api' || source == 'osm_nominatim') {
              merged.remove(kBoilerBuildingPolygonKey);
              merged.remove(kBoilerBuildingHeightMKey);
              merged.remove('building_footprint_source');
              merged.remove('building_footprint_checked');
            } else {
              final dLat = isDetached
                  ? newLat - polygonCentroid(poly).latitude
                  : newLat - initial.latitude;
              final dLon = isDetached
                  ? newLon - polygonCentroid(poly).longitude
                  : newLon - initial.longitude;
              final shifted = [
                for (final p in poly) LatLng(p.latitude + dLat, p.longitude + dLon),
              ];
              merged[kBoilerBuildingPolygonKey] = serializeBoilerBuildingPolygon(shifted);
            }
          } else if (movedM >= 1.0) {
            merged.remove('building_footprint_checked');
          }
        }
      }
    }

    // Пустой объект удаляет последний ключ при явном сбросе типа.
    return _withNotes(merged.isEmpty && !_clearHouseKind ? null : merged);
  }

  Widget _buildHouseKindRow() => _buildActionRow(
    switch (_selectedHouseKind) {
      HouseBuildingKind.mkd => Icons.apartment_rounded,
      HouseBuildingKind.privateHouse => Icons.cottage_rounded,
      HouseBuildingKind.block => Icons.holiday_village_rounded,
      HouseBuildingKind.unknown => Icons.home_outlined,
    },
    AppTheme.accent(context),
    'Тип дома',
    _selectedHouseKind.label,
    isEmpty: _selectedHouseKind == HouseBuildingKind.unknown,
    onTap: _pickHouseKind,
  );

  Future<void> _pickHouseKind() async {
    final code = await _pickOne(
      title: 'Тип дома',
      current: _selectedHouseKind.gisCode ?? '',
      emptyLabel: HouseBuildingKind.unknown.label,
      options: [
        for (final kind in HouseBuildingKind.values)
          if (kind.gisCode != null) _Option(kind.gisCode!, kind.label),
      ],
    );
    if (!mounted || code == null) return;
    setState(() => _selectedHouseKind = HouseBuildingKind.fromGis(code));
    _syncDirtyState();
  }

  /// Есть ли несохранённые изменения.
  bool get _isDirty => _snapshot() != _initialSnapshot;

  void _syncDirtyState() {
    final dirty = _isDirty;
    if (_dirtyNotifier.value != dirty) {
      _dirtyNotifier.value = dirty;
    }
  }

  bool _computeHasGisIssues() =>
      gisGuidError(_fiasHouseController.text) != null ||
      gisGuidError(_fiasAOController.text) != null ||
      gisOktmoError(_gisOktmoController.text) != null ||
      gisIntError(_gisUndergroundController.text, maxDigits: 2) != null;

  void _onFiasFieldChanged() {
    final hasIssues = _computeHasGisIssues();
    if (hasIssues != _lastHasGisIssues) {
      _lastHasGisIssues = hasIssues;
      if (mounted) setState(() {});
    }
  }

  /// Подтверждение выхода, если что-то введено или изменено.
  Future<bool> _confirmLeave() async {
    if (!_isDirty) return true;
    final isEdit = widget.initialLocation != null;
    return showIosConfirmDialog(
      context,
      title: 'Выйти без сохранения?',
      message: isEdit
          ? 'Изменения дома не сохранятся.'
          : 'Дом не будет добавлен.',
      cancelLabel: 'Продолжить правку',
      confirmLabel: 'Выйти',
      isDestructive: true,
      barrierDismissible: false,
      icon: Icons.warning_amber_rounded,
    );
  }

  @override
  Widget build(BuildContext context) {
    final screenHeight = MediaQuery.of(context).size.height;
    return PopScope(
      // Тап по фону и кнопка «назад» больше не выбрасывают введённое
      // молча: раньше случайное касание мимо карточки закрывало форму
      // вместе со всеми правками.
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        // Navigator берём ДО await: после него этот context может быть
        // уже не действителен, а проверка `mounted` относится к State,
        // а не к нему.
        final navigator = Navigator.of(context);
        if (await _confirmLeave()) navigator.pop();
      },
      child: _buildDialog(context, screenHeight),
    );
  }

  Widget _buildDialog(BuildContext context, double screenHeight) {
    final accent = AppTheme.accent(context);
    final orange = AppTheme.orange(context);
    final green = AppTheme.green(context);
    final red = AppTheme.red(context);
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isCompact = MediaQuery.sizeOf(context).width < 480;
    final tabPadding = EdgeInsets.fromLTRB(
      isCompact ? 14 : 20,
      4,
      isCompact ? 14 : 20,
      36,
    );
    final hasGisIssues = _computeHasGisIssues();
    final mode = ref.watch(currentOrganizationFunctionProvider);
    final hasRso = mode.hasRso;
    final needsBoiler = mode.isRsoOnly && widget.boilerHouseId == 0 && widget.initialLocation == null;
    final perms = ref.watch(permissionStateProvider);
    final canChooseHouse = !hasRso || (widget.boilerHouseId != 0 &&
        perms.hasPermission(PermissionKey.savedLocationRead) &&
        perms.hasPermission(PermissionKey.savedLocationUpdate));
    final assigning = hasRso && _copySourceId != null;

    return IosDialogShell(
      maxWidth: 740,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: Column(
        children: [
          _buildHeader(),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: IosSegmentedControl<int>(
              segments: {
                0: 'Основное',
                1: hasGisIssues
                    ? 'ГИС · ошибка'
                    : 'ГИС ($_gisFilledCount/$_gisTotalCount)',
                2: _documents.isNotEmpty
                    ? 'Файлы (${_documents.length})'
                    : 'Файлы и работы',
              },
              selected: _activeTab,
              onChanged: (tab) => setState(() => _activeTab = tab),
            ),
          ),
          Divider(height: 0.75, thickness: 0.75, color: AppTheme.glassBorder(context)),
          if (_conflictCtrl != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
              child: LiveConflictBanner(
                controller: _conflictCtrl!,
                entityLabel: 'Карточка дома',
                onCloseDeleted: () => Navigator.of(context).pop(),
              ),
            ),
          Expanded(
            child: Form(
              key: _formKey,
              child: IndexedStack(
                index: _activeTab,
                children: [
                  // ═══ ВКЛАДКА 0: ОСНОВНОЕ ═══
                  SingleChildScrollView(
                    padding: tabPadding,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const _SectionHeader('Основная информация'),
                        _buildSection([
                          _buildInputRow(Icons.apartment_rounded, accent, 'Название / адрес', _nameController, hint: 'ул. Ленина, д. 1'),
                          if (canChooseHouse) ...[
                            _buildDivider(),
                            _buildActionRow(
                              Icons.copy_rounded,
                              AppTheme.systemIndigo,
                              'Копировать из базы',
                              _copySourceId != null ? 'Выбран источник' : 'Выбрать дом',
                              isEmpty: _copySourceId == null,
                              onTap: _selectFromDatabase,
                            ),
                          ],
                          if (perms.hasPermission(_writePermission)) ...[
                            _buildDivider(),
                            _buildNotesField(),
                          ],
                        ]),

                        const _SectionHeader('Услуги и управление'),
                        _buildSection([
                          if (hasRso) ...[
                            _buildSwitchRow(Icons.water_drop_rounded, accent, 'Поставляется ГВС', _providesHotWater, (v) => setState(() => _providesHotWater = v)),
                            _buildDivider(),
                            _buildSwitchRow(Icons.local_fire_department_rounded, orange, 'Поставляется отопление', _providesHeating, (v) => setState(() => _providesHeating = v)),
                            _buildDivider(),
                            _buildInputRow(
                              Icons.whatshot_rounded,
                              orange,
                              'Нагрузка отопления, Гкал/ч',
                              _heatLoadHeatingController,
                              hint: '0.420',
                              keyboardType: const TextInputType.numberWithOptions(decimal: true),
                            ),
                            _buildDivider(),
                            _buildInputRow(
                              Icons.hot_tub_rounded,
                              accent,
                              'Нагрузка ГВС, Гкал/ч',
                              _heatLoadDhwController,
                              hint: '0.180',
                              keyboardType: const TextInputType.numberWithOptions(decimal: true),
                            ),
                            _buildDivider(),
                          ],
                          _buildSwitchRow(
                            Icons.domain_disabled_rounded,
                            orange,
                            'Дом снят с баланса',
                            needsBoiler || _isOffBalance,
                            needsBoiler || assigning ? null : (v) => setState(() => _isOffBalance = v),
                            subtitle: needsBoiler
                                ? 'Без котельной дом попадёт в «Снятые с баланса». Там можно назначить котельную.'
                                : assigning
                                    ? _isOffBalance
                                        ? 'Дом останется снятым с баланса после привязки.'
                                        : 'После привязки дом будет на балансе.'
                                    : 'Исключить из главного экрана, ПД, ЛС, отчётов и ГИС ЖКХ',
                          ),
                          _buildDivider(),
                          _buildActionRow(
                            Icons.business_center_rounded,
                            green,
                            'УК / УО',
                            _selectedManagementCompanyName ?? 'Не выбрано',
                            isEmpty: _selectedManagementCompanyName == null,
                            onTap: _selectManagementCompany,
                          ),
                          _buildDivider(),
                          _buildManagerDropdown(),
                        ]),

                        const _SectionHeader('Характеристики'),
                        _buildSection([
                          _buildHouseKindRow(),
                          if (_registryNumber?.trim().isNotEmpty == true) ...[
                            _buildDivider(),
                            _buildActionRow(Icons.tag_rounded, AppTheme.systemMint,
                                'Номер дома в ГИС', _registryNumber!),
                          ],
                          _buildDivider(),
                          _buildInputRow(Icons.square_foot_rounded, accent, 'Площадь, м²', _areaController,
                              hint: '150.0',
                              keyboardType: const TextInputType.numberWithOptions(decimal: true),
                              inputFormatters: const [GisDecimalFormatter()],
                              validator: gisDecimalError),
                          if (_computed != null &&
                              (_computed!['living_area'] as num? ?? 0) > 0)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(54, 0, 14, 10),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 7),
                                decoration: BoxDecoration(
                                  color: AppTheme.subtleFill(context),
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: AppTheme.glassBorder(context),
                                    width: 0.75,
                                  ),
                                ),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Icon(
                                      Icons.info_outline_rounded,
                                      size: 14,
                                      color: accent,
                                    ),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        'Площадь помещений по счетам: жилых '
                                        '${_computed!['living_area']} м², нежилых '
                                        '${_computed!['nonliving_area']} м². Общая '
                                        'площадь здания больше — в неё входит общее '
                                        'имущество.',
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          height: 1.3,
                                          color: cs.onSurface.withAlpha(160),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          _buildDivider(),
                          _buildInputRow(Icons.layers_rounded, AppTheme.systemIndigo, 'Этажей', _floorsController,
                              hint: '5', keyboardType: TextInputType.number,
                              inputFormatters: gisIntFormatters(3),
                              validator: (v) => gisIntError(v, maxDigits: 3)),
                          _buildDivider(),
                          _buildInputRow(Icons.calendar_month_rounded, AppTheme.systemMint, 'Год постройки', _yearController,
                              hint: '2020', keyboardType: TextInputType.number,
                              inputFormatters: gisIntFormatters(4),
                              validator: gisYearError),
                          _buildDivider(),
                          _buildInputRow(Icons.door_front_door_rounded, orange, 'Квартир', _roomsController,
                              hint: '10', keyboardType: TextInputType.number,
                              inputFormatters: gisIntFormatters(gisMaxIntDigits),
                              validator: gisIntError),
                          _computedHint('living_count', _roomsController),
                          _buildDivider(),
                          _buildInputRow(Icons.storefront_rounded, AppTheme.systemPink, 'Нежилых помещений', _nonlivingCountController,
                              hint: '3', keyboardType: TextInputType.number,
                              inputFormatters: gisIntFormatters(gisMaxIntDigits),
                              validator: gisIntError),
                          _computedHint('nonliving_count', _nonlivingCountController),
                          _buildDivider(),
                          _buildInputRow(Icons.square_foot_rounded, AppTheme.systemPink, 'Площадь нежилых, м²', _nonlivingAreaController,
                              hint: '240.5',
                              keyboardType: const TextInputType.numberWithOptions(decimal: true),
                              inputFormatters: const [GisDecimalFormatter()],
                              validator: gisDecimalError),
                          _computedHint('nonliving_area', _nonlivingAreaController, unit: ' м²'),
                          _buildDivider(),
                          _buildInputRow(Icons.people_rounded, orange, 'Жильцов', _residentsController,
                              hint: '4', keyboardType: TextInputType.number,
                              inputFormatters: gisIntFormatters(gisMaxIntDigits),
                              validator: gisIntError),
                        ]),

                        const _SectionHeader('Дом'),
                        _buildSection([
                          _buildActionRow(
                            Icons.event_available_rounded,
                            green,
                            'Ввод в эксплуатацию',
                            _commissioningDateController.text.isNotEmpty
                                ? _formatIsoDate(_commissioningDateController.text)
                                : 'Не указан',
                            isEmpty: _commissioningDateController.text.isEmpty,
                            onTap: _pickCommissioningDate,
                          ),
                          _buildDivider(),
                          _buildInputRow(Icons.meeting_room_rounded, AppTheme.systemIndigo,
                              'Подъездов', _entrancesController,
                              hint: '4', keyboardType: TextInputType.number,
                              inputFormatters: gisIntFormatters(3),
                              validator: (v) => gisIntError(v, maxDigits: 3)),
                          _computedHint('entrances', _entrancesController),
                          _buildDivider(),
                          _buildActionRow(
                            Icons.local_fire_department_rounded,
                            orange,
                            'Тип плит',
                            _stoveLabel(_stoveType) ?? 'Не указан',
                            isEmpty: _stoveLabel(_stoveType) == null,
                            onTap: () async {
                              final result = await _pickOne(
                                title: 'Тип плит',
                                current: _stoveType ?? '',
                                emptyLabel: 'Не указан',
                                options: const [
                                  _Option('gas', 'Газовые'),
                                  _Option('electric', 'Электрические'),
                                  _Option('mixed', 'Смешанные'),
                                ],
                              );
                              if (mounted && result != null) {
                                setState(() =>
                                    _stoveType = result.isEmpty ? null : result);
                              }
                            },
                          ),
                          _buildDivider(),
                          _buildActionRow(
                            Icons.home_rounded,
                            AppTheme.systemPurple,
                            'Тип жилья',
                            _housingLabel(_housingType) ?? 'Не указан',
                            isEmpty: _housingLabel(_housingType) == null,
                            onTap: () async {
                              final result = await _pickOne(
                                title: 'Тип жилья',
                                current: _housingType ?? '',
                                emptyLabel: 'Не указан',
                                options: const [
                                  _Option('privatized', 'Приватизированное'),
                                  _Option('municipal', 'Муниципальное'),
                                  _Option('departmental', 'Ведомственное'),
                                ],
                              );
                              if (mounted && result != null) {
                                setState(() =>
                                    _housingType = result.isEmpty ? null : result);
                              }
                            },
                          ),
                        ]),

                        _SectionHeader(
                          'Координаты',
                          trailing: Material(
                            color: AppTheme.subtleFill(context),
                            borderRadius: BorderRadius.circular(12),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(12),
                              onTap: _copyCoordinates,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 4),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: AppTheme.glassBorder(context),
                                    width: 0.75,
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.copy_rounded,
                                        size: 12.5, color: accent),
                                    const SizedBox(width: 4),
                                    Text(
                                      'Копировать',
                                      style: TextStyle(
                                        color: accent,
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                        _buildSection([
                          _buildInputRow(Icons.navigation_rounded, red, 'Широта', _latController, keyboardType: const TextInputType.numberWithOptions(decimal: true)),
                          _buildDivider(),
                          _buildInputRow(Icons.navigation_rounded, red, 'Долгота', _lngController, keyboardType: const TextInputType.numberWithOptions(decimal: true)),
                        ]),
                      ],
                    ),
                  ),

                  // ═══ ВКЛАДКА 1: ГИС ЖКХ ═══
                  SingleChildScrollView(
                    padding: tabPadding,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const _SectionHeader('ФИАС и кадастр'),
                        _buildSection([
                          _buildInputRow(Icons.description_rounded, AppTheme.systemPurple, 'ФИАС дом', _fiasHouseController,
                              hint: '0a1b2c3d-4e5f-...', validator: gisGuidError),
                          _buildDivider(),
                          _buildInputRow(Icons.description_rounded, accent, 'ФИАС адр. объект', _fiasAOController,
                              hint: '0a1b2c3d-4e5f-...', validator: gisGuidError),
                          _buildDivider(),
                          _buildInputRow(Icons.pin_rounded, AppTheme.systemMint, 'Кадастровый номер', _cadastralController,
                              hint: '05:40:... или «отсутствует»'),
                        ]),

                        _SectionHeader('Характеристики МКД для ГИС ЖКХ',
                            filled: _gisFilledCount, total: _gisTotalCount),
                        _buildSection([
                          _buildInputRow(Icons.tag_rounded, AppTheme.systemMint, 'ОКТМО',
                              _gisOktmoController, hint: '82701000',
                              keyboardType: TextInputType.number,
                              inputFormatters: gisIntFormatters(11),
                              validator: gisOktmoError),
                          _buildDivider(),
                          _buildGisPicker(
                            Icons.health_and_safety_rounded, green, 'Состояние',
                            _gisStateController.text,
                            gisStates,
                            (v) => setState(() => _gisStateController.text = v ?? ''),
                          ),
                          _buildDivider(),
                          _buildGisPicker(
                            Icons.timeline_rounded, accent, 'Стадия жизненного цикла',
                            _gisLifecycleController.text,
                            gisLifecycleStages,
                            (v) => setState(() => _gisLifecycleController.text = v ?? ''),
                          ),
                          _buildDivider(),
                          _buildInputRow(Icons.stairs_rounded, AppTheme.systemIndigo,
                              'Подземных этажей', _gisUndergroundController,
                              hint: '0', keyboardType: TextInputType.number,
                              inputFormatters: gisIntFormatters(2),
                              validator: (v) => gisIntError(v, maxDigits: 2)),
                          _buildDivider(),
                          _buildTimezonePicker(),
                          _buildDivider(),
                          _buildTristateRow(Icons.account_balance_rounded, orange,
                              'Культурное наследие', _gisCulturalHeritage,
                              (v) => setState(() => _gisCulturalHeritage = v)),
                          _buildDivider(),
                          _buildTristateRow(Icons.flag_rounded, AppTheme.systemIndigo,
                              'Собственность субъекта РФ', _gisFederalProperty,
                              (v) => setState(() => _gisFederalProperty = v)),
                          _buildDivider(),
                          _buildTristateRow(Icons.location_city_rounded, AppTheme.systemTeal,
                              'Муниципальная собственность', _gisMunicipalProperty,
                              (v) => setState(() => _gisMunicipalProperty = v)),
                          _buildDivider(),
                          _buildGisPicker(
                            Icons.apartment_rounded, orange, 'Тип общежития',
                            _gisHostelTypeController.text,
                            gisHostelTypes,
                            (v) => setState(() => _gisHostelTypeController.text = v ?? ''),
                            emptyLabel: 'не общежитие',
                          ),
                          if (_gisStatus != null && _gisStatus!.isNotEmpty) ...[
                            _buildDivider(),
                            _buildActionRow(Icons.cloud_done_rounded, AppTheme.systemTeal,
                                'Статус в ГИС', _gisStatus!),
                          ],
                        ]),

                        const _SectionHeader('Сведения для ГИС ЖКХ'),
                        if (widget.initialLocation?.id == null)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                            child: Row(
                              children: [
                                Icon(Icons.info_outline_rounded,
                                    size: 15,
                                    color: cs.onSurface.withAlpha(130)),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    'Доступно после сохранения дома',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: cs.onSurface.withAlpha(130),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        _buildGisDetailsSection(),
                      ],
                    ),
                  ),

                  // ═══ ВКЛАДКА 2: ДОКУМЕНТЫ И РАБОТЫ ═══
                  SingleChildScrollView(
                    padding: tabPadding,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _SectionHeader(
                          'Документы дома',
                          trailing: _documents.isNotEmpty
                              ? IosStatusPill(
                                  label: '${_documents.length}',
                                  color: accent,
                                )
                              : null,
                        ),
                        _buildSection([
                          Padding(
                            padding: const EdgeInsets.all(12),
                            child: SizedBox(
                              width: double.infinity,
                              child: FilledButton.tonalIcon(
                                onPressed: _isUploadingDoc ||
                                        widget.initialLocation == null
                                    ? null
                                    : _uploadDocument,
                                style: FilledButton.styleFrom(
                                  backgroundColor:
                                      accent.withAlpha(isDark ? 36 : 22),
                                  foregroundColor: accent,
                                  disabledBackgroundColor:
                                      AppTheme.subtleFill(context),
                                  disabledForegroundColor:
                                      cs.onSurface.withAlpha(105),
                                  minimumSize: const Size(0, 44),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(
                                        AppTheme.fieldCornerRadius),
                                  ),
                                ),
                                icon: _isUploadingDoc
                                    ? SizedBox(
                                        width: 16,
                                        height: 16,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: accent,
                                        ),
                                      )
                                    : const Icon(Icons.upload_file_rounded,
                                        size: 19),
                                label: Text(
                                  _isUploadingDoc
                                      ? 'Загрузка документа...'
                                      : 'Загрузить документ',
                                  style: const TextStyle(
                                    fontSize: 14.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          if (_documents.isNotEmpty) ...[
                            _buildDivider(),
                            for (int i = 0; i < _documents.length; i++) ...[
                              _buildDocumentRow(_documents[i]),
                              if (i < _documents.length - 1) _buildDivider(),
                            ],
                          ] else if (widget.initialLocation != null) ...[
                            _buildDivider(),
                            Padding(
                              padding:
                                  const EdgeInsets.fromLTRB(16, 18, 16, 20),
                              child: Container(
                                width: double.infinity,
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 16, vertical: 18),
                                decoration: BoxDecoration(
                                  color: AppTheme.subtleFill(context),
                                  borderRadius: BorderRadius.circular(16),
                                  border: Border.all(
                                    color: AppTheme.glassBorder(context),
                                    width: 0.75,
                                  ),
                                ),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const IosSquircleIcon(
                                      icon: Icons.folder_open_rounded,
                                      color: AppTheme.systemIndigo,
                                      size: 40,
                                      iconSize: 22,
                                    ),
                                    const SizedBox(height: 10),
                                    Text(
                                      'Документов пока нет',
                                      style: TextStyle(
                                        color: cs.onSurface,
                                        fontSize: 14.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      'Загрузите техпаспорт, схемы или акты в формате PDF, DOC, XLS или изображений.',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        color: cs.onSurface.withAlpha(135),
                                        fontSize: 12.5,
                                        height: 1.35,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ] else ...[
                            _buildDivider(),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 14, vertical: 12),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.info_outline_rounded,
                                    size: 16,
                                    color: cs.onSurface.withAlpha(135),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      'Документы и работы по дому можно добавить сразу после сохранения дома.',
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        height: 1.3,
                                        color: cs.onSurface.withAlpha(140),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ]),

                        if (widget.initialLocation?.id != null) ...[
                          const _SectionHeader('Работы и услуги (ГИС ЖКХ)'),
                          _buildSection([
                            _buildLinkRow(
                              Icons.checklist_rounded,
                              AppTheme.systemPurple,
                              'Перечень работ и услуг',
                              'для выгрузки в ГИС ЖКХ',
                              _openWorks,
                            ),
                            _buildDivider(),
                            _buildLinkRow(
                              Icons.calendar_month_rounded,
                              AppTheme.systemIndigo,
                              'Планирование работ и услуг',
                              'план работ для выгрузки в ГИС ЖКХ',
                              _openWorkPlans,
                            ),
                            _buildDivider(),
                            _buildLinkRow(
                              Icons.assignment_turned_in_rounded,
                              AppTheme.systemMint,
                              'Фиксация работ и услуг',
                              'фактические данные для выгрузки в ГИС ЖКХ',
                              _openWorkReports,
                            ),
                          ]),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader() {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      child: Row(
        children: [
          IosCircleIconButton(
            icon: Icons.close_rounded,
            tooltip: 'Закрыть',
            onPressed: () => Navigator.maybePop(context),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: ValueListenableBuilder<bool>(
              valueListenable: _dirtyNotifier,
              builder: (context, isDirtyValue, child) {
                final dirty = _isDirty;
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      widget.initialLocation != null
                          ? 'Редактировать дом'
                          : 'Новый дом',
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: cs.onSurface,
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.25,
                      ),
                    ),
                    AnimatedSize(
                      duration: const Duration(milliseconds: 180),
                      curve: Curves.easeOutCubic,
                      child: dirty
                          ? Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 6,
                                    height: 6,
                                    decoration: BoxDecoration(
                                      color: accent,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  const SizedBox(width: 5),
                                  Flexible(
                                    child: Text(
                                      'Есть изменения',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: accent,
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                  ],
                );
              },
            ),
          ),
          const SizedBox(width: 8),
          _isSaving
              ? const SizedBox(
                  width: 96,
                  height: 36,
                  child: Center(
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                )
              : (_conflictCtrl == null
                  ? FilledButton(
                      onPressed: _save,
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(96, 36),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 8),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(18),
                        ),
                      ),
                      child: const Text(
                        'Сохранить',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                    )
                  : ListenableBuilder(
                      listenable: _conflictCtrl!,
                      builder: (context, _) => FilledButton(
                        onPressed: _conflictCtrl!.canSave &&
                                !_conflictCtrl!.conflictingFields.containsKey('additional_data')
                            ? _save
                            : null,
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(96, 36),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 8),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(18),
                          ),
                        ),
                        child: const Text(
                          'Сохранить',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                    )),
        ],
      ),
    );
  }

  /// Пустое поле → null: для ГИС «не заполнено» и «пустая строка» разные
  /// вещи, портал на пустой строке в коде ОКТМО ругается.
  String? _textOrNull(TextEditingController c) =>
      c.text.trim().isEmpty ? null : c.text.trim();

  /// Выбор значения из справочника ГИС.
  ///
  /// Показываем диалогом, а не DropdownButton: некоторые значения длинные
  /// («Капитальный ремонт без отселения»), и в узкой строке формы они
  /// обрезались бы до неузнаваемости.
  /// Перерисовать счётчик в заголовке секции ГИС.
  void _onGisFieldChanged() {
    if (mounted) setState(() {});
  }

  /// Сколько полей секции ГИС заполнено. По нему заголовок показывает
  /// «заполнено N из M»: полей много, и без счётчика непонятно, что
  /// осталось дозаполнить перед выгрузкой в портал.
  int get _gisTotalCount => 9;

  int get _gisFilledCount {
    var filled = 0;
    if (_gisOktmoController.text.trim().isNotEmpty) filled++;
    if (_gisStateController.text.trim().isNotEmpty) filled++;
    if (_gisLifecycleController.text.trim().isNotEmpty) filled++;
    if (_gisUndergroundController.text.trim().isNotEmpty) filled++;
    if (_gisTimezoneController.text.trim().isNotEmpty) filled++;
    if (_gisCulturalHeritage != null) filled++;
    if (_gisFederalProperty != null) filled++;
    if (_gisMunicipalProperty != null) filled++;
    if (_gisHostelTypeController.text.trim().isNotEmpty) filled++;
    return filled;
  }

  /// Четыре раздела сведений для ГИС со счётчиками заполненности.
  ///
  /// Счётчики приходят одним запросом с сервера: пока он не ответил,
  /// строки показываются без них — раздел должен открываться сразу, а
  /// не ждать сводку.
  Widget _buildGisDetailsSection() {
    return FutureBuilder<GisHouseSummary?>(
      future: _gisSummary,
      builder: (context, snapshot) {
        final summary = snapshot.data;
        final accent = AppTheme.accent(context);
        final orange = AppTheme.orange(context);
        return _buildSection([
          _buildLinkRow(
            Icons.door_front_door_rounded,
            AppTheme.systemIndigo,
            'Подъезды и лифты',
            'номера, этажность, заводские номера',
            _openStructure,
            badge: summary == null
                ? null
                : 'подъездов ${summary.entrances} · лифтов ${summary.lifts}',
            warning: summary != null && summary.liftsWithoutEntrance > 0
                ? 'лифтов без подъезда: ${summary.liftsWithoutEntrance}'
                : null,
          ),
          _buildDivider(),
          _buildLinkRow(
            Icons.info_outline_rounded,
            accent,
            'Информация о доме',
            'износ, площади, паркинг',
            () => _openParams('house_info', 'Информация о доме'),
            badge: _progressLabel(summary, 'house_info'),
            complete: _isComplete(summary, 'house_info'),
          ),
          _buildDivider(),
          _buildLinkRow(
            Icons.foundation_rounded,
            orange,
            'Конструктивные элементы',
            'фундамент, стены, крыша, окна',
            () => _openParams('house_structure', 'Конструктивные элементы'),
            badge: _progressLabel(summary, 'house_structure'),
            complete: _isComplete(summary, 'house_structure'),
          ),
          _buildDivider(),
          _buildLinkRow(
            Icons.plumbing_rounded,
            AppTheme.systemTeal,
            'Внутридомовые сети',
            'отопление, ГВС, ХВС, газ, электричество',
            () => _openParams('house_networks', 'Внутридомовые сети'),
            badge: _progressLabel(summary, 'house_networks'),
            complete: _isComplete(summary, 'house_networks'),
          ),
        ]);
      },
    );
  }

  String? _progressLabel(GisHouseSummary? summary, String groupKey) {
    final group = summary?.group(groupKey);
    if (group == null) return null;
    return 'заполнено ${group.filled} из ${group.total}';
  }

  bool _isComplete(GisHouseSummary? summary, String groupKey) =>
      summary?.group(groupKey)?.complete ?? false;

  /// Переход на отдельный экран: название, пояснение и стрелка.
  ///
  /// Отдельно от `_buildActionRow`, потому что здесь нет «значения» —
  /// раньше пояснение писалось в колонку значения, где его обрезало и
  /// красило бледным, как незаполненное поле.
  ///
  /// У нового дома переход недоступен: экранам нужен его id. Строка при
  /// этом остаётся видимой (приглушённой), чтобы было понятно, что
  /// раздел существует.
  /// [badge] — счётчик заполненности раздела, [warning] — то, что
  /// портал не примет (например, лифт без подъезда). Оба необязательны:
  /// пока сводка не пришла, строка выглядит как раньше.
  Widget _buildLinkRow(
    IconData icon,
    Color iconColor,
    String label,
    String description,
    VoidCallback onTap, {
    String? badge,
    String? warning,
    bool complete = false,
  }) {
    final enabled = widget.initialLocation?.id != null;
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: enabled ? onTap : null,
      child: Opacity(
        opacity: enabled ? 1 : 0.45,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(
            children: [
              IosSquircleIcon(icon: icon, color: iconColor, size: 28),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(label,
                              style: TextStyle(
                                  color: scheme.onSurface, fontSize: 15.5, fontWeight: FontWeight.w500)),
                        ),
                        if (badge != null)
                          IosStatusPill(
                            label: badge,
                            color: complete ? AppTheme.green(context) : scheme.onSurface.withAlpha(155),
                            icon: complete ? Icons.check_rounded : null,
                          ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      description,
                      style: TextStyle(
                        color: scheme.onSurface.withAlpha(130),
                        fontSize: 12,
                      ),
                    ),
                    if (warning != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Row(
                          children: [
                            Icon(Icons.warning_amber_rounded,
                                size: 13, color: AppTheme.orange(context)),
                            const SizedBox(width: 4),
                            Expanded(
                              child: Text(
                                warning,
                                style: TextStyle(
                                    fontSize: 11.5,
                                    color: AppTheme.orange(context)),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded,
                  size: 19, color: scheme.onSurface.withAlpha(90)),
            ],
          ),
        ),
      ),
    );
  }

  /// Название типа плит или null, если не задан.
  String? _stoveLabel(String? code) => const {
        'gas': 'Газовые',
        'electric': 'Электрические',
        'mixed': 'Смешанные',
      }[code];

  String? _housingLabel(String? code) => const {
        'privatized': 'Приватизированное',
        'municipal': 'Муниципальное',
        'departmental': 'Ведомственное',
      }[code];

  /// «2020-05-14» → «14.05.2020»: ISO-дата в поле ввода неудобна.
  String _formatIsoDate(String iso) {
    final parts = iso.split('T').first.split('-');
    if (parts.length != 3) return iso;
    return '${parts[2]}.${parts[1]}.${parts[0]}';
  }

  /// Выбор одного значения из списка с отметкой текущего.
  ///
  /// Вместо SimpleDialog — лист снизу: в справочниках ГИС до 22
  /// значений («Состояние», «Часовая зона»), в диалоге они не
  /// помещались на экран телефона и список нельзя было прокрутить.
  /// [allowCustom] добавляет пункт «Свой вариант»: справочник в
  /// приложении — копия из шаблона на сервере, и если портал добавил
  /// значение в новой версии, без ручного ввода оператор был бы заперт.
  Future<String?> _pickOne({
    required String title,
    required String current,
    required List<_Option> options,
    String emptyLabel = 'Не указано',
    bool allowCustom = false,
  }) {
    final accent = AppTheme.accent(context);
    final unknown = current.isNotEmpty &&
        !options.any((o) => o.value == current);
    return showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: false,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: options.length > 6 ? 0.72 : 0.48,
        maxChildSize: 0.9,
        builder: (_, controller) => Column(
          children: [
            IosSheetHeader(
              title: title,
              onClose: () => Navigator.pop(ctx),
            ),
            Expanded(
              child: ListView(
                controller: controller,
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 24),
                children: [
                  IosGroupedSection(
                    dividerIndent: 16,
                    children: [
                      ListTile(
                        title: Text(emptyLabel,
                            style: const TextStyle(fontStyle: FontStyle.italic)),
                        trailing: current.isEmpty
                            ? Icon(Icons.check_rounded, color: accent)
                            : null,
                        onTap: () => Navigator.pop(ctx, ''),
                      ),
                      if (unknown)
                        ListTile(
                          title: Text(current, style: const TextStyle(fontWeight: FontWeight.w600)),
                          subtitle: const Text(
                            'значение вне справочника шаблона',
                            style: TextStyle(fontSize: 11.5),
                          ),
                          trailing: Icon(Icons.check_rounded, color: accent),
                          onTap: () => Navigator.pop(ctx, current),
                        ),
                      for (final option in options)
                        ListTile(
                          title: Text(
                            option.label,
                            style: TextStyle(
                              fontWeight: option.value == current
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                            ),
                          ),
                          subtitle: option.hint == null ? null : Text(option.hint!),
                          trailing: option.value == current
                              ? Icon(Icons.check_rounded, color: accent)
                              : null,
                          onTap: () => Navigator.pop(ctx, option.value),
                        ),
                      if (allowCustom)
                        ListTile(
                          leading: IosSquircleIcon(icon: Icons.edit_rounded, color: accent, size: 28),
                          title: const Text('Свой вариант (ввести вручную)…'),
                          trailing: Icon(Icons.chevron_right_rounded,
                              size: 18, color: Theme.of(ctx).colorScheme.onSurface.withAlpha(90)),
                          onTap: () => Navigator.pop(ctx, _customSentinel),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Признак «оператор выбрал ручной ввод».
  ///
  /// Отдельная строка-метка, а не null: null означает «закрыл лист без
  /// выбора», и спутать это было бы ошибкой — поле сбрасывалось бы.
  static const _customSentinel = '\u0000custom';

  /// Диалог ручного ввода значения справочника.
  Future<String?> _promptCustomValue(String title, String current) async {
    final controller = TextEditingController(text: current);
    return showControlledDialog<String>(
        controllers: [controller],
        context: context,
        builder: (ctx) {
          final cs = Theme.of(ctx).colorScheme;
          final accent = AppTheme.accent(ctx);
          return IosDialogShell(
            maxWidth: 440,
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      IosSquircleIcon(
                        icon: Icons.edit_rounded,
                        color: accent,
                        size: 32,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: cs.onSurface,
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.25,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      IosCircleIconButton(
                        icon: Icons.close_rounded,
                        tooltip: 'Закрыть',
                        size: 32,
                        iconSize: 18,
                        onPressed: () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: controller,
                    autofocus: true,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) =>
                        Navigator.pop(ctx, controller.text.trim()),
                    decoration: InputDecoration(
                      labelText: 'Своё значение',
                      hintText: 'Введите точное значение',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(
                            AppTheme.fieldCornerRadius),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(
                            AppTheme.fieldCornerRadius),
                        borderSide: BorderSide(
                          color: AppTheme.glassBorder(ctx),
                          width: 0.9,
                        ),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(
                            AppTheme.fieldCornerRadius),
                        borderSide: BorderSide(color: accent, width: 1.5),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.info_outline_rounded,
                        size: 15,
                        color: cs.onSurface.withAlpha(135),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'Портал сверяет текст дословно — проверьте формулировку в описании полей.',
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.35,
                            color: cs.onSurface.withAlpha(135),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () => Navigator.pop(ctx),
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(0, 44),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(
                                  AppTheme.fieldCornerRadius),
                            ),
                          ),
                          child: const Text('Отмена'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton(
                          onPressed: () =>
                              Navigator.pop(ctx, controller.text.trim()),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(0, 44),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(
                                  AppTheme.fieldCornerRadius),
                            ),
                          ),
                          child: const Text('Применить'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
    );
  }

  Widget _buildGisPicker(
    IconData icon,
    Color iconColor,
    String label,
    String current,
    List<String> options,
    ValueChanged<String?> onChanged, {
    String emptyLabel = 'Не указано',
  }) {
    return _buildActionRow(
      icon,
      iconColor,
      label,
      current.isEmpty ? emptyLabel : current,
      isEmpty: current.isEmpty,
      onTap: () async {
        final result = await _pickOne(
          title: label,
          current: current,
          emptyLabel: emptyLabel,
          options: [for (final o in options) _Option(o, o)],
          allowCustom: true,
        );
        if (!mounted || result == null) return;
        if (result == _customSentinel) {
          final custom = await _promptCustomValue(label, current);
          // Пустую строку трактуем как «снять значение», null — как
          // «оператор отменил ввод», и тогда поле не меняется.
          if (mounted && custom != null) onChanged(custom);
          return;
        }
        onChanged(result);
      },
    );
  }

  /// Часовая зона: выбираем по городу, храним идентификатор Olson.
  ///
  /// В файл для портала сервер пишет ГОРОД: колонка J «Часовая зона по
  /// Olson» ограничена списком `Olson!$C$1:$C$21` — это города, и
  /// «Europe/Moscow» портал отвергает. Храним всё равно идентификатор:
  /// он однозначен, а города в справочнике портала могут переименовать.
  Widget _buildTimezonePicker() {
    final current = _gisTimezoneController.text;
    final match = gisTimezones.where((z) => z.id == current).firstOrNull;
    return _buildActionRow(
      Icons.schedule_rounded,
      AppTheme.systemPurple,
      'Часовая зона',
      match?.city ?? (current.isEmpty ? 'Не указано' : current),
      // Идентификатор Olson показываем подписью: в значение он не
      // влезал, а оператору полезно видеть, что уйдёт в портал.
      subtitle: match?.id,
      isEmpty: current.isEmpty,
      onTap: () async {
        final result = await _pickOne(
          title: 'Часовая зона по Olson',
          current: current,
          options: [
            for (final z in gisTimezones) _Option(z.id, z.city, hint: z.id),
          ],
        );
        if (mounted && result != null) {
          setState(() => _gisTimezoneController.text = result);
        }
      },
    );
  }

  /// Переключатель на три состояния: не указано / Да / Нет.
  ///
  /// Сегментами, а не диалогом: это самый частый ввод в секции ГИС
  /// (культурное наследие, собственность субъекта, муниципальная), и
  /// лишнее окно на каждое поле только мешало.
  Widget _buildTristateRow(
    IconData icon,
    Color iconColor,
    String label,
    bool? value,
    ValueChanged<bool?> onChanged,
  ) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: Row(
        children: [
          IosSquircleIcon(icon: icon, color: iconColor, size: 28),
          const SizedBox(width: 12),
          Expanded(
            child: Text(label,
                style: TextStyle(color: scheme.onSurface, fontSize: 15)),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 124,
            child: IosSegmentedControl<String>(
              segments: const {'null': '—', 'yes': 'Да', 'no': 'Нет'},
              selected: value == null ? 'null' : (value ? 'yes' : 'no'),
              onChanged: (picked) =>
                  onChanged(picked == 'null' ? null : picked == 'yes'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSection(List<Widget> children) {
    return IosGlassCard(
      child: Column(children: children),
    );
  }

  Widget _buildNotesField() {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          IosSquircleIcon(
            icon: Icons.notes_rounded,
            color: AppTheme.orange(context),
            size: 28,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: TextFormField(
              key: const ValueKey('house-note'),
              controller: _notesController,
              enabled: !_isSaving,
              minLines: 2,
              maxLines: 5,
              keyboardType: TextInputType.multiline,
              textInputAction: TextInputAction.newline,
              textCapitalization: TextCapitalization.sentences,
              style: TextStyle(fontSize: 15, height: 1.35, color: cs.onSurface),
              decoration: InputDecoration(
                filled: false,
                isDense: true,
                contentPadding: const EdgeInsets.only(top: 8),
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                labelText: 'Примечание',
                labelStyle: TextStyle(fontSize: 19, color: cs.onSurface),
                floatingLabelBehavior: FloatingLabelBehavior.always,
                hintText: 'Добавьте примечание к дому',
                hintStyle: TextStyle(fontSize: 14, color: cs.onSurfaceVariant),
              ),
            ),
          ),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: _notesController,
            builder: (context, value, _) => value.text.isEmpty
                ? const SizedBox(width: 40)
                : IconButton(
                    tooltip: 'Очистить примечание',
                    icon: const Icon(Icons.cancel_rounded, size: 19),
                    color: cs.onSurfaceVariant,
                    onPressed: _isSaving ? null : _notesController.clear,
                  ),
          ),
        ],
      ),
    );
  }

  /// Строка ввода карточки дома.
  ///
  /// `inputFormatters` и `validator` — не украшение: поля этой карточки
  /// уходят в шаблон ГИС как есть, а портал отклоняет строку целиком и
  /// отвечает кодом без имени поля. Правила — в `utils/gis_validators`,
  /// по «Описание полей шаблона импорта сведений о МКД».
  Widget _buildInputRow(
    IconData icon,
    Color iconColor,
    String label,
    TextEditingController controller, {
    String? hint,
    TextInputType? keyboardType,
    List<TextInputFormatter>? inputFormatters,
    String? Function(String?)? validator,
  }) {
    return _IosFormInputRow(
      icon: icon,
      iconColor: iconColor,
      label: label,
      controller: controller,
      hint: hint,
      keyboardType: keyboardType,
      inputFormatters: inputFormatters,
      validator: validator,
    );
  }

  /// Подъезды и лифты дома — отдельный экран.
  ///
  /// Год и этажность дома передаются, чтобы экран мог предупредить о
  /// годе подъезда меньше года дома (портал отклоняет такую строку,
  /// SRV004047) и подставить этажность новому подъезду.
  Future<void> _openWorks() async {
    final id = widget.initialLocation?.id;
    if (id == null) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => HouseWorksScreen(
        locationId: id,
        houseName: widget.initialLocation?.name ?? 'Дом',
      ),
    ));
  }

  Future<void> _openWorkPlans() async {
    final id = widget.initialLocation?.id;
    if (id == null) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => HouseWorkPlansScreen(
        locationId: id,
        houseName: widget.initialLocation?.name ?? 'Дом',
      ),
    ));
  }

  Future<void> _openWorkReports() async {
    final id = widget.initialLocation?.id;
    if (id == null) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => HouseWorkReportsScreen(
        locationId: id,
        houseName: widget.initialLocation?.name ?? 'Дом',
      ),
    ));
  }

  Future<void> _openStructure() async {
    final id = widget.initialLocation?.id;
    if (id == null) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => HouseStructureScreen(
        locationId: id,
        houseName: widget.initialLocation?.name ?? 'Дом',
        houseFloors: int.tryParse(_floorsController.text.trim()),
        houseYearBuilt: int.tryParse(_yearController.text.trim()),
      ),
    ));
    _reloadGisSummary();
  }

  /// Расширенные сведения ГИС: форма строится по каталогу с сервера.
  Future<void> _openParams(String groupKey, String title) async {
    final id = widget.initialLocation?.id;
    if (id == null) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => GisParamsScreen(
        groupKey: groupKey,
        ownerType: 'house',
        ownerId: id,
        ownerTitle: widget.initialLocation?.name ?? title,
      ),
    ));
    // Счётчики на карточке должны отражать то, что оператор только что
    // заполнил, иначе кажется, что сохранение не сработало.
    _reloadGisSummary();
  }

  /// Перечитать сводку заполненности разделов ГИС.
  void _reloadGisSummary() {
    final id = widget.initialLocation?.id;
    if (id == null || !mounted) return;
    setState(() {
      _gisSummary = ref
          .read(gisDetailsServiceProvider)
          .getHouseSummary(id)
          .then<GisHouseSummary?>((value) => value)
          // Сводка — только подсказка. Если запрос не удался, карточка
          // обязана работать дальше, без счётчиков.
          .catchError((_) => null);
    });
  }

  /// Строка со значением, которое выбирают (не вводят с клавиатуры).
  ///
  /// ВАЖНО ПРО ЦВЕТ: раньше значение рисовалось
  /// `Colors.white.withValues(alpha: 0.5)`. На светлой теме это белый
  /// текст на белой карточке — выбранные «Состояние», «Тип плит»,
  /// «Часовая зона» и ещё десяток полей были не видны вообще. Цвет
  /// обязан идти от темы, поэтому здесь `colorScheme`.
  ///
  /// [isEmpty] — значение не заполнено: показываем его бледным и
  /// курсивом, чтобы «Не указано» нельзя было спутать с настоящим
  /// значением. [isLink] — строка открывает отдельный экран.
  Widget _buildActionRow(
    IconData icon,
    Color iconColor,
    String label,
    String value, {
    VoidCallback? onTap,
    bool isEmpty = false,
    bool isLink = false,
    String? subtitle,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = onTap != null;

    return InkWell(
      onTap: onTap,
      child: Opacity(
        // Недоступная строка (например, до сохранения дома) видна, но
        // явно показывает, что нажать нельзя.
        opacity: enabled ? 1 : 0.45,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          child: Row(
            children: [
              IosSquircleIcon(icon: icon, color: iconColor, size: 28),
              const SizedBox(width: 12),
              Expanded(
                flex: 4,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      label,
                      style: TextStyle(color: scheme.onSurface, fontSize: 15.5),
                    ),
                    if (subtitle != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          subtitle,
                          style: TextStyle(
                            color: scheme.onSurface.withAlpha(130),
                            fontSize: 11,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 3,
                child: Text(
                  value,
                  textAlign: TextAlign.right,
                  // Длинные значения («Капитальный ремонт без отселения»,
                  // названия часовых зон) раньше ломали строку по ширине.
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: isEmpty
                        ? scheme.onSurface.withAlpha(105)
                        : scheme.onSurface,
                    fontSize: 14.5,
                    fontWeight: isEmpty ? FontWeight.normal : FontWeight.w500,
                    fontStyle: isEmpty ? FontStyle.italic : FontStyle.normal,
                  ),
                ),
              ),
              // Стрелка у ВСЕХ нажимаемых строк: раньше она появлялась
              // только у значений «Выбрать»/«Не выбрано», и по
              // заполненной строке не было видно, что её можно открыть.
              if (enabled)
                Padding(
                  padding: const EdgeInsets.only(left: 2),
                  child: Icon(
                    isLink ? Icons.chevron_right_rounded : Icons.unfold_more_rounded,
                    size: 18,
                    color: scheme.onSurface.withAlpha(95),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSwitchRow(
    IconData icon,
    Color iconColor,
    String label,
    bool value,
    ValueChanged<bool>? onChanged, {
    String? subtitle,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      child: Row(
        children: [
          IosSquircleIcon(icon: icon, color: iconColor, size: 28),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(color: cs.onSurface, fontSize: 15.5),
                ),
                if (subtitle != null && subtitle.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: TextStyle(
                      color: cs.onSurfaceVariant,
                      fontSize: 12,
                    ),
                  ),
                ],
              ],
            ),
          ),
          Switch.adaptive(
            value: value,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }

  Widget _buildManagerDropdown() {
    return Consumer(
      builder: (context, ref, child) {
        final usersAsync = ref.watch(usersProvider);
        return usersAsync.when(
          data: (users) {
            final managers =
                users.where((u) => u.role == UserRole.manager).toList();
            final labels = <String>{
              for (final u in managers)
                u.formattedDisplayName.split(' • ').first,
            };
            final options = [
              for (final label in labels) _Option(label, label),
            ];
            return _buildActionRow(
              Icons.person_rounded,
              AppTheme.systemIndigo,
              'Начальник участка',
              _selectedSiteManager ?? 'Не выбран',
              isEmpty: _selectedSiteManager == null,
              onTap: () async {
                final result = await _pickOne(
                  title: 'Начальник участка',
                  current: _selectedSiteManager ?? '',
                  emptyLabel: 'Не выбран',
                  options: options,
                );
                if (mounted && result != null) {
                  setState(() =>
                      _selectedSiteManager = result.isEmpty ? null : result);
                }
              },
            );
          },
          loading: () => _buildActionRow(
            Icons.person_rounded,
            AppTheme.systemIndigo,
            'Начальник участка',
            'Загрузка...',
            isEmpty: true,
          ),
          error: (e, s) => const SizedBox.shrink(),
        );
      },
    );
  }

  Widget _buildDivider() {
    return Divider(
      color: AppTheme.glassBorder(context),
      height: 0.75,
      thickness: 0.75,
      indent: 54,
      endIndent: 14,
    );
  }

  Widget _buildDocumentRow(Map<String, dynamic> doc) {
    final cs = Theme.of(context).colorScheme;
    final red = AppTheme.red(context);
    final contentType = (doc['content_type'] ?? '').toString();
    final typeLabel = (doc['document_type_label'] ?? '').toString().trim();
    final sizeLabel = _formatFileSize(doc['file_size']);
    final subtitleParts = <String>[
      if (typeLabel.isNotEmpty) typeLabel,
      if (sizeLabel.isNotEmpty) sizeLabel,
    ];

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        children: [
          IosSquircleIcon(
            icon: _getDocIcon(contentType),
            color: _getDocColor(context, contentType),
            size: 32,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  (doc['title'] ?? doc['filename'] ?? 'Документ').toString(),
                  style: TextStyle(
                    color: cs.onSurface,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (subtitleParts.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitleParts.join(' · '),
                    style: TextStyle(
                      fontSize: 12,
                      color: cs.onSurface.withAlpha(135),
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          IosCircleIconButton(
            icon: Icons.delete_outline_rounded,
            iconColor: red,
            size: 32,
            iconSize: 17,
            tooltip: 'Удалить документ',
            onPressed: () => _confirmAndDeleteDocument(doc),
          ),
        ],
      ),
    );
  }

  IconData _getDocIcon(String contentType) {
    final ct = contentType.toLowerCase();
    if (ct.contains('pdf')) return Icons.picture_as_pdf_rounded;
    if (ct.contains('image')) return Icons.image_rounded;
    if (ct.contains('word') || ct.contains('doc')) {
      return Icons.description_rounded;
    }
    if (ct.contains('excel') || ct.contains('sheet')) {
      return Icons.table_chart_rounded;
    }
    return Icons.insert_drive_file_rounded;
  }

  Color _getDocColor(BuildContext context, String contentType) {
    final ct = contentType.toLowerCase();
    if (ct.contains('pdf')) return AppTheme.red(context);
    if (ct.contains('image')) return AppTheme.systemPurple;
    if (ct.contains('word') || ct.contains('doc')) {
      return AppTheme.accent(context);
    }
    if (ct.contains('excel') || ct.contains('sheet')) {
      return AppTheme.green(context);
    }
    return AppTheme.systemIndigo;
  }

  String _formatFileSize(dynamic bytes) {
    if (bytes == null) return '';
    final b = bytes is int ? bytes : int.tryParse(bytes.toString()) ?? 0;
    if (b < 1024) return '$b Б';
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(1)} КБ';
    return '${(b / (1024 * 1024)).toStringAsFixed(1)} МБ';
  }
}

/// Строка текстового ввода в стиле iOS 27.2.1 Liquid Glass:
/// тап по любому месту строки фокусирует поле, в фокусе подсвечивается
/// стеклянная пилюля ввода с тонким акцентным контуром, а placeholder
/// чётко контрастирует с заполненным значением.
class _IosFormInputRow extends StatefulWidget {
  final IconData icon;
  final Color iconColor;
  final String label;
  final TextEditingController controller;
  final String? hint;
  final TextInputType? keyboardType;
  final List<TextInputFormatter>? inputFormatters;
  final String? Function(String?)? validator;

  const _IosFormInputRow({
    required this.icon,
    required this.iconColor,
    required this.label,
    required this.controller,
    this.hint,
    this.keyboardType,
    this.inputFormatters,
    this.validator,
  });

  @override
  State<_IosFormInputRow> createState() => _IosFormInputRowState();
}

class _IosFormInputRowState extends State<_IosFormInputRow> {
  late final FocusNode _focusNode;
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _focusNode = FocusNode()..addListener(_handleFocusChange);
  }

  void _handleFocusChange() {
    if (_focused != _focusNode.hasFocus) {
      setState(() => _focused = _focusNode.hasFocus);
    }
  }

  @override
  void dispose() {
    _focusNode.removeListener(_handleFocusChange);
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: _focusNode.requestFocus,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          color: _focused
              ? accent.withAlpha(isDark ? 18 : 10)
              : Colors.transparent,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          child: Row(
            children: [
              IosSquircleIcon(
                icon: widget.icon,
                color: widget.iconColor,
                size: 28,
              ),
              const SizedBox(width: 12),
              Expanded(
                flex: 4,
                child: Text(
                  widget.label,
                  style: TextStyle(
                    color: _focused ? accent : cs.onSurface,
                    fontSize: 15,
                    fontWeight: _focused ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 3,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  curve: Curves.easeOutCubic,
                  padding: const EdgeInsets.symmetric(
                      horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: _focused
                        ? AppTheme.subtleFill(context)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: _focused
                          ? accent.withAlpha(isDark ? 175 : 155)
                          : Colors.transparent,
                      width: 1.2,
                    ),
                  ),
                  child: TextFormField(
                    focusNode: _focusNode,
                    controller: widget.controller,
                    keyboardType: widget.keyboardType,
                    inputFormatters: widget.inputFormatters,
                    validator: widget.validator,
                    // Ошибку показываем сразу при вводе: иначе «1,23456» в
                    // площади или семизначный ОКТМО всплывут только отказом
                    // портала после загрузки файла.
                    autovalidateMode: widget.validator == null
                        ? AutovalidateMode.disabled
                        : AutovalidateMode.onUserInteraction,
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      color: cs.onSurface,
                      fontSize: 15.5,
                      fontWeight: FontWeight.w600,
                    ),
                    decoration: InputDecoration(
                      filled: false,
                      hintText: widget.hint,
                      hintStyle: TextStyle(
                        color: cs.onSurface.withAlpha(72),
                        fontSize: 15,
                        fontWeight: FontWeight.w400,
                      ),
                      isDense: true,
                      contentPadding: EdgeInsets.zero,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      errorBorder: InputBorder.none,
                      focusedErrorBorder: InputBorder.none,
                      errorStyle: TextStyle(
                        fontSize: 10.5,
                        height: 1.15,
                        color: AppTheme.red(context),
                      ),
                      errorMaxLines: 2,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Вариант выбора: что уйдёт в базу (`value`) и что видит оператор.
class _Option {
  final String value;
  final String label;

  /// Пояснение под названием — например идентификатор Olson.
  final String? hint;

  const _Option(this.value, this.label, {this.hint});
}

class _SectionHeader extends StatelessWidget {
  final String title;

  /// Сколько полей секции заполнено — показывается справа.
  /// Нужно для секции ГИС: полей там много, и без счётчика непонятно,
  /// что ещё не заполнено перед выгрузкой в портал.
  final int? filled;
  final int? total;

  /// Произвольный правый элемент в заголовке секции (счётчик, кнопка и т.д.).
  final Widget? trailing;

  const _SectionHeader(
    this.title, {
    this.filled,
    this.total,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final showCounter = filled != null && total != null && total! > 0;
    final complete = showCounter && filled == total;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title.toUpperCase(),
              style: TextStyle(
                color: scheme.onSurface.withAlpha(140),
                fontSize: 11,
                fontWeight: FontWeight.bold,
                letterSpacing: 0.5,
              ),
            ),
          ),
          if (showCounter)
            IosStatusPill(
              label: 'заполнено $filled из $total',
              color: complete
                  ? AppTheme.green(context)
                  : scheme.onSurface.withAlpha(140),
              icon: complete ? Icons.check_rounded : null,
            )
          else
            ?trailing,
        ],
      ),
    );
  }
}
