import 'package:flutter/material.dart';
import 'ios_ui.dart';

/// Что делать с лицевыми счетами, которые УЖЕ есть, при загрузке файла.
///
/// Общий для экрана «все дома» и экрана одного дома: правила должны быть
/// одинаковы, иначе один и тот же файл давал бы разный результат.
///
/// Поведение:
///  * «Дополнять пустые поля» (по умолчанию) — данные в базе не
///    затираются, пустое заполняется из файла;
///  * отмеченные чипы — эти поля перезаписываются значениями файла
///    (пустая ячейка файла значение всё равно не стирает).
class AccountUpdateOptionsCard extends StatelessWidget {
  /// Коды полей = `ALLOWED_UPDATE_FIELDS` на бэкенде.
  static const Map<String, String> labels = {
    'account_number': 'Номер ЛС',
    'fio': 'ФИО',
    'area': 'Площадь',
    'living_area': 'Жилая площадь',
    'heated_area': 'Отапливаемая площадь',
    'residents_count': 'Проживающих',
    'rooms_count': 'Комнат',
    'jku_identifier': 'Идентификатор ЖКУ',
    'gis_els': 'ЕЛС',
    'phone': 'Телефон',
    'email': 'Email',
    'cadastral_number': 'Кадастровый номер',
    'gis_snils': 'СНИЛС',
    'gis_entrance_number': 'Подъезд',
  };

  final Set<String> fields;
  final bool fillEmpty;
  final bool enabled;
  final ValueChanged<bool> onFillEmptyChanged;

  /// Вызывается после изменения набора `fields` — родитель делает setState.
  final VoidCallback onFieldsChanged;

  const AccountUpdateOptionsCard({
    super.key,
    required this.fields,
    required this.fillEmpty,
    required this.onFillEmptyChanged,
    required this.onFieldsChanged,
    this.enabled = true,
  });

  String get _summary {
    final parts = <String>[
      if (fillEmpty) 'пустые поля дополняются',
      if (fields.isNotEmpty) 'перезаписать: ${fields.length}',
    ];
    return parts.isEmpty
        ? 'Существующие счета не изменяются'
        : parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return IosGlassCard(
      margin: const EdgeInsets.only(top: 10),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          leading: const IosSquircleIcon(
            icon: Icons.edit_note_rounded,
            color: Colors.teal,
            size: 32,
          ),
          title: const Text(
            'Если счёт уже есть',
            style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
          ),
          subtitle: Text(_summary, style: const TextStyle(fontSize: 12)),
          children: [
            SwitchListTile.adaptive(
              dense: true,
              value: fillEmpty,
              onChanged: enabled ? onFillEmptyChanged : null,
              title: const Text('Дополнять пустые поля',
                  style: TextStyle(fontSize: 13.5)),
              subtitle: const Text(
                'Заполненное в базе не затирается',
                style: TextStyle(fontSize: 11.5),
              ),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 4, 16, 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Перезаписать значениями из файла:',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final entry in labels.entries)
                    FilterChip(
                      label: Text(entry.value,
                          style: const TextStyle(fontSize: 12)),
                      selected: fields.contains(entry.key),
                      onSelected: enabled
                          ? (on) {
                              on ? fields.add(entry.key) : fields.remove(entry.key);
                              onFieldsChanged();
                            }
                          : null,
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
              child: Row(
                children: [
                  TextButton(
                    onPressed: enabled
                        ? () {
                            fields
                              ..clear()
                              ..addAll(labels.keys);
                            onFieldsChanged();
                          }
                        : null,
                    child: const Text('Все'),
                  ),
                  TextButton(
                    onPressed: enabled
                        ? () {
                            fields.clear();
                            onFieldsChanged();
                          }
                        : null,
                    child: const Text('Сбросить'),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
              child: Text(
                'Счёт ищется по номеру ЛС, идентификатору ЖКУ, ЕЛС и по '
                'помещению (5, 05, «кв. 5», 5А/5A — одна квартира). Дубли не '
                'создаются. Пустая ячейка файла значение в базе не стирает. '
                'Номер ЛС меняется только на свободный.',
                style: TextStyle(fontSize: 11.5, color: cs.onSurface.withAlpha(135)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

