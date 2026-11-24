import 'dart:async';
import 'dart:io' show Platform;

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../models/address_matcher_models.dart';
import '../services/address_matcher_service.dart';
import '../services/file_export_helper.dart';
import '../services/secure_storage_service.dart';
import '../utils/app_theme.dart';
import '../widgets/address_matcher_widgets.dart';
import '../widgets/ios_ui.dart';

/// Экран «Сравнение адресов» (Настройки → Справочники → Сравнение адресов).
///
/// Поддерживает:
///   • Сравнение 2 внешних файлов (.xlsx / .xls / .csv) друг с другом
///   • Сравнение внешнего файла с базой адресов сервера (в любую сторону)
///   • Быстрый запуск на шаблонах из папки Шаблоны/ (строго на чтение)
///   • Поменять местами (Эталон ↔ Проверяемый)
///   • Динамический пересчёт порогов из SQLite без перезапуска парсера/LLM
///   • Очередь HITL-модерации с горячими клавишами (1/2/3, 0, →, Ctrl+Z),
///     Active Learning («Применить ко всем похожим строкам») и живым поиском по эталону
///   • Cost Guard для LLM / DaData, редактор словаря ABBREV_MAP и экспорт .xlsx
class AddressCompareScreen extends ConsumerStatefulWidget {
  const AddressCompareScreen({super.key});

  @override
  ConsumerState<AddressCompareScreen> createState() =>
      _AddressCompareScreenState();
}

class _AddressCompareScreenState extends ConsumerState<AddressCompareScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  final FocusNode _hitlFocusNode = FocusNode();

  // ── Состояние вкладки 1: Настройка источников и параметров ──
  MatcherTemplatesSummary? _summary;
  List<MatcherSessionInfo> _recentSessions = [];
  bool _loadingMeta = true;
  bool _uploadingSource = false;
  bool _uploadingRef = false;
  bool _starting = false;

  MatcherSideState _source = const MatcherSideState(kind: 'upload');
  MatcherSideState _reference = const MatcherSideState(kind: 'server_db');

  // Пороги и опции алгоритма
  double _autoThreshold = 95;
  double _reviewThreshold = 60;
  double _minMargin = 8;
  bool _useLearnedRules = true;
  bool _exportColorHighlight = true;
  bool _exportIncludeSummary = true;

  // Опциональные LLM / DaData поля (сохраняются локально в SecureStorage / Keychain)
  bool _useLlm = false;
  bool _useDadata = false;
  bool _showApiSettings = false;
  bool _credentialsSavedLocally = false;
  bool _llmKeySavedLocally = false;
  bool _llmServerConfigured = false;
  bool _testingDaData = false;
  bool _testingLlm = false;
  bool? _llmTestOk;
  String? _llmTestMessage;
  List<String> _llmAvailableModels = [];
  bool _showLlmKey = false;
  bool _showDaDataKey = false;
  bool _showDaDataSecret = false;
  final TextEditingController _llmUrlCtrl =
      TextEditingController(text: 'http://127.0.0.1:11435/ollama/v1');
  final TextEditingController _llmModelCtrl =
      TextEditingController(text: 'qwen2.5:7b');
  final TextEditingController _llmKeyCtrl = TextEditingController();
  final TextEditingController _dadataKeyCtrl = TextEditingController();
  final TextEditingController _dadataSecretCtrl = TextEditingController();
  final TextEditingController _maxCallsCtrl =
      TextEditingController(text: '200');
  String _dadataMode = 'clean';

  // ── Состояние активной сессии (вкладки 2, 3, 4) ──
  MatcherSessionInfo? _session;
  Timer? _pollTimer;
  Timer? _reclassifyDebounce;

  // Вкладка 2: таблица результатов + мультивыбор + Quick-Edit Drawer + пагинация
  static const int _resultsPageSize = 150;
  final ScrollController _resultsScrollCtrl = ScrollController();
  String _resultsFilter = 'all';
  String _resultsQuery = '';
  int _resultsPage = 0;
  final TextEditingController _resultsSearchCtrl = TextEditingController();
  List<MatcherRowItem> _resultsItems = [];
  int _resultsTotal = 0;
  bool _loadingResults = false;
  final Set<int> _selectedRowIds = {};
  MatcherRowItem? _quickEditItem;

  // Вкладка 3: HITL модерация (card | table | groups)
  String _hitlViewMode = 'card';
  List<MatcherRowItem> _moderationQueue = [];
  List<MatcherStreetGroup> _streetGroups = [];
  final Map<String, Set<int>> _groupCheckedIds = {};
  int _moderationIndex = 0;
  bool _loadingModeration = false;
  bool _submittingDecision = false;
  bool _applyToStreet = false;
  final TextEditingController _manualRefSearchCtrl = TextEditingController();
  List<MatcherReferenceItem> _manualRefResults = [];
  bool _searchingRef = false;
  Timer? _refSearchDebounce;

  // Вкладка 4: Словарь и правила + экспорт
  MatcherRulesData? _rulesData;
  bool _loadingRules = false;
  bool _exporting = false;
  final Set<String> _exportOnlyStatuses = {};
  final TextEditingController _abbrCtrl = TextEditingController();
  final TextEditingController _expansionCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 4, vsync: this);
    _tabController.addListener(() {
      if (!_tabController.indexIsChanging) {
        if (_tabController.index == 2 && _session?.isCompleted == true) {
          _hitlFocusNode.requestFocus();
          _loadModerationQueue();
        } else if (_tabController.index == 3) {
          _loadRules();
        }
      }
    });
    _initLoad();
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _reclassifyDebounce?.cancel();
    _refSearchDebounce?.cancel();
    _tabController.dispose();
    _hitlFocusNode.dispose();
    _resultsScrollCtrl.dispose();
    _llmUrlCtrl.dispose();
    _llmModelCtrl.dispose();
    _llmKeyCtrl.dispose();
    _dadataKeyCtrl.dispose();
    _dadataSecretCtrl.dispose();
    _maxCallsCtrl.dispose();
    _resultsSearchCtrl.dispose();
    _manualRefSearchCtrl.dispose();
    _abbrCtrl.dispose();
    _expansionCtrl.dispose();
    super.dispose();
  }

  Future<void> _initLoad() async {
    setState(() => _loadingMeta = true);
    try {
      final svc = ref.read(addressMatcherServiceProvider);
      final secureStorage = ref.read(secureStorageServiceProvider);
      final results = await Future.wait([
        svc.getTemplatesAndServerSummary(),
        svc.listSessions(limit: 10),
        svc.getRules(),
        secureStorage.getAddressMatcherCredentials(),
        svc.getLlmStatus().catchError((_) => <String, dynamic>{}),
      ]);
      if (!mounted) return;
      final summary = results[0] as MatcherTemplatesSummary;
      final sessions = results[1] as List<MatcherSessionInfo>;
      final rules = results[2] as MatcherRulesData;
      final creds = results[3] as AddressMatcherApiCredentials;
      final llmStatus = results[4] as Map<String, dynamic>;

      final serverDefaultUrl =
          (llmStatus['default_base_url'] as String?)?.trim() ?? '';
      final serverDefaultModel =
          (llmStatus['default_model'] as String?)?.trim() ?? '';

      _dadataKeyCtrl.text = creds.dadataApiKey;
      _dadataSecretCtrl.text = creds.dadataSecretKey;
      _llmKeyCtrl.text = creds.llmApiKey;
      _llmUrlCtrl.text = creds.hasLlmBaseUrl
          ? creds.llmBaseUrl
          : (serverDefaultUrl.isNotEmpty
              ? serverDefaultUrl
              : 'http://127.0.0.1:11435/ollama/v1');
      _llmModelCtrl.text = creds.hasLlmModel
          ? creds.llmModel
          : (serverDefaultModel.isNotEmpty ? serverDefaultModel : 'qwen2.5:7b');
      _maxCallsCtrl.text = creds.maxApiCalls;

      setState(() {
        _summary = summary;
        _recentSessions = sessions;
        _rulesData = rules;
        _dadataMode = creds.dadataMode;
        _llmKeySavedLocally = creds.hasLlmKey;
        _llmServerConfigured = llmStatus['server_configured'] == true;
        _credentialsSavedLocally = creds.hasDaDataKey || creds.hasLlmKey;
        if (creds.hasDaDataKey) _useDadata = true;
        if (creds.hasLlmKey) _useLlm = true;
        _loadingMeta = false;
      });

      // Подгружаем превью базы сервера, если она выбрана по умолчанию
      if (_reference.kind == 'server_db') {
        await _refreshServerPreview(isSource: false);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _loadingMeta = false);
      _showSnack('Ошибка загрузки настроек: ${_errText(e)}', isError: true);
    }
  }

  // ── Работа с источниками (файлы / база сервера / шаблоны / swap) ─────────

  Future<void> _pickAndUploadFile({required bool isSource}) async {
    final picked = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['xlsx', 'xls', 'csv'],
      withData: true,
    );
    final f = picked?.files.singleOrNull;
    if (f == null) return;

    setState(() {
      if (isSource) {
        _uploadingSource = true;
      } else {
        _uploadingRef = true;
      }
    });

    try {
      final svc = ref.read(addressMatcherServiceProvider);
      final info = await svc.uploadFile(
        filePath: f.path,
        bytes: f.path == null ? f.bytes : null,
        filename: f.name,
      );
      if (!mounted) return;
      final updated = _buildSideFromFile(info, kind: 'upload');
      setState(() {
        if (isSource) {
          _source = updated;
        } else {
          _reference = updated;
        }
      });
    } catch (e) {
      if (mounted) {
        _showSnack('Ошибка загрузки файла: ${_errText(e)}', isError: true);
      }
    } finally {
      if (mounted) {
        setState(() {
          if (isSource) {
            _uploadingSource = false;
          } else {
            _uploadingRef = false;
          }
        });
      }
    }
  }

  Future<void> _loadTemplatePair() async {
    setState(() {
      _uploadingSource = true;
      _uploadingRef = true;
    });
    try {
      final svc = ref.read(addressMatcherServiceProvider);
      final res = await Future.wait([
        svc.inspectTemplate('compare'),
        svc.inspectTemplate('reference'),
      ]);
      if (!mounted) return;
      setState(() {
        _source = _buildSideFromFile(res[0], kind: 'template');
        _reference = _buildSideFromFile(res[1], kind: 'template');
      });
      _showSnack('Загружены шаблоны: сравнение.xlsx ↔ адреса для сравнения.xlsx');
    } catch (e) {
      if (mounted) {
        _showSnack('Не удалось открыть шаблоны: ${_errText(e)}', isError: true);
      }
    } finally {
      if (mounted) {
        setState(() {
          _uploadingSource = false;
          _uploadingRef = false;
        });
      }
    }
  }

  MatcherSideState _buildSideFromFile(
    InspectedFileInfo info, {
    required String kind,
  }) {
    final firstSheet = info.sheets.isNotEmpty ? info.sheets.first : null;
    final cols = firstSheet?.columns ?? const [];
    final guessedAddr = _guessColumn(cols, ['адрес', 'новый адрес', 'address']) ??
        (cols.isNotEmpty ? cols.first : null);
    final guessedFias = _guessColumn(cols, ['фиас', 'fias', 'guid']);
    final guessedCity = _guessColumn(cols, ['город', 'н.п', 'locality']);
    final guessedStreet = _guessColumn(cols, ['улица', 'street']);
    final guessedHouse = _guessColumn(cols, ['дом', 'house']);
    final isMulti = guessedStreet != null &&
        guessedHouse != null &&
        guessedAddr == null;

    return MatcherSideState(
      kind: kind,
      fileInfo: info,
      sheetName: firstSheet?.name,
      columnMode: isMulti ? 'multi' : 'single',
      addressColumn: guessedAddr,
      localityColumn: guessedCity,
      streetColumn: guessedStreet,
      houseColumn: guessedHouse,
      fiasColumn: guessedFias,
    );
  }

  String? _guessColumn(List<String> cols, List<String> needles) {
    for (final c in cols) {
      final low = c.toLowerCase();
      for (final n in needles) {
        if (low.contains(n)) return c;
      }
    }
    return null;
  }

  Future<void> _refreshServerPreview({required bool isSource}) async {
    final side = isSource ? _source : _reference;
    try {
      final preview =
          await ref.read(addressMatcherServiceProvider).previewServerDb(
                scope: side.serverScope,
                boilerHouseId: side.boilerHouseId,
              );
      if (!mounted) return;
      setState(() {
        if (isSource) {
          _source = _source.copyWith(serverPreview: preview);
        } else {
          _reference = _reference.copyWith(serverPreview: preview);
        }
      });
    } catch (_) {}
  }

  void _swapSides() {
    setState(() {
      final tmp = _source;
      _source = _reference;
      _reference = tmp;
    });
    _showSnack('Проверяемый список и Эталон поменяны местами');
  }

  void _applyPreset(String preset) async {
    if (preset == 'two_files') {
      setState(() {
        _source = _source.kind == 'upload'
            ? _source
            : const MatcherSideState(kind: 'upload');
        _reference = _reference.kind == 'upload'
            ? _reference
            : const MatcherSideState(kind: 'upload');
      });
    } else if (preset == 'file_vs_server') {
      setState(() {
        _source = _source.kind == 'upload'
            ? _source
            : const MatcherSideState(kind: 'upload');
        _reference = _reference.kind == 'server_db'
            ? _reference
            : const MatcherSideState(kind: 'server_db', serverScope: 'all');
      });
      await _refreshServerPreview(isSource: false);
    } else if (preset == 'templates') {
      await _loadTemplatePair();
    }
  }

  // ── Запуск сессии, опрос прогресса, отмена ────────────────────────────────

  Future<void> _startComparison() async {
    if (!_source.isReady || !_reference.isReady) {
      _showSnack(
        'Выберите оба источника (файлы или базу адресов сервера)',
        isError: true,
      );
      return;
    }

    setState(() => _starting = true);
    try {
      final svc = ref.read(addressMatcherServiceProvider);
      final maxCalls = int.tryParse(_maxCallsCtrl.text.trim()) ?? 200;
      final sessionId = await svc.startComparison(
        source: _source,
        reference: _reference,
        config: {
          'auto_threshold': _autoThreshold,
          'review_threshold': _reviewThreshold,
          'min_margin': _minMargin,
          'use_learned_rules': _useLearnedRules,
          'export_color_highlight': _exportColorHighlight,
          'export_include_summary': _exportIncludeSummary,
          'use_llm': _useLlm,
          'use_dadata': _useDadata,
          'llm_base_url': _llmUrlCtrl.text.trim(),
          'llm_model': _llmModelCtrl.text.trim(),
          if (_llmKeyCtrl.text.trim().isNotEmpty)
            'llm_api_key': _llmKeyCtrl.text.trim(),
          if (_dadataKeyCtrl.text.trim().isNotEmpty)
            'dadata_api_key': _dadataKeyCtrl.text.trim(),
          if (_dadataSecretCtrl.text.trim().isNotEmpty)
            'dadata_secret_key': _dadataSecretCtrl.text.trim(),
          'dadata_mode': _dadataMode,
          'max_api_calls': maxCalls.clamp(1, 10000),
        },
      );
      if (!mounted) return;
      _beginPollingSession(sessionId, jumpToResultsOnDone: true);
    } catch (e) {
      if (mounted) {
        _showSnack('Ошибка запуска: ${_errText(e)}', isError: true);
      }
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  void _beginPollingSession(
    String sessionId, {
    bool jumpToResultsOnDone = false,
  }) {
    _pollTimer?.cancel();
    Future<void> pollOnce() async {
      try {
        final info = await ref
            .read(addressMatcherServiceProvider)
            .getSessionStatus(sessionId);
        if (!mounted) return;
        setState(() {
          _session = info;
          final cfg = info.config;
          if (cfg['auto_threshold'] is num) {
            _autoThreshold = (cfg['auto_threshold'] as num).toDouble();
          }
          if (cfg['review_threshold'] is num) {
            _reviewThreshold = (cfg['review_threshold'] as num).toDouble();
          }
          if (cfg['min_margin'] is num) {
            _minMargin = (cfg['min_margin'] as num).toDouble();
          }
        });

        if (!info.isRunning) {
          _pollTimer?.cancel();
          if (info.isCompleted) {
            await Future.wait([
              _loadResultsItems(),
              _loadModerationQueue(),
              _refreshRecentSessions(),
            ]);
            if (jumpToResultsOnDone && mounted) {
              _tabController.animateTo(1);
            }
          } else if (info.status == 'failed') {
            _showSnack(info.message, isError: true);
          }
        }
      } catch (e) {
        _pollTimer?.cancel();
        if (mounted) {
          _showSnack('Ошибка опроса прогресса: ${_errText(e)}', isError: true);
        }
      }
    }

    pollOnce();
    _pollTimer = Timer.periodic(const Duration(milliseconds: 700), (_) {
      pollOnce();
    });
  }

  Future<void> _openExistingSession(MatcherSessionInfo info) async {
    setState(() {
      _session = info;
      _resultsFilter = 'all';
      _resultsPage = 0;
      _moderationIndex = 0;
      final cfg = info.config;
      if (cfg['auto_threshold'] is num) {
        _autoThreshold = (cfg['auto_threshold'] as num).toDouble();
      }
      if (cfg['review_threshold'] is num) {
        _reviewThreshold = (cfg['review_threshold'] as num).toDouble();
      }
      if (cfg['min_margin'] is num) {
        _minMargin = (cfg['min_margin'] as num).toDouble();
      }
    });
    if (info.isRunning) {
      _beginPollingSession(info.sessionId, jumpToResultsOnDone: true);
    } else {
      await Future.wait([_loadResultsItems(), _loadModerationQueue()]);
      if (mounted) _tabController.animateTo(1);
    }
  }

  Future<void> _refreshRecentSessions() async {
    try {
      final list = await ref
          .read(addressMatcherServiceProvider)
          .listSessions(limit: 10);
      if (mounted) setState(() => _recentSessions = list);
    } catch (_) {}
  }

  Future<void> _cancelRunningSession() async {
    final sid = _session?.sessionId;
    if (sid == null) return;
    try {
      await ref.read(addressMatcherServiceProvider).cancelSession(sid);
      _showSnack('Запрошена отмена...');
    } catch (e) {
      _showSnack('Не удалось отменить: ${_errText(e)}', isError: true);
    }
  }

  // ── Динамический пересчёт порогов из SQLite ──────────────────────────────

  void _scheduleReclassify() {
    final sid = _session?.sessionId;
    if (sid == null || _session?.isCompleted != true) return;
    _reclassifyDebounce?.cancel();
    _reclassifyDebounce = Timer(const Duration(milliseconds: 220), () async {
      try {
        final stats = await ref.read(addressMatcherServiceProvider).reclassify(
              sessionId: sid,
              autoThreshold: _autoThreshold,
              reviewThreshold: _reviewThreshold,
              minMargin: _minMargin,
            );
        if (!mounted) return;
        setState(() {
          if (_session != null) {
            _session = MatcherSessionInfo(
              sessionId: _session!.sessionId,
              status: _session!.status,
              stage: _session!.stage,
              progressCurrent: _session!.progressCurrent,
              progressTotal: _session!.progressTotal,
              message: _session!.message,
              sourceMeta: _session!.sourceMeta,
              referenceMeta: _session!.referenceMeta,
              config: {
                ..._session!.config,
                'auto_threshold': _autoThreshold,
                'review_threshold': _reviewThreshold,
                'min_margin': _minMargin,
              },
              stats: stats,
              createdAt: _session!.createdAt,
            );
          }
        });
        await Future.wait([_loadResultsItems(), _loadModerationQueue()]);
      } catch (e) {
        if (mounted) {
          _showSnack('Ошибка пересчёта: ${_errText(e)}', isError: true);
        }
      }
    });
  }

  // ── Загрузка строк результатов и очереди HITL ────────────────────────────

  Future<void> _loadResultsItems() async {
    final sid = _session?.sessionId;
    if (sid == null) return;
    setState(() => _loadingResults = true);
    try {
      final page = await ref.read(addressMatcherServiceProvider).getItems(
            sessionId: sid,
            status: _resultsFilter,
            query: _resultsQuery,
            offset: _resultsPage * _resultsPageSize,
            limit: _resultsPageSize,
          );
      if (!mounted) return;
      setState(() {
        _resultsItems = page.items;
        _resultsTotal = page.total;
        _loadingResults = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() => _loadingResults = false);
      }
    }
  }

  Future<void> _loadModerationQueue() async {
    final sid = _session?.sessionId;
    if (sid == null) return;
    setState(() => _loadingModeration = true);
    try {
      final page = await ref.read(addressMatcherServiceProvider).getItems(
            sessionId: sid,
            status: 'MODERATION',
            offset: 0,
            limit: 500,
            groupByStreet: true,
          );
      if (!mounted) return;
      setState(() {
        _moderationQueue = page.items;
        _streetGroups = page.streetGroups;
        _groupCheckedIds.clear();
        for (final g in _streetGroups) {
          _groupCheckedIds[g.groupKey] = Set<int>.from(g.recommendedRowIds);
        }
        if (_moderationIndex >= _moderationQueue.length) {
          _moderationIndex =
              _moderationQueue.isEmpty ? 0 : _moderationQueue.length - 1;
        }
        _loadingModeration = false;
        _manualRefResults = [];
        _manualRefSearchCtrl.clear();
      });
    } catch (_) {
      if (mounted) setState(() => _loadingModeration = false);
    }
  }

  // ── Решения HITL, Full Override Quick-Edit, Bulk, Requery, Undo/Redo ─────

  void _applyItemInPlace(MatcherRowItem updated) {
    setState(() {
      final idx =
          _resultsItems.indexWhere((e) => e.rowIndex == updated.rowIndex);
      if (idx >= 0) {
        _resultsItems[idx] = updated;
      }
      if (_quickEditItem?.rowIndex == updated.rowIndex) {
        _quickEditItem = updated;
      }
    });
  }

  void _openQuickEdit(MatcherRowItem item) {
    final isDocked =
        MediaQuery.sizeOf(context).width >= 960 && _tabController.index == 1;
    setState(() => _quickEditItem = item);
    if (!isDocked) {
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
        ),
        builder: (sheetCtx) => DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.85,
          maxChildSize: 0.95,
          minChildSize: 0.5,
          builder: (_, scrollCtrl) => SingleChildScrollView(
            controller: scrollCtrl,
            padding: const EdgeInsets.all(14),
            child: StatefulBuilder(
              builder: (_, setModalState) {
                final cur = _quickEditItem ?? item;
                return QuickEditRowPanel(
                  item: cur,
                  onClose: () => Navigator.pop(sheetCtx),
                  onSaveAction: ({
                    required String action,
                    int? refIndex,
                    String? customText,
                    String? comment,
                    bool applyToStreet = false,
                  }) async {
                    await _handleQuickEditSave(
                      item: cur,
                      action: action,
                      refIndex: refIndex,
                      customText: customText,
                      comment: comment,
                      applyToStreet: applyToStreet,
                    );
                    if (sheetCtx.mounted) setModalState(() {});
                  },
                  onRequery: (q) async {
                    await _handleQuickEditRequery(cur.rowIndex, q);
                    if (sheetCtx.mounted) setModalState(() {});
                  },
                  onSearchReference: (q) => ref
                      .read(addressMatcherServiceProvider)
                      .searchReference(
                        sessionId: _session!.sessionId,
                        query: q,
                        limit: 25,
                      ),
                );
              },
            ),
          ),
        ),
      ).whenComplete(() {
        if (mounted) setState(() => _quickEditItem = null);
      });
    }
  }

  Future<void> _handleQuickEditSave({
    required MatcherRowItem item,
    required String action,
    int? refIndex,
    String? customText,
    String? comment,
    bool applyToStreet = false,
  }) async {
    final sid = _session?.sessionId;
    if (sid == null) return;
    try {
      final resp = await ref.read(addressMatcherServiceProvider).patchRow(
            sessionId: sid,
            rowIndex: item.rowIndex,
            action: action,
            refIndex: refIndex,
            customText: customText,
            comment: comment,
            applyToStreet: applyToStreet,
          );
      if (!mounted) return;
      final newStats = MatcherStats.fromJson(
        (resp['stats'] as Map?)?.cast<String, dynamic>() ?? const {},
      );
      _updateSessionStats(newStats);
      final wasDisputed = item.effectiveStatus == 'DISPUTED';
      MatcherRowItem? updatedItem;
      if (resp['item'] is Map) {
        updatedItem =
            MatcherRowItem.fromJson((resp['item'] as Map).cast<String, dynamic>());
        _applyItemInPlace(updatedItem);
      }
      final autoCnt = (resp['auto_resolved_count'] as num?)?.toInt() ?? 0;
      if (autoCnt > 0) {
        _showSnack('Применено ко всей улице: закрыто ещё $autoCnt строк(и)');
        await _loadResultsItems();
      } else {
        _showSnack('Строка #${item.rowIndex + 1} обновлена');
      }
      await _loadModerationQueue();

      // Если оператор закрыл спорную строку в боковой панели — переводим фокус
      // на следующую непроверенную без сброса скролла и страницы (п. 8.2)
      if (mounted &&
          wasDisputed &&
          updatedItem != null &&
          updatedItem.effectiveStatus != 'DISPUTED' &&
          _quickEditItem != null &&
          MediaQuery.sizeOf(context).width >= 960 &&
          _tabController.index == 1) {
        final nextDisputed = _findNextDisputedInResults(item.rowIndex);
        if (nextDisputed != null) {
          setState(() => _quickEditItem = nextDisputed);
        }
      }
    } catch (e) {
      if (mounted) _showSnack('Ошибка сохранения: ${_errText(e)}', isError: true);
    }
  }

  Future<void> _handleQuickEditRequery(int rowIndex, String queryText) async {
    final sid = _session?.sessionId;
    if (sid == null || queryText.isEmpty) return;
    try {
      final resp = await ref.read(addressMatcherServiceProvider).requeryRow(
            sessionId: sid,
            rowIndex: rowIndex,
            queryText: queryText,
          );
      if (!mounted) return;
      if (resp['stats'] is Map) {
        _updateSessionStats(
          MatcherStats.fromJson((resp['stats'] as Map).cast<String, dynamic>()),
        );
      }
      if (resp['item'] is Map) {
        _applyItemInPlace(
          MatcherRowItem.fromJson((resp['item'] as Map).cast<String, dynamic>()),
        );
      }
      await _loadModerationQueue();
      _showSnack('Кандидаты обновлены по запросу «$queryText»');
    } catch (e) {
      if (mounted) _showSnack('Ошибка перепоиска: ${_errText(e)}', isError: true);
    }
  }

  Future<void> _runBulkAction(
    String action, {
    List<int>? customIds,
    bool saveStreetRule = true,
  }) async {
    final sid = _session?.sessionId;
    final ids = customIds ?? _selectedRowIds.toList();
    if (sid == null || ids.isEmpty) return;
    try {
      final resp = await ref.read(addressMatcherServiceProvider).bulkUpdateRows(
            sessionId: sid,
            rowIds: ids,
            action: action,
            saveStreetRule: saveStreetRule,
          );
      if (!mounted) return;
      final cnt = (resp['updated_count'] as num?)?.toInt() ?? 0;
      if (resp['stats'] is Map) {
        _updateSessionStats(
          MatcherStats.fromJson((resp['stats'] as Map).cast<String, dynamic>()),
        );
      }
      for (final rawIt in (resp['updated_items'] as List? ?? const [])) {
        if (rawIt is Map) {
          _applyItemInPlace(
            MatcherRowItem.fromJson(rawIt.cast<String, dynamic>()),
          );
        }
      }
      setState(() => _selectedRowIds.clear());
      await Future.wait([_loadModerationQueue(), _loadResultsItems()]);
      _showSnack('Обновлено строк: $cnt (можно отменить Ctrl+Z)');
    } catch (e) {
      if (mounted) {
        _showSnack('Ошибка массовой операции: ${_errText(e)}', isError: true);
      }
    }
  }

  Future<void> _redoLastDecision() async {
    final sid = _session?.sessionId;
    if (sid == null) return;
    try {
      final resp =
          await ref.read(addressMatcherServiceProvider).redoDecision(sid);
      if (!mounted) return;
      final redone = resp['redone'] as bool? ?? false;
      if (!redone) {
        _showSnack('Нет действий для повтора');
        return;
      }
      final newStats = MatcherStats.fromJson(
        (resp['stats'] as Map?)?.cast<String, dynamic>() ?? const {},
      );
      _updateSessionStats(newStats);
      await Future.wait([_loadModerationQueue(), _loadResultsItems()]);
      _showSnack('Действие повторено (Ctrl+Shift+Z)');
    } catch (e) {
      if (mounted) {
        _showSnack('Ошибка повтора: ${_errText(e)}', isError: true);
      }
    }
  }

  Future<void> _submitDecision({
    required MatcherRowItem item,
    required String action,
    int? refIndex,
  }) async {
    final sid = _session?.sessionId;
    if (sid == null || _submittingDecision) return;
    setState(() => _submittingDecision = true);
    try {
      final resp = await ref.read(addressMatcherServiceProvider).decideItem(
            sessionId: sid,
            rowIndex: item.rowIndex,
            action: action,
            refIndex: refIndex,
            applyToStreet: action == 'select' ? _applyToStreet : false,
          );
      if (!mounted) return;

      final autoCnt = (resp['auto_resolved_count'] as num?)?.toInt() ?? 0;
      final newStats = MatcherStats.fromJson(
        (resp['stats'] as Map?)?.cast<String, dynamic>() ?? const {},
      );
      _updateSessionStats(newStats);

      if (autoCnt > 0) {
        _showSnack(
          'Правило улицы сохранено! Автоматически закрыто ещё $autoCnt строк(и)',
        );
      }

      setState(() {
        _applyToStreet = false;
        _submittingDecision = false;
      });
      await Future.wait([_loadModerationQueue(), _loadResultsItems()]);
    } catch (e) {
      if (mounted) {
        setState(() => _submittingDecision = false);
        _showSnack('Ошибка сохранения: ${_errText(e)}', isError: true);
      }
    }
  }

  Future<void> _undoLastDecision() async {
    final sid = _session?.sessionId;
    if (sid == null) return;
    try {
      final resp =
          await ref.read(addressMatcherServiceProvider).undoDecision(sid);
      if (!mounted) return;
      final undone = resp['undone'] as bool? ?? false;
      if (!undone) {
        _showSnack('Нет действий для отмены');
        return;
      }
      final newStats = MatcherStats.fromJson(
        (resp['stats'] as Map?)?.cast<String, dynamic>() ?? const {},
      );
      _updateSessionStats(newStats);
      await Future.wait([_loadModerationQueue(), _loadResultsItems()]);
      _showSnack('Последнее решение отменено (Ctrl+Z)');
    } catch (e) {
      if (mounted) {
        _showSnack('Ошибка отмены: ${_errText(e)}', isError: true);
      }
    }
  }

  void _updateSessionStats(MatcherStats newStats) {
    if (_session == null) return;
    setState(() {
      _session = MatcherSessionInfo(
        sessionId: _session!.sessionId,
        status: _session!.status,
        stage: _session!.stage,
        progressCurrent: _session!.progressCurrent,
        progressTotal: _session!.progressTotal,
        message: _session!.message,
        sourceMeta: _session!.sourceMeta,
        referenceMeta: _session!.referenceMeta,
        config: _session!.config,
        stats: newStats,
        createdAt: _session!.createdAt,
      );
    });
  }

  void _onManualRefSearchChanged(String q) {
    final sid = _session?.sessionId;
    if (sid == null) return;
    _refSearchDebounce?.cancel();
    if (q.trim().isEmpty) {
      setState(() => _manualRefResults = []);
      return;
    }
    _refSearchDebounce = Timer(const Duration(milliseconds: 250), () async {
      setState(() => _searchingRef = true);
      try {
        final hits = await ref
            .read(addressMatcherServiceProvider)
            .searchReference(sessionId: sid, query: q.trim(), limit: 25);
        if (mounted) {
          setState(() {
            _manualRefResults = hits;
            _searchingRef = false;
          });
        }
      } catch (_) {
        if (mounted) setState(() => _searchingRef = false);
      }
    });
  }

  // ── Сохранение и проверка ключей DaData / LLM в Keychain / Keystore ──────

  /// Очищает случайные префиксы вида `ADDRESS_MATCHER_DADATA_API_KEY=...`
  /// или суффиксы вроде ` — API-ключ.` при копировании из документации.
  static String _cleanKeyInput(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return '';
    if (s.contains('=')) {
      final idx = s.indexOf('=');
      final left = s.substring(0, idx).trim();
      if (RegExp(r'^[A-Z0-9_]+$').hasMatch(left)) {
        s = s.substring(idx + 1).trim();
      }
    }
    // Если вставили строку вида "<ключ> — API-ключ." — берём первый токен до пробела/тире
    final dashIdx = s.indexOf(' —');
    if (dashIdx > 0) {
      s = s.substring(0, dashIdx).trim();
    }
    return s.replaceAll('"', '').replaceAll("'", '').trim();
  }

  Future<void> _saveApiCredentialsLocally({bool silent = false}) async {
    final cleanDdKey = _cleanKeyInput(_dadataKeyCtrl.text);
    final cleanDdSecret = _cleanKeyInput(_dadataSecretCtrl.text);
    final cleanLlmKey = _cleanKeyInput(_llmKeyCtrl.text);
    final cleanLlmUrl = _llmUrlCtrl.text.trim();
    final cleanLlmModel = _llmModelCtrl.text.trim();
    final cleanMaxCalls = _maxCallsCtrl.text.trim().isEmpty
        ? '200'
        : _maxCallsCtrl.text.trim();

    _dadataKeyCtrl.text = cleanDdKey;
    _dadataSecretCtrl.text = cleanDdSecret;
    _llmKeyCtrl.text = cleanLlmKey;

    final creds = AddressMatcherApiCredentials(
      dadataApiKey: cleanDdKey,
      dadataSecretKey: cleanDdSecret,
      dadataMode: _dadataMode,
      llmApiKey: cleanLlmKey,
      llmBaseUrl: cleanLlmUrl.isNotEmpty
          ? cleanLlmUrl
          : 'http://127.0.0.1:11435/ollama/v1',
      llmModel: cleanLlmModel.isNotEmpty ? cleanLlmModel : 'qwen2.5:7b',
      maxApiCalls: cleanMaxCalls,
    );

    await ref
        .read(secureStorageServiceProvider)
        .saveAddressMatcherCredentials(creds);
    if (!mounted) return;
    setState(() {
      _llmKeySavedLocally = creds.hasLlmKey;
      _credentialsSavedLocally = creds.hasDaDataKey || creds.hasLlmKey;
    });
    if (!silent) {
      _showSnack('Ключи сохранены в защищённом хранилище устройства');
    }
  }

  Future<void> _saveLlmCredentialsLocally() async {
    final cleanLlmKey = _cleanKeyInput(_llmKeyCtrl.text);
    final cleanLlmUrl = _llmUrlCtrl.text.trim();
    final cleanLlmModel = _llmModelCtrl.text.trim();
    _llmKeyCtrl.text = cleanLlmKey;

    await ref.read(secureStorageServiceProvider).saveAddressMatcherLlmCredentials(
          llmApiKey: cleanLlmKey,
          llmBaseUrl: cleanLlmUrl.isNotEmpty
              ? cleanLlmUrl
              : 'http://127.0.0.1:11435/ollama/v1',
          llmModel: cleanLlmModel.isNotEmpty ? cleanLlmModel : 'qwen2.5:7b',
        );
    if (!mounted) return;
    setState(() {
      _llmKeySavedLocally = cleanLlmKey.isNotEmpty;
      _credentialsSavedLocally =
          _llmKeySavedLocally || _dadataKeyCtrl.text.trim().isNotEmpty;
    });
    _showSnack('Ключ LLM сохранён в защищённом хранилище устройства');
  }

  Future<void> _deleteLlmKeyLocally() async {
    await ref.read(secureStorageServiceProvider).clearAddressMatcherLlmKey();
    if (!mounted) return;
    _llmKeyCtrl.clear();
    setState(() {
      _llmKeySavedLocally = false;
      _llmTestOk = null;
      _llmTestMessage = null;
      _llmAvailableModels = [];
      _credentialsSavedLocally = _dadataKeyCtrl.text.trim().isNotEmpty;
    });
    _showSnack('Ключ LLM удалён с устройства');
  }

  Future<void> _testLlmCredentials() async {
    if (_testingLlm) return;
    final cleanKey = _cleanKeyInput(_llmKeyCtrl.text);
    _llmKeyCtrl.text = cleanKey;
    setState(() {
      _testingLlm = true;
      _llmTestOk = null;
      _llmTestMessage = null;
    });
    try {
      final res = await ref
          .read(addressMatcherServiceProvider)
          .testLlmConnection(
            llmBaseUrl: _llmUrlCtrl.text.trim(),
            llmApiKey: cleanKey,
            llmModel: _llmModelCtrl.text.trim(),
          );
      if (!mounted) return;
      final ok = res['ok'] == true;
      final models = ((res['available_models'] as List?) ?? const [])
          .map((e) => e.toString())
          .where((e) => e.isNotEmpty)
          .toList();
      final err = (res['error'] as String?)?.trim();
      setState(() {
        _llmTestOk = ok;
        _llmAvailableModels = models;
        _llmTestMessage = ok
            ? 'Подключение успешно · моделей на сервере: ${models.length}'
            : (err?.isNotEmpty == true ? err : 'Не удалось подключиться к LLM');
      });
      _showSnack(
        _llmTestMessage!,
        isError: !ok,
      );
    } catch (e) {
      if (mounted) {
        final msg = 'Ошибка проверки LLM: ${_errText(e)}';
        setState(() {
          _llmTestOk = false;
          _llmTestMessage = msg;
        });
        _showSnack(msg, isError: true);
      }
    } finally {
      if (mounted) setState(() => _testingLlm = false);
    }
  }

  Future<void> _clearApiCredentialsLocally() async {
    await ref
        .read(secureStorageServiceProvider)
        .clearAddressMatcherCredentials();
    if (!mounted) return;
    _dadataKeyCtrl.clear();
    _dadataSecretCtrl.clear();
    _llmKeyCtrl.clear();
    setState(() {
      _credentialsSavedLocally = false;
      _llmKeySavedLocally = false;
      _llmTestOk = null;
      _llmTestMessage = null;
      _llmAvailableModels = [];
      _useDadata = false;
      _useLlm = false;
    });
    _showSnack('Сохранённые ключи удалены с устройства');
  }

  Future<void> _testDaDataCredentials() async {
    if (_testingDaData) return;
    await _saveApiCredentialsLocally(silent: true);
    setState(() => _testingDaData = true);
    try {
      final res = await ref
          .read(addressMatcherServiceProvider)
          .testDaDataConnection(
            dadataApiKey: _dadataKeyCtrl.text.trim(),
            dadataSecretKey: _dadataSecretCtrl.text.trim(),
            dadataMode: _dadataMode,
          );
      if (!mounted) return;
      final addr = (res['result'] ?? '').toString();
      _showSnack(
        addr.isNotEmpty
            ? 'DaData подключён ($_dadataMode): $addr'
            : 'Ключи DaData подтверждены ($_dadataMode)',
      );
    } catch (e) {
      if (mounted) {
        _showSnack('Ошибка DaData: ${_errText(e)}', isError: true);
      }
    } finally {
      if (mounted) setState(() => _testingDaData = false);
    }
  }

  // ── Cost Guard + запуск LLM / DaData арбитража ──────────────────────────

  Future<void> _openCostGuardDialog(String provider) async {
    final sid = _session?.sessionId;
    if (sid == null) return;

    final maxCalls = int.tryParse(_maxCallsCtrl.text.trim()) ?? 200;
    // Автоматически подставляем сохранённый ключ из защищённого хранилища, если поле пустое
    if (provider == 'llm' && _llmKeyCtrl.text.trim().isEmpty) {
      final stored = await ref
          .read(secureStorageServiceProvider)
          .getAddressMatcherCredentials();
      if (stored.hasLlmKey) {
        _llmKeyCtrl.text = stored.llmApiKey;
      }
    }
    try {
      final est = await ref
          .read(addressMatcherServiceProvider)
          .estimateEnrichment(
            sessionId: sid,
            provider: provider,
            dadataMode: _dadataMode,
            llmBaseUrl: _llmUrlCtrl.text.trim(),
            llmModel: _llmModelCtrl.text.trim(),
            maxApiCalls: maxCalls,
          );
      if (!mounted) return;

      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(
            provider == 'llm'
                ? 'Смета LLM-арбитража (Cost Guard)'
                : 'Смета DaData (${_dadataMode == 'clean' ? 'clean/address' : 'suggest'})',
          ),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Строк в «серой зоне»: ${est.grayZoneTotal}'),
                Text('Уже в SQLite-кэше (бесплатно): ${est.cachedCount}'),
                Text('Требуют запроса к API: ${est.uncachedCount}'),
                const SizedBox(height: 6),
                Text(
                  provider == 'llm'
                      ? 'Батчей LLM (по ${est.batchSize} адресов): ${est.estimatedRequests}'
                      : 'Запросов DaData: ${est.estimatedRequests}',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                Text(
                  'Ориентировочная стоимость: ~${est.estimatedCostRub.toStringAsFixed(2)} ₽',
                ),
                const SizedBox(height: 8),
                Text(
                  'Жёсткий лимит max_api_calls: ${est.maxApiCalls}',
                  style: TextStyle(
                    color: est.exceedsLimit
                        ? AppTheme.orange(ctx)
                        : Theme.of(ctx).colorScheme.onSurface.withAlpha(170),
                    fontWeight:
                        est.exceedsLimit ? FontWeight.w600 : FontWeight.normal,
                  ),
                ),
                if (est.exceedsLimit)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      '⚠️ Число запросов превышает лимит — будут обработаны только первые ${est.maxApiCalls} запросов.',
                      style: TextStyle(
                        color: AppTheme.orange(ctx),
                        fontSize: 12.5,
                      ),
                    ),
                  ),
                const SizedBox(height: 12),
                if (provider == 'llm' &&
                    _llmKeyCtrl.text.trim().isEmpty &&
                    !_llmServerConfigured)
                  TextField(
                    controller: _llmKeyCtrl,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: 'API-ключ LLM (Ollama / OpenRouter / OpenAI)',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                if (provider == 'dadata' && _dadataKeyCtrl.text.trim().isEmpty) ...[
                  TextField(
                    controller: _dadataKeyCtrl,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: 'DaData API Token',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (_dadataMode == 'clean')
                    TextField(
                      controller: _dadataSecretCtrl,
                      obscureText: true,
                      decoration: const InputDecoration(
                        labelText: 'DaData Secret Key (для clean/address)',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: est.grayZoneTotal == 0
                  ? null
                  : () => Navigator.pop(ctx, true),
              child: const Text('Запустить арбитраж'),
            ),
          ],
        ),
      );

      if (confirmed != true || !mounted) return;

      // Если ключи были введены/изменены в диалоге — сохраняем их в Keychain/Keystore устройства
      if (_dadataKeyCtrl.text.trim().isNotEmpty ||
          _llmKeyCtrl.text.trim().isNotEmpty) {
        await _saveApiCredentialsLocally(silent: true);
      }
      if (!mounted) return;

      await ref.read(addressMatcherServiceProvider).startEnrichment(
            sessionId: sid,
            provider: provider,
            llmApiKey: _cleanKeyInput(_llmKeyCtrl.text),
            llmBaseUrl: _llmUrlCtrl.text.trim(),
            llmModel: _llmModelCtrl.text.trim(),
            dadataApiKey: _cleanKeyInput(_dadataKeyCtrl.text),
            dadataSecretKey: _cleanKeyInput(_dadataSecretCtrl.text),
            dadataMode: _dadataMode,
            maxApiCalls: maxCalls,
          );
      _beginPollingSession(sid);
    } catch (e) {
      if (mounted) {
        _showSnack('Ошибка арбитража: ${_errText(e)}', isError: true);
      }
    }
  }

  // ── Словарь сокращений, правила улиц и экспорт .xlsx ──────────────────────

  Future<void> _loadRules() async {
    setState(() => _loadingRules = true);
    try {
      final data = await ref.read(addressMatcherServiceProvider).getRules();
      if (mounted) {
        setState(() {
          _rulesData = data;
          _loadingRules = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loadingRules = false);
    }
  }

  Future<void> _addAbbreviation() async {
    final abbr = _abbrCtrl.text.trim();
    final exp = _expansionCtrl.text.trim();
    if (abbr.isEmpty || exp.isEmpty) {
      _showSnack('Заполните оба поля сокращения', isError: true);
      return;
    }
    try {
      await ref
          .read(addressMatcherServiceProvider)
          .upsertAbbreviation(abbr, exp);
      _abbrCtrl.clear();
      _expansionCtrl.clear();
      await _loadRules();
      _showSnack('Сокращение «$abbr → $exp» сохранено');
    } catch (e) {
      _showSnack('Ошибка: ${_errText(e)}', isError: true);
    }
  }

  Future<void> _deleteAbbreviation(String abbr) async {
    try {
      await ref.read(addressMatcherServiceProvider).deleteAbbreviation(abbr);
      await _loadRules();
    } catch (e) {
      _showSnack('Ошибка удаления: ${_errText(e)}', isError: true);
    }
  }

  Future<void> _deleteStreetRule(int ruleId) async {
    try {
      await ref.read(addressMatcherServiceProvider).deleteStreetRule(ruleId);
      await _loadRules();
      _showSnack('Правило улицы удалено');
    } catch (e) {
      _showSnack('Ошибка удаления: ${_errText(e)}', isError: true);
    }
  }

  Future<void> _exportXlsx() async {
    final sess = _session;
    if (sess == null || !sess.isCompleted) return;

    final rem = sess.stats.disputedRemaining;
    if (rem > 0) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Остались непроверенные строки'),
          content: Text(
            'Осталось $rem непроверенных спорных адресов. '
            'Выгрузить файл как есть (они получат статус «Пропущено»)?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Вернуться к проверке'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Выгрузить как есть'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }

    setState(() => _exporting = true);
    try {
      final file = await ref.read(addressMatcherServiceProvider).exportXlsx(
            sessionId: sess.sessionId,
            colorHighlight: _exportColorHighlight,
            includeSummary: _exportIncludeSummary,
            onlyStatuses: _exportOnlyStatuses.isEmpty
                ? null
                : _exportOnlyStatuses.toList(),
          );
      final savedPath = await FileExportHelper.exportFile(
        sourceFile: file,
        fileName: p.basename(file.path),
        mimeType:
            'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        subject: 'Результат сравнения адресов',
      );
      if (mounted) {
        final isDesktop =
            Platform.isMacOS || Platform.isWindows || Platform.isLinux;
        if (savedPath != null) {
          _showSnack('Отчёт сохранён: $savedPath');
        } else if (isDesktop) {
          _showSnack('Сохранение отменено');
        } else {
          _showSnack('Отчёт готов к отправке');
        }
      }
    } catch (e) {
      if (mounted) {
        _showSnack('Ошибка экспорта: ${_errText(e)}', isError: true);
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  // ── UI Helpers ───────────────────────────────────────────────────────────

  bool _isEditingTextField() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    if (ctx.widget is EditableText) return true;
    return ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  KeyEventResult _handleResultsKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (_isEditingTextField()) return KeyEventResult.ignored;

    final hw = HardwareKeyboard.instance;
    final hasCtrlOrMeta = hw.isControlPressed || hw.isMetaPressed;
    if (hasCtrlOrMeta && event.logicalKey == LogicalKeyboardKey.keyZ) {
      if (hw.isShiftPressed) {
        _redoLastDecision();
      } else {
        _undoLastDecision();
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  KeyEventResult _handleModerationKeyEvent(
    FocusNode node,
    KeyEvent event,
    MatcherRowItem current,
  ) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    // Критично: когда фокус находится в любом TextField (живой поиск, CUSTOM_TEXT,
    // комментарий, requery, словарь) — возвращаем ignored, чтобы клавиши 1/2/3/0/→/Space/Ctrl+Z
    // нативно обрабатывались самим полем ввода!
    if (_isEditingTextField()) return KeyEventResult.ignored;

    final hw = HardwareKeyboard.instance;
    final hasCtrlOrMeta = hw.isControlPressed || hw.isMetaPressed;
    if (hasCtrlOrMeta && event.logicalKey == LogicalKeyboardKey.keyZ) {
      if (hw.isShiftPressed) {
        _redoLastDecision();
      } else {
        _undoLastDecision();
      }
      return KeyEventResult.handled;
    }

    if (_hitlViewMode != 'card' || hasCtrlOrMeta || hw.isAltPressed) {
      return KeyEventResult.ignored;
    }

    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.digit1 && current.topCandidates.isNotEmpty) {
      _submitDecision(
        item: current,
        action: 'select',
        refIndex: current.topCandidates[0].refIndex,
      );
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.digit2 && current.topCandidates.length >= 2) {
      _submitDecision(
        item: current,
        action: 'select',
        refIndex: current.topCandidates[1].refIndex,
      );
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.digit3 && current.topCandidates.length >= 3) {
      _submitDecision(
        item: current,
        action: 'select',
        refIndex: current.topCandidates[2].refIndex,
      );
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.digit0) {
      _submitDecision(item: current, action: 'not_found');
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.keyS ||
        key == LogicalKeyboardKey.space) {
      _submitDecision(item: current, action: 'skip');
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  MatcherRowItem? _findNextDisputedInResults(int afterRowIndex) {
    for (final it in _resultsItems) {
      if (it.rowIndex > afterRowIndex && it.effectiveStatus == 'DISPUTED') {
        return it;
      }
    }
    for (final it in _resultsItems) {
      if (it.effectiveStatus == 'DISPUTED') return it;
    }
    return null;
  }

  String _formatSessionDate(String iso) {
    if (iso.isEmpty) return '';
    final dt = DateTime.tryParse(iso)?.toLocal();
    if (dt == null) return iso;
    String pad(int v) => v.toString().padLeft(2, '0');
    return '${pad(dt.day)}.${pad(dt.month)}.${dt.year} ${pad(dt.hour)}:${pad(dt.minute)}';
  }

  void _showSnack(String msg, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor:
            isError ? AppTheme.red(context) : AppTheme.green(context),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  String _errText(Object e) {
    if (e is DioException) {
      final d = e.response?.data;
      if (d is Map && d['detail'] != null) return d['detail'].toString();
      return e.message ?? e.toString();
    }
    return e.toString();
  }

  // ── Build ────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final disputedBadge = _session?.stats.disputedRemaining ?? 0;

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        surfaceTintColor: Colors.transparent,
        title: const Text(
          'Сравнение адресов',
          style: TextStyle(fontWeight: FontWeight.w600, fontSize: 18),
        ),
        actions: [
          if (_session?.isCompleted == true)
            IconButton(
              icon: _exporting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.download_rounded),
              tooltip: 'Скачать результат (.xlsx)',
              onPressed: _exporting ? null : _exportXlsx,
            ),
        ],
        bottom: TabBar(
          controller: _tabController,
          isScrollable: MediaQuery.sizeOf(context).width < 600,
          labelColor: AppTheme.accent(context),
          unselectedLabelColor: onSurface.withAlpha(150),
          indicatorColor: AppTheme.accent(context),
          tabs: [
            const Tab(icon: Icon(Icons.tune_rounded, size: 18), text: 'Настройка'),
            const Tab(
              icon: Icon(Icons.analytics_outlined, size: 18),
              text: 'Результаты',
            ),
            Tab(
              icon: Badge(
                isLabelVisible: disputedBadge > 0,
                label: Text('$disputedBadge'),
                child: const Icon(Icons.fact_check_outlined, size: 18),
              ),
              text: 'Проверка',
            ),
            const Tab(
              icon: Icon(Icons.menu_book_outlined, size: 18),
              text: 'Правила и экспорт',
            ),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabController,
        children: [
          _buildSetupTab(),
          _buildResultsTab(),
          _buildModerationTab(),
          _buildRulesAndExportTab(),
        ],
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // ВКЛАДКА 1: Настройка источников (2 файла / файл vs база сервера / шаблоны)
  // ═══════════════════════════════════════════════════════════════════════════

  Widget _buildSetupTab() {
    if (_loadingMeta) {
      return const Center(child: CircularProgressIndicator());
    }
    final width = MediaQuery.sizeOf(context).width;
    final isWide = width >= 960;

    return ListView(
      padding: EdgeInsets.symmetric(
        horizontal: AppTheme.pageHorizontalPadding(width),
        vertical: 16,
      ),
      children: [
        // Быстрые сценарии сравнения
        IosGlassCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Режим сравнения',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
              ),
              const SizedBox(height: 6),
              Text(
                'Сравнивайте два внешних файла (.xlsx / .csv) друг с другом '
                'или проверяйте внешний файл по базе адресов на сервере.',
                style: TextStyle(
                  fontSize: 13,
                  color: Theme.of(context).colorScheme.onSurface.withAlpha(170),
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ChoiceChip(
                    avatar: const Icon(Icons.compare_arrows_rounded, size: 18),
                    label: const Text('Файл ↔ База сервера'),
                    selected: (_source.kind == 'upload' &&
                            _reference.kind == 'server_db') ||
                        (_source.kind == 'server_db' &&
                            _reference.kind == 'upload'),
                    onSelected: (_) => _applyPreset('file_vs_server'),
                  ),
                  ChoiceChip(
                    avatar: const Icon(Icons.file_copy_outlined, size: 18),
                    label: const Text('Два внешних файла'),
                    selected:
                        _source.kind == 'upload' && _reference.kind == 'upload',
                    onSelected: (_) => _applyPreset('two_files'),
                  ),
                  if (_summary?.templatesAvailable == true)
                    ActionChip(
                      avatar: const Icon(Icons.folder_special_outlined, size: 18),
                      label: const Text('Файлы из папки Шаблоны'),
                      onPressed: () => _applyPreset('templates'),
                    ),
                  OutlinedButton.icon(
                    onPressed: _swapSides,
                    icon: const Icon(Icons.swap_horiz_rounded, size: 18),
                    label: const Text('Поменять местами'),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        // Два блока настройки: Источник и Эталон
        if (isWide)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _buildSideCard(
                  isSource: true,
                  title: '1. Проверяемый список (Источник)',
                  subtitle: 'Колонки этого источника сохранятся в итоговом Excel',
                  side: _source,
                  uploading: _uploadingSource,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: _buildSideCard(
                  isSource: false,
                  title: '2. Эталонный справочник',
                  subtitle: 'Адреса, с которыми выполняется сопоставление',
                  side: _reference,
                  uploading: _uploadingRef,
                ),
              ),
            ],
          )
        else ...[
          _buildSideCard(
            isSource: true,
            title: '1. Проверяемый список (Источник)',
            subtitle: 'Колонки этого источника сохранятся в итоговом Excel',
            side: _source,
            uploading: _uploadingSource,
          ),
          const SizedBox(height: 12),
          Center(
            child: OutlinedButton.icon(
              onPressed: _swapSides,
              icon: const Icon(Icons.swap_vert_rounded),
              label: const Text('Поменять файлы местами (Эталон ↔ Проверяемый)'),
            ),
          ),
          const SizedBox(height: 12),
          _buildSideCard(
            isSource: false,
            title: '2. Эталонный справочник',
            subtitle: 'Адреса, с которыми выполняется сопоставление',
            side: _reference,
            uploading: _uploadingRef,
          ),
        ],

        const SizedBox(height: 14),

        // Параметры алгоритма и экспорта
        IosGlassCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Параметры алгоритма',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
              ),
              const SizedBox(height: 8),
              _buildSliderRow(
                label: 'Порог авто-совпадения',
                value: _autoThreshold,
                min: 70,
                max: 100,
                divisions: 30,
                suffix: '%',
                onChanged: (v) => setState(() => _autoThreshold = v),
              ),
              _buildSliderRow(
                label: 'Нижний порог кандидатов',
                value: _reviewThreshold,
                min: 30,
                max: 95,
                divisions: 65,
                suffix: '%',
                onChanged: (v) => setState(() => _reviewThreshold = v),
              ),
              _buildSliderRow(
                label: 'Мин. отрыв от 2-го варианта (margin)',
                value: _minMargin,
                min: 0,
                max: 30,
                divisions: 30,
                suffix: '%',
                onChanged: (v) => setState(() => _minMargin = v),
              ),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: const Text('Учитывать сохранённые правила улиц'),
                subtitle: Text(
                  'Правил в памяти: ${_rulesData?.streetRules.length ?? 0}',
                ),
                value: _useLearnedRules,
                onChanged: (v) => setState(() => _useLearnedRules = v),
              ),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: const Text('Цветовая подсветка статусов в Excel'),
                value: _exportColorHighlight,
                onChanged: (v) => setState(() => _exportColorHighlight = v),
              ),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: const Text('Добавить лист «Сводка» в Excel'),
                value: _exportIncludeSummary,
                onChanged: (v) => setState(() => _exportIncludeSummary = v),
              ),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: const Text('Использовать LLM для спорных строк'),
                subtitle: const Text(
                  'Запуск арбитража выполняется со сметой Cost Guard на вкладке «Результаты»',
                  style: TextStyle(fontSize: 12),
                ),
                value: _useLlm,
                onChanged: (v) => setState(() {
                  _useLlm = v;
                  if (v) _showApiSettings = true;
                }),
              ),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: const Text('Использовать DaData (опционально)'),
                subtitle: const Text(
                  'Стандартизация clean/address или suggest с контролем лимита запросов',
                  style: TextStyle(fontSize: 12),
                ),
                value: _useDadata,
                onChanged: (v) => setState(() {
                  _useDadata = v;
                  if (v) _showApiSettings = true;
                }),
              ),
              const Divider(height: 16),
              InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () => setState(() => _showApiSettings = !_showApiSettings),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 8,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                const Text(
                                  'Ключи DaData и LLM (сохраняются на устройстве)',
                                  style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600),
                                ),
                                if (_credentialsSavedLocally)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 7, vertical: 2),
                                    decoration: BoxDecoration(
                                      color:
                                          AppTheme.green(context).withAlpha(28),
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: Text(
                                      'Ключи сохранены',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        color: AppTheme.green(context),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'Хранятся в защищённом Keychain/Keystore устройства и не записываются в БД сервера',
                              style: TextStyle(
                                fontSize: 12,
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurface
                                    .withAlpha(155),
                              ),
                            ),
                          ],
                        ),
                      ),
                      Icon(
                        _showApiSettings
                            ? Icons.expand_less_rounded
                            : Icons.expand_more_rounded,
                      ),
                    ],
                  ),
                ),
              ),
              if (_showApiSettings) ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _dadataKeyCtrl,
                        obscureText: !_showDaDataKey,
                        decoration: InputDecoration(
                          labelText: 'DaData API Token (API-ключ)',
                          hintText: 'Вставьте API-ключ DaData',
                          border: const OutlineInputBorder(),
                          isDense: true,
                          suffixIcon: IconButton(
                            icon: Icon(
                              _showDaDataKey
                                  ? Icons.visibility_off_outlined
                                  : Icons.visibility_outlined,
                              size: 18,
                            ),
                            onPressed: () => setState(
                                () => _showDaDataKey = !_showDaDataKey),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _dadataSecretCtrl,
                        obscureText: !_showDaDataSecret,
                        decoration: InputDecoration(
                          labelText: 'DaData Secret Key (Секретный ключ)',
                          hintText: 'Для clean/address',
                          border: const OutlineInputBorder(),
                          isDense: true,
                          suffixIcon: IconButton(
                            icon: Icon(
                              _showDaDataSecret
                                  ? Icons.visibility_off_outlined
                                  : Icons.visibility_outlined,
                              size: 18,
                            ),
                            onPressed: () => setState(
                                () => _showDaDataSecret = !_showDaDataSecret),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        isExpanded: true,
                        initialValue: _dadataMode,
                        decoration: const InputDecoration(
                          labelText: 'Режим DaData',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                        items: const [
                          DropdownMenuItem(
                            value: 'clean',
                            child: Text(
                              'clean/address (платный, 20 коп.)',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          DropdownMenuItem(
                            value: 'suggest',
                            child: Text(
                              'suggest/address (бесплатный лимит)',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                        onChanged: (v) {
                          if (v != null) setState(() => _dadataMode = v);
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(
                      width: 170,
                      child: TextField(
                        controller: _maxCallsCtrl,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: 'Лимит max_api_calls',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                const Divider(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    const Text(
                      'Настройки LLM (Ollama / OpenAI-compatible)',
                      style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
                    ),
                    if (_llmKeySavedLocally)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: AppTheme.green(context).withAlpha(28),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          'Ключ сохранён в защищённом хранилище устройства',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: AppTheme.green(context),
                          ),
                        ),
                      )
                    else if (_llmServerConfigured)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: AppTheme.accent(context).withAlpha(28),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          'Ключ задан на сервере',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: AppTheme.accent(context),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _llmUrlCtrl,
                  decoration: const InputDecoration(
                    labelText: 'URL сервера LLM',
                    hintText: 'http://127.0.0.1:11435/ollama/v1 или https://.../ollama/v1',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _llmModelCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Модель LLM',
                          hintText: 'qwen2.5:7b',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _llmKeyCtrl,
                        obscureText: !_showLlmKey,
                        decoration: InputDecoration(
                          labelText: 'API-ключ LLM',
                          hintText: 'sk-ollama-...',
                          border: const OutlineInputBorder(),
                          isDense: true,
                          suffixIcon: IconButton(
                            icon: Icon(
                              _showLlmKey
                                  ? Icons.visibility_off_outlined
                                  : Icons.visibility_outlined,
                              size: 18,
                            ),
                            onPressed: () =>
                                setState(() => _showLlmKey = !_showLlmKey),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      OutlinedButton.icon(
                        onPressed: _testingLlm ? null : _testLlmCredentials,
                        icon: _testingLlm
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.wifi_tethering_rounded,
                                size: 17),
                        label: const Text('Проверить подключение'),
                      ),
                      FilledButton.tonalIcon(
                        onPressed: _saveLlmCredentialsLocally,
                        icon: const Icon(Icons.key_rounded, size: 17),
                        label: const Text('Сохранить ключ'),
                      ),
                      TextButton.icon(
                        onPressed: _deleteLlmKeyLocally,
                        icon: Icon(
                          Icons.delete_outline_rounded,
                          size: 17,
                          color: AppTheme.red(context),
                        ),
                        label: Text(
                          'Удалить ключ',
                          style: TextStyle(color: AppTheme.red(context)),
                        ),
                      ),
                    ],
                  ),
                ),
                if (_llmTestMessage != null) ...[
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: (_llmTestOk == true
                              ? AppTheme.green(context)
                              : AppTheme.red(context))
                          .withAlpha(22),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: (_llmTestOk == true
                                ? AppTheme.green(context)
                                : AppTheme.red(context))
                            .withAlpha(90),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              _llmTestOk == true
                                  ? Icons.check_circle_outline_rounded
                                  : Icons.error_outline_rounded,
                              size: 18,
                              color: _llmTestOk == true
                                  ? AppTheme.green(context)
                                  : AppTheme.red(context),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                _llmTestMessage!,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: _llmTestOk == true
                                      ? AppTheme.green(context)
                                      : AppTheme.red(context),
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (_llmAvailableModels.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            children: [
                              for (final m in _llmAvailableModels.take(12))
                                ActionChip(
                                  visualDensity: VisualDensity.compact,
                                  label: Text(
                                    m,
                                    style: const TextStyle(fontSize: 11.5),
                                  ),
                                  onPressed: () {
                                    setState(() => _llmModelCtrl.text = m);
                                    _showSnack('Выбрана модель: $m');
                                  },
                                ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                const Divider(height: 12),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      FilledButton.tonalIcon(
                        onPressed: _saveApiCredentialsLocally,
                        icon: const Icon(Icons.save_outlined, size: 17),
                        label: const Text('Сохранить ключи'),
                      ),
                      OutlinedButton.icon(
                        onPressed:
                            _testingDaData ? null : _testDaDataCredentials,
                        icon: _testingDaData
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.verified_outlined, size: 17),
                        label: const Text('Проверить DaData'),
                      ),
                      if (_credentialsSavedLocally ||
                          _dadataKeyCtrl.text.isNotEmpty ||
                          _llmKeyCtrl.text.isNotEmpty)
                        TextButton.icon(
                          onPressed: _clearApiCredentialsLocally,
                          icon: Icon(
                            Icons.delete_outline_rounded,
                            size: 17,
                            color: AppTheme.red(context),
                          ),
                          label: Text(
                            'Очистить ключи',
                            style: TextStyle(color: AppTheme.red(context)),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
              ],
            ],
          ),
        ),

        const SizedBox(height: 16),

        // Прогресс активной задачи или кнопка запуска
        if (_session?.isRunning == true) ...[
          IosGlassCard(
            padding: const EdgeInsets.all(16),
            tintColor: AppTheme.accent(context),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2.5),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        _session!.message.isNotEmpty
                            ? _session!.message
                            : 'Выполняется сравнение...',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: _cancelRunningSession,
                      icon: const Icon(Icons.stop_circle_outlined, size: 18),
                      label: const Text('Отменить'),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                LinearProgressIndicator(
                  value: _session!.progressTotal > 0
                      ? _session!.progressFraction
                      : null,
                ),
                const SizedBox(height: 6),
                Text(
                  'Этап: ${_session!.stage} · ${_session!.progressCurrent} / ${_session!.progressTotal}',
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.onSurface.withAlpha(160),
                  ),
                ),
              ],
            ),
          ),
        ] else
          SizedBox(
            height: 50,
            child: FilledButton.icon(
              onPressed: (_starting || !_source.isReady || !_reference.isReady)
                  ? null
                  : _startComparison,
              icon: _starting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.play_arrow_rounded),
              label: const Text(
                'Запустить сравнение',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
            ),
          ),

        // Последние сессии (можно вернуться и продолжить разбор)
        if (_recentSessions.isNotEmpty) ...[
          const SizedBox(height: 22),
          const Text(
            'Недавние сверки (сохранены в SQLite)',
            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
          ),
          const SizedBox(height: 8),
          IosGlassCard(
            child: Column(
              children: [
                for (int i = 0; i < _recentSessions.length; i++) ...[
                  ListTile(
                    leading: Icon(
                      _recentSessions[i].isCompleted
                          ? Icons.check_circle_outline_rounded
                          : Icons.hourglass_top_rounded,
                      color: _recentSessions[i].isCompleted
                          ? AppTheme.green(context)
                          : AppTheme.orange(context),
                    ),
                    title: Text(
                      '${_recentSessions[i].sourceLabel} → ${_recentSessions[i].referenceLabel}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 13.5,
                      ),
                    ),
                    subtitle: Builder(
                      builder: (_) {
                        final s = _recentSessions[i];
                        final st = s.stats;
                        final resolved = (st.disputedInitial - st.disputedRemaining)
                            .clamp(0, st.disputedInitial);
                        final dtStr = _formatSessionDate(s.createdAt);
                        final progressStr = st.disputedInitial > 0
                            ? 'Проверено: $resolved/${st.disputedInitial}'
                            : 'Без спорных';
                        return Text(
                          '${dtStr.isNotEmpty ? '$dtStr · ' : ''}'
                          '$progressStr · Всего: ${st.total} · '
                          'Авто: ${st.auto} · Вручную: ${st.manual}',
                          style: const TextStyle(fontSize: 12),
                        );
                      },
                    ),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => _openExistingSession(_recentSessions[i]),
                  ),
                  if (i < _recentSessions.length - 1) const Divider(height: 1),
                ],
              ],
            ),
          ),
        ],
        const SizedBox(height: 28),
      ],
    );
  }

  Widget _buildSideCard({
    required bool isSource,
    required String title,
    required String subtitle,
    required MatcherSideState side,
    required bool uploading,
  }) {
    final sdb = _summary?.serverDb;
    final sheet = side.currentSheet;
    final cols = sheet?.columns ?? const [];

    return IosGlassCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
          ),
          const SizedBox(height: 2),
          Text(
            subtitle,
            style: TextStyle(
              fontSize: 12,
              color: Theme.of(context).colorScheme.onSurface.withAlpha(155),
            ),
          ),
          const SizedBox(height: 10),

          // Выбор типа источника: Внешний файл / База адресов сервера / Шаблон
          SegmentedButton<String>(
            segments: [
              const ButtonSegment(
                value: 'upload',
                label: Text('Файл'),
                icon: Icon(Icons.upload_file_rounded, size: 16),
              ),
              ButtonSegment(
                value: 'server_db',
                label: Text('База (${sdb?.totalLocations ?? 0})'),
                icon: const Icon(Icons.storage_rounded, size: 16),
              ),
              if (_summary?.templatesAvailable == true)
                const ButtonSegment(
                  value: 'template',
                  label: Text('Шаблон'),
                  icon: Icon(Icons.description_outlined, size: 16),
                ),
            ],
            selected: {side.kind},
            onSelectionChanged: (sel) async {
              final nextKind = sel.first;
              if (nextKind == 'server_db') {
                setState(() {
                  final next = const MatcherSideState(
                    kind: 'server_db',
                    serverScope: 'all',
                  );
                  if (isSource) {
                    _source = next;
                  } else {
                    _reference = next;
                  }
                });
                await _refreshServerPreview(isSource: isSource);
              } else if (nextKind == 'template') {
                final key = isSource ? 'compare' : 'reference';
                try {
                  final info = await ref
                      .read(addressMatcherServiceProvider)
                      .inspectTemplate(key);
                  if (!mounted) return;
                  final built = _buildSideFromFile(info, kind: 'template');
                  setState(() {
                    if (isSource) {
                      _source = built;
                    } else {
                      _reference = built;
                    }
                  });
                } catch (e) {
                  _showSnack('Ошибка шаблона: ${_errText(e)}', isError: true);
                }
              } else {
                setState(() {
                  final next = const MatcherSideState(kind: 'upload');
                  if (isSource) {
                    _source = next;
                  } else {
                    _reference = next;
                  }
                });
              }
            },
          ),
          const SizedBox(height: 12),

          if (side.kind == 'server_db') ...[
            DropdownButtonFormField<String>(
              key: ValueKey('scope_${isSource}_${side.serverScope}'),
              isExpanded: true,
              initialValue: side.serverScope,
              decoration: const InputDecoration(
                labelText: 'Выборка базы адресов сервера',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              items: [
                DropdownMenuItem(
                  value: 'all',
                  child: Text(
                    'Все дома организации (${sdb?.totalLocations ?? 0})',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                DropdownMenuItem(
                  value: 'unlinked',
                  child: Text(
                    'Только без котельной / База адресов (${sdb?.unlinkedLocations ?? 0})',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                DropdownMenuItem(
                  value: 'linked',
                  child: Text(
                    'Только привязанные к котельным (${sdb?.linkedLocations ?? 0})',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
              onChanged: (v) async {
                if (v == null) return;
                setState(() {
                  final upd = side.copyWith(
                    serverScope: v,
                    clearBoilerHouseId: true,
                  );
                  if (isSource) {
                    _source = upd;
                  } else {
                    _reference = upd;
                  }
                });
                await _refreshServerPreview(isSource: isSource);
              },
            ),
            if ((sdb?.boilerHouses ?? const []).isNotEmpty) ...[
              const SizedBox(height: 8),
              DropdownButtonFormField<int?>(
                key: ValueKey('bh_${isSource}_${side.boilerHouseId}'),
                isExpanded: true,
                initialValue: side.boilerHouseId,
                decoration: const InputDecoration(
                  labelText: 'Фильтр по котельной (необязательно)',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                items: [
                  const DropdownMenuItem<int?>(
                    value: null,
                    child: Text('Все котельные'),
                  ),
                  for (final bh in sdb!.boilerHouses)
                    DropdownMenuItem<int?>(
                      value: bh.id,
                      child: Text(bh.name, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: (bhId) async {
                  setState(() {
                    final upd = side.copyWith(
                      boilerHouseId: bhId,
                      clearBoilerHouseId: bhId == null,
                    );
                    if (isSource) {
                      _source = upd;
                    } else {
                      _reference = upd;
                    }
                  });
                  await _refreshServerPreview(isSource: isSource);
                },
              ),
            ],
            if (side.serverPreview != null) ...[
              const SizedBox(height: 10),
              Text(
                'Найдено на сервере: ${side.serverPreview!.totalCount} домов (ФИАС GUID подключается автоматически)',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.accent(context),
                ),
              ),
              if (side.serverPreview!.previewRows.isNotEmpty)
                _buildPreviewTable(
                  side.serverPreview!.columns.take(3).toList(),
                  side.serverPreview!.previewRows,
                ),
            ],
          ] else ...[
            if (side.kind == 'upload')
              Row(
                children: [
                  FilledButton.tonalIcon(
                    onPressed: uploading
                        ? null
                        : () => _pickAndUploadFile(isSource: isSource),
                    icon: uploading
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.folder_open_rounded, size: 18),
                    label: Text(
                      side.fileInfo == null ? 'Выбрать .xlsx / .csv' : 'Заменить файл',
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      side.fileInfo?.filename ?? 'Файл не выбран',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              )
            else
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      isExpanded: true,
                      initialValue: side.fileInfo?.templateKey ??
                          (isSource ? 'compare' : 'reference'),
                      decoration: const InputDecoration(
                        labelText: 'Файл из папки Шаблоны (только чтение)',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      items: const [
                        DropdownMenuItem(
                          value: 'compare',
                          child: Text('сравнение.xlsx'),
                        ),
                        DropdownMenuItem(
                          value: 'reference',
                          child: Text('адреса для сравнения.xlsx'),
                        ),
                      ],
                      onChanged: (k) async {
                        if (k == null) return;
                        try {
                          final info = await ref
                              .read(addressMatcherServiceProvider)
                              .inspectTemplate(k);
                          if (!mounted) return;
                          final built = _buildSideFromFile(info, kind: 'template');
                          setState(() {
                            if (isSource) {
                              _source = built;
                            } else {
                              _reference = built;
                            }
                          });
                        } catch (e) {
                          _showSnack('Ошибка: ${_errText(e)}', isError: true);
                        }
                      },
                    ),
                  ),
                ],
              ),

            if (side.fileInfo != null && sheet != null) ...[
              const SizedBox(height: 10),
              Text(
                'Строк: ${sheet.rowCount}'
                '${side.fileInfo!.encoding != null ? ' · ${side.fileInfo!.encoding} (${side.fileInfo!.delimiter})' : ''}',
                style: TextStyle(
                  fontSize: 12.5,
                  color: AppTheme.accent(context),
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),

              // Выбор листа (если > 1)
              if (side.fileInfo!.sheets.length > 1) ...[
                DropdownButtonFormField<String>(
                  isExpanded: true,
                  initialValue: sheet.name,
                  decoration: const InputDecoration(
                    labelText: 'Лист таблицы',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: [
                    for (final s in side.fileInfo!.sheets)
                      DropdownMenuItem(
                        value: s.name,
                        child: Text('${s.name} (${s.rowCount} строк)'),
                      ),
                  ],
                  onChanged: (sn) {
                    if (sn == null) return;
                    final nextSheet = side.fileInfo!.sheets
                        .firstWhere((s) => s.name == sn);
                    final nextCols = nextSheet.columns;
                    setState(() {
                      final upd = side.copyWith(
                        sheetName: sn,
                        addressColumn:
                            nextCols.isNotEmpty ? nextCols.first : null,
                      );
                      if (isSource) {
                        _source = upd;
                      } else {
                        _reference = upd;
                      }
                    });
                  },
                ),
                const SizedBox(height: 8),
              ],

              // Режим колонок: 1 колонка или конструктор
              if (cols.length > 1) ...[
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: 'single', label: Text('1 колонка')),
                    ButtonSegment(value: 'multi', label: Text('Конструктор')),
                  ],
                  selected: {side.columnMode},
                  onSelectionChanged: (s) {
                    setState(() {
                      final upd = side.copyWith(columnMode: s.first);
                      if (isSource) {
                        _source = upd;
                      } else {
                        _reference = upd;
                      }
                    });
                  },
                ),
                const SizedBox(height: 8),
              ],

              if (side.columnMode == 'single') ...[
                _buildColumnDropdown(
                  label: 'Колонка адреса',
                  value: cols.contains(side.addressColumn)
                      ? side.addressColumn
                      : (cols.isNotEmpty ? cols.first : null),
                  columns: cols,
                  onChanged: (c) => setState(() {
                    final upd = side.copyWith(addressColumn: c);
                    if (isSource) {
                      _source = upd;
                    } else {
                      _reference = upd;
                    }
                  }),
                ),
              ] else ...[
                _buildColumnDropdown(
                  label: 'Город / н.п. (необяз.)',
                  value: cols.contains(side.localityColumn)
                      ? side.localityColumn
                      : null,
                  columns: cols,
                  nullable: true,
                  onChanged: (c) => setState(() {
                    final upd = side.copyWith(
                      localityColumn: c,
                      clearLocalityColumn: c == null,
                    );
                    if (isSource) {
                      _source = upd;
                    } else {
                      _reference = upd;
                    }
                  }),
                ),
                const SizedBox(height: 6),
                _buildColumnDropdown(
                  label: 'Улица',
                  value: cols.contains(side.streetColumn)
                      ? side.streetColumn
                      : null,
                  columns: cols,
                  nullable: true,
                  onChanged: (c) => setState(() {
                    final upd = side.copyWith(
                      streetColumn: c,
                      clearStreetColumn: c == null,
                    );
                    if (isSource) {
                      _source = upd;
                    } else {
                      _reference = upd;
                    }
                  }),
                ),
                const SizedBox(height: 6),
                _buildColumnDropdown(
                  label: 'Дом / корпус',
                  value: cols.contains(side.houseColumn)
                      ? side.houseColumn
                      : null,
                  columns: cols,
                  nullable: true,
                  onChanged: (c) => setState(() {
                    final upd = side.copyWith(
                      houseColumn: c,
                      clearHouseColumn: c == null,
                    );
                    if (isSource) {
                      _source = upd;
                    } else {
                      _reference = upd;
                    }
                  }),
                ),
              ],

              if (cols.length > 1) ...[
                const SizedBox(height: 6),
                _buildColumnDropdown(
                  label: 'Колонка ФИАС GUID (необязательно)',
                  value:
                      cols.contains(side.fiasColumn) ? side.fiasColumn : null,
                  columns: cols,
                  nullable: true,
                  onChanged: (c) => setState(() {
                    final upd = side.copyWith(
                      fiasColumn: c,
                      clearFiasColumn: c == null,
                    );
                    if (isSource) {
                      _source = upd;
                    } else {
                      _reference = upd;
                    }
                  }),
                ),
              ],

              if (sheet.previewRows.isNotEmpty)
                _buildPreviewTable(cols.take(4).toList(), sheet.previewRows),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildColumnDropdown({
    required String label,
    required String? value,
    required List<String> columns,
    required ValueChanged<String?> onChanged,
    bool nullable = false,
  }) {
    return DropdownButtonFormField<String?>(
      key: ValueKey('col_${label}_${value}_${columns.join("|")}'),
      isExpanded: true,
      initialValue: value,
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
        isDense: true,
      ),
      items: [
        if (nullable)
          const DropdownMenuItem<String?>(value: null, child: Text('— Не указана —')),
        for (final c in columns)
          DropdownMenuItem<String?>(
            value: c,
            child: Text(c, overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: onChanged,
    );
  }

  Widget _buildPreviewTable(
    List<String> cols,
    List<Map<String, dynamic>> rows,
  ) {
    return Container(
      margin: const EdgeInsets.only(top: 10),
      decoration: BoxDecoration(
        color: AppTheme.subtleFill(context),
        borderRadius: BorderRadius.circular(10),
      ),
      padding: const EdgeInsets.all(8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Превью (первые 5 строк)',
            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: DataTable(
              headingRowHeight: 28,
              dataRowMinHeight: 24,
              dataRowMaxHeight: 32,
              columnSpacing: 14,
              horizontalMargin: 6,
              columns: [
                for (final c in cols)
                  DataColumn(
                    label: Text(
                      c,
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
              ],
              rows: [
                for (final r in rows.take(5))
                  DataRow(
                    cells: [
                      for (final c in cols)
                        DataCell(
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 220),
                            child: Text(
                              '${r[c] ?? ''}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 11.5),
                            ),
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // ВКЛАДКА 2: KPI-сводка, динамические пороги SQLite, Cost Guard и список
  // ═══════════════════════════════════════════════════════════════════════════

  Widget _buildResultsTab() {
    final sess = _session;
    if (sess == null) {
      return const Center(
        child: Text(
            'Сначала настройте и запустите сравнение на вкладке «Настройка»'),
      );
    }

    final st = sess.stats;
    final width = MediaQuery.sizeOf(context).width;
    final isWide = width >= 960;
    final allVisibleIds = _resultsItems.map((e) => e.rowIndex).toSet();
    final allVisibleSelected = allVisibleIds.isNotEmpty &&
        allVisibleIds.every(_selectedRowIds.contains);

    return Focus(
      onKeyEvent: _handleResultsKeyEvent,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: ListView(
              controller: _resultsScrollCtrl,
              padding: EdgeInsets.symmetric(
                horizontal: AppTheme.pageHorizontalPadding(width),
                vertical: 16,
              ),
              children: [
                // Заголовок сессии + Undo/Redo + переход к модерации/экспорту
                IosGlassCard(
                  padding: const EdgeInsets.all(14),
                  child: Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${sess.sourceLabel}  →  ${sess.referenceLabel}',
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 15,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Осталось проверить спорных: ${st.disputedRemaining} из ${st.disputedInitial} '
                            '· Клик по любой строке открывает редактирование',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: st.disputedRemaining > 0
                                  ? AppTheme.orange(context)
                                  : AppTheme.green(context),
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          IconButton(
                            onPressed: st.canUndo ? _undoLastDecision : null,
                            icon: const Icon(Icons.undo_rounded, size: 20),
                            tooltip: 'Отменить (Ctrl+Z)',
                          ),
                          IconButton(
                            onPressed: st.canRedo ? _redoLastDecision : null,
                            icon: const Icon(Icons.redo_rounded, size: 20),
                            tooltip: 'Повторить (Ctrl+Shift+Z)',
                          ),
                          if (st.disputedRemaining > 0)
                            FilledButton.icon(
                              onPressed: () => _tabController.animateTo(2),
                              icon:
                                  const Icon(Icons.fact_check_rounded, size: 18),
                              label: Text('Разобрать (${st.disputedRemaining})'),
                            )
                          else
                            FilledButton.icon(
                              onPressed: _exporting ? null : _exportXlsx,
                              icon:
                                  const Icon(Icons.download_rounded, size: 18),
                              label: const Text('Скачать .xlsx'),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),

                // KPI-карточки
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    _kpiTile('Всего', st.total, AppTheme.accent(context), 'all'),
                    _kpiTile(
                        'Автоматически', st.auto, AppTheme.green(context), 'AUTO'),
                    _kpiTile('Спорные', st.disputedRemaining,
                        AppTheme.orange(context), 'DISPUTED'),
                    _kpiTile('Вручную', st.manual, Colors.indigo, 'MANUAL'),
                    if (st.customText > 0)
                      _kpiTile(
                          'Свой текст', st.customText, Colors.blue, 'CUSTOM_TEXT'),
                    _kpiTile(
                        'Не найдено', st.notFound, AppTheme.red(context), 'NOT_FOUND'),
                    _kpiTile('Нет адреса', st.noAddressData, Colors.blueGrey,
                        'NO_ADDRESS_DATA'),
                    if (st.collisionRowsCount > 0)
                      _kpiTile(
                        'Коллизии N-к-1',
                        st.collisionRowsCount,
                        Colors.amber.shade800,
                        'COLLISIONS',
                      ),
                  ],
                ),
                const SizedBox(height: 14),

                // Гистограмма скоров + Мгновенные динамические пороги из SQLite
                IosGlassCard(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 8,
                        children: [
                          const Text(
                            'Динамические пороги (мгновенно из SQLite)',
                            style: TextStyle(
                                fontWeight: FontWeight.w700, fontSize: 14),
                          ),
                          Wrap(
                            spacing: 4,
                            children: [
                              TextButton.icon(
                                onPressed: () => _openCostGuardDialog('llm'),
                                icon: const Icon(Icons.auto_awesome_rounded,
                                    size: 16),
                                label: const Text('Арбитраж LLM'),
                              ),
                              TextButton.icon(
                                onPressed: () => _openCostGuardDialog('dadata'),
                                icon: const Icon(Icons.public_rounded, size: 16),
                                label: const Text('DaData'),
                              ),
                            ],
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      ScoreHistogramBar(
                        buckets: st.scoreHistogram,
                        autoThreshold: _autoThreshold,
                        reviewThreshold: _reviewThreshold,
                      ),
                      _buildSliderRow(
                        label: 'Порог автопривязки',
                        value: _autoThreshold,
                        min: 70,
                        max: 100,
                        divisions: 30,
                        suffix: '%',
                        onChanged: (v) {
                          setState(() => _autoThreshold = v);
                          _scheduleReclassify();
                        },
                      ),
                      _buildSliderRow(
                        label: 'Нижний порог отсечения',
                        value: _reviewThreshold,
                        min: 30,
                        max: 95,
                        divisions: 65,
                        suffix: '%',
                        onChanged: (v) {
                          setState(() => _reviewThreshold = v);
                          _scheduleReclassify();
                        },
                      ),
                      _buildSliderRow(
                        label: 'Минимальный отрыв от 2-го варианта (margin)',
                        value: _minMargin,
                        min: 0,
                        max: 30,
                        divisions: 30,
                        suffix: '%',
                        onChanged: (v) {
                          setState(() => _minMargin = v);
                          _scheduleReclassify();
                        },
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),

                // Фильтр, поиск и мультивыбор
                Row(
                  children: [
                    Checkbox(
                      value: allVisibleSelected,
                      onChanged: _resultsItems.isEmpty
                          ? null
                          : (checked) {
                              setState(() {
                                if (checked == true) {
                                  _selectedRowIds.addAll(allVisibleIds);
                                } else {
                                  _selectedRowIds.removeAll(allVisibleIds);
                                }
                              });
                            },
                    ),
                    Expanded(
                      child: TextField(
                        controller: _resultsSearchCtrl,
                        decoration: InputDecoration(
                          hintText: 'Поиск по адресу, эталону или пояснению...',
                          prefixIcon: const Icon(Icons.search_rounded),
                          suffixIcon: _resultsQuery.isNotEmpty
                              ? IconButton(
                                  icon: const Icon(Icons.clear_rounded),
                                  onPressed: () {
                                    _resultsSearchCtrl.clear();
                                    setState(() {
                                      _resultsQuery = '';
                                      _resultsPage = 0;
                                    });
                                    _loadResultsItems();
                                  },
                                )
                              : null,
                          border: const OutlineInputBorder(),
                          isDense: true,
                        ),
                        onChanged: (v) {
                          setState(() {
                            _resultsQuery = v;
                            _resultsPage = 0;
                          });
                          _loadResultsItems();
                        },
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      '${_resultsItems.length} / $_resultsTotal',
                      style: const TextStyle(
                          fontSize: 12.5, fontWeight: FontWeight.w600),
                    ),
                  ],
                ),

                // Панель массовых операций (Bulk Actions)
                if (_selectedRowIds.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  IosGlassCard(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 8),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          'Выбрано: ${_selectedRowIds.length}',
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 13,
                          ),
                        ),
                        FilledButton.tonalIcon(
                          onPressed: () => _runBulkAction('ACCEPT_TOP1'),
                          icon: const Icon(Icons.done_all_rounded, size: 16),
                          label: const Text('Принять Top-1'),
                        ),
                        OutlinedButton.icon(
                          onPressed: () => _runBulkAction('MARK_NOT_FOUND'),
                          icon: Icon(Icons.close_rounded,
                              size: 16, color: AppTheme.red(context)),
                          label: Text(
                            'Не найдено',
                            style: TextStyle(color: AppTheme.red(context)),
                          ),
                        ),
                        OutlinedButton.icon(
                          onPressed: () => _runBulkAction('RESET_AUTO'),
                          icon: const Icon(Icons.restore_rounded, size: 16),
                          label: const Text('Сбросить правки'),
                        ),
                        TextButton(
                          onPressed: () =>
                              setState(() => _selectedRowIds.clear()),
                          child: const Text('Снять выделение'),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 10),

                if (_loadingResults)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else
                  IosGlassCard(
                    child: Column(
                      children: [
                        if (_resultsItems.isEmpty)
                          const Padding(
                            padding: EdgeInsets.all(24),
                            child: Text('Нет записей по выбранному фильтру'),
                          ),
                        for (int i = 0; i < _resultsItems.length; i++) ...[
                          _buildResultListTile(_resultsItems[i]),
                          if (i < _resultsItems.length - 1)
                            const Divider(height: 1),
                        ],
                      ],
                    ),
                  ),
                if (_resultsTotal > _resultsPageSize) ...[
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      OutlinedButton.icon(
                        onPressed: _resultsPage > 0
                            ? () {
                                setState(() => _resultsPage--);
                                _loadResultsItems();
                              }
                            : null,
                        icon: const Icon(Icons.chevron_left_rounded, size: 18),
                        label: const Text('Назад'),
                      ),
                      const SizedBox(width: 12),
                      Text(
                        'Стр. ${_resultsPage + 1} из ${(_resultsTotal / _resultsPageSize).ceil()}',
                        style: const TextStyle(
                            fontSize: 13, fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(width: 12),
                      OutlinedButton.icon(
                        onPressed:
                            (_resultsPage + 1) * _resultsPageSize < _resultsTotal
                                ? () {
                                    setState(() => _resultsPage++);
                                    _loadResultsItems();
                                  }
                                : null,
                        icon: const Icon(Icons.chevron_right_rounded, size: 18),
                        label: const Text('Вперёд'),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 28),
              ],
            ),
          ),

          // Правая боковая панель быстрого редактирования на широком экране (без потери скролла)
          if (isWide && _quickEditItem != null) ...[
            const VerticalDivider(width: 1),
            SizedBox(
              width: 420,
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(12),
                child: QuickEditRowPanel(
                  item: _quickEditItem!,
                  onClose: () => setState(() => _quickEditItem = null),
                  onSaveAction: ({
                    required String action,
                    int? refIndex,
                    String? customText,
                    String? comment,
                    bool applyToStreet = false,
                  }) =>
                      _handleQuickEditSave(
                    item: _quickEditItem!,
                    action: action,
                    refIndex: refIndex,
                    customText: customText,
                    comment: comment,
                    applyToStreet: applyToStreet,
                  ),
                  onRequery: (q) =>
                      _handleQuickEditRequery(_quickEditItem!.rowIndex, q),
                  onSearchReference: (q) => ref
                      .read(addressMatcherServiceProvider)
                      .searchReference(
                        sessionId: sess.sessionId,
                        query: q,
                        limit: 25,
                      ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _kpiTile(String label, int count, Color color, String filterKey) {
    final selected = _resultsFilter == filterKey;
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: () {
        setState(() {
          _resultsFilter = filterKey;
          _resultsPage = 0;
        });
        _loadResultsItems();
      },
      child: Container(
        width: 148,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: selected
              ? color.withAlpha(35)
              : Theme.of(context).colorScheme.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected ? color : AppTheme.glassBorder(context),
            width: selected ? 1.5 : 0.75,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '$count',
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w800,
                color: color,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              label,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildResultListTile(MatcherRowItem item) {
    final stColor = _statusColor(item.effectiveStatus);
    final isChecked = _selectedRowIds.contains(item.rowIndex);
    final isEditing = _quickEditItem?.rowIndex == item.rowIndex;

    return ListTile(
      dense: true,
      selected: isEditing,
      selectedTileColor: AppTheme.accent(context).withAlpha(22),
      leading: Checkbox(
        value: isChecked,
        onChanged: (v) {
          setState(() {
            if (v == true) {
              _selectedRowIds.add(item.rowIndex);
            } else {
              _selectedRowIds.remove(item.rowIndex);
            }
          });
        },
      ),
      title: Text(
        item.rawAddress,
        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (item.effectiveRefRaw != null && item.effectiveRefRaw!.isNotEmpty)
            Text(
              '${item.effectiveStatus == 'CUSTOM_TEXT' ? '✎ ' : '→ '}${item.effectiveRefRaw}',
              style: TextStyle(
                color: item.effectiveStatus == 'CUSTOM_TEXT'
                    ? Colors.blue
                    : AppTheme.accent(context),
                fontWeight: FontWeight.w500,
                fontSize: 12.5,
              ),
            ),
          if (item.llmRelation != null && item.llmRelation!.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: LlmRelationChip(relation: item.llmRelation!),
            ),
          if (item.manualComment.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                '💬 ${item.manualComment}',
                style: TextStyle(
                  fontSize: 11.5,
                  color: AppTheme.accent(context),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          if (item.reason.isNotEmpty)
            Text(
              item.reason,
              style: TextStyle(
                fontSize: 11.5,
                color: Theme.of(context).colorScheme.onSurface.withAlpha(160),
              ),
            ),
        ],
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: stColor.withAlpha(30),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '${_statusLabelRu(item.effectiveStatus)} ${item.confidence > 0 ? '${item.confidence.toStringAsFixed(0)}%' : ''}',
                  style: TextStyle(
                    color: stColor,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (item.collisionCount > 1)
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Text(
                    '⚠️ Привязок: ${item.collisionCount}',
                    style: TextStyle(
                      fontSize: 10.5,
                      color: AppTheme.orange(context),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
            ],
          ),
          IconButton(
            icon: const Icon(Icons.edit_outlined, size: 18),
            tooltip: 'Изменить строку',
            onPressed: () => _openQuickEdit(item),
          ),
        ],
      ),
      onTap: () => _openQuickEdit(item),
    );
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // ВКЛАДКА 3: Human-in-the-loop модерация спорных адресов (Карточка / Таблица)
  // ═══════════════════════════════════════════════════════════════════════════

  Widget _buildModerationTab() {
    final sess = _session;
    if (sess == null || !sess.isCompleted) {
      return const Center(
        child: Text('Запустите сравнение, чтобы разобрать спорные строки'),
      );
    }

    if (_loadingModeration) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_moderationQueue.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.verified_rounded,
                size: 64,
                color: AppTheme.green(context),
              ),
              const SizedBox(height: 12),
              const Text(
                'Все спорные адреса разобраны!',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  if (sess.stats.canUndo)
                    OutlinedButton.icon(
                      onPressed: _undoLastDecision,
                      icon: const Icon(Icons.undo_rounded),
                      label: const Text('Отменить последнее (Ctrl+Z)'),
                    ),
                  if (sess.stats.canRedo)
                    OutlinedButton.icon(
                      onPressed: _redoLastDecision,
                      icon: const Icon(Icons.redo_rounded),
                      label: const Text('Повторить (Ctrl+Shift+Z)'),
                    ),
                  FilledButton.icon(
                    onPressed: _exporting ? null : _exportXlsx,
                    icon: const Icon(Icons.download_rounded),
                    label: const Text('Скачать результат (.xlsx)'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    final current = _moderationQueue[_moderationIndex];
    final width = MediaQuery.sizeOf(context).width;
    final isWide = width >= 860;

    return Focus(
      focusNode: _hitlFocusNode,
      autofocus: true,
      onKeyEvent: (node, event) =>
          _handleModerationKeyEvent(node, event, current),
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: () => _hitlFocusNode.requestFocus(),
        child: ListView(
          padding: EdgeInsets.symmetric(
            horizontal: AppTheme.pageHorizontalPadding(width),
            vertical: 14,
          ),
          children: [
            // Панель прогресса и переключения Карточка / Таблица / Группы улиц
            IosGlassCard(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 10,
                runSpacing: 8,
                children: [
                  Text(
                    'Осталось проверить: ${sess.stats.disputedRemaining} из ${sess.stats.disputedInitial} '
                    '(в очереди: ${_moderationQueue.length})',
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 14,
                    ),
                  ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      SegmentedButton<String>(
                        segments: [
                          const ButtonSegment(
                            value: 'card',
                            label: Text('Карточка'),
                            icon: Icon(Icons.view_agenda_outlined, size: 16),
                          ),
                          const ButtonSegment(
                            value: 'table',
                            label: Text('Таблица'),
                            icon: Icon(Icons.table_rows_outlined, size: 16),
                          ),
                          ButtonSegment(
                            value: 'groups',
                            label: Text('По улицам (${_streetGroups.length})'),
                            icon:
                                const Icon(Icons.folder_copy_outlined, size: 16),
                          ),
                        ],
                        selected: {_hitlViewMode},
                        onSelectionChanged: (v) =>
                            setState(() => _hitlViewMode = v.first),
                      ),
                      OutlinedButton.icon(
                        onPressed:
                            sess.stats.canUndo ? _undoLastDecision : null,
                        icon: const Icon(Icons.undo_rounded, size: 18),
                        label: const Text('Отменить'),
                      ),
                      IconButton(
                        onPressed:
                            sess.stats.canRedo ? _redoLastDecision : null,
                        icon: const Icon(Icons.redo_rounded, size: 20),
                        tooltip: 'Повторить (Ctrl+Shift+Z)',
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),

            if (_hitlViewMode == 'table')
              _buildModerationTable()
            else if (_hitlViewMode == 'groups')
              _buildStreetGroupsView()
            else ...[
              // Пошаговая карточка модерации
              if (isWide)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 5, child: _buildSourceAddressPanel(current)),
                    const SizedBox(width: 14),
                    Expanded(flex: 7, child: _buildCandidatesPanel(current)),
                  ],
                )
              else ...[
                _buildSourceAddressPanel(current),
                const SizedBox(height: 12),
                _buildCandidatesPanel(current),
              ],
              const SizedBox(height: 10),
              Center(
                child: Text(
                  'Горячие клавиши: 1/2/3 — выбрать кандидата · 0 — не найдено · S / Space / → — пропустить · Ctrl+Z / Ctrl+Shift+Z — отмена/повтор',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: Theme.of(context).colorScheme.onSurface.withAlpha(140),
                  ),
                  textAlign: TextAlign.center,
                ),
              ),
            ],
            const SizedBox(height: 28),
          ],
        ),
      ),
    );
  }

  Widget _buildSourceAddressPanel(MatcherRowItem item) {
    final parsed = item.parsed;
    final aliases = ((parsed['aliases'] as List?) ?? const []).join(' / ');
    final houseNum = (parsed['house_num'] ?? '').toString();
    final subCode = (parsed['sub_code'] ?? '').toString();
    final slashNum = (parsed['slash_num'] ?? '').toString();
    final streetKind = (parsed['street_kind'] ?? '').toString();
    final locality = (parsed['locality'] ?? '').toString();
    final poiOrg = (parsed['poi_org'] ?? '').toString();

    return IosGlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                'СТРОКА #${item.rowIndex + 1}',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: AppTheme.accent(context),
                  letterSpacing: 0.6,
                ),
              ),
              const Spacer(),
              Text(
                '${_moderationIndex + 1} / ${_moderationQueue.length}',
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurface.withAlpha(150),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SelectableText(
            item.rawAddress,
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
          ),
          if (item.workingQuery != null &&
              item.workingQuery!.isNotEmpty &&
              item.workingQuery != item.rawAddress) ...[
            const SizedBox(height: 4),
            Text(
              'Рабочий запрос перепоиска: ${item.workingQuery}',
              style: TextStyle(
                fontSize: 12,
                color: AppTheme.accent(context),
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          if (item.llmRelation != null && item.llmRelation!.isNotEmpty) ...[
            const SizedBox(height: 8),
            LlmRelationChip(relation: item.llmRelation!),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              if (locality.isNotEmpty) _parsedChip('Н.п.: $locality', Colors.teal),
              if (streetKind.isNotEmpty && streetKind != 'other')
                _parsedChip('Тип: $streetKind', Colors.indigo),
              if (aliases.isNotEmpty)
                _parsedChip('Улица: $aliases', AppTheme.accent(context)),
              if (houseNum.isNotEmpty) _parsedChip('Дом: $houseNum', Colors.deepPurple),
              if (subCode.isNotEmpty) _parsedChip('Корп/Лит: $subCode', Colors.orange),
              if (slashNum.isNotEmpty) _parsedChip('Дробь: /$slashNum', Colors.brown),
              if (poiOrg.isNotEmpty) _parsedChip('Орг.: $poiOrg', Colors.pink),
            ],
          ),
          if (item.reason.isNotEmpty) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppTheme.orange(context).withAlpha(24),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                'Причина проверки: ${item.reason}',
                style: TextStyle(
                  fontSize: 12.5,
                  color: AppTheme.orange(context),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
          const SizedBox(height: 14),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: _applyToStreet,
            onChanged: (v) => setState(() => _applyToStreet = v ?? false),
            title: const Text(
              'Запомнить соответствие улиц и применить ко всем похожим строкам',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
            subtitle: const Text(
              'Сохранит правило в SQLite и закроет другие дома этой улицы с тем же номером/корпусом',
              style: TextStyle(fontSize: 11.5),
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: _submittingDecision
                    ? null
                    : () => _submitDecision(item: item, action: 'not_found'),
                icon: Icon(Icons.close_rounded, color: AppTheme.red(context)),
                label: Text(
                  'Ни один не подходит [0]',
                  style: TextStyle(color: AppTheme.red(context)),
                ),
              ),
              OutlinedButton.icon(
                onPressed: _submittingDecision
                    ? null
                    : () => _submitDecision(item: item, action: 'skip'),
                icon: const Icon(Icons.skip_next_rounded),
                label: const Text('Пропустить [→]'),
              ),
              OutlinedButton.icon(
                onPressed: () => _openQuickEdit(item),
                icon: const Icon(Icons.edit_note_rounded),
                label: const Text('Свой текст / Перепоиск'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildCandidatesPanel(MatcherRowItem item) {
    final cands = item.topCandidates.take(3).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IosGlassCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Лучшие кандидаты из эталона',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
              ),
              const SizedBox(height: 10),
              if (cands.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                      'Автоматических кандидатов нет — найдите адрес вручную ниже'),
                ),
              for (int i = 0; i < cands.length; i++) ...[
                _buildCandidateTile(item, cands[i], i + 1),
                if (i < cands.length - 1) const SizedBox(height: 10),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),

        // Живой поиск по всему эталону
        IosGlassCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Найти вручную по всему эталону',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _manualRefSearchCtrl,
                decoration: InputDecoration(
                  hintText: 'Введите улицу или номер дома...',
                  prefixIcon: const Icon(Icons.search_rounded),
                  suffixIcon: _searchingRef
                      ? const Padding(
                          padding: EdgeInsets.all(10),
                          child: SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        )
                      : null,
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
                onChanged: _onManualRefSearchChanged,
              ),
              if (_manualRefResults.isNotEmpty) ...[
                const SizedBox(height: 8),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 220),
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: _manualRefResults.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (_, idx) {
                      final refItem = _manualRefResults[idx];
                      return ListTile(
                        dense: true,
                        title: Text(
                          refItem.refRaw,
                          style: const TextStyle(fontSize: 13),
                        ),
                        trailing: FilledButton.tonal(
                          onPressed: _submittingDecision
                              ? null
                              : () => _submitDecision(
                                    item: item,
                                    action: 'select',
                                    refIndex: refItem.refIndex,
                                  ),
                          child: const Text('Выбрать'),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildCandidateTile(
    MatcherRowItem item,
    MatcherCandidate cand,
    int hotkeyNum,
  ) {
    final scoreColor = cand.score >= 90
        ? AppTheme.green(context)
        : cand.score >= 75
            ? AppTheme.orange(context)
            : AppTheme.red(context);

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.subtleFill(context),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: hotkeyNum == 1
              ? AppTheme.accent(context).withAlpha(110)
              : AppTheme.glassBorder(context),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: scoreColor.withAlpha(32),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              '${cand.score.toStringAsFixed(0)}%',
              style: TextStyle(
                color: scoreColor,
                fontWeight: FontWeight.w800,
                fontSize: 15,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AddressDiffText(
                  source: item.workingQuery ?? item.rawAddress,
                  candidate: cand.refRaw,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14.5,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
                if (cand.structDiffs.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  StructuralDiffChips(structDiffs: cand.structDiffs),
                ],
                if (cand.diffReasons.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      for (final diff in cand.diffReasons)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: AppTheme.orange(context).withAlpha(28),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            diff,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: AppTheme.orange(context),
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
                if (cand.collisionCount > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      'Уже привязано к этому эталону: ${cand.collisionCount}',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: AppTheme.orange(context),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(
            onPressed: _submittingDecision
                ? null
                : () => _submitDecision(
                      item: item,
                      action: 'select',
                      refIndex: cand.refIndex,
                    ),
            child: Text('Выбрать [$hotkeyNum]'),
          ),
        ],
      ),
    );
  }

  Widget _buildModerationTable() {
    return IosGlassCard(
      child: Column(
        children: [
          for (int i = 0; i < _moderationQueue.length; i++) ...[
            ListTile(
              title: Text(
                _moderationQueue[i].rawAddress,
                style:
                    const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
              ),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_moderationQueue[i].topCandidates.isNotEmpty) ...[
                    AddressDiffText(
                      source: _moderationQueue[i].workingQuery ??
                          _moderationQueue[i].rawAddress,
                      candidate: _moderationQueue[i].topCandidates.first.refRaw,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.accent(context),
                      ),
                    ),
                    if (_moderationQueue[i]
                        .topCandidates
                        .first
                        .structDiffs
                        .isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: StructuralDiffChips(
                          structDiffs:
                              _moderationQueue[i].topCandidates.first.structDiffs,
                        ),
                      ),
                  ],
                  Text(
                    _moderationQueue[i].reason,
                    style: const TextStyle(fontSize: 11.5),
                  ),
                ],
              ),
              trailing: Wrap(
                spacing: 4,
                children: [
                  if (_moderationQueue[i].topCandidates.isNotEmpty)
                    FilledButton.tonal(
                      onPressed: () => _submitDecision(
                        item: _moderationQueue[i],
                        action: 'select',
                        refIndex: _moderationQueue[i].topCandidates.first.refIndex,
                      ),
                      child: const Text('Принять Топ-1'),
                    ),
                  IconButton(
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    tooltip: 'Быстрое редактирование',
                    onPressed: () => _openQuickEdit(_moderationQueue[i]),
                  ),
                  IconButton(
                    icon: const Icon(Icons.open_in_new_rounded, size: 18),
                    tooltip: 'Открыть карточку',
                    onPressed: () {
                      setState(() {
                        _moderationIndex = i;
                        _hitlViewMode = 'card';
                      });
                    },
                  ),
                ],
              ),
            ),
            if (i < _moderationQueue.length - 1) const Divider(height: 1),
          ],
        ],
      ),
    );
  }

  Widget _buildStreetGroupsView() {
    if (_streetGroups.isEmpty) {
      return const IosGlassCard(
        padding: EdgeInsets.all(20),
        child: Center(
          child: Text('Нет сгруппированных по улицам спорных адресов'),
        ),
      );
    }

    return Column(
      children: [
        for (final group in _streetGroups) ...[
          _buildStreetGroupCard(group),
          const SizedBox(height: 10),
        ],
      ],
    );
  }

  Widget _buildStreetGroupCard(MatcherStreetGroup group) {
    final checked = _groupCheckedIds.putIfAbsent(
      group.groupKey,
      () => Set<int>.from(group.recommendedRowIds),
    );
    final selectedInGroup = checked.length;

    return IosGlassCard(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      child: ExpansionTile(
        initiallyExpanded: _streetGroups.length <= 4,
        tilePadding: const EdgeInsets.symmetric(horizontal: 6),
        title: Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              '${group.srcStreet}  →  ${group.refStreet}',
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: AppTheme.accent(context).withAlpha(28),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                '${group.count} стр.',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: AppTheme.accent(context),
                ),
              ),
            ),
            if (group.hasConflicts)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: AppTheme.orange(context).withAlpha(28),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  'Есть расхождения корп/лит',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: AppTheme.orange(context),
                  ),
                ),
              ),
          ],
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'Выбрано домов: $selectedInGroup из ${group.items.length}',
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurface.withAlpha(165),
                ),
              ),
              FilledButton.tonalIcon(
                onPressed: selectedInGroup == 0
                    ? null
                    : () => _runBulkAction(
                          'CONFIRM_STREET_GROUP',
                          customIds: checked.toList(),
                          saveStreetRule: true,
                        ),
                icon: const Icon(Icons.done_all_rounded, size: 16),
                label: Text('Подтвердить группу ($selectedInGroup)'),
              ),
            ],
          ),
        ),
        children: [
          const Divider(height: 1),
          for (final it in group.items) _buildStreetGroupRowTile(group, it),
        ],
      ),
    );
  }

  Widget _buildStreetGroupRowTile(
    MatcherStreetGroup group,
    MatcherRowItem it,
  ) {
    final checked = _groupCheckedIds.putIfAbsent(
      group.groupKey,
      () => Set<int>.from(group.recommendedRowIds),
    );
    final isSelected = checked.contains(it.rowIndex);
    final top = it.topCandidates.isNotEmpty ? it.topCandidates.first : null;

    return ListTile(
      dense: true,
      leading: Checkbox(
        value: isSelected,
        onChanged: top == null
            ? null
            : (v) {
                setState(() {
                  if (v == true) {
                    checked.add(it.rowIndex);
                  } else {
                    checked.remove(it.rowIndex);
                  }
                });
              },
      ),
      title: Text(
        it.rawAddress,
        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
      ),
      subtitle: top == null
          ? Text(it.reason, style: const TextStyle(fontSize: 11.5))
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AddressDiffText(
                  source: it.workingQuery ?? it.rawAddress,
                  candidate: top.refRaw,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.accent(context),
                  ),
                ),
                if (top.structDiffs.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: StructuralDiffChips(structDiffs: top.structDiffs),
                  ),
              ],
            ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (top != null)
            Text(
              '${top.score.toStringAsFixed(0)}%',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 12,
                color: top.score >= 85
                    ? AppTheme.green(context)
                    : AppTheme.orange(context),
              ),
            ),
          IconButton(
            icon: const Icon(Icons.edit_outlined, size: 18),
            tooltip: 'Редактировать строку',
            onPressed: () => _openQuickEdit(it),
          ),
        ],
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // ВКЛАДКА 4: Словарь сокращений (ABBREV_MAP), правила улиц и экспорт .xlsx
  // ═══════════════════════════════════════════════════════════════════════════

  Widget _buildRulesAndExportTab() {
    final width = MediaQuery.sizeOf(context).width;
    final sess = _session;

    return ListView(
      padding: EdgeInsets.symmetric(
        horizontal: AppTheme.pageHorizontalPadding(width),
        vertical: 16,
      ),
      children: [
        // Блок экспорта
        IosGlassCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Экспорт результата (.xlsx)',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
              ),
              const SizedBox(height: 6),
              Text(
                sess == null
                    ? 'Запустите сравнение, чтобы выгрузить итоговый Excel-отчёт.'
                    : 'Исходные столбцы сохранятся полностью. Справа добавятся: '
                        'Сопоставленный адрес, Статус проверки, Уверенность (%), '
                        'Пояснение и Привязок к этому эталону.',
                style: TextStyle(
                  fontSize: 13,
                  color: Theme.of(context).colorScheme.onSurface.withAlpha(170),
                ),
              ),
              const SizedBox(height: 10),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: const Text('Цветовая подсветка статусов'),
                value: _exportColorHighlight,
                onChanged: (v) => setState(() => _exportColorHighlight = v),
              ),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: const Text('Добавить лист «Сводка» со статистикой и картой улиц'),
                value: _exportIncludeSummary,
                onChanged: (v) => setState(() => _exportIncludeSummary = v),
              ),
              if (sess != null && sess.isCompleted) ...[
                const SizedBox(height: 6),
                Text(
                  'Фильтр выгружаемых категорий (если ничего не выбрано — все строки):',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color:
                        Theme.of(context).colorScheme.onSurface.withAlpha(180),
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final entry in <(String, String, int)>[
                      ('AUTO', 'Авто', sess.stats.auto),
                      ('MANUAL', 'Вручную', sess.stats.manual),
                      ('CUSTOM_TEXT', 'Свой текст', sess.stats.customText),
                      ('DISPUTED', 'Спорные', sess.stats.disputedRemaining),
                      ('NOT_FOUND', 'Не найдено', sess.stats.notFound),
                      ('NO_ADDRESS_DATA', 'Нет адреса', sess.stats.noAddressData),
                    ])
                      FilterChip(
                        label: Text('${entry.$2} (${entry.$3})'),
                        selected: _exportOnlyStatuses.contains(entry.$1),
                        onSelected: (sel) {
                          setState(() {
                            if (sel) {
                              _exportOnlyStatuses.add(entry.$1);
                            } else {
                              _exportOnlyStatuses.remove(entry.$1);
                            }
                          });
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  'Будет выгружено строк: ${_countSelectedExportRows(sess.stats)} из ${sess.stats.total}',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.accent(context),
                  ),
                ),
              ],
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                height: 46,
                child: FilledButton.icon(
                  onPressed:
                      (sess == null || !sess.isCompleted || _exporting)
                          ? null
                          : _exportXlsx,
                  icon: _exporting
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.download_rounded),
                  label: Text(
                    sess != null && sess.stats.disputedRemaining > 0
                        ? 'Скачать результат (.xlsx) · Непроверенных: ${sess.stats.disputedRemaining}'
                        : 'Скачать результат (.xlsx)',
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        // Обученные правила улиц (Active Learning)
        IosGlassCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Сохранённые правила улиц (Active Learning)',
                      style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.refresh_rounded, size: 20),
                    onPressed: _loadRules,
                  ),
                ],
              ),
              const SizedBox(height: 4),
              if (_loadingRules)
                const Center(child: CircularProgressIndicator())
              else if ((_rulesData?.streetRules ?? const []).isEmpty)
                Text(
                  'Пока нет сохранённых правил. Отметьте чекбокс «Запомнить соответствие улиц» при проверке спорных адресов.',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: Theme.of(context).colorScheme.onSurface.withAlpha(155),
                  ),
                )
              else
                for (final rule in _rulesData!.streetRules)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.link_rounded, size: 18),
                    title: Text(
                      '${rule.srcStreetKey}  ↔  ${rule.refStreetKey}',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    trailing: IconButton(
                      icon: Icon(
                        Icons.delete_outline_rounded,
                        color: AppTheme.red(context),
                      ),
                      tooltip: 'Удалить (откатить) правило',
                      onPressed: () => _deleteStreetRule(rule.id),
                    ),
                  ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        // Редактор словаря сокращений (ABBREV_MAP)
        IosGlassCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Словарь сокращений (ABBREV_MAP)',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _abbrCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Сокращение (напр. буйн)',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _expansionCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Расшифровка (напр. буйнакского)',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: _addAbbreviation,
                    child: const Text('Добавить'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if ((_rulesData?.customAbbreviations ?? const []).isNotEmpty) ...[
                const Text(
                  'Пользовательские сокращения',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                ),
                for (final ab in _rulesData!.customAbbreviations)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text('${ab.abbr} → ${ab.expansion}'),
                    trailing: IconButton(
                      icon: Icon(
                        Icons.delete_outline_rounded,
                        color: AppTheme.red(context),
                      ),
                      onPressed: () => _deleteAbbreviation(ab.abbr),
                    ),
                  ),
                const Divider(),
              ],
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text(
                  'Встроенные сокращения (${_rulesData?.defaultAbbreviations.length ?? 0})',
                  style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                ),
                children: [
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final e in (_rulesData?.defaultAbbreviations.entries ??
                          const <MapEntry<String, String>>[]))
                        Chip(
                          label: Text(
                            '${e.key} → ${e.value}',
                            style: const TextStyle(fontSize: 12),
                          ),
                          visualDensity: VisualDensity.compact,
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 28),
      ],
    );
  }

  Widget _buildSliderRow({
    required String label,
    required double value,
    required double min,
    required double max,
    required int divisions,
    required String suffix,
    required ValueChanged<double> onChanged,
  }) {
    return Row(
      children: [
        Expanded(
          flex: 4,
          child: Text(label, style: const TextStyle(fontSize: 13)),
        ),
        Expanded(
          flex: 5,
          child: Slider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            divisions: divisions,
            label: '${value.round()}$suffix',
            onChanged: onChanged,
          ),
        ),
        SizedBox(
          width: 44,
          child: Text(
            '${value.round()}$suffix',
            textAlign: TextAlign.right,
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
          ),
        ),
      ],
    );
  }

  Widget _parsedChip(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withAlpha(24),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withAlpha(80)),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color,
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  int _countSelectedExportRows(MatcherStats st) {
    if (_exportOnlyStatuses.isEmpty) return st.total;
    int sum = 0;
    if (_exportOnlyStatuses.contains('AUTO')) sum += st.auto;
    if (_exportOnlyStatuses.contains('MANUAL')) sum += st.manual;
    if (_exportOnlyStatuses.contains('CUSTOM_TEXT')) sum += st.customText;
    if (_exportOnlyStatuses.contains('DISPUTED')) sum += st.disputedRemaining;
    if (_exportOnlyStatuses.contains('NOT_FOUND')) sum += st.notFound;
    if (_exportOnlyStatuses.contains('NO_ADDRESS_DATA')) sum += st.noAddressData;
    return sum;
  }

  Color _statusColor(String status) {
    switch (status) {
      case 'AUTO':
        return AppTheme.green(context);
      case 'MANUAL':
        return Colors.indigo;
      case 'CUSTOM_TEXT':
        return Colors.blue;
      case 'DISPUTED':
        return AppTheme.orange(context);
      case 'NOT_FOUND':
        return AppTheme.red(context);
      case 'SKIPPED':
        return Colors.amber.shade700;
      default:
        return Colors.blueGrey;
    }
  }

  String _statusLabelRu(String status) {
    switch (status) {
      case 'AUTO':
        return 'Авто';
      case 'MANUAL':
        return 'Вручную';
      case 'CUSTOM_TEXT':
        return 'Свой текст';
      case 'DISPUTED':
        return 'Спорное';
      case 'NOT_FOUND':
        return 'Не найдено';
      case 'NO_ADDRESS_DATA':
        return 'Нет адреса';
      case 'SKIPPED':
        return 'Пропущено';
      default:
        return status;
    }
  }
}
