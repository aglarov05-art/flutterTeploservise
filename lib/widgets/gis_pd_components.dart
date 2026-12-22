import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/gis_pd_components.dart';
import '../services/gis_service.dart';
import 'gis_appeals_actions.dart';

String gisComponentProblem(int count) =>
    'PD_COMPONENT_MAPPING · документов с ошибками $count. В разделе «Компоненты УК и ТСЖ» '
    'сверьте коды услуг с шаблоном организации и подтвердите выбор. '
    'Подробности по лицевым счетам есть в файле проблем.';

final gisPdPickerProvider = Provider<Future<GisPdTemplate?> Function()>((ref) {
  return () async {
    final result = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['xlsx'],
      withData: true,
      dialogTitle: 'Шаблон ПД из кабинета организации в ГИС ЖКХ',
    );
    final file = result?.files.single;
    if (file == null) return null;
    return GisPdTemplate(file.name, file.bytes);
  };
});

Future<bool> configureGisPdComponents(BuildContext context) async =>
    await showDialog<bool>(
      context: context,
      builder: (_) => const _ComponentsDialog(),
    ) ??
    false;

class GisPdComponentsControl extends ConsumerWidget {
  final bool busy;
  const GisPdComponentsControl({super.key, this.busy = false});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(gisPdComponentsProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            TextButton.icon(
              key: const ValueKey('gis_pd_components'),
              onPressed: busy ? null : () => configureGisPdComponents(context),
              icon: const Icon(Icons.account_tree_outlined, size: 18),
              label: const Text('Компоненты УК и ТСЖ'),
            ),
            if (settings != null)
              TextButton(
                key: const ValueKey('gis_pd_components_reset'),
                onPressed: busy
                    ? null
                    : () => ref.read(gisPdComponentsProvider.notifier).clear(),
                child: const Text('Сбросить'),
              ),
          ],
        ),
        if (settings != null)
          Text(
            'Подтверждено · ${settings.description} · ${settings.catalog.template.name}',
            style: Theme.of(context).textTheme.bodySmall,
          ),
      ],
    );
  }
}

class _ComponentsDialog extends ConsumerStatefulWidget {
  const _ComponentsDialog();

  @override
  ConsumerState<_ComponentsDialog> createState() => _ComponentsDialogState();
}

class _ComponentsDialogState extends ConsumerState<_ComponentsDialog> {
  late final Object _session;
  final _token = CancelToken();
  GisPdCatalog? _catalog;
  final _codes = <String, String>{};
  String? _error;
  bool _checked = false;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _session = ref.read(gisPdSessionProvider);
    final settings = ref.read(gisPdComponentsProvider);
    _catalog = settings?.catalog;
    if (settings != null) _codes.addAll(settings.mapping);
  }

  @override
  void dispose() {
    _token.cancel();
    super.dispose();
  }

  bool get _active =>
      mounted && identical(_session, ref.read(gisPdSessionProvider));

  Future<void> _load() async {
    if (_loading || !_active) return;
    setState(() {
      _checked = false;
      _loading = true;
      _error = null;
    });
    try {
      final file = await ref.read(gisPdPickerProvider)();
      if (!_active || file == null) return;
      final catalog = await ref
          .read(gisServiceProvider)
          .pdComponentCatalog(file, cancelToken: _token);
      if (!_active) return;
      setState(() {
        _catalog = catalog;
        // Коды принадлежат конкретному файлу. Не переносим их даже при
        // совпадении имён шаблонов или отображаемых названий услуг.
        _codes.clear();
      });
    } catch (e) {
      if (_active) {
        setState(
          () => _error = e is FormatException ? e.message : gisErrorText(e),
        );
      }
    } finally {
      if (_active) setState(() => _loading = false);
    }
  }

  Widget _choice(GisPdCatalog catalog, String role, String label) {
    final selected = _codes[role];
    final choices = catalog.entries.entries.where(
      (e) =>
          catalog.accepts(role, e.key) &&
          (e.key == selected || !_codes.containsValue(e.key)),
    );
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: DropdownButtonFormField<String>(
        key: ValueKey('gis_pd_$role'),
        initialValue: selected ?? '',
        isExpanded: true,
        itemHeight: null,
        decoration: InputDecoration(
          border: const OutlineInputBorder(),
          labelText: label,
          helperText: choices.isEmpty
              ? 'Нет свободных позиций для этой услуги'
              : catalog.entries[selected],
          helperMaxLines: 5,
        ),
        items: [
          const DropdownMenuItem(value: '', child: Text('Не выбрано')),
          for (final item in choices)
            DropdownMenuItem(
              value: item.key,
              child: Text(
                '${item.key} · ${item.value}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
        onChanged: _loading || choices.isEmpty
            ? null
            : (code) {
                setState(() {
                  _checked = false;
                  if (code == null || code.isEmpty) {
                    _codes.remove(role);
                  } else {
                    _codes[role] = code;
                  }
                });
              },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final active = identical(_session, ref.watch(gisPdSessionProvider));
    final catalog = _catalog;
    final issue = catalog == null
        ? null
        : GisPdComponents.problem(catalog, _codes);
    final ready =
        active &&
        !_loading &&
        _error == null &&
        catalog != null &&
        issue == null;
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 20),
      scrollable: true,
      title: const Text('Компоненты УК и ТСЖ'),
      content: !active
          ? const Text('Сессия изменилась. Откройте настройки заново.')
          : SizedBox(
              width: 520,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Скачайте шаблон PD-IMPv9 из кабинета вашей организации в ГИС ЖКХ. '
                    'Выберите позиции НСИ 51 для одной или обеих услуг. '
                    'Файл и выбор действуют до выхода или смены организации.',
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    key: const ValueKey('gis_pd_template_pick'),
                    onPressed: _loading ? null : _load,
                    icon: const Icon(Icons.upload_file_outlined),
                    label: const Text('Выбрать XLSX до 8 МиБ'),
                  ),
                  if (_loading) const LinearProgressIndicator(),
                  if (_error != null)
                    Text(
                      _error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  if (catalog != null) ...[
                    Text(catalog.template.name),
                    const SizedBox(height: 8),
                    const Text(
                      'Если нужной позиции нет, проверьте справочник «Коммунальные услуги» '
                      'в ГИС ЖКХ. Добавьте недостающую главную коммунальную услугу '
                      'и скачайте обновлённый шаблон. Не исправляйте XLSX вручную.',
                    ),
                    KeyedSubtree(
                      key: ObjectKey(catalog),
                      child: Column(
                        children: [
                          for (final e in GisPdComponents.roles.entries)
                            _choice(catalog, e.key, e.value),
                        ],
                      ),
                    ),
                    if (issue != null) Text(issue),
                    CheckboxListTile(
                      key: const ValueKey('gis_pd_components_verified'),
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      value: _checked,
                      onChanged: ready
                          ? (v) => setState(() => _checked = v == true)
                          : null,
                      title: const Text(
                        'Подтверждаю соответствие кодов компонентам тарифа',
                      ),
                    ),
                  ],
                ],
              ),
            ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        FilledButton(
          key: const ValueKey('gis_pd_components_save'),
          onPressed: !ready || !_checked
              ? null
              : () {
                  if (!_active) return;
                  final selection = GisPdComponents.confirmed(catalog, _codes);
                  ref.read(gisPdComponentsProvider.notifier).confirm(selection);
                  Navigator.pop(context, true);
                },
          child: const Text('Применить'),
        ),
      ],
    );
  }
}
