import 'dart:async';
import 'package:universal_io/universal_io.dart' show File;

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb, kReleaseMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../models/address_matcher_models.dart';
import '../providers/connectivity_provider.dart';
import '../services/address_matcher_service.dart';
import '../services/file_export_helper.dart';
import '../services/realtime_event_bus.dart';
import '../services/realtime_service.dart';
import '../services/secure_storage_service.dart';
import '../utils/app_theme.dart';
import '../utils/constants.dart';
import '../utils/realtime_screen_mixin.dart';
import '../widgets/controlled_dialog.dart';
import '../widgets/address_matcher_export_widgets.dart';
import '../widgets/address_matcher_pulse.dart';
import '../widgets/address_matcher_review_widgets.dart';
import '../widgets/address_matcher_setup_widgets.dart';
import '../widgets/address_matcher_widgets.dart';
import '../widgets/ai_data_consent_dialog.dart';
import '../widgets/ios_ui.dart';
import '../widgets/review_common_widgets.dart';
import 'local_address_compare_screen.dart';

/// Экран «Сравнение адресов» — спокойный 3-шаговый сценарий:
///   Шаг 1. Выбор списков (файл ↔ база сервера / два файла / шаблоны + недавние проверки)
///   Шаг 2. Проверка и редактирование (единое пространство: Таблица / Карточки / По улицам + Split View)
///   Шаг 3. Скачать отчёт (.xlsx)
///
/// Все сложные настройки (ИИ / Ollama, DaData, словарь сокращений и правила улиц)
/// вынесены в кнопку AppBar «Настройки и словарь».
class AddressCompareScreen extends ConsumerStatefulWidget {
  static const int maxUploadBytes = 60 * 1024 * 1024; // 60 МБ
  static const int uploadProgressThresholdBytes = 15 * 1024 * 1024; // 15 МБ

  /// Опциональный ID существующей сессии для немедленного открытия (например, из ГИС ЖКХ).
  final String? initialSessionId;

  /// Опциональная подмена диалога выбора файла (используется в widget-тестах).
  final Future<PlatformFile?> Function()? filePickerOverride;

  /// Опциональная подмена системного сохранения файла (используется в widget-тестах).
  final Future<String?> Function(File sourceFile, String fileName)?
      fileSaveOverride;

  const AddressCompareScreen({
    super.key,
    this.initialSessionId,
    this.filePickerOverride,
    this.fileSaveOverride,
  });

  @override
  ConsumerState<AddressCompareScreen> createState() =>
      _AddressCompareScreenState();
}

class _AddressCompareScreenState extends ConsumerState<AddressCompareScreen>
    with RealtimeScreenMixin<AddressCompareScreen> {
  final FocusNode _workspaceFocusNode = FocusNode();

  /// Текущий шаг: 0 = Выбор списков, 1 = Проверка и редактирование, 2 = Скачать отчёт.
  int _currentStep = 0;

  // ── Шаг 1: Источники и недавние проверки ──────────────────────────────────
  MatcherTemplatesSummary? _summary;
  List<MatcherSessionInfo> _recentSessions = [];
  bool _loadingMeta = true;
  bool _uploadingSource = false;
  bool _uploadingRef = false;
  double? _uploadSourceProgress;
  double? _uploadRefProgress;
  bool _starting = false;
  String? _rerunningSessionId;
  bool _dismissedPartialBanner = false;
  bool _launchingPulse = false;

  MatcherSideState _source = const MatcherSideState(kind: 'upload');
  MatcherSideState _reference = const MatcherSideState(kind: 'server_db');

  /// Режим сравнения: 'houses' (дома: улица + дом) | 'apartments' (квартиры: улица + дом + кв.).
  String _matchMode = 'houses';

  // Пороги алгоритма (динамически пересчитываются из SQLite)
  double _autoThreshold = 95;
  double _reviewThreshold = 60;
  double _minMargin = 8;
  bool _useLearnedRules = true;
  bool _showThresholdPanel = false;

  // Настройки ИИ / DaData (ключи хранятся только в Keychain/Keystore устройства)
  bool _useLlm = false;
  bool _useDadata = false;
  bool _dadataKeysSavedLocally = false;
  bool _llmKeySavedLocally = false;
  bool _llmServerConfigured = false;
  bool _llmConsentGranted = false;
  bool _dadataConsentGranted = false;
  bool _testingDaData = false;
  bool? _dadataTestOk;
  String? _dadataTestMessage;
  bool _testingLlm = false;
  bool? _llmTestOk;
  String? _llmTestMessage;
  List<String> _llmAvailableModels = [];

  static bool get _hideLocalLoopbackLlm =>
      defaultTargetPlatform == TargetPlatform.iOS || kReleaseMode;

  static String _defaultLlmUrl() {
    if (!_hideLocalLoopbackLlm) {
      return 'http://127.0.0.1:11435/ollama/v1';
    }
    final uri = Uri.tryParse(AppConstants.baseUrl);
    final host = (uri?.host ?? '').toLowerCase();
    if (host.isNotEmpty && host != '127.0.0.1' && host != 'localhost') {
      return 'https://$host/ollama/v1';
    }
    return '';
  }

  String _savedDadataKey = '';
  String _savedDadataSecret = '';
  String _savedDadataMode = 'clean';
  String _savedMaxCalls = '200';
  String _savedLlmKey = '';
  late String _savedLlmUrl = _defaultLlmUrl();
  String _savedLlmModel = 'qwen2.5:7b';

  late final TextEditingController _llmUrlCtrl =
      TextEditingController(text: _defaultLlmUrl());
  final TextEditingController _llmModelCtrl =
      TextEditingController(text: 'qwen2.5:7b');
  final TextEditingController _llmKeyCtrl = TextEditingController();
  final TextEditingController _dadataKeyCtrl = TextEditingController();
  final TextEditingController _dadataSecretCtrl = TextEditingController();
  final TextEditingController _maxCallsCtrl =
      TextEditingController(text: '200');
  String _dadataMode = 'clean';

  // ── Шаг 2: Активная сессия, фильтры, виды и Split View редактирование ────
  MatcherSessionInfo? _session;
  Timer? _pollTimer;
  int _pollGeneration = 0;
  String? _pollError;
  bool _background = false;
  late final AppLifecycleListener _lifecycle;
  StreamSubscription<bool>? _wsStateSub;
  VoidCallback? _triggerActiveSessionPoll;
  Timer? _reclassifyDebounce;

  static const int _resultsPageSize = 150;
  final ScrollController _resultsScrollCtrl = ScrollController();
  String _resultsFilter = 'DISPUTED';
  static const _pulseFilter = 'PULSE_SUGGESTIONS';
  bool get _pulseOnly => _resultsFilter == _pulseFilter;
  String? _resultsListError;
  String _resultsQuery = '';
  int _resultsPage = 0;
  final TextEditingController _resultsSearchCtrl = TextEditingController();
  List<MatcherRowItem> _resultsItems = [];
  int _resultsTotal = 0;
  bool _loadingResults = false;
  int _resultsRevision = 0;
  Timer? _resultsDebounce;
  int _refSearchRevision = 0;
  List<MatcherUnmatchedReferenceItem> _unmatchedRefItems = [];
  int _unmatchedRefTotal = 0;
  bool _loadingUnmatchedRef = false;
  final Set<int> _selectedRowIds = {};
  MatcherRowItem? _quickEditItem;
  VoidCallback? _refreshQuickEditSheet;

  /// Режим просмотра на Шаге 2: 'table' | 'card' | 'groups'.
  String _reviewViewMode = 'table';
  List<MatcherRowItem> _moderationQueue = [];
  List<MatcherStreetGroup> _streetGroups = [];
  final Map<String, Set<int>> _groupCheckedIds = {};
  int _moderationIndex = 0;
  bool _loadingModeration = false;
  int _moderationRevision = 0;
  bool _submittingDecision = false;
  bool _applyToStreet = false;
  final TextEditingController _manualRefSearchCtrl = TextEditingController();
  List<MatcherReferenceItem> _manualRefResults = [];
  bool _searchingRef = false;
  Timer? _refSearchDebounce;

  // ── Словарь, правила и Шаг 3 (Экспорт) ───────────────────────────────────
  MatcherRulesData? _rulesData;
  bool _loadingRules = false;
  VoidCallback? _activeSettingsSheetRefresh;
  bool _exporting = false;
  double? _exportProgress;
  bool _exportColorHighlight = true;
  bool _exportIncludeSummary = true;
  bool _exportIncludeUnmatchedRef = false;
  ExportSchemaData? _exportSchema;
  String? _exportSchemaSessionId;
  bool _loadingExportSchema = false;
  bool _attachingServerDb = false;
  String? _exportSchemaError;
  ExportPreset? _exportPreset;
  List<String> _exportSourceCols = [];
  List<String> _exportResultCols = [];
  List<String> _exportRefCols = [];
  bool _exportPutRefFirst = false;
  static const List<String> _allExportCategories = [
    'AUTO',
    'MANUAL',
    'CUSTOM_TEXT',
    'DISPUTED',
    'NOT_FOUND',
    'NO_ADDRESS_DATA',
  ];
  final Set<String> _exportSelectedStatuses = Set<String>.from(
    _allExportCategories,
  );

  @override
  void initState() {
    super.initState();
    for (final c in [
      _dadataKeyCtrl,
      _dadataSecretCtrl,
      _maxCallsCtrl,
      _llmKeyCtrl,
      _llmUrlCtrl,
      _llmModelCtrl,
    ]) {
      c.addListener(_onCredentialFieldChanged);
    }
    _initLoad();
    _lifecycle = AppLifecycleListener(onStateChange: (state) {
      if (!mounted) return;
      if (state == AppLifecycleState.resumed) {
        _background = false;
        if (_triggerActiveSessionPoll != null) {
          _triggerActiveSessionPoll!();
        } else if (_currentStep == 0 && !_loadingMeta && !ref.read(isOfflineProvider)) {
          _refreshRecentSessions();
        }
      } else if (state != AppLifecycleState.inactive) {
        _background = true;
        _pollTimer?.cancel();
      }
    });
    subscribeRealtime(
      {'address_matcher_session', 'address_matcher_rule'},
      window: const Duration(milliseconds: 450),
      onEvents: (events) {
        if (_background) return;
        final activeId = _session?.sessionId;
        final hasActiveSessionUpdate = activeId != null &&
            events.any((e) =>
                e.entityType == 'address_matcher_session' &&
                (e.entityId == activeId ||
                    e.entityData?['session_id']?.toString() == activeId ||
                    e.action == RealtimeAction.reload));
        if (hasActiveSessionUpdate && _triggerActiveSessionPoll != null) {
          // Во время задержки после ошибки поток событий не должен
          // вызывать новые запросы быстрее установленного интервала.
          if (_pollError == null) _triggerActiveSessionPoll!();
        } else if (hasActiveSessionUpdate &&
            !_submittingDecision &&
            !_launchingPulse &&
            _session?.isCompleted == true &&
            (_pulseOnly || _hasPulseSuggestions)) {
          // Другой оператор мог занять рекомендованный лицевой счёт.
          _beginPollingSession(activeId);
        } else {
          _refreshRecentSessions();
        }
      },
      readsFromServer: true,
    );
    _wsStateSub = ref
        .read(realtimeServiceProvider)
        .connectionState
        .distinct()
        .listen((_) => _triggerActiveSessionPoll?.call());
  }

  void _onCredentialFieldChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    for (final c in [
      _dadataKeyCtrl,
      _dadataSecretCtrl,
      _maxCallsCtrl,
      _llmKeyCtrl,
      _llmUrlCtrl,
      _llmModelCtrl,
    ]) {
      c.removeListener(_onCredentialFieldChanged);
    }
    _wsStateSub?.cancel();
    _lifecycle.dispose();
    _stopPolling();
    _reclassifyDebounce?.cancel();
    _refSearchDebounce?.cancel();
    _resultsDebounce?.cancel();
    _workspaceFocusNode.dispose();
    _resultsScrollCtrl.dispose();
    _llmUrlCtrl.dispose();
    _llmModelCtrl.dispose();
    _llmKeyCtrl.dispose();
    _dadataKeyCtrl.dispose();
    _dadataSecretCtrl.dispose();
    _maxCallsCtrl.dispose();
    _resultsSearchCtrl.dispose();
    _manualRefSearchCtrl.dispose();
    super.dispose();
  }

  Future<void> _initLoad() async {
    if (ref.read(isOfflineProvider)) {
      setState(() => _loadingMeta = false);
      return;
    }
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
        secureStorage.getAiDataConsent('llm').catchError((_) => false),
        secureStorage.getAiDataConsent('dadata').catchError((_) => false),
      ]);
      if (!mounted) return;
      final summary = results[0] as MatcherTemplatesSummary;
      final sessions = results[1] as List<MatcherSessionInfo>;
      final rules = results[2] as MatcherRulesData;
      final creds = results[3] as AddressMatcherApiCredentials;
      final llmStatus = results[4] as Map<String, dynamic>;
      final llmConsent = results[5] as bool;
      final dadataConsent = results[6] as bool;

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
              : _defaultLlmUrl());
      _llmModelCtrl.text = creds.hasLlmModel
          ? creds.llmModel
          : (serverDefaultModel.isNotEmpty ? serverDefaultModel : 'qwen2.5:7b');
      _maxCallsCtrl.text = creds.maxApiCalls;

      setState(() {
        _summary = summary;
        _recentSessions = sessions;
        _rulesData = rules;
        _dadataMode = creds.dadataMode;
        _savedDadataKey = _cleanKeyInput(_dadataKeyCtrl.text);
        _savedDadataSecret = _cleanKeyInput(_dadataSecretCtrl.text);
        _savedDadataMode = creds.dadataMode;
        _savedMaxCalls = _maxCallsCtrl.text.trim().isEmpty
            ? '200'
            : _maxCallsCtrl.text.trim();
        _savedLlmKey = _cleanKeyInput(_llmKeyCtrl.text);
        _savedLlmUrl = _llmUrlCtrl.text.trim();
        _savedLlmModel = _llmModelCtrl.text.trim();
        _dadataKeysSavedLocally = creds.hasDaDataKey;
        _llmKeySavedLocally = creds.hasLlmKey;
        _llmConsentGranted = llmConsent;
        _dadataConsentGranted = dadataConsent;
        _llmServerConfigured = llmStatus['server_configured'] == true;
        if (creds.hasDaDataKey) _useDadata = true;
        if (creds.hasLlmKey) _useLlm = true;
        _loadingMeta = false;
      });

      if (_reference.isServerKind) {
        await _refreshServerPreview(isSource: false);
      }

      final targetSid = widget.initialSessionId?.trim();
      if (targetSid != null && targetSid.isNotEmpty && mounted) {
        MatcherSessionInfo? found;
        for (final s in sessions) {
          if (s.sessionId == targetSid) {
            found = s;
            break;
          }
        }
        try {
          found ??= await svc.getSessionStatus(targetSid);
        } catch (_) {}
        if (found != null && mounted) {
          await _openExistingSession(found);
        }
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _loadingMeta = false);
      if (!ref.read(isOfflineProvider)) {
        _showSnack('Ошибка загрузки настроек: ${_errText(e)}', isError: true);
      }
    }
  }

  // ── Шаг 1: работа с файлами, базой сервера, шаблонами и обменом сторон ───

  Future<void> _showOversizedFileDialog(String filename, String sizeMb) async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const ValueKey('oversized_file_dialog'),
        icon: Icon(
          Icons.warning_amber_rounded,
          color: AppTheme.orange(ctx),
          size: 32,
        ),
        title: const Text('Файл слишком большой'),
        content: Text(
          'Файл «$filename» весит $sizeMb МБ (максимум 60 МБ).\n\n'
          'Для больших таблиц сохраните файл в формате CSV (UTF-8 или CP1251) и загрузите снова.',
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Понятно'),
          ),
        ],
      ),
    );
  }

  Future<void> _pickAndUploadFile({required bool isSource}) async {
    final PlatformFile? f;
    if (widget.filePickerOverride != null) {
      f = await widget.filePickerOverride!();
    } else {
      final picked = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['xlsx', 'xls', 'csv'],
        withData: kIsWeb,
      );
      f = picked?.files.singleOrNull;
    }
    if (!mounted || f == null) return;

    // Проверка размера ДО отправки на сервер (защита от бессмысленной загрузки > 60 МБ)
    int fileSizeBytes = f.size;
    if (!kIsWeb && f.path != null && f.path!.isNotEmpty) {
      try {
        fileSizeBytes = await File(f.path!).length();
      } catch (_) {}
    } else if (f.bytes != null) {
      fileSizeBytes = f.bytes!.length;
    }

    if (!mounted) return;
    if (fileSizeBytes > AddressCompareScreen.maxUploadBytes) {
      final mb = (fileSizeBytes / (1024 * 1024)).toStringAsFixed(1);
      await _showOversizedFileDialog(f.name, mb);
      return;
    }

    final showProgress =
        fileSizeBytes > AddressCompareScreen.uploadProgressThresholdBytes;

    setState(() {
      if (isSource) {
        _uploadingSource = true;
        _uploadSourceProgress = showProgress ? 0.0 : null;
      } else {
        _uploadingRef = true;
        _uploadRefProgress = showProgress ? 0.0 : null;
      }
    });

    try {
      final svc = ref.read(addressMatcherServiceProvider);
      final info = await svc.uploadFile(
        filePath: kIsWeb ? null : f.path,
        bytes: (kIsWeb || f.path == null) ? f.bytes : null,
        filename: f.name,
        onProgress: (sent, total) {
          if (!mounted) return;
          final denom = total > 0 ? total : fileSizeBytes;
          if (showProgress || denom > AddressCompareScreen.uploadProgressThresholdBytes) {
            final frac = denom > 0 ? (sent / denom).clamp(0.0, 1.0) : 0.0;
            setState(() {
              if (isSource) {
                _uploadSourceProgress = frac;
              } else {
                _uploadRefProgress = frac;
              }
            });
          }
        },
      );
      if (!mounted) return;
      final updated = MatcherSideState.fromFile(info, kind: 'upload');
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
            _uploadSourceProgress = null;
          } else {
            _uploadingRef = false;
            _uploadRefProgress = null;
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
        _source = MatcherSideState.fromFile(res[0], kind: 'template');
        _reference = MatcherSideState.fromFile(res[1], kind: 'template');
      });
      _showSnack('Открыты шаблоны: сравнение.xlsx ↔ адреса для сравнения.xlsx');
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

  Future<void> _onMatchModeChanged(String nextMode) async {
    if (_matchMode == nextMode) return;
    final totalAccounts = _summary?.serverDb.totalAccounts ?? 0;
    var nextSrc = _source;
    var nextRef = _reference;
    var refreshSrc = false;
    var refreshRef = false;

    if (nextMode == 'apartments') {
      if (nextSrc.kind == 'server_db' && totalAccounts > 0) {
        nextSrc = MatcherSideState(
          kind: 'server_accounts',
          serverScope: nextSrc.serverScope,
          boilerHouseId: nextSrc.boilerHouseId,
        );
        refreshSrc = true;
      }
      if (nextRef.kind == 'server_db' && totalAccounts > 0) {
        nextRef = MatcherSideState(
          kind: 'server_accounts',
          serverScope: nextRef.serverScope,
          boilerHouseId: nextRef.boilerHouseId,
        );
        refreshRef = true;
      }
    } else {
      if (nextSrc.kind == 'server_accounts') {
        nextSrc = MatcherSideState(
          kind: 'server_db',
          serverScope: nextSrc.serverScope,
          boilerHouseId: nextSrc.boilerHouseId,
        );
        refreshSrc = true;
      }
      if (nextRef.kind == 'server_accounts') {
        nextRef = MatcherSideState(
          kind: 'server_db',
          serverScope: nextRef.serverScope,
          boilerHouseId: nextRef.boilerHouseId,
        );
        refreshRef = true;
      }
    }

    setState(() {
      _matchMode = nextMode;
      _source = nextSrc;
      _reference = nextRef;
    });
    if (refreshSrc) await _refreshServerPreview(isSource: true);
    if (refreshRef) await _refreshServerPreview(isSource: false);
  }

  Future<void> _refreshServerPreview({required bool isSource}) async {
    final side = isSource ? _source : _reference;
    try {
      final preview =
          await ref.read(addressMatcherServiceProvider).previewServerDb(
                scope: side.serverScope,
                boilerHouseId: side.boilerHouseId,
                entity: side.kind == 'server_accounts' ? 'accounts' : 'houses',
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
    _showSnack('Списки поменяны местами');
  }

  Future<void> _applyPreset(String preset) async {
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
      final wantServerKind = _matchMode == 'apartments' &&
              (_summary?.serverDb.totalAccounts ?? 0) > 0
          ? 'server_accounts'
          : 'server_db';
      setState(() {
        _source = _source.kind == 'upload'
            ? _source
            : const MatcherSideState(kind: 'upload');
        _reference = _reference.kind == wantServerKind
            ? _reference
            : MatcherSideState(kind: wantServerKind, serverScope: 'all');
      });
      await _refreshServerPreview(isSource: false);
    } else if (preset == 'templates') {
      await _loadTemplatePair();
    }
  }

  Future<void> _selectSideKind({
    required bool isSource,
    required String nextKind,
  }) async {
    if (nextKind == 'server_db' || nextKind == 'server_accounts') {
      setState(() {
        final next = MatcherSideState(kind: nextKind, serverScope: 'all');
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
        final built = MatcherSideState.fromFile(info, kind: 'template');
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
        const next = MatcherSideState(kind: 'upload');
        if (isSource) {
          _source = next;
        } else {
          _reference = next;
        }
      });
    }
  }

  // ── Запуск, опрос прогресса и открытие существующей сессии ───────────────

  Future<void> _startComparison() async {
    if (!_source.isReady || !_reference.isReady) {
      _showSnack(
        'Выберите оба списка (файлы или базу адресов сервера)',
        isError: true,
      );
      return;
    }

    setState(() => _starting = true);
    try {
      final svc = ref.read(addressMatcherServiceProvider);
      final maxCalls = int.tryParse(_maxCallsCtrl.text.trim()) ?? 200;
      final isApts = _matchMode == 'apartments';
      final effectiveSource =
          isApts ? _source : _source.copyWith(clearApartmentColumn: true);
      final effectiveRef =
          isApts ? _reference : _reference.copyWith(clearApartmentColumn: true);
      final sessionId = await svc.startComparison(
        source: effectiveSource,
        reference: effectiveRef,
        config: {
          'match_mode': _matchMode,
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
            'llm_api_key': _cleanKeyInput(_llmKeyCtrl.text),
          if (_dadataKeyCtrl.text.trim().isNotEmpty)
            'dadata_api_key': _cleanKeyInput(_dadataKeyCtrl.text),
          if (_dadataSecretCtrl.text.trim().isNotEmpty)
            'dadata_secret_key': _cleanKeyInput(_dadataSecretCtrl.text),
          'dadata_mode': _dadataMode,
          'max_api_calls': maxCalls.clamp(1, 10000),
        },
      );
      if (!mounted) return;
      // Сразу закрепляем id, даже если первый запрос статуса не пройдёт.
      await _openExistingSession(MatcherSessionInfo.fromJson({
        'session_id': sessionId,
        'status': 'pending',
        'stage': 'init',
        'config': {'match_mode': _matchMode},
      }));
    } catch (e) {
      if (mounted) {
        if (_isTransientNetworkError(e)) {
          _refreshRecentSessions();
          _showSnack(
            'Не удалось подтвердить запуск. Проверьте раздел «Недавние проверки».',
            isError: true,
          );
        } else {
          _showSnack('Ошибка запуска: ${_errText(e)}', isError: true);
        }
      }
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  void _stopPolling() {
    _pollGeneration++;
    _pollTimer?.cancel();
    _pollTimer = null;
    _triggerActiveSessionPoll = null;
    _pollError = null;
  }

  void _beginPollingSession(
    String sessionId, {
    bool jumpToStep2OnDone = false,
  }) {
    _stopPolling();
    final generation = _pollGeneration;
    bool current() => mounted && generation == _pollGeneration;
    bool inFlight = false;
    bool pending = false;
    int failures = 0;

    Future<void> pollOnce() async {
      if (!current() || _background || ref.read(isOfflineProvider)) return;
      if (inFlight) {
        // Финальное событие могло прийти, пока сервер отдавал прошлый статус.
        pending = true;
        return;
      }
      _pollTimer?.cancel();
      inFlight = true;
      Duration? next;
      try {
        final info = await ref
            .read(addressMatcherServiceProvider)
            .getSessionStatus(sessionId);
        if (!current()) return;
        failures = 0;
        _pollError = null;
        setState(() {
          if (_session?.sessionId != info.sessionId) _selectedRowIds.clear();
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

        if (info.isRunning) {
          // Проверяем состояние и при живом WebSocket. Уведомления ускоряют
          // переход, но последнее может потеряться при смене сети.
          final connected = ref.read(realtimeServiceProvider).isConnected;
          next = Duration(seconds: connected ? 6 : 1);
        } else {
          _stopPolling();
          if (info.isCompleted) {
            if (info.hasPartialEnrichment && mounted) {
              setState(() => _dismissedPartialBanner = false);
            }
            // По умолчанию открываем «Нужно проверить», если есть спорные строки!
            if (jumpToStep2OnDone) {
              setState(() {
                _exportIncludeUnmatchedRef =
                    info.isGisReconciliation || info.stats.unmatchedReference > 0;
                _resultsFilter =
                    info.stats.disputedRemaining > 0 ? 'DISPUTED' : 'all';
                _resultsPage = 0;
                _quickEditItem = null;
                _currentStep = 1;
              });
            }
            await Future.wait([
              _loadResultsItems(),
              _loadModerationQueue(),
              _refreshRecentSessions(),
            ]);
          } else {
            _refreshRecentSessions();
          }
        }
      } catch (e) {
        if (!current()) return;
        final retry = _isTransientNetworkError(e);
        if (retry) {
          next = Duration(seconds: 2 << failures.clamp(0, 3));
          failures++;
        }
        setState(() {
          _pollError = retry
              ? 'Нет свежих данных. Повторим запрос автоматически.'
              : 'Не удалось получить статус проверки. ${_errText(e)}';
        });
      } finally {
        inFlight = false;
        if (current() && !_background && next != null) {
          final delay = pending && failures == 0 ? Duration.zero : next;
          pending = false;
          _pollTimer = Timer(delay, pollOnce);
        }
      }
    }

    _triggerActiveSessionPoll = pollOnce;
    pollOnce();
  }

  bool _isTransientNetworkError(Object e) {
    if (e is DioException) {
      switch (e.type) {
        case DioExceptionType.connectionTimeout:
        case DioExceptionType.sendTimeout:
        case DioExceptionType.receiveTimeout:
        case DioExceptionType.connectionError:
        case DioExceptionType.unknown:
          return true;
        case DioExceptionType.badResponse:
          final code = e.response?.statusCode ?? 0;
          return code == 408 || code == 429 || code >= 500;
        case DioExceptionType.badCertificate:
        case DioExceptionType.cancel:
          return false;
      }
    }
    return false;
  }

  Future<void> _openExistingSession(MatcherSessionInfo info) async {
    _stopPolling();
    setState(() {
      _currentStep = 1;
      if (_session?.sessionId != info.sessionId) {
        _exportSchema = null;
        _exportSchemaSessionId = null;
        _exportSchemaError = null;
        _exportPutRefFirst = false;
      }
      _session = info;
      _dismissedPartialBanner = false;
      _exportIncludeUnmatchedRef =
          info.isGisReconciliation || info.stats.unmatchedReference > 0;
      // Открываем первой вкладку «Нужно проверить», если есть спорные!
      _resultsFilter = info.stats.disputedRemaining > 0
          ? 'DISPUTED'
          : (info.isGisReconciliation &&
                  info.stats.notFound == 0 &&
                  info.stats.unmatchedReference > 0
              ? 'UNMATCHED_REF'
              : 'all');
      _resultsPage = 0;
      _unmatchedRefItems = [];
      _unmatchedRefTotal = 0;
      _moderationIndex = 0;
      _quickEditItem = null;
      _selectedRowIds.clear();
      final cfg = info.config;
      _matchMode = info.matchMode;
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
      _beginPollingSession(info.sessionId, jumpToStep2OnDone: true);
    } else if (info.isCompleted) {
      await Future.wait([_loadResultsItems(), _loadModerationQueue()]);
    }
  }

  Future<void> _rerunSessionWithMode(
    MatcherSessionInfo sess,
    String nextMode,
  ) async {
    if (_rerunningSessionId != null || _starting) return;
    setState(() => _rerunningSessionId = sess.sessionId);
    try {
      final svc = ref.read(addressMatcherServiceProvider);
      final newSid = await svc.rerunSession(
        sessionId: sess.sessionId,
        matchMode: nextMode,
      );
      if (!mounted) return;
      final optimistic = MatcherSessionInfo(
        sessionId: newSid,
        status: 'running',
        stage: 'init',
        progressCurrent: 0,
        progressTotal: 0,
        message: nextMode == 'apartments'
            ? 'Запуск поквартирного сравнения...'
            : 'Запуск сравнения по домам...',
        sourceMeta: {
          ...sess.sourceMeta,
          'match_mode': nextMode,
        },
        referenceMeta: {
          ...sess.referenceMeta,
          'match_mode': nextMode,
        },
        config: {
          ...sess.config,
          'match_mode': nextMode,
        },
        stats: const MatcherStats(),
        createdAt: DateTime.now().toIso8601String(),
      );
      setState(() {
        _matchMode = nextMode;
        _exportSchema = null;
        _exportSchemaSessionId = null;
        _exportSchemaError = null;
        _exportPutRefFirst = false;
        _dismissedPartialBanner = false;
        _quickEditItem = null;
        _selectedRowIds.clear();
        _resultsItems = [];
        _resultsTotal = 0;
        _moderationQueue = [];
        _streetGroups = [];
        _unmatchedRefItems = [];
        _unmatchedRefTotal = 0;
        _session = optimistic;
        _currentStep = 1;
      });
      _showSnack(
        nextMode == 'apartments'
            ? 'Запущен поквартирный поиск по этим же файлам'
            : 'Запущен поиск по домам по этим же файлам',
      );
      _beginPollingSession(newSid, jumpToStep2OnDone: true);
    } catch (e) {
      if (mounted) {
        _showSnack('Не удалось перезапустить проверку: ${_errText(e)}',
            isError: true);
      }
    } finally {
      if (mounted) setState(() => _rerunningSessionId = null);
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
      if (!mounted || _session?.sessionId != sid) return;
      _showSnack('Останавливаем проверку...');
      _triggerActiveSessionPoll?.call();
    } catch (e) {
      _showSnack('Не удалось остановить: ${_errText(e)}', isError: true);
    }
  }

  // ── Динамический пересчёт точности и загрузка строк ──────────────────────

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
        _updateSessionStats(stats);
        await Future.wait([_loadResultsItems(), _loadModerationQueue()]);
      } catch (_) {}
    });
  }

  void _onResultsChanged(String text) {
    final sid = _session?.sessionId;
    _resultsDebounce?.cancel();
    ++_resultsRevision;
    // Invalidate the previous page immediately. Hidden rows must never
    // enter a batch selection while the new query is pending.
    setState(() {
      _resultsQuery = text;
      _resultsPage = 0;
      _loadingResults = _resultsFilter != 'UNMATCHED_REF';
      _loadingUnmatchedRef = !_loadingResults;
    });
    if (text.trim().isEmpty) {
      _loadResultsItems();
      return;
    }
    _resultsDebounce = Timer(const Duration(milliseconds: 240), () {
      if (mounted && sid == _session?.sessionId) _loadResultsItems();
    });
  }

  Future<void> _loadResultsItems() async {
    _resultsDebounce?.cancel();
    final sid = _session?.sessionId;
    if (sid == null) return;
    if (_resultsFilter == 'UNMATCHED_REF') {
      await _loadUnmatchedReferenceItems();
      return;
    }
    final revision = ++_resultsRevision;
    setState(() => _loadingResults = true);
    try {
      final page = await ref.read(addressMatcherServiceProvider).getItems(
            sessionId: sid,
            status: _resultsFilter,
            query: _resultsQuery,
            offset: _resultsPage * _resultsPageSize,
            limit: _resultsPageSize,
          );
      if (!mounted ||
          _session?.sessionId != sid ||
          revision != _resultsRevision) {
        return;
      }
      if (_pulseOnly &&
          _resultsPage > 0 &&
          _resultsPage * _resultsPageSize >= page.total) {
        _resultsPage = page.total == 0 ? 0 : (page.total - 1) ~/ _resultsPageSize;
        await _loadResultsItems();
        return;
      }
      setState(() {
        _resultsListError = null;
        _resultsItems = _pulseOnly
            ? page.items.where((item) => item.pulseSuggestion != null).toList()
            : page.items;
        _resultsTotal = page.total;
        final current = _quickEditItem;
        if (current != null && current.pulseSuggestion != null) {
          _quickEditItem = _resultsItems
              .where((it) => it.rowIndex == current.rowIndex)
              .firstOrNull;
        }
        _loadingResults = false;
      });
      _refreshQuickEditSheet?.call();
    } catch (e) {
      if (!mounted ||
          _session?.sessionId != sid ||
          revision != _resultsRevision) {
        return;
      }
      setState(() {
        _loadingResults = false;
        if (_quickEditItem?.pulseSuggestion != null) _quickEditItem = null;
        // Строки прошлого запроса не должны считаться видимыми при новой выборке.
        _resultsItems = [];
        _resultsTotal = 0;
        _resultsListError = _errText(e);
      });
      _refreshQuickEditSheet?.call();
    }
  }

  Future<void> _loadUnmatchedReferenceItems() async {
    final sid = _session?.sessionId;
    if (sid == null) return;
    _resultsDebounce?.cancel();
    final revision = ++_resultsRevision;
    bool current() => mounted && revision == _resultsRevision && sid == _session?.sessionId;
    setState(() => _loadingUnmatchedRef = true);
    try {
      final page =
          await ref.read(addressMatcherServiceProvider).getUnmatchedReference(
                sessionId: sid,
                query: _resultsQuery,
                offset: _resultsPage * _resultsPageSize,
                limit: _resultsPageSize,
              );
      if (!current()) return;
      setState(() {
        _unmatchedRefItems = page.items;
        _unmatchedRefTotal = page.total;
        _loadingUnmatchedRef = false;
      });
    } catch (_) {
      if (!current()) return;
      setState(() {
        _unmatchedRefItems = [];
        _unmatchedRefTotal = 0;
        _loadingUnmatchedRef = false;
      });
    }
  }

  Future<void> _openLinkSourceRowDialog(
    MatcherUnmatchedReferenceItem unm,
    MatcherSessionInfo sess,
  ) async {
    final searchCtrl = TextEditingController();
    List<MatcherRowItem> candidates = [];
    bool loading = true;
    bool linking = false;

    int searchRequest = 0;
    Timer? sourceDebounce;
    Future<void> runSearch(
      BuildContext dlgCtx,
      String query,
      void Function(VoidCallback) setDialogState,
    ) async {
      if (!mounted || !dlgCtx.mounted) return;
      sourceDebounce?.cancel();
      final request = ++searchRequest;
      setDialogState(() => loading = true);
      try {
        final svc = ref.read(addressMatcherServiceProvider);
        // Сначала ищем по ненайденным/спорным, при наличии запроса — по всем строкам источника
        final page = await svc.getItems(
          sessionId: sess.sessionId,
          status: query.trim().isEmpty ? 'NOT_FOUND' : 'all',
          query: query.trim(),
          offset: 0,
          limit: 30,
        );
        if (!mounted || !dlgCtx.mounted || request != searchRequest) return;
        var items = page.items;
        if (items.isEmpty && query.trim().isEmpty) {
          final fallback = await svc.getItems(
            sessionId: sess.sessionId,
            status: 'all',
            offset: 0,
            limit: 30,
          );
          items = fallback.items;
        }
        if (!mounted || !dlgCtx.mounted || request != searchRequest) return;
        setDialogState(() {
          candidates = items;
          loading = false;
        });
      } catch (_) {
        if (!mounted || !dlgCtx.mounted || request != searchRequest) return;
        setDialogState(() => loading = false);
      }
    }

    bool initialized = false;
    await showControlledDialog<void>(
      controllers: [searchCtrl],
      context: context,
      builder: (dlgCtx) => StatefulBuilder(
        builder: (dlgCtx, setDialogState) {
          if (!initialized) {
            initialized = true;
            Future.microtask(() {
              if (dlgCtx.mounted) runSearch(dlgCtx, '', setDialogState);
            });
          }
          return AlertDialog(
            title: Text(
              sess.isGisReconciliation
                  ? 'Привязать запись Базы к строке из ГИС ЖКХ'
                  : 'Привязать запись эталона к строке источника',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
            content: SizedBox(
              width: 540,
              height: 420,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: AppTheme.accent(dlgCtx).withAlpha(18),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      unm.rawAddress,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: searchCtrl,
                    decoration: InputDecoration(
                      hintText: sess.isAccountsSession
                          ? 'Поиск строки в ГИС (номер ЛС, адрес, ФИО)...'
                          : 'Поиск строки в источнике (улица, дом)...',
                      prefixIcon: const Icon(Icons.search_rounded, size: 18),
                      isDense: true,
                    ),
                    onChanged: (q) {
                      sourceDebounce?.cancel();
                      ++searchRequest;
                      setDialogState(() {
                        candidates = [];
                        loading = true;
                      });
                      sourceDebounce = Timer(const Duration(milliseconds: 240), () {
                        runSearch(dlgCtx, q, setDialogState);
                      });
                    },
                  ),
                  const SizedBox(height: 10),
                  Expanded(
                    child: loading
                        ? const Center(child: CircularProgressIndicator())
                        : candidates.isEmpty
                            ? const Center(
                                child: Text(
                                  'Подходящих строк в проверяемом списке не найдено',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(fontSize: 13),
                                ),
                              )
                            : ListView.separated(
                                itemCount: candidates.length,
                                separatorBuilder: (_, _) =>
                                    const Divider(height: 1),
                                itemBuilder: (_, idx) {
                                  final row = candidates[idx];
                                  return ListTile(
                                    dense: true,
                                    contentPadding: const EdgeInsets.symmetric(
                                        horizontal: 4, vertical: 2),
                                    title: Text(
                                      '#${row.rowIndex + 1} · ${row.rawAddress}',
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w600),
                                    ),
                                    subtitle: Text(
                                      row.effectiveStatus == 'NOT_FOUND'
                                          ? 'Сейчас: Нет в Базе'
                                          : 'Сейчас: ${row.effectiveRefRaw ?? row.effectiveStatus}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 11.5),
                                    ),
                                    trailing: FilledButton.tonal(
                                      onPressed: linking
                                          ? null
                                          : () async {
                                              setDialogState(
                                                  () => linking = true);
                                              try {
                                                final resp = await ref
                                                    .read(
                                                        addressMatcherServiceProvider)
                                                    .patchRow(
                                                      sessionId: sess.sessionId,
                                                      rowIndex: row.rowIndex,
                                                      ifUnmodifiedSince: row.updatedAt,
                                                      action: 'PICK_REFERENCE',
                                                      refIndex: unm.refIndex,
                                                    );
                                                if (!mounted) return;
                                                if (resp['stats'] is Map) {
                                                  _updateSessionStats(
                                                    MatcherStats.fromJson(
                                                      (resp['stats'] as Map)
                                                          .cast<String,
                                                              dynamic>(),
                                                    ),
                                                  );
                                                }
                                                if (dlgCtx.mounted) {
                                                  Navigator.of(dlgCtx).pop();
                                                }
                                                await Future.wait([
                                                  _loadUnmatchedReferenceItems(),
                                                  _loadModerationQueue(),
                                                ]);
                                                _showSnack(
                                                  'Связано со строкой #${row.rowIndex + 1}',
                                                  showUndo: true,
                                                );
                                              } catch (e) {
                                                if (dlgCtx.mounted) {
                                                  setDialogState(() => linking = false);
                                                  if (e is DioException && e.response?.statusCode == 409) {
                                                    await runSearch(dlgCtx, searchCtrl.text, setDialogState);
                                                  }
                                                }
                                                if (mounted) {
                                                  _showSnack(
                                                    'Ошибка привязки: ${_errText(e)}',
                                                    isError: true,
                                                  );
                                                }
                                              }
                                            },
                                      child: const Text('Связать'),
                                    ),
                                  );
                                },
                              ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dlgCtx).pop(),
                child: const Text('Закрыть'),
              ),
            ],
          );
        },
      ),
    );
    sourceDebounce?.cancel();
    ++searchRequest;
  }

  Future<void> _loadModerationQueue() async {
    final sid = _session?.sessionId;
    if (sid == null) return;
    final revision = ++_moderationRevision;
    setState(() => _loadingModeration = true);
    try {
      final page = await ref.read(addressMatcherServiceProvider).getItems(
            sessionId: sid,
            status: 'MODERATION',
            offset: 0,
            limit: 500,
            groupByStreet: true,
          );
      if (!mounted ||
          _session?.sessionId != sid ||
          revision != _moderationRevision) {
        return;
      }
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
        ++_refSearchRevision;
        _refSearchDebounce?.cancel();
        _searchingRef = false;
        _manualRefResults = [];
        _manualRefSearchCtrl.clear();
      });
    } catch (_) {
      if (!mounted ||
          _session?.sessionId != sid ||
          revision != _moderationRevision) {
        return;
      }
      setState(() {
        _loadingModeration = false;
        if (_moderationQueue.any((it) => it.pulseSuggestion != null)) {
          _moderationQueue = [];
          _streetGroups = [];
        }
      });
    }
  }

  // ── Ручное редактирование, Split View / BottomSheet, Bulk, Undo/Redo ─────

  int _streetPeersCountFor(MatcherRowItem item) {
    final srcStreet = (item.parsed['street'] ?? '').toString().trim().toLowerCase();
    if (srcStreet.isEmpty) return 0;
    for (final g in _streetGroups) {
      if (g.items.any((e) => e.rowIndex == item.rowIndex)) {
        return g.count;
      }
    }
    return 0;
  }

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

  void _navigateQuickEdit(int delta) {
    final cur = _quickEditItem;
    if (cur == null || _resultsItems.isEmpty) return;
    final idx = _resultsItems.indexWhere((e) => e.rowIndex == cur.rowIndex);
    if (idx < 0) return;
    final nextIdx = idx + delta;
    if (nextIdx >= 0 && nextIdx < _resultsItems.length) {
      setState(() => _quickEditItem = _resultsItems[nextIdx]);
    }
  }

  void _openQuickEdit(MatcherRowItem item) {
    final isDocked =
        MediaQuery.sizeOf(context).width >= 960 &&
            _currentStep == 1 &&
            _reviewViewMode == 'table';
    setState(() => _quickEditItem = item);
    if (!isDocked) {
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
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
              builder: (modalCtx, setModalState) {
                _refreshQuickEditSheet = () {
                  if (modalCtx.mounted) setModalState(() {});
                };
                final cur = _quickEditItem;
                if (cur == null) {
                  return ListTile(
                    title: const Text('Список изменился. Откройте строку заново.'),
                    trailing: IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.pop(sheetCtx),
                    ),
                  );
                }
                final idx = _resultsItems
                    .indexWhere((e) => e.rowIndex == cur.rowIndex);
                return QuickEditRowPanel(
                  item: cur,
                  streetPeersCount: _streetPeersCountFor(cur),
                  onClose: () => Navigator.pop(sheetCtx),
                  onAcceptPulse: _pulseActionFor(
                    cur,
                    closeSheet: () {
                      if (sheetCtx.mounted) Navigator.pop(sheetCtx);
                    },
                  ),
                  onPrev: idx > 0
                      ? () {
                          _navigateQuickEdit(-1);
                          if (sheetCtx.mounted) setModalState(() {});
                        }
                      : null,
                  onNext: idx >= 0 && idx < _resultsItems.length - 1
                      ? () {
                          _navigateQuickEdit(1);
                          if (sheetCtx.mounted) setModalState(() {});
                        }
                      : null,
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
        _refreshQuickEditSheet = null;
        if (mounted) setState(() => _quickEditItem = null);
      });
    }
  }

  bool get _hasPulseSuggestions =>
      _quickEditItem?.pulseSuggestion != null ||
      _resultsItems.any((item) => item.pulseSuggestion != null) ||
      _moderationQueue.any((item) => item.pulseSuggestion != null);

  Future<void> Function()? _pulseActionFor(
    MatcherRowItem item, {
    VoidCallback? closeSheet,
  }) {
    final session = _session;
    final suggestion = item.pulseSuggestion;
    if (session == null ||
        !session.isCompleted ||
        suggestion == null ||
        _submittingDecision ||
        _launchingPulse) {
      return null;
    }
    return () async {
      if (!await confirmPulseAddress(context, item, suggestion) ||
          !mounted ||
          _session?.sessionId != session.sessionId ||
          _session?.isCompleted != true ||
          _submittingDecision ||
          _launchingPulse) {
        return;
      }
      closeSheet?.call();
      setState(() => _submittingDecision = true);
      try {
        await _handleQuickEditSave(
          item: item,
          action: 'PICK_REFERENCE',
          refIndex: suggestion.refIndex,
          pulseConfirmation: true,
        );
      } finally {
        if (mounted) setState(() => _submittingDecision = false);
      }
    };
  }

  Future<void> _handleQuickEditSave({
    required MatcherRowItem item,
    required String action,
    int? refIndex,
    String? customText,
    String? comment,
    bool applyToStreet = false,
    bool pulseConfirmation = false,
  }) async {
    final sid = _session?.sessionId;
    if (sid == null) return;
    try {
      final resp = await ref.read(addressMatcherServiceProvider).patchRow(
            sessionId: sid,
            rowIndex: item.rowIndex,
            ifUnmodifiedSince: item.updatedAt,
            action: action,
            refIndex: refIndex,
            customText: customText,
            comment: comment,
            applyToStreet: applyToStreet,
            pulseConfirmation: pulseConfirmation,
          );
      if (!mounted || sid != _session?.sessionId) return;
      final newStats = MatcherStats.fromJson(
        (resp['stats'] as Map?)?.cast<String, dynamic>() ?? const {},
      );
      _updateSessionStats(newStats);
      final wasDisputed = item.effectiveStatus == 'DISPUTED';
      MatcherRowItem? updatedItem;
      if (resp['item'] is Map) {
        updatedItem = MatcherRowItem.fromJson(
          (resp['item'] as Map).cast<String, dynamic>(),
        );
        _applyItemInPlace(updatedItem);
      }
      final autoCnt = (resp['auto_resolved_count'] as num?)?.toInt() ?? 0;
      if (autoCnt > 0) {
        _showSnack(
          'Применено к ${autoCnt + 1} адресам улицы',
          showUndo: true,
        );
      } else {
        final msg = switch (action) {
          'MARK_NOT_FOUND' => 'Строка #${item.rowIndex + 1} отмечена как «Не найдено»',
          'CUSTOM_TEXT' => 'Свой вариант адреса сохранён',
          'RESET_AUTO' => 'Возвращён автоматический вариант',
          'COMMENT_ONLY' => 'Примечание сохранено',
          'SKIPPED' => 'Строка #${item.rowIndex + 1} пропущена',
          _ => 'Выбор для строки #${item.rowIndex + 1} сохранён',
        };
        _showSnack(msg, showUndo: action != 'COMMENT_ONLY');
      }
      // Выбранный счёт мог быть занят другой строкой или освободиться.
      if (pulseConfirmation) {
        _selectedRowIds.remove(item.rowIndex);
        _exportSchema = null;
        if (_pulseOnly && _quickEditItem?.rowIndex == item.rowIndex) {
          _quickEditItem = null;
        }
      }
      await Future.wait([
        if (pulseConfirmation ||
            _hasPulseSuggestions ||
            autoCnt > 0 ||
            ((resp['updated_row_ids'] as List?)?.length ?? 0) > 1)
          _loadResultsItems(),
        _loadModerationQueue(),
      ]);

      // Если закрыли спорную строку в Split View — мягко переводим фокус
      // на следующую спорную без сброса скролла
      if (mounted &&
          wasDisputed &&
          updatedItem != null &&
          updatedItem.effectiveStatus != 'DISPUTED' &&
          _quickEditItem != null &&
          MediaQuery.sizeOf(context).width >= 960 &&
          _currentStep == 1) {
        final nextDisputed = _findNextDisputedInResults(item.rowIndex);
        if (nextDisputed != null) {
          setState(() => _quickEditItem = nextDisputed);
        }
      }
    } catch (e) {
      if (!mounted || sid != _session?.sessionId) return;
      _showSnack('Ошибка сохранения: ${_errText(e)}', isError: true);
      if (e is DioException && e.response?.statusCode == 409) {
        if (_quickEditItem?.rowIndex == item.rowIndex) {
          setState(() => _quickEditItem = null);
        }
        await Future.wait([_loadResultsItems(), _loadModerationQueue()]);
      }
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
          MatcherRowItem.fromJson(
              (resp['item'] as Map).cast<String, dynamic>()),
        );
      }
      if (_hasPulseSuggestions ||
          ((resp['updated_row_ids'] as List?)?.length ?? 0) > 1) {
        await _loadResultsItems();
      }
      await _loadModerationQueue();
      _showSnack('Варианты обновлены по запросу «$queryText»');
    } catch (e) {
      if (mounted) {
        _showSnack('Ошибка поиска: ${_errText(e)}', isError: true);
      }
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
      final skipped = ids.length - cnt;
      _showSnack(
        skipped > 0
            ? 'Обновлено адресов: $cnt. Требуют отдельной проверки: $skipped.'
            : 'Обновлено адресов: $cnt',
        showUndo: cnt > 0,
      );
    } catch (e) {
      if (mounted) {
        _showSnack('Ошибка массового действия: ${_errText(e)}', isError: true);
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
          'Запомнено для всей улицы: закрыто ещё $autoCnt адресов',
          showUndo: true,
        );
      } else {
        final msg = switch (action) {
          'not_found' => 'Адрес отмечен как «Не найдено»',
          'skip' => 'Адрес пропущен',
          _ => 'Выбор сохранён',
        };
        _showSnack(msg, showUndo: true);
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
      _showSnack('Последнее действие отменено');
    } catch (e) {
      if (mounted) _showSnack('Ошибка отмены: ${_errText(e)}', isError: true);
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
      _showSnack('Действие повторено');
    } catch (e) {
      if (mounted) _showSnack('Ошибка повтора: ${_errText(e)}', isError: true);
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
        enrichmentStatus: _session!.enrichmentStatus,
        enrichmentProvider: _session!.enrichmentProvider,
        enrichmentScope: _session!.enrichmentScope,
        pulseThreshold: _session!.pulseThreshold,
        pulseRowIds: _session!.pulseRowIds,
        enrichmentWarning: _session!.enrichmentWarning,
        enrichedDone: _session!.enrichedDone,
        enrichedRemaining: _session!.enrichedRemaining,
        enrichedTotal: _session!.enrichedTotal,
        createdAt: _session!.createdAt,
      );
    });
  }

  void _onManualRefSearchChanged(String q) {
    final sid = _session?.sessionId;
    if (sid == null) return;
    _refSearchDebounce?.cancel();
    final revision = ++_refSearchRevision;
    bool current() => mounted && revision == _refSearchRevision && sid == _session?.sessionId;
    setState(() {
      _manualRefResults = [];
      _searchingRef = q.trim().isNotEmpty;
    });
    if (q.trim().isEmpty) return;
    _refSearchDebounce = Timer(const Duration(milliseconds: 240), () async {
      if (!current()) return;
      try {
        final hits = await ref
            .read(addressMatcherServiceProvider)
            .searchReference(sessionId: sid, query: q.trim(), limit: 25);
        if (current()) {
          setState(() {
            _manualRefResults = hits;
            _searchingRef = false;
          });
        }
      } catch (_) {
        if (current()) setState(() => _searchingRef = false);
      }
    });
  }

  // ── Ключи ИИ и DaData в Keychain / Keystore ──────────────────────────────

  static String _cleanKeyInput(String raw) {
    var s = raw.trim().replaceAll('"', '').replaceAll("'", '').trim();
    if (s.isEmpty) return '';
    if (s.contains('=')) {
      final idx = s.indexOf('=');
      final left = s.substring(0, idx).trim();
      if (RegExp(r'^[A-Z0-9_]+$').hasMatch(left)) {
        s = s.substring(idx + 1).trim();
      }
    }
    s = s.replaceFirst(
      RegExp(r'^(authorization|x-secret)\s*:\s*', caseSensitive: false),
      '',
    );
    s = s.replaceFirst(
      RegExp(r'^(token|bearer)\s+', caseSensitive: false),
      '',
    );
    final dashIdx = s.indexOf(' —');
    if (dashIdx > 0) {
      s = s.substring(0, dashIdx).trim();
    }
    return s.replaceAll('"', '').replaceAll("'", '').trim();
  }

  bool get _isRemoteBackend {
    final host = (Uri.tryParse(AppConstants.baseUrl)?.host ?? '').toLowerCase();
    return host.isNotEmpty && host != '127.0.0.1' && host != 'localhost';
  }

  bool _isLoopbackUrl(String url) {
    final low = url.trim().toLowerCase();
    return low.contains('127.0.0.1') || low.contains('localhost');
  }

  bool get _hasUnsavedDaDataChanges {
    final curMax =
        _maxCallsCtrl.text.trim().isEmpty ? '200' : _maxCallsCtrl.text.trim();
    return _cleanKeyInput(_dadataKeyCtrl.text) != _savedDadataKey ||
        _cleanKeyInput(_dadataSecretCtrl.text) != _savedDadataSecret ||
        _dadataMode != _savedDadataMode ||
        curMax != _savedMaxCalls;
  }

  bool get _hasUnsavedLlmChanges =>
      _cleanKeyInput(_llmKeyCtrl.text) != _savedLlmKey ||
      _llmUrlCtrl.text.trim() != _savedLlmUrl ||
      _llmModelCtrl.text.trim() != _savedLlmModel;

  bool get _hasAnyIntegrationConfigured =>
      _llmKeySavedLocally || _llmServerConfigured || _dadataKeysSavedLocally;

  Future<void> _saveDaDataCredentialsLocally() async {
    final cleanDdKey = _cleanKeyInput(_dadataKeyCtrl.text);
    final cleanDdSecret = _cleanKeyInput(_dadataSecretCtrl.text);
    final cleanMaxCalls = _maxCallsCtrl.text.trim().isEmpty
        ? '200'
        : _maxCallsCtrl.text.trim();
    _dadataKeyCtrl.text = cleanDdKey;
    _dadataSecretCtrl.text = cleanDdSecret;
    _maxCallsCtrl.text = cleanMaxCalls;

    await ref
        .read(secureStorageServiceProvider)
        .saveAddressMatcherDaDataCredentials(
          dadataApiKey: cleanDdKey,
          dadataSecretKey: cleanDdSecret,
          dadataMode: _dadataMode,
          maxApiCalls: cleanMaxCalls,
        );
    if (!mounted) return;
    setState(() {
      _savedDadataKey = cleanDdKey;
      _savedDadataSecret = cleanDdSecret;
      _savedDadataMode = _dadataMode;
      _savedMaxCalls = cleanMaxCalls;
      _dadataKeysSavedLocally = cleanDdKey.isNotEmpty;
      if (cleanDdKey.isNotEmpty) _useDadata = true;
    });
    _showSnack('Ключи DaData сохранены на устройстве');
  }

  Future<void> _deleteDaDataKeysLocally() async {
    await ref.read(secureStorageServiceProvider).clearAddressMatcherDaDataKeys();
    if (!mounted) return;
    _dadataKeyCtrl.clear();
    _dadataSecretCtrl.clear();
    setState(() {
      _savedDadataKey = '';
      _savedDadataSecret = '';
      _dadataKeysSavedLocally = false;
      _dadataTestOk = null;
      _dadataTestMessage = null;
      _useDadata = false;
    });
    _showSnack('Ключи DaData удалены с устройства');
  }

  Future<void> _saveLlmCredentialsLocally() async {
    final cleanLlmKey = _cleanKeyInput(_llmKeyCtrl.text);
    final cleanLlmUrl = _llmUrlCtrl.text.trim();
    final cleanLlmModel = _llmModelCtrl.text.trim();
    final effectiveUrl =
        cleanLlmUrl.isNotEmpty ? cleanLlmUrl : _defaultLlmUrl();
    final effectiveModel =
        cleanLlmModel.isNotEmpty ? cleanLlmModel : 'qwen2.5:7b';
    _llmKeyCtrl.text = cleanLlmKey;
    _llmUrlCtrl.text = effectiveUrl;
    _llmModelCtrl.text = effectiveModel;

    await ref.read(secureStorageServiceProvider).saveAddressMatcherLlmCredentials(
          llmApiKey: cleanLlmKey,
          llmBaseUrl: effectiveUrl,
          llmModel: effectiveModel,
        );
    if (!mounted) return;
    setState(() {
      _savedLlmKey = cleanLlmKey;
      _savedLlmUrl = effectiveUrl;
      _savedLlmModel = effectiveModel;
      _llmKeySavedLocally = cleanLlmKey.isNotEmpty;
      if (cleanLlmKey.isNotEmpty) _useLlm = true;
    });
    _showSnack('Ключ нейросети сохранён на устройстве');
  }

  Future<void> _deleteLlmKeyLocally() async {
    await ref.read(secureStorageServiceProvider).clearAddressMatcherLlmKey();
    if (!mounted) return;
    _llmKeyCtrl.clear();
    setState(() {
      _savedLlmKey = '';
      _llmKeySavedLocally = false;
      _llmTestOk = null;
      _llmTestMessage = null;
      _llmAvailableModels = [];
      _useLlm = false;
    });
    _showSnack('Ключ нейросети удалён с устройства');
  }

  Future<void> _testLlmCredentials() async {
    if (_testingLlm) return;
    final cleanKey = _cleanKeyInput(_llmKeyCtrl.text);
    _llmKeyCtrl.text = cleanKey;
    final url = _llmUrlCtrl.text.trim();
    setState(() {
      _testingLlm = true;
      _llmTestOk = null;
      _llmTestMessage = null;
    });
    try {
      final res = await ref
          .read(addressMatcherServiceProvider)
          .testLlmConnection(
            llmBaseUrl: url,
            llmApiKey: cleanKey,
            llmModel: _llmModelCtrl.text.trim(),
          );
      if (!mounted) return;
      final ok = res['ok'] == true;
      final models = ((res['available_models'] as List?) ?? const [])
          .map((e) => e.toString())
          .where((e) => e.isNotEmpty)
          .toList();
      var err = (res['error'] as String?)?.trim() ?? '';
      if (!ok && _isRemoteBackend && _isLoopbackUrl(url)) {
        final host = Uri.tryParse(AppConstants.baseUrl)?.host ?? 'сервер';
        err = '$err\nСервер $host не видит 127.0.0.1 этого ПК — используйте шлюз https://$host/ollama/v1.';
      }
      setState(() {
        _llmTestOk = ok;
        _llmAvailableModels = models;
        _llmTestMessage = ok
            ? 'Подключение успешно · доступно моделей: ${models.length}'
            : (err.isNotEmpty ? err : 'Не удалось подключиться');
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _llmTestOk = false;
          _llmTestMessage = 'Ошибка проверки: ${_errText(e)}';
        });
      }
    } finally {
      if (mounted) setState(() => _testingLlm = false);
    }
  }

  Future<void> _testDaDataCredentials() async {
    if (_testingDaData) return;
    final cleanDdKey = _cleanKeyInput(_dadataKeyCtrl.text);
    final cleanDdSecret = _cleanKeyInput(_dadataSecretCtrl.text);
    _dadataKeyCtrl.text = cleanDdKey;
    _dadataSecretCtrl.text = cleanDdSecret;
    setState(() {
      _testingDaData = true;
      _dadataTestOk = null;
      _dadataTestMessage = null;
    });
    try {
      final res = await ref
          .read(addressMatcherServiceProvider)
          .testDaDataConnection(
            dadataApiKey: cleanDdKey,
            dadataSecretKey: cleanDdSecret,
            dadataMode: _dadataMode,
          );
      if (!mounted) return;
      final addr = (res['result'] ?? '').toString();
      setState(() {
        _dadataTestOk = true;
        _dadataTestMessage = addr.isNotEmpty
            ? 'Подключение успешно ($_dadataMode): $addr'
            : 'Подключение DaData подтверждено ($_dadataMode)';
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _dadataTestOk = false;
          _dadataTestMessage = 'Ошибка DaData: ${_errText(e)}';
        });
      }
    } finally {
      if (mounted) setState(() => _testingDaData = false);
    }
  }

  Future<void> _revokeAiConsent(String provider) async {
    await ref.read(secureStorageServiceProvider).setAiDataConsent(provider, false);
    if (!mounted) return;
    setState(() {
      if (provider == 'dadata') {
        _dadataConsentGranted = false;
      } else {
        _llmConsentGranted = false;
      }
    });
    _showSnack(
      provider == 'dadata'
          ? 'Согласие на передачу адресов в DaData отозвано'
          : 'Согласие на передачу адресов в ИИ отозвано',
    );
  }

  void _openSettingsSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      constraints: const BoxConstraints(maxWidth: 740),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetCtx) => FractionallySizedBox(
        heightFactor: 0.9,
        child: StatefulBuilder(
          builder: (_, setSheetState) {
            void refreshSheet() {
              if (sheetCtx.mounted) setSheetState(() {});
            }

            _activeSettingsSheetRefresh = refreshSheet;

            Future<void> wrap(Future<void> Function() fn) async {
              refreshSheet();
              await fn();
              refreshSheet();
            }

            return AlgorithmSettingsSheet(
              dadataKeyCtrl: _dadataKeyCtrl,
              dadataSecretCtrl: _dadataSecretCtrl,
              maxCallsCtrl: _maxCallsCtrl,
              dadataMode: _dadataMode,
              onDaDataModeChanged: (v) {
                setState(() => _dadataMode = v);
                refreshSheet();
              },
              useDadata: _useDadata,
              onUseDaDataChanged: (v) {
                setState(() => _useDadata = v);
                refreshSheet();
              },
              dadataKeysSavedLocally: _dadataKeysSavedLocally,
              hasUnsavedDaDataChanges: _hasUnsavedDaDataChanges,
              testingDaData: _testingDaData,
              dadataTestOk: _dadataTestOk,
              dadataTestMessage: _dadataTestMessage,
              onSaveDaData: () => wrap(_saveDaDataCredentialsLocally),
              onTestDaData: () => wrap(_testDaDataCredentials),
              onDeleteDaData: () => wrap(_deleteDaDataKeysLocally),
              llmUrlCtrl: _llmUrlCtrl,
              llmModelCtrl: _llmModelCtrl,
              llmKeyCtrl: _llmKeyCtrl,
              useLlm: _useLlm,
              onUseLlmChanged: (v) {
                setState(() => _useLlm = v);
                refreshSheet();
              },
              llmKeySavedLocally: _llmKeySavedLocally,
              llmServerConfigured: _llmServerConfigured,
              hasUnsavedLlmChanges: _hasUnsavedLlmChanges,
              testingLlm: _testingLlm,
              llmTestOk: _llmTestOk,
              llmTestMessage: _llmTestMessage,
              llmAvailableModels: _llmAvailableModels,
              onSaveLlm: () => wrap(_saveLlmCredentialsLocally),
              onTestLlm: () => wrap(_testLlmCredentials),
              onDeleteLlm: () => wrap(_deleteLlmKeyLocally),
              llmConsentGranted: _llmConsentGranted,
              dadataConsentGranted: _dadataConsentGranted,
              onRevokeAiConsent: (p) => wrap(() => _revokeAiConsent(p)),
              useLearnedRules: _useLearnedRules,
              onUseLearnedRulesChanged: (v) {
                setState(() => _useLearnedRules = v);
                refreshSheet();
              },
              rulesData: _rulesData,
              loadingRules: _loadingRules,
              onReloadRules: () => wrap(_loadRules),
              onAddAbbreviation: (a, e) => wrap(() => _addAbbreviation(a, e)),
              onDeleteAbbreviation: (a) => wrap(() => _deleteAbbreviation(a)),
              onDeleteStreetRule: (id) => wrap(() => _deleteStreetRule(id)),
              onParentChanged: () {
                if (mounted) setState(() {});
                refreshSheet();
              },
            );
          },
        ),
      ),
    ).whenComplete(() {
      _activeSettingsSheetRefresh = null;
    });
    _loadRules();
  }

  // ── Подтверждение запуска ИИ / DaData (без жаргона Cost Guard) ───────────

  Future<void> _openPulseCheck({String? resumeScope}) async {
    final sess = _session;
    if (sess == null || !sess.isCompleted || _launchingPulse) return;
    final service = ref.read(addressMatcherServiceProvider);
    final sid = sess.sessionId;
    // Смета и запуск используют один снимок галочек, даже если список обновился.
    final resumeSelection = resumeScope == 'selected';
    final marked = resumeSelection ? sess.pulseRowIds?.toSet() : _selectedRowIds;
    if (marked == null || (resumeSelection && marked.isEmpty)) return;
    final selected = List<int>.unmodifiable(marked.toList()..sort());
    final visible = {
      if (!_loadingResults &&
          _reviewViewMode == 'table' &&
          !_pulseOnly &&
          _resultsFilter != 'UNMATCHED_REF')
        for (final item in _resultsItems) item.rowIndex,
    };
    final visibleSelected = List<int>.unmodifiable(
      selected.where(visible.contains),
    );
    final launch = await showDialog<PulseAddressLaunch>(
      context: context,
      builder: (context) => PulseAddressDialog(
        initialThreshold: sess.pulseThreshold,
        selectedRowIds: selected,
        visibleSelectedRowIds: visibleSelected,
        resumeScope: resumeScope,
        stats: sess.stats,
        estimate: (scope, value, rowIds) => service.estimateEnrichment(
          sessionId: sid,
          provider: 'pulse',
          scope: scope,
          pulseThreshold: value,
          rowIds: rowIds,
        ),
        errorText: _errText,
      ),
    );
    if (launch == null ||
        !mounted ||
        _session?.sessionId != sid ||
        _session?.isCompleted != true ||
        _launchingPulse) {
      return;
    }
    setState(() => _launchingPulse = true);
    try {
      await service.startEnrichment(
        sessionId: sid,
        provider: 'pulse',
        scope: launch.scope,
        pulseThreshold: launch.threshold,
        rowIds: launch.rowIds,
        maxApiCalls: launch.maxApiCalls,
      );
      if (!mounted || _session?.sessionId != sid) return;
      setState(() {
        _dismissedPartialBanner = true;
        _quickEditItem = null;
        _exportSchema = null;
      });
      _beginPollingSession(sid);
    } on PulseScopeNotConfirmed {
      if (!mounted || _session?.sessionId != sid) return;
      _showSnack(
        'Сервер не подтвердил режим проверки Pulse AI. Обновляем состояние сверки.',
        isError: true,
      );
      // Запрос уже отправлен. Проверяем состояние без повторного запуска.
      _beginPollingSession(sid);
    } catch (e) {
      if (mounted) {
        _showSnack('Pulse AI не запустился. ${_errText(e)}', isError: true);
      }
    } finally {
      if (mounted) setState(() => _launchingPulse = false);
    }
  }

  Future<void> _openAiOrDaDataPicker({String? initialScope}) async {
    final hasLlm = _llmKeySavedLocally || _llmServerConfigured;
    final hasDd = _dadataKeysSavedLocally;
    if (hasLlm && !hasDd) {
      await _openLaunchConfirmDialog('llm', initialScope: initialScope);
      return;
    }
    if (hasDd && !hasLlm) {
      await _openLaunchConfirmDialog('dadata', initialScope: initialScope);
      return;
    }
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Как проверить адреса?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: IosSquircleIcon(
                icon: Icons.auto_awesome_rounded,
                color: AppTheme.accent(ctx),
              ),
              title: const Text('Через нейросеть (ИИ)'),
              subtitle: Text(
                hasLlm
                    ? 'Модель: ${_llmModelCtrl.text.trim()}'
                    : 'Нужно указать ключ в настройках',
              ),
              onTap: () => Navigator.pop(ctx, 'llm'),
            ),
            ListTile(
              leading: IosSquircleIcon(
                icon: Icons.place_rounded,
                color: AppTheme.green(ctx),
              ),
              title: const Text('Через DaData'),
              subtitle: Text(
                hasDd
                    ? 'Режим: $_dadataMode'
                    : 'Нужно указать ключ в настройках',
              ),
              onTap: () => Navigator.pop(ctx, 'dadata'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Отмена'),
          ),
        ],
      ),
    );
    if (choice != null && mounted) {
      await _openLaunchConfirmDialog(choice, initialScope: initialScope);
    }
  }

  Future<void> _openLaunchConfirmDialog(
    String provider, {
    String? initialScope,
  }) async {
    final sess = _session;
    final sid = sess?.sessionId;
    if (sid == null || sess == null) return;

    // App Store Review Guideline 5.1.2(i): перед первой передачей адресов
    // внешнему ИИ / DaData запрашиваем явное согласие пользователя.
    final storage = ref.read(secureStorageServiceProvider);
    final hasConsent = await storage.getAiDataConsent(provider);
    if (!mounted) return;
    if (!hasConsent) {
      final allowed = await showAiDataConsentDialog(
        context,
        provider: provider,
        endpointDisplay: _llmUrlCtrl.text.trim(),
        modelName: _llmModelCtrl.text.trim(),
      );
      if (!mounted) return;
      if (!allowed) {
        _showSnack(
          'Передача данных отменена. Локальная сверка адресов работает без ограничений.',
        );
        return;
      }
      await storage.setAiDataConsent(provider, true);
      if (!mounted) return;
      setState(() {
        if (provider == 'dadata') {
          _dadataConsentGranted = true;
        } else {
          _llmConsentGranted = true;
        }
      });
    }

    final maxCalls = int.tryParse(_maxCallsCtrl.text.trim()) ?? 200;
    if (provider == 'llm' && _llmKeyCtrl.text.trim().isEmpty) {
      final stored = await ref
          .read(secureStorageServiceProvider)
          .getAddressMatcherCredentials();
      if (!mounted) return;
      if (stored.hasLlmKey) _llmKeyCtrl.text = stored.llmApiKey;
    }

    var selectedScope = initialScope ??
        (sess.stats.disputedRemaining > 0 ? 'disputed' : 'below_100');

    Future<EnrichmentEstimate> fetchEstimate(String scope) =>
        ref.read(addressMatcherServiceProvider).estimateEnrichment(
              sessionId: sid,
              provider: provider,
              scope: scope,
              dadataMode: _dadataMode,
              llmBaseUrl: _llmUrlCtrl.text.trim(),
              llmModel: _llmModelCtrl.text.trim(),
              maxApiCalls: maxCalls,
            );

    try {
      var est = await fetchEstimate(selectedScope);
      if (!mounted) return;
      var loadingEstimate = false;

      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setDialogState) {
            Future<void> changeScope(String nextScope) async {
              if (nextScope == selectedScope) return;
              setDialogState(() {
                selectedScope = nextScope;
                loadingEstimate = true;
              });
              try {
                final updated = await fetchEstimate(nextScope);
                if (ctx.mounted) {
                  setDialogState(() {
                    est = updated;
                    loadingEstimate = false;
                  });
                }
              } catch (e) {
                if (ctx.mounted) {
                  setDialogState(() => loadingEstimate = false);
                }
                if (mounted) {
                  _showSnack('Ошибка расчёта сметы: ${_errText(e)}',
                      isError: true);
                }
              }
            }

            return AlertDialog(
              title: Text(
                provider == 'llm'
                    ? 'Подтверждение запуска нейросети'
                    : 'Подтверждение запуска DaData',
              ),
              content: SizedBox(
                width: 460,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Какие строки проверить:',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 6),
                      RadioGroup<String>(
                        groupValue: selectedScope,
                        onChanged: (v) {
                          if (v != null && !loadingEstimate) changeScope(v);
                        },
                        child: Column(
                          children: [
                            RadioListTile<String>(
                              key: const ValueKey('enrich_scope_disputed'),
                              value: 'disputed',
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              title: const Text(
                                'Только спорные',
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              subtitle: Text(
                                'Спорные (${sess.stats.disputedRemaining}) и пограничные',
                                style: const TextStyle(fontSize: 11.5),
                              ),
                            ),
                            RadioListTile<String>(
                              key: const ValueKey('enrich_scope_below_100'),
                              value: 'below_100',
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              title: const Text(
                                'Все без 100% совпадения (< 100%)',
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              subtitle: Text(
                                'Спорные + авто-совпадения 95–99% (${sess.stats.autoImperfect}) для перепроверки',
                                style: const TextStyle(fontSize: 11.5),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Divider(height: 16),
                      if (loadingEstimate)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 14),
                          child: Row(
                            children: [
                              SizedBox(
                                width: 16,
                                height: 16,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              ),
                              SizedBox(width: 10),
                              Text('Считаем количество строк и запросов...'),
                            ],
                          ),
                        )
                      else ...[
                        Text(
                          selectedScope == 'below_100'
                              ? 'Строк без 100% совпадения к проверке: ${est.grayZoneTotal}'
                              : 'Спорных адресов к проверке: ${est.grayZoneTotal}',
                        ),
                        Text(
                            'Уже проверено ранее (бесплатно): ${est.cachedCount}'),
                        Text(
                            'Будет отправлено запросов: ${est.estimatedRequests}'),
                        const SizedBox(height: 6),
                        Text(
                          est.estimatedCostRub <= 0
                              ? 'Ориентировочная стоимость: бесплатно'
                              : 'Ориентировочная стоимость: ~${est.estimatedCostRub.toStringAsFixed(2)} ₽',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Лимит запросов за запуск: ${est.maxApiCalls}',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: est.exceedsLimit
                                ? AppTheme.orange(ctx)
                                : Theme.of(ctx)
                                    .colorScheme
                                    .onSurface
                                    .withAlpha(165),
                          ),
                        ),
                        if (est.exceedsLimit)
                          Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Text(
                              'Будут обработаны первые ${est.maxApiCalls} запросов — остальные можно продолжить следующим запуском.',
                              style: TextStyle(
                                color: AppTheme.orange(ctx),
                                fontSize: 12,
                              ),
                            ),
                          ),
                      ],
                      const SizedBox(height: 10),
                      if (provider == 'llm' &&
                          _llmKeyCtrl.text.trim().isEmpty &&
                          !_llmServerConfigured)
                        TextField(
                          controller: _llmKeyCtrl,
                          obscureText: true,
                          decoration: const InputDecoration(
                            labelText: 'API-ключ нейросети',
                            isDense: true,
                          ),
                        ),
                      if (provider == 'dadata' &&
                          _dadataKeyCtrl.text.trim().isEmpty) ...[
                        TextField(
                          controller: _dadataKeyCtrl,
                          obscureText: true,
                          decoration: const InputDecoration(
                            labelText: 'DaData API Token',
                            isDense: true,
                          ),
                        ),
                        if (_dadataMode == 'clean') ...[
                          const SizedBox(height: 8),
                          TextField(
                            controller: _dadataSecretCtrl,
                            obscureText: true,
                            decoration: const InputDecoration(
                              labelText: 'DaData Secret Key',
                              isDense: true,
                            ),
                          ),
                        ],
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
                  onPressed: (loadingEstimate || est.grayZoneTotal == 0)
                      ? null
                      : () => Navigator.pop(ctx, true),
                  child: const Text('Запустить проверку'),
                ),
              ],
            );
          },
        ),
      );

      if (confirmed != true || !mounted) return;

      await ref.read(addressMatcherServiceProvider).startEnrichment(
            sessionId: sid,
            provider: provider,
            scope: selectedScope,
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
        _showSnack('Ошибка запуска: ${_errText(e)}', isError: true);
      }
    }
  }

  // ── Словарь, правила и экспорт .xlsx ─────────────────────────────────────

  Future<void> _loadRules() async {
    setState(() => _loadingRules = true);
    _activeSettingsSheetRefresh?.call();
    try {
      final data = await ref.read(addressMatcherServiceProvider).getRules();
      if (mounted) {
        setState(() {
          _rulesData = data;
          _loadingRules = false;
        });
        _activeSettingsSheetRefresh?.call();
      }
    } catch (_) {
      if (mounted) {
        setState(() => _loadingRules = false);
        _activeSettingsSheetRefresh?.call();
      }
    }
  }

  Future<void> _addAbbreviation(String abbr, String exp) async {
    final key = abbr.trim().toLowerCase().replaceAll('ё', 'е').replaceFirst(RegExp(r'\.+$'), '');
    final previous = _rulesData?.customAbbreviations
        .where((item) => item.abbr == key)
        .firstOrNull;
    try {
      await ref
          .read(addressMatcherServiceProvider)
          .upsertAbbreviation(abbr, exp, ifUnmodifiedSince: previous?.updatedAt);
      await _loadRules();
      if (!mounted) return;
      _showSnack('Сокращение «$abbr → $exp» добавлено');
    } catch (e) {
      if (!mounted) return;
      _showSnack('Ошибка: ${_errText(e)}', isError: true);
      if (e is DioException && e.response?.statusCode == 409) {
        await _loadRules();
      }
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

  int _countSelectedExportRows(MatcherStats st) {
    if (_exportSelectedStatuses.length >= _allExportCategories.length) {
      return st.total;
    }
    var sum = 0;
    if (_exportSelectedStatuses.contains('AUTO')) sum += st.auto;
    if (_exportSelectedStatuses.contains('MANUAL')) sum += st.manual;
    if (_exportSelectedStatuses.contains('CUSTOM_TEXT')) sum += st.customText;
    if (_exportSelectedStatuses.contains('DISPUTED')) {
      sum += st.disputedRemaining;
    }
    if (_exportSelectedStatuses.contains('NOT_FOUND')) sum += st.notFound;
    if (_exportSelectedStatuses.contains('NO_ADDRESS_DATA')) {
      sum += st.noAddressData;
    }
    return sum;
  }

  void _setCurrentStep(int step) {
    setState(() => _currentStep = step);
    if (step == 1 && _session?.isCompleted == true) {
      _workspaceFocusNode.requestFocus();
    } else if (step == 2 && _session?.isCompleted == true) {
      _loadExportSchema();
    }
  }

  Future<void> _loadExportSchema({bool forceReload = false}) async {
    final sess = _session;
    if (sess == null || !sess.isCompleted) return;
    if (_loadingExportSchema && !forceReload) return;

    // После выбора подсказки обновляем данные предпросмотра, сохраняя
    // столбцы, которые пользователь включил или скрыл в этой сессии.
    final isNewSession = _exportSchemaSessionId != sess.sessionId;
    setState(() {
      _loadingExportSchema = true;
      _exportSchemaError = null;
    });
    try {
      final data = await ref
          .read(addressMatcherServiceProvider)
          .getExportSchema(sess.sessionId);
      if (!mounted || _session?.sessionId != sess.sessionId) return;
      setState(() {
        _exportSchema = data;
        _exportSchemaSessionId = sess.sessionId;
        _loadingExportSchema = false;
        if (isNewSession) {
          _exportPutRefFirst = false;
          _applyExportPresetState(
            data,
            data.hasReferenceIdentifiers
                ? ExportPreset.linkWithIds
                : ExportPreset.standard,
          );
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingExportSchema = false;
        _exportSchemaError = _errText(e);
      });
    }
  }

  Future<void> _attachServerDbForExport() async {
    final sess = _session;
    if (sess == null || !sess.isCompleted || _attachingServerDb) return;
    setState(() => _attachingServerDb = true);
    try {
      final updated = await ref
          .read(addressMatcherServiceProvider)
          .attachServerDbToSession(sess.sessionId);
      if (!mounted || _session?.sessionId != sess.sessionId) return;
      setState(() {
        _exportSchema = updated;
        _exportSchemaSessionId = sess.sessionId;
        _attachingServerDb = false;
        _applyExportPresetState(
          updated,
          updated.hasReferenceIdentifiers
              ? ExportPreset.linkWithIds
              : ExportPreset.standard,
        );
      });
      _showSnack(
        'Подтянуто из базы сервера: найдено соответствий — ${updated.serverDbMatchedCount}',
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _attachingServerDb = false);
      _showSnack('Не удалось подтянуть данные из базы: ${_errText(e)}',
          isError: true);
    }
  }

  void _applyExportPresetState(ExportSchemaData schema, ExportPreset preset) {
    final allSrc = schema.sourceColumns.map((c) => c.key).toList();
    final allRes = schema.resultColumns.map((c) => c.key).toList();
    final allRef = schema.referenceColumns.map((c) => c.key).toList();
    final idRef = schema.identifierReferenceColumns.map((c) => c.key).toList();

    _exportPreset = preset;
    switch (preset) {
      case ExportPreset.linkWithIds:
        _exportSourceCols = allSrc;
        _exportResultCols = schema.linkResultKeys;
        _exportRefCols = idRef.isNotEmpty ? idRef : allRef;
      case ExportPreset.standard:
        _exportSourceCols = allSrc;
        _exportResultCols = allRes;
        _exportRefCols = <String>[];
      case ExportPreset.allData:
        _exportSourceCols = allSrc;
        _exportResultCols = allRes;
        _exportRefCols = allRef;
    }
  }

  ExportPreset? _detectExportPreset(ExportSchemaData schema) {
    bool sameSet(List<String> a, List<String> b) =>
        a.length == b.length && a.toSet().containsAll(b);

    final allSrc = schema.sourceColumns.map((c) => c.key).toList();
    final allRes = schema.resultColumns.map((c) => c.key).toList();
    final allRef = schema.referenceColumns.map((c) => c.key).toList();
    final idRef = schema.identifierReferenceColumns.map((c) => c.key).toList();
    final effLinkRef = idRef.isNotEmpty ? idRef : allRef;

    if (sameSet(_exportSourceCols, allSrc) &&
        sameSet(_exportResultCols, schema.linkResultKeys) &&
        sameSet(_exportRefCols, effLinkRef)) {
      return ExportPreset.linkWithIds;
    }
    if (sameSet(_exportSourceCols, allSrc) &&
        sameSet(_exportResultCols, allRes) &&
        _exportRefCols.isEmpty) {
      return ExportPreset.standard;
    }
    if (sameSet(_exportSourceCols, allSrc) &&
        sameSet(_exportResultCols, allRes) &&
        sameSet(_exportRefCols, allRef)) {
      return ExportPreset.allData;
    }
    return null;
  }

  List<String> _toggleInOrderedKeys(
    List<String> current,
    String key,
    List<ExportColumnMeta> masterOrder,
  ) {
    final next = current.toSet();
    if (next.contains(key)) {
      next.remove(key);
    } else {
      next.add(key);
    }
    return [
      for (final col in masterOrder)
        if (next.contains(col.key)) col.key,
    ];
  }

  Future<void> _exportXlsx() async {
    final sess = _session;
    if (sess == null || !sess.isCompleted) return;

    final rem = sess.stats.disputedRemaining;
    if (rem > 0 && _exportSelectedStatuses.contains('DISPUTED')) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Остались непроверенные адреса'),
          content: Text(
            'В отчёте останутся адреса со статусом «Спорный» ($rem). '
            'Скачать файл без их ручной проверки?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Вернуться к проверке'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Скачать как есть'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }

    setState(() {
      _exporting = true;
      _exportProgress = null;
    });
    try {
      final allSelected =
          _exportSelectedStatuses.length >= _allExportCategories.length;
      final onlyStatuses =
          allSelected ? null : _exportSelectedStatuses.toList();
      final svc = ref.read(addressMatcherServiceProvider);
      final File file;
      if (kIsWeb && widget.fileSaveOverride == null) {
        final ({Uint8List bytes, String fileName}) exported;
        if (_exportSchema != null) {
          exported = await svc.exportXlsxWithConfigBytes(
            sessionId: sess.sessionId,
            config: ExportConfigPayload(
              sourceColumns: List<String>.from(_exportSourceCols),
              resultColumns: List<String>.from(_exportResultCols),
              referenceColumns: List<String>.from(_exportRefCols),
              putReferenceFirst: _exportPutRefFirst,
              onlyStatuses: onlyStatuses,
              highlight: _exportColorHighlight,
              includeSummary: _exportIncludeSummary,
              includeUnmatchedReference: _exportIncludeUnmatchedRef,
            ),
            onReceiveProgress: (received, total) {
              if (!mounted) return;
              if (total > 0) {
                setState(
                  () => _exportProgress = (received / total).clamp(0.0, 1.0),
                );
              }
            },
          );
        } else {
          exported = await svc.exportXlsxBytes(
            sessionId: sess.sessionId,
            colorHighlight: _exportColorHighlight,
            includeSummary: _exportIncludeSummary,
            includeUnmatchedReference: _exportIncludeUnmatchedRef,
            onlyStatuses: onlyStatuses,
            onReceiveProgress: (received, total) {
              if (!mounted) return;
              if (total > 0) {
                setState(
                  () => _exportProgress = (received / total).clamp(0.0, 1.0),
                );
              }
            },
          );
        }
        await FileExportHelper.exportBytes(
          bytes: exported.bytes,
          fileName: exported.fileName,
          mimeType:
              'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
          subject: 'Результат сравнения адресов',
        );
        if (mounted) {
          _showSnack('Отчёт скачан: ${exported.fileName}');
        }
        return;
      }

      if (_exportSchema != null) {
        file = await svc.exportXlsxWithConfig(
          sessionId: sess.sessionId,
          config: ExportConfigPayload(
            sourceColumns: List<String>.from(_exportSourceCols),
            resultColumns: List<String>.from(_exportResultCols),
            referenceColumns: List<String>.from(_exportRefCols),
            putReferenceFirst: _exportPutRefFirst,
            onlyStatuses: onlyStatuses,
            highlight: _exportColorHighlight,
            includeSummary: _exportIncludeSummary,
            includeUnmatchedReference: _exportIncludeUnmatchedRef,
          ),
          onReceiveProgress: (received, total) {
            if (!mounted) return;
            if (total > 0) {
              setState(
                () => _exportProgress = (received / total).clamp(0.0, 1.0),
              );
            }
          },
        );
      } else {
        file = await svc.exportXlsx(
          sessionId: sess.sessionId,
          colorHighlight: _exportColorHighlight,
          includeSummary: _exportIncludeSummary,
          includeUnmatchedReference: _exportIncludeUnmatchedRef,
          onlyStatuses: onlyStatuses,
          onReceiveProgress: (received, total) {
            if (!mounted) return;
            if (total > 0) {
              setState(
                () => _exportProgress = (received / total).clamp(0.0, 1.0),
              );
            }
          },
        );
      }
      final fileName = p.basename(file.path);
      final savedPath = widget.fileSaveOverride != null
          ? await widget.fileSaveOverride!(file, fileName)
          : await FileExportHelper.exportFile(
              sourceFile: file,
              fileName: fileName,
              mimeType:
                  'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
              subject: 'Результат сравнения адресов',
            );
      if (mounted) {
        final isDesktop = !kIsWeb &&
            (defaultTargetPlatform == TargetPlatform.macOS ||
                defaultTargetPlatform == TargetPlatform.windows ||
                defaultTargetPlatform == TargetPlatform.linux);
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
        _showSnack('Ошибка выгрузки: ${_errText(e)}', isError: true);
      }
    } finally {
      if (mounted) {
        setState(() {
          _exporting = false;
          _exportProgress = null;
        });
      }
    }
  }

  // ── Защита горячих клавиш (никогда не перехватывают ввод текста!) ────────

  bool _isEditingTextField() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    if (ctx.widget is EditableText) return true;
    return ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  KeyEventResult _handleStep2KeyEvent(FocusNode node, KeyEvent event) {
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

    if (_reviewViewMode != 'card' ||
        _moderationQueue.isEmpty ||
        hasCtrlOrMeta ||
        hw.isAltPressed) {
      return KeyEventResult.ignored;
    }

    final current =
        _moderationQueue[_moderationIndex.clamp(0, _moderationQueue.length - 1)];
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

  void _showSnack(
    String msg, {
    bool isError = false,
    bool showUndo = false,
  }) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor:
            isError ? AppTheme.red(context) : null,
        behavior: SnackBarBehavior.floating,
        action: showUndo
            ? SnackBarAction(
                label: 'Отменить',
                onPressed: _undoLastDecision,
              )
            : null,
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

  // ═════════════════════════════════════════════════════════════════════════
  // BUILD
  // ═════════════════════════════════════════════════════════════════════════

  @override
  Widget build(BuildContext context) {
    // При восстановлении сети автоматически докачиваем метаданные / возобновляем опрос
    // без сброса текущего шага и выбранных настроек пользователя.
    ref.listen<bool>(isOfflineProvider, (prev, next) {
      if (prev == true && next == false && mounted) {
        if (_summary == null && !_loadingMeta) {
          _initLoad();
        }
        final activeSess = _session;
        _triggerActiveSessionPoll?.call();
        if (_currentStep == 2 &&
            activeSess?.isCompleted == true &&
            _exportSchema == null &&
            !_loadingExportSchema) {
          _loadExportSchema();
        }
      }
    });

    final hasSession = _session != null;
    final disputedRem = _session?.stats.disputedRemaining ?? 0;
    final compact = MediaQuery.sizeOf(context).width < 520;

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        surfaceTintColor: Colors.transparent,
        title: Text('Сравнение адресов', maxLines: 2,
            style: compact ? const TextStyle(fontSize: 17) : null),
        actions: [
          if (compact)
            IconButton(
              key: const ValueKey('open_settings_sheet_btn'),
              tooltip: 'Настройки и словарь',
              onPressed: _openSettingsSheet,
              icon: Badge(
                isLabelVisible: _hasAnyIntegrationConfigured,
                child: const Icon(Icons.settings_outlined),
              ),
            )
          else Padding(
            padding: const EdgeInsets.only(right: 6),
            child: TextButton.icon(
              key: const ValueKey('open_settings_sheet_btn'),
              onPressed: _openSettingsSheet,
              icon: Stack(
                clipBehavior: Clip.none,
                children: [
                  const Icon(Icons.settings_outlined, size: 19),
                  if (_hasAnyIntegrationConfigured)
                    Positioned(
                      right: -2,
                      top: -2,
                      child: Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          color: AppTheme.green(context),
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                ],
              ),
              label: const Text('Настройки и словарь'),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          if (compact)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: SegmentedButton<int>(
                showSelectedIcon: false,
                style: _segmentStyle(dense: true),
                segments: [
                  for (final (index, label) in const ['Списки', 'Проверка', 'Отчёт'].indexed)
                    ButtonSegment(
                      value: index,
                      enabled: index == 0 || hasSession,
                      label: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(index == 1 && disputedRem > 0 ? '2 · $disputedRem' : '${index + 1}'),
                          _compactSegmentLabel(label),
                        ],
                      ),
                    ),
                ],
                selected: {_currentStep},
                onSelectionChanged: (value) => _setCurrentStep(value.first),
              ),
            )
          else StepHeader(
            currentStep: _currentStep,
            hasSession: hasSession,
            remainingToCheck: disputedRem,
            onStepSelected: _setCurrentStep,
          ),
          Expanded(
            child: switch (_currentStep) {
              0 => _buildStep1Setup(),
              _ when _session != null && !_session!.isCompleted => ListView(
                  padding: const EdgeInsets.all(16),
                  children: [_buildSessionStatus(_session!)],
                ),
              1 => _buildStep2Review(),
              _ => _buildStep3Export(),
            },
          ),
        ],
      ),
    );
  }

  // ═════════════════════════════════════════════════════════════════════════
  // ШАГ 1: Выбор списков (минимум шума, максимум ясности)
  // ═════════════════════════════════════════════════════════════════════════

  Widget _localCompareButton() => ActionChip(
    key: const ValueKey('local_address_compare'),
    visualDensity: VisualDensity.compact,
    avatar: const Icon(Icons.offline_bolt_outlined, size: 17),
    label: const Text('Сверить на устройстве'),
    onPressed: () => Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => LocalAddressCompareScreen(
        filePickerOverride: widget.filePickerOverride,
        compareApartments: _matchMode == 'apartments',
      ),
    )),
  );

  Widget _compactSegmentLabel(String label) => FittedBox(
    fit: BoxFit.scaleDown,
    child: Text(label, maxLines: 1, style: const TextStyle(fontSize: 12)),
  );

  ButtonStyle _segmentStyle({bool dense = false}) {
    final colors = Theme.of(context).colorScheme;
    return SegmentedButton.styleFrom(
      padding: dense ? const EdgeInsets.symmetric(horizontal: 8, vertical: 5) : null,
      foregroundColor: colors.onSurface,
      selectedForegroundColor: colors.onSurface,
      selectedBackgroundColor: Color.alphaBlend(
        colors.primary.withAlpha(56),
        colors.surface,
      ),
    );
  }

  Widget _sessionLabel(MatcherSessionInfo session, TextStyle style) {
    return Text.rich(
      TextSpan(children: [
        TextSpan(text: '${session.sourceLabel} '),
        const WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: Icon(Icons.arrow_forward_rounded, size: 16),
        ),
        TextSpan(text: ' ${session.referenceLabel}'),
      ]),
      style: style,
      semanticsLabel: '${session.sourceLabel}, эталон ${session.referenceLabel}',
    );
  }

  Widget _buildStep1Setup() {
    final offline = ref.watch(isOfflineProvider);
    if (_loadingMeta || (offline && _summary == null)) {
      return ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text('Что проверяем', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 6),
          const Text('Сравните два списка CSV или XLSX либо проверьте адреса по сохранённым домам. Файлы останутся на устройстве.'),
          Align(alignment: Alignment.centerLeft, child: _localCompareButton()),
          if (_loadingMeta && !offline) const LinearProgressIndicator(),
          if (offline) const Text('Серверные проверки, DaData и ИИ будут доступны при подключении.'),
        ],
      );
    }
    final width = MediaQuery.sizeOf(context).width;
    final isWide = width >= 920;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);

    final isFileVsServer = (_source.kind == 'upload' &&
            _reference.isServerKind) ||
        (_source.isServerKind && _reference.kind == 'upload');
    final isTwoFiles = _source.kind == 'upload' && _reference.kind == 'upload';

    return ListView(
      padding: EdgeInsets.symmetric(
        horizontal: AppTheme.pageHorizontalPadding(width),
        vertical: 16,
      ),
      children: [
        // Пресеты выбора режима + выбор объекта сравнения (Дома / Квартиры)
        IosGlassCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Что сравниваем:',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: onSurface.withAlpha(185),
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: SegmentedButton<String>(
                  key: const ValueKey('match_mode_selector'),
                  style: _segmentStyle(),
                  segments: const [
                    ButtonSegment(
                      value: 'houses',
                      icon: Icon(Icons.apartment_rounded, size: 17),
                      label: Text('Дома (улица + дом)'),
                    ),
                    ButtonSegment(
                      value: 'apartments',
                      icon: Icon(Icons.door_front_door_outlined, size: 17),
                      label: Text('Квартиры (дом + кв.)'),
                    ),
                  ],
                  selected: {_matchMode},
                  onSelectionChanged: (sel) => _onMatchModeChanged(sel.first),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                _matchMode == 'apartments'
                    ? 'Номер квартиры берётся из отдельной колонки или из адреса. Без номера квартира не подтверждается автоматически.'
                    : 'Сравниваются адреса зданий (улица, дом, корпус/литера). Номера квартир игнорируются.',
                style: TextStyle(
                  fontSize: 11.5,
                  height: 1.3,
                  color: onSurface.withAlpha(155),
                ),
              ),
              const Divider(height: 20),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  ChoiceChip(
                    avatar: const Icon(Icons.compare_arrows_rounded, size: 17),
                    label: const Text('Файл ↔ База сервера'),
                    selected: isFileVsServer,
                    onSelected: (_) => _applyPreset('file_vs_server'),
                  ),
                  ChoiceChip(
                    avatar: const Icon(Icons.file_copy_outlined, size: 17),
                    label: const Text('Два файла Excel/CSV'),
                    selected: isTwoFiles,
                    onSelected: (_) => _applyPreset('two_files'),
                  ),
                  if (_summary?.templatesAvailable == true)
                    ActionChip(
                      avatar: const Icon(Icons.folder_special_outlined,
                          size: 17),
                      label: const Text('Открыть из Шаблонов'),
                      onPressed: () => _applyPreset('templates'),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              // Автономная сверка и настройки поиска
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  _localCompareButton(),
                  ActionChip(
                    visualDensity: VisualDensity.compact,
                    avatar: Icon(
                      Icons.bolt_rounded,
                      size: 15,
                      color: green,
                    ),
                    label: const Text(
                      'Локальный поиск',
                      style: TextStyle(fontSize: 12),
                    ),
                    onPressed: _openSettingsSheet,
                  ),
                  ActionChip(
                    visualDensity: VisualDensity.compact,
                    avatar: Icon(
                      (_llmKeySavedLocally || _llmServerConfigured)
                          ? Icons.auto_awesome_rounded
                          : Icons.tune_rounded,
                      size: 15,
                      color: (_llmKeySavedLocally || _llmServerConfigured)
                          ? green
                          : onSurface.withAlpha(140),
                    ),
                    label: Text(
                      (_llmKeySavedLocally || _llmServerConfigured)
                          ? 'Нейросеть подключена'
                          : (_dadataKeysSavedLocally
                              ? 'DaData подключена'
                              : 'ИИ / DaData не настроены'),
                      style: const TextStyle(fontSize: 12),
                    ),
                    onPressed: _openSettingsSheet,
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        // Две наглядные карточки + кнопка «Поменять местами» между ними
        if (isWide)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _buildSourceCard(isSource: true),
              ),
              Padding(
                padding: const EdgeInsets.only(top: 56, left: 8, right: 8),
                child: Column(
                  children: [
                    Tooltip(
                      message: 'Поменять местами',
                      child: FilledButton.tonal(
                        key: const ValueKey('swap_sides_btn'),
                        style: FilledButton.styleFrom(
                          shape: const CircleBorder(),
                          padding: const EdgeInsets.all(14),
                        ),
                        onPressed: _swapSides,
                        child: const Icon(Icons.swap_horiz_rounded, size: 22),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Поменять\nместами',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 11,
                        color: onSurface.withAlpha(145),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: _buildSourceCard(isSource: false),
              ),
            ],
          )
        else ...[
          _buildSourceCard(isSource: true),
          const SizedBox(height: 10),
          Center(
            child: OutlinedButton.icon(
              key: const ValueKey('swap_sides_btn'),
              onPressed: _swapSides,
              icon: const Icon(Icons.swap_vert_rounded, size: 18),
              label: const Text('Поменять местами'),
            ),
          ),
          const SizedBox(height: 10),
          _buildSourceCard(isSource: false),
        ],

        const SizedBox(height: 18),

        // Прогресс запущенной проверки или главная кнопка «Начать сравнение»
        if (_session?.isRunning == true)
          _buildSessionStatus(_session!)
        else
          SizedBox(
            height: 52,
            child: FilledButton.icon(
              key: const ValueKey('start_comparison_btn'),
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
                  : const Icon(Icons.play_arrow_rounded, size: 22),
              label: const Text(
                'Начать сравнение',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
            ),
          ),

        // Недавние проверки (до 8 последних — включая автосверки ГИС ЖКХ)
        if (_recentSessions.isNotEmpty) ...[
          const SizedBox(height: 24),
          const IosSectionHeader('Недавние проверки'),
          IosGlassCard(
            child: Column(
              children: [
                for (int i = 0; i < _recentSessions.take(8).length; i++) ...[
                  _buildRecentSessionTile(_recentSessions[i], accent, green),
                  if (i < _recentSessions.take(8).length - 1)
                    const Divider(height: 1),
                ],
              ],
            ),
          ),
        ],
        const SizedBox(height: 28),
      ],
    );
  }

  Widget _buildSourceCard({required bool isSource}) {
    final side = isSource ? _source : _reference;
    return SourceSelectorCard(
      isSource: isSource,
      isApartmentsMode: _matchMode == 'apartments',
      title: isSource ? 'Что проверяем' : 'С чем сравниваем (Эталон)',
      subtitle: isSource
          ? 'Все колонки этого списка сохранятся в итоговом Excel'
          : 'Правильные адреса, по которым выполняется сверка',
      icon: isSource
          ? Icons.fact_check_outlined
          : Icons.verified_outlined,
      iconColor: isSource ? AppTheme.accent(context) : AppTheme.green(context),
      side: side,
      serverDb: _summary?.serverDb,
      templatesAvailable: _summary?.templatesAvailable == true,
      uploading: isSource ? _uploadingSource : _uploadingRef,
      uploadProgress: isSource ? _uploadSourceProgress : _uploadRefProgress,
      onPickFile: () => _pickAndUploadFile(isSource: isSource),
      onSelectKind: (k) => _selectSideKind(isSource: isSource, nextKind: k),
      onSelectTemplateKey: (k) async {
        try {
          final info = await ref
              .read(addressMatcherServiceProvider)
              .inspectTemplate(k);
          if (!mounted) return;
          final built = MatcherSideState.fromFile(info, kind: 'template');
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
      onSelectServerScope: (v) async {
        setState(() {
          final upd = side.copyWith(serverScope: v, clearBoilerHouseId: true);
          if (isSource) {
            _source = upd;
          } else {
            _reference = upd;
          }
        });
        await _refreshServerPreview(isSource: isSource);
      },
      onSelectBoilerHouse: (bhId) async {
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
      onSideChanged: (upd) {
        setState(() {
          if (isSource) {
            _source = upd;
          } else {
            _reference = upd;
          }
        });
      },
    );
  }

  String _sessionStatusLabel(MatcherSessionInfo session) {
    if (session.isRunning) {
      return AddressMatcherLabels.stageLabel(session.stage);
    }
    return switch (session.status) {
      'failed' => 'Ошибка сравнения',
      'cancelled' => 'Сравнение отменено',
      _ => 'Сравнение остановлено',
    };
  }

  bool _hasStageCount(MatcherSessionInfo session) =>
      session.progressTotal > 0 &&
      !const {'init', 'pending', 'queued', 'saving'}.contains(session.stage) &&
      !(session.stage == 'loading' && session.progressCurrent == 0);

  Widget _buildSessionStatus(MatcherSessionInfo session) {
    final offline = ref.watch(isOfflineProvider);
    final waiting = session.isRunning && (offline || _pollError != null);
    final active = session.isRunning && !waiting;
    final queued = session.stage == 'queued';
    final showCount = _hasStageCount(session);
    final title = _sessionStatusLabel(session);
    final message = session.message.trim();
    final detail = queued && (message.isEmpty || message == 'В очереди на сверку')
        ? 'Сверка начнётся автоматически. Её можно открыть в «Недавних проверках».'
        : message;
    final count = '${session.progressCurrent} из ${session.progressTotal}';
    final color = session.status == 'failed'
        ? AppTheme.red(context)
        : waiting ? AppTheme.orange(context) : AppTheme.accent(context);
    return IosGlassCard(
      padding: const EdgeInsets.all(16),
      tintColor: color,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                waiting
                    ? Icons.cloud_off_outlined
                    : active
                        ? queued ? Icons.schedule : Icons.manage_search
                        : Icons.info_outline,
                size: 22,
                color: color,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  waiting ? 'Статус не обновлён' : title,
                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                ),
              ),
              if (active)
                TextButton.icon(
                  onPressed: _cancelRunningSession,
                  icon: const Icon(Icons.stop_circle_outlined, size: 18),
                  label: const Text('Отменить'),
                ),
            ],
          ),
          if (waiting) ...[
            Text(offline
                ? 'Нет связи. Проверим статус после подключения.'
                : _pollError!),
            if (!offline)
              TextButton(
                onPressed: _triggerActiveSessionPoll,
                child: const Text('Обновить статус'),
              ),
          ] else if (detail.isNotEmpty && detail != title) ...[
            const SizedBox(height: 4),
            Text(detail, style: Theme.of(context).textTheme.bodySmall),
          ],
          if (active && !queued) ...[
            const SizedBox(height: 10),
            LinearProgressIndicator(
              value: showCount ? session.progressFraction : null,
              borderRadius: BorderRadius.circular(4),
            ),
          ],
          if (active && showCount && !detail.contains(count)) ...[
            const SizedBox(height: 6),
            Text(
              'Обработано $count',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
          if (!session.isRunning)
            TextButton(
              onPressed: () => _setCurrentStep(0),
              child: const Text('Вернуться к спискам'),
            ),
        ],
      ),
    );
  }

  Widget _buildPartialEnrichmentBanner(MatcherSessionInfo sess) {
    final orange = AppTheme.orange(context);
    final warn = (sess.enrichmentWarning ?? '').trim();
    final pulse = sess.enrichmentProvider == 'pulse';
    final selected = pulse && sess.enrichmentScope == 'selected';
    final reasonText = warn.isNotEmpty
        ? warn
        : pulse
            ? 'Проверка прервана.'
            : 'закончились токены / дневной лимит DaData';
    final total = sess.enrichedTotal > 0
        ? sess.enrichedTotal
        : (sess.enrichedDone + sess.enrichedRemaining);

    return IosGlassCard(
      key: const ValueKey('partial_enrichment_banner'),
      padding: const EdgeInsets.all(14),
      tintColor: orange,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.warning_amber_rounded, color: orange, size: 22),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  pulse
                      ? '${_pulseScopeLabel(sess)}. Проверено ${sess.enrichedDone} из $total. '
                          'Полученные ответы сохранены. $reasonText'
                      : 'Проверено ${sess.enrichedDone} из $total спорных строк. '
                          'Остановлено: $reasonText. Уже найденные ответы сохранены.',
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 13.5,
                    height: 1.35,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (selected && sess.enrichedRemaining > 0 &&
                  sess.pulseRowIds?.isNotEmpty != true)
                const Text('Для повторной проверки отметьте нужные строки в таблице и запустите Pulse AI.')
              else if (sess.enrichedRemaining > 0)
                FilledButton.icon(
                  key: const ValueKey('resume_enrichment_btn'),
                  style: FilledButton.styleFrom(
                    backgroundColor: orange,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: () {
                    if (pulse) {
                      _openPulseCheck(resumeScope: sess.enrichmentScope);
                    } else if (sess.enrichmentProvider == 'llm' ||
                        sess.enrichmentProvider == 'dadata') {
                      _openLaunchConfirmDialog(
                        sess.enrichmentProvider,
                        initialScope: sess.enrichmentScope,
                      );
                    } else {
                      _openAiOrDaDataPicker(initialScope: sess.enrichmentScope);
                    }
                  },
                  icon: const Icon(Icons.play_arrow_rounded, size: 18),
                  label: Text(
                    'Продолжить оставшиеся (${sess.enrichedRemaining})',
                  ),
                ),
              OutlinedButton.icon(
                key: const ValueKey('dismiss_partial_banner_btn'),
                onPressed: () {
                  setState(() {
                    _dismissedPartialBanner = true;
                    _resultsFilter = pulse && sess.stats.disputedRemaining == 0
                        ? 'all'
                        : 'DISPUTED';
                    _resultsPage = 0;
                  });
                  _loadResultsItems();
                },
                icon: const Icon(Icons.edit_outlined, size: 16),
                label: const Text('Разобрать вручную'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _pulseScopeLabel(MatcherSessionInfo sess) =>
      switch (sess.enrichmentScope) {
        'selected' => 'Pulse AI · отмеченные строки',
        'unresolved' => 'Pulse AI · спорные и ненайденные',
        _ => 'Pulse AI · сходство ниже ${sess.pulseThreshold}%',
      };

  Widget _buildRecentSessionTile(
    MatcherSessionInfo recent,
    Color accent,
    Color green,
  ) {
    final s = recent.sessionId == _session?.sessionId &&
            (recent.isRunning || _triggerActiveSessionPoll != null)
        ? _session!
        : recent;
    final st = s.stats;
    final resolved =
        (st.disputedInitial - st.disputedRemaining).clamp(0, st.disputedInitial);
    final frac =
        st.disputedInitial > 0 ? resolved / st.disputedInitial : 1.0;
    final dtStr = _formatSessionDate(s.createdAt);
    final isAptsOrAccounts = s.isApartmentsMode || s.isAccountsSession;
    final badgeColor = isAptsOrAccounts ? AppTheme.systemIndigo : accent;
    final badgeText = s.isGisReconciliation
        ? (s.isAccountsSession ? 'ГИС · ЛС' : 'ГИС · Дома')
        : (s.isApartmentsMode
            ? 'Квартиры'
            : (s.isAccountsSession ? 'Лицевые счета' : 'Дома'));
    final canSwitchMode = !s.isGisReconciliation && s.isCompleted;
    final targetMode = isAptsOrAccounts ? 'houses' : 'apartments';
    final isRerunningThis = _rerunningSessionId == s.sessionId;
    final anyRerunning = _rerunningSessionId != null || _starting;

    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            margin: const EdgeInsets.only(right: 7),
            decoration: BoxDecoration(
              color: badgeColor.withAlpha(26),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: badgeColor.withAlpha(90)),
            ),
            child: Text(
              badgeText,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                color: badgeColor,
              ),
            ),
          ),
          Expanded(
            child: Text(
              '${s.sourceLabel} → ${s.referenceLabel}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
            ),
          ),
        ],
      ),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 5),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              [
                if (dtStr.isNotEmpty) dtStr,
                if (!s.isCompleted) ...[
                  _sessionStatusLabel(s),
                  if (s.isRunning && _hasStageCount(s))
                    '${s.progressCurrent} из ${s.progressTotal}',
                ] else if (s.isGisReconciliation) ...[
                  'Совпало: ${st.auto + st.manual}',
                  'Нет в Базе: ${st.notFound}',
                  'Нет в ГИС: ${st.unmatchedReference}',
                ] else ...[
                  st.disputedInitial > 0
                      ? 'Проверено $resolved из ${st.disputedInitial}'
                      : 'Все адреса разобраны',
                  'Всего: ${st.total}',
                ],
              ].join(' · '),
              style: TextStyle(
                fontSize: 12,
                color: s.status == 'failed' ? AppTheme.red(context) : null,
              ),
            ),
            if (s.isCompleted || (s.isRunning && _hasStageCount(s))) ...[
              const SizedBox(height: 5),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: s.isRunning ? s.progressFraction : frac,
                  minHeight: 4,
                  color: s.isCompleted && st.disputedRemaining == 0 ? green : accent,
                ),
              ),
            ],
            if (canSwitchMode) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                key: ValueKey('rerun_mode_${s.sessionId}'),
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  foregroundColor: targetMode == 'apartments'
                      ? AppTheme.systemIndigo
                      : accent,
                  side: BorderSide(
                    color: (targetMode == 'apartments'
                            ? AppTheme.systemIndigo
                            : accent)
                        .withAlpha(130),
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                ),
                onPressed: anyRerunning
                    ? null
                    : () => _rerunSessionWithMode(s, targetMode),
                icon: isRerunningThis
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(
                        targetMode == 'apartments'
                            ? Icons.door_front_door_outlined
                            : Icons.apartment_rounded,
                        size: 16,
                      ),
                label: Text(
                  targetMode == 'apartments'
                      ? 'Изменить на поквартирный'
                      : 'Изменить на поиск по домам',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
      trailing: FilledButton.tonal(
        onPressed: () => _openExistingSession(s),
        child: Text(s.isCompleted ? 'Продолжить' : 'Статус'),
      ),
      onTap: () => _openExistingSession(s),
    );
  }

  Widget _buildStep2MatchModeBar(MatcherSessionInfo sess, Color accent) {
    final isAptsOrAccounts = sess.isApartmentsMode || sess.isAccountsSession;
    final targetMode = isAptsOrAccounts ? 'houses' : 'apartments';
    final badgeColor = isAptsOrAccounts ? AppTheme.systemIndigo : accent;
    final isBusy = _rerunningSessionId != null || _starting;
    final isRerunningThis = _rerunningSessionId == sess.sessionId;

    return IosGlassCard(
      key: const ValueKey('step2_match_mode_bar'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      tintColor: badgeColor,
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 12,
        runSpacing: 8,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                isAptsOrAccounts
                    ? Icons.door_front_door_outlined
                    : Icons.apartment_rounded,
                size: 20,
                color: badgeColor,
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      isAptsOrAccounts
                          ? 'Режим поиска: По квартирам (дом + кв.)'
                          : 'Режим поиска: По домам (улица + дом)',
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13.5,
                      ),
                    ),
                    Text(
                      isAptsOrAccounts
                          ? 'Учитываются номера квартир и помещений в обоих списках'
                          : 'Если в файлах есть квартиры — переключите на поквартирный поиск без повторной загрузки',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: Theme.of(context)
                            .colorScheme
                            .onSurface
                            .withAlpha(170),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          FilledButton.tonalIcon(
            key: const ValueKey('step2_switch_match_mode_btn'),
            style: FilledButton.styleFrom(
              visualDensity: VisualDensity.compact,
              backgroundColor: (targetMode == 'apartments'
                      ? AppTheme.systemIndigo
                      : accent)
                  .withAlpha(32),
              foregroundColor: targetMode == 'apartments'
                  ? AppTheme.systemIndigo
                  : accent,
            ),
            onPressed:
                isBusy ? null : () => _rerunSessionWithMode(sess, targetMode),
            icon: isRerunningThis
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(
                    targetMode == 'apartments'
                        ? Icons.door_front_door_outlined
                        : Icons.apartment_rounded,
                    size: 16,
                  ),
            label: Text(
              targetMode == 'apartments'
                  ? 'Изменить на поквартирный'
                  : 'Изменить на поиск по домам',
            ),
          ),
        ],
      ),
    );
  }

  // ═════════════════════════════════════════════════════════════════════════
  // ШАГ 2: Проверка и редактирование (единое рабочее пространство)
  // ═════════════════════════════════════════════════════════════════════════

  Widget _buildStep2Review() {
    final sess = _session;
    if (sess == null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Сначала выберите списки и запустите сравнение'),
            const SizedBox(height: 12),
            FilledButton.tonal(
              onPressed: () => setState(() => _currentStep = 0),
              child: const Text('Перейти к Шагу 1'),
            ),
          ],
        ),
      );
    }

    final st = sess.stats;
    final width = MediaQuery.sizeOf(context).width;
    final isWide = width >= 960;
    final showPulseFilter = _pulseOnly ||
        _hasPulseSuggestions ||
        (sess.enrichmentProvider == 'pulse' && sess.enrichedDone > 0);
    final showReadyBanner = sess.isCompleted &&
        st.disputedRemaining == 0 &&
        !(_pulseOnly && (_loadingResults || _resultsTotal > 0)) &&
        !_hasPulseSuggestions;
    final showPulseReport = sess.isCompleted &&
        (showPulseFilter || _resultsItems.any((row) => row.pulseResult != null));
    final green = AppTheme.green(context);
    final accent = AppTheme.accent(context);
    final showSplitDrawer = isWide &&
        _reviewViewMode == 'table' &&
        _resultsFilter != 'UNMATCHED_REF' &&
        _quickEditItem != null;

    return Focus(
      focusNode: _workspaceFocusNode,
      onKeyEvent: _handleStep2KeyEvent,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: () {
          if (_isEditingTextField()) {
            _workspaceFocusNode.requestFocus();
          }
        },
        child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: ListView(
              controller: _resultsScrollCtrl,
              padding: EdgeInsets.symmetric(
                horizontal: AppTheme.pageHorizontalPadding(width),
                vertical: 14,
              ),
              children: [
                if (sess.isCompleted &&
                    sess.enrichmentProvider == 'pulse' &&
                    sess.enrichmentStatus == 'completed' &&
                    sess.enrichedDone > 0) ...[
                  Text(
                    '${_pulseScopeLabel(sess)}. '
                    'Проверено адресов — ${sess.enrichedDone}. В Excel можно включить комментарии к каждому адресу.',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 12),
                ],

                if (sess.isCompleted && !sess.isGisReconciliation) ...[
                  _buildStep2MatchModeBar(sess, accent),
                  const SizedBox(height: 12),
                ],

                // Оранжевый баннер частичного обогащения (кончились токены / лимит DaData / квота)
                if (sess.isCompleted &&
                    sess.hasPartialEnrichment &&
                    !_dismissedPartialBanner) ...[
                  _buildPartialEnrichmentBanner(sess),
                  const SizedBox(height: 12),
                ],

                // Зелёный баннер готовности, когда все спорные разобраны
                if (showReadyBanner) ...[
                  IosGlassCard(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 12),
                    tintColor: green,
                    child: Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 10,
                      runSpacing: 8,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.check_circle_rounded,
                                color: green, size: 22),
                            const SizedBox(width: 8),
                            const Flexible(
                              child: Text(
                                'Все спорные адреса разобраны — можно скачивать итоговый Excel',
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13.5,
                                ),
                              ),
                            ),
                          ],
                        ),
                        FilledButton.icon(
                          key: showPulseReport
                              ? const ValueKey('pulse_report')
                              : null,
                          style: FilledButton.styleFrom(
                            backgroundColor: green,
                            foregroundColor: Colors.white,
                          ),
                          onPressed: () => _setCurrentStep(2),
                          icon: const Icon(Icons.download_rounded, size: 17),
                          label: Text(showPulseReport
                              ? 'Настроить и скачать Excel'
                              : 'Перейти к скачиванию'),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                ],

                // Верхняя панель: название сессии + Undo/Redo + Проверить через ИИ/DaData
                IosGlassCard(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 10,
                        runSpacing: 8,
                        children: [
                          _sessionLabel(
                            sess,
                            const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 14.5,
                            ),
                          ),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                ),
                                onPressed:
                                    st.canUndo ? _undoLastDecision : null,
                                icon:
                                    const Icon(Icons.undo_rounded, size: 16),
                                label: const Text('Отменить'),
                              ),
                              OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                ),
                                onPressed:
                                    st.canRedo ? _redoLastDecision : null,
                                icon:
                                    const Icon(Icons.redo_rounded, size: 16),
                                label: const Text('Повторить'),
                              ),
                              if (sess.isCompleted)
                                FilledButton.tonalIcon(
                                  key: const ValueKey('open_pulse_check'),
                                  style: FilledButton.styleFrom(
                                    visualDensity: VisualDensity.compact,
                                  ),
                                  onPressed:
                                      _launchingPulse ? null : _openPulseCheck,
                                  icon: const Icon(Icons.auto_awesome_rounded,
                                      size: 16),
                                  label: Text(_launchingPulse
                                      ? 'Запускаем Pulse AI…'
                                      : 'Проверить с Pulse AI'),
                                ),
                              if (showPulseReport && !showReadyBanner)
                                OutlinedButton.icon(
                                  key: const ValueKey('pulse_report'),
                                  style: OutlinedButton.styleFrom(
                                    visualDensity: VisualDensity.compact,
                                  ),
                                  onPressed: () => _setCurrentStep(2),
                                  icon: const Icon(Icons.download_rounded,
                                      size: 16),
                                  label: const Text('Настроить и скачать Excel'),
                                ),
                              if (sess.isCompleted &&
                                  (st.disputedRemaining > 0 ||
                                      st.autoImperfect > 0 ||
                                      st.notFound > 0) &&
                                  _hasAnyIntegrationConfigured)
                                FilledButton.tonalIcon(
                                  key: const ValueKey('open_ai_dadata_btn'),
                                  style: FilledButton.styleFrom(
                                    visualDensity: VisualDensity.compact,
                                  ),
                                  onPressed: _openAiOrDaDataPicker,
                                  icon: const Icon(Icons.auto_awesome_rounded,
                                      size: 16),
                                  label: Text(
                                    st.disputedRemaining > 0
                                        ? 'Проверить через ИИ / DaData'
                                        : (st.autoImperfect > 0
                                            ? 'Проверить < 100% через ИИ / DaData (${st.autoImperfect})'
                                            : 'Проверить через ИИ / DaData'),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),

                      // Полоска фильтров-вкладок со счётчиками
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            if (showPulseFilter)
                              Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: ChoiceChip(
                                  key: const ValueKey('pulse_suggestions'),
                                  selected: _pulseOnly,
                                  selectedColor: accent.withAlpha(38),
                                  avatar: const Icon(Icons.auto_awesome, size: 15),
                                  label: Text(
                                    _pulseOnly && !_loadingResults && _resultsListError == null
                                        ? 'Подсказки Pulse AI ($_resultsTotal)'
                                        : 'Подсказки Pulse AI',
                                  ),
                                  onSelected: (active) {
                                    setState(() {
                                      _resultsFilter = active ? _pulseFilter : 'all';
                                      _resultsPage = 0;
                                      _resultsQuery = '';
                                      _resultsSearchCtrl.clear();
                                      _selectedRowIds.clear();
                                      _quickEditItem = null;
                                      _reviewViewMode = 'table';
                                    });
                                    _loadResultsItems();
                                  },
                                ),
                              ),
                            _filterPill(
                              key: 'DISPUTED',
                              label: 'Нужно проверить',
                              count: st.disputedRemaining,
                              color: AppTheme.orange(context),
                            ),
                            if (sess.isGisReconciliation) ...[
                              _filterPill(
                                key: 'NOT_FOUND',
                                label: 'Нет в Базе',
                                count: st.notFound,
                                color: AppTheme.red(context),
                              ),
                              _filterPill(
                                key: 'UNMATCHED_REF',
                                label: 'Нет в ГИС',
                                count: st.unmatchedReference,
                                color: AppTheme.systemIndigo,
                              ),
                            ],
                            _filterPill(
                              key: 'all',
                              label: 'Все',
                              count: st.total,
                              color: accent,
                            ),
                            _filterPill(
                              key: 'AUTO',
                              label: 'Совпали автоматически',
                              count: st.auto,
                              color: green,
                            ),
                            _filterPill(
                              key: 'MANUAL',
                              label: 'Исправлено вручную',
                              count: st.manual,
                              color: accent,
                            ),
                            if (st.customText > 0)
                              _filterPill(
                                key: 'CUSTOM_TEXT',
                                label: 'Вписано вручную',
                                count: st.customText,
                                color: accent,
                              ),
                            if (!sess.isGisReconciliation) ...[
                              _filterPill(
                                key: 'NOT_FOUND',
                                label: 'Не найдено',
                                count: st.notFound,
                                color: AppTheme.red(context),
                              ),
                              if (st.unmatchedReference > 0)
                                _filterPill(
                                  key: 'UNMATCHED_REF',
                                  label: 'Только в эталоне',
                                  count: st.unmatchedReference,
                                  color: AppTheme.systemIndigo,
                                ),
                            ],
                            if (st.noAddressData > 0)
                              _filterPill(
                                key: 'NO_ADDRESS_DATA',
                                label: 'Не похоже на адрес',
                                count: st.noAddressData,
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                              ),
                            if (st.collisionRowsCount > 0)
                              _filterPill(
                                key: 'COLLISIONS',
                                label: 'Несколько строк на один адрес',
                                count: st.collisionRowsCount,
                                color: AppTheme.orange(context),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 10),

                      // Поиск, выбор вида и настройка точности
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          SizedBox(
                            width: isWide ? 320 : double.infinity,
                            child: TextField(
                              controller: _resultsSearchCtrl,
                              decoration: InputDecoration(
                                hintText: sess.isAccountsSession
                                    ? 'Поиск по ЛС, ЕЛС, ИЖКУ, адресу, ФИО...'
                                    : 'Поиск по адресу...',
                                prefixIcon: const Icon(Icons.search_rounded,
                                    size: 19),
                                suffixIcon: _resultsQuery.isNotEmpty
                                    ? IconButton(
                                        icon: const Icon(Icons.clear_rounded,
                                            size: 17),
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
                                isDense: true,
                              ),
                              onChanged: _onResultsChanged,
                            ),
                          ),
                          SegmentedButton<String>(
                            showSelectedIcon: width >= 520,
                            style: _segmentStyle(dense: width < 520),
                            segments: [
                              for (final (value, label, icon) in const [
                                ('table', 'Таблица', Icons.table_rows_outlined),
                                ('card', 'Карточки', Icons.view_agenda_outlined),
                                ('groups', 'По улицам', Icons.workspaces_outline),
                              ])
                                ButtonSegment(
                                  value: value,
                                  icon: width < 520 ? null : Icon(icon, size: 15),
                                  label: width < 520
                                      ? _compactSegmentLabel(label)
                                      : Text(label),
                                ),
                            ],
                            selected: {_reviewViewMode},
                            onSelectionChanged: (s) {
                              final exitPulse = _pulseOnly && s.first != 'table';
                              setState(() {
                                _reviewViewMode = s.first;
                                if (exitPulse) {
                                  _resultsFilter = 'DISPUTED';
                                  _resultsPage = 0;
                                }
                                if (_reviewViewMode != 'table') {
                                  _quickEditItem = null;
                                }
                              });
                              if (exitPulse) _loadResultsItems();
                              if (_reviewViewMode == 'card') {
                                _workspaceFocusNode.requestFocus();
                              }
                            },
                          ),
                          OutlinedButton.icon(
                            key: const ValueKey('toggle_threshold_panel_btn'),
                            style: OutlinedButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                            ),
                            onPressed: () => setState(
                              () => _showThresholdPanel = !_showThresholdPanel,
                            ),
                            icon: Icon(
                              _showThresholdPanel ? Icons.expand_less : Icons.expand_more,
                              size: 18,
                            ),
                            label: Text('Точность: ${_autoThreshold.toStringAsFixed(0)}%'),
                          ),
                        ],
                      ),

                      // Раскрываемая панель ползунков точности + гистограмма
                      if (_showThresholdPanel) ...[
                        const SizedBox(height: 12),
                        const Divider(height: 1),
                        const SizedBox(height: 10),
                        ScoreHistogramBar(
                          buckets: st.scoreHistogram,
                          autoThreshold: _autoThreshold,
                          reviewThreshold: _reviewThreshold,
                        ),
                        _buildSliderRow(
                          label: 'Автоматическое совпадение',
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
                          label: 'Нижняя граница поиска вариантов',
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
                          label: 'Запас уверенности перед вторым вариантом',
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
                    ],
                  ),
                ),
                const SizedBox(height: 12),

                // Контент выбранного вида: Таблица / Карточки / По улицам (или «Нет в ГИС»)
                if (_resultsFilter == 'UNMATCHED_REF')
                  _buildUnmatchedReferenceView(sess)
                else if (_reviewViewMode == 'table')
                  _buildTableView()
                else if (_reviewViewMode == 'card')
                  _buildCardView()
                else
                  _buildStreetGroupsView(),

                const SizedBox(height: 24),
              ],
            ),
          ),

          // Split View справа на широком экране (440px, без сброса скролла!)
          if (showSplitDrawer)
            Container(
              width: 440,
              decoration: BoxDecoration(
                border: Border(
                  left: BorderSide(
                    color: AppTheme.glassBorder(context),
                    width: 0.75,
                  ),
                ),
              ),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(12, 14, 14, 24),
                child: Builder(
                  builder: (_) {
                    final cur = _quickEditItem!;
                    final idx = _resultsItems
                        .indexWhere((e) => e.rowIndex == cur.rowIndex);
                    return QuickEditRowPanel(
                      item: cur,
                      streetPeersCount: _streetPeersCountFor(cur),
                      onAcceptPulse: _pulseActionFor(cur),
                      onClose: () => setState(() => _quickEditItem = null),
                      onPrev: idx > 0 ? () => _navigateQuickEdit(-1) : null,
                      onNext: idx >= 0 && idx < _resultsItems.length - 1
                          ? () => _navigateQuickEdit(1)
                          : null,
                      onSaveAction: ({
                        required String action,
                        int? refIndex,
                        String? customText,
                        String? comment,
                        bool applyToStreet = false,
                      }) =>
                          _handleQuickEditSave(
                        item: cur,
                        action: action,
                        refIndex: refIndex,
                        customText: customText,
                        comment: comment,
                        applyToStreet: applyToStreet,
                      ),
                      onRequery: (q) => _handleQuickEditRequery(cur.rowIndex, q),
                      onSearchReference: (q) => ref
                          .read(addressMatcherServiceProvider)
                          .searchReference(
                            sessionId: sess.sessionId,
                            query: q,
                            limit: 25,
                          ),
                    );
                  },
                ),
              ),
            ),
        ],
      ),
      ),
    );
  }

  Widget _filterPill({
    required String key,
    required String label,
    required int count,
    required Color color,
  }) {
    final active = _resultsFilter == key;
    return ReviewFilterPillChip(
      label: label,
      count: count,
      color: color,
      active: active,
      onTap: () {
        setState(() {
          _resultsFilter = key;
          _resultsPage = 0;
          _selectedRowIds.clear();
          if (key == 'UNMATCHED_REF') {
            _quickEditItem = null;
          }
        });
        _loadResultsItems();
      },
    );
  }

  Widget _pageControls(int totalPages, VoidCallback reload) {
    final compact = MediaQuery.sizeOf(context).width < 560;

    Widget button(int delta, IconData icon, String label) {
      final next = _resultsPage + delta;
      final onPressed = next < 0 || next >= totalPages
          ? null
          : () {
              setState(() => _resultsPage = next);
              reload();
            };
      if (compact) {
        return IconButton.outlined(
          tooltip: label,
          onPressed: onPressed,
          icon: Icon(icon),
        );
      }
      return OutlinedButton.icon(
        onPressed: onPressed,
        icon: Icon(icon),
        label: Text(label),
      );
    }

    return Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: compact ? 6 : 14,
      runSpacing: 4,
      children: [
        button(-1, Icons.chevron_left_rounded, 'Назад'),
        Text(
          'Страница ${_resultsPage + 1} из $totalPages',
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        button(1, Icons.chevron_right_rounded, 'Вперёд'),
      ],
    );
  }

  Widget _buildUnmatchedReferenceView(MatcherSessionInfo sess) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final accent = AppTheme.accent(context);
    final totalPages =
        (_unmatchedRefTotal / _resultsPageSize).ceil().clamp(1, 9999);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IosGlassCard(
          tintColor: AppTheme.systemIndigo,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              const Icon(Icons.info_outline_rounded,
                  size: 18, color: AppTheme.systemIndigo),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  sess.isGisReconciliation
                      ? (sess.isAccountsSession
                          ? 'Лицевые счета, которые есть в Базе приложения, но отсутствуют в выгрузке ГИС ЖКХ. При привязке к строке из ГИС запись сразу исчезнет из этого списка.'
                          : 'Дома, которые есть в Базе приложения, но отсутствуют в выгрузке ГИС ЖКХ. При привязке к строке из ГИС запись сразу исчезнет из этого списка.')
                      : 'Записи эталонного справочника, которым не нашлось пары в проверяемом списке.',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: onSurface.withAlpha(205),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        if (_loadingUnmatchedRef)
          const Padding(
            padding: EdgeInsets.all(32),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (_unmatchedRefItems.isEmpty)
          IosGlassCard(
            padding: const EdgeInsets.all(28),
            child: Center(
              child: Text(
                _resultsQuery.trim().isNotEmpty
                    ? 'По запросу «$_resultsQuery» ничего не найдено'
                    : (sess.isGisReconciliation
                        ? 'Все записи Базы найдены в ГИС ЖКХ!'
                        : 'Несопоставленных записей эталона нет'),
                style: TextStyle(
                  fontSize: 14,
                  color: onSurface.withAlpha(165),
                ),
              ),
            ),
          )
        else
          IosGlassCard(
            child: Column(
              children: [
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  child: Row(
                    children: [
                      Text(
                        'Показано ${_unmatchedRefItems.length} из $_unmatchedRefTotal записей базы',
                        style: TextStyle(
                          fontSize: 12,
                          color: onSurface.withAlpha(155),
                        ),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                for (int i = 0; i < _unmatchedRefItems.length; i++) ...[
                  Builder(
                    builder: (_) {
                      final unm = _unmatchedRefItems[i];
                      final extra = unm.extraFields;
                      final details = <String>[];
                      for (final col in const [
                        'Номер ЛС',
                        'ЕЛС',
                        'ИЖКУ',
                        'Помещение',
                        'ФИО',
                        'Котельная',
                        'Кадастровый номер',
                        'ФИАС GUID',
                      ]) {
                        final v = (extra[col] ?? '').toString().trim();
                        if (v.isNotEmpty) details.add('$col: $v');
                      }
                      return Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 10),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    unm.rawAddress,
                                    style: const TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  if (details.isNotEmpty) ...[
                                    const SizedBox(height: 4),
                                    Text(
                                      details.join(' · '),
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: onSurface.withAlpha(160),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            const SizedBox(width: 10),
                            OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                foregroundColor: accent,
                              ),
                              onPressed: () =>
                                  _openLinkSourceRowDialog(unm, sess),
                              icon: const Icon(Icons.link_rounded, size: 16),
                              label: Text(
                                sess.isGisReconciliation
                                    ? 'Привязать к ГИС'
                                    : 'Привязать',
                                style: const TextStyle(fontSize: 12),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                  if (i < _unmatchedRefItems.length - 1)
                    const Divider(height: 1),
                ],
              ],
            ),
          ),
        if (totalPages > 1) ...[
          const SizedBox(height: 12),
          _pageControls(totalPages, _loadUnmatchedReferenceItems),
        ],
      ],
    );
  }

  Widget _buildTableView() {
    final allVisibleIds = _resultsItems.map((e) => e.rowIndex).toSet();
    final allVisibleSelected = allVisibleIds.isNotEmpty &&
        allVisibleIds.every(_selectedRowIds.contains);
    final totalPages = (_resultsTotal / _resultsPageSize).ceil().clamp(1, 9999);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Массовые действия (показываются только при выделении строк)
        if (!_pulseOnly && _selectedRowIds.isNotEmpty) ...[
          IosGlassCard(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            tintColor: AppTheme.accent(context),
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
                  label: const Text('Принять лучший вариант'),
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
                  label: const Text('Вернуть авто-вариант'),
                ),
                TextButton(
                  onPressed: () => setState(() => _selectedRowIds.clear()),
                  child: const Text('Снять выделение'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
        ],

        if (_loadingResults)
          const Padding(
            padding: EdgeInsets.all(32),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (_resultsListError != null)
          TextButton.icon(
            onPressed: _loadResultsItems,
            icon: const Icon(Icons.refresh),
            label: Text(
              'Не удалось получить ${_pulseOnly ? 'подсказки' : 'строки таблицы'}. '
              '$_resultsListError Повторить',
            ),
          )
        else if (_resultsItems.isEmpty)
          IosGlassCard(
            padding: const EdgeInsets.all(28),
            child: Center(
              child: Text(
                switch (_resultsFilter) {
                  _pulseFilter when _resultsQuery.isEmpty =>
                    'Нет подсказок Pulse AI, ожидающих подтверждения',
                  'DISPUTED' => 'В списке «Нужно проверить» нет оставшихся адресов',
                  _ => 'Ничего не найдено по текущему фильтру',
                },
                style: TextStyle(
                  fontSize: 14,
                  color: Theme.of(context).colorScheme.onSurface.withAlpha(165),
                ),
              ),
            ),
          )
        else
          IosGlassCard(
            child: Column(
              children: [
                // Компактная шапка списка с «Выбрать все» и счётчиком
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  child: Row(
                    children: [
                      if (!_pulseOnly)
                        Checkbox(
                          visualDensity: VisualDensity.compact,
                          value: allVisibleSelected,
                          onChanged: (checked) {
                            setState(() {
                              if (checked == true) {
                                _selectedRowIds.addAll(allVisibleIds);
                              } else {
                                _selectedRowIds.removeAll(allVisibleIds);
                              }
                            });
                          },
                        ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          _pulseOnly
                              ? 'Показано ${_resultsItems.length} из $_resultsTotal. Подтвердите каждую привязку отдельно.'
                              : 'Показано ${_resultsItems.length} из $_resultsTotal · клик по строке открывает правку',
                          style: TextStyle(
                            fontSize: 12,
                            color: Theme.of(context)
                                .colorScheme
                                .onSurface
                                .withAlpha(150),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                for (int i = 0; i < _resultsItems.length; i++) ...[
                  ResultsRowTile(
                    item: _resultsItems[i],
                    showSelection: !_pulseOnly,
                    selected: _selectedRowIds.contains(_resultsItems[i].rowIndex),
                    activeInDrawer:
                        _quickEditItem?.rowIndex == _resultsItems[i].rowIndex,
                    onToggleSelect: (sel) {
                      setState(() {
                        if (sel) {
                          _selectedRowIds.add(_resultsItems[i].rowIndex);
                        } else {
                          _selectedRowIds.remove(_resultsItems[i].rowIndex);
                        }
                      });
                    },
                    onOpenEdit: () => _openQuickEdit(_resultsItems[i]),
                    onAcceptPulse: _pulseActionFor(_resultsItems[i]),
                    onQuickAcceptTop1:
                        !_pulseOnly &&
                                _resultsItems[i].effectiveStatus == 'DISPUTED' &&
                                _resultsItems[i].topCandidates.isNotEmpty
                            ? () => _handleQuickEditSave(
                                  item: _resultsItems[i],
                                  action: 'PICK_CANDIDATE',
                                  refIndex: _resultsItems[i]
                                      .topCandidates
                                      .first
                                      .refIndex,
                                  applyToStreet: false,
                                )
                            : null,
                  ),
                  if (i < _resultsItems.length - 1) const Divider(height: 1),
                ],
              ],
            ),
          ),

        if (totalPages > 1) ...[
          const SizedBox(height: 12),
          _pageControls(totalPages, _loadResultsItems),
        ],
      ],
    );
  }

  Widget _buildCardView() {
    if (_loadingModeration) {
      return const Padding(
        padding: EdgeInsets.all(32),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (_moderationQueue.isEmpty) {
      return IosGlassCard(
        padding: const EdgeInsets.all(28),
        child: Column(
          children: [
            Icon(Icons.check_circle_rounded,
                size: 44, color: AppTheme.green(context)),
            const SizedBox(height: 10),
            const Text(
              'Спорных адресов не осталось!',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 10),
            FilledButton.icon(
              onPressed: () => _setCurrentStep(2),
              icon: const Icon(Icons.download_rounded),
              label: const Text('Перейти к скачиванию Excel'),
            ),
          ],
        ),
      );
    }

    final idx = _moderationIndex.clamp(0, _moderationQueue.length - 1);
    final current = _moderationQueue[idx];

    return ModerationCardView(
      item: current,
      currentIndex: idx,
      totalCount: _moderationQueue.length,
      submitting: _submittingDecision,
      applyToStreet: _applyToStreet,
      onApplyToStreetChanged: (v) => setState(() => _applyToStreet = v),
      manualSearchCtrl: _manualRefSearchCtrl,
      manualSearchResults: _manualRefResults,
      searchingRef: _searchingRef,
      onSearchChanged: _onManualRefSearchChanged,
      onPickCandidate: (refIdx) => _submitDecision(
        item: current,
        action: 'select',
        refIndex: refIdx,
      ),
      onNotFound: () => _submitDecision(item: current, action: 'not_found'),
      onSkip: () => _submitDecision(item: current, action: 'skip'),
      onOpenManualEdit: () => _openQuickEdit(current),
      onAcceptPulse: _pulseActionFor(current),
    );
  }

  Widget _buildStreetGroupsView() {
    if (_loadingModeration) {
      return const Padding(
        padding: EdgeInsets.all(32),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (_streetGroups.isEmpty) {
      return IosGlassCard(
        padding: const EdgeInsets.all(24),
        child: Center(
          child: Text(
            'Нет сгруппированных по улицам спорных адресов',
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurface.withAlpha(160),
            ),
          ),
        ),
      );
    }

    return Column(
      children: [
        for (final group in _streetGroups) ...[
          StreetGroupCard(
            group: group,
            checkedRowIds: _groupCheckedIds.putIfAbsent(
              group.groupKey,
              () => Set<int>.from(group.recommendedRowIds),
            ),
            initiallyExpanded: _streetGroups.length <= 4,
            onToggleRow: (rowIdx, selected) {
              setState(() {
                final set = _groupCheckedIds.putIfAbsent(
                  group.groupKey,
                  () => Set<int>.from(group.recommendedRowIds),
                );
                if (selected) {
                  set.add(rowIdx);
                } else {
                  set.remove(rowIdx);
                }
              });
            },
            onConfirmSelected: () {
              final ids = (_groupCheckedIds[group.groupKey] ?? const <int>{})
                  .toList();
              _runBulkAction(
                'CONFIRM_STREET_GROUP',
                customIds: ids,
                saveStreetRule: true,
              );
            },
            onEditRow: _openQuickEdit,
          ),
          const SizedBox(height: 10),
        ],
      ],
    );
  }

  // ═════════════════════════════════════════════════════════════════════════
  // ШАГ 3: Скачать отчёт (.xlsx)
  // ═════════════════════════════════════════════════════════════════════════

  Widget _buildStep3Export() {
    final sess = _session;
    final width = MediaQuery.sizeOf(context).width;

    if (sess == null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Сначала выполните сравнение на Шаге 1'),
            const SizedBox(height: 12),
            FilledButton.tonal(
              onPressed: () => setState(() => _currentStep = 0),
              child: const Text('Перейти к Шагу 1'),
            ),
          ],
        ),
      );
    }

    final st = sess.stats;
    final green = AppTheme.green(context);
    final accent = AppTheme.accent(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);
    final selectedRowsCount = _countSelectedExportRows(st);
    final hasAnySelectedColumn = _exportSchema == null ||
        _exportSourceCols.isNotEmpty ||
        _exportResultCols.isNotEmpty ||
        _exportRefCols.isNotEmpty;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 920),
        child: SingleChildScrollView(
          padding: EdgeInsets.symmetric(
            horizontal: AppTheme.pageHorizontalPadding(width),
            vertical: 18,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
            // Крупная простая итоговая сводка
            IosGlassCard(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Итоги сверки',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 4),
                  _sessionLabel(
                    sess,
                    TextStyle(
                      fontSize: 13,
                      color:
                          Theme.of(context).colorScheme.onSurface.withAlpha(160),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    children: [
                      _summaryMetric('Всего строк', st.total, accent),
                      _summaryMetric('Найдено автоматически', st.auto, green),
                      _summaryMetric(
                        'Исправлено вручную',
                        st.manual + st.customText,
                        accent,
                      ),
                      _summaryMetric(
                        sess.isGisReconciliation ? 'Нет в Базе' : 'Не найдено',
                        st.notFound,
                        red,
                      ),
                      if (sess.isGisReconciliation || st.unmatchedReference > 0)
                        _summaryMetric(
                          sess.isGisReconciliation
                              ? 'Нет в ГИС (только в Базе)'
                              : 'Только в эталоне',
                          st.unmatchedReference,
                          AppTheme.systemIndigo,
                        ),
                    ],
                  ),
                  if (st.disputedRemaining > 0) ...[
                    const SizedBox(height: 12),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: orange.withAlpha(22),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: orange.withAlpha(90)),
                      ),
                      child: Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 10,
                        runSpacing: 8,
                        children: [
                          Text(
                            'Остались непроверенные адреса: ${st.disputedRemaining}',
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              color: orange,
                            ),
                          ),
                          OutlinedButton(
                            onPressed: () => _setCurrentStep(1),
                            child: const Text('Вернуться к проверке'),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 14),

            // Настройка столбцов + подтягивание полей из базы / второго файла + живое мини-превью Excel
            if (sess.isCompleted) ...[
              ExportColumnsConfigurator(
                schema: _exportSchema,
                loading: _loadingExportSchema,
                errorText: _exportSchemaError,
                onRetryLoad: () => _loadExportSchema(forceReload: true),
                activePreset: _exportPreset,
                selectedSourceColumns: _exportSourceCols,
                selectedResultColumns: _exportResultCols,
                selectedReferenceColumns: _exportRefCols,
                putReferenceFirst: _exportPutRefFirst,
                selectedRowsCount: selectedRowsCount,
                totalRowsCount: st.total,
                attachingServerDb: _attachingServerDb,
                onAttachServerDb: _attachServerDbForExport,
                onGoToStep1: () => _setCurrentStep(0),
                onSelectPreset: (preset) {
                  final sc = _exportSchema;
                  if (sc == null) return;
                  setState(() => _applyExportPresetState(sc, preset));
                },
                onToggleReferenceColumn: (key) {
                  final sc = _exportSchema;
                  if (sc == null) return;
                  setState(() {
                    _exportRefCols = _toggleInOrderedKeys(
                      _exportRefCols,
                      key,
                      sc.referenceColumns,
                    );
                    _exportPreset = _detectExportPreset(sc);
                  });
                },
                onSetAllReferenceColumns: (selectAll) {
                  final sc = _exportSchema;
                  if (sc == null) return;
                  setState(() {
                    _exportRefCols = selectAll
                        ? sc.referenceColumns.map((c) => c.key).toList()
                        : <String>[];
                    _exportPreset = _detectExportPreset(sc);
                  });
                },
                onToggleResultColumn: (key) {
                  final sc = _exportSchema;
                  if (sc == null) return;
                  setState(() {
                    _exportResultCols = _toggleInOrderedKeys(
                      _exportResultCols,
                      key,
                      sc.resultColumns,
                    );
                    _exportPreset = _detectExportPreset(sc);
                  });
                },
                onToggleSourceColumn: (key) {
                  final sc = _exportSchema;
                  if (sc == null) return;
                  setState(() {
                    _exportSourceCols = _toggleInOrderedKeys(
                      _exportSourceCols,
                      key,
                      sc.sourceColumns,
                    );
                    _exportPreset = _detectExportPreset(sc);
                  });
                },
                onSetAllSourceColumns: (selectAll) {
                  final sc = _exportSchema;
                  if (sc == null) return;
                  setState(() {
                    _exportSourceCols = selectAll
                        ? sc.sourceColumns.map((c) => c.key).toList()
                        : <String>[];
                    _exportPreset = _detectExportPreset(sc);
                  });
                },
                onPutReferenceFirstChanged: (v) =>
                    setState(() => _exportPutRefFirst = v),
              ),
              const SizedBox(height: 14),
            ],

            // Что включить в файл
            IosGlassCard(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'Что включить в файл',
                          style: TextStyle(
                              fontSize: 15.5, fontWeight: FontWeight.w700),
                        ),
                      ),
                      Text(
                        'В файле будет строк: $selectedRowsCount из ${st.total}',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: accent,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  for (final entry in <(String, String, int)>[
                    ('AUTO', 'Совпали автоматически', st.auto),
                    ('MANUAL', 'Исправлено вручную', st.manual),
                    ('CUSTOM_TEXT', 'Вписано вручную', st.customText),
                    ('DISPUTED', 'Требует проверки', st.disputedRemaining),
                    ('NOT_FOUND', 'Не найдено', st.notFound),
                    ('NO_ADDRESS_DATA', 'Не похоже на адрес', st.noAddressData),
                  ])
                    CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      value: _exportSelectedStatuses.contains(entry.$1),
                      onChanged: (checked) {
                        setState(() {
                          if (checked == true) {
                            _exportSelectedStatuses.add(entry.$1);
                          } else {
                            _exportSelectedStatuses.remove(entry.$1);
                          }
                        });
                      },
                      title: Text('${entry.$2} (${entry.$3})'),
                    ),
                  const Divider(height: 16),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Подсветить строки цветом'),
                    value: _exportColorHighlight,
                    onChanged: (v) =>
                        setState(() => _exportColorHighlight = v),
                  ),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Добавить лист «Сводка»'),
                    value: _exportIncludeSummary,
                    onChanged: (v) =>
                        setState(() => _exportIncludeSummary = v),
                  ),
                  if (sess.isGisReconciliation || st.unmatchedReference > 0)
                    SwitchListTile.adaptive(
                      key: const ValueKey('export_include_unmatched_ref_switch'),
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        sess.isGisReconciliation
                            ? 'Добавить лист «Нет в ГИС (только в базе)» (${st.unmatchedReference})'
                            : 'Добавить лист «Только в эталоне» (${st.unmatchedReference})',
                      ),
                      subtitle: Text(
                        sess.isGisReconciliation
                            ? 'Записи из Базы приложения, которых не хватило в выгрузке ГИС ЖКХ'
                            : 'Записи из эталона, не попавшие в проверяемый список',
                        style: const TextStyle(fontSize: 12),
                      ),
                      value: _exportIncludeUnmatchedRef,
                      onChanged: (v) =>
                          setState(() => _exportIncludeUnmatchedRef = v),
                    ),
                  const SizedBox(height: 14),
                  if (_exporting) ...[
                    LinearProgressIndicator(
                      value: _exportProgress,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _exportProgress != null
                          ? 'Скачиваем отчёт Excel: ${(_exportProgress! * 100).toStringAsFixed(0)}%'
                          : 'Формируем и скачиваем отчёт Excel (.xlsx)...',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: accent,
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  SizedBox(
                    width: double.infinity,
                    height: 52,
                    child: FilledButton.icon(
                      key: const ValueKey('download_excel_btn'),
                      onPressed: (!sess.isCompleted ||
                              _exporting ||
                              _exportSelectedStatuses.isEmpty ||
                              !hasAnySelectedColumn)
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
                          : const Icon(Icons.download_rounded, size: 22),
                      label: const Text(
                        'Скачать Excel (.xlsx)',
                        style: TextStyle(
                            fontSize: 16, fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),
            ],
          ),
        ),
      ),
    );
  }

  Widget _summaryMetric(String label, int value, Color color) {
    return Container(
      constraints: const BoxConstraints(minWidth: 150),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: color.withAlpha(20),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withAlpha(65)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '$value',
            style: TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.w800,
              color: color,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: Theme.of(context).colorScheme.onSurface.withAlpha(185),
            ),
          ),
        ],
      ),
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
          flex: 3,
          child: Text(label, style: const TextStyle(fontSize: 13)),
        ),
        Expanded(
          flex: 4,
          child: Slider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            divisions: divisions,
            onChanged: onChanged,
          ),
        ),
        SizedBox(
          width: 44,
          child: Text(
            '${value.toStringAsFixed(0)}$suffix',
            textAlign: TextAlign.right,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
      ],
    );
  }
}
