import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/import_policy_models.dart';
import '../screens/gis_screen.dart';
import '../screens/import_center/import_center_screen.dart';
import '../services/file_export_helper.dart';
import '../services/gis_service.dart';
import '../utils/app_theme.dart';
import '../utils/upload_file.dart';

/// Период выгрузки ответов на обращения ГИС ЖКХ: «с какого по какой день».
class GisAppealsExportRange {
  final DateTime from;
  final DateTime to;
  final bool onlyUnsent;

  const GisAppealsExportRange(this.from, this.to, this.onlyUnsent);
}

String _dmy(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')}.'
    '${d.month.toString().padLeft(2, '0')}.${d.year}';

String _gisErrorText(Object e) {
  if (e is DioException) {
    var data = e.response?.data;
    if (data is List<int>) {
      try {
        data = jsonDecode(utf8.decode(data));
      } catch (_) {
        data = null;
      }
    } else if (data is String) {
      try {
        data = jsonDecode(data);
      } catch (_) {}
    }
    final detail = data is Map ? data['detail']?.toString() : null;
    if (detail != null && detail.startsWith('permission_denied')) {
      return 'Нет прав на обмен данными с ГИС ЖКХ';
    }
    if (e.response?.statusCode == 503) {
      return detail ?? 'Шаблоны ГИС не установлены на сервере';
    }
    return detail ?? e.message ?? 'Ошибка сети';
  }
  return e.toString();
}

/// Диалог выбора периода выгрузки ответов на обращения ГИС ЖКХ.
/// Используется и в «ГИС ЖКХ», и напрямую из «Журнала инцидентов».
Future<GisAppealsExportRange?> pickGisAppealsExportRange(
  BuildContext context,
) async {
  final now = DateTime.now();
  var from = DateTime(now.year, now.month, 1);
  var to = DateTime(now.year, now.month + 1, 0);
  var onlyUnsent = false;

  Future<DateTime?> pickDate(DateTime initial, String label) => showDatePicker(
        context: context,
        initialDate: initial,
        firstDate: DateTime(2020),
        lastDate: DateTime(now.year + 2, 12, 31),
        helpText: label,
      );

  return showDialog<GisAppealsExportRange>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDialog) => AlertDialog(
        title: const Text('Ответы на обращения (ГИС ЖКХ)'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'За какой период выгрузить ответы? Период считается по '
              'дате обращения.',
              style: TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 12),
            ListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              leading: const Icon(Icons.event, size: 20),
              title: const Text('С', style: TextStyle(fontSize: 13)),
              subtitle: Text(
                _dmy(from),
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              onTap: () async {
                final d = await pickDate(from, 'Начало периода');
                if (d != null) setDialog(() => from = d);
              },
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              leading: const Icon(Icons.event_available, size: 20),
              title: const Text('По', style: TextStyle(fontSize: 13)),
              subtitle: Text(
                _dmy(to),
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              onTap: () async {
                final d = await pickDate(to, 'Конец периода');
                if (d != null) setDialog(() => to = d);
              },
            ),
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: onlyUnsent,
              onChanged: (v) => setDialog(() => onlyUnsent = v),
              title: const Text(
                'Только не выгруженные ранее',
                style: TextStyle(fontSize: 13),
              ),
              subtitle: const Text(
                'чтобы не отправлять в портал повторно',
                style: TextStyle(fontSize: 11),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx)
                .pop(GisAppealsExportRange(from, to, onlyUnsent)),
            child: const Text('Выгрузить'),
          ),
        ],
      ),
    ),
  );
}

/// Загрузить обращения из ГИС ЖКХ напрямую из «Журнала инцидентов»:
/// сразу открывает выбор файла на устройстве (`.xlsx`, `.xlsm`, `.zip`),
/// после чего переходит в экран загрузки «Обращения и ответы (ГИС ЖКХ)»
/// с уже прикреплённым файлом.
Future<void> pickAndOpenGisAppealsImport(
  BuildContext context, {
  int? initialBoilerHouseId,
  VoidCallback? onCompleted,
}) async {
  try {
    final picked = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: gisImportAllowedExtensions,
      dialogTitle: 'Выберите выгрузку обращений ГИС ЖКХ (.xlsx, .xlsm или .zip)',
      withData: kIsWeb,
    );
    if (picked == null || picked.files.isEmpty || !context.mounted) return;
    final upload = UploadFile.fromPlatformFile(picked.files.single);
    if (upload == null || !context.mounted) return;

    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ImportCenterScreen(
          initialScenario: ImportScenario.gisExtraTemplates,
          initialGisExtraKind: 'appeals',
          lockedSingleScenario: true,
          customTitle: 'Обращения и ответы (ГИС ЖКХ)',
          initialBoilerHouseId: initialBoilerHouseId,
          initialFiles: [upload],
        ),
      ),
    );
    onCompleted?.call();
  } catch (e) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Не удалось выбрать файл: $e'),
        backgroundColor: AppTheme.red(context),
      ),
    );
  }
}

/// Выгрузить ответы на обращения в шаблон ГИС ЖКХ напрямую из «Журнала инцидентов».
Future<void> runGisAppealsExport(
  BuildContext context,
  WidgetRef ref, {
  String title = 'Обращения и ответы',
}) async {
  final range = await pickGisAppealsExportRange(context);
  if (range == null || !context.mounted) return;

  try {
    final result = await ref.read(gisServiceProvider).exportAnswers(
          from: range.from,
          to: range.to,
          onlyUnsent: range.onlyUnsent,
        );
    final mime = result.fileName.toLowerCase().endsWith('.zip')
        ? 'application/zip'
        : 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';

    await FileExportHelper.exportBytes(
      bytes: result.bytes,
      fileName: result.fileName,
      mimeType: mime,
      subject: title,
    );
    if (!context.mounted) return;

    if (!result.hasStats) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text(
            'Файл готов. Загрузите его в личном кабинете ГИС ЖКХ.',
          ),
          backgroundColor: AppTheme.green(context),
        ),
      );
      return;
    }

    if (result.skipped == 0 && result.notInWork == 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Файл готов: ${result.exported} записей. '
            'Загрузите его в личном кабинете ГИС ЖКХ.',
          ),
          backgroundColor: AppTheme.green(context),
        ),
      );
      return;
    }

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (result.notInWork > 0)
                Container(
                  padding: const EdgeInsets.all(10),
                  margin: const EdgeInsets.only(bottom: 10),
                  decoration: BoxDecoration(
                    color: AppTheme.orange(ctx).withAlpha(30),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    'Не включено обращений: ${result.notInWork} — они не в '
                    'статусе «В работе», и портал ответ по ним не примет. '
                    'Возьмите их в работу в личном кабинете ГИС ЖКХ, '
                    'заново загрузите выгрузку обращений и повторите.',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              Text(
                'Выгружено записей: ${result.exported}',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              if (result.skipped > 0) ...[
                const SizedBox(height: 4),
                Text(
                  'Пропущено: ${result.skipped}',
                  style: TextStyle(color: AppTheme.orange(ctx)),
                ),
              ],
              if (result.warnings.isNotEmpty) ...[
                const SizedBox(height: 10),
                for (final w in result.warnings)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text('• $w', style: const TextStyle(fontSize: 11.5)),
                  ),
                if (result.warningsHidden > 0)
                  Text(
                    'и ещё ${result.warningsHidden} — полный список в журнале сервера',
                    style: const TextStyle(
                      fontSize: 11.5,
                      fontStyle: FontStyle.italic,
                    ),
                  ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Понятно'),
          ),
        ],
      ),
    );
  } catch (e) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(_gisErrorText(e)),
        backgroundColor: AppTheme.red(context),
        duration: const Duration(seconds: 4),
      ),
    );
  }
}
