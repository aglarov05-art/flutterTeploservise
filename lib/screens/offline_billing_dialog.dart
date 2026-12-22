import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/permission_key.dart';
import '../providers/offline_edit_permission.dart';
import '../repositories/offline_outbox_repository.dart';
import '../services/offline_billing.dart';
import '../services/offline_cache_store.dart';
import '../services/permission_service.dart';
import '../utils/error_message_mapper.dart';
import '../utils/meter_number.dart';

String _formatCents(int cents) => MeterNumber.fromScaled(
  BigInt.from(cents) * (MeterNumber.scaleFactor ~/ BigInt.from(100)),
).format(comma: true, minFrac: 2, maxFrac: 2);

Future<void> showOfflineBillingDialog(
  BuildContext context,
  WidgetRef ref, {
  required DateTime month,
  required int? location,
  required String locationName,
  required Map<String, String> serviceLabels,
  required Set<String>? selected,
  required bool copyPrevious,
  required bool closing,
}) async {
  final billing = OfflineBilling(ref.read(offlineCacheStoreProvider));
  final actor = ref.read(outboxActorScopeProvider);
  final repo = ref.read(offlineOutboxRepositoryProvider);
  final serviceKeys = selected ?? serviceLabels.keys.toSet();
  bool allowed() =>
      ref.read(canEditOfflineProvider) &&
      ref
          .read(permissionStateProvider)
          .hasPermission(PermissionKey.accountCreate);
  final date = DateTime(
    month.year,
    month.month,
  ).toIso8601String().substring(0, 10);
  final label = closing ? 'Закрыть период' : 'Начислить';
  final title = '$label · ${date.substring(0, 7)} · $locationName';
  try {
    final snapshot = await billing.revision();
    final preview = await billing.preview(
      month,
      location,
      serviceKeys,
      copyPrevious: !closing && copyPrevious,
      closing: closing,
      allServices: selected == null,
    );
    if (!context.mounted) return;
    final permitted = allowed();
    final canSend =
        permitted &&
        snapshot != null &&
        preview.accounts > 0 &&
        (!closing || preview.documents > 0);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Лицевых счетов в домах на балансе — ${preview.accounts}'),
              if (closing)
                Text('Документов за месяц — ${preview.documents}')
              else ...[
                const SizedBox(height: 8),
                Text(serviceKeys.map((k) => serviceLabels[k] ?? k).join(', ')),
                if (preview.estimatedCents case final cents?) ...[
                  Text('Предварительно по основным услугам — ${_formatCents(cents)} ₽'),
                  const Text(
                    'Оценка не учитывает допуслуги и индивидуальные ставки. Окончательную сумму рассчитает сервер.',
                  ),
                ] else
                  const Text(
                    'Сумму рассчитает сервер при подключении. Для проверки показаний, нормативов и распределения по дому откройте предпросмотр онлайн.',
                  ),
              ],
              const SizedBox(height: 12),
              Text(
                !permitted
                    ? 'Недостаточно прав для отложенного расчёта.'
                    : snapshot == null
                    ? 'Для отложенного расчёта сначала завершите загрузку базы.'
                    : !canSend
                    ? 'Нет данных для выбранного дома и периода.'
                    : 'При восстановлении связи сервер выполнит команду автоматически. Если исходные данные изменились, команду придётся проверить заново.',
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(canSend ? 'Отмена' : 'Закрыть'),
          ),
          if (canSend)
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Выполнить при подключении'),
            ),
        ],
      ),
    );
    if (!context.mounted ||
        confirmed != true ||
        snapshot == null ||
        !allowed()) {
      return;
    }
    final current = ref.read(outboxActorScopeProvider);
    if (current.userId != actor.userId ||
        current.organizationId != actor.organizationId) {
      return;
    }
    await billing.enqueue(
      repo,
      actor,
      closing: closing,
      title: title,
      snapshot: snapshot,
      body: {
        if (closing) 'current_period': date else 'period_date': date,
        'location_id': ?location,
        if (!closing && selected != null) 'services': selected.toList(),
        if (!closing && copyPrevious) 'copy_previous': true,
      },
    );
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Команда сохранена в очереди. Расчёт ещё не выполнен.'),
        ),
      );
    }
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            e is StateError ? e.message : ErrorMessageMapper.map(e),
          ),
        ),
      );
    }
  }
}
