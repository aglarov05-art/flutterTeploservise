import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../database/database.dart';
import '../repositories/offline_outbox_repository.dart';
import '../repositories/sync_repository.dart';
import '../services/outbox_sync_service.dart';
import '../services/base_api_service.dart';
import '../services/offline_cache_interceptor.dart';
import '../services/retry_interceptor.dart';

/// Both queue views use this flow so no retry can silently drop a conflict.
Future<bool> retryWithConflictReview(
  BuildContext context,
  WidgetRef ref,
  PendingChangeDb change,
) async {
  final repository = ref.read(syncRepositoryProvider);
  if (change.syncStatus != 'conflict') {
    return repository.retryPendingChange(change.id);
  }
  final payload = SyncRepository.decodePayload(change);
  final path = switch (change.entityType) {
    'account' => 'accounts',
    'incident' => 'incidents',
    'boiler_house' => 'boiler-houses',
    'saved_location' => 'locations',
    'management_company' => 'management-companies',
    _ => null,
  };
  final id = change.entityType == 'management_company'
      ? payload['company_id'] ?? payload['id'] ?? change.entityId
      : change.entityId;
  final messenger = ScaffoldMessenger.of(context);
  if (path == null || id == null || change.actionType != 'update') {
    messenger.showSnackBar(
      const SnackBar(
        content: Text(
          'Автоматическое объединение недоступно. Откройте запись и проверьте изменения вручную.',
        ),
      ),
    );
    return false;
  }
  final Map<String, dynamic> current;
  final String version;
  try {
    final response = await ref
        .read(dioProvider)
        .get(
          '/$path/${Uri.encodeComponent(id.toString())}',
          options: Options(
            extra: const {
              offlineNoStoreExtraKey: true,
              offlineBypassExtraKey: true,
              offlineSkipFallbackExtraKey: true,
            },
          ),
        );
    if (response.extra[offlineCacheExtraKey] == true || response.data is! Map) {
      throw StateError('Server response required');
    }
    current = Map<String, dynamic>.from(response.data as Map);
    version = current['updated_at']?.toString() ?? '';
    if (current['id']?.toString() != id.toString() ||
        DateTime.tryParse(version) == null) {
      throw StateError('Missing server version');
    }
  } catch (_) {
    if (context.mounted) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text(
            'Не удалось получить текущую версию. Правка осталась в очереди.',
          ),
        ),
      );
    }
    return false;
  }
  if (!context.mounted) return false;
  final fields = <String, dynamic>{};
  for (final entry in payload.entries) {
    if (entry.key.startsWith('_') ||
        const {'id', 'company_id'}.contains(entry.key)) {
      continue;
    }
    final key = change.entityType == 'boiler_house' && entry.key == 'name'
        ? 'address'
        : entry.key;
    if (current[key] != entry.value) fields[key] = entry.value;
  }
  if (payload['_resume'] == true) {
    fields.addAll({
      'status': 'open',
      'started_at': 'Время отправки',
      'finished_at': null,
      'auto_resolve_on_finish': false,
    });
  }
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Сравнение правок'),
      scrollable: true,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Запись №$id'),
          if (fields.isEmpty)
            const Text('Отличий нет. Сервер уже хранит эти значения.'),
          for (final field in fields.entries) ...[
            const Divider(),
            Text(
              _titles[field.key] ?? field.key,
              style: Theme.of(ctx).textTheme.titleSmall,
            ),
            Text('Сейчас на сервере — ${current[field.key] ?? "нет значения"}'),
            Text('Моя правка — ${field.value ?? "нет значения"}'),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('Применить мою правку'),
        ),
      ],
    ),
  );
  if (!context.mounted || confirmed != true) return false;
  return repository.retryPendingChange(change.id, reviewedVersion: version);
}

const _titles = {
  'address': 'Адрес',
  'name': 'Название',
  'title': 'Заголовок',
  'description': 'Описание',
  'status': 'Статус',
  'latitude': 'Широта',
  'longitude': 'Долгота',
  'fio': 'ФИО',
  'account_number': 'Номер лицевого счёта',
  'location_id': 'Дом',
  'started_at': 'Начало',
  'finished_at': 'Завершение',
  'auto_resolve_on_finish': 'Автозакрытие',
};

Future<void> retryOutboxWithReview(
  BuildContext context,
  WidgetRef ref,
  OfflineOutboxDb item,
) async {
  final repo = ref.read(offlineOutboxRepositoryProvider);
  final payload = OfflineOutboxRepository.decodePayload(item);
  final conflict = payload['_server_conflict'];
  String? reviewedVersion;
  if (conflict is Map) {
    final current = conflict['current_entity'];
    final version = conflict['updated_at']?.toString() ?? '';
    final cashier = OutboxOperationType.isCashierOperation(item.operationType);
    final changes = cashier
        ? payload['_cashier_base'] as Map? ?? const {}
        : payload['body'] is Map
        ? payload['body'] as Map
        : const {};
    final canRetry =
        !cashier &&
        current is Map &&
        DateTime.tryParse(version) != null &&
        payload['create'] != true &&
        payload['delete'] != true &&
        changes.isNotEmpty;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Сравнение правок'),
        scrollable: true,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(item.title),
            if (cashier)
              const Text(
                'Сверьте баланс кассы в карточке документа. '
                'Повторно принять платёж можно только после проверки.',
              ),
            if (current is Map) ...[
              for (final key in changes.keys.where(
                (k) => current[k] != changes[k],
              )) ...[
                const Divider(),
                Text('$key', style: Theme.of(ctx).textTheme.titleSmall),
                Text('На сервере — ${current[key] ?? 'нет значения'}'),
                Text('На устройстве — ${changes[key] ?? 'нет значения'}'),
              ],
            ] else
              Text('${conflict['detail'] ?? 'Данные на сервере изменены'}'),
            if (!canRetry)
              const Text(
                'Проверьте запись в её разделе. Автоматическая замена недоступна.',
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Закрыть'),
          ),
          if (canRetry)
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Применить мои изменения'),
            ),
        ],
      ),
    );
    if (!context.mounted ||
        confirmed != true ||
        !canRetry ||
        !identical(repo, ref.read(offlineOutboxRepositoryProvider))) {
      return;
    }
    reviewedVersion = version;
  }
  final ready = await repo.retryItem(item.id, reviewedVersion: reviewedVersion);
  if (ready && context.mounted) {
    await ref.read(outboxSyncServiceProvider).syncNow();
  }
}
