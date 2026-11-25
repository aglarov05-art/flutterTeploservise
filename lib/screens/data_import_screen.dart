import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/data_import_service.dart';
import '../utils/app_theme.dart';
import '../utils/upload_file.dart';
import '../widgets/ios_ui.dart';

/// Импорт данных из выгрузок прежней системы.
///
/// Принимает `boilerhouses.json` и `TeploserviceDump_*.zip`. Тип файла
/// определяет сервер по содержимому, поэтому переименованный файл тоже
/// подойдёт — выбирать формат вручную не нужно.
class DataImportScreen extends ConsumerStatefulWidget {
  const DataImportScreen({super.key});

  @override
  ConsumerState<DataImportScreen> createState() => _DataImportScreenState();
}

class _DataImportScreenState extends ConsumerState<DataImportScreen> {
  UploadFile? _file;
  String? _fileName;
  ImportPreview? _preview;
  ImportResult? _result;
  bool _busy = false;
  double _progress = 0;
  String? _error;

  Future<void> _pick() async {
    final picked = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['json', 'zip'],
      withData: kIsWeb,
    );
    final pf = picked?.files.single;
    final upload = pf != null ? UploadFile.fromPlatformFile(pf) : null;
    if (upload == null) return;

    setState(() {
      _file = upload;
      _fileName = upload.name;
      _preview = null;
      _result = null;
      _error = null;
    });
    await _loadPreview();
  }

  Future<void> _loadPreview() async {
    final file = _file;
    if (file == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final preview =
          await ref.read(dataImportServiceProvider).previewUpload(file);
      setState(() => _preview = preview);
    } catch (e) {
      setState(() => _error = _errorText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _import() async {
    final file = _file;
    if (file == null) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Импортировать данные?'),
        content: Text(
          'Будут добавлены новые записи и обновлены существующие '
          '(${_preview?.totalRecords ?? 0} записей в файле).\n\n'
          'Данные попадут в вашу организацию. Отменить импорт одним '
          'действием нельзя.',
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Отмена')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Импортировать')),
        ],
      ),
    );
    if (confirmed != true) return;

    setState(() {
      _busy = true;
      _progress = 0;
      _error = null;
      _result = null;
    });
    try {
      final result = await ref.read(dataImportServiceProvider).uploadFile(
            file,
            onProgress: (sent, total) {
              if (total > 0 && mounted) {
                setState(() => _progress = sent / total);
              }
            },
          );
      setState(() => _result = result);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Импорт завершён: создано ${result.totalCreated}, '
              'обновлено ${result.totalUpdated}'),
          backgroundColor: AppTheme.green(context),
        ));
      }
    } catch (e) {
      setState(() => _error = _errorText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _errorText(Object e) {
    if (e is DioException) {
      final data = e.response?.data;
      String? detail;
      if (data is Map) detail = data['detail']?.toString();
      if (detail != null && detail.startsWith('permission_denied')) {
        return 'Нет права на импорт данных';
      }
      if (e.type == DioExceptionType.receiveTimeout) {
        return 'Сервер слишком долго отвечает. Импорт мог продолжиться — '
            'проверьте данные перед повторной попыткой.';
      }
      return detail ?? e.message ?? 'Ошибка сети';
    }
    return e.toString();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final red = AppTheme.red(context);

    return Scaffold(
      appBar: AppBar(title: const Text('Импорт данных')),
      body: Center(
        child: IosAdaptiveBody(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
            children: [
              IosGlassCard(
                tintColor: accent,
                padding: const EdgeInsets.all(16),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    IosSquircleIcon(
                      icon: Icons.info_outline_rounded,
                      color: accent,
                      size: 36,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Какие файлы подходят',
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 15,
                              color: cs.onSurface,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'boilerhouses.json — котельные с домами и лицевыми счетами.\n'
                            'TeploserviceDump_*.zip — полная выгрузка базы.\n\n'
                            'Существующие записи обновляются, новые добавляются. '
                            'Сопоставление идёт по ФИАС, UUID и номеру лицевого счёта, '
                            'поэтому повторный импорт того же файла не создаёт дублей.',
                            style: TextStyle(
                              fontSize: 12.5,
                              height: 1.4,
                              color: cs.onSurface.withAlpha(185),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              IosGlassCard(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _pick,
                      icon: const Icon(Icons.folder_open_rounded),
                      label: Text(_fileName ?? 'Выбрать файл (.json / .zip)'),
                    ),
                    if (_busy && _progress > 0 && _progress < 1) ...[
                      const SizedBox(height: 14),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(value: _progress),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Отправка: ${(_progress * 100).toStringAsFixed(0)}%',
                        style: TextStyle(
                            fontSize: 12, color: cs.onSurface.withAlpha(150)),
                      ),
                    ] else if (_busy) ...[
                      const SizedBox(height: 14),
                      const LinearProgressIndicator(),
                      const SizedBox(height: 6),
                      Text(
                        'Обработка на сервере. Для большой выгрузки это занимает до нескольких минут.',
                        style: TextStyle(
                            fontSize: 12, color: cs.onSurface.withAlpha(150)),
                      ),
                    ],
                  ],
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 14),
                IosGlassCard(
                  tintColor: red,
                  padding: const EdgeInsets.all(14),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.error_outline_rounded, size: 20, color: red),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          _error!,
                          style: TextStyle(
                              fontSize: 13, color: cs.onSurface.withAlpha(225)),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              if (_preview != null && _result == null) ...[
                const SizedBox(height: 18),
                const IosSectionHeader('Содержимое файла'),
                IosGlassCard(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          IosSquircleIcon(
                            icon: Icons.description_rounded,
                            color: AppTheme.systemIndigo,
                            size: 32,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              _preview!.formatRu,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: cs.onSurface,
                              ),
                            ),
                          ),
                          IosStatusPill(
                            label: '${_preview!.totalRecords} зап.',
                            color: accent,
                          ),
                        ],
                      ),
                      const Divider(height: 20),
                      ..._preview!.entities.entries
                          .where((e) => e.value > 0)
                          .map((e) => _row(
                                ImportEntityResult(
                                  name: e.key,
                                  created: 0,
                                  updated: 0,
                                  skipped: 0,
                                ).nameRu,
                                '${e.value}',
                              )),
                      const SizedBox(height: 16),
                      SizedBox(
                        height: 48,
                        child: FilledButton.icon(
                          onPressed: _busy ? null : _import,
                          icon: const Icon(Icons.cloud_upload_rounded),
                          label: const Text('Импортировать'),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              if (_result != null) ...[
                const SizedBox(height: 18),
                const IosSectionHeader('Результат импорта'),
                IosGlassCard(
                  tintColor: green,
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Table(
                        columnWidths: const {
                          0: FlexColumnWidth(2.2),
                          1: FlexColumnWidth(1),
                          2: FlexColumnWidth(1),
                          3: FlexColumnWidth(1),
                        },
                        children: [
                          TableRow(children: [
                            _cell('Сущность', bold: true),
                            _cell('Создано', bold: true, center: true),
                            _cell('Обновлено', bold: true, center: true),
                            _cell('Пропущено', bold: true, center: true),
                          ]),
                          ..._result!.entities.map((e) => TableRow(children: [
                                _cell(e.nameRu),
                                _cell('${e.created}', center: true),
                                _cell('${e.updated}', center: true),
                                _cell('${e.skipped}', center: true),
                              ])),
                        ],
                      ),
                      if (_result!.warnings.isNotEmpty) ...[
                        const Divider(height: 22),
                        Text(
                          'Замечания',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: AppTheme.orange(context),
                          ),
                        ),
                        const SizedBox(height: 6),
                        ..._result!.warnings.take(12).map(
                              (w) => Padding(
                                padding: const EdgeInsets.only(bottom: 4),
                                child: Text(
                                  '• $w',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: cs.onSurface.withAlpha(185),
                                  ),
                                ),
                              ),
                            ),
                        if (_result!.warningsTotal > 12)
                          Text(
                            '…и ещё ${_result!.warningsTotal - 12}',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: cs.onSurface.withAlpha(140),
                            ),
                          ),
                      ],
                      const Divider(height: 22),
                      Text(
                        'Данные на карте появятся после синхронизации: Настройки → Синхронизация.',
                        style: TextStyle(
                          fontSize: 12,
                          color: cs.onSurface.withAlpha(155),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _row(String label, String value) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          Expanded(
              child: Text(label,
                  style: TextStyle(
                      fontSize: 13.5, color: cs.onSurface.withAlpha(185)))),
          Text(value,
              style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  color: cs.onSurface)),
        ],
      ),
    );
  }

  Widget _cell(String text, {bool bold = false, bool center = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 2),
        child: Text(
          text,
          textAlign: center ? TextAlign.center : TextAlign.left,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
          ),
        ),
      );
}
