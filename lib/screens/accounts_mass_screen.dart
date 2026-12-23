import 'dart:async';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/import_policy_models.dart';
import '../models/permission_key.dart';
import '../services/accounts_bulk_service.dart';
import '../services/file_export_helper.dart';
import '../services/permission_service.dart';
import '../services/request_trace.dart';
import '../services/tenant_service.dart';
import '../utils/directory_search.dart';
import '../utils/app_theme.dart';
import '../utils/realtime_list_patcher.dart';
import '../utils/realtime_screen_mixin.dart';
import '../utils/gis_dictionaries.dart';
import '../utils/upload_file.dart';
import '../utils/offline_write.dart';
import '../widgets/copyable_reasons.dart';
import '../widgets/field_update_policy_card.dart';
import '../widgets/ios_ui.dart';
import '../widgets/registry_name_field.dart';
import 'import_center/import_center_screen.dart';

/// Откуда брать помещения.
enum _Mode {
  /// Номера 1..N из поля «Квартир» карточки дома.
  byHouses,

  /// Таблица: дом у каждой строки свой, площади и ФИО из файла.
  fromFile,

  /// Полная очистка лицевых счетов выбранных домов.
  clear,
}

/// Массовое создание лицевых счетов по всему жилфонду.
///
/// ЧЕМ ОТЛИЧАЕТСЯ ОТ ЭКРАНА В КАРТОЧКЕ ДОМА
///     Тот работает с одним домом: оператор заходил в каждый по
///     очереди. Здесь дома отмечаются галочками сразу, сгруппированные
///     по котельным, а дома со счетами снимаются автоматически —
///     повторно создавать их не нужно.
///
/// СВЯЗЬ С ВЫГРУЗКОЙ ГИС ЖКХ
///     Созданные счета уезжают в шаблон импорта ЛС, поэтому поля
///     заполняются по его правилам: номер помещения — текстом,
///     идентификатор ЖКУ обязателен (портал сопоставляет записи по
///     нему), доля внесения платы — 100%.
class AccountsMassScreen extends ConsumerStatefulWidget {
  const AccountsMassScreen({super.key});

  @override
  ConsumerState<AccountsMassScreen> createState() =>
      _AccountsMassScreenState();
}

class _AccountsMassScreenState extends ConsumerState<AccountsMassScreen>
    with RealtimeScreenMixin<AccountsMassScreen> {
  final _numberTemplate = TextEditingController(text: '{house}-{apt}');
  // Заполнен по умолчанию: без идентификатора ЖКУ счёт не попадёт
  // в выгрузку ГИС — портал сопоставляет записи именно по нему.
  final _jkuTemplate = TextEditingController();
  final _registryName = TextEditingController();
  final _search = TextEditingController();
  Timer? _searchTimer;
  String _query = '';
  String? _lastQuery;
  List<BulkHouse>? _lastHouses;
  List<BulkHouse> _matches = const [];
  final _shown = <String, int>{};

  void _onSearch(String value) {
    _searchTimer?.cancel();
    void apply() {
      if (!mounted) return;
      setState(() {
        _query = value.trim();
        _shown.clear();
      });
    }
    if (_houses.length > 500 && value.isNotEmpty) {
      _searchTimer = Timer(const Duration(milliseconds: 220), apply);
    } else {
      apply();
    }
  }

  _Mode _mode = _Mode.byHouses;

  /// Заменить ранее загруженные счета домов из файла.
  ///
  /// Выключено по умолчанию: обычная загрузка только добавляет, а
  /// замена удаляет записи — такое не должно включаться само.
  bool _replaceExisting = false;

  /// Гранулярная политика обновления полей существующих счетов (3 состояния на поле).
  ImportUpdatePolicy _updatePolicy =
      ImportPolicySchema.fallback().presetById('safe_fill_empty')!.policy;
  String _premisesType = gisPremisesTypes.first;
  String _accountType = gisAccountTypes.first;

  List<BulkHouse> _houses = const [];
  final Set<int> _selected = {};
  bool _loading = true;
  String? _loadError;

  /// Снимок файла сохраняется до подтверждения. Изменения на диске его не меняют.
  ParsedApartments? _parsed;
  String? _fileName;
  UploadFile? _selectedFile;
  int? _defaultLocationId;

  bool _busy = false;
  final _session = TenantService.sessionGeneration;
  int _request = 0;
  int _revision = 0;
  bool _refreshing = false;
  String? _error;
  BulkResult? _result;

  /// Итог очистки и признак «удалять вместе с историей платежей».
  ClearResult? _clearResult;
  bool _clearForce = false;

  /// Счета в домах адресной базы: на экране этих домов нет, а номера
  /// они занимают. Отсюда «номер уже занят» при пустых домах котельных.
  int _orphanAccounts = 0;
  bool _clearOrphans = false;
  final Set<int> _recentlyChangedHouseIds = <int>{};
  Timer? _highlightClearTimer;

  @override
  void initState() {
    super.initState();
    _load();
    subscribeRealtime(
      const {'account', 'saved_location', 'boiler_house'},
      readsFromServer: true,
      onEvents: (events) {
        ++_revision;
        final hintedIds = <int>{};
        for (final e in events) {
          if (e.locationId != null) hintedIds.add(e.locationId!);
          final eid = e.entityId is int
              ? e.entityId as int
              : int.tryParse('${e.entityId}');
          if (e.entityType == 'saved_location' && eid != null) {
            hintedIds.add(eid);
          }
          if (e.parentId != null && e.entityType == 'account') {
            hintedIds.add(e.parentId!);
          }
        }
        _load(silent: true, changedHintIds: hintedIds);
      },
    );
  }

  @override
  void dispose() {
    _highlightClearTimer?.cancel();
    _searchTimer?.cancel();
    for (final c in [_numberTemplate, _jkuTemplate, _registryName, _search]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load({
    bool silent = false,
    Set<int> changedHintIds = const {},
  }) async {
    final request = ++_request;
    _refreshing = true;
    if (!silent) {
      setState(() {
        _loading = true;
        _loadError = null;
      });
    }
    final prevById = {for (final h in _houses) h.id: h};
    try {
      final info = await ref.read(accountsBulkServiceProvider).houses();
      if (!mounted || request != _request) return;
      final houses = info.houses;
      final changed = <int>{};
      if (silent && prevById.isNotEmpty) {
        for (final h in houses) {
          final old = prevById[h.id];
          if (old == null ||
              old.accountsCount != h.accountsCount ||
              old.apartments != h.apartments ||
              old.name != h.name ||
              changedHintIds.contains(h.id)) {
            changed.add(h.id);
          }
        }
      }
      setState(() {
        _loadError = null;
        _houses = houses;
        _orphanAccounts = info.orphanAccounts;
        if (!silent || _loading) {
          // По умолчанию отмечается то, что нужно создавать: дом без
          // счетов и с заполненным числом квартир. В режиме очистки не
          // отмечается ничего — см. _applyDefaultSelection.
          _applyDefaultSelection();
        } else {
          // Тихое WS-обновление: сохраняем пользовательские галочки,
          // убираем только удалённые или ставшие недоступными дома.
          RealtimeListPatcher.pruneSelection<int, BulkHouse>(
            _selected,
            _houses.where(_selectable).toList(),
            (h) => h.id,
          );
          if (changed.isNotEmpty) {
            _recentlyChangedHouseIds.addAll(changed);
          }
        }
        _loading = false;
      });
      if (changed.isNotEmpty) {
        _highlightClearTimer?.cancel();
        _highlightClearTimer = Timer(const Duration(seconds: 6), () {
          if (mounted && _recentlyChangedHouseIds.isNotEmpty) {
            setState(() => _recentlyChangedHouseIds.clear());
          }
        });
      }
    } catch (e) {
      if (!mounted || request != _request) return;
      if (silent && _houses.isNotEmpty) return;
      setState(() {
        _loadError = _errorText(e);
        _loading = false;
      });
    } finally {
      if (request == _request) _refreshing = false;
    }
  }

  String _errorText(Object e) {
    final reference = serverErrorWithReference(e);
    if (reference != null) return reference;
    if (e is FormatException) return e.message;
    // Клиент новее сервера: замена не выполнена, счета не тронуты.
    if (e is BulkReplaceUnsupported) return e.toString();
    if (e is DioException) {
      final data = e.response?.data;
      String? detail;
      if (data is Map) detail = data['detail']?.toString();
      if (detail != null && detail.startsWith('permission_denied')) {
        return 'Нет права на создание лицевых счетов';
      }
      return detail ?? e.message ?? 'Ошибка сети';
    }
    return e.toString();
  }

  // ─────────────────────── выбор домов ───────────────────────

  /// Дома, прошедшие поиск. Группировка по котельной — ниже.
  List<BulkHouse> get _visible {
    if (_query.isEmpty) return _houses;
    if (_lastQuery == _query && identical(_lastHouses, _houses)) return _matches;
    _lastHouses = _houses;
    _lastQuery = _query;
    return _matches = AddressSearchQuery(_query).ranked(
      _houses,
      (h) => h.name,
      extra: (h) => [h.boilerHouseName],
      identifiers: (h) => [h.cadastralNumber],
    );
  }

  /// Дома по котельным, в порядке названия котельной.
  Map<String, List<BulkHouse>> get _grouped {
    final out = <String, List<BulkHouse>>{};
    for (final house in _visible) {
      final key = house.boilerHouseName ??
          (house.isOrphan ? 'Без котельной (импорт)' : 'Без котельной');
      out.putIfAbsent(key, () => []).add(house);
    }
    return Map.fromEntries(
      out.entries.toList()..sort((a, b) => a.key.compareTo(b.key)),
    );
  }

  /// Сколько счетов появится по отмеченным домам.
  int get _plannedCount => _houses
      .where((h) => _selected.contains(h.id))
      .fold<int>(0, (sum, h) => sum + h.plannedCount);

  int get _selectedCount =>
      _houses.where((h) => _selected.contains(h.id)).length;

  void _toggleHouse(BulkHouse house, bool? value) {
    setState(() {
      if (value == true) {
        _selected.add(house.id);
      } else {
        _selected.remove(house.id);
      }
    });
  }

  void _toggleGroup(List<BulkHouse> houses, bool select) {
    setState(() {
      for (final house in houses) {
        // Дом без количества квартир отмечать бессмысленно: сервер
        // пропустит его с причиной.
        if (!house.canGenerate) continue;
        if (select) {
          _selected.add(house.id);
        } else {
          _selected.remove(house.id);
        }
      }
    });
  }

  void _selectPreset(_Preset preset) {
    setState(() {
      _selected.clear();
      for (final house in _visible) {
        if (!house.canGenerate) continue;
        final matches = switch (preset) {
          _Preset.withoutAccounts => !house.hasAccounts,
          _Preset.all => true,
          _Preset.none => false,
        };
        if (matches) _selected.add(house.id);
      }
    });
  }

  // ─────────────────────── работа с файлом ───────────────────────

  Future<void> _downloadTemplate() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final downloaded = await ref
          .read(accountsBulkServiceProvider)
          .downloadTemplateBytes(prefill: true);
      if (!mounted) return;
      // FileExportHelper: Web → Blob, десктоп → «Сохранить как», мобильные → share.
      await FileExportHelper.exportBytes(
        bytes: downloaded.bytes,
        fileName: 'шаблон_лицевых_счетов.xlsx',
        mimeType: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        subject: 'Шаблон для создания лицевых счетов',
      );
    } catch (e) {
      if (mounted) setState(() => _error = _errorText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickFile() async {
    final picked = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['xlsx', 'xlsm'],
      withData: kIsWeb,
    );
    final pf = picked?.files.single;
    final upload = pf != null ? UploadFile.fromPlatformFile(pf) : null;
    if (upload == null || !mounted || _session != TenantService.sessionGeneration) return;

    setState(() {
      _busy = true;
      _error = null;
      _result = null;
    });
    try {
      final snapshot = await AccountsBulkService.freezeUpload(upload);
      if (!mounted || _session != TenantService.sessionGeneration) return;
      final parsed =
          await ref.read(accountsBulkServiceProvider).previewUploadFile(snapshot);
      if (!mounted || _session != TenantService.sessionGeneration) return;
      setState(() {
        _parsed = parsed;
        _registryName.clear();
        _fileName = upload.name;
        _selectedFile = snapshot;
        // Файл без колонки адреса относится к одному дому — его
        // оператор выберет сам.
        if (!parsed.multiHouse) _defaultLocationId = null;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = _errorText(e);
          _parsed = null;
          _registryName.clear();
          _fileName = null;
          _selectedFile = null;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Сколько строк файла реально создадут счета.
  int get _fileRowsCount => _parsed?.count ?? 0;

  // ─────────────────────── создание ───────────────────────

  // ─────────────────────── очистка и дубли ───────────────────────

  /// Чистка дублей адресной базы: сначала пробный прогон, потом спрос.
  bool _confirmStillCurrent(int revision) {
    if (_session == TenantService.sessionGeneration && revision == _revision && !_refreshing) return true;
    _toast('Данные изменились. Проверьте обновлённый список и повторите действие.');
    return false;
  }

  Future<void> _dedupe() async {
    final revision = _revision;
    setState(() {
      _busy = true;
      _error = null;
    });
    DedupeResult plan;
    try {
      plan = await ref
          .read(accountsBulkServiceProvider)
          .dedupeLocations(dryRun: true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = _errorText(e);
          _busy = false;
        });
      }
      return;
    }
    if (!mounted) return;
    setState(() => _busy = false);

    if (!plan.dryRun || !_confirmStillCurrent(revision)) return;
    if (plan.wouldRemove == 0) {
      _toast('Дублей в адресной базе нет');
      return;
    }

    final confirmed = await showIosConfirmDialog(
      context,
      title: 'Убрать дубли?',
      message: [
        if (plan.locationsBefore != null && plan.locationsAfter != null)
          'Записей по адресам с дублями\nБыло ${plan.locationsBefore} → Станет ${plan.locationsAfter}',
        'Будет удалено ${plan.wouldRemove} записей по ${plan.groupsTotal} адресам.',
        'Занятые дубли останутся. Удаление необратимо.',
      ].join('\n\n'),
      isDestructive: true,
      confirmLabel: 'Убрать',
      icon: Icons.cleaning_services_rounded,
    );
    if (!confirmed ||
        !mounted ||
        !_confirmStillCurrent(revision) ||
        !ref
            .read(permissionStateProvider)
            .hasPermission(PermissionKey.savedLocationDelete)) {
      return;
    }

    setState(() => _busy = true);
    try {
      final done = await ref
          .read(accountsBulkServiceProvider)
          .dedupeLocations(dryRun: false);
      if (!mounted) return;
      _toast('Удалено дублей: ${done.removed}');
      await _load();
    } catch (e) {
      if (mounted) setState(() => _error = _errorText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text), behavior: SnackBarBehavior.floating),
    );
  }

  /// Пробный прогон очистки — сколько счетов удалится.
  Future<void> _clearPreview() async {
    setState(() {
      _busy = true;
      _error = null;
      _clearResult = null;
    });
    try {
      final result =
          await ref.read(accountsBulkServiceProvider).clearByHouses(
                locationIds: _selected.toList(),
                force: _clearForce,
                includeOrphans: _clearOrphans,
                dryRun: true,
              );
      if (mounted) setState(() => _clearResult = result);
    } catch (e) {
      if (mounted) setState(() => _error = _errorText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clear() async {
    final revision = _revision;
    final snapshot = _previewInput;
    await _clearPreview();
    if (!mounted || !_isPreviewCurrent(revision, snapshot)) return;
    final plan = _clearResult;
    if (plan == null || !plan.dryRun) return;
    if (plan.wouldDelete <= 0) {
      _toast('Нет счетов для удаления');
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            IosSquircleIcon(
              icon: Icons.delete_sweep_rounded,
              color: AppTheme.red(ctx),
              size: 32,
            ),
            const SizedBox(width: 12),
            const Expanded(child: Text('Удалить лицевые счета?')),
          ],
        ),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('ЛС в выбранных домах${_clearOrphans ? ' и адресной базе' : ''}'),
            _accountChange(plan.total, plan.total - plan.wouldDelete),
            Text('Будет удалено ${plan.wouldDelete}'),
            if (plan.keptWithHistory > 0)
              Text('Сохранится с историей платежей ${plan.keptWithHistory}'),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppTheme.red(ctx).withAlpha(28),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                _clearForce
                    ? 'Вместе со счетами удалятся их платежи, квитанции, '
                        'кассовые операции, показания счётчиков, льготы '
                        'и субсидии. Отменить это нельзя.'
                    : 'Вместе со счетами удалятся их показания счётчиков, '
                        'льготы и субсидии. Счета с платежами и '
                        'квитанциями будут сохранены.',
                style: const TextStyle(fontSize: 12),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.red(ctx)),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || !_isPreviewCurrent(revision, snapshot)) return;

    setState(() {
      _busy = true;
      _error = null;
      _clearResult = null;
    });
    try {
      final result =
          await ref.read(accountsBulkServiceProvider).clearByHouses(
                locationIds: _selected.toList(),
                force: _clearForce,
                includeOrphans: _clearOrphans,
                dryRun: false,
              );
      if (!mounted) return;
      setState(() => _clearResult = result);
      // Счёта в домах не стало — перечитываем список и снимаем отметки.
      await _load();
    } catch (e) {
      if (mounted) setState(() => _error = _errorText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Сколько счетов в отмеченных домах.
  int get _selectedAccountsCount => _houses
      .where((h) => _selected.contains(h.id))
      .fold<int>(0, (sum, h) => sum + h.accountsCount);

  /// Пробный прогон: сервер считает итог, ничего не записывая.
  Future<void> _preview() => _run(dryRun: true);

  // The dialog must describe the very same selection and input that is sent.
  Record get _previewInput => (
    _mode, _selected.join(','), _clearForce, _clearOrphans, _selectedFile,
    _defaultLocationId, _replaceExisting, _premisesType, _accountType,
    _numberTemplate.text, _jkuTemplate.text, _updatePolicy.toJsonString(),
    _registryName.text.trim(),
  );

  bool _isPreviewCurrent(int revision, Record snapshot) {
    if (!_confirmStillCurrent(revision)) return false;
    final permissions = ref.read(permissionStateProvider);
    if (_previewInput != snapshot ||
        (_mode != _Mode.clear && !permissions.hasPermission(PermissionKey.accountCreate)) ||
        ((_mode == _Mode.clear || (_mode == _Mode.fromFile && _replaceExisting)) &&
            !permissions.hasPermission(PermissionKey.accountDelete))) {
      _toast('Параметры или права изменились. Проверьте выбор заново.');
      return false;
    }
    return true;
  }

  Widget _accountChange(int before, int after) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Text('Было $before → Станет $after',
        style: Theme.of(context).textTheme.titleMedium),
  );

  Future<void> _create() async {
    final revision = _revision;
    final snapshot = _previewInput;
    await _preview();
    if (!mounted || !_isPreviewCurrent(revision, snapshot)) return;
    final preview = _result;
    if (preview == null || !preview.dryRun) return;
    final confirmed = await _confirm(preview);
    if (confirmed != true || !mounted || !_isPreviewCurrent(revision, snapshot)) return;
    await _run(dryRun: false);
  }

  Future<bool?> _confirm(BulkResult preview) {
    final isFile = _mode == _Mode.fromFile;
    final replacing = isFile && _replaceExisting;
    final before = isFile ? preview.accountsBefore : _selectedAccountsCount;
    final after = isFile ? preview.accountsAfter : _selectedAccountsCount + preview.wouldCreate;

    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(replacing
            ? 'Заменить лицевые счета?'
            : 'Создать лицевые счета?'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(isFile
                ? 'ЛС в домах из файла «${_fileName ?? ''}»'
                : 'ЛС в выбранных домах · $_selectedCount'),
            if (isFile && _registryName.text.trim().isNotEmpty)
              Text('Реестр «${_registryName.text.trim()}»'),
            if (before != null && after != null) _accountChange(before, after),
            Text('Создать ${preview.wouldCreate} · Обновить ${preview.updated}'),
            if (preview.unchanged > 0) Text('Без изменений ${preview.unchanged}'),
            if (preview.unresolvedAddresses.isNotEmpty)
              Text('Не найдено адресов ${preview.unresolvedAddresses.length}'),
            if (preview.warningsTotal > 0)
              Text('Предупреждений ${preview.warningsTotal}. Проверьте список перед записью.'),
            if (replacing) ...[
              const SizedBox(height: 10),
              Text('Будет удалено счетов: ${preview.deleted}',
                  style: TextStyle(color: AppTheme.red(ctx), fontWeight: FontWeight.w600)),
              Text('Из них отсутствуют в файле ${preview.deletedAbsent}. '
                  'Вместе со счетами удалятся показания счётчиков.'),
              Text('Дополнительно сохранится без замены из-за платёжной истории ${preview.keptWithHistory}'),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            style: replacing
                ? FilledButton.styleFrom(
                    backgroundColor: AppTheme.orange(ctx))
                : null,
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(replacing ? 'Заменить' : 'Создать'),
          ),
        ],
      ),
    );
  }

  Future<void> _run({required bool dryRun}) async {
    setState(() {
      _busy = true;
      _error = null;
      _result = null;
    });
    try {
      final service = ref.read(accountsBulkServiceProvider);
      final jku = _jkuTemplate.text.trim();
      final result = _mode == _Mode.fromFile
          ? await service.importUploadFile(
              file: _selectedFile!,
              registryName: _registryName.text,
              defaultLocationId: _defaultLocationId,
              numberTemplate: _numberTemplate.text.trim(),
              jkuTemplate: jku.isEmpty ? null : jku,
              premisesType: _premisesType,
              accountType: _accountType,
              replaceExisting: _replaceExisting,
              dryRun: dryRun,
              // При замене поля не выбираются: перезаписывается всё.
              updatePolicy: _replaceExisting ? null : _updatePolicy,
            )
          : await service.generateByHouses(
              locationIds: _selected.toList(),
              numberTemplate: _numberTemplate.text.trim(),
              jkuTemplate: jku.isEmpty ? null : jku,
              premisesType: _premisesType,
              accountType: _accountType,
              dryRun: dryRun,
            );
      if (!mounted) return;
      setState(() => _result = result);
      if (result.offlineQueued) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text(offlineSavedMessage)));
      }
      // После реального создания перечитываем список: у домов
      // изменилось число счетов, и галочки должны сняться сами.
      if (!dryRun) await _load();
    } catch (e) {
      if (mounted) setState(() => _error = _errorText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Можно ли запускать.
  bool get _canRun {
    if (_busy) return false;
    // Шаблон номера нужен только при создании — очистка не нумерует.
    if (_mode != _Mode.clear && _numberTemplate.text.trim().isEmpty) {
      return false;
    }
    return switch (_mode) {
      // Файл обязателен: создание отправляет сам файл.
      _Mode.fromFile => _fileRowsCount > 0 && _selectedFile != null,
      // Удалять нечего, если в отмеченных домах нет счетов. Но сироты
      // домов не требуют: их можно снести одной галочкой.
      _Mode.clear => (_selected.isNotEmpty && _selectedAccountsCount > 0) ||
          (_clearOrphans && _orphanAccounts > 0),
      _Mode.byHouses => _selected.isNotEmpty,
    };
  }

  // ─────────────────────────── интерфейс ───────────────────────────

  @override
  Widget build(BuildContext context) {
    if (ref.watch(tenantSessionProvider) != _session) {
      return Scaffold(
        appBar: AppBar(title: const Text('Счета по квартирам')),
        body: const Center(child: Text('Сеанс изменился. Откройте экран заново.')),
      );
    }
    final canCreate = ref
        .watch(permissionStateProvider)
        .hasPermission(PermissionKey.accountCreate);

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 4,
        title: MediaQuery.sizeOf(context).width < 460
            ? const Text('Счета по квартирам', style: TextStyle(fontSize: 17))
            : const Text('Лицевые счета по квартирам'),
        actions: [
          IosCircleIconButton(
            tooltip: 'Обновить список домов',
            icon: Icons.refresh_rounded,
            onPressed: _busy ? null : _load,
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _loadError != null
              ? _buildLoadError()
              : AbsorbPointer(absorbing: _busy, child: _buildBody(canCreate)),
      // Итог и кнопка — закреплены снизу: список домов длинный, и
      // прокручивать его до кнопки на каждый запуск неудобно.
      bottomNavigationBar: _loading || _loadError != null
          ? null
          : _buildBottomBar(canCreate),
    );
  }

  Widget _buildLoadError() => IosEmptyState(
        icon: Icons.cloud_off_rounded,
        iconColor: AppTheme.red(context),
        title: 'Ошибка загрузки',
        subtitle: _loadError!,
        action: FilledButton.icon(
          onPressed: _load,
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('Повторить'),
        ),
      );

  Widget _buildBody(bool canCreate) {
    return Center(
      child: IosAdaptiveBody(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
          children: [
            _buildModeSwitch(),
            const SizedBox(height: 16),
            if (_mode == _Mode.clear) ...[
              _buildClearHeader(),
              const SizedBox(height: 8),
              _buildHousesList(),
            ] else if (_mode == _Mode.byHouses) ...[
              _buildHousesHeader(),
              const SizedBox(height: 8),
              _buildHousesList(),
            ] else
              _buildFileSection(),
            // Нумерация и поля ГИС нужны только при создании: очистка
            // ничего не создаёт.
            if (_mode != _Mode.clear) ...[
              const SizedBox(height: 20),
              _buildNumbering(),
              const SizedBox(height: 20),
              _buildGisFields(),
            ],
            if (_error != null) ...[
              const SizedBox(height: 16),
              _buildError(_error!),
            ],
            if (_clearResult != null) ...[
              const SizedBox(height: 16),
              _buildClearResult(_clearResult!),
            ],
            if (_result != null) ...[
              const SizedBox(height: 16),
              _buildResult(_result!),
            ],
            if (!canCreate) ...[
              const SizedBox(height: 16),
              Text(
                'Нет права на создание лицевых счетов — доступен только '
                'предварительный расчёт.',
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurface.withAlpha(150),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildModeSwitch() {
    final canDelete = ref
        .watch(permissionStateProvider)
        .hasPermission(PermissionKey.accountDelete);
    return IosSegmentedControl<_Mode>(
      segments: {
        _Mode.byHouses: 'По домам',
        _Mode.fromFile: 'Из файла',
        if (canDelete) _Mode.clear: 'Очистка',
      },
      selected: _mode,
      onChanged: (value) {
        if (_busy) return;
        setState(() {
          _mode = value;
          _result = null;
          _clearResult = null;
          _error = null;
          // Выбор домов у режимов разный: в очистке отмечать
          // надо дома СО счетами, а не без них.
          _applyDefaultSelection();
        });
      },
    );
  }

  /// Отметки по умолчанию для текущего режима.
  void _applyDefaultSelection() {
    _selected.clear();
    if (_mode == _Mode.clear) {
      // В очистке по умолчанию НИЧЕГО не отмечено: это удаление, и
      // отмечать дома за оператора нельзя.
      return;
    }
    _selected.addAll(
      _houses.where((h) => h.canGenerate && !h.hasAccounts).map((h) => h.id),
    );
  }

  Widget _buildError(String text) => IosGlassCard(
        tintColor: AppTheme.red(context),
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            Icon(Icons.error_outline_rounded, color: AppTheme.red(context), size: 20),
            const SizedBox(width: 10),
            Expanded(child: Text(text, style: const TextStyle(fontSize: 13))),
          ],
        ),
      );

  // ─────────────────────── список домов ───────────────────────

  Widget _buildHousesHeader() {
    final withAccounts = _houses.where((h) => h.hasAccounts).length;
    final withoutRooms = _houses.where((h) => !h.canGenerate).length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionTitle(
          'Дома · выбрано $_selectedCount',
          hint: 'Номера помещений — 1..N из поля «Квартир» карточки дома. '
              'Дома, где счета уже есть, сняты автоматически.',
        ),
        IosSearchBar(
          controller: _search,
          hintText: 'Адрес, котельная, кадастр',
          onChanged: _onSearch,
          onClear: () => _onSearch(''),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            // Первый набор — то, что нужно почти всегда.
            ActionChip(
              avatar: const Icon(Icons.playlist_add_check, size: 18),
              label: Text(MediaQuery.sizeOf(context).width < 460 ? 'Без счетов' : 'Только без счетов'),
              onPressed: () => _selectPreset(_Preset.withoutAccounts),
            ),
            ActionChip(
              avatar: const Icon(Icons.done_all, size: 18),
              label: const Text('Все'),
              onPressed: () => _selectPreset(_Preset.all),
            ),
            ActionChip(
              avatar: const Icon(Icons.remove_done, size: 18),
              label: const Text('Снять все'),
              onPressed: () => _selectPreset(_Preset.none),
            ),
          ],
        ),
        if (withAccounts > 0 || withoutRooms > 0) ...[
          const SizedBox(height: 8),
          Text(
            [
              if (withAccounts > 0) 'со счетами: $withAccounts',
              if (withoutRooms > 0)
                'без количества квартир: $withoutRooms (отметить нельзя)',
            ].join(' • '),
            style: TextStyle(
              fontSize: 11,
              color: Theme.of(context).colorScheme.onSurface.withAlpha(130),
            ),
          ),
        ],
      ],
    );
  }

  // ─────────────────────── режим «Очистка» ───────────────────────

  Widget _buildClearHeader() {
    final withAccounts = _houses.where((h) => h.hasAccounts).toList();
    final totalAccounts =
        withAccounts.fold<int>(0, (sum, h) => sum + h.accountsCount);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionTitle(
          'Очистка лицевых счетов',
          hint: 'Отметьте дома — все их лицевые счета будут удалены. '
              'Вместе со счётом уходят его квитанции, показания '
              'счётчиков, льготы и субсидии.',
        ),
        IosSearchBar(
          controller: _search,
          hintText: 'Адрес, котельная, кадастр',
          onChanged: _onSearch,
          onClear: () => _onSearch(''),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            ActionChip(
              avatar: const Icon(Icons.playlist_add_check, size: 18),
              label: const Text('Только со счетами'),
              onPressed: () => setState(() {
                _selected
                  ..clear()
                  ..addAll(_visible
                      .where((h) => h.hasAccounts)
                      .map((h) => h.id));
              }),
            ),
            ActionChip(
              avatar: const Icon(Icons.remove_done, size: 18),
              label: const Text('Снять все'),
              onPressed: () => setState(_selected.clear),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          'Домов со счетами: ${withAccounts.length} • '
          'счетов всего: $totalAccounts',
          style: TextStyle(
            fontSize: 11,
            color: Theme.of(context).colorScheme.onSurface.withAlpha(130),
          ),
        ),
        const SizedBox(height: 12),
        _buildForceSwitch(),
        if (_orphanAccounts > 0) ...[
          const SizedBox(height: 12),
          _buildOrphansSwitch(),
        ],
        const SizedBox(height: 12),
        _buildDedupeCard(),
      ],
    );
  }

  /// Удалять ли счета, за которыми платежи.
  Widget _buildForceSwitch() {
    final on = _clearForce;
    return IosGlassCard(
      tintColor: on ? AppTheme.red(context) : null,
      child: SwitchListTile.adaptive(
        value: on,
        onChanged: _busy
            ? null
            : (value) => setState(() {
                  _clearForce = value;
                  _clearResult = null;
                }),
        title: const Text(
          'Удалять и счета с платежами',
          style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
        subtitle: Text(
          on
              ? 'Вместе со счётом удалятся его платежи, квитанции и '
                  'кассовые операции — восстановить нельзя'
              : 'Счета с платежами и квитанциями будут сохранены',
          style: const TextStyle(fontSize: 12),
        ),
        secondary: IosSquircleIcon(
          icon: on ? Icons.warning_amber_rounded : Icons.shield_outlined,
          color: on ? AppTheme.red(context) : AppTheme.green(context),
          size: 32,
        ),
      ),
    );
  }

  /// Счета в домах адресной базы — причина «номер уже занят».
  Widget _buildOrphansSwitch() {
    final on = _clearOrphans;
    return IosGlassCard(
      tintColor: AppTheme.orange(context),
      child: Column(
        children: [
          SwitchListTile.adaptive(
            value: on,
            onChanged: _busy
                ? null
                : (value) => setState(() {
                      _clearOrphans = value;
                      _clearResult = null;
                    }),
            title: Text(
              'Удалить счета из адресной базы: $_orphanAccounts',
              style: const TextStyle(
                  fontSize: 14, fontWeight: FontWeight.w600),
            ),
            subtitle: const Text(
              'Эти счета лежат в домах, не привязанных к котельной. '
              'На экране таких домов нет, в выгрузку ГИС они не идут, '
              'но номера занимают.',
              style: TextStyle(fontSize: 12),
            ),
            secondary: IosSquircleIcon(
              icon: Icons.link_off_rounded,
              color: AppTheme.orange(context),
              size: 32,
            ),
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.info_outline_rounded, size: 16, color: Colors.indigo),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Из-за них загрузка файла писала «номер уже занят», '
                    'хотя в домах котельных счетов не было.',
                    style: TextStyle(fontSize: 11.5),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Кнопка чистки дублей адресной базы.
  Widget _buildDedupeCard() {
    final canDelete = ref
        .watch(permissionStateProvider)
        .hasPermission(PermissionKey.savedLocationDelete);
    if (!canDelete) return const SizedBox.shrink();

    return IosGlassCard(
      child: IosNavTile(
        icon: Icons.cleaning_services_rounded,
        iconColor: Colors.indigo,
        title: 'Убрать дубли из общей базы',
        subtitle: 'В адресной базе «Копировать из…» останутся основной дом '
            'и все занятые дубли.',
        onTap: _busy ? null : _dedupe,
      ),
    );
  }

  Widget _buildHousesList() {
    final groups = _grouped;
    if (groups.isEmpty) {
      return IosEmptyState(
        icon: Icons.apartment_rounded,
        iconColor: AppTheme.accent(context),
        title: _houses.isEmpty
            ? 'Нет домов, привязанных к котельным'
            : 'Ничего не найдено',
        subtitle: _houses.isEmpty
            ? null
            : 'Нет домов по запросу «${_search.text.trim()}»',
      );
    }

    return Column(
      children: [
        for (final entry in groups.entries)
          _buildGroup(entry.key, entry.value),
      ],
    );
  }

  /// Можно ли отметить дом в текущем режиме.
  ///
  /// В очистке — у дома есть счета (нечего удалять в пустом), при
  /// создании — заполнено количество квартир.
  bool _selectable(BulkHouse house) =>
      _mode == _Mode.clear ? house.hasAccounts : house.canGenerate;

  Widget _buildGroup(String boiler, List<BulkHouse> houses) {
    final visible = _shown[boiler] ?? 100;
    final selectable = houses.where(_selectable).toList();
    final allSelected = selectable.isNotEmpty &&
        selectable.every((h) => _selected.contains(h.id));
    final someSelected = selectable.any((h) => _selected.contains(h.id));
    // В очистке считаем существующие счета, при создании — будущие.
    final planned = _mode == _Mode.clear
        ? houses.fold<int>(0, (sum, h) => sum + h.accountsCount)
        : houses.fold<int>(0, (sum, h) => sum + h.plannedCount);

    return IosGlassCard(
      margin: const EdgeInsets.only(bottom: 10),
      child: Theme(
        // Убираем разделители ExpansionTile: в плотном списке они
        // спорят с границами карточки.
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          initiallyExpanded: groupsExpandedByDefault,
          tilePadding: const EdgeInsets.symmetric(horizontal: 12),
          childrenPadding: const EdgeInsets.only(bottom: 6),
          leading: Checkbox(
            value: allSelected ? true : (someSelected ? null : false),
            tristate: true,
            onChanged: selectable.isEmpty
                ? null
                : (_) => _toggleGroup(selectable, !allSelected),
          ),
          title: Text(
            boiler,
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
          ),
          subtitle: Text(
            _mode == _Mode.clear
                ? 'домов ${houses.length} • счетов $planned'
                : 'домов ${houses.length} • к созданию $planned',
            style: const TextStyle(fontSize: 12),
          ),
          children: [
            for (final house in houses.take(visible)) _buildHouseRow(house),
            if (houses.length > visible)
              TextButton(
                onPressed: () => setState(() => _shown[boiler] = visible + 100),
                child: Text('Показать ещё дома · осталось ${houses.length - visible}'),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildHouseRow(BulkHouse house) {
    final cs = Theme.of(context).colorScheme;
    final clearing = _mode == _Mode.clear;
    final ok = _selectable(house);
    final subtitle = clearing
        ? (house.hasAccounts
            ? 'счетов ${house.accountsCount} — будут удалены'
            : 'счетов нет')
        : <String>[
            if (house.canGenerate)
              'квартир ${house.apartments}'
            else
              'не указано количество квартир',
            if (house.hasAccounts) 'счетов ${house.accountsCount}',
          ].join(' • ');

    final isRemoteChanged = _recentlyChangedHouseIds.contains(house.id);
    final highlightColor = AppTheme.orange(context);

    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      decoration: isRemoteChanged
          ? BoxDecoration(
              color: highlightColor.withAlpha(28),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: highlightColor.withAlpha(110), width: 1),
            )
          : null,
      child: SwitchListTile.adaptive(
        dense: true,
        controlAffinity: ListTileControlAffinity.leading,
        value: _selected.contains(house.id),
        // Отметить нельзя то, с чем в этом режиме делать нечего: дом без
        // количества квартир при создании, дом без счетов при очистке.
        onChanged: ok ? (value) => _toggleHouse(house, value) : null,
        title: Row(
          children: [
            Expanded(
              child: Text(house.name, style: const TextStyle(fontSize: 13)),
            ),
            if (isRemoteChanged)
              Container(
                margin: const EdgeInsets.only(left: 6),
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: highlightColor.withAlpha(38),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  'Изменён',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: highlightColor,
                  ),
                ),
              ),
          ],
        ),
        subtitle: Text(
          subtitle,
          style: TextStyle(
            fontSize: 11,
            color: ok
                ? (clearing ? AppTheme.red(context) : cs.onSurface.withAlpha(140))
                : cs.onSurface.withAlpha(90),
          ),
        ),
        secondary: clearing
            ? (house.hasAccounts
                ? Chip(
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    backgroundColor: AppTheme.red(context).withAlpha(28),
                    label: Text('−${house.accountsCount}',
                        style: const TextStyle(fontSize: 11)),
                  )
                : null)
            : house.plannedCount > 0
            ? Chip(
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                label: Text('+${house.plannedCount}',
                    style: const TextStyle(fontSize: 11)),
              )
            : (house.hasAccounts
                ? Icon(Icons.check_circle, size: 18, color: AppTheme.green(context))
                : null),
      ),
    );
  }

  // ─────────────────────── режим «Из файла» ───────────────────────

  Widget _buildFileSection() {
    final parsed = _parsed;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionTitle(
          'Таблица',
          hint: 'Один файл на все дома: дом берётся из колонки «Адрес '
              'дома». Номер лицевого счёта можно не заполнять — он '
              'соберётся из адреса и номера помещения.',
        ),
        IosGroupedSection(
          children: [
            IosNavTile(
              icon: Icons.download_rounded,
              iconColor: Colors.teal,
              title: 'Скачать шаблон',
              subtitle: 'адреса домов и номера квартир уже подставлены',
              onTap: _busy ? null : _downloadTemplate,
            ),
            IosNavTile(
              icon: Icons.help_outline_rounded,
              iconColor: Colors.indigo,
              title: 'Какие колонки заполнять',
              subtitle: 'и куда каждая уходит в ГИС ЖКХ',
              onTap: _busy ? null : _showTemplateFields,
            ),
            IosNavTile(
              icon: Icons.upload_file_rounded,
              iconColor: AppTheme.orange(context),
              title: _fileName ?? 'Выбрать заполненный файл',
              subtitle: parsed == null
                  ? '.xlsx или .xlsm'
                  : 'строк ${parsed.count}'
                      '${parsed.multiHouse ? ', домов ${parsed.addresses.length}' : ''}',
              onTap: _busy ? null : _pickFile,
            ),
          ],
        ),
        if (parsed != null) ...[
          const SizedBox(height: 12),
          RegistryNameField(
            controller: _registryName,
            fileName: _selectedFile!.name,
            enabled: !_busy,
            onChanged: () {
              if (_result != null) setState(() => _result = null);
            },
          ),
          const SizedBox(height: 12),
          _buildParsedSummary(parsed),
        ],
        const SizedBox(height: 12),
        _buildReplaceSwitch(),
        if (!_replaceExisting) _buildUpdateFieldsCard(),
      ],
    );
  }

  /// Что делать с уже существующими счетами: единая гранулярная политика
  /// обновления полей + быстрый переход в пошаговый Центр импорта.
  Widget _buildUpdateFieldsCard() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 10),
        FieldUpdatePolicyCard(
          schema: ImportPolicySchema.fallback(),
          scenarioTag: 'apartments',
          policy: _updatePolicy,
          enabled: !_busy,
          onChanged: (next) => setState(() {
            _updatePolicy = next;
            _result = null;
          }),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            onPressed: _busy
                ? null
                : () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const ImportCenterScreen(
                          initialScenario: ImportScenario.accountsTable,
                        ),
                      ),
                    ),
            icon: const Icon(Icons.drive_folder_upload_rounded, size: 17),
            label: const Text('Открыть пошаговый Центр импорта'),
          ),
        ),
      ],
    );
  }

  /// Галочка полной замены. Отдельной карточкой и оранжевым, когда
  /// включена: это единственное место экрана, которое УДАЛЯЕТ записи.
  ///
  /// Без права на удаление не показываем совсем: сервер всё равно
  /// ответит 403, а выключенный переключатель оператор счёл бы сбоем.
  Widget _buildReplaceSwitch() {
    final canDelete = ref
        .watch(permissionStateProvider)
        .hasPermission(PermissionKey.accountDelete);
    if (!canDelete) return const SizedBox.shrink();

    final on = _replaceExisting;
    return IosGlassCard(
      tintColor: on ? AppTheme.orange(context) : null,
      child: Column(
        children: [
          SwitchListTile.adaptive(
            value: on,
            onChanged: _busy
                ? null
                : (value) => setState(() {
                      _replaceExisting = value;
                      // Прежний итог относился к другому режиму.
                      _result = null;
                    }),
            title: const Text(
              'Заменить ранее загруженные',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            ),
            subtitle: Text(
              on
                  ? 'Счета домов из файла будут перезаписаны, лишние — '
                      'удалены'
                  : 'Сейчас существующие помещения просто пропускаются',
              style: const TextStyle(fontSize: 12),
            ),
            secondary: IosSquircleIcon(
              icon: on ? Icons.swap_horiz_rounded : Icons.playlist_add_rounded,
              color: on ? AppTheme.orange(context) : Colors.teal,
              size: 32,
            ),
          ),
          if (on)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.shield_outlined,
                      size: 16, color: AppTheme.green(context)),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'Счёт, по которому уже были платежи, квитанции или '
                      'кассовые операции, НЕ удаляется — он обновляется '
                      'данными из файла. История платежей сохраняется.',
                      style: TextStyle(fontSize: 11.5),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildParsedSummary(ParsedApartments parsed) {
    return IosGlassCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Что нашлось в файле',
              style: TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          Text('Распознано колонок: ${parsed.columns.length}',
              style: const TextStyle(fontSize: 12)),
          if (parsed.multiHouse) ...[
            const SizedBox(height: 6),
            // Показываем по домам: иначе оператор не заметит, что
            // половина файла относится к одному адресу из-за опечатки.
            for (final entry in parsed.byAddress.entries.take(12))
              Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: Text('• ${entry.key} — ${entry.value}',
                    style: const TextStyle(fontSize: 12)),
              ),
            if (parsed.byAddress.length > 12)
              Text('…и ещё ${parsed.byAddress.length - 12} адресов',
                  style: const TextStyle(fontSize: 12)),
          ],
          if (parsed.withoutAddress > 0) ...[
            const SizedBox(height: 8),
            Text(
              'Без адреса дома: ${parsed.withoutAddress} строк — '
              'выберите дом для них ниже',
              style: TextStyle(
                  fontSize: 12, color: AppTheme.orange(context)),
            ),
            const SizedBox(height: 8),
            _buildDefaultHousePicker(),
          ],
          if (parsed.warnings.isNotEmpty) ...[
            const SizedBox(height: 8),
            CopyableReasons(
              title: 'Замечания разбора',
              items: parsed.warnings,
              accent: AppTheme.orange(context),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildDefaultHousePicker() {
    if (_houses.length > 150) {
      final current = _houses.where((h) => h.id == _defaultLocationId).firstOrNull;
      return ListTile(
        title: const Text('Дом для строк без адреса'),
        subtitle: Text(current?.name ?? '— не выбран —'),
        trailing: current == null ? const Icon(Icons.search) : IconButton(
          onPressed: () => setState(() => _defaultLocationId = null),
          tooltip: 'Сбросить выбор дома',
          icon: const Icon(Icons.close),
        ),
        onTap: () async {
          final picked = await showModalBottomSheet<BulkHouse>(
            context: context,
            isScrollControlled: true,
            useSafeArea: true,
            builder: (context) => _BulkHousePicker(_houses),
          );
          if (mounted && picked != null) setState(() => _defaultLocationId = picked.id);
        },
      );
    }
    return DropdownButtonFormField<int>(
        initialValue: _defaultLocationId,
        isExpanded: true,
        decoration: const InputDecoration(
          labelText: 'Дом для строк без адреса',
          isDense: true,
        ),
        items: [
          const DropdownMenuItem<int>(value: null, child: Text('— не выбран —')),
          for (final house in _houses)
            DropdownMenuItem<int>(value: house.id, child: Text(house.name)),
        ],
        onChanged: (value) => setState(() => _defaultLocationId = value),
      );
  }

  Future<void> _showTemplateFields() async {
    List<TemplateField> fields;
    try {
      fields = await ref.read(accountsBulkServiceProvider).templateFields();
    } catch (e) {
      if (mounted) setState(() => _error = _errorText(e));
      return;
    }
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: false,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.8,
        builder: (ctx, controller) => Column(
          children: [
            IosSheetHeader(
              title: 'Колонки шаблона',
              subtitle: 'Порядок не важен, лишние игнорируются',
              icon: Icons.table_chart_rounded,
              iconColor: Colors.indigo,
              onClose: () => Navigator.pop(ctx),
            ),
            Expanded(
              child: ListView.separated(
                controller: controller,
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                itemCount: fields.length,
                separatorBuilder: (_, _) => const Divider(height: 16),
                itemBuilder: (ctx, index) {
                  final field = fields[index];
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              field.title,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: field.required
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                              ),
                            ),
                          ),
                          if (field.required)
                            IosStatusPill(
                              label: 'обязательна',
                              color: AppTheme.orange(ctx),
                            ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text('→ ${field.gis}',
                          style: TextStyle(
                            fontSize: 12,
                            color: Theme.of(ctx).colorScheme.onSurface.withAlpha(155),
                          )),
                      if (field.example.isNotEmpty)
                        Text('например: ${field.example}',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: Theme.of(ctx).colorScheme.onSurface.withAlpha(125),
                            )),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ─────────────────────── нумерация и поля ГИС ───────────────────────

  /// Причина, по которой адрес из файла не сопоставился с домом.
  ///
  /// Сервер кладёт её в `houses` рядом с адресом из файла — тем же
  /// списком, что и успешные дома. Сопоставляем по `address_in_file`:
  /// другого ключа у ненайденного дома нет, `location_id` у него пуст.
  String? _reasonFor(BulkResult result, String address) {
    for (final h in result.houses) {
      if (h.addressInFile == address && (h.reason?.isNotEmpty ?? false)) {
        return h.reason;
      }
    }
    return null;
  }

  Widget _buildNumbering() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionTitle(
            'Нумерация',
            hint: '{house} — номер дома из адреса, {apt} — помещение, '
                '{id} — id дома, {n} — порядковый. Номер счёта уникален '
                'в организации: если дома с одинаковым номером на разных '
                'улицах, добавьте {id}.',
          ),
          TextField(
            controller: _numberTemplate,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              labelText: 'Шаблон номера лицевого счёта',
              isDense: true,
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _jkuTemplate,
            decoration: const InputDecoration(
              labelText: 'Шаблон идентификатора ЖКУ',
              helperText: 'Присваивает ГИС ЖКХ. Оставьте пустым для новых счетов',
              isDense: true,
            ),
          ),
          if (_mode == _Mode.fromFile) ...[
            const SizedBox(height: 8),
            Text(
              'Свои номера из файла не перезаписываются — шаблон '
              'применяется только к пустым ячейкам.',
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.onSurface.withAlpha(130),
              ),
            ),
          ],
        ],
      );

  Widget _buildGisFields() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionTitle(
            'Поля ГИС ЖКХ',
            hint: 'Уходят в шаблон импорта лицевых счетов. В режиме '
                '«Из файла» значения из таблицы важнее.',
          ),
          DropdownButtonFormField<String>(
            initialValue: _premisesType,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Тип помещения',
              isDense: true,
            ),
            items: [
              for (final t in gisPremisesTypes)
                DropdownMenuItem(value: t, child: Text(t)),
            ],
            onChanged: (v) => setState(() => _premisesType = v ?? _premisesType),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            initialValue: _accountType,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Тип лицевого счёта',
              isDense: true,
            ),
            items: [
              for (final t in gisAccountTypes)
                DropdownMenuItem(value: t, child: Text(t)),
            ],
            onChanged: (v) => setState(() => _accountType = v ?? _accountType),
          ),
        ],
      );

  // ─────────────────────── итог и кнопки ───────────────────────

  Widget _buildResult(BulkResult result) {
    final houses = result.houses.where((h) => h.created > 0).toList();
    final failed = result.houses.where((h) => h.reason != null).toList();

    return IosGlassCard(
      tintColor: result.dryRun ? null : AppTheme.green(context),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            result.dryRun
                ? 'Предварительный расчёт'
                : 'Создано ${result.created} лицевых счетов',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          if (result.dryRun)
            Text('Будет создано: ${result.wouldCreate}',
                style: const TextStyle(fontSize: 13)),
          // Замена: удалено и обновлено — отдельными строками. В пробном
          // прогоне это прогноз, поэтому формулировка в будущем времени.
          if (result.replaced) ...[
            if (result.deleted > 0)
              Text(
                result.dryRun
                    ? 'Будет удалено: ${result.deleted}'
                    : 'Удалено: ${result.deleted}',
                style: TextStyle(
                    fontSize: 13, color: AppTheme.orange(context)),
              ),
            if (result.deletedAbsent > 0)
              Text(
                'из них не было в файле: ${result.deletedAbsent}',
                style: const TextStyle(fontSize: 12),
              ),
            if (result.updated > 0)
              Text(
                result.dryRun
                    ? 'Будет обновлено (есть платежи): ${result.updated}'
                    : 'Обновлено (есть платежи): ${result.updated}',
                style: const TextStyle(fontSize: 13),
              ),
            if (result.keptWithHistory > 0)
              Text(
                'Оставлено с историей, хотя в файле их нет: '
                '${result.keptWithHistory}',
                style: const TextStyle(fontSize: 12),
              ),
          ],
          // Без замены: существующие счета дополнены/обновлены на месте
          // или совпали с файлом — оператор должен видеть, что они
          // найдены, а не созданы заново и не потеряны.
          if (!result.replaced && result.updated > 0)
            Text(
              result.dryRun
                  ? 'Будет обновлено: ${result.updated}'
                  : 'Обновлено: ${result.updated}',
              style: const TextStyle(fontSize: 13),
            ),
          if (result.unchanged > 0)
            Text('Без изменений: ${result.unchanged}',
                style: const TextStyle(fontSize: 13)),
          if (result.skipped > 0)
            Text('Пропущено: ${result.skipped}',
                style: const TextStyle(fontSize: 13)),
          // Ноль с непустым файлом почти всегда значит одно: адреса не
          // сопоставились с домами. Это главное, что нужно показать, —
          // иначе итог «создано 0» выглядит как поломка.
          if (result.unresolvedAddresses.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              'Не нашлось домов по адресам: '
              '${result.unresolvedAddresses.length}',
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.orange(context)),
            ),
            const SizedBox(height: 4),
            // ПРИЧИНА РЯДОМ С АДРЕСОМ, а не общей подсказкой внизу.
            //
            // Сервер различает три случая: дома нет вовсе, дом есть
            // только в адресной базе и не привязан к котельной,
            // несколько домов котельных с таким адресом. Каждый
            // требует разных действий, но причина лежала в свёрнутом
            // списке «Причины», и оператор видел только адрес —
            // который в приложении есть, отчего итог выглядел ложью.
            for (final a in result.unresolvedAddresses.take(8))
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('• $a', style: const TextStyle(fontSize: 12)),
                    if (_reasonFor(result, a) case final r?)
                      Padding(
                        padding: const EdgeInsets.only(left: 10),
                        child: Text(
                          r,
                          style: TextStyle(
                            fontSize: 11,
                            color: Theme.of(context)
                                .colorScheme
                                .onSurface
                                .withAlpha(165),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            if (result.unresolvedAddresses.length > 8)
              CopyableReasons(
                title: 'Все ненайденные адреса',
                items: [
                  for (final a in result.unresolvedAddresses)
                    if (_reasonFor(result, a) case final r?) '$a — $r' else a,
                ],
              ),
            const SizedBox(height: 4),
            const Text(
              'Если адрес в приложении выглядит точно так же — проверьте '
              'раскладку: латинская «A» в «13А» неотличима от русской. '
              'Счета создаются только в домах, привязанных к котельной.',
              style: TextStyle(fontSize: 11),
            ),
          ],
          if (houses.isNotEmpty) ...[
            const SizedBox(height: 8),
            for (final h in houses.take(12))
              Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: Text(
                  '• ${h.name ?? h.addressInFile ?? '—'} — ${h.created}',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            if (houses.length > 12)
              Text('…и ещё ${houses.length - 12} домов',
                  style: const TextStyle(fontSize: 12)),
          ],
          if (failed.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text('Не обработаны',
                style: TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 12,
                    color: AppTheme.orange(context))),
            for (final h in failed.take(8))
              Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: Text(
                  '• ${h.addressInFile ?? h.name ?? '—'}: ${h.reason}',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
          ],
          if (result.warnings.isNotEmpty) ...[
            const SizedBox(height: 8),
            // Причины показываем всегда: «создано меньше, чем ожидал» —
            // первый вопрос оператора, и ответ должен быть на экране.
            CopyableReasons(
              title: 'Причины',
              items: result.warnings,
              total: result.warningsTotal,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildClearResult(ClearResult result) {
    return IosGlassCard(
      tintColor: result.dryRun ? null : AppTheme.red(context),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            result.dryRun
                ? 'Предварительный расчёт очистки'
                : 'Удалено ${result.deleted} лицевых счетов',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          if (result.dryRun)
            Text('Будет удалено: ${result.wouldDelete} из ${result.total}',
                style: const TextStyle(fontSize: 13)),
          if (result.keptWithHistory > 0)
            Text(
              'Сохранено (есть платежи): ${result.keptWithHistory}',
              style: TextStyle(
                  fontSize: 13, color: AppTheme.orange(context)),
            ),
          if (result.warnings.isNotEmpty) ...[
            const SizedBox(height: 8),
            CopyableReasons(title: 'Причины', items: result.warnings),
          ],
        ],
      ),
    );
  }

  Widget _buildBottomBar(bool canCreate) {
    final isFile = _mode == _Mode.fromFile;
    final isClear = _mode == _Mode.clear;
    final count = isFile ? _fileRowsCount : _plannedCount;
    final summary = isClear
        ? 'выбрано домов $_selectedCount • '
            'счетов к удалению $_selectedAccountsCount'
        : isFile
            ? (_parsed == null
                ? 'Файл не выбран'
                : 'строк $count'
                    '${_parsed!.multiHouse ? ', домов ${_parsed!.addresses.length}' : ''}')
            : 'выбрано домов $_selectedCount • к созданию $count';

    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        border: Border(
          top: BorderSide(color: AppTheme.glassBorder(context), width: 0.75),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Center(
          heightFactor: 1,
          child: IosAdaptiveBody(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_busy) const LinearProgressIndicator(minHeight: 2),
                  if (_busy) const SizedBox(height: 8),
                  Text(
                    summary,
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).colorScheme.onSurface.withAlpha(145),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      // Пробный расчёт — до записи: создание тысяч счетов
                      // стоит показать числом, а не «создано 4800, упс».
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _canRun
                              ? (isClear ? _clearPreview : _preview)
                              : null,
                          icon: const Icon(Icons.calculate_outlined, size: 18),
                          label: const Text('Проверить'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: _canRun && (isClear || canCreate)
                              ? (isClear ? _clear : _create)
                              : null,
                          style: isClear
                              ? FilledButton.styleFrom(
                                  backgroundColor: AppTheme.red(context))
                              : isFile && _replaceExisting
                                  ? FilledButton.styleFrom(
                                      backgroundColor: AppTheme.orange(context))
                                  : null,
                          icon: Icon(
                            isClear
                                ? Icons.delete_sweep_rounded
                                : isFile && _replaceExisting
                                    ? Icons.swap_horiz_rounded
                                    : Icons.playlist_add_rounded,
                            size: 18,
                          ),
                          label: Text(
                            isClear
                                ? 'Удалить'
                                : isFile && _replaceExisting
                                    ? 'Заменить'
                                    : 'Создать',
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _sectionTitle(String text, {String? hint}) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              text.toUpperCase(),
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.5,
                color: Theme.of(context).colorScheme.onSurface.withAlpha(140),
              ),
            ),
            if (hint != null) ...[
              const SizedBox(height: 4),
              Text(
                hint,
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurface.withAlpha(130),
                ),
              ),
            ],
          ],
        ),
      );
}

/// Готовые наборы выбора — чаще всего нужен первый.
enum _Preset { withoutAccounts, all, none }

/// Котельные раскрыты сразу: иначе оператор видит список свёрнутых
/// заголовков и не понимает, что отмечено внутри.
const groupsExpandedByDefault = true;

class _BulkHousePicker extends StatefulWidget {
  final List<BulkHouse> houses;
  const _BulkHousePicker(this.houses);

  @override
  State<_BulkHousePicker> createState() => _BulkHousePickerState();
}

class _BulkHousePickerState extends State<_BulkHousePicker> {
  late List<BulkHouse> _matches = widget.houses;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _search(String text) {
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 220), () {
      if (!mounted) return;
      final search = AddressSearchQuery(text);
      setState(() {
        _matches = search.isEmpty ? widget.houses : search.ranked(
          widget.houses, (h) => h.name,
          extra: (h) => [h.boilerHouseName],
          identifiers: (h) => [h.cadastralNumber],
        );
      });
    });
  }

  @override
  Widget build(BuildContext context) => FractionallySizedBox(
    heightFactor: .8,
    child: Column(children: [
      const IosSheetHeader(title: 'Дом для строк без адреса'),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: TextField(
          onChanged: _search,
          decoration: const InputDecoration(hintText: 'Адрес, котельная, кадастр'),
        ),
      ),
      Expanded(child: ListView.builder(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        itemCount: _matches.length,
        itemBuilder: (_, i) => ListTile(
          title: Text(_matches[i].name),
          onTap: () => Navigator.pop(context, _matches[i]),
        ),
      )),
    ]),
  );
}
