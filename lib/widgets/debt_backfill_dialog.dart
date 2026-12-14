import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/base_api_service.dart';
import '../services/offline_billing_history.dart';
import '../services/offline_cache_store.dart';
import '../providers/connectivity_provider.dart';
import '../utils/app_theme.dart';
import '../utils/error_message_mapper.dart';
import '../utils/money_format.dart';
import 'ios_ui.dart';
import 'month_year_picker_dialog.dart';

/// Выбирает оптимальный опорный месяц для распределения входящего долга
/// из списка `/tariffs/billing-periods`.
///
/// Распределение всегда раскладывает долг назад от начала учёта в системе
/// (документы раньше опорного месяца не перезаписываются), поэтому приоритет —
/// **самый ранний** реальный (не `is_backfill_only`) период с входящим долгом
/// (`accounts_with_opening_debt > 0`), иначе — самый ранний реальный период.
DateTime? pickDefaultDebtBackfillAnchor(List<Map<String, dynamic>> periods) {
  final real = <(DateTime, int)>[];
  for (final p in periods) {
    if (p['is_backfill_only'] == true) continue;
    final parsed = DateTime.tryParse(p['period']?.toString() ?? '');
    if (parsed == null) continue;
    final dt = DateTime(parsed.year, parsed.month, 1);
    final debtAccs = (p['accounts_with_opening_debt'] as num?)?.toInt() ?? 0;
    real.add((dt, debtAccs));
  }
  if (real.isEmpty) return null;
  real.sort((a, b) => a.$1.compareTo(b.$1));
  for (final item in real) {
    if (item.$2 > 0) return item.$1;
  }
  return real.first.$1;
}

/// Открывает диалог предпросмотра и запуска математического распределения
/// входящей задолженности по прошлым месяцам (`POST /payment-documents/period/backfill-debt`).
///
/// Возвращает JSON-результат применения, если распределение выполнено (`dry_run=false`),
/// или `null` при отмене.
Future<Map<String, dynamic>?> showDebtBackfillDialog(
  BuildContext context, {
  required DateTime anchorPeriod,
  DateTime? suggestedEarliestPeriod,
  int? locationId,
  String? locationName,
  int? accountId,
  String? accountLabel,
  List<String>? services,
}) {
  return showDialog<Map<String, dynamic>>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => DebtBackfillDialog(
      anchorPeriod: DateTime(anchorPeriod.year, anchorPeriod.month, 1),
      suggestedEarliestPeriod: suggestedEarliestPeriod != null
          ? DateTime(suggestedEarliestPeriod.year, suggestedEarliestPeriod.month, 1)
          : null,
      locationId: locationId,
      locationName: locationName,
      accountId: accountId,
      accountLabel: accountLabel,
      services: services,
    ),
  );
}

class DebtBackfillDialog extends ConsumerStatefulWidget {
  final DateTime anchorPeriod;
  final DateTime? suggestedEarliestPeriod;
  final int? locationId;
  final String? locationName;
  final int? accountId;
  final String? accountLabel;
  final List<String>? services;

  const DebtBackfillDialog({
    super.key,
    required this.anchorPeriod,
    this.suggestedEarliestPeriod,
    this.locationId,
    this.locationName,
    this.accountId,
    this.accountLabel,
    this.services,
  });

  @override
  ConsumerState<DebtBackfillDialog> createState() => _DebtBackfillDialogState();
}

class _DebtBackfillDialogState extends ConsumerState<DebtBackfillDialog> {
  late DateTime _anchorPeriod;
  String _rateSource = 'tariff_then_anchor';
  int _maxMonths = 120;
  bool _heatingSeasonOnly = false;

  bool _loadingPreview = true;
  bool _applying = false;
  Map<String, dynamic>? _preview;
  String? _error;
  int _request = 0;

  static const _rateOptions = <(String, String, String, String, bool)>[
    (
      'tariff_then_anchor',
      'Тарифы БД → начисление периода',
      'Сначала ищет историю тарифов в разделе «Тарифы» за каждый прошлый месяц (если тариф менялся — учтёт старую ставку). Если за прошлый месяц тарифа нет, берёт начисление из файла импорта.',
      'Для baosna + BD9GISTO и большинства случаев: безопасно и сверяет тарифы.',
      true,
    ),
    (
      'anchor_charge_only',
      'По начислению опорного месяца',
      'Делит входящий долг строго на начисление из загруженного месяца (например, долг 3 081,60 ₽ ÷ 1 027,20 ₽ = 3 мес.), не обращаясь к справочнику тарифов.',
      'Когда тариф за прошлые годы не менялся и нужно разложить 1-в-1 как в файле baosna.',
      false,
    ),
    (
      'tariff_strict',
      'Только по тарифам БД',
      'Считает ежемесячную сумму только как площадь × тариф (или жильцы × тариф) из раздела «Тарифы», игнорируя колонку «Начислено» в файле.',
      'Когда в файле за опорный месяц начисление 0 ₽ или разовый перерасчёт, а в БД заведены точные тарифы.',
      false,
    ),
  ];

  static const _depthOptions = <int>[12, 24, 36, 60, 120];

  @override
  void initState() {
    super.initState();
    _anchorPeriod = DateTime(widget.anchorPeriod.year, widget.anchorPeriod.month, 1);
    _runPreview();
  }

  String get _anchorIso =>
      '${_anchorPeriod.year.toString().padLeft(4, '0')}-'
      '${_anchorPeriod.month.toString().padLeft(2, '0')}-01';

  String get _anchorLabel =>
      '${monthsRu[_anchorPeriod.month]} ${_anchorPeriod.year}';

  Future<void> _pickAnchorPeriod() async {
    final picked = await showMonthYearPickerDialog(
      context: context,
      initialDate: _anchorPeriod,
      firstYear: 2020,
      lastYear: 2100,
      title: 'Опорный месяц',
    );
    if (picked != null && picked != _anchorPeriod && mounted) {
      setState(() => _anchorPeriod = picked);
      _runPreview();
    }
  }

  bool get _showHeatingToggle =>
      widget.services == null ||
      widget.services!.isEmpty ||
      widget.services!.contains('heating');

  Map<String, dynamic> _buildPayload({required bool dryRun}) {
    return <String, dynamic>{
      'anchor_period': _anchorIso,
      if (widget.locationId != null) 'location_id': widget.locationId,
      if (widget.accountId != null) 'account_id': widget.accountId,
      if (widget.services != null && widget.services!.isNotEmpty)
        'services': widget.services,
      'rate_source': _rateSource,
      'max_months': _maxMonths,
      'heating_season_only': _heatingSeasonOnly,
      'dry_run': dryRun,
    };
  }

  Future<void> _runPreview() async {
    if (!mounted) return;
    final request = ++_request;
    final local = ref.read(isOfflineProvider);
    if (local) _rateSource = 'anchor_charge_only';
    if (mounted) {
      setState(() {
        _loadingPreview = true;
        _preview = null;
        _error = null;
      });
    }
    try {
      if (local) {
        final result = await OfflineBillingHistory.estimate(
          ref.read(offlineCacheStoreProvider),
          anchor: _anchorPeriod, location: widget.locationId,
          account: widget.accountId, services: widget.services,
          depth: _maxMonths, heatingSeasonOnly: _heatingSeasonOnly,
        );
        if (!mounted || request != _request) return;
        setState(() {
          _preview = result;
          if (result == null) {
            _error = 'Для оценки нужна полная история платёжных документов. Завершите её загрузку при подключении.';
          }
        });
        return;
      }
      final dio = ref.read(dioProvider);
      final resp = await dio.post(
        '/payment-documents/period/backfill-debt',
        data: _buildPayload(dryRun: true),
        options: Options(
          sendTimeout: const Duration(seconds: 120),
          receiveTimeout: const Duration(seconds: 120),
        ),
      );
      if (resp.statusCode == 200 && resp.data is Map && mounted && request == _request) {
        setState(() {
          _preview = Map<String, dynamic>.from(resp.data as Map);
        });
      }
    } catch (e) {
      if (mounted && request == _request) {
        setState(() => _error = ErrorMessageMapper.map(e));
      }
    } finally {
      if (mounted && request == _request) setState(() => _loadingPreview = false);
    }
  }

  Future<void> _applyBackfill() async {
    if (_applying || _loadingPreview) return;
    setState(() {
      _applying = true;
      _error = null;
    });
    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.post(
        '/payment-documents/period/backfill-debt',
        data: _buildPayload(dryRun: false),
        options: Options(
          sendTimeout: const Duration(seconds: 180),
          receiveTimeout: const Duration(seconds: 180),
        ),
      );
      if (resp.statusCode == 200 && resp.data is Map && mounted) {
        Navigator.of(context).pop(Map<String, dynamic>.from(resp.data as Map));
        return;
      }
    } catch (e) {
      if (mounted) {
        setState(() => _error = ErrorMessageMapper.map(e));
      }
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  String _scopeText() {
    if (widget.accountId != null) {
      return widget.accountLabel ?? 'Л/С #${widget.accountId}';
    }
    if (widget.locationId != null) {
      return widget.locationName ?? 'Дом #${widget.locationId}';
    }
    return widget.locationName ?? 'Все дома';
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final green = AppTheme.green(context);
    final orange = AppTheme.orange(context);
    final red = AppTheme.red(context);
    final indigo = AppTheme.systemIndigo;

    final p = _preview;
    final accountsProcessed = (p?['accounts_processed'] as num?)?.toInt() ?? 0;
    final monthsCreated = (p?['months_created'] as num?)?.toInt() ?? 0;
    final offline = ref.watch(isOfflineProvider);
    ref.listen<bool>(isOfflineProvider, (previous, next) {
      if (previous != next && !_applying) _runPreview();
    });
    final canApply = !offline && p?['offline_estimate'] != true && !_loadingPreview && !_applying && accountsProcessed > 0 && monthsCreated > 0;

    return AlertDialog(
      key: const Key('debt_backfill_dialog'),
      title: Row(
        children: [
          IosSquircleIcon(
            icon: Icons.auto_fix_high_rounded,
            color: indigo,
            size: 38,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Распределение долга по месяцам',
                  style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700),
                ),
                Text(
                  'Опорный период: $_anchorLabel · ${_scopeText()}',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w400,
                    color: cs.onSurface.withAlpha(155),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 660,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Описание принципа
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: indigo.withAlpha(20),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: indigo.withAlpha(70), width: 0.8),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.info_outline_rounded, size: 17, color: indigo),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        offline
                            ? 'Оценка по начислению опорного месяца без сверки тарифов. '
                              'Документы не изменятся. После подключения расчёт проверит сервер.'
                            : 'Раскладывает входящую задолженность ($_anchorLabel) назад по '
                        'месяцам с учётом тарифов. Опорный документ $_anchorLabel и '
                        'кассовые операции не изменяются; разбивку можно отменить.',
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.35,
                          color: cs.onSurface.withAlpha(220),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),

              // Выбор опорного периода (когда открыто не для фиксированного одного ЛС)
              if (widget.accountId == null) ...[
                InkWell(
                  key: const Key('backfill_period_picker_btn'),
                  borderRadius: BorderRadius.circular(10),
                  onTap: (_applying || _loadingPreview) ? null : _pickAnchorPeriod,
                  child: InputDecorator(
                    decoration: const InputDecoration(
                      labelText: 'Опорный период импорта',
                      isDense: true,
                      border: OutlineInputBorder(),
                      prefixIcon: Icon(Icons.calendar_month_rounded, size: 19),
                      suffixIcon: Icon(Icons.chevron_right_rounded, size: 19),
                    ),
                    child: Text(
                      _anchorLabel,
                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
              ],

              // Настройки алгоритма: понятные карточки с подробным объяснением каждого режима
              Text(
                'Как считать ежемесячное начисление:',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: cs.onSurface.withAlpha(210),
                ),
              ),
              const SizedBox(height: 6),
              Column(
                key: const Key('backfill_rate_source_options'),
                children: _rateOptions.where((o) => !offline || o.$1 == 'anchor_charge_only').map((o) {
                  final value = o.$1;
                  final title = o.$2;
                  final how = o.$3;
                  final when = o.$4;
                  final recommended = o.$5;
                  final selected = _rateSource == value;
                  final disabled = _applying || _loadingPreview;

                  return Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: InkWell(
                      key: ValueKey('backfill_rate_$value'),
                      borderRadius: BorderRadius.circular(10),
                      onTap: disabled
                          ? null
                          : () {
                              if (_rateSource == value) return;
                              setState(() => _rateSource = value);
                              _runPreview();
                            },
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 140),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(10),
                          color: selected
                              ? indigo.withAlpha(24)
                              : cs.surfaceContainerHighest.withAlpha(55),
                          border: Border.all(
                            color: selected
                                ? indigo
                                : cs.outlineVariant.withAlpha(120),
                            width: selected ? 1.4 : 0.8,
                          ),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(top: 1),
                              child: Icon(
                                selected
                                    ? Icons.radio_button_checked_rounded
                                    : Icons.radio_button_unchecked_rounded,
                                size: 18,
                                color: selected
                                    ? indigo
                                    : cs.onSurface.withAlpha(130),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 4,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: [
                                      Text(
                                        title,
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w700,
                                          color: selected
                                              ? indigo
                                              : cs.onSurface,
                                        ),
                                      ),
                                      if (recommended)
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 6,
                                            vertical: 1.5,
                                          ),
                                          decoration: BoxDecoration(
                                            color: green.withAlpha(28),
                                            borderRadius:
                                                BorderRadius.circular(6),
                                            border: Border.all(
                                              color: green.withAlpha(110),
                                              width: 0.7,
                                            ),
                                          ),
                                          child: Text(
                                            'Рекомендуется',
                                            style: TextStyle(
                                              fontSize: 10,
                                              fontWeight: FontWeight.w700,
                                              color: green,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    how,
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      height: 1.32,
                                      color: cs.onSurface.withAlpha(195),
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    'Когда выбирать: $when',
                                    style: TextStyle(
                                      fontSize: 11,
                                      height: 1.3,
                                      fontWeight: FontWeight.w600,
                                      color: selected
                                          ? indigo.withAlpha(220)
                                          : cs.onSurface.withAlpha(145),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
              const SizedBox(height: 6),

              // Глубина разбивки
              Row(
                children: [
                  Text(
                    'Макс. глубина:',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurface.withAlpha(200),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: _depthOptions.map((m) {
                        final selected = _maxMonths == m;
                        return ChoiceChip(
                          key: ValueKey('backfill_depth_$m'),
                          label: Text(
                            m == 120 ? 'До 10 лет (120)' : '$m мес.',
                            style: const TextStyle(fontSize: 12),
                          ),
                          selected: selected,
                          visualDensity: VisualDensity.compact,
                          onSelected: (_applying || _loadingPreview)
                              ? null
                              : (sel) {
                                  if (!sel || _maxMonths == m) return;
                                  setState(() => _maxMonths = m);
                                  _runPreview();
                                },
                        );
                      }).toList(),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 3),
              Text(
                'Сколько прошлых месяцев создать максимум: «До 10 лет (120)» разложит весь долг без остатка; «36 мес.» — только за последние 3 года (остаток старше 3 лет останется входящим).',
                style: TextStyle(fontSize: 11, height: 1.3, color: cs.onSurface.withAlpha(145)),
              ),

              if (_showHeatingToggle) ...[
                const SizedBox(height: 4),
                SwitchListTile.adaptive(
                  key: const Key('backfill_heating_season_switch'),
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text(
                    'Отопление только в отопительный сезон (окт–апр)',
                    style: TextStyle(fontSize: 12.5),
                  ),
                  value: _heatingSeasonOnly,
                  onChanged: (_applying || _loadingPreview)
                      ? null
                      : (v) {
                          setState(() => _heatingSeasonOnly = v);
                          _runPreview();
                        },
                ),
              ],

              const Divider(height: 20),

              if (_loadingPreview)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 28),
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CircularProgressIndicator(),
                        SizedBox(height: 10),
                        Text('Расчёт предпросмотра и сверка тарифов...'),
                      ],
                    ),
                  ),
                )
              else if (_error != null)
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: red.withAlpha(24),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: red.withAlpha(90)),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.error_outline_rounded, color: red, size: 18),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _error!,
                          style: TextStyle(fontSize: 12.5, color: red),
                        ),
                      ),
                    ],
                  ),
                )
              else if (p != null)
                _buildPreviewSummary(context, p, green, orange, red, indigo),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _applying ? null : () => Navigator.of(context).pop(null),
          child: const Text('Отмена'),
        ),
        FilledButton.icon(
          key: const Key('backfill_apply_btn'),
          onPressed: canApply ? _applyBackfill : null,
          icon: _applying
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                )
              : const Icon(Icons.auto_fix_high_rounded, size: 18),
          label: Text(
            _applying
                ? 'Распределение...'
                : offline ? 'Оценка без сети ($monthsCreated ПД)' : 'Распределить по месяцам ($monthsCreated ПД)',
          ),
          style: FilledButton.styleFrom(backgroundColor: indigo),
        ),
      ],
    );
  }

  Widget _buildPreviewSummary(
    BuildContext context,
    Map<String, dynamic> p,
    Color green,
    Color orange,
    Color red,
    Color indigo,
  ) {
    final cs = Theme.of(context).colorScheme;
    final accountsProcessed = (p['accounts_processed'] as num?)?.toInt() ?? 0;
    final accountsWithDebt = (p['accounts_with_debt'] as num?)?.toInt() ?? 0;
    final monthsCreated = (p['months_created'] as num?)?.toInt() ?? 0;
    final distinctPeriods = (p['distinct_periods_count'] as num?)?.toInt() ?? 0;
    final earliestLabel = p['earliest_label']?.toString();
    final latestLabel = p['latest_label']?.toString();
    final distributed = (p['total_debt_distributed'] as num?)?.toDouble() ?? 0;
    final uncovered = (p['total_debt_uncovered'] as num?)?.toDouble() ?? 0;
    final replaced = (p['accounts_replaced_existing_backfill'] as num?)?.toInt() ?? 0;
    final skipHistory = (p['accounts_skipped_has_history'] as num?)?.toInt() ?? 0;
    final skipNoRate = (p['accounts_skipped_no_rate'] as num?)?.toInt() ?? 0;
    final skipProtected = (p['accounts_skipped_protected'] as num?)?.toInt() ?? 0;
    final tariffMatched = (p['tariff_exact_matches'] as num?)?.toInt() ?? 0;
    final tariffMismatch = (p['tariff_mismatches'] as num?)?.toInt() ?? 0;

    final samples = (p['sample_accounts'] as List?)
            ?.whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList() ??
        const <Map<String, dynamic>>[];
    final skippedSamples = (p['skipped_samples'] as List?)
            ?.whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList() ??
        const <Map<String, dynamic>>[];

    if (accountsProcessed == 0) {
      final suggested = widget.suggestedEarliestPeriod;
      final canJumpEarliest = skipHistory > 0 &&
          suggested != null &&
          (suggested.year != _anchorPeriod.year ||
              suggested.month != _anchorPeriod.month);
      final suggestedLabel = suggested != null
          ? '${monthsRu[suggested.month]} ${suggested.year}'
          : null;
      return Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: orange.withAlpha(22),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: orange.withAlpha(80)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              accountsWithDebt == 0
                  ? 'В периоде $_anchorLabel нет лицевых счетов с входящей задолженностью.'
                  : 'Нет лицевых счетов, доступных для распределения.',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: orange),
            ),
            if (skipHistory > 0 || skipNoRate > 0 || skipProtected > 0) ...[
              const SizedBox(height: 6),
              Text(
                [
                  if (skipHistory > 0) 'Уже есть история ПД: $skipHistory ЛС',
                  if (skipNoRate > 0) 'Не найдена ставка/тариф: $skipNoRate ЛС',
                  if (skipProtected > 0) 'Защищено (есть оплаты/ГИС): $skipProtected ЛС',
                ].join(' · '),
                style: TextStyle(fontSize: 12, color: cs.onSurface.withAlpha(180)),
              ),
            ],
            if (skipHistory > 0) ...[
              const SizedBox(height: 8),
              Text(
                'Распределять входящий долг нужно от самого раннего месяца учёта (без предшествующих ПД).',
                style: TextStyle(fontSize: 11.5, color: cs.onSurface.withAlpha(185)),
              ),
            ],
            if (canJumpEarliest && suggestedLabel != null) ...[
              const SizedBox(height: 10),
              FilledButton.tonalIcon(
                key: const Key('backfill_jump_earliest_btn'),
                onPressed: _loadingPreview
                    ? null
                    : () {
                        setState(() => _anchorPeriod = suggested);
                        _runPreview();
                      },
                icon: const Icon(Icons.history_rounded, size: 18),
                label: Text('Выбрать самый ранний период ($suggestedLabel)'),
              ),
            ],
          ],
        ),
      );
    }

    final rangeStr = (earliestLabel != null && latestLabel != null)
        ? (earliestLabel == latestLabel
            ? earliestLabel
            : '$earliestLabel — $latestLabel')
        : '—';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            IosStatusPill(label: 'Абонентов: $accountsProcessed ЛС', color: indigo),
            IosStatusPill(label: 'Создастся: $monthsCreated ПД', color: green),
            IosStatusPill(label: 'Периодов: $distinctPeriods мес.', color: AppTheme.accent(context)),
            IosStatusPill(label: 'Сумма долга: ${formatRub(distributed)}', color: green),
            if (tariffMatched > 0)
              Tooltip(
                message: 'У $tariffMatched абонентов начисление из файла совпало с расчётом «тариф × площадь»',
                child: IosStatusPill(
                  label: 'Сверка тарифа OK: $tariffMatched',
                  color: AppTheme.systemMint,
                ),
              ),
            if (tariffMismatch > 0)
              Tooltip(
                message: 'У $tariffMismatch абонентов начисление из файла отличается от «тариф × площадь» (например, льгота или перерасчёт)',
                child: IosStatusPill(
                  label: 'Отличается от тарифа: $tariffMismatch',
                  color: orange,
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          'Охват расчётных месяцев: $rangeStr',
          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
        ),
        if (replaced > 0 ||
            skipHistory > 0 ||
            skipNoRate > 0 ||
            skipProtected > 0 ||
            uncovered > 0.005) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(9),
            decoration: BoxDecoration(
              color: orange.withAlpha(20),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: orange.withAlpha(80)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (replaced > 0)
                  Text(
                    '• Пересоздание прошлой разбивки: $replaced ЛС',
                    style: TextStyle(fontSize: 11.5, color: cs.onSurface.withAlpha(210)),
                  ),
                if (uncovered > 0.005)
                  Text(
                    '• Не покрыто лимитом $_maxMonths мес.: ${formatRub(uncovered)} (останется входящим остатком самого раннего месяца)',
                    style: TextStyle(fontSize: 11.5, color: orange, fontWeight: FontWeight.w600),
                  ),
                if (skipHistory > 0)
                  Text(
                    '• Пропущено (уже есть реальная история ПД): $skipHistory ЛС',
                    style: TextStyle(fontSize: 11.5, color: cs.onSurface.withAlpha(210)),
                  ),
                if (skipNoRate > 0)
                  Text(
                    '• Пропущено (не найдена ставка/начисление): $skipNoRate ЛС',
                    style: TextStyle(fontSize: 11.5, color: red),
                  ),
                if (skipProtected > 0)
                  Text(
                    '• Пропущено (на расчётных ПД есть оплаты/ГИС): $skipProtected ЛС',
                    style: TextStyle(fontSize: 11.5, color: red),
                  ),
              ],
            ),
          ),
        ],

        if (samples.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(
            'Предпросмотр: как разделится долг (первые ${samples.length} из $accountsProcessed ЛС)',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: cs.onSurface.withAlpha(220),
            ),
          ),
          const SizedBox(height: 3),
          Text(
            'Пока ничего не сохранено — ниже показано, на какие месяцы разобьётся входящий долг каждого абонента после нажатия кнопки «Распределить».',
            style: TextStyle(
              fontSize: 11.5,
              height: 1.3,
              color: cs.onSurface.withAlpha(155),
            ),
          ),
          const SizedBox(height: 8),
          // Понятная расшифровка обозначений
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: cs.surfaceContainerHighest.withAlpha(70),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: cs.outlineVariant.withAlpha(110)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Расшифровка таблицы:',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: cs.onSurface.withAlpha(185),
                  ),
                ),
                const SizedBox(height: 4),
                _legendItem(
                  context,
                  badge: 'Долг справа',
                  badgeColor: indigo,
                  text: 'общий входящий долг абонента, который раскладываем по месяцам.',
                ),
                const SizedBox(height: 3),
                _legendItem(
                  context,
                  badge: 'Остаток за неполный мес.',
                  badgeColor: AppTheme.accent(context),
                  text: 'не ошибка — просто долг не делится на целое число месяцев, поэтому хвостик попадает в самый ранний месяц.',
                ),
                const SizedBox(height: 3),
                _legendItem(
                  context,
                  badge: '✓ Совпало с тарифом',
                  badgeColor: green,
                  text: 'месячное начисление из загруженного файла совпало с формулой «тариф × площадь» (ставка проверена).',
                ),
                if (tariffMismatch > 0) ...[
                  const SizedBox(height: 3),
                  _legendItem(
                    context,
                    badge: '⚠ Отличается от тарифа',
                    badgeColor: orange,
                    text: 'начисление в файле не равно «тариф × площадь» (например, льгота или перерасчёт) — долг всё равно разложен.',
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 8),
          Container(
            constraints: const BoxConstraints(maxHeight: 260),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: cs.outlineVariant.withAlpha(130)),
            ),
            child: ListView.separated(
              shrinkWrap: true,
              itemCount: samples.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (ctx, i) {
                final s = samples[i];
                final accNum = s['account_number']?.toString() ?? '—';
                final fio = s['fio']?.toString() ?? '';
                final area = (s['area'] as num?)?.toDouble() ?? 0;
                final ds = (s['debt_start'] as num?)?.toDouble() ?? 0;
                final mCh = (s['monthly_charge'] as num?)?.toDouble() ?? 0;
                final cnt = (s['months_count'] as num?)?.toInt() ?? 0;
                final pFrom = s['period_from_label']?.toString() ?? '—';
                final pTo = s['period_to_label']?.toString() ?? '—';
                final oldestAmt = (s['oldest_month_amount'] as num?)?.toDouble() ?? 0;
                final remUncovered = (s['uncovered_remainder'] as num?)?.toDouble() ?? 0;
                final tCheck = s['tariff_check']?.toString() ?? '';
                final isPartialOldest = mCh > 0.005 && (mCh - oldestAmt).abs() > 0.1;
                final accent = AppTheme.accent(ctx);

                // Понятное описание раскладки: «8 полн. мес. × 1 030,80 ₽» или «~1 030,80 ₽/мес»
                final String periodLine;
                if (cnt <= 1) {
                  periodLine = isPartialOldest
                      ? '$pFrom (1 неполн. мес., норма ${formatRub(mCh)}/мес)'
                      : '$pFrom (1 полный мес. · ${formatRub(mCh)})';
                } else if (isPartialOldest) {
                  final fullMonths = cnt - 1;
                  final uniformMath =
                      ((fullMonths * mCh + oldestAmt) - ds).abs() <= 0.15;
                  periodLine = uniformMath
                      ? '$pFrom — $pTo ($cnt мес.): $fullMonths полн. × ${formatRub(mCh)}'
                      : '$pFrom — $pTo ($cnt мес., ~${formatRub(mCh)}/мес)';
                } else {
                  final uniformMath = (cnt * mCh - ds).abs() <= 0.15;
                  periodLine = uniformMath
                      ? '$pFrom — $pTo ($cnt полн. мес. × ${formatRub(mCh)})'
                      : '$pFrom — $pTo ($cnt мес., ~${formatRub(mCh)}/мес)';
                }

                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              'Л/С $accNum${fio.isNotEmpty ? ' · $fio' : ''}${area > 0 ? ' (${area.toStringAsFixed(1)} м²)' : ''}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            'Долг: ${formatRub(ds)}',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: indigo,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            periodLine,
                            style: TextStyle(fontSize: 11.5, color: cs.onSurface.withAlpha(205)),
                          ),
                          if (isPartialOldest)
                            Tooltip(
                              message:
                                  'Долг ${formatRub(ds)} не делится ровно на ${formatRub(mCh)}/мес — неполный остаток ${formatRub(oldestAmt)} записан в самый ранний месяц ($pFrom).',
                              child: _miniChip(
                                label: '+ остаток за $pFrom: ${formatRub(oldestAmt)}',
                                color: accent,
                              ),
                            ),
                          if (tCheck == 'matched')
                            Tooltip(
                              message:
                                  'Ежемесячное начисление (${formatRub(mCh)}) совпало с расчётом «тариф БД × площадь».',
                              child: _miniChip(
                                label: '✓ Совпало с тарифом',
                                color: green,
                              ),
                            )
                          else if (tCheck == 'mismatch')
                            Tooltip(
                              message:
                                  'Начисление в файле (${formatRub(mCh)}) отличается от «тариф БД × площадь» (возможна льгота, перерасчёт или свой тариф).',
                              child: _miniChip(
                                label: '⚠ Отличается от тарифа',
                                color: orange,
                              ),
                            )
                          else if (tCheck == 'no_tariff')
                            Tooltip(
                              message:
                                  'В справочнике тарифов не задан тариф — использована сумма начисления из опорного месяца.',
                              child: _miniChip(
                                label: 'По начислению из файла',
                                color: cs.onSurface.withAlpha(150),
                              ),
                            ),
                          if (remUncovered > 0.005)
                            _miniChip(
                              label: 'Свыше $_maxMonths мес.: ${formatRub(remUncovered)}',
                              color: orange,
                            ),
                        ],
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],

        if (skippedSamples.isNotEmpty) ...[
          const SizedBox(height: 10),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            dense: true,
            title: Text(
              'Пропущенные счета (${skippedSamples.length})',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: orange),
            ),
            children: skippedSamples
                .map(
                  (s) => ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      'Л/С ${s['account_number'] ?? '—'} · ${s['fio'] ?? ''}',
                      style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(
                      s['detail']?.toString() ?? '',
                      style: const TextStyle(fontSize: 11),
                    ),
                  ),
                )
                .toList(),
          ),
        ],
      ],
    );
  }

  Widget _miniChip({required String label, required Color color}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withAlpha(24),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withAlpha(90), width: 0.7),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }

  Widget _legendItem(
    BuildContext context, {
    required String badge,
    required Color badgeColor,
    required String text,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _miniChip(label: badge, color: badgeColor),
        const SizedBox(width: 6),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(top: 1.5),
            child: Text(
              '— $text',
              style: TextStyle(
                fontSize: 11,
                height: 1.28,
                color: cs.onSurface.withAlpha(180),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
