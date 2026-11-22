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
    if (raw == 'Да') return true;
    if (raw == 'Нет') return false;
    if (number) {
      final normalized = raw.replaceAll(',', '.');
      return key.endsWith('_count') || key.endsWith('_floors') ||
              key == 'floors' || key == 'year_built'
          ? int.tryParse(normalized)
          : double.tryParse(normalized);
    }
    return raw;
  }
}

/// Отправка пачки: экран сам знает свой эндпоинт и ключ списка id.
typedef BulkSubmit = Future<Map<String, dynamic>> Function(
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

  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: false,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setSheet) {
        final cs = Theme.of(ctx).colorScheme;

        Future<void> send({required bool dryRun}) async {
          final payload = <String, dynamic>{};
          for (final field in fields) {
            if (!enabled.contains(field.key)) continue;
            payload[field.key] = field.encode((values[field.key] ?? '').trim());
          }
          if (payload.isEmpty) {
            setSheet(() => error = 'Отметьте хотя бы одно поле');
            return;
          }
          setSheet(() {
            busy = true;
            error = null;
            result = null;
          });
          try {
            final data = await onSubmit(
              payload, overwrite: !onlyEmpty, dryRun: dryRun,
            );
            setSheet(() => result = data);
            if (!dryRun) applied = true;
          } catch (e) {
            setSheet(() => error = _message(e));
          } finally {
            setSheet(() => busy = false);
          }
        }

        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.85,
          maxChildSize: 0.95,
          builder: (_, controller) => Column(
            children: [
              IosSheetHeader(
                title: '$title ($count)',
                subtitle: 'Отметьте поля, которые нужно проставить',
                icon: Icons.edit_note_rounded,
                iconColor: AppTheme.accent(ctx),
                onClose: () => Navigator.pop(ctx),
              ),
              Expanded(
                child: ListView(
                  controller: controller,
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                  children: [
                    for (final field in fields)
                      _fieldRow(field, enabled, values, setSheet, cs),
                    const SizedBox(height: 6),
                    IosGlassCard(
                      child: SwitchListTile.adaptive(
                        value: onlyEmpty,
                        onChanged: (v) => setSheet(() => onlyEmpty = v),
                        title: const Text('Только там, где пусто',
                            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
                        subtitle: Text(
                          'Записи с заполненным полем останутся как есть — правку '
                          'руками пачка не затрёт.',
                          style: TextStyle(
                              fontSize: 11.5, color: cs.onSurface.withAlpha(145)),
                        ),
                      ),
                    ),
                    if (error != null) ...[
                      const SizedBox(height: 10),
                      IosGlassCard(
                        tintColor: AppTheme.red(ctx),
                        padding: const EdgeInsets.all(12),
                        child: Text(error!,
                            style: TextStyle(
                                fontSize: 12.5, color: AppTheme.red(ctx))),
                      ),
                    ],
                    if (result != null) ...[
                      const SizedBox(height: 12),
                      _resultCard(ctx, result!),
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
                            onPressed: busy ? null : () => send(dryRun: false),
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
              onChanged: (v) => setSheet(() {
                if (v == true) {
                  enabled.add(field.key);
                } else {
                  enabled.remove(field.key);
                }
              }),
            ),
            Expanded(
              child: field.options == null
                  ? TextField(
                      enabled: on,
                      keyboardType: field.number
                          ? const TextInputType.numberWithOptions(
                              decimal: true)
                          : TextInputType.text,
                      decoration: InputDecoration(
                        labelText: field.label,
                        hintText: field.hint,
                        isDense: true,
                      ),
                      onChanged: (text) => values[field.key] = text,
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
                            child: Text(option,
                                style: const TextStyle(fontSize: 13),
                                overflow: TextOverflow.ellipsis),
                          ),
                      ],
                      onChanged: on
                          ? (v) => setSheet(() => values[field.key] = v)
                          : null,
                    ),
            ),
          ],
        ),
        if (field.help != null)
          Padding(
            padding: const EdgeInsets.only(left: 48, bottom: 4),
            child: Text(field.help!,
                style: TextStyle(
                    fontSize: 10.5, color: cs.onSurface.withAlpha(150))),
          ),
      ],
    ),
  );
}

Widget _resultCard(BuildContext context, Map<String, dynamic> result) {
  final byField = (result['by_field'] as List?) ?? const [];
  final warnings = (result['warnings'] as List?) ?? const [];
  return IosGlassCard(
    tintColor: AppTheme.accent(context),
    padding: const EdgeInsets.all(14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          result['dry_run'] == true
              ? 'Предпросмотр — ничего не сохранено'
              : 'Готово',
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 4),
        Text(
          'Изменится записей: ${result['updated']}. '
          'Без изменений: ${result['kept']}.',
          style: const TextStyle(fontSize: 12.5),
        ),
        for (final item in byField)
          Text('• ${item['field']}: ${item['count']}',
              style: const TextStyle(fontSize: 11.5)),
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
