import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/location_models.dart';
import '../models/permission_key.dart';
import '../models/gis_details_models.dart';
import '../providers/connectivity_provider.dart';
import '../providers/offline_edit_permission.dart';
import '../repositories/offline_accounts.dart';
import '../services/gis_details_service.dart';
import '../services/location_service.dart';
import 'account_details_screen.dart';
import '../services/permission_service.dart';
import '../services/realtime_event_bus.dart';
import '../utils/app_theme.dart';
import '../utils/gis_dictionaries.dart';
import '../utils/gis_validators.dart';
import '../utils/offline_write.dart';
import '../utils/realtime_screen_mixin.dart';
import '../widgets/ios_ui.dart';
import '../widgets/live_conflict_guard.dart';
import '../widgets/property_note.dart';
import '../utils/gis_registry.dart';

/// Правка полей ГИС ЖКХ у лицевого счёта.
///
/// Отдельный экран, а не часть общей карточки: поля нужны только перед
/// выгрузкой в портал, а лицевые счета в приложении приходят из импорта
/// XLS и обычно не редактируются вручную.
class AccountGisScreen extends ConsumerStatefulWidget {
  final AccountResponse account;

  const AccountGisScreen({super.key, required this.account});

  @override
  ConsumerState<AccountGisScreen> createState() => _AccountGisScreenState();
}

class _AccountGisScreenState extends ConsumerState<AccountGisScreen>
    with RealtimeScreenMixin<AccountGisScreen> {
  final _formKey = GlobalKey<FormState>();
  late final LiveConflictController _conflictCtrl;
  Map<String, dynamic> _baselineValues = const {};

  late final TextEditingController _jku;
  late final TextEditingController _els;
  late final TextEditingController _accountType;
  late final TextEditingController _lastName;
  late final TextEditingController _firstName;
  late final TextEditingController _middleName;
  late final TextEditingController _snils;
  /// Вид документа — ЗНАЧЕНИЕ СПРАВОЧНИКА, не свободный текст.
  ///
  /// Было обычное поле ввода: портал сверяет вид документа со своим
  /// списком дословно, и «Паспорт РФ» вместо «Паспорт гражданина
  /// Российской Федерации» он не принимает. Выбрать из списка было
  /// нельзя вовсе.
  String? _docType;
  late final TextEditingController _docNumber;
  late final TextEditingController _docSeries;
  late final TextEditingController _docDate;
  late final TextEditingController _ogrn;
  late final TextEditingController _nza;
  late final TextEditingController _kpp;
  late final TextEditingController _area;
  late final TextEditingController _livingArea;
  late final TextEditingController _heatedArea;
  late final TextEditingController _residents;
  late final TextEditingController _premisesType;
  late final TextEditingController _premisesNumber;
  late final TextEditingController _roomNumber;
  late final TextEditingController _paymentShare;
  // Листы «Жилые/Нежилые помещения» шаблона МКД.
  late final TextEditingController _entranceNumber;
  String? _premisesCharacteristic;
  bool? _commonProperty;
  bool? _confirmed;
  // Лист «Доп критерии поиска в ЕГРП» шаблона МКД.
  late final TextEditingController _egrpConditional;
  late final TextEditingController _egrpRegNumber;
  late final TextEditingController _egrpRegDate;

  bool? _isTenant;
  bool? _isSplit;
  bool _saving = false;

  /// Подъезды дома: номер подъезда ВЫБИРАЕТСЯ из заведённых, а не
  /// вписывается цифрами — портал связывает помещение с листом
  /// «Подъезды» дословно по номеру.
  List<String> _houseEntrances = const [];

  @override
  void initState() {
    super.initState();
    final a = widget.account;
    _jku = TextEditingController(text: a.jkuIdentifier ?? '');
    _els = TextEditingController(text: a.gisEls ?? '');
    _accountType = TextEditingController(text: a.gisAccountType ?? '');
    // ФИО: если разобранных полей ГИС нет, предзаполняем из общего fio —
    // оператору останется проверить разбивку, а не вводить заново.
    final parts = (a.fio ?? '').trim().split(RegExp(r'\s+'));
    _lastName = TextEditingController(
        text: a.gisLastName ?? (parts.isNotEmpty ? parts[0] : ''));
    _firstName = TextEditingController(
        text: a.gisFirstName ?? (parts.length > 1 ? parts[1] : ''));
    _middleName = TextEditingController(
        text: a.gisMiddleName ?? (parts.length > 2 ? parts.sublist(2).join(' ') : ''));
    _snils = TextEditingController(text: a.gisSnils ?? '');
    _docType =
        gisDocumentTypes.contains(a.gisDocType) ? a.gisDocType : null;
    _docNumber = TextEditingController(text: a.gisDocNumber ?? '');
    _docSeries = TextEditingController(text: a.gisDocSeries ?? '');
    _docDate = TextEditingController(text: _asDisplayDate(a.gisDocDate));
    _ogrn = TextEditingController(text: a.gisOgrn ?? '');
    _nza = TextEditingController(text: a.gisNza ?? '');
    _kpp = TextEditingController(text: a.gisKpp ?? '');
    _area = TextEditingController(text: a.area?.toString() ?? '');
    _livingArea = TextEditingController(text: a.livingArea?.toString() ?? '');
    _heatedArea = TextEditingController(text: a.heatedArea?.toString() ?? '');
    _residents = TextEditingController(text: a.residentsCount?.toString() ?? '');
    _premisesType = TextEditingController(text: a.gisPremisesType ?? '');
    _premisesNumber = TextEditingController(text: a.gisPremisesNumber ?? '');
    _roomNumber = TextEditingController(text: a.gisRoomNumber ?? '');
    _paymentShare = TextEditingController(text: a.gisPaymentShare?.toString() ?? '');
    _entranceNumber = TextEditingController(text: a.gisEntranceNumber ?? '');
    _premisesCharacteristic =
        gisPremisesCharacteristics.contains(a.gisPremisesCharacteristic)
            ? a.gisPremisesCharacteristic
            : null;
    _commonProperty = a.gisCommonProperty;
    _confirmed = a.gisConfirmed;
    _egrpConditional =
        TextEditingController(text: a.gisEgrpConditionalNumber ?? '');
    _egrpRegNumber =
        TextEditingController(text: a.gisEgrpRegistrationNumber ?? '');
    _egrpRegDate =
        TextEditingController(text: _asDisplayDate(a.gisEgrpRegistrationDate));
    _isTenant = gisTenantAllowed(a.gisAccountType) ? a.gisIsTenant : null;
    _isSplit = a.gisIsSplit;
    _baselineValues = _readCurrentValuesRaw();
    _conflictCtrl = LiveConflictController(
      entityType: 'account',
      entityId: a.id,
      initialVersion: a.updatedAt,
      readCurrentValues: _readCurrentAndSyncDirty,
      onSilentPatchCleanField: _applySilentPatchField,
      onAcceptServerData: _applyFullServerData,
    )..attach(ref.read(realtimeEventBusProvider), ref: ref, initialValues: _baselineValues);
    _loadEntrances();
    if (a.locationId != null) {
      subscribeRealtime(
        {'gis_entrance'},
        readsFromServer: true,
        onEvents: (_) => _loadEntrances(),
        where: (e) =>
            e.action == RealtimeAction.reload ||
            e.locationId == a.locationId ||
            e.parentId == a.locationId,
      );
    }
  }

  Map<String, dynamic> _readCurrentValuesRaw() => {
        'jku_identifier': _t(_jku),
        'gis_els': _t(_els),
        'gis_account_type': _t(_accountType),
        'gis_is_tenant': _isTenant,
        'gis_is_split': _isSplit,
        'gis_last_name': _t(_lastName),
        'gis_first_name': _t(_firstName),
        'gis_middle_name': _t(_middleName),
        'gis_snils': _t(_snils),
        'gis_doc_type': _docType,
        'gis_doc_number': _t(_docNumber),
        'gis_doc_series': _t(_docSeries),
        'gis_doc_date': _isoDate(_docDate),
        'gis_ogrn': _t(_ogrn),
        'gis_nza': _t(_nza),
        'gis_kpp': _t(_kpp),
        'area': _d(_area),
        'living_area': _d(_livingArea),
        'heated_area': _d(_heatedArea),
        'residents_count': int.tryParse(_residents.text.trim()),
        'gis_premises_type': _t(_premisesType),
        'gis_premises_number': _t(_premisesNumber),
        'gis_room_number': _t(_roomNumber),
        'gis_payment_share': _d(_paymentShare),
        'gis_premises_characteristic': _premisesCharacteristic,
        'gis_entrance_number': _t(_entranceNumber),
        'gis_common_property': _commonProperty,
        'gis_confirmed': _confirmed,
        'gis_egrp_conditional_number': _t(_egrpConditional),
        'gis_egrp_registration_number': _t(_egrpRegNumber),
        'gis_egrp_registration_date': _isoDate(_egrpRegDate),
      };

  static bool _valsEq(dynamic a, dynamic b) {
    if (a == b) return true;
    if (a == null || b == null) return false;
    return a.toString().trim() == b.toString().trim();
  }

  Map<String, dynamic> _readCurrentAndSyncDirty() {
    final current = _readCurrentValuesRaw();
    for (final entry in current.entries) {
      if (!_valsEq(entry.value, _baselineValues[entry.key])) {
        _conflictCtrl.markDirty(entry.key);
      }
    }
    return current;
  }

  void _applySilentPatchField(String key, dynamic val) {
    if (!mounted) return;
    void setText(TextEditingController c, dynamic v) {
      c.text = v == null ? '' : v.toString();
    }

    setState(() {
      switch (key) {
        case 'jku_identifier':
          setText(_jku, val);
          break;
        case 'gis_els':
          setText(_els, val);
          break;
        case 'gis_account_type':
          setText(_accountType, val);
          break;
        case 'gis_is_tenant':
          _isTenant = val is bool ? val : null;
          break;
        case 'gis_is_split':
          _isSplit = val is bool ? val : null;
          break;
        case 'gis_last_name':
          setText(_lastName, val);
          break;
        case 'gis_first_name':
          setText(_firstName, val);
          break;
        case 'gis_middle_name':
          setText(_middleName, val);
          break;
        case 'gis_snils':
          setText(_snils, val);
          break;
        case 'gis_doc_type':
          final s = val?.toString();
          _docType = (s != null && gisDocumentTypes.contains(s)) ? s : null;
          break;
        case 'gis_doc_number':
          setText(_docNumber, val);
          break;
        case 'gis_doc_date':
          setText(_docDate, _asDisplayDate(val?.toString()));
          break;
        case 'gis_egrp_registration_date':
          setText(_egrpRegDate, _asDisplayDate(val?.toString()));
          break;
        case 'gis_doc_series':
          setText(_docSeries, val);
          break;
        case 'gis_ogrn':
          setText(_ogrn, val);
          break;
        case 'gis_nza':
          setText(_nza, val);
          break;
        case 'gis_kpp':
          setText(_kpp, val);
          break;
        case 'area':
          setText(_area, val);
          break;
        case 'living_area':
          setText(_livingArea, val);
          break;
        case 'heated_area':
          setText(_heatedArea, val);
          break;
        case 'residents_count':
          setText(_residents, val);
          break;
        case 'gis_premises_type':
          setText(_premisesType, val);
          break;
        case 'gis_premises_number':
          setText(_premisesNumber, val);
          break;
        case 'gis_room_number':
          setText(_roomNumber, val);
          break;
        case 'gis_payment_share':
          setText(_paymentShare, val);
          break;
        case 'gis_premises_characteristic':
          final s = val?.toString();
          _premisesCharacteristic =
              (s != null && gisPremisesCharacteristics.contains(s)) ? s : null;
          break;
        case 'gis_entrance_number':
          setText(_entranceNumber, val);
          break;
        case 'gis_common_property':
          _commonProperty = val is bool ? val : null;
          break;
        case 'gis_confirmed':
          _confirmed = val is bool ? val : null;
          break;
        case 'gis_egrp_conditional_number':
          setText(_egrpConditional, val);
          break;
        case 'gis_egrp_registration_number':
          setText(_egrpRegNumber, val);
          break;
      }
      _baselineValues[key] = _readCurrentValuesRaw()[key];
    });
  }

  void _applyFullServerData(Map<String, dynamic> data) {
    for (final entry in data.entries) {
      _applySilentPatchField(entry.key, entry.value);
    }
    _baselineValues = _readCurrentValuesRaw();
  }

  /// Ошибку глушим: без списка поле остаётся обычным вводом.
  Future<void> _loadEntrances() async {
    final locationId = widget.account.locationId;
    if (locationId == null) return;
    try {
      final items =
          await ref.read(gisDetailsServiceProvider).getEntrances(locationId);
      if (!mounted) return;
      setState(() => _houseEntrances = items
          .map((Entrance e) => e.number.trim())
          .where((n) => n.isNotEmpty)
          .toList());
    } catch (_) {
      // выбора не будет
    }
  }

  @override
  void dispose() {
    _conflictCtrl.dispose();
    for (final c in [
      _jku, _els, _accountType, _lastName, _firstName, _middleName, _snils,
      _docNumber, _docSeries, _docDate, _ogrn, _nza, _kpp,
      _area, _livingArea, _heatedArea, _residents,
      _premisesType, _premisesNumber, _roomNumber, _paymentShare,
      _entranceNumber,
      _egrpConditional, _egrpRegNumber, _egrpRegDate,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  /// Дата с сервера («ГГГГ-ММ-ДД») — в вид для оператора.
  static String _asDisplayDate(String? raw) {
    final parsed = parseGisDate(raw);
    return parsed == null ? (raw ?? '') : formatGisDate(parsed);
  }

  /// Дата из поля — в вид, который принимает схема API (ISO).
  ///
  /// Показываем ДД.ММ.ГГГГ (так её ждёт портал и так её читает
  /// оператор), а в запрос уходит «ГГГГ-ММ-ДД»: раньше подсказка у
  /// поля обещала «31.12.2020», и сохранение падало с 422 — схема
  /// принимает только ISO.
  String? _isoDate(TextEditingController c) {
    final parsed = parseGisDate(c.text);
    if (parsed == null) return null;
    return '${parsed.year.toString().padLeft(4, '0')}-'
        '${parsed.month.toString().padLeft(2, '0')}-'
        '${parsed.day.toString().padLeft(2, '0')}';
  }

  /// Заполнено ли хоть что-то из группы «документ».
  ///
  /// По этому признаку раскрываются серия, номер и дата: у счёта,
  /// загруженного шаблоном, вид документа может отсутствовать, а номер
  /// с серией быть — такие поля прятать нельзя.
  bool get _docFilled =>
      _docType != null ||
      _docSeries.text.trim().isNotEmpty ||
      _docNumber.text.trim().isNotEmpty ||
      _docDate.text.trim().isNotEmpty;

  /// Серия и номер: портал принимает их только вместе с видом.
  String? _docPartValidator(String? value) {
    if ((value ?? '').trim().isNotEmpty) return null;
    if (!_docFilled) return null;
    return 'Заполняется вместе с видом документа';
  }

  /// Дата документа обязательна, если заполнено хоть одно поле группы.
  String? _docDateValidator() {
    final text = _docDate.text.trim();
    if (text.isEmpty) {
      return _docFilled ? 'Обязательна, если заполнен документ' : null;
    }
    return gisDateError(text);
  }

  /// Поле даты: только календарь, без ручного ввода.
  ///
  /// Портал принимает дату единственным форматом, а набранная руками
  /// «4.5.2011» или «31.02.2024» уходила как есть.
  Widget _dateField(
    TextEditingController controller,
    String label, {
    String? Function(String?)? validator,
  }) {
    final parsed = parseGisDate(controller.text);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextFormField(
        controller: controller,
        readOnly: true,
        autovalidateMode: AutovalidateMode.onUserInteraction,
        validator: validator ?? (v) => gisDateError(v),
        onTap: () async {
          final picked = await showDatePicker(
            context: context,
            initialDate: parsed ?? DateTime.now(),
            firstDate: DateTime(gisYearMin),
            lastDate: DateTime(gisYearMax, 12, 31),
            locale: const Locale('ru'),
          );
          if (picked == null) return;
          setState(() => controller.text = formatGisDate(picked));
        },
        decoration: InputDecoration(
          labelText: label,
          hintText: 'ДД.ММ.ГГГГ',
          isDense: true,
          suffixIcon: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (controller.text.trim().isNotEmpty)
                IconButton(
                  tooltip: 'Очистить',
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: () => setState(controller.clear),
                ),
              const Padding(
                padding: EdgeInsets.only(right: 8),
                child: Icon(Icons.calendar_today, size: 18),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Подъезды дома плюс уже сохранённый номер, которого в списке нет:
  /// иначе значение счёта пропало бы из поля.
  List<String> get _entranceOptions {
    if (_houseEntrances.isEmpty) return const [];
    final current = _entranceNumber.text.trim();
    if (current.isEmpty || _houseEntrances.contains(current)) {
      return _houseEntrances;
    }
    return [..._houseEntrances, current];
  }

  String? _t(TextEditingController c) =>
      c.text.trim().isEmpty ? null : c.text.trim();

  double? _d(TextEditingController c) =>
      c.text.trim().isEmpty ? null : double.tryParse(c.text.trim().replaceAll(',', '.'));

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _saving = true);
    try {
      final values = _readCurrentValuesRaw();
      final update = AccountUpdate(
        clearedFields: {
          for (final field in values.keys)
            if (values[field] == null && _baselineValues[field] != null) field,
        },
        jkuIdentifier: _t(_jku) == _baselineValues['jku_identifier']
            ? null : _t(_jku)?.toUpperCase(),
        gisEls: _t(_els),
        gisAccountType: _t(_accountType),
        gisIsTenant: _isTenant,
        gisIsSplit: _isSplit,
        gisLastName: _t(_lastName),
        gisFirstName: _t(_firstName),
        gisMiddleName: _t(_middleName),
        gisSnils: _t(_snils),
        gisDocType: _docType,
        gisDocNumber: _t(_docNumber),
        gisDocSeries: _t(_docSeries),
        gisDocDate: _isoDate(_docDate),
        gisOgrn: _t(_ogrn),
        gisNza: _t(_nza),
        gisKpp: _t(_kpp),
        area: _d(_area),
        livingArea: _d(_livingArea),
        heatedArea: _d(_heatedArea),
        residentsCount: _residents.text.trim().isEmpty
            ? null
            : int.tryParse(_residents.text.trim()),
        gisPremisesType: _t(_premisesType),
        gisPremisesNumber: _t(_premisesNumber),
        gisRoomNumber: _t(_roomNumber),
        gisPaymentShare: _d(_paymentShare),
        gisPremisesCharacteristic: _premisesCharacteristic,
        gisEntranceNumber: _t(_entranceNumber),
        gisCommonProperty: _commonProperty,
        gisConfirmed: _confirmed,
        gisEgrpConditionalNumber: _t(_egrpConditional),
        gisEgrpRegistrationNumber: _t(_egrpRegNumber),
        gisEgrpRegistrationDate: _isoDate(_egrpRegDate),
      );

      final outcome = await offlineAwareWrite(
        preferQueue: true,
        isOffline: ref.read(isOfflineProvider),
        canEditOffline: ref.read(canEditOfflineProvider),
        online: () => ref.read(locationServiceProvider).updateAccount(
              widget.account.id,
              update,
              ifUnmodifiedSince: _conflictCtrl.baseVersion,
            ),
        offline: () => ref.read(offlineAccountsProvider).update(widget.account.id, update),
      );

      if (mounted) {
        Navigator.pop(context, true);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              outcome == WriteOutcome.queued
                  ? 'Данные ГИС сохранены. $offlineSavedMessage'
                  : 'Данные ГИС сохранены',
            ),
            backgroundColor: outcome == WriteOutcome.queued
                ? AppTheme.orange(context)
                : AppTheme.successGreen,
          ),
        );
      }
    } catch (e) {
      if (_conflictCtrl.handleHttpConflict(e)) {
        return;
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(_errorText(e)), backgroundColor: AppTheme.errorRed),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String _errorText(Object e) {
    if (e is OfflineWriteNotPermitted) return offlineNotPermittedMessage;
    if (e is DioException) {
      final data = e.response?.data;
      final detail = data is Map ? data['detail']?.toString() : null;
      if (detail != null && detail.startsWith('permission_denied')) {
        return 'Нет прав на изменение лицевых счетов';
      }
      return detail ?? e.message ?? 'Ошибка сети';
    }
    return e.toString();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final canEdit =
        ref.watch(permissionStateProvider).hasPermission(PermissionKey.accountUpdate);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Данные ГИС ЖКХ'),
        actions: [
          if (_saving)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 20),
              child: Center(
                child: SizedBox(
                    width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
              ),
            )
          else if (canEdit)
            ListenableBuilder(
              listenable: _conflictCtrl,
              builder: (context, _) => TextButton(
                onPressed: _conflictCtrl.canSave ? _save : null,
                child: const Text('Сохранить'),
              ),
            ),
        ],
      ),
      body: Form(
        key: _formKey,
        child: Center(
          child: IosAdaptiveBody(
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                LiveConflictBanner(
                  controller: _conflictCtrl,
                  entityLabel: 'Лицевой счёт',
                  onCloseDeleted: () => Navigator.of(context).pop(),
                ),
                IosGlassCard(
                  tintColor: AppTheme.accent(context),
                  padding: const EdgeInsets.all(14),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      IosSquircleIcon(
                        icon: Icons.account_balance_rounded,
                        color: AppTheme.accent(context),
                        size: 38,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(widget.account.premiseTitle ?? 'ЛС ${widget.account.accountNumber}',
                                style: const TextStyle(
                                    fontSize: 15, fontWeight: FontWeight.w700)),
                            if (widget.account.registrySourceLabel case final source?)
                              Text(source, style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                            PropertyNote(widget.account.notes),
                            if (widget.account.fio != null)
                              Text(widget.account.fio!,
                                  style: TextStyle(
                                      fontSize: 12.5, color: cs.onSurface.withAlpha(165))),
                            if (widget.account.address != null)
                              Text(widget.account.address!,
                                  style: TextStyle(
                                      fontSize: 12, color: cs.onSurface.withAlpha(135))),
                            if (widget.account.gisStatus != null) ...[
                              const SizedBox(height: 8),
                              IosStatusPill(
                                label: 'Статус в ГИС: ${widget.account.gisStatus}',
                                color: AppTheme.accent(context),
                                showDot: true,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),

            _header('Идентификаторы'),
            _field(_jku, 'Идентификатор ЖКУ', validator: (v) => _t(_jku) == _baselineValues['jku_identifier']
                ? null : gisJkuError(v), hint: '80РС558347-01'),
            _field(_els, 'Единый лицевой счет (ЕЛС)', hint: '1234567890'),
            _dropdown(
              'Тип лицевого счета',
              gisAccountTypes.contains(_t(_accountType)) ? _t(_accountType) : null,
              gisAccountTypes,
              (value) => setState(() {
                _accountType.text = value ?? '';
                if (!gisTenantAllowed(value)) _isTenant = null;
              }),
              emptyHint: 'по умолчанию — ЛС УО',
              validator: (_) => _t(_accountType) != null &&
                      !gisAccountTypes.contains(_t(_accountType))
                  ? 'Выберите тип счёта из списка' : null,
            ),
            if (gisTenantAllowed(_t(_accountType)))
              _tristate('Является нанимателем', _isTenant,
                  (v) => setState(() => _isTenant = v)),
            _tristate('ЛС на помещение разделены', _isSplit,
                (v) => setState(() => _isSplit = v)),

            const SizedBox(height: 12),
            _header('Потребитель'),
            _field(_lastName, 'Фамилия'),
            _field(_firstName, 'Имя'),
            _field(_middleName, 'Отчество'),
            _field(_snils, 'СНИЛС', hint: '123-456-789 00'),

            const SizedBox(height: 12),
            _header('Документ, удостоверяющий личность'),
            // ТРИ ПОЛЯ ЗАПОЛНЯЮТСЯ ТОЛЬКО ВМЕСТЕ.
            //
            // По описанию шаблона ЛС вид, номер и серия «заполняются,
            // если указаны» два других, а дата обязательна, когда
            // заполнено хотя бы одно из трёх. Серия нужна при ЛЮБОМ
            // виде документа — от вида она не зависит. Поэтому серия,
            // номер и дата раскрываются после выбора вида, а
            // незаполненное требуется проверкой формы.
            _dropdown(
              'Вид документа',
              _docType,
              gisDocumentTypes,
              (v) => setState(() => _docType = v),
              emptyHint: 'не указан',
              validator: (_) => _docFilled && _docType == null
                  ? 'Выберите вид документа' : null,
            ),
            if (_docFilled) ...[
              _field(_docSeries, 'Серия', hint: 'до 45 символов',
                  maxLength: 45, validator: _docPartValidator),
              _field(_docNumber, 'Номер', hint: 'до 45 символов',
                  maxLength: 45, validator: _docPartValidator),
              _dateField(_docDate, 'Дата выдачи',
                  validator: (_) => _docDateValidator()),
            ] else
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  'Выберите вид документа — появятся серия, номер и дата '
                  'выдачи. Портал принимает их только все вместе.',
                  style: TextStyle(
                      fontSize: 11.5, color: cs.onSurface.withAlpha(150)),
                ),
              ),

            const SizedBox(height: 12),
            _header('Для юридических лиц'),
            _field(_ogrn, 'ОГРН/ОГРНИП'),
            _field(_nza, 'НЗА (для ФПИЮЛ)'),
            _field(_kpp, 'КПП (для ОП)'),

            const SizedBox(height: 12),
            _header('Площади и проживающие'),
            _field(_area, 'Общая площадь, кв. м', number: true,
                validator: (v) => gisAccountAreaError(v, _t(_accountType))),
            _field(_livingArea, 'Жилая площадь, кв. м', number: true),
            _field(_heatedArea, 'Отапливаемая площадь, кв. м', number: true),
            _field(_residents, 'Количество проживающих', number: true),

            const SizedBox(height: 12),
            _header('Помещение'),
            // Список, а не свободный ввод: по этому полю помещение
            // попадает на лист «Жилые» или «Нежилые помещения» шаблона
            // МКД, и портал сверяет значение посимвольно. Опечатка
            // «Жилое» вместо «Жилое помещение» выкидывала помещение из
            // обоих листов.
            _dropdown(
              'Тип помещения/блок',
              gisPremisesTypes.contains(_premisesType.text.trim())
                  ? _premisesType.text.trim()
                  : null,
              gisPremisesTypes,
              (v) => setState(() => _premisesType.text = v ?? ''),
              emptyHint: 'по умолчанию — жилое',
            ),
            _field(_premisesNumber, 'Номер помещения/блока', hint: '1'),
            _field(_roomNumber, 'Номер комнаты'),
            _field(_paymentShare, 'Доля внесения платы, %',
                hint: '100', number: true, validator: gisShareError),
            // Пусто = сервер выведет характеристику сам при выгрузке.
            // Портал требует её при подтверждении сведений поставщиком.
            _dropdown(
              'Характеристика помещения',
              _premisesCharacteristic,
              gisPremisesCharacteristics,
              (v) => setState(() => _premisesCharacteristic = v),
              emptyHint: 'определяется автоматически',
            ),
            if (_entranceOptions.isNotEmpty)
              _dropdown(
                'Номер подъезда',
                _entranceOptions.contains(_entranceNumber.text.trim())
                    ? _entranceNumber.text.trim()
                    : null,
                _entranceOptions,
                (v) => setState(() => _entranceNumber.text = v ?? ''),
                emptyHint: 'пусто — отдельный вход',
              )
            else
              _field(_entranceNumber, 'Номер подъезда',
                  hint: 'подъезды дома не заведены'),
            _tristate('Сведения подтверждены поставщиком', _confirmed,
                (v) => setState(() => _confirmed = v)),
            _tristate('Нежилое: общее имущество МКД', _commonProperty,
                (v) => setState(() => _commonProperty = v)),

            const SizedBox(height: 12),
            _header('Привязка к ЕГРП'),
            // Заполняется, когда привязать помещение по кадастровому
            // номеру не удалось — лист «Доп критерии поиска в ЕГРП».
            _field(_egrpConditional, 'Условный номер ЕГРП'),
            _field(_egrpRegNumber, 'Номер гос. регистрации права',
                validator: (_) => gisEgrpError(_egrpConditional.text,
                    _egrpRegNumber.text, _egrpRegDate.text)),
            _dateField(_egrpRegDate, 'Дата гос. регистрации права'),

            const SizedBox(height: 12),
            _header('Комнаты и основания'),
            // Отдельный экран: комнат и договоров у счёта может быть
            // несколько, в поля карточки они не укладываются.
            IosGlassCard(
              child: IosNavTile(
                icon: Icons.meeting_room_rounded,
                iconColor: Colors.teal,
                title: 'Комнаты, основания, параметры',
                subtitle: 'листы «Комнаты», «Основания», «Информация о помещениях»',
                onTap: () => Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => AccountDetailsScreen(
                    accountId: widget.account.id,
                    accountTitle: widget.account.premiseTitle ?? 'ЛС ${widget.account.accountNumber}',
                    premisesType: _premisesType.text.trim().isEmpty
                        ? null
                        : _premisesType.text.trim(),
                  ),
                )),
              ),
            ),

            const SizedBox(height: 24),
            if (canEdit)
              SizedBox(
                height: 50,
                child: FilledButton.icon(
                  onPressed: _saving ? null : _save,
                  icon: const Icon(Icons.check_rounded, size: 19),
                  label: const Text('Сохранить'),
                ),
              )
            else
              Text('Нет прав на изменение лицевых счетов',
                  style: TextStyle(fontSize: 12, color: cs.onSurface.withAlpha(150))),
            const SizedBox(height: 16),
          ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _header(String text) => IosSectionHeader(
        text,
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
      );

  Widget _field(
    TextEditingController controller,
    String label, {
    String? hint,
    bool number = false,
    int? maxLength,
    String? Function(String?)? validator,
  }) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TextFormField(
          controller: controller,
          keyboardType: number
              ? const TextInputType.numberWithOptions(decimal: true)
              : TextInputType.text,
          // Длина — ограничение шаблона: номер и серия документа «до 45
          // символов включительно», длиннее портал не принимает.
          maxLength: maxLength,
          autovalidateMode: AutovalidateMode.onUserInteraction,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            labelText: label,
            hintText: hint,
            isDense: true,
            counterText: '',
            errorStyle: const TextStyle(fontSize: 10.5, height: 1.1),
          ),
          validator: validator ??
              (number
                  ? (v) {
                      final s = v?.trim() ?? '';
                      if (s.isEmpty) return null;
                      return double.tryParse(s.replaceAll(',', '.')) == null
                          ? 'Нужно число'
                          : null;
                    }
                  : null),
        ),
      );

  /// Выбор значения из справочника портала. Пустой вариант оставлен:
  /// незаполненное поле сервер либо выведет сам, либо не станет писать
  /// в файл, а выдуманное значение портал отклонит.
  Widget _dropdown(
    String label,
    String? value,
    List<String> options,
    ValueChanged<String?> onChanged, {
    String? emptyHint,
    String? Function(String?)? validator,
  }) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: DropdownButtonFormField<String>(
          initialValue: value,
          validator: validator,
          isExpanded: true,
          decoration: InputDecoration(
            labelText: label,
            helperText: emptyHint,
            isDense: true,
          ),
          items: [
            DropdownMenuItem<String>(
              value: null,
              child: Text(emptyHint == null ? 'Не указано' : '— не указано —'),
            ),
            for (final o in options)
              DropdownMenuItem<String>(value: o, child: Text(o)),
          ],
          onChanged: onChanged,
        ),
      );

  Widget _tristate(String label, bool? value, ValueChanged<bool?> onChanged) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Row(
          children: [
            Expanded(child: Text(label, style: const TextStyle(fontSize: 14))),
            const SizedBox(width: 10),
            SizedBox(
              width: 168,
              child: IosSegmentedControl<String>(
                segments: const {'null': '—', 'yes': 'Да', 'no': 'Нет'},
                selected: value == null ? 'null' : (value ? 'yes' : 'no'),
                onChanged: (v) => onChanged(v == 'null' ? null : v == 'yes'),
              ),
            ),
          ],
        ),
      );
}
