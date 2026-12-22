import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show listEquals, mapEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../database/offline_identity.dart';
import '../models/ai_analytics.dart';
import '../models/ai_report.dart';
import '../models/permission_key.dart';
import '../models/pulse_query_result.dart';
import '../providers/ai_analytics_provider.dart';
import '../providers/connectivity_provider.dart';
import '../screens/reports/report_scope.dart';
import '../services/ai_record_export.dart';
import '../services/ai_report_export.dart';
import '../services/base_api_service.dart' show dioProvider;
import '../services/file_export_helper.dart';
import '../services/incident_ai_reply_service.dart';
import '../services/permission_service.dart';
import '../services/pulse_query_export.dart';
import '../services/pulse_search_service.dart';
import '../services/tenant_service.dart';
import '../utils/app_theme.dart';
import 'google_verification_pane.dart';
import 'pulse_query/result_view.dart';
import 'pulse_search/suggestions.dart';
import 'pulse_table_export.dart';

Future<void> showAiReport(
  BuildContext context, {
  required String kind,
  required String dateFrom,
  String? dateTo,
  String? status,
  ReportScope? scope,
  AnalysisType? analysis,
  AssistantTask? assistant,
  bool compare = false,
  bool allOrganizations = false,
}) async {
  await showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: 720),
    builder: (_) => _AiReportSheet(
      kind: kind,
      allOrganizations: allOrganizations,
      analysis: analysis,
      assistant: assistant,
      scope: analysis != null
          ? scope?.label ?? 'Вся организация'
          : scope == null || scope.locationId == 0
          ? scope?.label
          : '${scope.label} · ${scope.offBalance == 'exclude' ? 'без снятых с баланса' : scope.balanceDescription}',
      selection: {
        'date_from': dateFrom,
        'date_to': ?dateTo,
        'status': ?status,
        if (analysis != null) ...{
          'compare': compare,
          'location_id': ?scope?.locationId,
          'boiler_house_id': ?scope?.boilerHouseId,
        } else
          ...?scope?.query,
      },
    ),
  );
}

Future<void> showDirectPulse(
  BuildContext context, {
  required List<AnalysisType> topics,
  required AssistantTask task,
  required ReportScope? scope,
  required bool send,
  bool autoRephrase = false,
  bool allOrganizations = false,
}) => _showDirectSheet(
  context,
  _AiReportSheet(
    kind: 'direct',
    allOrganizations: allOrganizations,
    topics: topics,
    assistant: task,
    autoSend: send,
    autoRephrase: autoRephrase,
    scope: scope?.label ?? 'Вся организация',
    selection: {
      'topics': topics.map((item) => item.kind).toList(),
      'location_id': ?scope?.locationId,
      'boiler_house_id': ?scope?.boilerHouseId,
    },
  ),
);

Future<void> _showDirectSheet(BuildContext context, _AiReportSheet sheet) =>
    showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      constraints: const BoxConstraints(maxWidth: 720),
      builder: (_) => sheet,
    );

class _AiReportSheet extends ConsumerStatefulWidget {
  const _AiReportSheet({
    required this.kind,
    required this.selection,
    this.analysis,
    this.assistant,
    this.scope,
    this.topics = const [],
    this.allOrganizations = false,
    this.autoSend = false,
    this.autoRephrase = false,
  });

  final String kind;
  final AnalysisType? analysis;
  final AssistantTask? assistant;
  final Map<String, dynamic> selection;
  final String? scope;
  final List<AnalysisType> topics;
  final bool allOrganizations;
  final bool autoSend;
  final bool autoRephrase;

  @override
  ConsumerState<_AiReportSheet> createState() => _AiReportSheetState();
}

class _AiReportSheetState extends ConsumerState<_AiReportSheet> {
  final _session = TenantService.sessionGeneration;
  final _scroll = ScrollController();
  final _followUp = TextEditingController();
  final _history = <({String question, String answer})>[];
  final _records = <Map<String, String>>[];
  final _recordHeading = GlobalKey();
  final _table = PulseTableExport();
  int? _nextOffset;
  bool _paging = false;
  CancelToken? _request;
  AiReportPreview? _preview;
  AssistantTask? _queryTask;
  String? _continuation;
  AiReportResult? _report;
  AiReportStyle _style = AiReportStyle.analysis;
  IncidentAiVerificationFrame? _frame;
  String? _error;
  bool _expired = false;
  AiReportExport? _exporting;
  bool _refreshPrompt = false;
  bool _needsRefresh = false;
  bool _generating = false;
  bool _copied = false;
  bool _savingRecords = false;
  ModalRoute<bool>? _copyPrompt;
  bool _closing = false;

  bool get _busy => _request != null || _exporting != null || _savingRecords;
  bool get _simpleSearch =>
      widget.kind == 'direct' &&
      widget.topics.isEmpty &&
      (_queryTask ?? widget.assistant)?.format == AssistantFormat.answer;
  bool _allowed(PermissionSnapshot rights) {
    if (!rights.isLoaded) return false;
    if (widget.allOrganizations) {
      if (!TenantService.isSuperadmin ||
          !ref.read(aiAllOrganizationsProvider)) {
        return false;
      }
      final catalog = ref.read(aiGlobalCatalogProvider).asData?.value;
      if (catalog == null || !catalog.allOrganizations) return false;
      if (widget.kind == 'direct' && widget.topics.isEmpty) {
        return catalog.recordSearch && rights.canSearchAiRecords;
      }
      final topics = widget.kind == 'direct'
          ? widget.topics
          : [?widget.analysis];
      return topics.isNotEmpty &&
          topics.every(
            (topic) =>
                !topic.requiresObject &&
                catalog.reports.contains(topic) &&
                topic.allows(rights.hasPermission),
          );
    }
    if (_records.isNotEmpty && !rights.canSearchLegacyAiRecords) return false;
    if (widget.kind == 'direct') {
      return widget.topics.isEmpty
          ? rights.canSearchLegacyAiRecords
          : widget.topics.every((t) => t.allows(rights.hasPermission));
    }
    return widget.analysis?.allows(rights.hasPermission) ??
        (widget.kind == 'debt'
            ? rights.hasReportAccess
            : rights.hasPermission(PermissionKey.reportRead));
  }

  @override
  void initState() {
    super.initState();
    ref.listenManual(tenantSessionProvider, (_, _) => _expire());
    if (widget.allOrganizations) {
      ref.listenManual(aiGlobalCatalogProvider, (_, _) => _expire());
    }
    ref.listenManual(currentOrganizationProvider, (_, _) => _expire());
    ref.listenManual(currentOrganizationFunctionProvider, (_, _) => _expire());
    ref.listenManual(offlineIdentityProvider, (_, _) => _expire());
    ref.listenManual(incidentAiReplyServiceProvider, (_, _) => _expire());
    ref.listenManual(permissionStateProvider, (previous, rights) {
      if (!_allowed(rights) ||
          ((widget.analysis != null || widget.kind == 'direct') &&
              (previous?.isAdmin != rights.isAdmin ||
                  !mapEquals(previous?.permissions, rights.permissions)))) {
        _expire();
      }
    });
    _load(autoSend: widget.autoSend && !widget.allOrganizations);
  }

  void _expire([String? message]) {
    if (!mounted || _expired) return;
    _table.cancel();
    _request?.cancel();
    final prompt = _copyPrompt;
    if (prompt != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (prompt.isActive) prompt.navigator?.removeRoute(prompt);
      });
    }
    setState(() {
      _expired = true;
      _request = null;
      _preview = null;
      _queryTask = null;
      _continuation = null;
      _report = null;
      _records.clear();
      _nextOffset = null;
      _history.clear();
      _followUp.clear();
      _frame = null;
      _error = message;
    });
  }

  bool _active() {
    if (!mounted || _expired || _closing) return false;
    if (_session != TenantService.sessionGeneration ||
        !_allowed(ref.read(permissionStateProvider))) {
      _expire();
      return false;
    }
    return true;
  }

  @override
  void dispose() {
    _table.cancel();
    _request?.cancel();
    _followUp.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _cancel() {
    _request?.cancel();
    setState(() {
      _request = null;
      _frame = null;
      _paging = false;
    });
  }

  void _close() {
    _closing = true;
    _request?.cancel();
    Navigator.pop(context);
  }

  void _scrollUp() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  bool get _serverList =>
      widget.allOrganizations ||
      (_simpleSearch && _preview?.hasLocalSearch == true);

  bool _pageMatches(AiReportPreview page, int? offset) {
    if (widget.allOrganizations ||
        (_simpleSearch &&
            (offset == null ? page.hasLocalSearch : _serverList))) {
      // При поиске сервер может пропустить устаревшие записи индекса.
      // Следующая страница начинается с позиции сервера, а не с числа строк.
      final start = offset ?? 0;
      final end = start + page.localRecords.length;
      final next = page.nextOffset;
      if (end > page.localTotal ||
          (next != null && (next <= start || next < end)) ||
          (next == null &&
              end < page.localTotal &&
              page.localRecords.isNotEmpty)) {
        return false;
      }
    } else {
      final loaded = _records.length + page.localRecords.length;
      if (loaded > page.localTotal ||
          (page.localTotal > 0 && page.localRecords.isEmpty) ||
          page.nextOffset != (loaded < page.localTotal ? loaded : null)) {
        return false;
      }
    }
    if (offset == null) return true;
    final first = _preview;
    return first != null &&
        offset == (_serverList ? _nextOffset : _records.length) &&
        page.localTotal == first.localTotal &&
        page.title == first.title &&
        page.localAnswer == first.localAnswer &&
        page.period == first.period &&
        mapEquals(page.metrics, first.metrics);
  }

  Map<String, dynamic> _selection(AssistantTask? task) => {
    ...widget.selection,
    if (widget.allOrganizations) 'all_organizations': true,
    'assistant': ?task?.toJson(),
  };

  // The direct editor sends the selected section as a textual prefix. Keep
  // that prefix outside the editable question, even for an all-org search.
  static final _section = RegExp(
    r'^раздел\s*:\s*[^.]+\.',
    caseSensitive: false,
  );

  String get _sectionPrefix {
    final match = _section.firstMatch(widget.assistant?.question.trim() ?? '');
    return match == null ? '' : '${match[0]} ';
  }

  Future<void> _suggestion(String question) async {
    if (_busy || !_active() || _needsRefresh) return;
    final prefix = _sectionPrefix;
    final text = prefix.isEmpty
        ? question
        : question.replaceFirst(_section, '').trim();
    if (text.isEmpty || (prefix + text).runes.length > AssistantTask.limit) {
      return;
    }
    await _showDirectSheet(
      context,
      _AiReportSheet(
        kind: 'direct',
        topics: widget.topics,
        selection: {...widget.selection, 'local_only': true},
        allOrganizations: widget.allOrganizations,
        scope: widget.scope,
        assistant: AssistantTask(prefix + text, AssistantFormat.answer),
      ),
    );
  }

  Future<void> _load({
    bool generate = false,
    bool autoSend = false,
    String? followUp,
    int? offset,
    AssistantTask? queryTask,
    QueryMode? planner,
  }) async {
    if (widget.allOrganizations &&
        (generate ||
            autoSend ||
            followUp != null ||
            planner != null ||
            queryTask != null)) {
      return;
    }
    // The list export reuses the same checked, cancellable pagination path.
    if (_request != null ||
        _exporting != null ||
        (_savingRecords && offset == null) ||
        !_active()) {
      return;
    }
    final offline = ref.read(isOfflineProvider);
    if (offset == null || offline) _scrollUp();
    if (offline) {
      setState(() => _error = 'Для ИИ-отчёта нужно подключение к серверу.');
      return;
    }
    final api = ref.read(incidentAiReplyServiceProvider);
    final token = CancelToken();
    final current = _preview?.queryResult;
    if (!generate && planner == null && current?.planToken != null) {
      queryTask ??= AssistantTask(
        'Повторить запрос',
        _preview!.assistant!.format,
        view: current!.view,
      );
    }
    final task = queryTask ?? _queryTask ?? widget.assistant;
    final continuation = queryTask == null
        ? _continuation
        : _preview?.queryResult?.planToken;
    if (planner != null &&
        (!planner.manual || current?.clarify?.mode != planner)) {
      return;
    }
    final force =
        generate && _refreshPrompt && _preview?.assistant?.cacheable == true;
    setState(() {
      _request = token;
      _generating = generate;
      _error = null;
      _paging = offset != null;
      if (_paging) return;
      _refreshPrompt = false;
      _copied = false;
      if (!generate &&
          (widget.assistant != null || widget.allOrganizations) &&
          current == null) {
        _preview = null;
        _report = null;
        _records.clear();
        _nextOffset = null;
        _history.clear();
        _followUp.clear();
      }
    });
    try {
      if (!generate) {
        final preview = await api.previewReport(
          widget.kind,
          {
            ..._selection(task),
            'offset': ?offset,
            'continuation': ?continuation,
            'mode': ?planner?.name,
          },
          token,
          planQuery: planner != null,
        );
        if (token.isCancelled || !_active()) return;
        if (!widget.allOrganizations &&
            (preview.localRecords.isNotEmpty ||
                preview.localAnswer.isNotEmpty ||
                preview.queryResult != null) &&
            !ref.read(permissionStateProvider).canSearchLegacyAiRecords) {
          return _expire();
        }
        if ((preview.queryResult != null &&
                (widget.kind != 'direct' ||
                    widget.topics.isNotEmpty ||
                    task == null)) ||
            ((planner != null || continuation != null) &&
                preview.queryResult == null) ||
            task?.format != preview.assistant?.format ||
            task?.question.trim().isEmpty !=
                preview.assistant?.question.trim().isEmpty ||
            !listEquals(
              widget.topics.map((e) => e.kind).toList(),
              preview.topics,
            )) {
          setState(
            () => _error =
                'Сервер не подтвердил задачу Pulse AI. Обновите показатели.',
          );
          return;
        }
        // Never replace the original snapshot or regenerate a narrative
        // while loading another page of the local list.
        if (!_pageMatches(preview, offset)) {
          setState(() {
            _needsRefresh = true;
            _nextOffset = null;
            _error = 'Данные изменились. Обновите показатели.';
          });
          return;
        }
        setState(() {
          _records.addAll(preview.localRecords);
          _nextOffset = preview.nextOffset;
          if (offset != null) return;
          _preview = preview;
          _queryTask = queryTask ?? _queryTask;
          _continuation = continuation;
          _report = null;
          _needsRefresh = false;
        });
        if (preview.queryResult != null) {
          autoSend = task?.format != AssistantFormat.answer;
        }
        if (!autoSend ||
            preview.suggestions.isNotEmpty ||
            _simpleSearch ||
            !preview.hasData ||
            preview.snapshot == null ||
            preview.unavailable != null) {
          return;
        }
        setState(() => _generating = true);
      }
      if (generate || autoSend) {
        final report = await api.generateReport(
          kind: widget.kind,
          snapshot: followUp == null
              ? _preview!.snapshot!
              : _report!.continuation!,
          followUp: followUp,
          style: _style,
          forceRegenerate: force,
          cancelToken: token,
          onVerification: (frame) {
            if (token.isCancelled || !_active()) return;
            if (frame != null && _frame == null) _scrollUp();
            setState(() => _frame = frame);
          },
        );
        if (!token.isCancelled && _active()) {
          setState(() {
            if (followUp != null) {
              _history.add((
                question: _report!.question ?? _preview!.assistant!.question,
                answer: _report!.displayText(_preview!),
              ));
            } else {
              _history.clear();
            }
            _followUp.clear();
            _report = report.forPreview(_preview!, followUp: followUp != null);
          });
        }
      }
    } catch (error) {
      if (token.isCancelled || !_active()) return;
      final status = error is DioException ? error.response?.statusCode : null;
      if (widget.allOrganizations && (status == 401 || status == 403)) {
        _expire();
        ref.invalidate(aiCatalogProvider);
        return;
      }
      if (status == 403 && widget.kind == 'direct' && _preview == null) {
        return _expire(IncidentAiReplyService.errorMessage(error));
      }
      if (status == 401 || status == 403) return _expire();
      if (status == 404 &&
          (widget.analysis != null ||
              widget.kind == 'direct' ||
              _preview != null)) {
        return _expire('Объект или отчёт недоступен. Выберите его заново.');
      }
      setState(() {
        _needsRefresh = status == 409;
        if (_needsRefresh && current != null) {
          // A planner change or an expired token requires a fresh local preview.
          _preview = null;
          _queryTask = null;
          _continuation = null;
          _report = null;
        }
        _error = status == 404
            ? 'Сервер пока не поддерживает ИИ-отчёты. Обновите сервер Pulse.'
            : IncidentAiReplyService.errorMessage(error);
      });
    } finally {
      if (mounted && !token.isCancelled) {
        setState(() {
          _frame = null;
          _request = null;
          _paging = false;
        });
        if (offset == null || _error != null) _scrollUp();
      }
    }
  }

  Future<void> _copy() async {
    if (!_active()) return;
    try {
      final preview = _preview!;
      final text = widget.allOrganizations
          ? [
              'Все организации · ${preview.documentTitle}',
              'Данные на ${preview.preparedLabel}',
              if (preview.localAnswer.isNotEmpty) preview.localAnswer,
              for (final entry in preview.displayMetrics)
                '${entry.key}: ${entry.value}',
              ...preview.displayNotes.where(
                (note) => note != preview.localAnswer,
              ),
            ].join('\n')
          : _report!.forClipboard(preview, widget.scope);
      await Clipboard.setData(ClipboardData(text: text));
      if (_active()) setState(() => _copied = true);
    } catch (_) {
      if (_active()) setState(() => _error = 'Не удалось скопировать текст.');
    }
  }

  bool _canSaveRecords() =>
      _active() &&
      ModalRoute.isCurrentOf(context) == true &&
      !_needsRefresh &&
      _records.isNotEmpty &&
      (widget.allOrganizations ||
          ref.read(permissionStateProvider).canSearchLegacyAiRecords);

  void _notify(String message) {
    if (!_active()) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  bool get _canExportTable {
    if (!_serverList) return false;
    final rights = ref.read(permissionStateProvider);
    final export =
        rights.permissions[PermissionKey.pulseSearchExport] ??
        (rights.isAdmin && rights.hasPermission(PermissionKey.scopeAllObjects));
    return export &&
        (_simpleSearch || rights.hasPermission(PermissionKey.dataExport));
  }

  Future<void> _exportTable(QueryFile format) async {
    if (_busy || !_canSaveRecords() || !_canExportTable) return;
    if (!widget.allOrganizations) {
      final continuation = _preview!.localSearchContinuation!;
      final search = PulseSearchService(ref.read(dioProvider), _expire);
      try {
        await _table.show(
          context,
          format: format,
          download: (limit, token) => search.export(
            continuation,
            format.name,
            limit: limit,
            cancel: token,
          ),
          onAccessLost: _expire,
        );
      } finally {
        search.dispose();
      }
      return;
    }
    final api = ref.read(incidentAiReplyServiceProvider);
    final selection = _selection(widget.assistant);
    await _table.show(
      context,
      format: format,
      download: (limit, token) => api.exportOrganizations(
        widget.kind,
        selection,
        format.name,
        token,
        limit: limit,
      ),
      onAccessLost: () {
        _expire();
        ref.invalidate(aiCatalogProvider);
      },
    );
  }

  Future<void> _saveRecords([AiRecordFile? format]) async {
    if (_serverList && format != null) return;
    if (_busy || !_canSaveRecords()) return;
    final preview = _preview!;
    final copy = format == null;
    final loaded = _records.length;
    final loadedOnly = _serverList;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) {
        if (loadedOnly) _copyPrompt = ModalRoute.of<bool>(context);
        return AlertDialog(
          scrollable: loadedOnly,
          title: Text(
            loadedOnly
                ? 'Скопировать загруженные записи?'
                : copy
                ? 'Скопировать весь список?'
                : 'Сохранить список в ${format.label}?',
          ),
          content: Text(
            loadedOnly
                ? 'В буфер обмена попадут только загруженные записи — $loaded из ${preview.localTotal}. '
                      'Они могут содержать персональные данные и быть доступны другим приложениям.'
                : 'Будут загружены все страницы. Всего записей — ${preview.localTotal}. '
                      'Список может содержать персональные данные. '
                      '${copy ? 'Другие приложения могут получить доступ к буферу обмена.' : 'Выберите защищённую папку на устройстве.'} '
                      'Данные не отправляются во внешний сервис ИИ.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(
                loadedOnly
                    ? 'Скопировать · $loaded'
                    : copy
                    ? 'Скопировать все записи'
                    : 'Сохранить ${format.label}',
              ),
            ),
          ],
        );
      },
    );
    _copyPrompt = null;
    if (confirmed != true ||
        _busy ||
        !_canSaveRecords() ||
        _preview != preview ||
        _records.length != loaded) {
      return;
    }
    setState(() {
      _savingRecords = true;
      _error = null;
    });
    try {
      if (loadedOnly) {
        final text = [
          widget.allOrganizations
              ? 'Все организации · ${preview.documentTitle}'
              : preview.documentTitle,
          'Загружено записей — $loaded из ${preview.localTotal}',
          for (final (index, record) in _records.indexed)
            '${index + 1}. ${record.entries.map((field) => '${field.key} · ${field.value}').join('\n')}',
        ].join('\n\n');
        await Clipboard.setData(ClipboardData(text: text));
        _notify('Скопировано записей — $loaded');
        return;
      }
      while (_nextOffset != null) {
        final offset = _nextOffset!;
        await _load(offset: offset);
        // A cancelled, inconsistent, or failed page must never produce a partial file.
        if (!_canSaveRecords() || _records.length <= offset) return;
      }
      final list = AiRecordExport(preview, _records);
      if (copy) {
        await Clipboard.setData(ClipboardData(text: list.clipboard()));
        _notify('Скопировано записей — ${preview.localTotal}');
      } else {
        final bytes = format == AiRecordFile.pdf
            ? await list.pdf()
            : list.csv();
        if (!_canSaveRecords()) return;
        if (await format.save(bytes)) {
          _notify('Список сохранён в ${format.label}');
        }
      }
    } catch (_) {
      _notify(
        copy
            ? 'Не удалось скопировать список.'
            : 'Не удалось сохранить список.',
      );
    } finally {
      if (mounted) setState(() => _savingRecords = false);
    }
  }

  Future<void> _phoneAction(String number, {required bool call}) async {
    if (!_active() ||
        !ref.read(permissionStateProvider).canSearchLegacyAiRecords) {
      return;
    }
    try {
      if (call) {
        final normalized = number.replaceAll(RegExp(r'[\s().-]'), '');
        if (!RegExp(r'^\+?\d{3,15}$').hasMatch(normalized) ||
            !await launchUrl(Uri(scheme: 'tel', path: normalized))) {
          _notify('Не удалось открыть приложение для звонка.');
        }
      } else {
        await Clipboard.setData(ClipboardData(text: number));
        _notify('Телефон скопирован');
      }
    } catch (_) {
      _notify(
        call
            ? 'Не удалось открыть приложение для звонка.'
            : 'Не удалось скопировать телефон.',
      );
    }
  }

  Future<void> _export(AiReportExport format) async {
    if (_busy || !_active()) return;
    final preview = _preview!;
    final report = _report!;
    setState(() => _exporting = format);
    try {
      final bytes = await format.build(preview, report, scope: widget.scope);
      if (!_active()) return;
      await FileExportHelper.exportBytes(
        bytes: bytes,
        fileName: report.fileName(preview, format.extension),
        mimeType: format.mimeType,
        subject: preview.documentTitle,
      );
    } catch (_) {
      if (_active()) {
        setState(
          () => _error =
              'Не удалось сохранить ${format.label}. Попробуйте ещё раз.',
        );
      }
    } finally {
      if (mounted) setState(() => _exporting = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      top: false,
      child: FractionallySizedBox(
        heightFactor: 0.92,
        child: Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 10, 8, 8),
                child: Row(
                  children: [
                    Icon(
                      Icons.auto_awesome_rounded,
                      color: AppTheme.accent(context),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        widget.assistant == null ? 'ИИ-отчёт' : 'Pulse AI',
                        style: theme.textTheme.titleLarge,
                      ),
                    ),
                    if (_preview != null && !_expired && !_busy)
                      IconButton(
                        tooltip: 'Обновить показатели',
                        onPressed: () => _load(),
                        icon: const Icon(Icons.refresh_rounded),
                      ),
                    if (_generating && _request != null)
                      TextButton(onPressed: _close, child: const Text('Выйти'))
                    else
                      IconButton(
                        tooltip: 'Закрыть',
                        onPressed: _close,
                        icon: const Icon(Icons.close),
                      ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: CustomScrollView(
                    controller: _scroll,
                    slivers: [
                      const SliverToBoxAdapter(child: SizedBox(height: 20)),
                      SliverToBoxAdapter(child: _summary(theme)),
                      if (_frame == null &&
                          (_records.isNotEmpty ||
                              (_serverList && _nextOffset != null)))
                        ..._recordList(theme),
                      const SliverToBoxAdapter(child: SizedBox(height: 20)),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _summary(ThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_expired)
          Text(_error ?? 'Доступ изменился. Откройте отчёт заново.')
        else if (_request != null && !_paging) ...[
          if (_frame case final frame?)
            GoogleVerificationPane(frame)
          else ...[
            const LinearProgressIndicator(),
            const SizedBox(height: 16),
            Text(
              !_generating
                  ? 'Собираем показатели…'
                  : _preview?.queryResult != null
                  ? 'Готовим документ по показателям…'
                  : widget.assistant != null
                  ? 'Pulse AI анализирует показатели и готовит ответ…'
                  : 'Pulse AI готовит отчёт…',
              textAlign: TextAlign.center,
            ),
          ],
          TextButton(onPressed: _cancel, child: const Text('Отменить')),
          if (_frame == null && _preview != null)
            ..._localAnswer(_preview!, theme),
        ] else ...[
          if (_error case final message?) ...[
            Text(message, style: TextStyle(color: theme.colorScheme.error)),
            const SizedBox(height: 12),
          ],
          if (_preview case final data?) ...[
            ..._content(data, theme),
            if (widget.kind == 'direct' &&
                data.suggestions.isNotEmpty &&
                _sectionPrefix.runes.length < AssistantTask.limit)
              PulseSuggestions(
                items: data.suggestions,
                enabled: !_busy && !_needsRefresh,
                maxLength: AssistantTask.limit - _sectionPrefix.runes.length,
                onRun: _suggestion,
              ),
          ] else
            FilledButton(
              onPressed: () => _load(),
              child: const Text('Повторить'),
            ),
        ],
      ],
    );
  }

  List<Widget> _localAnswer(AiReportPreview data, ThemeData theme) => [
    if (data.localAnswer.isNotEmpty) ...[
      const SizedBox(height: 12),
      if (!widget.allOrganizations)
        Text('По данным организации', style: theme.textTheme.titleSmall),
      const SizedBox(height: 4),
      SelectableText(data.localAnswer, style: theme.textTheme.bodyLarge),
      if (data.localRecords.isNotEmpty)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            icon: const Icon(Icons.arrow_downward, size: 18),
            label: Text('К записям · ${data.localTotal}'),
            onPressed: () {
              final heading = _recordHeading.currentContext;
              if (heading != null) {
                Scrollable.ensureVisible(
                  heading,
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOut,
                );
              }
            },
          ),
        ),
    ],
  ];

  List<Widget> _recordList(ThemeData theme) => [
    SliverToBoxAdapter(
      child: Padding(
        key: _recordHeading,
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Записи из базы · ${_records.length} из ${_preview!.localTotal}',
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 4),
            Text(
              'Список не передаётся во внешний сервис ИИ. Записи не попадут в обычную копию ответа и документы.',
              style: theme.textTheme.bodySmall,
            ),
            if (_savingRecords) ...[
              const SizedBox(height: 8),
              const LinearProgressIndicator(),
              if (_paging)
                TextButton(onPressed: _cancel, child: const Text('Отменить'))
              else
                const Text('Готовим список…'),
            ] else if (!_needsRefresh &&
                _records.isNotEmpty &&
                (widget.allOrganizations ||
                    ref.read(permissionStateProvider).canSearchLegacyAiRecords))
              Wrap(
                spacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: _busy ? null : () => _saveRecords(),
                    icon: const Icon(Icons.copy_rounded, size: 18),
                    label: Text(
                      _serverList
                          ? 'Скопировать загруженные · ${_records.length}'
                          : 'Скопировать список',
                    ),
                  ),
                  if (_canExportTable)
                    PopupMenuButton<QueryFile>(
                      enabled: !_busy,
                      tooltip: 'Экспорт результата',
                      onSelected: _exportTable,
                      itemBuilder: (_) => [
                        for (final file in [QueryFile.xlsx, QueryFile.csv])
                          PopupMenuItem(value: file, child: Text(file.label)),
                      ],
                      child: const Padding(
                        padding: EdgeInsets.symmetric(
                          vertical: 12,
                          horizontal: 8,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.file_download_outlined, size: 18),
                            SizedBox(width: 6),
                            Text('Выгрузить список'),
                          ],
                        ),
                      ),
                    ),
                  if (!_serverList)
                    MenuAnchor(
                      menuChildren: [
                        for (final format in AiRecordFile.values)
                          MenuItemButton(
                            onPressed: () => _saveRecords(format),
                            child: Text('Список в ${format.label}'),
                          ),
                      ],
                      builder: (_, controller, _) => OutlinedButton.icon(
                        onPressed: _busy
                            ? null
                            : () => controller.isOpen
                                  ? controller.close()
                                  : controller.open(),
                        icon: const Icon(
                          Icons.file_download_outlined,
                          size: 18,
                        ),
                        label: const Text('Экспорт с записями'),
                      ),
                    ),
                ],
              ),
          ],
        ),
      ),
    ),
    // Build only the visible rows even after loading several pages.
    SliverList.builder(
      itemCount: _records.length,
      itemBuilder: (context, index) {
        final fields = _records[index].entries;
        final phones = fields
            .where(
              (field) =>
                  (field.key.startsWith('Телефон') ||
                      field.key == 'Аварийная служба') &&
                  field.value.contains(RegExp(r'\d{2}')),
            )
            .toList();
        return Card(
          margin: const EdgeInsets.only(bottom: 10),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SelectableText.rich(
                  TextSpan(
                    style: theme.textTheme.bodyMedium?.copyWith(height: 1.5),
                    children: [
                      TextSpan(
                        text:
                            '${index + 1}. ${fields.first.key} · ${fields.first.value}',
                        style: theme.textTheme.titleSmall,
                      ),
                      for (final field in fields.skip(1)) ...[
                        TextSpan(
                          text: '\n${field.key} · ',
                          style: TextStyle(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                        TextSpan(text: field.value),
                      ],
                    ],
                  ),
                ),
                if (!widget.allOrganizations)
                  for (final phone in phones)
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            phone.key,
                            style: theme.textTheme.labelMedium,
                          ),
                        ),
                        IconButton(
                          tooltip: 'Скопировать телефон',
                          icon: const Icon(Icons.copy_rounded),
                          onPressed: () =>
                              _phoneAction(phone.value, call: false),
                        ),
                        IconButton(
                          tooltip: 'Позвонить',
                          icon: const Icon(Icons.phone_outlined),
                          onPressed: () =>
                              _phoneAction(phone.value, call: true),
                        ),
                      ],
                    ),
              ],
            ),
          ),
        );
      },
    ),
    if (_paging && !_savingRecords)
      SliverToBoxAdapter(
        child: Column(
          children: [
            const LinearProgressIndicator(),
            TextButton(onPressed: _cancel, child: const Text('Отменить')),
          ],
        ),
      )
    else if (_nextOffset case final offset?)
      SliverToBoxAdapter(
        child: OutlinedButton(
          onPressed: _busy ? null : () => _load(offset: offset),
          child: const Text('Показать ещё'),
        ),
      ),
  ];

  List<Widget> _reportBody(
    AiReportPreview data,
    AiReportResult report,
    ThemeData theme,
    TextStyle? small,
  ) => [
    for (final warning in report.warnings)
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Text(warning, style: TextStyle(color: theme.colorScheme.error)),
      ),
    SelectableText(
      report.displayText(data),
      style: theme.textTheme.bodyLarge?.copyWith(height: 1.5),
    ),
    const SizedBox(height: 10),
    Text(
      report.isQueryDocument
          ? 'Документ составлен по данным организации.'
          : report.isLocalFallback
          ? 'Текстовый анализ ИИ недоступен. Показаны проверенные локальные показатели.'
          : 'Pulse AI · ${report.style.label}. Сверьте выводы с исходными показателями.',
      style: small,
    ),
    if (data.localLabels.isNotEmpty)
      Text(
        'Скопированный текст и документы могут содержать адреса и названия объектов.',
        style: small,
      ),
    const SizedBox(height: 8),
    Wrap(
      spacing: 10,
      runSpacing: 4,
      children: [
        OutlinedButton.icon(
          onPressed: _copy,
          icon: Icon(
            _copied ? Icons.check_rounded : Icons.copy_rounded,
            size: 17,
          ),
          label: Text(_copied ? 'Скопировано' : 'Копировать'),
        ),
        for (final format in AiReportExport.values)
          OutlinedButton.icon(
            onPressed: _busy ? null : () => _export(format),
            icon: Icon(switch (format) {
              AiReportExport.pdf => Icons.picture_as_pdf_outlined,
              AiReportExport.docx => Icons.description_outlined,
              AiReportExport.markdown => Icons.text_snippet_outlined,
            }, size: 18),
            label: Text(
              _exporting == format
                  ? 'Готовим ${format.label}…'
                  : 'Сохранить ${format.label}',
            ),
          ),
      ],
    ),
    const SizedBox(height: 16),
  ];

  List<Widget> _content(AiReportPreview data, ThemeData theme) {
    final report = _report;
    final accent = AppTheme.accent(context);
    final small = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      height: 1.4,
    );
    final canGenerate = data.hasData && data.snapshot != null && !_needsRefresh;
    if (widget.allOrganizations) {
      return [
        Text(
          'Все организации',
          style: theme.textTheme.titleSmall?.copyWith(color: accent),
        ),
        const SizedBox(height: 4),
        Text(data.displayTitle, style: theme.textTheme.titleLarge),
        Text('${data.period} · ${data.preparedLabel}', style: small),
        ..._localAnswer(data, theme),
        if (!data.hasData && data.localAnswer.isEmpty)
          const Text('Нет данных.'),
        for (final entry in data.displayMetrics) _metric(entry, theme),
        for (final note in data.displayNotes)
          if (note != data.localAnswer) Text(note, style: small),
        if (data.hasData && !_needsRefresh) ...[
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: _busy ? null : _copy,
            icon: const Icon(Icons.copy_rounded, size: 18),
            label: Text(_copied ? 'Сводка скопирована' : 'Скопировать сводку'),
          ),
        ],
      ];
    }
    if (data.queryResult case final result?) {
      return [
        if (report != null) ...[
          if (!report.text.startsWith(report.format!.label)) ...[
            Text(report.format!.label, style: theme.textTheme.titleLarge),
            const SizedBox(height: 8),
          ],
          ..._reportBody(data, report, theme, small),
          const Divider(),
        ],
        PulseQueryResultView(
          key: ObjectKey(result),
          preview: data,
          autoRephrase: widget.autoRephrase,
          question: (_queryTask ?? widget.assistant!).question,
          onAccessLost: _expire,
          onPlan: (mode) => _load(planner: mode),
          onQuestion: (question) => _load(
            queryTask: AssistantTask(
              question,
              result.clarify == null
                  ? AssistantFormat.answer
                  : data.assistant!.format,
            ),
          ),
          onDocument: (format, view) => _load(
            queryTask: AssistantTask('Повторить запрос', format, view: view),
          ),
        ),
        if (data.hasData && data.unavailable != null)
          Text(data.unavailable!, style: small),
      ];
    }
    final sharedData = data.organizationFunction == 'uk'
        ? 'обезличенные данные об инцидентах, их типах, управляющих компаниях и домах'
        : 'обезличенные данные об авариях, котельных и домах, а также категории причин';
    if (_simpleSearch && report == null && data.hasData) {
      return [
        Text(data.displayTitle, style: theme.textTheme.titleLarge),
        Text('${data.period} · ${data.preparedLabel}', style: small),
        ..._localAnswer(data, theme),
        if (data.hasLocalSearch)
          Text(
            'Поиск выполнен в Pulse без передачи данных внешнему сервису.',
            style: small,
          )
        else if (canGenerate && data.unavailable == null) ...[
          Text(
            'Pulse AI передаст во внешний сервис только обезличенную сводку, без текста поиска и списка записей.',
            style: small,
          ),
          OutlinedButton.icon(
            onPressed: _busy ? null : () => _load(generate: true),
            icon: const Icon(Icons.auto_awesome_rounded, size: 18),
            label: const Text('Отправить в Pulse AI'),
          ),
        ] else if (data.unavailable case final message?)
          Text(message, style: small),
      ];
    }
    return [
      Text(
        data.displayTitle,
        style: theme.textTheme.titleLarge?.copyWith(
          fontWeight: FontWeight.w700,
        ),
      ),
      const SizedBox(height: 5),
      Text(
        data.period,
        style: theme.textTheme.bodyMedium?.copyWith(color: accent),
      ),
      if (widget.scope case final scope?) Text(scope),
      const SizedBox(height: 5),
      Text('Данные на ${data.preparedLabel}', style: small),
      ..._localAnswer(data, theme),
      if (data.assistant case final task?
          when data.localAnswer.isEmpty || (canGenerate && report == null)) ...[
        const SizedBox(height: 12),
        Text(
          (report?.format ?? task.format).label,
          style: theme.textTheme.titleMedium,
        ),
        if (task.question.isNotEmpty) ...[
          const SizedBox(height: 4),
          if (_history.isNotEmpty)
            ExpansionTile(
              title: const Text('Предыдущие ответы'),
              tilePadding: EdgeInsets.zero,
              expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final item in _history) ...[
                  Text(item.question, style: theme.textTheme.titleSmall),
                  SelectableText(item.answer),
                  const Divider(),
                ],
              ],
            ),
          Text(
            _history.isNotEmpty ? 'Уточнение' : 'Текст для Pulse AI',
            style: small,
          ),
          SelectableText(report?.question ?? task.question),
        ],
      ],
      const SizedBox(height: 18),
      if (!data.hasData) ...[
        const Icon(Icons.inbox_outlined, size: 36),
        const SizedBox(height: 12),
        for (final note in data.displayNotes)
          if (note != data.localAnswer) Text(note),
        const Text('Данные не передавались во внешний сервис ИИ.'),
      ] else ...[
        if (report != null) ...[
          if (report.isLocalFallback || data.localAnswer.isNotEmpty) ...[
            Text(
              report.isLocalFallback
                  ? 'Локальные показатели отчёта'
                  : 'Комментарий Pulse AI',
              style: theme.textTheme.titleSmall,
            ),
            const SizedBox(height: 4),
          ],
          ..._reportBody(data, report, theme, small),
          if (!report.isLocalFallback &&
              report.continuation != null &&
              canGenerate &&
              data.localAnswer.isEmpty &&
              _records.isEmpty &&
              widget.topics.isNotEmpty) ...[
            TextField(
              key: const ValueKey('pulse_follow_up'),
              controller: _followUp,
              minLines: 1,
              maxLines: 4,
              maxLength: AssistantTask.limit,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                labelText: 'Уточнить по этим показателям',
                helperText:
                    'Используются те же данные и предыдущий ответ. Не вводите персональные данные.',
                helperMaxLines: 3,
              ),
            ),
            ValueListenableBuilder(
              valueListenable: _followUp,
              builder: (context, value, _) => FilledButton.tonalIcon(
                onPressed: _busy || value.text.trim().isEmpty
                    ? null
                    : () {
                        FocusScope.of(context).unfocus();
                        _load(generate: true, followUp: value.text.trim());
                      },
                icon: const Icon(Icons.send_outlined),
                label: const Text('Уточнить у Pulse AI'),
              ),
            ),
            const SizedBox(height: 12),
          ],
        ],
        DecoratedBox(
          decoration: BoxDecoration(
            color: accent.withAlpha(13),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (report == null) ...[
                  for (final e in data.displayMetrics.take(3))
                    _metric(e, theme),
                  const Divider(height: 1),
                ],
                ExpansionTile(
                  key: ValueKey(report == null),
                  shape: const Border(),
                  tilePadding: EdgeInsets.zero,
                  childrenPadding: const EdgeInsets.only(bottom: 12),
                  title: Text(
                    'Все показатели (${data.displayMetrics.length})',
                    style: theme.textTheme.titleSmall,
                  ),
                  expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final e in data.displayMetrics.skip(
                      report == null ? 3 : 0,
                    ))
                      _metric(e, theme),
                    for (final note in data.displayNotes)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(note, style: small),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 18),
        if (canGenerate && (report == null || widget.kind != 'direct')) ...[
          Wrap(
            spacing: 8,
            children: [
              for (final option in AiReportStyle.values)
                ChoiceChip(
                  label: Text(option.label),
                  selected: option == _style,
                  onSelected: (_) => setState(() => _style = option),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            data.localAnswer.isNotEmpty
                ? 'Pulse AI передаст во внешний сервис описание задачи и сводные показатели без списка записей.'
                : data.assistant != null
                ? 'Проверьте текст и показатели перед отправкой. Маскировка может пропустить личные данные. '
                      'После подтверждения Pulse AI обратится к внешнему сервису. '
                      'Он составит запрос по теме, формату, '
                      'типу организации и вашему вопросу, если он задан. '
                      '${data.assistant!.cacheable ? 'Pulse может повторно использовать сохранённый промпт. ' : ''}'
                      'Затем сервис получит период, сводные '
                      'показатели и пояснения для ответа. Названия объектов Pulse подставит на устройстве.'
                : widget.analysis != null
                ? 'После подтверждения Pulse AI передаст во внешний сервис период, '
                      'сводные показатели и пояснения. ФИО, адреса, номера счетов и тексты обращений '
                      'в запрос не входят. Pulse подставляет названия и адреса на устройстве.'
                : widget.kind == 'debt'
                ? 'По нажатию кнопки Pulse AI передаст во внешний сервис период, '
                      'сводные показатели и пояснения к ним. ФИО, адреса, номера лицевых счетов '
                      'и тексты обращений в запрос не входят.'
                : 'По нажатию кнопки Pulse AI передаст во внешний сервис '
                      'период, $sharedData. '
                      'Названия объектов, адреса, ФИО и тексты обращений в запрос не входят. '
                      'Pulse подставляет названия и адреса на устройстве.',
            style: small,
          ),
          if (data.assistant?.cacheable == true)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Обновить промпт'),
              subtitle: const Text(
                'При следующей отправке Pulse AI заново составит промпт.',
              ),
              value: _refreshPrompt,
              onChanged: _busy
                  ? null
                  : (value) => setState(() => _refreshPrompt = value == true),
            ),
          const SizedBox(height: 14),
          FilledButton.icon(
            onPressed: _busy ? null : () => _load(generate: true),
            icon: const Icon(Icons.auto_awesome_rounded, size: 18),
            label: Text(
              data.assistant != null
                  ? 'Отправить в Pulse AI'
                  : report == null
                  ? 'Сформировать отчёт'
                  : 'Сформировать заново',
            ),
          ),
        ] else if (!canGenerate) ...[
          if (!_needsRefresh) Text(data.unavailable ?? 'Pulse AI недоступен.'),
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: _busy ? null : () => _load(),
            child: const Text('Обновить показатели'),
          ),
        ],
      ],
    ];
  }

  Widget _metric(MapEntry<String, String> entry, ThemeData theme) {
    final value = Text(
      entry.value,
      style: theme.textTheme.titleSmall?.copyWith(
        fontWeight: FontWeight.w700,
        color: AppTheme.accent(context),
      ),
    );
    final label = Text(entry.key, style: theme.textTheme.bodyMedium);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (entry.value.length > 36 ||
              constraints.maxWidth < 300 ||
              MediaQuery.textScalerOf(context).scale(14) > 18) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [label, value],
            );
          }
          return Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(flex: 3, child: label),
              const SizedBox(width: 12),
              Flexible(flex: 2, child: value),
            ],
          );
        },
      ),
    );
  }
}
