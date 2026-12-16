import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show listEquals, mapEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/offline_identity.dart';
import '../models/ai_analytics.dart';
import '../models/ai_report.dart';
import '../models/permission_key.dart';
import '../providers/connectivity_provider.dart';
import '../screens/reports/report_scope.dart';
import '../services/ai_report_export.dart';
import '../services/file_export_helper.dart';
import '../services/incident_ai_reply_service.dart';
import '../services/permission_service.dart';
import '../services/tenant_service.dart';
import '../utils/app_theme.dart';
import 'google_verification_pane.dart';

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
}) async {
  await showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: 720),
    builder: (_) => _AiReportSheet(
      kind: kind,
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
}) async {
  await showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: 720),
    builder: (_) => _AiReportSheet(
      kind: 'direct',
      topics: topics,
      assistant: task,
      autoSend: send,
      scope: scope?.label ?? 'Вся организация',
      selection: {
        'topics': topics.map((item) => item.kind).toList(),
        'location_id': ?scope?.locationId,
        'boiler_house_id': ?scope?.boilerHouseId,
      },
    ),
  );
}

class _AiReportSheet extends ConsumerStatefulWidget {
  const _AiReportSheet({
    required this.kind,
    required this.selection,
    this.analysis,
    this.assistant,
    this.scope,
    this.topics = const [],
    this.autoSend = false,
  });

  final String kind;
  final AnalysisType? analysis;
  final AssistantTask? assistant;
  final Map<String, dynamic> selection;
  final String? scope;
  final List<AnalysisType> topics;
  final bool autoSend;

  @override
  ConsumerState<_AiReportSheet> createState() => _AiReportSheetState();
}

class _AiReportSheetState extends ConsumerState<_AiReportSheet> {
  final _session = TenantService.sessionGeneration;
  final _scroll = ScrollController();
  final _followUp = TextEditingController();
  final _history = <({String question, String answer})>[];
  CancelToken? _request;
  AiReportPreview? _preview;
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

  bool get _busy => _request != null || _exporting != null;
  bool _allowed(PermissionSnapshot rights) =>
      rights.isLoaded &&
      (widget.topics.isNotEmpty
          ? widget.topics.every((t) => t.allows(rights.hasPermission))
          : widget.analysis?.allows(rights.hasPermission) ??
                (widget.kind == 'debt'
                    ? rights.hasReportAccess
                    : rights.hasPermission(PermissionKey.reportRead)));

  @override
  void initState() {
    super.initState();
    ref.listenManual(currentOrganizationProvider, (_, _) => _expire());
    ref.listenManual(currentOrganizationFunctionProvider, (_, _) => _expire());
    ref.listenManual(offlineIdentityProvider, (_, _) => _expire());
    ref.listenManual(incidentAiReplyServiceProvider, (_, _) => _expire());
    ref.listenManual(permissionStateProvider, (previous, rights) {
      if (!_allowed(rights) ||
          ((widget.analysis != null || widget.topics.isNotEmpty) &&
              !mapEquals(previous?.permissions, rights.permissions))) {
        _expire();
      }
    });
    _load(autoSend: widget.autoSend);
  }

  void _expire([String? message]) {
    if (!mounted || _expired) return;
    _request?.cancel();
    setState(() {
      _expired = true;
      _request = null;
      _preview = null;
      _report = null;
      _history.clear();
      _followUp.clear();
      _frame = null;
      _error = message;
    });
  }

  bool _active() {
    if (!mounted || _expired) return false;
    if (_session != TenantService.sessionGeneration ||
        !_allowed(ref.read(permissionStateProvider))) {
      _expire();
      return false;
    }
    return true;
  }

  @override
  void dispose() {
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
    });
  }

  void _close() {
    _request?.cancel();
    Navigator.pop(context);
  }

  void _scrollUp() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  Future<void> _load({
    bool generate = false,
    bool autoSend = false,
    String? followUp,
  }) async {
    if (_busy || !_active()) return;
    _scrollUp();
    if (ref.read(isOfflineProvider)) {
      setState(() => _error = 'Для ИИ-отчёта нужно подключение к серверу.');
      return;
    }
    final api = ref.read(incidentAiReplyServiceProvider);
    final token = CancelToken();
    final force =
        generate && _refreshPrompt && _preview?.assistant?.cacheable == true;
    setState(() {
      _refreshPrompt = false;
      _request = token;
      _generating = generate;
      _error = null;
      _copied = false;
      if (!generate && widget.assistant != null) {
        _preview = null;
        _report = null;
        _history.clear();
        _followUp.clear();
      }
    });
    try {
      if (!generate) {
        final task = widget.assistant;
        final preview = await api.previewReport(widget.kind, {
          ...widget.selection,
          'assistant': ?task?.toJson(),
        }, token);
        if (token.isCancelled || !_active()) return;
        if (task?.format != preview.assistant?.format ||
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
        setState(() {
          _preview = preview;
          _report = null;
          _needsRefresh = false;
        });
        if (!autoSend ||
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
            _report = report;
          });
        }
      }
    } catch (error) {
      if (token.isCancelled || !_active()) return;
      final status = error is DioException ? error.response?.statusCode : null;
      if (status == 401 || status == 403) return _expire();
      if (status == 404 &&
          (widget.analysis != null ||
              widget.topics.isNotEmpty ||
              _preview != null)) {
        return _expire('Объект или отчёт недоступен. Выберите его заново.');
      }
      setState(() {
        _needsRefresh = status == 409;
        _error = status == 404
            ? 'Сервер пока не поддерживает ИИ-отчёты. Обновите сервер Pulse.'
            : IncidentAiReplyService.errorMessage(error);
      });
    } finally {
      if (mounted && !token.isCancelled) {
        setState(() {
          _frame = null;
          _request = null;
        });
        _scrollUp();
      }
    }
  }

  Future<void> _copy() async {
    if (!_active()) return;
    try {
      await Clipboard.setData(
        ClipboardData(text: _report!.forClipboard(_preview!, widget.scope)),
      );
      if (_active()) setState(() => _copied = true);
    } catch (_) {
      if (_active()) setState(() => _error = 'Не удалось скопировать текст.');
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
                child: SingleChildScrollView(
                  controller: _scroll,
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_expired)
                        Text(
                          _error ?? 'Доступ изменился. Откройте отчёт заново.',
                        )
                      else if (_request != null) ...[
                        if (_frame case final frame?)
                          GoogleVerificationPane(frame)
                        else ...[
                          const LinearProgressIndicator(),
                          const SizedBox(height: 16),
                          Text(
                            !_generating
                                ? 'Собираем показатели…'
                                : widget.assistant != null
                                ? 'Pulse AI готовит запрос и получает ответ по показателям в режиме ИИ Google…'
                                : 'Готовим отчёт в Google через Chromium…',
                            textAlign: TextAlign.center,
                          ),
                        ],
                        TextButton(
                          onPressed: _cancel,
                          child: const Text('Отменить'),
                        ),
                      ] else ...[
                        if (_error case final message?) ...[
                          Text(
                            message,
                            style: TextStyle(color: theme.colorScheme.error),
                          ),
                          const SizedBox(height: 12),
                        ],
                        if (_preview case final data?)
                          ..._content(data, theme)
                        else
                          FilledButton(
                            onPressed: () => _load(),
                            child: const Text('Повторить'),
                          ),
                      ],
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

  List<Widget> _content(AiReportPreview data, ThemeData theme) {
    final report = _report;
    final accent = AppTheme.accent(context);
    final small = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      height: 1.4,
    );
    final canGenerate = data.hasData && data.snapshot != null && !_needsRefresh;
    final sharedData = data.organizationFunction == 'uk'
        ? 'обезличенные данные об инцидентах, их типах, управляющих компаниях и домах'
        : 'обезличенные данные об авариях, котельных и домах, а также категории причин';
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
      if (data.assistant case final task?) ...[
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
            _history.isNotEmpty ? 'Уточнение' : 'Текст для Google',
            style: small,
          ),
          SelectableText(report?.question ?? task.question),
        ],
      ],
      const SizedBox(height: 18),
      if (!data.hasData) ...[
        const Icon(Icons.inbox_outlined, size: 36),
        const SizedBox(height: 12),
        for (final note in data.displayNotes) Text(note),
        const Text('Данные в Google не передавались.'),
      ] else ...[
        if (report != null) ...[
          for (final warning in report.warnings)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                warning,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
          SelectableText(
            report.displayText(data),
            style: theme.textTheme.bodyLarge?.copyWith(height: 1.5),
          ),
          const SizedBox(height: 10),
          Text(
            'Google · ${report.style.label}. Сверьте выводы с исходными показателями.',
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
          if (report.continuation != null &&
              canGenerate &&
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
                label: const Text('Уточнить в Google'),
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
        if (canGenerate && (report == null || widget.topics.isEmpty)) ...[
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
            data.assistant != null
                ? 'Проверьте текст и показатели перед отправкой. Маскировка может пропустить личные данные. '
                      'После подтверждения Pulse обратится '
                      'к режиму ИИ Google через Chromium. Google составит запрос по теме, формату, '
                      'типу организации и вашему вопросу, если он задан. '
                      '${data.assistant!.cacheable ? 'Pulse может повторно использовать сохранённый промпт. ' : ''}'
                      'Затем Google получит период, сводные '
                      'показатели и пояснения для ответа. Названия объектов Pulse подставит на устройстве.'
                : widget.analysis != null
                ? 'После подтверждения сервер передаст в режим ИИ Google через Chromium период, '
                      'сводные показатели и пояснения. ФИО, адреса, номера счетов и тексты обращений '
                      'в запрос не входят. Pulse подставляет названия и адреса на устройстве.'
                : widget.kind == 'debt'
                ? 'По нажатию кнопки сервер передаст в режим ИИ Google через Chromium период, '
                      'сводные показатели и пояснения к ним. ФИО, адреса, номера лицевых счетов '
                      'и тексты обращений в запрос не входят.'
                : 'По нажатию кнопки сервер передаст в режим ИИ Google через Chromium '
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
                'При следующей отправке Google заново составит промпт вместо сохранённого.',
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
                  ? 'Отправить в Google'
                  : report == null
                  ? 'Сформировать отчёт'
                  : 'Сформировать заново',
            ),
          ),
        ] else if (!canGenerate) ...[
          if (!_needsRefresh)
            Text(data.unavailable ?? 'Браузер Google недоступен.'),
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
