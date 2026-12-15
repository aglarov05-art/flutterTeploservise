import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/base_api_service.dart';
import '../services/file_export_helper.dart';
import '../utils/app_theme.dart';
import '../utils/error_message_mapper.dart';
import '../utils/money_format.dart';
import '../utils/realtime_screen_mixin.dart';
import '../widgets/ios_ui.dart';

/// Экран архива начислений — аналог arh*.DBF / zaparh из FoxPro.
/// Помесячные архивы, просмотр, экспорт (JSON/CSV).
class ArchivesScreen extends ConsumerStatefulWidget {
  const ArchivesScreen({super.key});

  @override
  ConsumerState<ArchivesScreen> createState() => _ArchivesScreenState();
}

class _ArchivesScreenState extends ConsumerState<ArchivesScreen>
    with RealtimeScreenMixin<ArchivesScreen> {
  List<Map<String, dynamic>> _periods = [];
  Map<String, dynamic> _summary = {};
  bool _isLoading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
    subscribeRealtime(
      const {'payment_document', 'cashier_operation', 'tariff', 'system'},
      readsFromServer: true,
      onEvents: (_) => _load(silent: true),
    );
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _isLoading = true;
        _error = null;
      });
    }
    try {
      final dio = ref.read(dioProvider);
      final periodsResp = await dio.get('/archives/periods');
      final summaryResp = await dio.get('/archives/summary');
      if (mounted) {
        setState(() {
          _periods = List<Map<String, dynamic>>.from(periodsResp.data);
          _summary = Map<String, dynamic>.from(summaryResp.data);
          _isLoading = false;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) {
        final msg = ErrorMessageMapper.map(e);
        setState(() {
          _isLoading = false;
          if (!silent || _periods.isEmpty) _error = msg;
        });
        if (!silent && _periods.isNotEmpty) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Ошибка обновления архива: $msg'),
              backgroundColor: AppTheme.red(context),
            ),
          );
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Архив начислений'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: IosCircleIconButton(
              icon: Icons.refresh_rounded,
              tooltip: 'Обновить',
              onPressed: _load,
            ),
          ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _error != null && _periods.isEmpty
              ? IosEmptyState(
                  icon: Icons.error_outline_rounded,
                  iconColor: AppTheme.red(context),
                  title: 'Ошибка загрузки архива',
                  subtitle: _error!,
                  action: FilledButton.icon(
                    onPressed: _load,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('Повторить'),
                  ),
                )
              : Center(
              child: IosAdaptiveBody(
                child: Column(
                  children: [
                    if (_summary.isNotEmpty) _buildSummary(context),
                    Expanded(
                      child: _periods.isEmpty
                          ? const IosEmptyState(
                              icon: Icons.archive_rounded,
                              iconColor: AppTheme.systemIndigo,
                              title: 'Нет архивных данных',
                              subtitle: 'Помесячные архивы появятся после закрытия расчётных периодов',
                            )
                          : RefreshIndicator(
                              onRefresh: _load,
                              child: ListView.builder(
                                padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                                itemCount: _periods.length,
                                itemBuilder: (_, i) =>
                                    _buildPeriodCard(context, _periods[i]),
                              ),
                            ),
                    ),
                  ],
                ),
              ),
            ),
    );
  }

  Widget _buildSummary(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final documents = (_summary['total_documents'] as num?)?.toInt() ?? 0;
    final periods = (_summary['total_periods'] as num?)?.toInt() ?? 0;
    String localDate(Object? value) {
      final date = DateTime.tryParse('$value');
      if (date == null) return value?.toString() ?? '—';
      return '${date.day.toString().padLeft(2, '0')}.${date.month.toString().padLeft(2, '0')}.${date.year}';
    }
    return IosGlassCard(
      tintColor: AppTheme.systemIndigo,
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 10),
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          const IosSquircleIcon(
            icon: Icons.archive_rounded,
            color: AppTheme.systemIndigo,
            size: 44,
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  pluralRu(documents, 'документ', 'документа', 'документов'),
                  style: TextStyle(
                    color: cs.onSurface,
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.25,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${pluralRu(periods, 'период', 'периода', 'периодов')}'
                  '${_summary['earliest_period'] != null ? ' · с ${localDate(_summary['earliest_period'])} по ${localDate(_summary['latest_period'])}' : ''}',
                  style: TextStyle(
                    color: cs.onSurface.withAlpha(145),
                    fontSize: 12.5,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPeriodCard(BuildContext context, Map<String, dynamic> period) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final red = AppTheme.red(context);
    final count = period['count'] ?? 0;
    final debt = (period['total_debt'] as num?)?.toDouble() ?? 0;
    final charged = (period['total_charged'] as num?)?.toDouble() ?? 0;
    final paid = (period['total_paid'] as num?)?.toDouble() ?? 0;

    return IosGlassCard(
      margin: const EdgeInsets.only(bottom: 10),
      onTap: () => _showPeriodDetails(period['period'], period['period_label']),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IosSquircleIcon(
                icon: Icons.calendar_month_rounded,
                color: accent,
                size: 32,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  period['period_label'] ?? period['period'] ?? '',
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.2,
                    color: cs.onSurface,
                  ),
                ),
              ),
              IosStatusPill(label: '$count Л/С', color: accent),
              const SizedBox(width: 4),
              Icon(Icons.chevron_right_rounded,
                  color: cs.onSurface.withAlpha(90), size: 20),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
            decoration: BoxDecoration(
              color: AppTheme.subtleFill(context),
              borderRadius: BorderRadius.circular(12),
            ),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final compact = constraints.maxWidth < 440;
                final stats = [
                  _miniStat(context, 'Начислено', charged, accent, compact),
                  _miniStat(context, 'Оплачено', paid, green, compact),
                  _miniStat(context, 'Долг', debt,
                      debt > 0 ? red : cs.onSurfaceVariant, compact),
                ];
                return compact
                    ? Column(spacing: 4, children: stats)
                    : Row(children: stats);
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _miniStat(BuildContext context, String label, double value,
      Color color, bool compact) {
    final caption = Text(
      label,
      style: TextStyle(
        fontSize: 11,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    );
    final amount = FittedBox(
      fit: BoxFit.scaleDown,
      child: Text(
        formatRub(value, trimZeroCents: true),
        style: TextStyle(
          fontSize: 13.5,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
    if (compact) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [caption, Flexible(child: amount)],
      );
    }
    return Expanded(child: Column(spacing: 2, children: [amount, caption]));
  }

  void _showPeriodDetails(String? period, String? label) {
    if (period == null) return;
    final periodKey = period.length >= 7 ? period.substring(0, 7) : period;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _PeriodDetailSheet(
        periodKey: periodKey,
        label: label ?? periodKey,
        dio: ref.read(dioProvider),
      ),
    );
  }
}

class _PeriodDetailSheet extends StatefulWidget {
  final String periodKey;
  final String label;
  final Dio dio;

  const _PeriodDetailSheet({
    required this.periodKey,
    required this.label,
    required this.dio,
  });

  @override
  State<_PeriodDetailSheet> createState() => _PeriodDetailSheetState();
}

class _PeriodDetailSheetState extends State<_PeriodDetailSheet> {
  static const int _pageSize = 200;
  List<Map<String, dynamic>> _items = [];
  bool _isLoading = true;
  bool _isLoadingMore = false;
  String? _loadError;
  String? _loadMoreError;
  bool _isExporting = false;
  int _total = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool append = false}) async {
    if (append) {
      if (_isLoadingMore || _items.length >= _total) return;
      setState(() {
        _isLoadingMore = true;
        _loadMoreError = null;
      });
    } else {
      if (!_isLoading) {
        setState(() {
          _isLoading = true;
          _loadError = null;
          _loadMoreError = null;
        });
      }
    }
    try {
      final resp = await widget.dio.get(
        '/archives/by-period',
        queryParameters: {
          'period': widget.periodKey,
          'skip': append ? _items.length : 0,
          'limit': _pageSize,
        },
      );
      if (mounted) {
        final page = List<Map<String, dynamic>>.from(resp.data['items']);
        final total = (resp.data['total'] as num?)?.toInt() ??
            (append ? _items.length + page.length : page.length);
        setState(() {
          _items = append ? [..._items, ...page] : page;
          _total = total;
          _isLoading = false;
          _isLoadingMore = false;
          _loadMoreError = null;
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        if (append) {
          _isLoadingMore = false;
          _loadMoreError = ErrorMessageMapper.map(e);
        } else {
          _isLoading = false;
          _loadError = ErrorMessageMapper.map(e);
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final red = AppTheme.red(context);
    final green = AppTheme.green(context);
    final hasMore = _items.length < _total;

    return Container(
      height: MediaQuery.of(context).size.height * 0.82,
      decoration: BoxDecoration(
        color: Theme.of(context).scaffoldBackgroundColor,
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(AppTheme.sheetCornerRadius),
        ),
      ),
      child: Column(
        children: [
          IosSheetHeader(
            title: widget.label,
            titleMaxLines: 2,
            subtitleMaxLines: 2,
            subtitle: _isLoading || _loadError != null
                ? null
                : (hasMore
                    ? 'Показано ${_items.length} из $_total'
                    : 'Записей в архиве: $_total'),
            icon: Icons.archive_rounded,
            iconColor: AppTheme.systemIndigo,
            actions: [
              _isExporting
                  ? const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 8),
                      child: SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  : PopupMenuButton<String>(
                      icon: Icon(
                        Icons.download_rounded,
                        color: AppTheme.accent(context),
                      ),
                      tooltip: 'Экспорт архива',
                      onSelected: _export,
                      itemBuilder: (_) => [
                        PopupMenuItem(
                          value: 'csv',
                          child: ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(Icons.table_chart_rounded, color: green),
                            title: const Text('Экспорт CSV'),
                          ),
                        ),
                        const PopupMenuItem(
                          value: 'json',
                          child: ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(Icons.data_object_rounded,
                                color: AppTheme.systemIndigo),
                            title: Text('Экспорт JSON'),
                          ),
                        ),
                      ],
                    ),
            ],
          ),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : _loadError != null
                ? SingleChildScrollView(
                    child: IosEmptyState(
                      icon: Icons.error_outline,
                      title: 'Не удалось загрузить архив за месяц',
                      subtitle: _loadError,
                      action: OutlinedButton(
                        onPressed: _load,
                        child: const Text('Повторить'),
                      ),
                    ),
                  )
                : _items.isEmpty
                    ? const IosEmptyState(
                        icon: Icons.inbox_rounded,
                        iconColor: AppTheme.systemIndigo,
                        title: 'Записей не найдено',
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(16, 10, 16, 20),
                        itemCount: _items.length + (hasMore ? 1 : 0),
                        separatorBuilder: (_, _) => const SizedBox(height: 8),
                        itemBuilder: (_, i) {
                          if (i >= _items.length) {
                            return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Column(
                                children: [
                                  Text(
                                    'Показано ${_items.length} из $_total',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: cs.onSurface.withAlpha(150),
                                    ),
                                  ),
                                  if (_loadMoreError != null) ...[
                                    const SizedBox(height: 4),
                                    Text(
                                      _loadMoreError!,
                                      style: TextStyle(fontSize: 12, color: red),
                                      textAlign: TextAlign.center,
                                    ),
                                  ],
                                  const SizedBox(height: 6),
                                  OutlinedButton.icon(
                                    key: const Key('archive_period_load_more'),
                                    onPressed: _isLoadingMore
                                        ? null
                                        : () => _load(append: true),
                                    icon: _isLoadingMore
                                        ? const SizedBox(
                                            width: 14,
                                            height: 14,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                            ),
                                          )
                                        : const Icon(Icons.expand_more_rounded,
                                            size: 18),
                                    label: Text(_isLoadingMore
                                        ? 'Загрузка…'
                                        : 'Загрузить ещё'),
                                  ),
                                ],
                              ),
                            );
                          }
                          final d = _items[i];
                          final debt = (d['debt_end'] as num?)?.toDouble() ?? 0;
                          final charged =
                              (d['charged_total'] as num?)?.toDouble() ?? 0;
                          final color = debt > 0 ? red : green;
                          return IosGlassCard(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 10),
                            child: Row(
                              children: [
                                IosSquircleIcon(
                                  icon: debt > 0
                                      ? Icons.warning_amber_rounded
                                      : Icons.check_rounded,
                                  color: color,
                                  size: 34,
                                  iconSize: 18,
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        d['resident'] ??
                                            d['account_number'] ??
                                            '',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w600,
                                          color: cs.onSurface,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        'Л/С: ${d['account_number']} · Начисл: ${formatRub(charged, trimZeroCents: true)}',
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: cs.onSurface.withAlpha(140),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  formatRub(debt, trimZeroCents: true),
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w700,
                                    color: color,
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }

  Future<void> _export(String format) async {
    if (_isExporting) return;
    setState(() => _isExporting = true);
    try {
      final resp = await widget.dio.get(
        '/archives/export/${widget.periodKey}',
        queryParameters: {'format': format},
        options: Options(
          responseType: ResponseType.bytes,
          receiveTimeout: const Duration(minutes: 3),
        ),
      );
      final bytes = Uint8List.fromList(resp.data as List<int>);
      final ext = format == 'csv' ? 'csv' : 'json';
      final fileName = 'archive_${widget.periodKey}.$ext';

      final savedPath = await FileExportHelper.exportBytes(
        bytes: bytes,
        fileName: fileName,
        mimeType: format == 'csv' ? 'text/csv' : 'application/json',
        subject: 'Архив начислений за ${widget.label}',
      );
      if (!mounted) return;
      final msg = savedPath != null
          ? 'Сохранено: $savedPath'
          : 'Архив $fileName экспортирован';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg), backgroundColor: AppTheme.green(context)),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text('Ошибка экспорта: $e'),
            backgroundColor: AppTheme.red(context)),
      );
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }
}
