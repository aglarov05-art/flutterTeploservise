import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/meter_models.dart';
import '../services/base_api_service.dart';
import '../services/resource_billing_service.dart';
import '../utils/app_theme.dart';
import '../utils/error_message_mapper.dart';
import '../utils/meter_number.dart';
import 'ios_ui.dart';

String chargeLabel(BillingRow line) =>
    (line['label'] ??
            basicBillingServices[line['service']] ??
            line['service'] ??
            'Услуга')
        .toString();

String chargeMode(BillingRow line) {
  final mode = billingModeLabel(line['mode'], gap: line['gap']);
  final policy = line['policy_mode'] ?? line['policy'];
  return policy is String && policy != 'auto' ? '$mode · вручную' : mode;
}

/// Показываем сохранённый сервером снимок. Текущие цены и новые показания
/// не должны менять расшифровку уже выставленного документа.
class ChargeBreakdownCard extends StatelessWidget {
  final BillingRow line;
  final bool includeAccount;
  const ChargeBreakdownCard(
    this.line, {
    super.key,
    this.includeAccount = false,
  });

  @override
  Widget build(BuildContext context) {
    final automatic = MeterNumber.tryParse(line['auto_recalc']?.toString());
    final recalc = MeterNumber.tryParse(line['recalc']?.toString()) ?? automatic;
    final unit = line['unit'] ?? '';
    final resource = line['resource']?.toString() ?? '';
    final meters = billingRows(line['meters']);
    final rates = line['rates'] is List ? line['rates'] as List : const [];
    final notes = [
      if (line['volume'] != null) '${billingNumber(line['volume'])} $unit',
      if (rates.length > 1)
        for (final (i, rate) in rates.indexed)
          'Т${i + 1} ${billingNumber(rate)} ₽/$unit'
      else if (line['rate'] != null)
        'Тариф ${billingNumber(line['rate'])} ₽${unit == '' ? '' : '/$unit'}',
      if (line['heat_volume'] != null)
        'Подогрев ${billingNumber(line['heat_volume'])} Гкал × ${billingNumber(line['heat_rate'])} ₽/Гкал',
      if (line['house_volume'] != null)
        'ОДПУ ${billingNumber(line['house_volume'])} $unit',
      if (line['individual_volume'] != null)
        'Помещения ${billingNumber(line['individual_volume'])} $unit',
    ];
    return IosGlassCard(
      padding: const EdgeInsets.all(14),
      margin: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (includeAccount)
            Text(
              'ЛС ${line['account_number'] ?? line['account_id']}',
              style: Theme.of(context).textTheme.labelMedium,
            ),
          Wrap(
            spacing: 10,
            runSpacing: 4,
            children: [
              Text(
                chargeLabel(line),
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              Text(
                billingNumber(line['amount'], money: true),
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: AppTheme.accent(context),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          IosStatusPill(
            label: chargeMode(line),
            color: AppTheme.accent(context),
            maxLines: 2,
          ),
          if (line['formula'] != null)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: SelectableText(line['formula'].toString()),
            ),
          if (notes.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                notes.join(' · '),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          if (recalc != null &&
              (!recalc.isZero || automatic?.isZero == false))
            Text(
              'Перерасчёт ${billingNumber(recalc, money: true)}',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          if (automatic != null && !automatic.isZero && recalc != automatic)
            Text('В том числе зачёт среднего ${billingNumber(automatic, money: true)}'),
          for (final credit in billingRows(line['reversed_estimates']))
            Text(
              'Зачтено за ${credit['period']} · ${billingNumber(credit['volume'])} $unit · ${billingNumber(credit['amount'], money: true)}',
            ),
          for (final m in meters) ...[
            const Divider(),
            Text(
              '${m['kind'] == 'collective' ? 'ОДПУ' : 'ПУ'} № ${m['serial'] ?? m['meter_id']}'
              '${m['reading_type'] == null ? '' : ' · ${MeterUiHelper.readingTypeLabel(m['reading_type'])}'}',
            ),
            Text(
              '${m['volume_mode'] == true ? 'Расход' : '${_values(m['prev'])} →'} ${_values(m['curr'])} '
              '${MeterUiHelper.unitLabel(resource, m['unit_code']?.toString())}'
              '${m['coeff'] == null ? '' : ' · К = ${billingNumber(m['coeff'])}'}'
              '${m['is_rollover'] == true ? ' · Переход через ноль' : ''}',
            ),
          ],
        ],
      ),
    );
  }

  String _values(Object? data) {
    if (data is! List) return billingNumber(data);
    if (data.isEmpty) return '—';
    return data.indexed
        .where((e) => e.$2 != null)
        .map(
          (e) =>
              '${data.length > 1 ? 'Т${e.$1 + 1} ' : ''}${billingNumber(e.$2)}',
        )
        .join(' / ');
  }
}

Future<void> showChargeBreakdown(
  BuildContext context,
  WidgetRef ref, {
  required int documentId,
  Object? snapshot,
  String? service,
  bool pending = false,
}) async {
  final api = snapshot is Map
      ? null
      : ResourceBillingService(ref.read(dioProvider));
  // Быстрый ответ из офлайн-кэша может прийти ещё до первого кадра диалога.
  // Создаём Future при построении FutureBuilder, когда он уже может подписаться.
  late final load = api == null
      ? Future.value(billingDetails(snapshot))
      : api
            .breakdown(documentId: documentId)
            .then((r) => billingDetails(r['charge_breakdown']));
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 24),
      title: const Text('Расчёт начислений'),
      scrollable: true,
      content: SizedBox(
        width: 520,
        child: FutureBuilder(
          future: load,
          builder: (_, result) {
            if (result.hasError) {
              return Text(ErrorMessageMapper.map(result.error!));
            }
            if (!result.hasData) return const LinearProgressIndicator();
            final lines = result.data!.entries.where(
              (e) => service == null || service == e.key,
            );
            if (lines.isEmpty) {
              return const Text(
                'В документе нет сохранённой расшифровки для этой суммы.',
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (pending)
                  const Text(
                    'Показан расчёт на сервере. Изменения из офлайн-очереди ещё не учтены.',
                  ),
                for (final line in lines) ChargeBreakdownCard(line.value),
              ],
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Закрыть'),
        ),
      ],
    ),
  );
}
