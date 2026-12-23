import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../database/database.dart';
import '../../models/import_policy_models.dart';
import '../../repositories/offline_outbox_repository.dart';
import '../../services/permission_service.dart';
import '../../utils/upload_file.dart';

final _checks = StreamProvider.autoDispose<List<OfflineOutboxDb>>((ref) {
  final scope = ref.watch(outboxActorScopeProvider);
  if (scope.userId <= 0 || scope.organizationId <= 0) {
    return Stream.value(const <OfflineOutboxDb>[]);
  }
  return ref.watch(offlineOutboxRepositoryProvider).watchImportChecks(scope);
});

/// A background dry run never grants consent to modify the server. Reopen
/// its files in the ordinary import flow, which rechecks all settings.
class OfflineImportChecks extends ConsumerWidget {
  final ImportScenario scenario;
  final String kind;
  final int? lockedLocationId;
  final void Function(List<UploadFile>, UploadFile?, DateTime?, String?) onOpen;

  const OfflineImportChecks({
    super.key,
    required this.scenario,
    required this.kind,
    required this.lockedLocationId,
    required this.onOpen,
  });

  String? get _endpoint => switch (scenario) {
    ImportScenario.billingXls => '/import/xls',
    ImportScenario.legacyMigration => '/data-import/upload',
    ImportScenario.accountsTable => '/accounts/import-apartments/file',
    ImportScenario.mkdTemplate => '/gis/import/houses',
    ImportScenario.gisAccountsTemplate => '/gis/import/accounts',
    ImportScenario.gisPortalBundle => '/gis/import/portal-bundle',
    ImportScenario.gisExtraTemplates => const {
      'pd': '/gis/import/payment-documents',
      'notices': '/gis/import/payment-notices',
      'kvit': '/gis/import/acknowledgments',
    }[kind],
  };

  Future<void> _open(
    BuildContext context,
    WidgetRef ref,
    OfflineOutboxDb row,
  ) async {
    final repo = ref.read(offlineOutboxRepositoryProvider);
    final payload = OfflineOutboxRepository.decodePayload(row);
    final form = payload['multipart'] as Map;
    final files = <UploadFile>[];
    UploadFile? second;
    for (final data in form['files'] as List) {
      final blob = await repo.blobs.get(data['blob_key'] as String);
      if (!context.mounted ||
          !identical(repo, ref.read(offlineOutboxRepositoryProvider))) {
        return;
      }
      if (blob == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Файл не найден на устройстве')),
        );
        return;
      }
      final file = UploadFile(name: blob.name ?? 'file', bytes: blob.bytes);
      if (data['field'] == 'file2') {
        second = file;
      } else {
        files.add(file);
      }
    }
    final fields = {
      for (final pair in form['fields'] as List) pair[0]: pair[1],
    };
    if (!context.mounted ||
        !ref
            .read(permissionStateProvider)
            .hasPermission(payload['permission'] as String)) {
      return;
    }
    onOpen(
      files,
      second,
      DateTime.tryParse('${fields['period_date']}'),
      fields['registry_name'] as String?,
    );
  }

  Future<void> _remove(
    BuildContext context,
    WidgetRef ref,
    OfflineOutboxDb row,
  ) async {
    final repo = ref.read(offlineOutboxRepositoryProvider);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Удалить сохранённые файлы?'),
        content: const Text(
          'Копии файлов и результат проверки будут удалены с этого устройства.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (confirmed == true) await repo.deleteItem(row.id);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final rights = ref.watch(permissionStateProvider);
    final rows = ref.watch(_checks).value ?? const <OfflineOutboxDb>[];
    final checks = <Widget>[];
    for (final row in rows.where((r) => r.endpoint == _endpoint)) {
      final payload = OfflineOutboxRepository.decodePayload(row);
      if (payload['query']?['force_location_id'] != lockedLocationId ||
          !rights.hasPermission(payload['permission'] as String)) {
        continue;
      }
      final result = payload['preview'] as Map? ?? const {};
      final warnings = (result['warnings'] as List?)?.length ?? 0;
      final errors = (result['errors'] as List?)?.length ?? 0;
      checks.add(
        Card(
          child: ListTile(
            title: Text(
              row.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              'Проверка завершена без записи в базу. Ошибок — $errors, предупреждений — $warnings. Нажмите, чтобы открыть файлы и проверить параметры.',
            ),
            leading: const Icon(Icons.file_open_outlined),
            onTap: () => _open(context, ref, row),
            trailing: IconButton(
              icon: const Icon(Icons.delete_outline),
              tooltip: 'Удалить копии файлов',
              onPressed: () => _remove(context, ref, row),
            ),
          ),
        ),
      );
    }
    return Column(children: checks);
  }
}
