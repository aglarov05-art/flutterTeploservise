import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/offline_identity.dart';
import '../models/ai_report.dart';
import '../models/permission_key.dart';
import '../providers/connectivity_provider.dart';
import '../screens/reports/report_scope.dart';
import '../services/ai_report_pdf.dart';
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
}) async {
  await showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: 720),
    builder: (_) => _AiReportSheet(
      kind: kind,
      scope: scope == null || scope.locationId == 0
          ? scope?.label
          : '${scope.label} · ${scope.offBalance == 'exclude' ? 'без снятых с баланса' : scope.balanceDescription}',
      selection: {
        'date_from': dateFrom,
        'date_to': ?dateTo,
        'status': ?status,
        ...?scope?.query,
      },
    ),
  );
}

class _AiReportSheet extends ConsumerStatefulWidget {
  const _AiReportSheet({
    required this.kind,
    required this.selection,
    this.scope,
  });

  final String kind;
  final Map<String, dynamic> selection;
  final String? scope;

  @override
  ConsumerState<_AiReportSheet> createState() => _AiReportSheetState();
}

class _AiReportSheetState extends ConsumerState<_AiReportSheet> {
  final _session = TenantService.sessionGeneration;
  final _scroll = ScrollController();
  CancelToken? _request;
  AiReportPreview? _preview;
  AiReportResult? _report;
  AiReportStyle _style = AiReportStyle.analysis;
  IncidentAiVerificationFrame? _frame;
  String? _error;
  bool _expired = false;
  bool _exporting = false;
  bool _needsRefresh = false;
  bool _generating = false;
  bool _copied = false;

  bool get _busy => _request != null || _exporting;
  bool _allowed(PermissionSnapshot rights) =>
      rights.isLoaded &&
      (widget.kind == 'debt'
          ? rights.hasReportAccess
          : rights.hasPermission(PermissionKey.reportRead));

  @override
  void initState() {
    super.initState();
    ref.listenManual(currentOrganizationProvider, (_, _) => _expire());
    ref.listenManual(offlineIdentityProvider, (_, _) => _expire());
    ref.listenManual(incidentAiReplyServiceProvider, (_, _) => _expire());
    ref.listenManual(permissionStateProvider, (_, rights) {
      if (!_allowed(rights)) _expire();
    });
    _load();
  }

  void _expire() {
    if (!mounted || _expired) return;
    _request?.cancel();
    setState(() {
      _expired = true;
      _request = null;
      _preview = null;
      _report = null;
      _frame = null;
      _error = null;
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

  void _scrollUp() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  Future<void> _load({bool generate = false}) async {
    if (_busy || !_active()) return;
    _scrollUp();
    if (ref.read(isOfflineProvider)) {
      setState(() => _error = 'Для ИИ-отчёта нужно подключение к серверу.');
      return;
    }
    final api = ref.read(incidentAiReplyServiceProvider);
    final token = CancelToken();
    setState(() {
      _request = token;
      _generating = generate;
      _error = null;
      _copied = false;
    });
    try {
      if (generate) {
        final report = await api.generateReport(
          kind: widget.kind,
          snapshot: _preview!.snapshot!,
          style: _style,
          cancelToken: token,
          onVerification: (frame) {
            if (token.isCancelled || !_active()) return;
            if (frame != null && _frame == null) _scrollUp();
            setState(() => _frame = frame);
          },
        );
        if (!token.isCancelled && _active()) setState(() => _report = report);
      } else {
        final preview = await api.previewReport(
          widget.kind,
          widget.selection,
          token,
        );
        if (!token.isCancelled && _active()) {
          setState(() {
            _preview = preview;
            _report = null;
            _needsRefresh = false;
          });
        }
      }
    } catch (error) {
      if (token.isCancelled || !_active()) return;
      final status = error is DioException ? error.response?.statusCode : null;
      if (status == 401 || status == 403) return _expire();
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

  Future<void> _pdf() async {
    if (_busy || !_active()) return;
    final preview = _preview!;
    final report = _report!;
    setState(() => _exporting = true);
    try {
      final bytes = await buildAiReportPdf(
        preview,
        report,
        scope: widget.scope,
      );
      if (!_active()) return;
      await FileExportHelper.exportBytes(
        bytes: bytes,
        fileName: report.pdfFileName(preview),
        mimeType: 'application/pdf',
        subject: preview.documentTitle,
      );
    } catch (_) {
      if (_active()) {
        setState(
          () => _error = 'Не удалось сохранить PDF. Попробуйте ещё раз.',
        );
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      top: false,
      child: FractionallySizedBox(
        heightFactor: 0.92,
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
                    child: Text('ИИ-отчёт', style: theme.textTheme.titleLarge),
                  ),
                  if (_preview != null && !_expired)
                    IconButton(
                      tooltip: 'Обновить показатели',
                      onPressed: _busy ? null : () => _load(),
                      icon: const Icon(Icons.refresh_rounded),
                    ),
                  IconButton(
                    tooltip: 'Закрыть',
                    onPressed: () => Navigator.pop(context),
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
                      const Text('Доступ изменился. Откройте отчёт заново.')
                    else if (_request != null) ...[
                      if (_frame case final frame?)
                        GoogleVerificationPane(frame)
                      else ...[
                        const LinearProgressIndicator(),
                        const SizedBox(height: 16),
                        Text(
                          _generating
                              ? 'Готовим отчёт в Google через Chromium…'
                              : 'Собираем показатели…',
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
              'Скопированный текст и PDF могут содержать адреса и названия объектов.',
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
              OutlinedButton.icon(
                onPressed: _exporting ? null : _pdf,
                icon: const Icon(Icons.picture_as_pdf_outlined, size: 18),
                label: Text(_exporting ? 'Готовим PDF…' : 'Сохранить PDF'),
              ),
            ],
          ),
          const SizedBox(height: 16),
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
        if (canGenerate) ...[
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
            widget.kind == 'debt'
                ? 'По нажатию кнопки сервер передаст в режим ИИ Google через Chromium период, '
                      'сводные показатели и пояснения к ним. ФИО, адреса, номера лицевых счетов '
                      'и тексты обращений в запрос не входят.'
                : 'По нажатию кнопки сервер передаст в режим ИИ Google через Chromium '
                      'период, $sharedData. '
                      'Названия объектов, адреса, ФИО и тексты обращений в запрос не входят. '
                      'Pulse подставляет названия и адреса на устройстве.',
            style: small,
          ),
          const SizedBox(height: 14),
          FilledButton.icon(
            onPressed: _busy ? null : () => _load(generate: true),
            icon: const Icon(Icons.auto_awesome_rounded, size: 18),
            label: Text(
              report == null ? 'Сформировать отчёт' : 'Сформировать заново',
            ),
          ),
        ] else ...[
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
