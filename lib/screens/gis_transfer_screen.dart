import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/gis_service.dart';
import '../utils/app_theme.dart';

/// Массовое заполнение данных из выгрузок личного кабинета ГИС ЖКХ.
///
/// В личном кабинете уже лежит то, что оператор иначе вбивает руками по
/// одному счёту: ЕЛС и идентификаторы ЖКУ, ФИО и документы потребителей,
/// площади, доли внесения платы, кадастровые номера, основания. Экран
/// принимает три выгрузки портала и переносит из них ровно те поля,
/// которые приложение ведёт само.
///
/// Файл узнаётся ПО ЛИСТАМ, а не по имени: имя содержит дату выгрузки и
/// у каждого оператора своё.
class GisTransferScreen extends ConsumerStatefulWidget {
  const GisTransferScreen({super.key});

  @override
  ConsumerState<GisTransferScreen> createState() => _GisTransferScreenState();
}

/// Одна ожидаемая выгрузка: что это и что из неё переносится.
class _Expected {
  final String title;
  final String sheet;
  final String brings;

  const _Expected(this.title, this.sheet, this.brings);
}

const _expected = <_Expected>[
  _Expected(
    'Объекты жилищного фонда',
    'Идентификаторы помещений ГИСЖКХ',
    'кадастровые номера дома, помещений и комнат, AOGUID, собственность '
        'субъекта и муниципальная, тип общежития',
  ),
  _Expected(
    'Экспорт ЕЛС',
    'Шаблон экспорта ЕЛС',
    'единый лицевой счёт и идентификатор ЖКУ по номеру счёта',
  ),
  _Expected(
    'Экспорт лицевых счетов, оснований и помещений',
    'Основные сведения · Помещения · Основания',
    'тип и статус счёта, даты, ФИО, СНИЛС, документ, ОГРН/КПП, площади, '
        'проживающие, тип и номер помещения, комната, доля платы, договоры',
  ),
];

class _GisTransferScreenState extends ConsumerState<GisTransferScreen> {
  /// Выбранные файлы: путь → имя.
  final Map<String, String> _files = {};

  /// По умолчанию — только пустые: перенос не должен затирать то, что
  /// оператор уже выверил руками.
  bool _fillEmptyOnly = true;
  bool _busy = false;
  String? _error;
  Map<String, dynamic>? _result;

  Future<void> _pick() async {
    final picked = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['xlsx', 'xlsm'],
      allowMultiple: true,
    );
    if (picked == null) return;
    setState(() {
      for (final file in picked.files) {
        final path = file.path;
        if (path != null) _files[path] = file.name;
      }
      _error = _files.length > 3
          ? 'Выгрузок три — лишние уберите из списка'
          : null;
      _result = null;
    });
  }

  Future<void> _run() async {
    if (_files.isEmpty) {
      setState(() => _error = 'Приложите хотя бы одну выгрузку');
      return;
    }
    if (_files.length > 3) {
      setState(() => _error = 'За раз принимается не больше трёх файлов');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _result = null;
    });
    try {
      final result = await ref.read(gisServiceProvider).importPortalBundle(
            _files.keys.toList(),
            fillEmptyOnly: _fillEmptyOnly,
          );
      setState(() => _result = result);
    } catch (e) {
      setState(() => _error = _message(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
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

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Массовое заполнение данных')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          Text(
            'Выгрузите в личном кабинете ГИС ЖКХ три файла и приложите их '
            'здесь. Приложение заполнит из них поля, которые ведёт само — '
            'вручную эти сведения пришлось бы вбивать по одному счёту.',
            style: TextStyle(fontSize: 12.5, color: cs.onSurface.withAlpha(175)),
          ),
          const SizedBox(height: 16),

          for (final item in _expected) _expectedCard(item, cs),

          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _busy ? null : _pick,
            icon: const Icon(Icons.attach_file),
            label: Text(_files.isEmpty
                ? 'Выбрать файлы'
                : 'Добавить ещё (выбрано ${_files.length})'),
          ),
          if (_files.isNotEmpty) ...[
            const SizedBox(height: 8),
            for (final entry in _files.entries)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.description_outlined, size: 20),
                title: Text(entry.value,
                    style: const TextStyle(fontSize: 12.5),
                    maxLines: 2, overflow: TextOverflow.ellipsis),
                trailing: IconButton(
                  icon: const Icon(Icons.close, size: 18),
                  tooltip: 'Убрать',
                  onPressed: _busy
                      ? null
                      : () => setState(() => _files.remove(entry.key)),
                ),
              ),
          ],

          const SizedBox(height: 8),
          // Главный выбор оператора: дополнить или переписать. Поэтому
          // не галочкой в углу, а двумя явными вариантами.
          RadioGroup<bool>(
            groupValue: _fillEmptyOnly,
            // RadioGroup ждёт ValueChanged без null: блокируем выбор
            // на время запроса самим значением, а не пустым обработчиком.
            onChanged: (v) {
              if (_busy) return;
              setState(() => _fillEmptyOnly = v ?? true);
            },
            child: Column(
              children: const [
                RadioListTile<bool>(
                  value: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text('Заполнить только пустые поля',
                      style: TextStyle(fontSize: 14)),
                  subtitle: Text(
                    'То, что уже введено в приложении, остаётся как есть',
                    style: TextStyle(fontSize: 11.5),
                  ),
                ),
                RadioListTile<bool>(
                  value: false,
                  contentPadding: EdgeInsets.zero,
                  title: Text('Заменить значениями из выгрузок',
                      style: TextStyle(fontSize: 14)),
                  subtitle: Text(
                    'Портал считается источником истины: расхождения '
                    'перезаписываются',
                    style: TextStyle(fontSize: 11.5),
                  ),
                ),
              ],
            ),
          ),

          if (_error != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppTheme.errorRed.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(_error!,
                  style: const TextStyle(
                      fontSize: 12.5, color: AppTheme.errorRed)),
            ),
          ],

          if (_result != null) ...[
            const SizedBox(height: 16),
            _resultCard(_result!, cs),
          ],

          const SizedBox(height: 20),
          SizedBox(
            height: 48,
            child: FilledButton.icon(
              onPressed: _busy ? null : _run,
              icon: _busy
                  ? const SizedBox(
                      width: 16, height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.sync_alt),
              label: Text(_busy ? 'Переношу…' : 'Выполнить перенос данных'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _expectedCard(_Expected item, ColorScheme cs) => Card(
        margin: const EdgeInsets.only(bottom: 8),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(item.title,
                  style: const TextStyle(
                      fontSize: 13.5, fontWeight: FontWeight.w600)),
              const SizedBox(height: 2),
              Text('лист: ${item.sheet}',
                  style: TextStyle(
                      fontSize: 11, color: cs.onSurface.withAlpha(140))),
              const SizedBox(height: 4),
              Text('Переносится: ${item.brings}',
                  style: TextStyle(
                      fontSize: 11.5, color: cs.onSurface.withAlpha(185))),
            ],
          ),
        ),
      );

  Widget _resultCard(Map<String, dynamic> result, ColorScheme cs) {
    final files = (result['files'] as Map?) ?? const {};
    final byField = (result['by_field'] as List?) ?? const [];
    final warnings = (result['warnings'] as List?) ?? const [];
    final total = result['warnings_total'] ?? warnings.length;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cs.primary.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Перенос выполнен',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          Text(
            'Сопоставлено строк: ${result['matched']} · '
            'изменено записей: ${result['updated']} · '
            'пропущено: ${result['skipped']}',
            style: const TextStyle(fontSize: 12.5),
          ),
          if (files.isNotEmpty) ...[
            const SizedBox(height: 8),
            const Text('Разобранные листы',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
            for (final entry in files.entries)
              Text('• ${entry.key}: ${entry.value} строк',
                  style: const TextStyle(fontSize: 11.5)),
          ],
          if (byField.isNotEmpty) ...[
            const SizedBox(height: 8),
            const Text('Что заполнено',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final item in byField.take(24))
                  Chip(
                    visualDensity: VisualDensity.compact,
                    label: Text('${item['field']}: ${item['count']}',
                        style: const TextStyle(fontSize: 11)),
                  ),
              ],
            ),
          ],
          if (warnings.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text('Замечания ($total)',
                style: const TextStyle(
                    fontSize: 12.5, fontWeight: FontWeight.w600)),
            const SizedBox(height: 2),
            Text(
              'Обычно это строки по домам и счетам, которых в приложении '
              'пока нет: их сначала нужно завести.',
              style: TextStyle(
                  fontSize: 11, color: cs.onSurface.withAlpha(150)),
            ),
            const SizedBox(height: 4),
            for (final w in warnings.take(15))
              Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: Text('• $w', style: const TextStyle(fontSize: 11.5)),
              ),
          ],
        ],
      ),
    );
  }
}
