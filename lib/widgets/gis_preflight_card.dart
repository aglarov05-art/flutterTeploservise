import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/offline_identity.dart';
import '../services/gis_service.dart';
import '../services/realtime_event_bus.dart';
import '../services/tenant_service.dart';
import '../utils/app_theme.dart';
import 'ios_ui.dart';
import 'month_year_picker_dialog.dart';

typedef GisPdPeriod = ({DateTime? period, DateTime? from, DateTime? to});

final gisPreflightProvider = FutureProvider.autoDispose
    .family<GisPreflight, GisPdPeriod>((ref, selection) {
      ref.watch(offlineIdentityProvider);
      ref.watch(currentOrganizationProvider);
      final token = CancelToken();
      ref.onDispose(token.cancel);
      final changes = ref
          .read(realtimeEventBusProvider)
          .onEntitiesCoalesced({
            'org_requisites',
            'saved_location',
            'account',
            'payment_document',
            'tariff',
            'extra_service',
            'extra_service_subscriber',
            'gis_pd_penalty',
            'gis_pd_debt',
            'gis_pd_energy',
            'gis_pd_requisite',
            'gis_pd_payment_notice',
            'gis_pd_service_status',
          }, readsFromServer: true)
          .listen((_) => ref.invalidateSelf());
      ref.onDispose(changes.cancel);
      return ref
          .watch(gisServiceProvider)
          .preflight(
            period: selection.period,
            periodFrom: selection.from,
            periodTo: selection.to,
            cancelToken: token,
          );
    }, retry: (_, _) => null);

class GisPreflightCard extends StatelessWidget {
  const GisPreflightCard({
    super.key,
    required this.selection,
    required this.check,
    required this.busy,
    required this.onRefresh,
    required this.onRequisites,
    required this.onProblems,
    required this.onPickMonth,
    this.requisitesOnly = false,
  });

  final GisPdPeriod selection;
  final AsyncValue<GisPreflight> check;
  final bool busy;
  final bool requisitesOnly;
  final VoidCallback onRefresh;
  final VoidCallback? onRequisites;
  final VoidCallback onProblems;
  final VoidCallback onPickMonth;

  String get _periodLabel {
    final (:period, :from, :to) = selection;
    if (period != null) return formatMonthYearRu(period);
    if (from == null && to == null) return 'Все месяцы';
    final start = from == null ? 'С начала' : formatMonthYearRu(from);
    final end = to == null ? 'по сегодня' : formatMonthYearRu(to);
    return '$start — $end';
  }

  @override
  Widget build(BuildContext context) {
    final summary = check.asData?.value;
    final red = AppTheme.red(context);
    final orange = AppTheme.orange(context);
    final accent = AppTheme.accent(context);
    final hasError = summary?.valid == false || check.hasError;
    const strong = TextStyle(fontSize: 14, fontWeight: FontWeight.w600);

    return IosGlassCard(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.fromLTRB(14, 10, 12, 12),
      child: DefaultTextStyle.merge(
        style: const TextStyle(fontSize: 13, height: 1.4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                IosSquircleIcon(
                  icon: hasError
                      ? Icons.error_outline
                      : Icons.fact_check_outlined,
                  color: hasError ? red : accent,
                  soft: true,
                ),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    'Проверка готовности перед выгрузкой',
                    style: strong,
                  ),
                ),
                IconButton(
                  onPressed: busy || check.isLoading ? null : onRefresh,
                  tooltip: 'Повторить проверку',
                  icon: const Icon(Icons.refresh_rounded),
                ),
              ],
            ),
            if (check.isLoading)
              const LinearProgressIndicator()
            else if (summary == null)
              const Text('Не удалось проверить данные. Повторите проверку.')
            else ...[
              if (!summary.valid)
                Text(
                  'Исправьте реквизиты для выгрузки ПД, оплат и квитирования.',
                  style: strong.copyWith(color: red),
                ),
              for (final error in summary.errors)
                Text(error, style: TextStyle(color: red)),
              for (final warning in summary.warnings)
                Text(warning, style: TextStyle(color: orange)),
              if (!summary.valid || summary.warnings.isNotEmpty) ...[
                if (onRequisites == null)
                  const Text('Попросите администратора проверить реквизиты.')
                else
                  TextButton.icon(
                    onPressed: busy ? null : onRequisites,
                    icon: const Icon(Icons.account_balance_outlined, size: 18),
                    label: const Text('Реквизиты организации'),
                  ),
              ] else
                Text(
                  'Реквизиты проверены',
                  style: TextStyle(color: AppTheme.green(context)),
                ),
              if (!requisitesOnly) ...[
                const Divider(),
                Text(
                  'Домов ${summary.houses.total} · Лицевых счетов ${summary.accounts.total}',
                  style: strong,
                ),
                if (summary.houses.missingFias + summary.houses.missingOktmo >
                    0)
                  Text(
                    'Домов без ФИАС ${summary.houses.missingFias} · без ОКТМО ${summary.houses.missingOktmo}',
                  ),
                if (summary.accounts.missingFias +
                        summary.accounts.missingPremise >
                    0)
                  Text(
                    'Счетов без ФИАС ${summary.accounts.missingFias} · без помещения ${summary.accounts.missingPremise}',
                  ),
                if (summary.accounts.missingJku +
                        summary.accounts.missingGisNumber >
                    0)
                  Text(
                    'Счетов без ИЖКУ ${summary.accounts.missingJku} · без номера помещения ГИС ${summary.accounts.missingGisNumber}',
                  ),
                if (summary.accounts.missingGisNumber > 0)
                  const Text(
                    'Скачайте на портале «Экспорт лицевых счетов, оснований и помещений» '
                    'и загрузите в приложение в режиме «Только пустые».',
                  ),
                const Divider(),
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    const Text('Платёжные документы', style: strong),
                    TextButton.icon(
                      onPressed: busy ? null : onPickMonth,
                      icon: const Icon(Icons.calendar_month_outlined, size: 17),
                      label: Text(_periodLabel),
                    ),
                  ],
                ),
                Text(
                  'Готово ${summary.documents.ready} из ${summary.documents.total} · С проблемами ${summary.documents.problems}',
                ),
                Text(
                  'С авансом ${summary.documents.withAdvance} · С перерасчётом ${summary.documents.withRecalculation}',
                ),
                if (summary.documents.problems > 0) ...[
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: busy ? null : onProblems,
                    icon: const Icon(Icons.file_download_outlined, size: 18),
                    label: const Text('Скачать список проблем'),
                  ),
                ],
              ],
            ],
          ],
        ),
      ),
    );
  }
}
