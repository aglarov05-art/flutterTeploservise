import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import '../utils/app_theme.dart';
import 'ios_ui.dart';

/// Поле массовой правки: что показать и как отдать серверу.
///
/// Один список полей описывает и вид, и формат: экраны отличаются
/// только набором, а разметка и правила общие. Раньше такой лист был
/// вшит в экран лицевых счетов, и для домов его пришлось бы написать
/// второй раз.
class BulkField {
  final String key;
  final String label;
  final String? hint;
  final bool number;

  /// Значения справочника; null — свободный ввод.
  final List<String>? options;

  /// Подсказка под полем: зачем оно и что портал ждёт.
  final String? help;

  const BulkField(
    this.key,
    this.label, {
    this.hint,
    this.number = false,
    this.options,
    this.help,
  });

  /// Значение в том виде, в котором его ждёт схема сервера.
  ///
  /// Пустое поле — это ОЧИСТКА: «не менять» задаётся снятой галочкой, а
  /// не пустым значением, иначе очистить поле пачкой было бы нельзя.
  dynamic encode(String raw) {
    if (raw.isEmpty) return null;
    if (number) {
      final integer =
          key.endsWith('_count') ||
          key.endsWith('_floors') ||
          key == 'floors' ||
          key == 'year_built';
      if (integer) {
        final count = int.tryParse(raw, radix: 10);
        if (count == null || count < 0) {
          throw FormatException('«$label» — введите целое число от 0');
        }
        return count;
      }
      final value = double.tryParse(raw.replaceAll(',', '.'));
      if (value == null || !value.isFinite || value < 0) {
        throw FormatException('«$label» — введите число от 0');
      }
      if (key == 'gis_payment_share' &&
          (value < 1 || value > 100 || value != value.truncateToDouble())) {
        throw FormatException('«$label» — введите целое число от 1 до 100');
      }
      return value;
    }
    if (raw == 'Да') return true;
    if (raw == 'Нет') return false;
    return raw;
  }
}

/// Отправка пачки: экран сам знает свой эндпоинт и ключ списка id.
typedef BulkSubmit =
    Future<Map<String, dynamic>> Function(
      Map<String, dynamic> fields, {
      required bool overwrite,
      required bool dryRun,
    });

/// Лист массовой правки: отметить поля, проверить, применить.
///
/// «Проверить» (предпросмотр на сервере) здесь не украшение: пачка
/// меняет десятки записей разом, и увидеть «изменится 42, останется 7»
/// до записи дешевле, чем откатывать.
Future<bool> showBulkFieldsSheet({
  required BuildContext context,
  required String title,
  required int count,
  int hiddenCount = 0,
  required List<BulkField> fields,
  required BulkSubmit onSubmit,
}) async {
  final enabled = <String>{};
  final values = <String, String?>{};
  var onlyEmpty = false;
  var busy = false;
  var applied = false;
  String? error;
  Map<String, dynamic>? result;
  Map<String, dynamic>? checkedFields;

  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: false,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setSheet) {
        final cs = Theme.of(ctx).colorScheme;

        void edit(VoidCallback update) {
          if (busy) return;
          setSheet(() {
            update();
            error = null;
            result = null;
            checkedFields = null;
          });
        }

        Future<void> send({required bool dryRun}) async {
          if (busy || (!dryRun && checkedFields == null)) return;
          // Записываем только тот набор, для которого уже показан прогноз.
          final payload = dryRun ? <String, dynamic>{} : checkedFields!;
          if (dryRun) {
            try {
              for (final field in fields) {
                if (!enabled.contains(field.key)) continue;
                payload[field.key] = field.encode(
                  (values[field.key] ?? '').trim(),
                );
              }
            } on FormatException catch (e) {
              setSheet(() => error = e.message);
              return;
            }
            if (payload.isEmpty) {
              setSheet(() => error = 'Отметьте хотя бы одно поле');
              return;
            }
          }
          setSheet(() {
            busy = true;
            error = null;
            result = null;
            checkedFields = null;
          });
          try {
            final data = await onSubmit(
              payload,
              overwrite: !onlyEmpty,
              dryRun: dryRun,
            );
            if (!ctx.mounted) return;
            setSheet(() {
              result = data;
              if (dryRun) {
                checkedFields = payload;
              } else {
                applied = true;
              }
            });
          } catch (e) {
            if (ctx.mounted) setSheet(() => error = _message(e));
          } finally {
            if (ctx.mounted) setSheet(() => busy = false);
          }
        }

        final cleared = [
          if (!onlyEmpty)
            for (final field in fields)
              if (enabled.contains(field.key) &&
                  (values[field.key] ?? '').trim().isEmpty)
                field.label,
        ];

        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.85,
          maxChildSize: 0.95,
          builder: (_, controller) => Column(
            children: [
              IosSheetHeader(
                title: '$title ($count)',
                titleMaxLines: 2,
                subtitle: hiddenCount > 0
                    ? 'Включая $hiddenCount вне текущего фильтра · нажмите «Проверить»'
                    : 'Отметьте поля и нажмите «Проверить»',
                subtitleMaxLines: 2,
                icon: Icons.edit_note_rounded,
                iconColor: AppTheme.accent(ctx),
                onClose: () => Navigator.pop(ctx),
              ),
              if (hiddenCount > 0)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: IosGlassCard(
                    key: const Key('bulk_fields_hidden_warning'),
                    tintColor: AppTheme.orange(ctx),
                    padding: const EdgeInsets.all(10),
                    child: Text(
                      'В выборке $hiddenCount из $count счетов скрыты текущим поиском или фильтром. '
                      'Изменения применятся ко всем $count выбранным счетам.',
                      style: TextStyle(
                        fontSize: 12,
                        color: AppTheme.orange(ctx),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              Expanded(
                child: ListView(
                  controller: controller,
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                  children: [
                    for (final field in fields)
                      _fieldRow(field, enabled, values, edit, cs, busy),
                    const SizedBox(height: 6),
                    IosGlassCard(
                      child: SwitchListTile.adaptive(
                        value: onlyEmpty,
                        onChanged: busy
                            ? null
                            : (v) => edit(() => onlyEmpty = v),
                        title: const Text(
                          'Только там, где пусто',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        subtitle: Text(
                          onlyEmpty
                              ? 'Заполненные поля останутся без изменений.'
                              : 'Заполненные поля будут перезаписаны.',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: cs.onSurface.withAlpha(145),
                          ),
                        ),
                      ),
                    ),
                    if (error != null) ...[
                      const SizedBox(height: 10),
                      IosGlassCard(
                        tintColor: AppTheme.red(ctx),
                        padding: const EdgeInsets.all(12),
                        child: Text(
                          error!,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: AppTheme.red(ctx),
                          ),
                        ),
                      ),
                    ],
                    if (result != null) ...[
                      const SizedBox(height: 12),
                      _resultCard(
                        ctx,
                        result!,
                        preview: checkedFields != null,
                        hiddenCount: hiddenCount,
                      ),
                    ],
                    if (cleared.isNotEmpty &&
                        (result == null || checkedFields != null)) ...[
                      const SizedBox(height: 12),
                      Text(
                        'Отмечены для очистки: ${cleared.join(', ')}. '
                        'Снимите отметки, чтобы сохранить значения.',
                        style: TextStyle(color: AppTheme.red(ctx)),
                      ),
                    ],
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: busy ? null : () => send(dryRun: true),
                            child: const Text('Проверить'),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: FilledButton(
                            onPressed: busy || checkedFields == null
                                ? null
                                : () => send(dryRun: false),
                            child: Text(busy ? 'Подождите…' : 'Применить'),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    ),
  );
  return applied;
}

Widget _fieldRow(
  BulkField field,
  Set<String> enabled,
  Map<String, String?> values,
  void Function(void Function()) setSheet,
  ColorScheme cs,
  bool busy,
) {
  final on = enabled.contains(field.key);
  return Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Checkbox(
              value: on,
              onChanged: busy
                  ? null
                  : (v) => setSheet(() {
                      if (v == true) {
                        enabled.add(field.key);
                      } else {
                        enabled.remove(field.key);
                      }
                    }),
            ),
            Expanded(
              child: field.options == null
                  ? TextFormField(
                      initialValue: values[field.key],
                      enabled: on && !busy,
                      keyboardType: field.number
                          ? const TextInputType.numberWithOptions(decimal: true)
                          : TextInputType.text,
                      decoration: InputDecoration(
                        labelText: field.label,
                        hintText: field.hint,
                        isDense: true,
                      ),
                      onChanged: (text) =>
                          setSheet(() => values[field.key] = text),
                    )
                  : DropdownButtonFormField<String>(
                      initialValue: values[field.key],
                      isExpanded: true,
                      decoration: InputDecoration(
                        labelText: field.label,
                        isDense: true,
                      ),
                      items: [
                        for (final option in field.options!)
                          DropdownMenuItem(
                            value: option,
                            child: Text(
                              option,
                              style: const TextStyle(fontSize: 13),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: on && !busy
                          ? (v) => setSheet(() => values[field.key] = v)
                          : null,
                    ),
            ),
          ],
        ),
        if (field.help != null)
          Padding(
            padding: const EdgeInsets.only(left: 48, bottom: 4),
            child: Text(
              field.help!,
              style: TextStyle(
                fontSize: 10.5,
                color: cs.onSurface.withAlpha(150),
              ),
            ),
          ),
      ],
    ),
  );
}

Widget _resultCard(
  BuildContext context,
  Map<String, dynamic> result, {
  required bool preview,
  int hiddenCount = 0,
}) {
  final byField = (result['by_field'] as List?) ?? const [];
  final warnings = (result['warnings'] as List?) ?? const [];
  return IosGlassCard(
    tintColor: AppTheme.accent(context),
    padding: const EdgeInsets.all(14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          preview ? 'Предпросмотр — ничего не сохранено' : 'Готово',
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 4),
        Text(
          "${preview ? 'Изменится' : 'Изменено'} записей: ${result['updated']}. "
          "Без изменений: ${result['kept'] ?? result['skipped'] ?? '—'}.",
          style: const TextStyle(fontSize: 12.5),
        ),
        if (hiddenCount > 0)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              'Включая скрытые текущим фильтром: $hiddenCount.',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AppTheme.orange(context),
              ),
            ),
          ),
        for (final item in byField)
          Text(
            '• ${item['field']}: ${item['count']}',
            style: const TextStyle(fontSize: 11.5),
          ),
        for (final w in warnings)
          Text('• $w', style: const TextStyle(fontSize: 11.5)),
      ],
    ),
  );
}

String _message(Object error) {
  if (error is DioException) {
    final data = error.response?.data;
    if (data is Map && data['detail'] != null) {
      final detail = data['detail'];
      if (detail is List) {
        return detail
            .map((e) => e is Map ? '${e['msg'] ?? e}' : '$e')
            .join('; ');
      }
      return '$detail';
    }
    return error.message ?? 'Ошибка сети';
  }
  return '$error';
}
