import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/gis_service.dart';
import '../utils/app_theme.dart';
import '../utils/upload_file.dart';
import '../widgets/ios_ui.dart';

/// Массовое заполнение данных из выгрузок личного кабинета ГИС ЖКХ.
class GisTransferScreen extends ConsumerStatefulWidget {
  const GisTransferScreen({super.key});

  @override
  ConsumerState<GisTransferScreen> createState() => _GisTransferScreenState();
}

class _Expected {
  final String title;
  final String sheet;
  final String brings;
  final IconData icon;
  final Color color;

  const _Expected(this.title, this.sheet, this.brings, this.icon, this.color);
}

const _expected = <_Expected>[
  _Expected(
    'Объекты жилищного фонда',
    'Идентификаторы помещений ГИСЖКХ',
    'кадастровые номера дома, помещений и комнат, AOGUID, собственность '
        'субъекта и муниципальная, тип общежития',
    Icons.apartment_rounded,
    AppTheme.primaryBlue,
  ),
  _Expected(
    'Экспорт ЕЛС',
    'Шаблон экспорта ЕЛС',
    'единый лицевой счёт и идентификатор ЖКУ по номеру счёта',
    Icons.badge_rounded,
    AppTheme.systemIndigo,
  ),
  _Expected(
    'Экспорт лицевых счетов, оснований и помещений',
    'Основные сведения · Помещения · Основания',
    'тип и статус счёта, даты, ФИО, СНИЛС, документ, ОГРН/КПП, площади, '
        'проживающие, тип и номер помещения, комната, доля платы, договоры',
    Icons.folder_shared_rounded,
    AppTheme.systemMint,
  ),
];

class _GisTransferScreenState extends ConsumerState<GisTransferScreen> {
  final Map<String, UploadFile> _files = {};
  bool _fillEmptyOnly = true;
  bool _busy = false;
  String? _error;
  Map<String, dynamic>? _result;

  Future<void> _pick() async {
    final picked = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['xlsx', 'xlsm', 'zip'],
      allowMultiple: true,
      withData: kIsWeb,
    );
    if (picked == null) return;
    setState(() {
      for (final file in picked.files) {
        final upload = UploadFile.fromPlatformFile(file);
        if (upload != null) _files[upload.key] = upload;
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
      final result = await ref.read(gisServiceProvider).importPortalBundleFiles(
            _files.values.toList(),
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
    final accent = AppTheme.accent(context);
    final red = AppTheme.red(context);

    return Scaffold(
      appBar: AppBar(title: const Text('Массовое заполнение данных')),
      body: Center(
        child: IosAdaptiveBody(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
            children: [
              IosGlassCard(
                tintColor: accent,
                padding: const EdgeInsets.all(14),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    IosSquircleIcon(
                      icon: Icons.sync_alt_rounded,
                      color: accent,
                      size: 34,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'Выгрузите в личном кабинете ГИС ЖКХ три файла и приложите их '
                        'здесь. Приложение заполнит из них поля, которые ведёт само — '
                        'вручную эти сведения пришлось бы вбивать по одному счёту.',
                        style: TextStyle(
                          fontSize: 12.5,
                          height: 1.4,
                          color: cs.onSurface.withAlpha(200),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              const IosSectionHeader('Поддерживаемые выгрузки'),
              for (final item in _expected) _expectedCard(item, context, cs),
              const SizedBox(height: 14),
              const IosSectionHeader('Выбор файлов'),
              IosGlassCard(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _pick,
                      icon: const Icon(Icons.attach_file_rounded),
                      label: Text(_files.isEmpty
                          ? 'Выбрать файлы (.xlsx / .xlsm / .zip)'
                          : 'Добавить ещё (выбрано ${_files.length})'),
                    ),
                    if (_files.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      for (final entry in _files.entries)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: Row(
                            children: [
                              Icon(Icons.description_outlined,
                                  size: 18, color: accent),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  entry.value.name,
                                  style: const TextStyle(fontSize: 13),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              IosCircleIconButton(
                                icon: Icons.close_rounded,
                                size: 30,
                                iconSize: 16,
                                tooltip: 'Убрать',
                                onPressed: _busy
                                    ? null
                                    : () =>
                                        setState(() => _files.remove(entry.key)),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 16),
              const IosSectionHeader('Режим обновления'),
              IosGlassCard(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                child: RadioGroup<bool>(
                  groupValue: _fillEmptyOnly,
                  onChanged: (v) {
                    if (_busy) return;
                    setState(() => _fillEmptyOnly = v ?? true);
                  },
                  child: const Column(
                    children: [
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
              ),
              if (_error != null) ...[
                const SizedBox(height: 14),
                IosGlassCard(
                  tintColor: red,
                  padding: const EdgeInsets.all(14),
                  child: Row(
                    children: [
                      Icon(Icons.error_outline_rounded, color: red, size: 20),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(_error!,
                            style: TextStyle(fontSize: 13, color: red)),
                      ),
                    ],
                  ),
                ),
              ],
              if (_result != null) ...[
                const SizedBox(height: 16),
                _resultCard(_result!, cs),
              ],
              const SizedBox(height: 20),
              SizedBox(
                height: 50,
                child: FilledButton.icon(
                  onPressed: _busy ? null : _run,
                  icon: _busy
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white),
                        )
                      : const Icon(Icons.sync_alt_rounded),
                  label: Text(_busy ? 'Переношу…' : 'Выполнить перенос данных'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _expectedCard(_Expected item, BuildContext context, ColorScheme cs) {
    final color = item.color == AppTheme.primaryBlue
        ? AppTheme.accent(context)
        : item.color;
    return IosGlassCard(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(13),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          IosSquircleIcon(icon: item.icon, color: color, size: 34),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.title,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurface,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Лист: ${item.sheet}',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: cs.onSurface.withAlpha(140),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Переносится: ${item.brings}',
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.35,
                      color: cs.onSurface.withAlpha(185),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
  }

  Widget _resultCard(Map<String, dynamic> result, ColorScheme cs) {
    final green = AppTheme.green(context);
    final accent = AppTheme.accent(context);
    final orange = AppTheme.orange(context);
    final files = (result['files'] as Map?) ?? const {};
    final byField = (result['by_field'] as List?) ?? const [];
    final warnings = (result['warnings'] as List?) ?? const [];
    final total = result['warnings_total'] ?? warnings.length;

    return IosGlassCard(
      tintColor: green,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IosSquircleIcon(
                  icon: Icons.check_circle_rounded, color: green, size: 32),
              const SizedBox(width: 10),
              Text(
                'Перенос выполнен',
                style: TextStyle(
                    fontSize: 15.5, fontWeight: FontWeight.w700, color: green),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              IosStatusPill(
                  label: 'Сопоставлено: ${result['matched']}', color: accent),
              IosStatusPill(
                  label: 'Изменено: ${result['updated']}', color: green),
              IosStatusPill(
                  label: 'Пропущено: ${result['skipped']}', color: orange),
            ],
          ),
          if (files.isNotEmpty) ...[
            const Divider(height: 20),
            const Text('Разобранные листы',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            for (final entry in files.entries)
              Text('• ${entry.key}: ${entry.value} строк',
                  style: TextStyle(
                      fontSize: 12, color: cs.onSurface.withAlpha(190))),
          ],
          if (byField.isNotEmpty) ...[
            const Divider(height: 20),
            const Text('Что заполнено',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final item in byField.take(24))
                  Chip(
                    visualDensity: VisualDensity.compact,
                    label: Text('${item['field']}: ${item['count']}',
                        style: const TextStyle(fontSize: 11.5)),
                  ),
              ],
            ),
          ],
          if (warnings.isNotEmpty) ...[
            const Divider(height: 20),
            Text('Замечания ($total)',
                style: TextStyle(
                    fontSize: 13, fontWeight: FontWeight.w700, color: orange)),
            const SizedBox(height: 2),
            Text(
              'Обычно это строки по домам и счетам, которых в приложении '
              'пока нет: их сначала нужно завести.',
              style:
                  TextStyle(fontSize: 11.5, color: cs.onSurface.withAlpha(150)),
            ),
            const SizedBox(height: 6),
            for (final w in warnings.take(15))
              Padding(
                padding: const EdgeInsets.only(bottom: 3),
                child: Text('• $w',
                    style: TextStyle(
                        fontSize: 12, color: cs.onSurface.withAlpha(195))),
              ),
          ],
        ],
      ),
    );
  }
}
