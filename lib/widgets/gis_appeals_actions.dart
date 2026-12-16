import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/import_policy_models.dart';
import '../models/permission_key.dart';
import '../screens/gis_screen.dart';
import '../screens/import_center/import_center_screen.dart';
import '../services/file_export_helper.dart';
import '../services/gis_service.dart';
import '../services/tenant_service.dart';
import '../utils/app_theme.dart';
import '../utils/upload_file.dart';
import 'gis_appeal_sync.dart';
import 'ios_ui.dart';

/// Период выгрузки ответов на обращения ГИС ЖКХ: «с какого по какой день».
class GisAppealsExportRange {
  final DateTime from;
  final DateTime to;
  final bool onlyUnsent;
  final bool markSent;

  const GisAppealsExportRange(
    this.from,
    this.to,
    this.onlyUnsent, {
    this.markSent = true,
  });
}

String _dmy(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')}.'
    '${d.month.toString().padLeft(2, '0')}.${d.year}';

/// Разбирает текст ошибки сети/сервера при обмене файлами ГИС ЖКХ
/// (включая ответы с `ResponseType.bytes`).
String gisErrorText(Object e) {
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

/// iOS 27.2.1 Liquid Glass шторка выбора периода выгрузки ответов на обращения ГИС ЖКХ.
Future<GisAppealsExportRange?> pickGisAppealsExportRange(
  BuildContext context,
) async {
  final now = DateTime.now();
  var preset = 0; // 0 = этот месяц, 1 = прошлый, 2 = 3 месяца, 3 = свой
  var from = DateTime(now.year, now.month, 1);
  var to = DateTime(now.year, now.month + 1, 0);
  var onlyUnsent = false;
  var markSent = true;

  void applyPreset(int next) {
    preset = next;
    switch (next) {
      case 0:
        from = DateTime(now.year, now.month, 1);
        to = DateTime(now.year, now.month + 1, 0);
      case 1:
        from = DateTime(now.year, now.month - 1, 1);
        to = DateTime(now.year, now.month, 0);
      case 2:
        from = DateTime(now.year, now.month - 2, 1);
        to = DateTime(now.year, now.month + 1, 0);
    }
  }

  Future<DateTime?> pickDate(
    BuildContext ctx,
    DateTime initial,
    String label,
  ) =>
      showDatePicker(
        context: ctx,
        initialDate: initial,
        firstDate: DateTime(2020),
        lastDate: DateTime(now.year + 2, 12, 31),
        helpText: label,
      );

  return showModalBottomSheet<GisAppealsExportRange>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    constraints: const BoxConstraints(maxWidth: 520),
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setSheet) {
        final theme = Theme.of(ctx);
        final cs = theme.colorScheme;
        final accent = AppTheme.accent(ctx);
        final green = AppTheme.green(ctx);
        final orange = AppTheme.orange(ctx);

        return Container(
          decoration: BoxDecoration(
            color: theme.scaffoldBackgroundColor,
            borderRadius: const BorderRadius.vertical(
              top: Radius.circular(AppTheme.sheetCornerRadius),
            ),
            border: Border(
              top: BorderSide(
                color: AppTheme.glassBorder(ctx),
                width: 0.9,
              ),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: SafeArea(
            top: false,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  IosSheetHeader(
                    title: 'Ответы на обращения',
                    subtitle: 'Выгрузка в шаблон ГИС ЖКХ',
                    icon: Icons.download_rounded,
                    iconColor: green,
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const IosSectionHeader(
                          'Период по дате обращения',
                          padding: EdgeInsets.fromLTRB(4, 0, 4, 8),
                        ),
                        IosSegmentedControl<int>(
                          segments: const {
                            0: 'Этот мес.',
                            1: 'Прошлый',
                            2: '3 мес.',
                            3: 'Свой',
                          },
                          selected: preset,
                          onChanged: (v) => setSheet(() => applyPreset(v)),
                        ),
                        const SizedBox(height: 14),
                        IosGroupedSection(
                          dividerIndent: 54,
                          children: [
                            _SheetDateRow(
                              icon: Icons.calendar_today_rounded,
                              iconColor: accent,
                              label: 'Начало периода',
                              value: _dmy(from),
                              onTap: () async {
                                final d = await pickDate(
                                  ctx,
                                  from,
                                  'Начало периода',
                                );
                                if (d != null) {
                                  setSheet(() {
                                    from = d;
                                    preset = 3;
                                    if (to.isBefore(from)) to = from;
                                  });
                                }
                              },
                            ),
                            _SheetDateRow(
                              icon: Icons.event_available_rounded,
                              iconColor: green,
                              label: 'Конец периода',
                              value: _dmy(to),
                              onTap: () async {
                                final d = await pickDate(
                                  ctx,
                                  to,
                                  'Конец периода',
                                );
                                if (d != null) {
                                  setSheet(() {
                                    to = d;
                                    preset = 3;
                                    if (from.isAfter(to)) from = to;
                                  });
                                }
                              },
                            ),
                            SwitchListTile.adaptive(
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 4,
                              ),
                              secondary: IosSquircleIcon(
                                icon: Icons.mark_email_read_rounded,
                                color: orange,
                                size: 30,
                              ),
                              title: const Text(
                                'Только не выгруженные ранее',
                                style: TextStyle(
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              subtitle: Text(
                                'Для повторной выгрузки отключите этот фильтр '
                                'и выберите тот же период.',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: cs.onSurface.withAlpha(135),
                                ),
                              ),
                              value: onlyUnsent,
                              onChanged: (v) =>
                                  setSheet(() => onlyUnsent = v),
                            ),
                            SwitchListTile.adaptive(
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 4,
                              ),
                              secondary: IosSquircleIcon(
                                icon: Icons.download_done_rounded,
                                color: green,
                                size: 30,
                              ),
                              title: const Text(
                                'Отметить ответы как выгруженные',
                                style: TextStyle(
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              subtitle: Text(
                                'Отметка появится при создании файла. '
                                'Для проверки без отметки отключите опцию. '
                                'Загрузите готовый файл на портал вручную.',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: cs.onSurface.withAlpha(155),
                                ),
                              ),
                              value: markSent,
                              onChanged: (v) => setSheet(() => markSent = v),
                            ),
                          ],
                        ),
                        const SizedBox(height: 18),
                        SizedBox(
                          height: 48,
                          child: FilledButton.icon(
                            key: const ValueKey('gis_export_confirm_btn'),
                            onPressed: () => Navigator.of(ctx).pop(
                              GisAppealsExportRange(
                                from, to, onlyUnsent, markSent: markSent,
                              ),
                            ),
                            style: FilledButton.styleFrom(
                              backgroundColor: green,
                              foregroundColor: Colors.white,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                            icon: const Icon(
                              Icons.download_rounded,
                              size: 19,
                            ),
                            label: const Text(
                              'Выгрузить файл ГИС ЖКХ',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );
}

class _SheetDateRow extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final String label;
  final String value;
  final VoidCallback onTap;

  const _SheetDateRow({
    required this.icon,
    required this.iconColor,
    required this.label,
    required this.value,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        child: Row(
          children: [
            IosSquircleIcon(icon: icon, color: iconColor, size: 30),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w500,
                  color: cs.onSurface,
                ),
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: AppTheme.subtleFill(context),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                value,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  color: cs.onSurface,
                ),
              ),
            ),
            const SizedBox(width: 4),
            Icon(
              Icons.chevron_right_rounded,
              size: 18,
              color: cs.onSurface.withAlpha(90),
            ),
          ],
        ),
      ),
    );
  }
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
  final session = TenantService.sessionGeneration;
  try {
    final picked = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: gisImportAllowedExtensions,
      dialogTitle: 'Выберите выгрузку обращений ГИС ЖКХ (.xlsx, .xlsm или .zip)',
      withData: kIsWeb,
    );
    if (picked == null ||
        picked.files.isEmpty ||
        !context.mounted ||
        session != TenantService.sessionGeneration) {
      return;
    }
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
    if (context.mounted && session == TenantService.sessionGeneration) {
      onCompleted?.call();
    }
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

const gisAnswersArchiveHint =
    'Загрузите ZIP целиком. Файл 0.xlsx и вложения должны остаться в одном архиве.';

String gisAnswersCancelled(bool markSent) => markSent
    ? 'Сохранение отменено. Ответы уже отмечены как выгруженные. '
        'Для повтора отключите «Только не выгруженные ранее».'
    : 'Сохранение отменено.';

/// Выгрузить ответы на обращения в шаблон ГИС ЖКХ напрямую из «Журнала инцидентов».
Future<void> runGisAppealsExport(
  BuildContext context,
  WidgetRef ref, {
  String title = 'Обращения и ответы',
  GisAppealsExportRange? preselectedRange,
}) async {
  final appealSync = GisAppealSync(ref);
  final range = preselectedRange ?? await pickGisAppealsExportRange(context);
  if (range == null ||
      !context.mounted ||
      !appealSync.allowed(PermissionKey.dataExport)) {
    return;
  }

  try {
    final result = await ref.read(gisServiceProvider).exportAnswers(
          from: range.from,
          to: range.to,
          onlyUnsent: range.onlyUnsent,
          markSent: range.markSent,
        );
    if (!appealSync.allowed(PermissionKey.dataExport)) return;
    appealSync.afterExport(result, marked: range.markSent);
    final mime = result.fileName.toLowerCase().endsWith('.zip')
        ? 'application/zip'
        : 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';

    final saved = await FileExportHelper.exportBytes(
      bytes: result.bytes,
      fileName: result.fileName,
      mimeType: mime,
      subject: title,
    );
    if (!context.mounted) return;
    if (FileExportHelper.exportCancelled(saved)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(gisAnswersCancelled(range.markSent))),
      );
      return;
    }

    if (!result.hasIssues) {
      final total = result.hasStats ? 'Выгружено записей ${result.exported}. ' : '';
      final next = result.isArchive
          ? gisAnswersArchiveHint
          : 'Загрузите файл в личном кабинете ГИС ЖКХ.';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('$total$next'),
          backgroundColor: AppTheme.green(context),
        ),
      );
      return;
    }

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      constraints: const BoxConstraints(maxWidth: 520),
      builder: (ctx) {
        final theme = Theme.of(ctx);
        final orange = AppTheme.orange(ctx);
        final green = AppTheme.green(ctx);
        return Container(
          decoration: BoxDecoration(
            color: theme.scaffoldBackgroundColor,
            borderRadius: const BorderRadius.vertical(
              top: Radius.circular(AppTheme.sheetCornerRadius),
            ),
            border: Border(
              top: BorderSide(color: AppTheme.glassBorder(ctx), width: 0.9),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: SafeArea(
            top: false,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  IosSheetHeader(
                    title: title,
                    subtitle: 'Результат выгрузки',
                    icon: Icons.fact_check_rounded,
                    iconColor: result.notInWork > 0 ? orange : green,
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            IosStatusPill(
                              label: result.exportCountKnown
                                  ? 'Выгружено: ${result.exported}'
                                  : 'Количество неизвестно',
                              color: green,
                              icon: Icons.check_circle_rounded,
                            ),
                            if (result.skipped > 0)
                              IosStatusPill(
                                label: 'Пропущено: ${result.skipped}',
                                color: orange,
                                icon: Icons.info_outline_rounded,
                              ),
                          ],
                        ),
                        if (result.exportNotice != null) ...[
                          const SizedBox(height: 12),
                          Text(result.exportNotice!),
                        ] else if (result.isArchive) ...[
                          const SizedBox(height: 12),
                          const Text(gisAnswersArchiveHint),
                        ],
                        if (result.notInWork > 0) ...[
                          const SizedBox(height: 12),
                          IosGlassCard(
                            tintColor: orange,
                            padding: const EdgeInsets.all(12),
                            child: Text(
                              'Не включено обращений: ${result.notInWork} — они не в '
                              'статусе «В работе», и портал ответ по ним не примет. '
                              'Возьмите их в работу в личном кабинете ГИС ЖКХ, '
                              'заново загрузите выгрузку обращений и повторите.',
                              style: const TextStyle(
                                fontSize: 12.5,
                                height: 1.4,
                              ),
                            ),
                          ),
                        ],
                        if (result.warnings.isNotEmpty || result.warningsHidden > 0) ...[
                          const SizedBox(height: 12),
                          IosGlassCard(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                for (final w in result.warnings)
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 4),
                                    child: Text(
                                      '• $w',
                                      style: const TextStyle(
                                        fontSize: 12,
                                        height: 1.35,
                                      ),
                                    ),
                                  ),
                                if (result.warningsHidden > 0)
                                  Text(
                                    'Ещё предупреждений за пределами сводки — ${result.warningsHidden}',
                                    style: const TextStyle(
                                      fontSize: 11.5,
                                      fontStyle: FontStyle.italic,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                        const SizedBox(height: 16),
                        SizedBox(
                          height: 46,
                          child: FilledButton(
                            onPressed: () => Navigator.pop(ctx),
                            style: FilledButton.styleFrom(
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                            child: const Text('Понятно'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  } catch (e) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(gisErrorText(e)),
        backgroundColor: AppTheme.red(context),
        duration: const Duration(seconds: 4),
      ),
    );
  }
}

/// Универсальная компактная стеклянная капсула iOS 27.2.1 «Загрузить | Выгрузить» —
/// для AppBar на десктопе (`height: 34`) и служебной строки на мобильных (`height: 32`).
class GisExchangeBar extends StatelessWidget {
  final bool canImport;
  final bool canExport;
  final bool isExporting;
  final bool compact;
  final VoidCallback onImport;
  final VoidCallback onExport;
  final Key? importKey;
  final Key? exportKey;
  final String importTooltip;
  final String exportTooltip;
  final String importLabel;
  final String exportLabel;

  const GisExchangeBar({
    super.key,
    required this.canImport,
    required this.canExport,
    required this.isExporting,
    required this.onImport,
    required this.onExport,
    required this.importTooltip,
    required this.exportTooltip,
    this.importKey,
    this.exportKey,
    this.importLabel = 'Загрузить',
    this.exportLabel = 'Выгрузить',
    this.compact = true,
  });

  @override
  Widget build(BuildContext context) {
    if (!canImport && !canExport) return const SizedBox.shrink();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final height = compact ? 34.0 : 32.0;

    return Container(
      height: height,
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withAlpha(16)
            : Colors.black.withAlpha(9),
        borderRadius: BorderRadius.circular(height / 2),
        border: Border.all(
          color: AppTheme.glassBorder(context),
          width: 0.75,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (canImport)
            _CompactPillAction(
              key: importKey,
              tooltip: importTooltip,
              icon: Icons.upload_file_rounded,
              iconColor: accent,
              label: importLabel,
              fontSize: compact ? 13 : 12.5,
              hPad: compact ? 11 : 9,
              enabled: !isExporting,
              onTap: onImport,
            ),
          if (canImport && canExport)
            Container(
              width: 0.75,
              height: 15,
              color: cs.onSurface.withAlpha(isDark ? 34 : 24),
            ),
          if (canExport)
            _CompactPillAction(
              key: exportKey,
              tooltip: exportTooltip,
              icon: Icons.download_rounded,
              iconColor: green,
              label: exportLabel,
              fontSize: compact ? 13 : 12.5,
              hPad: compact ? 11 : 9,
              loading: isExporting,
              enabled: !isExporting,
              onTap: onExport,
            ),
        ],
      ),
    );
  }
}

/// Капсула «Загрузить | Выгрузить» для обращений и ответов ГИС ЖКХ в «Журнале инцидентов».
class GisAppealsExchangeBar extends StatelessWidget {
  final bool canImport;
  final bool canExport;
  final bool isExporting;
  final bool compact;
  final VoidCallback onImport;
  final VoidCallback onExport;

  const GisAppealsExchangeBar({
    super.key,
    required this.canImport,
    required this.canExport,
    required this.isExporting,
    required this.onImport,
    required this.onExport,
    this.compact = true,
  });

  @override
  Widget build(BuildContext context) {
    return GisExchangeBar(
      canImport: canImport,
      canExport: canExport,
      isExporting: isExporting,
      compact: compact,
      onImport: onImport,
      onExport: onExport,
      importKey: const ValueKey('incidents_gis_import_btn'),
      exportKey: const ValueKey('incidents_gis_export_btn'),
      importTooltip: 'Загрузить обращения из ГИС ЖКХ (.xlsx / .zip)',
      exportTooltip: 'Выгрузить ответы на обращения в ГИС ЖКХ',
    );
  }
}

class _CompactPillAction extends StatelessWidget {
  final String tooltip;
  final IconData icon;
  final Color iconColor;
  final String label;
  final double fontSize;
  final double hPad;
  final bool loading;
  final bool enabled;
  final VoidCallback onTap;

  const _CompactPillAction({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.iconColor,
    required this.label,
    required this.onTap,
    this.fontSize = 13,
    this.hPad = 11,
    this.loading = false,
    this.enabled = true,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: enabled ? onTap : null,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: hPad),
            child: Center(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (loading)
                    SizedBox(
                      width: 13,
                      height: 13,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: iconColor,
                      ),
                    )
                  else
                    Icon(
                      icon,
                      size: 15,
                      color: enabled ? iconColor : onSurface.withAlpha(90),
                    ),
                  const SizedBox(width: 5),
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: fontSize,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.15,
                      color: enabled
                          ? onSurface.withAlpha(225)
                          : onSurface.withAlpha(95),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
