import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/gis_executor_service.dart';
import '../utils/app_theme.dart';

/// Справочник исполнителей ГИС ЖКХ.
///
/// Исполнитель — пользователь портала, от имени которого уходит ответ на
/// обращение. В шаблон ответов уезжает его идентификатор (GUID из
/// личного кабинета ГИС ЖКХ); остальные поля нужны, чтобы выбрать
/// человека в списке, а не сверять 36 символов.
///
/// Справочник свой у каждой организации: список приходит с сервера уже
/// отфильтрованным по тенанту.
class GisExecutorsScreen extends ConsumerWidget {
  const GisExecutorsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(gisExecutorsProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Исполнители ГИС ЖКХ')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _edit(context, ref, null),
        icon: const Icon(Icons.person_add),
        label: const Text('Добавить'),
      ),
      body: async.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text('Не удалось загрузить: $e',
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppTheme.errorRed)),
          ),
        ),
        data: (list) => RefreshIndicator(
          onRefresh: () async => ref.refresh(gisExecutorsProvider.future),
          child: list.isEmpty
              ? ListView(children: [
                  const SizedBox(height: 80),
                  Icon(Icons.people_outline,
                      size: 64, color: Colors.grey.shade400),
                  const SizedBox(height: 16),
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 32),
                    child: Text(
                      'Справочник пуст.\n\nДобавьте исполнителей — их '
                      'идентификаторы (GUID) берутся в личном кабинете '
                      'ГИС ЖКХ в разделе с пользователями организации. '
                      'После этого исполнителя можно будет выбирать в '
                      'обращении из списка.',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 13),
                    ),
                  ),
                ])
              : ListView.separated(
                  padding: const EdgeInsets.only(bottom: 88),
                  itemCount: list.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (ctx, i) => _tile(ctx, ref, list[i]),
                ),
        ),
      ),
    );
  }

  Widget _tile(BuildContext context, WidgetRef ref, GisExecutor ex) {
    return ListTile(
      leading: CircleAvatar(
        backgroundColor: ex.isActive
            ? AppTheme.primaryBlue.withAlpha(40)
            : Colors.grey.withAlpha(40),
        child: Icon(Icons.person,
            color: ex.isActive ? AppTheme.primaryBlue : Colors.grey),
      ),
      title: Row(children: [
        Expanded(
          child: Text(ex.fullName,
              style: const TextStyle(fontWeight: FontWeight.bold),
              overflow: TextOverflow.ellipsis),
        ),
        if (ex.isDefault)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: Colors.green.withAlpha(35),
              borderRadius: BorderRadius.circular(5),
            ),
            child: const Text('по умолчанию',
                style: TextStyle(fontSize: 10, color: Colors.green)),
          ),
      ]),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if ((ex.position ?? '').isNotEmpty)
            Text(ex.position!, style: const TextStyle(fontSize: 12)),
          if ((ex.roles ?? '').isNotEmpty)
            Text(ex.roles!,
                style: TextStyle(fontSize: 11, color: Colors.grey.shade600)),
          if ((ex.email ?? '').isNotEmpty)
            Text(ex.email!, style: const TextStyle(fontSize: 11)),
          Text('ID: ${ex.gisGuid}',
              style: TextStyle(
                  fontSize: 10, color: Colors.grey.shade500)),
          if (!ex.isActive)
            const Text('скрыт из выбора',
                style: TextStyle(fontSize: 11, color: Colors.orange)),
        ],
      ),
      isThreeLine: true,
      trailing: PopupMenuButton<String>(
        onSelected: (action) async {
          if (action == 'edit') {
            _edit(context, ref, ex);
          } else if (action == 'default') {
            await _apply(context, ref,
                () => ref.read(gisExecutorServiceProvider)
                    .update(ex.id, {'is_default': true}));
          } else if (action == 'toggle') {
            await _apply(context, ref,
                () => ref.read(gisExecutorServiceProvider)
                    .update(ex.id, {'is_active': !ex.isActive}));
          } else if (action == 'delete') {
            final ok = await showDialog<bool>(
              context: context,
              builder: (c) => AlertDialog(
                title: const Text('Удалить исполнителя?'),
                content: Text(
                  '«${ex.fullName}» исчезнет из справочника. Уже '
                  'выгруженные ответы не изменятся — в них уехал '
                  'идентификатор, а не ссылка на эту запись.\n\n'
                  'Если человек просто уволился, лучше «Скрыть из '
                  'выбора»: история останется читаемой.',
                  style: const TextStyle(fontSize: 13),
                ),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(c, false),
                      child: const Text('Отмена')),
                  FilledButton(
                      onPressed: () => Navigator.pop(c, true),
                      child: const Text('Удалить')),
                ],
              ),
            );
            if (ok == true && context.mounted) {
              await _apply(context, ref,
                  () => ref.read(gisExecutorServiceProvider).delete(ex.id));
            }
          }
        },
        itemBuilder: (_) => [
          const PopupMenuItem(value: 'edit', child: Text('Изменить')),
          if (!ex.isDefault)
            const PopupMenuItem(
                value: 'default', child: Text('Сделать по умолчанию')),
          PopupMenuItem(
              value: 'toggle',
              child: Text(ex.isActive ? 'Скрыть из выбора' : 'Вернуть в выбор')),
          const PopupMenuItem(value: 'delete', child: Text('Удалить')),
        ],
      ),
    );
  }

  /// Выполняет изменение и обновляет список; ошибку показывает как есть
  /// (сервер объясняет внятно: занятый GUID, неверный формат).
  Future<void> _apply(
    BuildContext context,
    WidgetRef ref,
    Future<void> Function() action,
  ) async {
    try {
      await action();
      ref.invalidate(gisExecutorsProvider);
    } on DioException catch (e) {
      final detail = e.response?.data;
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(detail is Map && detail['detail'] != null
              ? detail['detail'].toString()
              : 'Не удалось сохранить'),
          backgroundColor: AppTheme.errorRed,
        ));
      }
    }
  }

  /// Форма исполнителя. `existing == null` — создание.
  Future<void> _edit(
    BuildContext context,
    WidgetRef ref,
    GisExecutor? existing,
  ) async {
    final name = TextEditingController(text: existing?.fullName ?? '');
    final guid = TextEditingController(text: existing?.gisGuid ?? '');
    final position = TextEditingController(text: existing?.position ?? '');
    final roles = TextEditingController(text: existing?.roles ?? '');
    final email = TextEditingController(text: existing?.email ?? '');
    final status =
        TextEditingController(text: existing?.status ?? 'Зарегистрирован');
    var isDefault = existing?.isDefault ?? false;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) => AlertDialog(
          title: Text(existing == null ? 'Новый исполнитель' : 'Исполнитель'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: name,
                  decoration: const InputDecoration(
                    labelText: 'ФИО *',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: guid,
                  decoration: const InputDecoration(
                    labelText: 'Идентификатор в ГИС ЖКХ *',
                    hintText: '6309ddc8-558c-42f7-ae66-bd62aa47a321',
                    helperText: 'GUID из личного кабинета портала, 36 символов',
                    helperMaxLines: 2,
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: position,
                  decoration: const InputDecoration(
                    labelText: 'Должность',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: roles,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    labelText: 'Роли в ГИС ЖКХ',
                    hintText: 'Администратор организации, Уполномоченный '
                        'специалист организации',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: email,
                  keyboardType: TextInputType.emailAddress,
                  decoration: const InputDecoration(
                    labelText: 'Адрес электронной почты',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: status,
                  decoration: const InputDecoration(
                    labelText: 'Статус',
                    hintText: 'Зарегистрирован',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  value: isDefault,
                  onChanged: (v) => setDialog(() => isDefault = v ?? false),
                  title: const Text('Подставлять в новые обращения',
                      style: TextStyle(fontSize: 13)),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Отмена')),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Сохранить'),
            ),
          ],
        ),
      ),
    );

    if (saved != true || !context.mounted) return;

    final payload = {
      'gis_guid': guid.text.trim(),
      'full_name': name.text.trim(),
      'position': position.text.trim(),
      'roles': roles.text.trim(),
      'email': email.text.trim(),
      'status': status.text.trim(),
      'is_default': isDefault,
      'is_active': existing?.isActive ?? true,
    };

    await _apply(context, ref, () async {
      final service = ref.read(gisExecutorServiceProvider);
      if (existing == null) {
        await service.create(GisExecutor(
          id: 0,
          gisGuid: payload['gis_guid'] as String,
          fullName: payload['full_name'] as String,
          position: payload['position'] as String,
          roles: payload['roles'] as String,
          email: payload['email'] as String,
          status: payload['status'] as String,
          isDefault: isDefault,
        ));
      } else {
        await service.update(existing.id, payload);
      }
    });
  }
}
