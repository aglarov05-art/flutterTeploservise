import 'dart:async';
import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/import_policy_models.dart';
import '../../providers/connectivity_provider.dart';
import '../../services/offline_mutation_router.dart';
import 'offline_import_checks.dart';
import '../../models/permission_key.dart';
import '../../services/account_dossier_360_service.dart';
import '../../services/accounts_bulk_service.dart';
import '../../services/base_api_service.dart';
import '../../services/snapshot_pagination.dart';
import '../../services/data_import_service.dart';
import '../../services/data_sync_service.dart';
import '../../services/file_export_helper.dart';
import '../../services/import_center_service.dart';
import '../../services/import_xls_service.dart';
import '../../services/permission_service.dart';
import '../../services/sync_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/error_message_mapper.dart';
import '../../utils/gis_dictionaries.dart';
import '../../utils/network_errors.dart' show isNetworkError;
import '../../utils/realtime_screen_mixin.dart';
import '../../utils/upload_file.dart';
import '../../widgets/copyable_reasons.dart';
import '../../widgets/debt_backfill_dialog.dart';
import '../../widgets/field_update_policy_card.dart';
import '../../widgets/gis_appeal_sync.dart';
import '../../widgets/import_preview_manager.dart';
import '../../widgets/ios_ui.dart';
import '../../widgets/meters/meter_gis_exchange_sheet.dart';
import '../operation_jobs_screen.dart';
import '../receipt_diagnostics_screen.dart';
import '../receipt_reconcile_screen.dart';
import '../../widgets/missing_house_policy_card.dart';
import '../../widgets/month_year_picker_dialog.dart';
import '../../widgets/registry_name_field.dart';
import '../address_compare_screen.dart' if (dart.library.js_interop) '../web_modules.dart' show AddressCompareScreen;

/// Единый центр массовой загрузки данных:
///   Шаг 1: Жилой фонд (МКД)
///   Шаг 2: Лицевые счета (таблица Excel или шаблон ЛС ГИС)
///   Шаг 3: Портал ГИС ЖКХ (ОЖФ/ЕЛС/ЛС + сверка, доп. шаблоны ПД/квитирования)
///   Шаг 4: Биллинг XLS (`baosna` + `2BD9GISTOODN`, начисления и тарифы)
///   Вкладка 5: Миграция / Прежняя БД (JSON / ZIP дамп)
class ImportCenterScreen extends ConsumerStatefulWidget {
  final ImportScenario initialScenario;
  final String initialGisExtraKind;
  final bool lockedSingleScenario;
  final String? customTitle;
  final int? lockedLocationId;
  final String? lockedLocationName;
  final int? initialBoilerHouseId;
  final List<UploadFile>? initialFiles;
  final UploadFile? initialXlsFile2;
  final DateTime? initialPeriod;

  const ImportCenterScreen({
    super.key,
    this.initialScenario = ImportScenario.mkdTemplate,
    this.initialGisExtraKind = 'pd',
    this.lockedSingleScenario = false,
    this.customTitle,
    this.lockedLocationId,
    this.lockedLocationName,
    this.initialBoilerHouseId,
    this.initialFiles,
    this.initialXlsFile2,
    this.initialPeriod,
  });

  @override
  ConsumerState<ImportCenterScreen> createState() => _ImportCenterScreenState();
}

class _ImportCenterScreenState extends ConsumerState<ImportCenterScreen>
    with RealtimeScreenMixin<ImportCenterScreen> {
  static const _houseRowsShown = 20;
  late ImportScenario _scenario;
  late String _gisExtraKind;

  ImportPolicySchema _schema = ImportPolicySchema.fallback();
  ImportOverviewStats? _overview;
  List<BoilerHouseOption> _boilerHouses = const [];

  final Map<String, ImportUpdatePolicy> _policiesByScenario = {};
  final Map<String, List<SavedPolicyProfile>> _profilesByScenario = {};

  final Map<String, UploadFile> _files = {};
  UploadFile? _xlsFile2;

  // Общие параметры
  final _scrollController = ScrollController();
  final _activeStepKey = GlobalKey();
  final _gisKindFieldKey = GlobalKey<FormFieldState<String>>();
  int? _selectedBoilerHouseId;
  final _registryName = TextEditingController();

  // Параметры Шага 2 (таблица ЛС)
  final _numberTemplate = TextEditingController(text: '{house}-{apt}');
  final _jkuTemplate = TextEditingController();
  final String _premisesType = gisPremisesTypes.first;
  final String _accountType = gisAccountTypes.first;
  bool _preferFileNumbers = true;
  bool _replaceExisting = false;

  // Параметры Шага 4 (XLS)
  DateTime _selectedPeriod =
      DateTime(DateTime.now().year, DateTime.now().month, 1);
  bool _periodAutoDetected = false;
  String? _autoDetectedFromFilename;
  String? _autoDetectedSourceLabel;
  String _tariffService = 'auto';
  String _tariffServiceOdn = 'auto';
  bool _autoBackfill = false;
  bool _autoBackfillTouchedByUser = false;
  XlsInspectResult? _xlsInspect;
  bool _inspectingXls = false;
  String? _autoSwapNotice;

  // Параметры Миграции БД
  ImportPreview? _dumpPreview;

  // Выполнение и результаты
  bool _busy = false;
  bool _busyDryRun = false;
  bool _busyReconcileOnly = false;
  bool _enrichingAppeals = false;
  ({String text, bool error})? _appealsStatus;
  final _uploadProgress = ValueNotifier<double>(0);
  String? _error;
  String? _unconfirmedMkdStart;
  ImportExecutionResult? _result;
  String? _lastDryRunSignature;
  ItemOverrides _itemOverrides = const ItemOverrides();

  static const _tariffItems = <DropdownMenuItem<String>>[
    DropdownMenuItem(value: 'auto', child: Text('Определить автоматически')),
    DropdownMenuItem(value: 'off', child: Text('Не заводить тарифы')),
    DropdownMenuItem(value: 'maintenance', child: Text('Техобслуживание')),
    DropdownMenuItem(value: 'heating', child: Text('Отопление')),
    DropdownMenuItem(value: 'hot_water', child: Text('ГВС')),
    DropdownMenuItem(value: 'waste', child: Text('ТБО')),
    DropdownMenuItem(value: 'odn_electricity', child: Text('ОДН электричество')),
    DropdownMenuItem(value: 'odn_water', child: Text('ОДН вода')),
  ];

  static const _gisExtraKinds = <(String, String)>[
    ('pd', 'Платёжные документы (ПД)'),
    ('kvit', 'Квитирование'),
    ('notices', 'Извещения о внесении платы'),
    ('appeals', 'Обращения граждан'),
  ];

  @override
  void initState() {
    super.initState();
    _scenario = widget.initialScenario;
    _gisExtraKind = widget.initialGisExtraKind;
    _selectedBoilerHouseId = widget.initialBoilerHouseId;
    if (widget.initialPeriod != null) {
      final p = widget.initialPeriod!;
      _selectedPeriod = DateTime(p.year, p.month, 1);
    }
    if (widget.initialFiles != null) {
      for (final f in widget.initialFiles!) {
        _files[f.key] = f;
      }
    }
    _xlsFile2 = widget.initialXlsFile2;
    if (widget.initialPeriod == null &&
        _scenario == ImportScenario.billingXls &&
        _files.isNotEmpty) {
      _applyAutoPeriodFromMainXls();
    }
    _policiesByScenario[_scenario.scenarioTag] = _defaultPolicyFor(_scenario);
    _bootstrap();
    subscribeRealtime(
      {
        'payment_document',
        'account',
        'saved_location',
        'boiler_house',
        'tariff',
        'system',
      },
      onEvents: (_) {
        if (!_busy && !_busyDryRun && !_busyReconcileOnly) {
          _loadOverview();
          _loadBoilerHouses();
        }
      },
      readsFromServer: true,
    );
  }

  void _applyAutoPeriodFromMainXls() {
    if (_scenario != ImportScenario.billingXls || _files.isEmpty) {
      _periodAutoDetected = false;
      _autoDetectedFromFilename = null;
      _autoDetectedSourceLabel = null;
      return;
    }
    final mainName = _files.values.first.name;
    final detected = tryParseBaosnaPeriodFromFilename(mainName);
    if (detected != null) {
      _selectedPeriod = detected;
      _periodAutoDetected = true;
      _autoDetectedFromFilename = mainName;
      _autoDetectedSourceLabel = 'Авто из файла «$mainName»';
    } else {
      _periodAutoDetected = false;
      _autoDetectedFromFilename = null;
      _autoDetectedSourceLabel = null;
    }
  }

  Future<void> _inspectSelectedXlsFiles({bool allowAutoPeriod = true}) async {
    if (_scenario != ImportScenario.billingXls) return;
    final mainFile = _files.values.firstOrNull;
    final secondFile = _xlsFile2;
    if (mainFile == null && secondFile == null) {
      if (mounted) {
        setState(() {
          _xlsInspect = null;
          _inspectingXls = false;
          _autoSwapNotice = null;
        });
      }
      return;
    }
    if (mounted) {
      setState(() => _inspectingXls = true);
    }
    final res = await ref.read(importCenterServiceProvider).inspectXls(
          file: mainFile,
          file2: secondFile,
          selectedPeriod: _periodStr,
        );
    if (!mounted || _scenario != ImportScenario.billingXls ||
        !identical(mainFile, _files.values.firstOrNull) || !identical(secondFile, _xlsFile2)) {
      return;
    }
    if (res == null) {
      setState(() => _inspectingXls = false);
      return;
    }

    String? swapNote;
    setState(() {
      _inspectingXls = false;
      _xlsInspect = res;

      // Авто-исправление перепутанных слотов (2BD9 в основном слоте / baosna во втором).
      if (res.swappedFiles) {
        if (res.fileKind == 'bd9' &&
            res.file2Kind == 'baosna' &&
            mainFile != null &&
            secondFile != null) {
          _files
            ..clear()
            ..[secondFile.key] = secondFile;
          _xlsFile2 = mainFile;
          swapNote =
              'Файлы автоматически расставлены по местам: «${secondFile.name}» → оборотка baosna, «${mainFile.name}» → реестр оплат 2BD9.';
        } else if (res.fileKind == 'bd9' &&
            secondFile == null &&
            mainFile != null) {
          _files.clear();
          _xlsFile2 = mainFile;
          swapNote =
              '«${mainFile.name}» распознан как реестр оплат (2BD9) и перенесён во второй слот. Теперь выберите основной файл baosna.';
        } else if (res.file2Kind == 'baosna' &&
            mainFile == null &&
            secondFile != null) {
          _files[secondFile.key] = secondFile;
          _xlsFile2 = null;
          swapNote =
              '«${secondFile.name}» распознан как оборотка baosna и перенесён в основной слот.';
        }
      }
      _autoSwapNotice = swapNote;

      // Авто-подстановка истинного периода из шапки/дат оплат 2BD9/преемственности сальдо БД.
      if (allowAutoPeriod && res.detectedPeriod != null) {
        _selectedPeriod = res.detectedPeriod!;
        _periodAutoDetected = true;
        _autoDetectedFromFilename = _files.values.firstOrNull?.name;
        _autoDetectedSourceLabel = 'Авто ${res.detectedSourceLabel}';
      }

      // Авто-включение раскладки входящего долга при первичной загрузке первого периода.
      if (!_autoBackfillTouchedByUser) {
        _autoBackfill = res.recommendedAutoBackfill;
      }
      if (swapNote != null) {
        _registryName.clear();
        _invalidatePreview();
      }
    });
  }

  @override
  void dispose() {
    _uploadProgress.dispose();
    _scrollController.dispose();
    _numberTemplate.dispose();
    _jkuTemplate.dispose();
    _registryName.dispose();
    super.dispose();
  }

  ImportUpdatePolicy _defaultPolicyFor(ImportScenario sc) {
    final preset = _schema.presetById(sc.defaultPresetId);
    final base = preset?.policy ?? const ImportUpdatePolicy();
    return switch (sc) {
      ImportScenario.mkdTemplate => base.copyWith(
          missing: base.missing.copyWith(
            createMissingHouses: true,
            requireBoilerHouseForNewHouse: false,
            createMissingAccounts: false,
          ),
        ),
      ImportScenario.gisPortalBundle => base.copyWith(
          missing: base.missing.copyWith(
            createMissingHouses: false,
            requireBoilerHouseForNewHouse: true,
            createMissingAccounts: false,
          ),
        ),
      _ => base.copyWith(
          missing: base.missing.copyWith(
            createMissingHouses: false,
            requireBoilerHouseForNewHouse: true,
            createMissingAccounts: true,
          ),
        ),
    };
  }

  ImportUpdatePolicy get _currentPolicy =>
      _policiesByScenario[_scenario.scenarioTag] ??
      _defaultPolicyFor(_scenario);

  List<SavedPolicyProfile> get _currentProfiles =>
      _profilesByScenario[_scenario.scenarioTag] ?? const [];

  void _invalidatePreview({bool clearOverrides = true}) {
    _result = null;
    _unconfirmedMkdStart = null;
    _appealsStatus = null;
    _lastDryRunSignature = null;
    if (clearOverrides) {
      _itemOverrides = const ItemOverrides();
    }
  }

  /// Подпись актуальной комбинации файлов, периода и параметров импорта.
  /// Намеренно не включает per-house `houseBoilerMap` и `itemOverrides`,
  /// которые уточняются внутри уже открытого предпросмотра Dry-Run.
  String _buildDryRunSignature(ImportUpdatePolicy policy) {
    final fileKeys = _files.keys.toList()..sort();
    final basePolicyJson = policy
        .copyWith(
          missing: policy.missing.copyWith(houseBoilerMap: const {}),
          clearItemOverrides: true,
        )
        .toJsonString();
    return [
      _scenario.name,
      fileKeys.join('|'),
      _xlsFile2?.key ?? '',
      _periodStr,
      _tariffService,
      _tariffServiceOdn,
      '$_autoBackfill',
      '${_selectedBoilerHouseId ?? ''}',
      _gisExtraKind,
      '$_preferFileNumbers',
      '$_replaceExisting',
      _numberTemplate.text.trim(),
      _jkuTemplate.text.trim(),
      if (_supportsRegistryName) _registryName.text.trim(),
      basePolicyJson,
    ].join('::');
  }

  void _setPolicy(
    ImportUpdatePolicy next, {
    bool persist = true,
    bool invalidateResult = true,
  }) {
    final tag = _scenario.scenarioTag;
    setState(() {
      _policiesByScenario[tag] = next;
      if (invalidateResult) {
        _invalidatePreview();
      }
    });
    if (persist) {
      ref.read(importPolicyStorageProvider).saveLastPolicy(tag, next);
    }
  }

  Future<void> _bootstrap() async {
    await Future.wait([
      _loadBoilerHouses(),
      _loadSchema(),
      _loadOverview(),
      _loadSavedForScenario(_scenario),
      if (_scenario == ImportScenario.billingXls &&
          (_files.isNotEmpty || _xlsFile2 != null))
        _inspectSelectedXlsFiles(allowAutoPeriod: widget.initialPeriod == null),
    ]);
  }

  Future<void> _loadSchema() async {
    try {
      final loaded =
          await ref.read(importCenterServiceProvider).getPolicySchema();
      if (!mounted) return;
      setState(() => _schema = loaded);
    } catch (_) {
      // Используем встроенный fallback.
    }
  }

  Future<void> _loadOverview() async {
    try {
      final stats =
          await ref.read(importCenterServiceProvider).getStatusOverview();
      if (!mounted) return;
      setState(() => _overview = stats);
    } catch (_) {
      // Необязательный индикатор.
    }
  }

  Future<void> _loadBoilerHouses() async {
    try {
      final rows = await readDirectoryRows(
        ref.read(dioProvider),
        '/boiler-houses/',
        isCurrent: () => mounted,
      );
      final list = rows
          .map(
            (e) => BoilerHouseOption(
              id: (e['id'] as num).toInt(),
              name: e['address']?.toString() ?? 'Котельная #${e['id']}',
            ),
          )
          .toList()
        ..sort((a, b) => a.name.compareTo(b.name));
      if (!mounted) return;
      setState(() {
        _boilerHouses = list;
        if (_selectedBoilerHouseId == null && list.length == 1) {
          _selectedBoilerHouseId = list.first.id;
        }
      });
    } catch (_) {
      // Ошибку списка котельных не считаем фатальной.
    }
  }

  Future<void> _loadSavedForScenario(ImportScenario sc) async {
    final tag = sc.scenarioTag;
    final storage = ref.read(importPolicyStorageProvider);
    final last = await storage.loadLastPolicy(tag);
    final profiles = await storage.loadProfiles(scenarioTag: tag);
    if (!mounted) return;
    setState(() {
      _profilesByScenario[tag] = profiles;
      if (last != null) {
        _policiesByScenario[tag] = last;
      } else {
        _policiesByScenario.putIfAbsent(tag, () => _defaultPolicyFor(sc));
      }
    });
  }

  Future<bool> _confirmSourceChange(String destination) async {
    if (_files.isEmpty && _xlsFile2 == null && _result == null && _dumpPreview == null) {
      return true;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('Сменить источник импорта?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('При переходе к «$destination» выбор файлов и результаты проверки будут сброшены. Исходные файлы останутся на устройстве.'),
            const SizedBox(height: 8),
            for (final file in _files.values) Text('• ${file.name}'),
            if (_xlsFile2 != null) Text('• ${_xlsFile2!.name}'),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Перейти')),
        ],
      ),
    );
    return confirmed == true;
  }

  Future<void> _switchScenario(ImportScenario next) async {
    if (_busy || next == _scenario) return;
    if (!await _confirmSourceChange(next.title) || !mounted || _busy) return;
    setState(() {
      _scenario = next;
      _inspectingXls = false;
      _files.clear();
      _registryName.clear();
      _xlsFile2 = null;
      _periodAutoDetected = false;
      _autoDetectedFromFilename = null;
      _autoDetectedSourceLabel = null;
      _autoBackfill = false;
      _autoBackfillTouchedByUser = false;
      _xlsInspect = null;
      _autoSwapNotice = null;
      _dumpPreview = null;
      _invalidatePreview();
      _error = null;
      _replaceExisting = false;
      _policiesByScenario.putIfAbsent(
        next.scenarioTag,
        () => _defaultPolicyFor(next),
      );
    });
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
    _revealActiveStep();
    _loadSavedForScenario(next);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _revealActiveStep();
  }

  void _revealActiveStep() {
    if (widget.lockedSingleScenario) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final chip = _activeStepKey.currentContext;
      if (!mounted || chip == null) return;
      // У переносимой строки шагов (Wrap) нет горизонтальной прокрутки.
      Scrollable.maybeOf(chip, axis: Axis.horizontal)?.position.ensureVisible(
        chip.findRenderObject()!,
        alignment: 0.85,
      );
    });
  }

  String _boilerName(int? id) {
    if (id == null) return 'не выбрана';
    for (final bh in _boilerHouses) {
      if (bh.id == id) return bh.name;
    }
    return 'Котельная #$id';
  }

  List<String> get _allowedExtensions => switch (_scenario) {
        ImportScenario.accountsTable => const ['xlsx', 'xlsm'],
        ImportScenario.billingXls => const ['xls', 'xlsx'],
        ImportScenario.legacyMigration => const ['json', 'zip'],
        _ => const ['xlsx', 'xlsm', 'zip'],
      };

  Future<void> _pickFiles() async {
    try {
      final multiple = _scenario == ImportScenario.gisPortalBundle;
      final picked = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: _allowedExtensions,
        allowMultiple: multiple,
        withData: kIsWeb,
      );
      if (!mounted || picked == null || picked.files.isEmpty) return;

      setState(() {
        if (!multiple) {
          _files.clear();
          _registryName.clear();
        }
        for (final pf in picked.files) {
          final upload = UploadFile.fromPlatformFile(pf);
          if (upload != null) _files[upload.key] = upload;
        }
        if (_scenario == ImportScenario.billingXls) {
          _applyAutoPeriodFromMainXls();
        }
        _invalidatePreview();
        _dumpPreview = null;
        _error = (_scenario == ImportScenario.gisPortalBundle &&
                _files.length > 3)
            ? 'Выгрузок портала не больше трёх — уберите лишние'
            : null;
      });

      if (_scenario == ImportScenario.legacyMigration && _files.isNotEmpty) {
        await _loadDumpPreview(_files.values.first);
      } else if (_scenario == ImportScenario.billingXls && _files.isNotEmpty) {
        await _inspectSelectedXlsFiles(allowAutoPeriod: true);
      }
    } catch (e) {
      if (mounted) setState(() => _error = 'Ошибка выбора файла: $e');
    }
  }

  Future<void> _pickXlsFile2() async {
    try {
      final picked = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['xls', 'xlsx'],
        withData: kIsWeb,
      );
      final pf = picked?.files.single;
      final upload = pf != null ? UploadFile.fromPlatformFile(pf) : null;
      if (!mounted || upload == null) return;
      setState(() {
        _xlsFile2 = upload;
        _invalidatePreview();
        _error = null;
      });
      await _inspectSelectedXlsFiles(allowAutoPeriod: !_periodAutoDetected);
    } catch (e) {
      if (mounted) setState(() => _error = 'Ошибка выбора второго файла: $e');
    }
  }

  Future<void> _loadDumpPreview(UploadFile file) async {
    if (ref.read(isOfflineProvider)) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final preview =
          await ref.read(dataImportServiceProvider).previewUpload(file);
      if (!mounted) return;
      setState(() => _dumpPreview = preview);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = _errorText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _downloadAccountsTemplate() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final data = await ref
          .read(accountsBulkServiceProvider)
          .downloadTemplateBytes(prefill: true);
      await FileExportHelper.exportBytes(
        bytes: data.bytes,
        fileName: data.fileName,
        mimeType:
            'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        subject: 'Шаблон лицевых счетов',
      );
    } catch (e) {
      if (mounted) setState(() => _error = _errorText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _selectPeriod() async {
    final picked = await showMonthYearPickerDialog(
      context: context,
      initialDate: _selectedPeriod,
      firstYear: 2020,
      lastYear: 2035,
      title: 'Период начислений (месяц)',
    );
    if (mounted && picked != null) {
      setState(() {
        _selectedPeriod = DateTime(picked.year, picked.month, 1);
        _periodAutoDetected = false;
        _autoDetectedFromFilename = null;
        _autoDetectedSourceLabel = null;
        _invalidatePreview();
      });
      if (_scenario == ImportScenario.billingXls &&
          (_files.isNotEmpty || _xlsFile2 != null)) {
        await _inspectSelectedXlsFiles(allowAutoPeriod: false);
      }
    }
  }

  /// Локальная (до отправки на сервер) сверка имён файлов `baosnaMMYY` / `BD9GISTOMM` с выбранным периодом.
  List<XlsDiagnosticItem> _buildClientSideXlsMismatches() {
    if (_scenario != ImportScenario.billingXls) return const [];
    final out = <XlsDiagnosticItem>[];
    final selectedMmYyyy =
        '${_selectedPeriod.month.toString().padLeft(2, '0')}.${_selectedPeriod.year}';

    final mainFile = _files.values.firstOrNull;
    if (mainFile != null) {
      final detected = tryParseBaosnaPeriodFromFilename(mainFile.name);
      if (detected != null &&
          (detected.year != _selectedPeriod.year ||
              detected.month != _selectedPeriod.month)) {
        final detMmYyyy =
            '${detected.month.toString().padLeft(2, '0')}.${detected.year}';
        out.add(
          XlsDiagnosticItem(
            code: 'BAOSNA_FILENAME_PERIOD_MISMATCH',
            severity: 'critical',
            title: 'Период не совпадает с именем файла baosna',
            message:
                'Файл «${mainFile.name}» относится к $detMmYyyy (${formatMonthYearRu(detected)}), а выбран период $selectedMmYyyy.',
            details: {
              'filename': mainFile.name,
              'detected_year': detected.year,
              'detected_month': detected.month,
            },
          ),
        );
      }
    }

    final file2 = _xlsFile2;
    if (file2 != null) {
      final bd9Month = tryParseBd9MonthFromFilename(file2.name);
      if (bd9Month != null && bd9Month != _selectedPeriod.month) {
        final mmStr = bd9Month.toString().padLeft(2, '0');
        out.add(
          XlsDiagnosticItem(
            code: 'BD9_FILENAME_MONTH_MISMATCH',
            severity: 'critical',
            title: 'Месяц файла оплат не совпадает с периодом',
            message:
                'В имени файла оплат «${file2.name}» указан месяц $mmStr, но выбран период $selectedMmYyyy.',
            details: {
              'filename': file2.name,
              'detected_month': bd9Month,
            },
          ),
        );
      }
    }
    return out;
  }

  /// Предлагаемый период для быстрого выравнивания по имени файла.
  DateTime? _suggestedPeriodFromFilenames() {
    if (_scenario != ImportScenario.billingXls) return null;
    final mainFile = _files.values.firstOrNull;
    if (mainFile != null) {
      final detected = tryParseBaosnaPeriodFromFilename(mainFile.name);
      if (detected != null &&
          (detected.year != _selectedPeriod.year ||
              detected.month != _selectedPeriod.month)) {
        return detected;
      }
    }
    final file2 = _xlsFile2;
    if (file2 != null) {
      final bd9Month = tryParseBd9MonthFromFilename(file2.name);
      if (bd9Month != null && bd9Month != _selectedPeriod.month) {
        return DateTime(_selectedPeriod.year, bd9Month, 1);
      }
    }
    return null;
  }

  String get _periodStr =>
      '${_selectedPeriod.year}-${_selectedPeriod.month.toString().padLeft(2, '0')}-01';

  bool get _isAppealsImport =>
      _scenario == ImportScenario.gisExtraTemplates && _gisExtraKind == 'appeals';

  bool get _supportsDryRun => !_isAppealsImport;

  bool get _supportsRegistryName => switch (_scenario) {
        ImportScenario.mkdTemplate ||
        ImportScenario.gisAccountsTemplate ||
        ImportScenario.accountsTable ||
        ImportScenario.gisPortalBundle ||
        ImportScenario.billingXls => true,
        ImportScenario.gisExtraTemplates ||
        ImportScenario.legacyMigration => false,
      };

  void _showQueuedCheck() {
    setState(() {
      _busy = _busyDryRun = false;
      _invalidatePreview();
    });
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
      content: Text('Файлы сохранены. После подключения проверка запустится автоматически. Результат появится здесь.'),
    ));
  }

  Future<ImportExecutionResult?> _run({
    required bool dryRun,
    bool reconcileOnly = false,
    bool confirmPeriodMismatch = false,
    bool confirmOverwriteCashierOps = false,
    bool preserveCashierOpsAccounts = false,
    bool skipConfirm = false,
    ItemOverrides? overridesOverride,
  }) async {
    if (_busy) return null;
    if (_files.isEmpty) {
      setState(() => _error = 'Выберите файл для загрузки');
      return null;
    }
    if (_scenario == ImportScenario.gisPortalBundle && _files.length > 3) {
      setState(() => _error = 'За раз принимается не больше трёх файлов');
      return null;
    }
    final activeOverrides = overridesOverride ?? _itemOverrides;
    final policy = _currentPolicy.copyWith(
      itemOverrides: activeOverrides.isNotEmpty ? activeOverrides : null,
      clearItemOverrides: activeOverrides.isEmpty,
    );

    final hasOverrideHouseBoiler = activeOverrides.missingHouseActions.values
        .any((a) => a.isCreate && a.boilerHouseId != null);

    // Проверка требования котельной при автосоздании домов (вне dry_run / reconcileOnly).
    if (!dryRun &&
        !reconcileOnly &&
        policy.missing.createMissingHouses &&
        policy.missing.requireBoilerHouseForNewHouse &&
        _selectedBoilerHouseId == null &&
        policy.missing.houseBoilerMap.isEmpty &&
        !hasOverrideHouseBoiler) {
      setState(() {
        _error = 'Для автосоздания отсутствующих домов выберите котельную';
      });
      return null;
    }

    if (_scenario == ImportScenario.gisExtraTemplates &&
        _gisExtraKind == 'appeals' &&
        _selectedBoilerHouseId == null) {
      setState(() => _error = 'Для загрузки обращений выберите котельную');
      return null;
    }

    Future<ImportExecutionResult> callExecute({
      required bool isDryRun,
      required bool isReconcileOnly,
    }) =>
        ref.read(importCenterServiceProvider).execute(
              scenario: _scenario,
              files: _files.values.toList(),
              policy: policy,
              dryRun: isDryRun,
              boilerHouseId: _selectedBoilerHouseId,
              forceLocationId: widget.lockedLocationId,
              registryName: _supportsRegistryName && !isReconcileOnly
                  ? _registryName.text
                  : null,
              numberTemplate: _numberTemplate.text.trim().isEmpty
                  ? '{house}-{apt}'
                  : _numberTemplate.text.trim(),
              jkuTemplate: _jkuTemplate.text.trim().isEmpty
                  ? null
                  : _jkuTemplate.text.trim(),
              premisesType: _premisesType,
              accountType: _accountType,
              preferFileNumbers: _preferFileNumbers,
              replaceExisting: _replaceExisting,
              reconcile: true,
              reconcileOnly: isReconcileOnly,
              gisExtraKind: _gisExtraKind,
              xlsFile2: _xlsFile2,
              periodDate: _periodStr,
              tariffService: _tariffService,
              tariffServiceOdn: _tariffServiceOdn,
              confirmPeriodMismatch: confirmPeriodMismatch,
              confirmOverwriteCashierOps: confirmOverwriteCashierOps,
              preserveCashierOpsAccounts: preserveCashierOpsAccounts,
              autoBackfill: _autoBackfill,
              onSendProgress: (sent, total) {
                if (total > 0 && mounted) {
                  _uploadProgress.value = (sent / total).clamp(0.0, 1.0);
                }
              },
            );

    final runSignature = _buildDryRunSignature(policy);

    // Перед реальной записью XLS выполняем автопроверку (preflight dry-run),
    // если Dry-Run для актуальной комбинации файлов/периода/параметров ещё не выполнялся.
    if (!dryRun &&
        !reconcileOnly &&
        _scenario == ImportScenario.billingXls &&
        (_result == null ||
            !_result!.dryRun ||
            _lastDryRunSignature != runSignature)) {
      setState(() {
        _busy = true;
        _busyDryRun = true;
        _busyReconcileOnly = false;
        _uploadProgress.value = 0;
        _error = null;
      });
      try {
        final preflight = await callExecute(
          isDryRun: true,
          isReconcileOnly: false,
        );
        if (!mounted) return null;
        if (preflight.raw[offlineQueuedExtraKey] == true) {
          _showQueuedCheck();
          return null;
        }
        setState(() {
          _result = preflight;
          _lastDryRunSignature = runSignature;
          _busy = false;
          _busyDryRun = false;
        });
      } on DioException catch (e) {
        final data = e.response?.data;
        if (data is Map<String, dynamic> &&
            data['error_code'] == 'MISSING_DEPENDENCY') {
          if (mounted) {
            setState(() {
              _busy = false;
              _busyDryRun = false;
            });
            _showMissingDependencyDialog(
              data['package_name']?.toString() ?? 'xlrd',
            );
          }
          return null;
        }
        if (mounted) {
          setState(() {
            _busy = false;
            _busyDryRun = false;
            _error = _errorText(e);
          });
        }
        return null;
      } catch (e) {
        if (mounted) {
          setState(() {
            _busy = false;
            _busyDryRun = false;
            _error = _errorText(e);
          });
        }
        return null;
      }
    }

    // Собираем критические предупреждения XLS (клиентские + серверная диагностика).
    final criticalByCode = <String, XlsDiagnosticItem>{};
    for (final item in _buildClientSideXlsMismatches()) {
      criticalByCode[item.code] = item;
    }
    for (final item in _result?.xlsDiagnostics?.criticalItems ?? const <XlsDiagnosticItem>[]) {
      criticalByCode[item.code] = item;
    }
    final criticalDiagnostics = criticalByCode.values.toList();

    final appealSync = _isAppealsImport ? GisAppealSync(ref) : null;
    // Подтверждение перед реальной записью при overwrite / автосоздании домов / replace / критич. XLS.
    if (!dryRun && !reconcileOnly && !skipConfirm) {
      final confirmed = await _confirmApplyIfNeeded(
        policy,
        criticalDiagnostics: criticalDiagnostics,
      );
      if (!mounted || !confirmed) return null;
    }
    if (appealSync != null && !appealSync.allowed(PermissionKey.dataImport)) {
      return null;
    }

    final startedAt = TimeOfDay.now();
    setState(() {
      _busy = true;
      _busyDryRun = dryRun;
      _busyReconcileOnly = reconcileOnly;
      _uploadProgress.value = 0;
      _appealsStatus = null;
      _error = null;
      _unconfirmedMkdStart = null;
    });

    try {
      final result = await callExecute(
        isDryRun: dryRun,
        isReconcileOnly: reconcileOnly,
      );
      if (!mounted) return result;
      if (appealSync != null && !appealSync.allowed(PermissionKey.dataImport)) {
        return null;
      }
      if (result.raw[offlineQueuedExtraKey] == true) {
        _showQueuedCheck();
        return null;
      }
      setState(() {
        _result = result;
        if (dryRun && !reconcileOnly) {
          _lastDryRunSignature = runSignature;
        } else if (!dryRun && !reconcileOnly) {
          _lastDryRunSignature = null;
          _itemOverrides = const ItemOverrides();
        }
      });

      if (!dryRun && !reconcileOnly) {
        if (appealSync != null) {
          appealSync.afterImport(result);
          return result;
        }
        _loadOverview();
        final scopes = ImportCenterService.reloadScopes(_scenario, result, policy);
        // Фоново очищаем локальный кэш и подтягиваем инкрементальный срез,
        // не блокируя отображение уже полученного результата импорта.
        final dataSync = ref.read(dataSyncServiceProvider);
        final sync = ref.read(syncServiceProvider);
        unawaited(
          Future<void>(() async {
            try {
              if (scopes != null) await dataSync.performSystemReload(scopes: scopes);
            } catch (_) {}
            await sync.incrementalSync();
          }),
        );
      }
      return result;
    } on DioException catch (e) {
      final data = e.response?.data;
      if (_scenario == ImportScenario.billingXls &&
          data is Map<String, dynamic> &&
          data['error_code'] == 'MISSING_DEPENDENCY') {
        if (mounted) {
          setState(() => _busy = false);
          _showMissingDependencyDialog(
            data['package_name']?.toString() ?? 'xlrd',
          );
        }
        return null;
      }
      if (_scenario == ImportScenario.billingXls &&
          e.response?.statusCode == 409 &&
          data is Map) {
        final rawDetail = data['detail'];
        final detailMap = rawDetail is Map
            ? Map<String, dynamic>.from(rawDetail)
            : Map<String, dynamic>.from(data);
        if (detailMap['code']?.toString() == 'IMPORT_PERIOD_MISMATCH') {
          if (mounted) {
            setState(() {
              _busy = false;
              _busyDryRun = false;
              _busyReconcileOnly = false;
            });
            await _handlePeriodMismatch409(detailMap);
          }
          return null;
        }
        if (detailMap['code']?.toString() == 'IMPORT_CASHIER_OPS_CONFLICT') {
          if (mounted) {
            setState(() {
              _busy = false;
              _busyDryRun = false;
              _busyReconcileOnly = false;
            });
            await _handleCashierOpsConflict409(detailMap);
          }
          return null;
        }
      }
      _reportImportError(e, dryRun: dryRun, startedAt: startedAt);
      return null;
    } catch (e) {
      _reportImportError(e, dryRun: dryRun, startedAt: startedAt);
      return null;
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _busyDryRun = false;
          _busyReconcileOnly = false;
        });
      }
    }
  }

  Future<void> _handlePeriodMismatch409(Map<String, dynamic> detail) async {
    final msg = detail['message']?.toString() ??
        'Выбранный период загрузки не совпадает с периодом в файле или датами оплат.';
    final suggestedStr = detail['suggested_period']?.toString();
    final suggestedDate =
        suggestedStr != null ? DateTime.tryParse(suggestedStr) : null;

    final choice = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        final orange = AppTheme.orange(ctx);
        return AlertDialog(
          key: const Key('import_period_mismatch_409_dialog'),
          title: Row(
            children: [
              Icon(Icons.event_busy_rounded, color: orange),
              const SizedBox(width: 8),
              const Expanded(
                child: Text('Несоответствие периода (409)'),
              ),
            ],
          ),
          content: SizedBox(
            width: 480,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(msg, style: const TextStyle(fontSize: 13)),
                const SizedBox(height: 10),
                Text(
                  'Выбранный период: ${formatMonthYearRu(_selectedPeriod)}',
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (suggestedDate != null)
                  Text(
                    'Предложенный сервером период: ${formatMonthYearRu(suggestedDate)} ($suggestedStr)',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: AppTheme.green(ctx),
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop('cancel'),
              child: const Text('Отмена'),
            ),
            OutlinedButton(
              key: const Key('import_409_confirm_mismatch_btn'),
              onPressed: () => Navigator.of(ctx).pop('confirm_current'),
              child: const Text('Подтвердить загрузку в текущий период'),
            ),
            if (suggestedDate != null)
              FilledButton(
                key: const Key('import_409_switch_period_btn'),
                onPressed: () => Navigator.of(ctx).pop('switch_suggested'),
                child: Text(
                  'Переключить на ${formatMonthYearRu(suggestedDate)} и импортировать',
                ),
              ),
          ],
        );
      },
    );

    if (!mounted) return;
    if (choice == 'switch_suggested' && suggestedDate != null) {
      setState(() {
        _selectedPeriod = DateTime(suggestedDate.year, suggestedDate.month, 1);
        _periodAutoDetected = true;
        _autoDetectedFromFilename = _files.values.firstOrNull?.name;
        _invalidatePreview();
      });
      await _run(
        dryRun: false,
        confirmPeriodMismatch: false,
        skipConfirm: true,
      );
    } else if (choice == 'confirm_current') {
      await _run(
        dryRun: false,
        confirmPeriodMismatch: true,
        skipConfirm: true,
      );
    }
  }

  Future<void> _handleCashierOpsConflict409(Map<String, dynamic> detail) async {
    final msg = detail['message']?.toString() ??
        'За выбранный период уже проведены кассовые операции.';
    final opsCount = (detail['operations_count'] as num?)?.toInt() ?? 0;
    final accsCount = (detail['affected_accounts_count'] as num?)?.toInt() ?? 0;
    final totalAmt = (detail['operations_total_amount'] as num?)?.toDouble() ?? 0.0;
    final samples = ((detail['sample_accounts'] as List?) ?? const [])
        .whereType<Map>()
        .take(5)
        .map((m) => m['account_number']?.toString() ?? '#${m['account_id']}')
        .toList();

    final choice = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        final red = AppTheme.red(ctx);
        final green = AppTheme.green(ctx);
        return AlertDialog(
          key: const Key('import_cashier_ops_409_dialog'),
          title: Row(
            children: [
              Icon(Icons.point_of_sale_rounded, color: red),
              const SizedBox(width: 8),
              const Expanded(
                child: Text('В периоде есть оплаты кассы (409)'),
              ),
            ],
          ),
          content: SizedBox(
            width: 500,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(msg, style: const TextStyle(fontSize: 13)),
                const SizedBox(height: 10),
                if (opsCount > 0)
                  Text(
                    'Затронуто: $accsCount ЛС · $opsCount операций на ${totalAmt.toStringAsFixed(2)} ₽',
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                if (samples.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Примеры ЛС: ${samples.join(', ')}',
                    style: const TextStyle(fontSize: 12),
                  ),
                ],
                const SizedBox(height: 10),
                Text(
                  'Рекомендуется сохранить ЛС с кассовыми операциями и обновить только остальные квартиры.',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: green,
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop('cancel'),
              child: const Text('Отмена'),
            ),
            OutlinedButton(
              key: const Key('import_409_overwrite_cashier_btn'),
              style: OutlinedButton.styleFrom(foregroundColor: red),
              onPressed: () => Navigator.of(ctx).pop('overwrite_all'),
              child: const Text('Перезаписать все ЛС'),
            ),
            FilledButton(
              key: const Key('import_409_preserve_cashier_btn'),
              onPressed: () => Navigator.of(ctx).pop('preserve_cashier'),
              child: const Text('Сохранить ЛС с кассой, обновить остальные'),
            ),
          ],
        );
      },
    );

    if (!mounted) return;
    if (choice == 'preserve_cashier') {
      await _run(
        dryRun: false,
        preserveCashierOpsAccounts: true,
        skipConfirm: true,
      );
    } else if (choice == 'overwrite_all') {
      await _run(
        dryRun: false,
        confirmOverwriteCashierOps: true,
        skipConfirm: true,
      );
    }
  }

  Future<bool> _confirmApplyIfNeeded(
    ImportUpdatePolicy policy, {
    List<XlsDiagnosticItem> criticalDiagnostics = const [],
  }) async {
    // Для обращений ImportCenterService не отправляет политику ПД и
    // использует fill_empty_only=false. Всегда подтверждаем реальную запись.
    if (_isAppealsImport) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          key: const ValueKey('import_apply_confirm_dialog'),
          scrollable: true,
          title: const Text('Загрузить обращения ГИС ЖКХ?'),
          content: Text(
            'Новые обращения появятся в журнале инцидентов. '
            'Выбранная котельная — ${_boilerName(_selectedBoilerHouseId)}.\n\n'
            'При повторной загрузке обновятся данные ГИС, заголовок и описание. '
            'Может измениться привязка к дому и лицевому счёту. '
            'Сохранённый ответ останется в карточке.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Загрузить')),
          ],
        ),
      );
      return confirmed == true;
    }

    final entities = _schema.entitiesForScenario(_scenario.scenarioTag);
    final counts = policy.countModes(entities);
    final hasOverwrite = counts.overwrite > 0;
    final createsHouses = policy.missing.createMissingHouses;
    final needsConfirm = hasOverwrite ||
        createsHouses ||
        _replaceExisting ||
        criticalDiagnostics.isNotEmpty ||
        _scenario == ImportScenario.legacyMigration;
    if (!needsConfirm) return true;

    final preview = _result;
    final plannedNewHouses = <(String, int?)>[];
    var plannedTotal = 0;
    if (createsHouses && preview != null && preview.dryRun) {
      if (preview.createdHousesTotal > 0) {
        plannedTotal = preview.createdHousesTotal;
        for (final h in preview.createdHouses.take(_houseRowsShown)) {
          final boiler = policy.missing.houseBoilerMap[h.addressKey] ??
              h.boilerHouseId ??
              _selectedBoilerHouseId;
          plannedNewHouses.add((h.address, boiler));
        }
      } else {
        plannedTotal = preview.missingHousesTotal;
        for (final m in preview.missingHouses.take(_houseRowsShown)) {
          final boiler = policy.missing.houseBoilerMap[m.addressKey] ??
              _selectedBoilerHouseId;
          plannedNewHouses.add((m.address, boiler));
        }
      }
    }
    final distinctBoilers = plannedNewHouses.map((e) => e.$2).toSet();
    final multiHouseSameBoiler = plannedTotal == plannedNewHouses.length &&
        distinctBoilers.length == 1 && distinctBoilers.first != null;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final orange = AppTheme.orange(ctx);
        final red = AppTheme.red(ctx);
        return AlertDialog(
          key: const ValueKey('import_apply_confirm_dialog'),
          title: Text(
            criticalDiagnostics.isNotEmpty
                ? 'Обнаружены критические несоответствия'
                : 'Подтвердите запись в базу',
          ),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Сценарий: ${_scenario.title}',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  if (_supportsRegistryName &&
                      _registryName.text.trim().isNotEmpty)
                    Text('Реестр «${_registryName.text.trim()}»'),
                  const SizedBox(height: 8),
                  if (criticalDiagnostics.isNotEmpty)
                    Container(
                      key: const ValueKey('confirm_xls_critical_diagnostics'),
                      padding: const EdgeInsets.all(10),
                      margin: const EdgeInsets.only(bottom: 10),
                      decoration: BoxDecoration(
                        color: red.withAlpha(24),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: red.withAlpha(110)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(Icons.error_outline_rounded, size: 18, color: red),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  'Автопроверка XLS нашла ошибки (${criticalDiagnostics.length}):',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                    color: red,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          for (final d in criticalDiagnostics)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 4),
                              child: Text(
                                '• ${d.title}: ${d.message}',
                                style: TextStyle(fontSize: 12, color: red),
                              ),
                            ),
                        ],
                      ),
                    ),
                  if (_replaceExisting)
                    Container(
                      padding: const EdgeInsets.all(10),
                      margin: const EdgeInsets.only(bottom: 8),
                      decoration: BoxDecoration(
                        color: red.withAlpha(24),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: red.withAlpha(90)),
                      ),
                      child: Text(
                        'Включена полная замена счетов домов из файла: отсутствующие в файле счета без платёжной истории будут удалены.',
                        style: TextStyle(fontSize: 12, color: red),
                      ),
                    ),
                  if (hasOverwrite)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        '• Полей в режиме «Перезаписать»: ${counts.overwrite}. Существующие значения этих реквизитов будут заменены данными из файла.',
                        style: const TextStyle(fontSize: 12.5),
                      ),
                    ),
                  if (createsHouses) ...[
                    if (plannedTotal > 1)
                      Container(
                        key: const ValueKey('confirm_multi_house_warning'),
                        padding: const EdgeInsets.all(10),
                        margin: const EdgeInsets.only(bottom: 8),
                        decoration: BoxDecoration(
                          color: orange.withAlpha(28),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: orange.withAlpha(110)),
                        ),
                        child: Text(
                          multiHouseSameBoiler
                              ? 'Все новые дома ($plannedTotal) будут привязаны к одной котельной (${_boilerName(distinctBoilers.first)}). Проверьте привязку перед загрузкой.'
                              : 'Новых домов по результатам проверки — $plannedTotal. Проверьте привязку котельных перед загрузкой.',
                          style: TextStyle(fontSize: 12, color: orange),
                        ),
                      ),
                    if (plannedNewHouses.isNotEmpty) ...[
                      const Text(
                        'Создаваемые дома и их котельные:',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      for (final h in plannedNewHouses)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 3),
                          child: Text(
                            '• ${h.$1} → ${_boilerName(h.$2)}',
                            style: const TextStyle(fontSize: 12),
                          ),
                        ),
                      if (plannedTotal > plannedNewHouses.length)
                        Text(
                          '…и ещё ${plannedTotal - plannedNewHouses.length}',
                          style: const TextStyle(fontSize: 11.5),
                        ),
                    ] else
                      Text(
                        '• Автосоздание отсутствующих домов включено (котельная по умолчанию: ${_boilerName(_selectedBoilerHouseId)}). Рекомендуется сначала нажать «Проверить без записи (Dry-Run)».',
                        style: const TextStyle(fontSize: 12.5),
                      ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              key: const ValueKey('import_apply_confirm_btn'),
              style: criticalDiagnostics.isNotEmpty
                  ? FilledButton.styleFrom(backgroundColor: red)
                  : null,
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(
                criticalDiagnostics.isNotEmpty
                    ? 'Всё равно применить'
                    : 'Применить',
              ),
            ),
          ],
        );
      },
    );
    return ok == true;
  }

  Future<void> _showMissingDependencyDialog(String packageName) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Сервер не готов к импорту'),
        content: Text(
          'На сервере отсутствует библиотека «$packageName». '
          'Попросите администратора добавить её в зависимости, '
          'пересобрать серверный образ и повторите импорт.',
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Понятно'),
          ),
        ],
      ),
    );
  }

  Future<void> _showXlsHistory() async {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        height: MediaQuery.of(ctx).size.height * 0.72,
        decoration: BoxDecoration(
          color: Theme.of(ctx).scaffoldBackgroundColor,
          borderRadius: const BorderRadius.vertical(
            top: Radius.circular(AppTheme.sheetCornerRadius),
          ),
        ),
        child: FutureBuilder<List<XlsHistoryEntry>>(
          future: ref.read(importXlsServiceProvider).getHistory(),
          builder: (ctx, snap) {
            final cs = Theme.of(ctx).colorScheme;
            return Column(
              children: [
                const IosSheetHeader(
                  title: 'История импортов',
                  icon: Icons.history_rounded,
                  iconColor: AppTheme.systemMint,
                ),
                Expanded(
                  child: snap.connectionState == ConnectionState.waiting
                      ? const Center(child: CircularProgressIndicator())
                      : snap.hasError
                          ? IosEmptyState(
                              icon: Icons.error_outline_rounded,
                              iconColor: AppTheme.red(ctx),
                              title: 'Ошибка загрузки',
                              subtitle: '${snap.error}',
                            )
                          : Builder(
                              builder: (_) {
                                final items = snap.data ?? const [];
                                if (items.isEmpty) {
                                  return const IosEmptyState(
                                    icon: Icons.history_rounded,
                                    iconColor: AppTheme.systemMint,
                                    title: 'Импортов ещё не было',
                                  );
                                }
                                return ListView.separated(
                                  padding:
                                      const EdgeInsets.fromLTRB(16, 10, 16, 20),
                                  itemCount: items.length,
                                  separatorBuilder: (_, _) =>
                                      const SizedBox(height: 8),
                                  itemBuilder: (_, i) {
                                    final row = items[i];
                                    final updated = row.lastUpdated;
                                    final updatedShort = updated != null &&
                                            updated.length >= 16
                                        ? updated
                                            .substring(0, 16)
                                            .replaceFirst('T', ' ')
                                        : (updated ?? '');
                                    return IosGlassCard(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 12, vertical: 10),
                                      child: Row(
                                        children: [
                                          const IosSquircleIcon(
                                            icon: Icons.description_outlined,
                                            color: AppTheme.systemMint,
                                            size: 34,
                                          ),
                                          const SizedBox(width: 12),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  row.importSource,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                    fontSize: 14,
                                                    fontWeight: FontWeight.w600,
                                                    color: cs.onSurface,
                                                  ),
                                                ),
                                                const SizedBox(height: 2),
                                                Text(
                                                  'Период: ${row.periodDate}${updatedShort.isNotEmpty ? ' · $updatedShort' : ''}',
                                                  style: TextStyle(
                                                    fontSize: 12,
                                                    color: cs.onSurface
                                                        .withAlpha(140),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          IosStatusPill(
                                            label: '${row.documentsCount} док.',
                                            color: AppTheme.accent(ctx),
                                          ),
                                        ],
                                      ),
                                    );
                                  },
                                );
                              },
                            ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  void _reportImportError(
    Object error, {
    required bool dryRun,
    required TimeOfDay startedAt,
  }) {
    if (!mounted) return;
    setState(() {
      if (_scenario != ImportScenario.mkdTemplate) {
        _error = _errorText(error);
        return;
      }
      // Прежний предпросмотр не подтверждает результат текущего запроса.
      _invalidatePreview(clearOverrides: false);
      if (error is DioException &&
          error.type == DioExceptionType.connectionTimeout) {
        _error = 'Не удалось подключиться к серверу. '
            '${dryRun ? 'Проверка' : 'Загрузка'} не началась. Проверьте соединение.';
      } else if (isNetworkError(error) ||
          (error is DioException && error.response?.statusCode == 408)) {
        if (dryRun) {
          _error = 'Не удалось получить результат проверки. '
              'Данные не изменены. Можно повторить проверку без записи.';
        } else {
          // Идентификатор задания доступен только в ответе сервера.
          // Нельзя считать последнее задание результатом именно этого запроса.
          _unconfirmedMkdStart = MaterialLocalizations.of(context)
              .formatTimeOfDay(startedAt, alwaysUse24HourFormat: true);
        }
      } else {
        _error = ErrorMessageMapper.map(error);
      }
    });
  }

  Widget _jobsButton() => TextButton.icon(
        key: const ValueKey('import_center_jobs_btn'),
        icon: const Icon(Icons.history_rounded, size: 18),
        label: const Text('Мои задания'),
        onPressed: () async {
          await Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const OperationJobsScreen()),
          );
          if (mounted) await _loadOverview();
        },
      );

  String _errorText(Object e) {
    if (e is DioException) {
      final data = e.response?.data;
      if (data is Map && data['detail'] != null) {
        final detail = data['detail'];
        if (detail is List) {
          return detail
              .map((item) => item is Map ? '${item['msg'] ?? item}' : '$item')
              .join('; ');
        }
        return '$detail';
      }
      return ErrorMessageMapper.map(e);
    }
    return '$e';
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final red = AppTheme.red(context);
    final perms = ref.watch(permissionStateProvider);
    final canDelete = _scenario == ImportScenario.accountsTable
        ? perms.hasPermission(PermissionKey.accountDelete)
        : false;
    final canReadReconcile =
        perms.hasPermission(PermissionKey.receiptReconcileRead);
    final canScanReconcile =
        perms.hasPermission(PermissionKey.receiptReconcileScan);
    final canMeterGis = perms.hasPermission(PermissionKey.meterGisExchange);

    final title = widget.customTitle ?? 'Центр импорта данных';

    final tools = <IconButton>[
      if (canMeterGis)
        IconButton(
          key: const Key('import_center_meters_gis_btn'),
          tooltip: 'Импорт / экспорт ПУ (ГИС ЖКХ)',
          icon: const Icon(Icons.speed_rounded),
          onPressed: () => showMeterGisExchangeSheet(
            context,
            initialTab: 1,
          ),
        ),
      if (canScanReconcile || canReadReconcile)
        IconButton(
          key: const Key('import_center_reconcile_btn'),
          tooltip: 'Сверка по чекам',
          icon: const Icon(Icons.document_scanner_rounded),
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => const ReceiptReconcileScreen(),
            ),
          ),
        ),
      if (canReadReconcile)
        IconButton(
          key: const Key('import_center_diagnostics_btn'),
          tooltip: 'Диагностика аномалий базы',
          icon: const Icon(Icons.health_and_safety_outlined),
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => const ReceiptDiagnosticsScreen(),
            ),
          ),
        ),
    ];
    final compact = MediaQuery.sizeOf(context).width < 520;
    final activeStepLabel = switch (_scenario.stepIndex) {
      0 => 'Этап 1 из 5 · МКД',
      1 => 'Этап 2 из 5 · Лицевые счета',
      2 => 'Этап 3 из 5 · ГИС Портал',
      3 => 'Этап 4 из 5 · Начисления XLS',
      _ => 'Этап 5 из 5 · Миграция БД',
    };
    final titleStyle = compact
        ? TextStyle(fontSize: widget.lockedSingleScenario ? 18 : 16.5)
        : null;
    final stepStyle = TextStyle(
      fontSize: 11.5,
      fontWeight: FontWeight.w500,
      color: cs.onSurfaceVariant,
    );
    final showStep = !widget.lockedSingleScenario;
    const compactSpacing = 4.0;
    double? toolbarHeight;
    if (compact && showStep) {
      // Кнопки инструментов и истории занимают место в зависимости от прав
      // и сценария. Учитываем их при переносе заголовка и названия этапа.
      final theme = Theme.of(context);
      final style = theme.appBarTheme.titleTextStyle ?? theme.textTheme.titleLarge!;
      final width = MediaQuery.sizeOf(context).width -
          MediaQuery.paddingOf(context).horizontal -
          kToolbarHeight -
          2 * compactSpacing -
          (tools.isNotEmpty ? kMinInteractiveDimension : 0) -
          (_scenario == ImportScenario.billingXls ? kMinInteractiveDimension : 0);
      final painter = TextPainter(
        text: TextSpan(style: style, children: [
          TextSpan(text: '$title\n', style: titleStyle),
          TextSpan(text: activeStepLabel, style: stepStyle),
        ]),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout(maxWidth: width.clamp(1.0, double.infinity));
      toolbarHeight = (painter.height.ceilToDouble() + 8).clamp(kToolbarHeight, double.infinity);
      painter.dispose();
    }
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: toolbarHeight,
        titleSpacing: compact ? compactSpacing : null,
        title: !showStep
            ? Text(title, maxLines: 2, style: titleStyle)
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    maxLines: compact ? 4 : 1,
                    overflow: TextOverflow.ellipsis,
                    style: titleStyle,
                  ),
                  Text(
                    activeStepLabel,
                    maxLines: compact ? 4 : 1,
                    overflow: TextOverflow.ellipsis,
                    style: stepStyle,
                  ),
                ],
              ),
        actions: [
          if (compact && tools.isNotEmpty)
            PopupMenuButton<IconButton>(
              tooltip: 'Другие инструменты импорта',
              onSelected: (tool) => tool.onPressed?.call(),
              itemBuilder: (_) => [
                for (final tool in tools)
                  PopupMenuItem(
                    value: tool,
                    key: tool.key,
                    child: Row(
                      children: [
                        tool.icon,
                        const SizedBox(width: 12),
                        Expanded(child: Text(tool.tooltip!)),
                      ],
                    ),
                  ),
              ],
            )
          else
            ...tools,
          if (_scenario == ImportScenario.billingXls)
            IconButton(
              tooltip: 'История импортов',
              icon: const Icon(Icons.history_rounded),
              onPressed: _showXlsHistory,
            ),
        ],
      ),
      body: Center(
        child: IosAdaptiveBody(
          child: ListView(
            controller: _scrollController,
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 36),
            children: [
              if (!widget.lockedSingleScenario) ...[
                _stepPipelineBar(cs, accent),
                const SizedBox(height: 12),
              ],
              if (_overview != null) ...[
                _overviewBanner(_overview!, cs, accent),
                const SizedBox(height: 12),
              ],
              if (_scenario == ImportScenario.accountsTable ||
                  _scenario == ImportScenario.gisAccountsTemplate) ...[
                _step2ModeSwitch(),
                const SizedBox(height: 12),
              ],
              if (!widget.lockedSingleScenario &&
                  (_scenario == ImportScenario.gisPortalBundle ||
                      _scenario == ImportScenario.gisExtraTemplates)) ...[
                _step3ModeSwitch(),
                const SizedBox(height: 12),
              ],
              _scenarioIntroCard(cs, accent),
              const SizedBox(height: 12),
              if (!_busy)
                OfflineImportChecks(
                  key: ValueKey((_scenario, _gisExtraKind)),
                  scenario: _scenario, kind: _gisExtraKind,
                  lockedLocationId: widget.lockedLocationId,
                  onOpen: (files, second, period, registryName) async {
                    if (!await _confirmSourceChange('Сохранённая проверка') || !mounted || _busy) {
                      return;
                    }
                    setState(() {
                      _inspectingXls = false;
                      _xlsInspect = null;
                      _autoSwapNotice = null;
                      _files
                        ..clear()
                        ..addEntries(files.map((f) => MapEntry(f.key, f)));
                      _xlsFile2 = second;
                      _registryName.text = registryName ?? '';
                      if (period != null) _selectedPeriod = period;
                      _dumpPreview = null;
                      _error = null;
                      _invalidatePreview();
                    });
                  },
                ),
              _filePickerCard(cs, accent),
              if (_scenario == ImportScenario.billingXls) ...[
                const SizedBox(height: 12),
                _xlsOptionsCard(cs, accent),
              ],
              if (_scenario == ImportScenario.accountsTable) ...[
                const SizedBox(height: 12),
                _accountsTableOptionsCard(cs, accent, canDelete),
              ],
              if (_scenario == ImportScenario.gisExtraTemplates) ...[
                const SizedBox(height: 12),
                _gisExtraKindCard(cs),
              ],
              if (_scenario == ImportScenario.legacyMigration &&
                  _dumpPreview != null) ...[
                const SizedBox(height: 12),
                _dumpPreviewCard(_dumpPreview!, cs, accent),
              ],
              if (_showMissingHouseCard) ...[
                const SizedBox(height: 12),
                MissingHousePolicyCard(
                  missing: _currentPolicy.missing,
                  boilerHouses: _boilerHouses,
                  defaultBoilerHouseId: _selectedBoilerHouseId,
                  enabled: !_busy,
                  showCreateHousesToggle: true,
                  showCreateAccountsToggle:
                      _scenario == ImportScenario.mkdTemplate ||
                          _scenario == ImportScenario.gisPortalBundle,
                  createAccountsTitle: _scenario == ImportScenario.mkdTemplate
                      ? 'Создавать помещения МКД как лицевые счета'
                      : 'Создавать отсутствующие лицевые счета',
                  createAccountsSubtitle: _scenario ==
                          ImportScenario.mkdTemplate
                      ? 'Выключено по умолчанию, чтобы не плодить ЛС без номера до Шага 2'
                      : 'По умолчанию выключено — портал только обогащает существующие счета',
                  onMissingChanged: (m) => _setPolicy(
                    _currentPolicy.copyWith(missing: m),
                  ),
                  onDefaultBoilerHouseChanged: (bhId) => setState(() {
                    _selectedBoilerHouseId = bhId;
                    _invalidatePreview();
                  }),
                ),
              ],
              if (_showPolicyMatrix) ...[
                const SizedBox(height: 12),
                FieldUpdatePolicyCard(
                  schema: _schema,
                  scenarioTag: _scenario.scenarioTag,
                  policy: _currentPolicy,
                  savedProfiles: _currentProfiles,
                  enabled: !_busy && !_replaceExisting,
                  onChanged: _setPolicy,
                  onSaveProfile: (name) async {
                    final storage = ref.read(importPolicyStorageProvider);
                    await storage.saveProfile(
                      name: name,
                      scenarioTag: _scenario.scenarioTag,
                      policy: _currentPolicy,
                    );
                    if (mounted) await _loadSavedForScenario(_scenario);
                  },
                  onDeleteProfile: (id) async {
                    final storage = ref.read(importPolicyStorageProvider);
                    await storage.deleteProfile(id);
                    if (mounted) await _loadSavedForScenario(_scenario);
                  },
                ),
              ],
              if (_busy && !_enrichingAppeals)
                ValueListenableBuilder<double>(
                  valueListenable: _uploadProgress,
                  builder: (context, progress, _) {
                    if (progress <= 0) return const SizedBox.shrink();
                    return Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: progress < 1
                          ? LinearProgressIndicator(value: progress)
                          : const Text('Файл отправлен. Сервер обрабатывает данные…'),
                    );
                  },
                ),
              if (_scenario == ImportScenario.mkdTemplate &&
                  _busy &&
                  !_busyDryRun)
                Align(alignment: Alignment.centerLeft, child: _jobsButton()),
              if (_error != null || _unconfirmedMkdStart != null) ...[
                const SizedBox(height: 12),
                IosGlassCard(
                  tintColor: red,
                  padding: const EdgeInsets.all(14),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.error_outline_rounded, color: red, size: 20),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _error ??
                                  'Ответ сервера не получен. Изменения могли '
                                  'сохраниться. Перед повторной отправкой файла '
                                  'проверьте задание «Импорт из ГИС ЖКХ», '
                                  'запущенное около $_unconfirmedMkdStart.',
                              style: TextStyle(fontSize: 13, color: red),
                            ),
                            if (_unconfirmedMkdStart != null) _jobsButton(),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              if (_result != null) ...[
                const SizedBox(height: 14),
                _resultCard(_result!, cs),
                if (_result!.hasInteractivePreview) ...[
                  const SizedBox(height: 14),
                  ImportPreviewManager(
                    result: _result!,
                    overrides: _itemOverrides,
                    boilerHouses: _boilerHouses,
                    defaultBoilerHouseId: _selectedBoilerHouseId,
                    busy: _busy,
                    busyRecalculate: _busy && _busyDryRun,
                    onOverridesChanged: (next) =>
                        setState(() => _itemOverrides = next),
                    onRecalculatePreview: () => _run(dryRun: true),
                    onApply: () => _run(dryRun: false),
                    onOpenFullScreen: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => ImportPreviewFullScreenPage(
                          title: _scenario.title,
                          initialResult: _result!,
                          initialOverrides: _itemOverrides,
                          boilerHouses: _boilerHouses,
                          defaultBoilerHouseId: _selectedBoilerHouseId,
                          onOverridesChanged: (next) {
                            if (mounted) setState(() => _itemOverrides = next);
                          },
                          onRecalculatePreview: (ovr) {
                            if (mounted) setState(() => _itemOverrides = ovr);
                            return _run(dryRun: true, overridesOverride: ovr);
                          },
                          onApply: (ovr) async {
                            if (mounted) setState(() => _itemOverrides = ovr);
                            await _run(dryRun: false, overridesOverride: ovr);
                          },
                        ),
                      ),
                    ),
                  ),
                ],
              ],
              const SizedBox(height: 18),
              _actionButtons(cs, accent),
            ],
          ),
        ),
      ),
    );
  }

  bool get _showMissingHouseCard =>
      _scenario != ImportScenario.gisExtraTemplates &&
      widget.lockedLocationId == null;

  bool get _showPolicyMatrix =>
      !(_scenario == ImportScenario.gisExtraTemplates &&
          _gisExtraKind == 'appeals');

  Widget _overviewBanner(
    ImportOverviewStats stats,
    ColorScheme cs,
    Color accent,
  ) {
    final orange = AppTheme.orange(context);
    final green = AppTheme.green(context);
    return IosGlassCard(
      key: const ValueKey('import_overview_banner'),
      tintColor: stats.housesTotal == 0 ? orange : accent,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              IosStatusPill(
                label: 'Домов: ${stats.housesTotal} (котельных: ${stats.housesWithBoiler})',
                color: stats.housesTotal > 0 ? accent : orange,
              ),
              IosStatusPill(
                label: 'ЛС: ${stats.accountsTotal} (ЕЛС: ${stats.accountsWithEls})',
                color: stats.accountsTotal > 0 ? green : orange,
              ),
              if (stats.lastXlsPeriod != null)
                IosStatusPill(
                  label: 'XLS: ${stats.lastXlsPeriod}',
                  color: AppTheme.systemIndigo,
                ),
            ],
          ),
          if (stats.housesTotal == 0) ...[
            const SizedBox(height: 6),
            Text(
              'Справочник МКД пуст — начните с Шага 1, чтобы ЛС и XLS привязались к домам без дублей.',
              style: TextStyle(fontSize: 11.5, color: orange),
            ),
          ],
        ],
      ),
    );
  }

  Widget _stepPipelineBar(ColorScheme cs, Color accent) {
    const steps = <(int, String, ImportScenario)>[
      (0, '1. МКД', ImportScenario.mkdTemplate),
      (1, '2. ЛС', ImportScenario.accountsTable),
      (2, '3. ГИС Портал', ImportScenario.gisPortalBundle),
      (3, '4. XLS', ImportScenario.billingXls),
      (4, 'Миграция БД', ImportScenario.legacyMigration),
    ];
    final currentStep = _scenario.stepIndex;

    return Wrap(
      key: const PageStorageKey('import_step_bar'),
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final step in steps)
          KeyedSubtree(
            key: currentStep == step.$1 ? _activeStepKey : null,
            child: ChoiceChip(
              key: ValueKey('import_step_${step.$1}'),
              selected: currentStep == step.$1,
              label: Text(step.$2, style: const TextStyle(fontSize: 12.5)),
              onSelected: _busy
                  ? null
                  : (selected) {
                      if (selected) _switchScenario(step.$3);
                    },
            ),
          ),
      ],
    );
  }

  Widget _step2ModeSwitch() {
    return SegmentedButton<ImportScenario>(
      segments: const [
        ButtonSegment(
          value: ImportScenario.accountsTable,
          label: Text('Таблица квартир (Excel)'),
          icon: Icon(Icons.table_chart_outlined, size: 17),
        ),
        ButtonSegment(
          value: ImportScenario.gisAccountsTemplate,
          label: Text('Шаблон ЛС ГИС'),
          icon: Icon(Icons.account_balance_outlined, size: 17),
        ),
      ],
      selected: {_scenario},
      onSelectionChanged: (s) => _switchScenario(s.first),
    );
  }

  Widget _step3ModeSwitch() {
    return SegmentedButton<ImportScenario>(
      segments: const [
        ButtonSegment(
          value: ImportScenario.gisPortalBundle,
          label: Text('Выгрузки ЛК + сверка'),
          icon: Icon(Icons.sync_alt_rounded, size: 17),
        ),
        ButtonSegment(
          value: ImportScenario.gisExtraTemplates,
          label: Text('ПД / Квитир. / Извещения'),
          icon: Icon(Icons.receipt_long_outlined, size: 17),
        ),
      ],
      selected: {_scenario},
      onSelectionChanged: (s) => _switchScenario(s.first),
    );
  }

  Widget _scenarioIntroCard(ColorScheme cs, Color accent) {
    final desc = switch (_scenario) {
      ImportScenario.mkdTemplate =>
        'Шаг 1. Загрузите шаблон «Сведения о МКД» ГИС ЖКХ: обновит ФИАС, кадастр, площади, этажи, подъезды и лифты.',
      ImportScenario.accountsTable =>
        'Шаг 2. Загрузка лицевых счетов из Excel-таблицы квартир. Привязка идёт к существующим домам из Шага 1.',
      ImportScenario.gisAccountsTemplate =>
        'Шаг 2. Загрузка шаблона «Лицевые счета» ГИС ЖКХ (Основные сведения, Помещения, Основания). Без сиротских ЛС при выключенном автосоздании домов.',
      ImportScenario.gisPortalBundle =>
        'Шаг 3. Приложите до 3 выгрузок ЛК ГИС ЖКХ (ОЖФ, ЕЛС, Экспорт ЛС). Обогатит базу по выбранной политике и создаст двусторонние сверки домов и ЛС.',
      ImportScenario.gisExtraTemplates when _isAppealsImport =>
        'Выберите котельную для новых обращений. После загрузки проверьте замечания и откройте журнал инцидентов.',
      ImportScenario.gisExtraTemplates =>
        'Шаг 3. Догрузка шаблонов ПД, квитирования, извещений об оплате и обращений ГИС ЖКХ.',
      ImportScenario.billingXls =>
        'Шаг 4. Регулярный импорт биллинга XLS/XLSX (baosna + 2BD9GISTOODN). По умолчанию выбран пресет «Биллинг без порчи ГИС»: ПД обновляются на месте без потери идентификаторов ГИС.',
      ImportScenario.legacyMigration =>
        'Разовый перенос данных из выгрузки прежней системы (boilerhouses.json / TeploserviceDump_*.zip) с нормализованным поиском домов без дублей.',
    };
    return IosGlassCard(
      tintColor: accent,
      padding: const EdgeInsets.all(13),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          IosSquircleIcon(icon: Icons.info_outline_rounded, color: accent, size: 30),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              desc,
              style: TextStyle(
                fontSize: 12.5,
                height: 1.38,
                color: cs.onSurface.withAlpha(200),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _filePickerCard(ColorScheme cs, Color accent) {
    final extHint = _allowedExtensions.map((e) => '.$e').join(' / ');
    final isBundle = _scenario == ImportScenario.gisPortalBundle;

    return IosGlassCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  key: const ValueKey('import_pick_file_btn'),
                  onPressed: _busy ? null : _pickFiles,
                  icon: const Icon(Icons.attach_file_rounded),
                  label: Text(
                    _files.isEmpty
                        ? 'Выбрать файл ($extHint)'
                        : (isBundle
                            ? 'Добавить файл (выбрано ${_files.length}/3)'
                            : 'Заменить файл'),
                  ),
                ),
              ),
              if (_scenario == ImportScenario.accountsTable) ...[
                const SizedBox(width: 8),
                OutlinedButton.icon(
                  onPressed: _busy ? null : _downloadAccountsTemplate,
                  icon: const Icon(Icons.download_rounded, size: 18),
                  label: const Text('Шаблон'),
                ),
              ],
            ],
          ),
          if (_files.isNotEmpty) ...[
            const SizedBox(height: 10),
            for (final entry in _files.entries)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(
                  children: [
                    Icon(Icons.description_outlined, size: 18, color: accent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        entry.value.name,
                        style: const TextStyle(fontSize: 13),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    IosCircleIconButton(
                      icon: Icons.close_rounded,
                      size: 28,
                      iconSize: 15,
                      tooltip: 'Убрать',
                      onPressed: _busy
                          ? null
                          : () {
                              setState(() {
                                _files.remove(entry.key);
                                if (_files.isEmpty) _registryName.clear();
                                if (_scenario == ImportScenario.billingXls) {
                                  _applyAutoPeriodFromMainXls();
                                  _inspectingXls = false;
                                  _xlsInspect = null;
                                  _autoSwapNotice = null;
                                }
                                _invalidatePreview();
                              });
                              if (_scenario == ImportScenario.billingXls &&
                                  _xlsFile2 != null) {
                                _inspectSelectedXlsFiles(allowAutoPeriod: true);
                              }
                            },
                    ),
                  ],
                ),
              ),
            if (_supportsRegistryName) ...[
              const SizedBox(height: 8),
              RegistryNameField(
                controller: _registryName,
                fileName: _files.values.first.name,
                isBundle: isBundle,
                enabled: !_busy,
                onChanged: () {
                  if (_result != null) {
                    setState(() => _invalidatePreview(clearOverrides: false));
                  }
                },
              ),
            ],
          ],
          if (_scenario == ImportScenario.billingXls) ...[
            const Divider(height: 18),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _busy ? null : _pickXlsFile2,
                    icon: const Icon(Icons.post_add_rounded, size: 18),
                    label: Text(_xlsFile2?.name ?? 'Реестр оплат'),
                  ),
                ),
                if (_xlsFile2 != null) ...[
                  const SizedBox(width: 6),
                  IosCircleIconButton(
                    icon: Icons.close_rounded,
                    size: 30,
                    iconSize: 16,
                    tooltip: 'Убрать второй файл',
                    onPressed: _busy
                        ? null
                        : () {
                            setState(() {
                              _xlsFile2 = null;
                              _inspectingXls = false;
                              _xlsInspect = null;
                              _autoSwapNotice = null;
                              _invalidatePreview();
                            });
                            if (_files.isNotEmpty) {
                              _inspectSelectedXlsFiles(allowAutoPeriod: false);
                            }
                          },
                  ),
                ],
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'Необязательно · BD9GISTO или 2BD9GISTOODN',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ],
      ),
    );
  }

  Widget _xlsOptionsCard(ColorScheme cs, Color accent) {
    final red = AppTheme.red(context);
    final green = AppTheme.green(context);
    final mismatches = _buildClientSideXlsMismatches();
    final suggested = _suggestedPeriodFromFilenames();

    return IosGlassCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Период начислений: ${formatMonthYearRu(_selectedPeriod)}',
                      key: const ValueKey('xls_selected_period_label'),
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (_periodAutoDetected) ...[
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Container(
                            key: const ValueKey('xls_period_auto_badge'),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: green.withAlpha(24),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: green.withAlpha(90)),
                            ),
                            child: Text(
                              _autoDetectedSourceLabel ??
                                  (_autoDetectedFromFilename != null
                                      ? 'Авто из файла «$_autoDetectedFromFilename»'
                                      : 'Авто из файла'),
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: green,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                key: const ValueKey('xls_select_period_btn'),
                onPressed: _busy ? null : _selectPeriod,
                icon: const Icon(Icons.calendar_month_rounded, size: 17),
                label: const Text('Выбрать'),
              ),
            ],
          ),
          if (mismatches.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              key: const ValueKey('xls_period_mismatch_banner'),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: red.withAlpha(22),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: red.withAlpha(110)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.error_outline_rounded, size: 18, color: red),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'Несоответствие периода и имени файла',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: red,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  for (final m in mismatches)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 3),
                      child: Text(
                        '• ${m.message}',
                        style: TextStyle(fontSize: 11.5, color: red),
                      ),
                    ),
                  if (suggested != null) ...[
                    const SizedBox(height: 6),
                    FilledButton.tonalIcon(
                      key: const ValueKey('xls_apply_detected_period_btn'),
                      onPressed: _busy
                          ? null
                          : () => setState(() {
                                _selectedPeriod = suggested;
                                _periodAutoDetected = true;
                                _autoDetectedFromFilename =
                                    _files.values.firstOrNull?.name;
                                _invalidatePreview();
                              }),
                      icon: const Icon(Icons.event_available_rounded, size: 16),
                      label: Text('Выставить ${formatMonthYearRu(suggested)}'),
                    ),
                  ],
                ],
              ),
            ),
          ],
          if (_xlsFile2 != null) ...[
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              key: const ValueKey('xls_tariff_service_dropdown'),
              initialValue: _tariffService,
              decoration: const InputDecoration(
                labelText: 'Услуга для колонки «tarif» (2BD9)',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              items: _tariffItems,
              onChanged: _busy
                  ? null
                  : (v) => setState(() {
                        _tariffService = v ?? 'auto';
                        _invalidatePreview();
                      }),
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              key: const ValueKey('xls_tariff_service_odn_dropdown'),
              initialValue: _tariffServiceOdn,
              decoration: const InputDecoration(
                labelText: 'Услуга для колонки «tarif_odn» (2BD9)',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              items: _tariffItems,
              onChanged: _busy
                  ? null
                  : (v) => setState(() {
                        _tariffServiceOdn = v ?? 'auto';
                        _invalidatePreview();
                      }),
            ),
          ],
          if (_autoSwapNotice != null) ...[
            const SizedBox(height: 10),
            Container(
              key: const ValueKey('xls_auto_swap_notice'),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: accent.withAlpha(22),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: accent.withAlpha(90)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.swap_horiz_rounded, size: 18, color: accent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _autoSwapNotice!,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: accent,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (_inspectingXls) ...[
            const SizedBox(height: 8),
            const LinearProgressIndicator(minHeight: 2),
          ],
          if (_xlsInspect != null) ...[
            const SizedBox(height: 10),
            Container(
              key: const ValueKey('xls_inspect_summary_box'),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: cs.surfaceContainerHighest.withAlpha(90),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: cs.outlineVariant.withAlpha(110)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      if (_xlsInspect!.bd9Format != null)
                        IosStatusPill(
                          label: _xlsInspect!.bd9Format == 'bd9gistoodn_17'
                              ? '2BD9GISTOODN · 17 кол. с ОДН'
                              : 'BD9GISTO · 12 кол.',
                          color: AppTheme.systemIndigo,
                        ),
                      for (final svc in _xlsInspect!.activeServiceLabels)
                        IosStatusPill(label: svc, color: accent),
                      if (_xlsInspect!.bundledTariffDetected)
                        IosStatusPill(
                          label: 'Составной тариф 2BD9 защищён',
                          color: green,
                        ),
                    ],
                  ),
                  if (_xlsInspect!.activeCashierOpsCount > 0) ...[
                    const SizedBox(height: 8),
                    Text(
                      '⚠️ В периоде уже есть ${_xlsInspect!.activeCashierOpsCount} кассовых операций по ${_xlsInspect!.activeCashierOpsAccounts} ЛС (${_xlsInspect!.activeCashierOpsTotal.toStringAsFixed(2)} ₽). При записи сервер защитит эти ЛС.',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: red,
                      ),
                    ),
                  ],
                  if (_xlsInspect!.periodConflict != null) ...[
                    const SizedBox(height: 6),
                    Text(
                      '⚠️ ${_xlsInspect!.periodConflict!['message'] ?? 'Конфликт периодов между файлами'}',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: red,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: Text(
                  _xlsInspect?.recommendedAutoBackfill == true
                      ? 'Автоматически разложить входящий долг по месяцам (рекомендуется)'
                      : 'Автоматически разложить входящий долг по месяцам',
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Switch.adaptive(
                key: const ValueKey('xls_auto_backfill_switch'),
                value: _autoBackfill,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                onChanged: _busy
                    ? null
                    : (v) => setState(() {
                          _autoBackfill = v;
                          _autoBackfillTouchedByUser = true;
                          _invalidatePreview();
                        }),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _accountsTableOptionsCard(
    ColorScheme cs,
    Color accent,
    bool canDelete,
  ) {
    final orange = AppTheme.orange(context);
    return IosGlassCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _numberTemplate,
            enabled: !_busy,
            onChanged: (_) {
              if (_result != null) setState(_invalidatePreview);
            },
            decoration: const InputDecoration(
              labelText: 'Шаблон номера ЛС (для строк без номера)',
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _jkuTemplate,
            enabled: !_busy,
            onChanged: (_) {
              if (_result != null) setState(_invalidatePreview);
            },
            decoration: const InputDecoration(
              labelText: 'Шаблон ЖКУ (оставьте пустым, чтобы не генерировать)',
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
          const SizedBox(height: 10),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            dense: true,
            value: _preferFileNumbers,
            onChanged: _busy
                ? null
                : (v) => setState(() {
                      _preferFileNumbers = v;
                      _invalidatePreview();
                    }),
            title: const Text('Брать номера ЛС/ЖКУ из файла при наличии',
                style: TextStyle(fontSize: 13)),
          ),
          if (canDelete)
            SwitchListTile.adaptive(
              key: const ValueKey('import_accounts_replace_switch'),
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: _replaceExisting,
              onChanged: _busy
                  ? null
                  : (v) => setState(() {
                        _replaceExisting = v;
                        _invalidatePreview();
                      }),
              title: Text(
                'Заменить ранее загруженные счета домов из файла',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: _replaceExisting ? orange : cs.onSurface,
                ),
              ),
              subtitle: const Text(
                'Требует право account.delete. Счета с платежами не удаляются, ГИС-поля сохраняются.',
                style: TextStyle(fontSize: 11),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _enrichAppeals() async {
    if (_busy) return;
    setState(() {
      _busy = _enrichingAppeals = true;
      _appealsStatus = null;
      _error = null;
    });
    try {
      final result = await ref
          .read(accountDossier360ServiceProvider)
          .enrichAccountsFromGisAppeals();
      if (!mounted) return;
      _appealsStatus = (text: result.summary, error: false);
    } catch (e) {
      if (!mounted) return;
      _appealsStatus = (text: gisAppealsEnrichError(e), error: true);
    } finally {
      if (mounted) setState(() => _busy = _enrichingAppeals = false);
    }
  }

  Widget _gisExtraKindCard(ColorScheme cs) {
    return IosGlassCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DropdownButtonFormField<String>(
            key: _gisKindFieldKey,
            initialValue: _gisExtraKind,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Тип шаблона ГИС ЖКХ',
              border: OutlineInputBorder(),
              isDense: true,
            ),
            items: [
              for (final k in _gisExtraKinds)
                DropdownMenuItem(value: k.$1, child: Text(k.$2)),
            ],
            onChanged: (_busy || widget.lockedSingleScenario)
                ? null
                : (v) async {
                    if (v == null || v == _gisExtraKind) return;
                    final label = _gisExtraKinds.firstWhere((k) => k.$1 == v).$2;
                    if (!await _confirmSourceChange(label)) {
                      _gisKindFieldKey.currentState?.reset();
                      return;
                    }
                    if (!mounted) return;
                    setState(() {
                      _gisExtraKind = v;
                      _files.clear();
                      _invalidatePreview();
                      _error = null;
                    });
                  },
          ),
          if (_gisExtraKind == 'appeals') ...[
            const SizedBox(height: 10),
            DropdownButtonFormField<int?>(
              initialValue: _boilerHouses.any((b) => b.id == _selectedBoilerHouseId)
                  ? _selectedBoilerHouseId
                  : null,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Котельная для новых обращений *',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              items: [
                const DropdownMenuItem<int?>(
                  value: null,
                  child: Text('— Выберите котельную —'),
                ),
                for (final bh in _boilerHouses)
                  DropdownMenuItem<int?>(
                    value: bh.id,
                    child: Text(bh.name, overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: _busy
                  ? null
                  : (v) => setState(() {
                        _selectedBoilerHouseId = v;
                        _invalidatePreview();
                      }),
            ),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppTheme.accent(context).withAlpha(16),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: AppTheme.accent(context).withAlpha(55),
                  width: 0.7,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Чтобы загрузить новые обращения, выберите ZIP и котельную, затем нажмите «Применить загрузку». '
                    'Кнопка «Разобрать» связывает с лицевыми счетами только обращения, уже сохранённые в журнале.',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: cs.onSurface.withAlpha(185),
                      height: 1.3,
                    ),
                  ),
                  const SizedBox(height: 6),
                  TextButton.icon(
                    key: const Key('import_center_enrich_appeals_btn'),
                    onPressed: _busy ? null : _enrichAppeals,
                    icon: _enrichingAppeals
                        ? const SizedBox.square(
                            dimension: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.auto_fix_high_rounded, size: 16),
                    label: Text(
                      _enrichingAppeals
                          ? 'Разбираю обращения из журнала…'
                          : 'Разобрать уже загруженные обращения в Л/С',
                      style: const TextStyle(fontSize: 12),
                    ),
                    style: TextButton.styleFrom(
                      padding: EdgeInsets.zero,
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ),
                  if (_appealsStatus case final status?) ...[
                    const SizedBox(height: 8),
                    Text(
                      status.text,
                      style: TextStyle(
                        fontSize: 13,
                        color: status.error ? AppTheme.red(context) : cs.onSurface,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _dumpPreviewCard(
    ImportPreview preview,
    ColorScheme cs,
    Color accent,
  ) {
    return IosGlassCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  preview.formatRu,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              IosStatusPill(label: '${preview.totalRecords} зап.', color: accent),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final e in preview.entities.entries.where((x) => x.value > 0))
                Chip(
                  visualDensity: VisualDensity.compact,
                  label: Text(
                    '${ImportEntityResult(name: e.key, created: 0, updated: 0, skipped: 0).nameRu}: ${e.value}',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _actionButtons(ColorScheme cs, Color accent) {
    if (ref.watch(isOfflineProvider)) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_supportsDryRun)
            FilledButton.icon(
              key: const ValueKey('import_offline_check_btn'),
              icon: const Icon(Icons.schedule_send_outlined),
              onPressed: _busy ? null : () => _run(dryRun: true),
              label: const Text('Поставить проверку в очередь'),
            ),
          Text(_supportsDryRun
              ? 'Файлы сохранятся на устройстве и автоматически отправятся на проверку при подключении. Для записи изменений откройте результат и подтвердите импорт.'
              : 'Сервер не поддерживает предварительную проверку обращений. Загрузка будет доступна после подключения.'),
        ],
      );
    }
    final isBundle = _scenario == ImportScenario.gisPortalBundle;
    final applying = _busy && !_busyDryRun && !_busyReconcileOnly && !_enrichingAppeals;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_supportsDryRun) ...[
          SizedBox(
            height: 46,
            child: OutlinedButton.icon(
              key: const ValueKey('import_center_dry_run_btn'),
              onPressed: _busy ? null : () => _run(dryRun: true),
              icon: (_busy && _busyDryRun)
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.fact_check_outlined),
              label: Text(
                (_busy && _busyDryRun)
                    ? 'Проверяю файл без записи…'
                    : 'Проверить без записи (Dry-Run)',
              ),
            ),
          ),
          const SizedBox(height: 10),
        ],
        SizedBox(
          height: 50,
          child: FilledButton.icon(
            key: ValueKey(
              isBundle ? 'gis_transfer_run_btn' : 'import_center_apply_btn',
            ),
            onPressed: _busy ? null : () => _run(dryRun: false),
            icon: applying
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : Icon(
                    isBundle
                        ? Icons.sync_alt_rounded
                        : Icons.cloud_upload_rounded,
                  ),
            label: Text(
              applying
                  ? (isBundle ? 'Переношу и сверяю…' : 'Выполняю загрузку…')
                  : (isBundle
                      ? 'Выполнить перенос и сверку'
                      : 'Применить загрузку'),
            ),
          ),
        ),
        if (isBundle) ...[
          const SizedBox(height: 10),
          SizedBox(
            height: 46,
            child: OutlinedButton.icon(
              key: const ValueKey('gis_transfer_reconcile_only_btn'),
              onPressed:
                  _busy ? null : () => _run(dryRun: false, reconcileOnly: true),
              icon: (_busy && _busyReconcileOnly)
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.compare_arrows_rounded),
              label: Text(
                (_busy && _busyReconcileOnly)
                    ? 'Сверяю с базой…'
                    : 'Только сверить с базой (без изменения БД)',
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _resultCard(ImportExecutionResult res, ColorScheme cs) {
    final green = AppTheme.green(context);
    final accent = AppTheme.accent(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);

    final hasErrors = res.errorsTotal > 0;
    final (headerText, statusColor, statusIcon) = switch (res) {
      _ when res.reconcileOnly => (
          'Сверка с ГИС ЖКХ готова (БД не изменялась)', accent, Icons.compare_arrows_rounded,
        ),
      _ when res.dryRun => (
          'Предпросмотр Dry-Run (БД не изменялась)', AppTheme.systemIndigo, Icons.fact_check_rounded,
        ),
      _ when hasErrors => ('Загрузка завершена с ошибками', red, Icons.error_outline_rounded),
      _ => ('Загрузка успешно выполнена', green, Icons.check_circle_rounded),
    };
    final headerColor = hasErrors ? red : statusColor;
    final shownCreated = res.createdHouses.take(_houseRowsShown);
    final shownMissing = res.missingHouses.take(_houseRowsShown);
    final multiHouseWarning = res.dryRun && res.createdHousesTotal > 1;
    final createdBoilerIds = shownCreated
        .map(
          (h) =>
              _currentPolicy.missing.houseBoilerMap[h.addressKey] ??
              h.boilerHouseId ??
              _selectedBoilerHouseId,
        )
        .toSet();
    final sameBoilerForAll = res.createdHousesTotal == shownCreated.length &&
        createdBoilerIds.length == 1 &&
        createdBoilerIds.first != null;

    return IosGlassCard(
      key: const ValueKey('import_result_card'),
      tintColor: headerColor,
      padding: const EdgeInsets.all(15),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IosSquircleIcon(
                icon: hasErrors ? Icons.error_outline_rounded : statusIcon,
                color: headerColor,
                size: 32,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  headerText,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: headerColor,
                  ),
                ),
              ),
            ],
          ),
          if (!res.reconcileOnly) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                if (hasErrors)
                  IosStatusPill(label: 'Ошибок: ${res.errorsTotal}', color: red),
                if (res.hasBillingXlsBreakdown) ...[
                  if (res.paymentDocsCreated > 0 || res.paymentDocsUpdated == 0)
                    IosStatusPill(
                      label:
                          '${res.dryRun ? 'ПД будет создано' : 'ПД создано'}: ${res.paymentDocsCreated}',
                      color: green,
                    ),
                  if (res.paymentDocsUpdated > 0)
                    IosStatusPill(
                      label:
                          '${res.dryRun ? 'ПД будет обновлено' : 'ПД обновлено'}: ${res.paymentDocsUpdated}',
                      color: accent,
                    ),
                  if (res.accountsCreated > 0)
                    IosStatusPill(
                      label:
                          '${res.dryRun ? 'Л/С будет создано' : 'Л/С создано'}: ${res.accountsCreated}',
                      color: green,
                    ),
                  if (res.accountsUpdated > 0)
                    IosStatusPill(
                      label:
                          '${res.dryRun ? 'Л/С будет обновлено' : 'Л/С обновлено'}: ${res.accountsUpdated}',
                      color: accent,
                    ),
                  if (res.locationsCreated > 0)
                    IosStatusPill(
                      label:
                          '${res.dryRun ? 'Домов будет создано' : 'Домов создано'}: ${res.locationsCreated}',
                      color: green,
                    ),
                  if (res.bd9Imported + res.bd9Updated > 0)
                    IosStatusPill(
                      label:
                          'Оплаты BD9GISTO: ${res.bd9Imported + res.bd9Updated}',
                      color: AppTheme.systemIndigo,
                    ),
                  if (res.paymentDocsPreservedCashierOps > 0)
                    IosStatusPill(
                      label:
                          'Сохранено ЛС с кассой: ${res.paymentDocsPreservedCashierOps}',
                      color: green,
                    ),
                  if (res.backfillMonthsCreated > 0)
                    IosStatusPill(
                      label:
                          '${res.dryRun ? 'История долга (прогноз)' : 'Разложено месяцев долга'}: ${res.backfillMonthsCreated}',
                      color: AppTheme.systemIndigo,
                    ),
                ] else ...[
                  IosStatusPill(
                    label:
                        '${res.dryRun ? 'Будет создано' : 'Создано'}: ${res.created}',
                    color: green,
                  ),
                  IosStatusPill(
                    label:
                        '${res.dryRun ? 'Будет обновлено' : 'Обновлено'}: ${res.updated}',
                    color: accent,
                  ),
                  if (res.appealsAccountsMatched > 0)
                    IosStatusPill(
                      label: 'Привязано к Л/С: ${res.appealsAccountsMatched}',
                      color: AppTheme.systemIndigo,
                    ),
                  if (res.appealsAccountsEnriched > 0)
                    IosStatusPill(
                      label: 'Обогащено Л/С: ${res.appealsAccountsEnriched}',
                      color: green,
                    ),
                ],
                if (res.skipped > 0)
                  IosStatusPill(
                    label: 'Пропущено: ${res.skipped}',
                    color: orange,
                  ),
                if (res.deleted > 0)
                  IosStatusPill(
                    label:
                        '${res.dryRun ? 'Будет удалено' : 'Удалено'}: ${res.deleted}',
                    color: red,
                  ),
              ],
            ),
          ],

          // Автодиагностика XLS-импорта (периоды, даты 2BD, скачки сальдо, целостность)
          if (res.xlsDiagnostics != null && res.xlsDiagnostics!.isNotEmpty) ...[
            const Divider(height: 22),
            _xlsDiagnosticsCard(res.xlsDiagnostics!, cs, accent, orange, red),
          ],

          // Отсутствующие дома (при create_missing_houses=False)
          if (res.missingHousesTotal > 0) ...[
            const Divider(height: 22),
            Container(
              key: const ValueKey('import_missing_houses_card'),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: orange.withAlpha(24),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: orange.withAlpha(100)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.apartment_rounded, size: 18, color: orange),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'Отсутствующие дома в базе (${res.missingHousesTotal})',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: orange,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Строки этих домов пропущены. Сначала загрузите МКД на Шаге 1 или включите автосоздание и назначьте котельную каждому дому:',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: cs.onSurface.withAlpha(175),
                    ),
                  ),
                  const SizedBox(height: 8),
                  for (final m in shownMissing)
                    _houseBoilerOverrideRow(
                      address: m.address,
                      addressKey: m.addressKey,
                      rowsCount: m.rowsCount,
                      currentBoilerId:
                          _currentPolicy.missing.houseBoilerMap[m.addressKey] ??
                              _selectedBoilerHouseId,
                      keyPrefix: 'missing_house_boiler',
                    ),
                  if (res.missingHousesTotal > shownMissing.length)
                    Text('Показано ${shownMissing.length} из ${res.missingHousesTotal}.'),
                  if (!widget.lockedSingleScenario) ...[
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        FilledButton.tonalIcon(
                          key: const ValueKey('jump_to_step1_mkd_btn'),
                          onPressed: () =>
                              _switchScenario(ImportScenario.mkdTemplate),
                          icon: const Icon(Icons.arrow_back_rounded, size: 16),
                          label: const Text('Перейти к Шагу 1 (МКД)'),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],

          // Создаваемые / созданные дома + предупреждение при >1 новом доме + per-house котельная
          if (res.createdHousesTotal > 0) ...[
            const Divider(height: 22),
            Container(
              key: const ValueKey('import_created_houses_card'),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: accent.withAlpha(20),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: accent.withAlpha(90)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${res.dryRun ? 'Будут созданы новые дома' : 'Созданы новые дома'} (${res.createdHousesTotal})',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: accent,
                    ),
                  ),
                  if (multiHouseWarning) ...[
                    const SizedBox(height: 6),
                    Container(
                      key: const ValueKey('multi_house_boiler_warning'),
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: orange.withAlpha(28),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(Icons.warning_amber_rounded,
                              size: 16, color: orange),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              sameBoilerForAll
                                  ? 'Все новые дома будут привязаны к одной котельной (${_boilerName(createdBoilerIds.first)}). Ниже можно изменить привязку.'
                                  : 'Проверьте назначение котельных до загрузки.',
                              style: TextStyle(fontSize: 11.5, color: orange),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                  for (final h in shownCreated)
                    _houseBoilerOverrideRow(
                      address: h.address,
                      addressKey: h.addressKey,
                      rowsCount: h.rowsCount,
                      currentBoilerId:
                          _currentPolicy.missing.houseBoilerMap[h.addressKey] ??
                              h.boilerHouseId ??
                              _selectedBoilerHouseId,
                      keyPrefix: 'created_house_boiler',
                      readOnly: !res.dryRun,
                      fallbackName: h.boilerHouseName,
                    ),
                  if (res.createdHousesTotal > shownCreated.length)
                    Text('Показано ${shownCreated.length} из ${res.createdHousesTotal}.'),
                ],
              ),
            ),
          ],

          // Неоднозначные адреса
          if (res.ambiguousHouses.isNotEmpty) ...[
            const Divider(height: 20),
            Text(
              'Неоднозначные адреса (${res.ambiguousHousesTotal}) — дубли НЕ созданы',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: orange,
              ),
            ),
            const SizedBox(height: 4),
            for (final a in res.ambiguousHouses.take(15))
              Text(
                '• ${a.address} (${a.rowsCount} стр.) → кандидаты: ${a.candidates.join(', ')}',
                style: TextStyle(
                  fontSize: 12,
                  color: cs.onSurface.withAlpha(190),
                ),
              ),
          ],

          // Коллизии уникальных ключей
          if (res.keyCollisions.isNotEmpty) ...[
            const Divider(height: 20),
            Text(
              'Коллизии уникальных ключей (${res.keyCollisionsTotal}) — поля пропущены без ошибки',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: orange,
              ),
            ),
            const SizedBox(height: 4),
            for (final c in res.keyCollisions.take(15))
              Text(
                '• ${c.warning.isNotEmpty ? c.warning : '${c.field}: ${c.value}'}',
                style: TextStyle(
                  fontSize: 12,
                  color: cs.onSurface.withAlpha(190),
                ),
              ),
          ],

          // Детализация обновлённых и пропущенных полей
          if (res.byFieldUpdated.isNotEmpty) ...[
            const Divider(height: 20),
            Text(
              res.dryRun ? 'Какие поля обновятся' : 'Обновлённые поля',
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final e in res.byFieldUpdated.entries.take(24))
                  Chip(
                    visualDensity: VisualDensity.compact,
                    label: Text(
                      '${_schema.fieldLabel(e.key)}: ${e.value}',
                      style: const TextStyle(fontSize: 11.5),
                    ),
                  ),
              ],
            ),
          ],
          if (res.byFieldSkipped.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              'Защищено политикой (пропущено):',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: cs.onSurface.withAlpha(160),
              ),
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final e in res.byFieldSkipped.entries.take(18))
                  Chip(
                    visualDensity: VisualDensity.compact,
                    label: Text(
                      '${_schema.fieldLabel(e.key)}: ${e.value}',
                      style: const TextStyle(fontSize: 11),
                    ),
                  ),
              ],
            ),
          ],

          // Сессии сверки ГИС ЖКХ
          if (res.reconciliationSessions.isNotEmpty) ...[
            const Divider(height: 22),
            const Text(
              'Сверки в «Сравнение адресов»',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            for (final sess in res.reconciliationSessions)
              _reconciliationSessionTile(sess, cs, accent, green, orange, red),
          ],

          if (res.warnings.isNotEmpty) ...[
            const Divider(height: 20),
            CopyableReasons(
              title: 'Замечания',
              items: res.warnings,
              total: res.warningsTotal,
            ),
          ],
          if (res.errors.isNotEmpty) ...[
            const Divider(height: 20),
            CopyableReasons(
              title: 'Ошибки',
              items: res.errors,
              total: res.errorsTotal,
            ),
          ],

          // После успешного XLS-импорта — кнопка распределения входящего долга по месяцам
          if (!res.dryRun &&
              !res.reconcileOnly &&
              _scenario == ImportScenario.billingXls) ...[
            const Divider(height: 22),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppTheme.systemIndigo.withAlpha(20),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppTheme.systemIndigo.withAlpha(90)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(
                        Icons.auto_fix_high_rounded,
                        size: 18,
                        color: AppTheme.systemIndigo,
                      ),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text(
                          'Входящая задолженность по месяцам',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: AppTheme.systemIndigo,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Математически сверит тарифы и разложит входящий долг на прошлые '
                    'месяцы, чтобы в чеках печатались точные месяцы оплаты вместо «Входящая задолженность».',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: cs.onSurface.withAlpha(185),
                    ),
                  ),
                  const SizedBox(height: 10),
                  FilledButton.tonalIcon(
                    key: const ValueKey('import_xls_backfill_debt_btn'),
                    onPressed: () async {
                      final bfRes = await showDebtBackfillDialog(
                        context,
                        anchorPeriod: _selectedPeriod,
                      );
                      if (bfRes != null && mounted) {
                        final accs = (bfRes['accounts_processed'] as num?)?.toInt() ?? 0;
                        final docs = (bfRes['months_created'] as num?)?.toInt() ?? 0;
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              'Долг распределён: $accs ЛС, создано $docs расчётных ПД',
                            ),
                            backgroundColor: AppTheme.green(context),
                          ),
                        );
                      }
                    },
                    icon: const Icon(Icons.auto_fix_high_rounded, size: 17),
                    label: const Text('Распределить входящий долг по месяцам'),
                  ),
                ],
              ),
            ),
          ],

          // Переход к следующему шагу после успешного Apply
          if (!res.dryRun &&
              !res.reconcileOnly &&
              !widget.lockedSingleScenario &&
              _nextScenario != null) ...[
            const Divider(height: 22),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.tonalIcon(
                onPressed: () => _switchScenario(_nextScenario!),
                icon: const Icon(Icons.arrow_forward_rounded, size: 17),
                label: Text('Далее: ${_nextScenario!.title}'),
              ),
            ),
          ],
        ],
      ),
    );
  }

  ImportScenario? get _nextScenario => switch (_scenario) {
        ImportScenario.mkdTemplate => ImportScenario.accountsTable,
        ImportScenario.accountsTable ||
        ImportScenario.gisAccountsTemplate =>
          ImportScenario.gisPortalBundle,
        ImportScenario.gisPortalBundle => ImportScenario.billingXls,
        _ => null,
      };

  Widget _houseBoilerOverrideRow({
    required String address,
    required String addressKey,
    required int rowsCount,
    required int? currentBoilerId,
    required String keyPrefix,
    bool readOnly = false,
    String? fallbackName,
  }) {
    final cs = Theme.of(context).colorScheme;
    final hasValid = _boilerHouses.any((b) => b.id == currentBoilerId);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '• $address ($rowsCount стр.)',
            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          if (readOnly || _boilerHouses.isEmpty)
            Text(
              '  Котельная: ${fallbackName ?? _boilerName(currentBoilerId)}',
              style: TextStyle(
                fontSize: 11.5,
                color: cs.onSurface.withAlpha(160),
              ),
            )
          else
            DropdownButtonFormField<int?>(
              key: ValueKey('${keyPrefix}_$addressKey'),
              initialValue: hasValid ? currentBoilerId : null,
              isExpanded: true,
              decoration: InputDecoration(
                isDense: true,
                labelText: 'Котельная для этого дома',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              ),
              items: [
                const DropdownMenuItem<int?>(
                  value: null,
                  child: Text('— По умолчанию —'),
                ),
                for (final bh in _boilerHouses)
                  DropdownMenuItem<int?>(
                    value: bh.id,
                    child: Text(bh.name, overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: _busy
                  ? null
                  : (bhId) {
                      _setPolicy(
                        _currentPolicy.copyWith(
                          missing: _currentPolicy.missing.withHouseBoiler(
                            addressKey,
                            bhId,
                          ),
                        ),
                        persist: false,
                        invalidateResult: false,
                      );
                    },
            ),
        ],
      ),
    );
  }

  Widget _reconciliationSessionTile(
    Map<String, dynamic> sess,
    ColorScheme cs,
    Color accent,
    Color green,
    Color orange,
    Color red,
  ) {
    final sid = (sess['session_id'] ?? '').toString();
    final isAccounts = sess['entity_type'] == 'accounts';
    final title = (sess['title'] ??
            (isAccounts
                ? 'ГИС ЖКХ ↔ База: Лицевые счета'
                : 'ГИС ЖКХ ↔ База: Дома'))
        .toString();
    final stats =
        (sess['stats'] as Map?)?.cast<String, dynamic>() ?? const {};
    final auto = (stats['auto'] as num?)?.toInt() ?? 0;
    final notInDb = (stats['not_found'] as num?)?.toInt() ?? 0;
    final notInGis = (stats['unmatched_reference'] as num?)?.toInt() ?? 0;

    return Container(
      key: ValueKey('gis_rec_session_${sess['entity_type']}'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: cs.surface.withAlpha(155),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: cs.outlineVariant.withAlpha(110)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    IosStatusPill(label: 'Совпало: $auto', color: green),
                    IosStatusPill(label: 'Нет в Базе: $notInDb', color: red),
                    IosStatusPill(label: 'Нет в ГИС: $notInGis', color: orange),
                  ],
                ),
              ],
            ),
          ),
          if (sid.isNotEmpty)
            FilledButton.tonalIcon(
              key: ValueKey('open_gis_rec_${sess['entity_type']}_btn'),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => AddressCompareScreen(initialSessionId: sid),
                ),
              ),
              icon: const Icon(Icons.open_in_new_rounded, size: 15),
              label: const Text('Открыть'),
            ),
        ],
      ),
    );
  }

  Widget _xlsDiagnosticsCard(
    XlsDiagnosticsSummary diag,
    ColorScheme cs,
    Color accent,
    Color orange,
    Color red,
  ) {
    final borderColor = diag.hasCriticalWarnings
        ? red
        : (diag.warningCount > 0 ? orange : accent);

    return Container(
      key: const ValueKey('xls_diagnostics_card'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: borderColor.withAlpha(18),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: borderColor.withAlpha(105)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                diag.hasCriticalWarnings
                    ? Icons.error_outline_rounded
                    : (diag.warningCount > 0
                        ? Icons.warning_amber_rounded
                        : Icons.verified_outlined),
                size: 18,
                color: borderColor,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Автопроверка XLS (${diag.items.length})',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: borderColor,
                  ),
                ),
              ),
              Wrap(
                spacing: 4,
                children: [
                  if (diag.criticalCount > 0)
                    IosStatusPill(
                      label: 'Критично: ${diag.criticalCount}',
                      color: red,
                    ),
                  if (diag.warningCount > 0)
                    IosStatusPill(
                      label: 'Внимание: ${diag.warningCount}',
                      color: orange,
                    ),
                  if (diag.infoCount > 0)
                    IosStatusPill(
                      label: 'Инфо: ${diag.infoCount}',
                      color: accent,
                    ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 8),
          for (final item in diag.items) ...[
            Builder(
              builder: (_) {
                final color = item.isCritical
                    ? red
                    : (item.isWarning ? orange : accent);
                final icon = item.isCritical
                    ? Icons.error_rounded
                    : (item.isWarning
                        ? Icons.warning_amber_rounded
                        : Icons.info_outline_rounded);
                return Container(
                  key: ValueKey('xls_diag_item_${item.code}'),
                  margin: const EdgeInsets.only(bottom: 6),
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    color: cs.surface.withAlpha(170),
                    borderRadius: BorderRadius.circular(9),
                    border: Border.all(color: color.withAlpha(90)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(icon, size: 17, color: color),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              item.title,
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                color: color,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              item.message,
                              style: TextStyle(
                                fontSize: 11.5,
                                color: cs.onSurface.withAlpha(205),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ],
        ],
      ),
    );
  }
}
