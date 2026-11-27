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
import 'ios_ui.dart';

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

/// iOS 27.2.1 Liquid Glass шторка выбора периода выгрузки ответов на обращения ГИС ЖКХ.
Future<GisAppealsExportRange?> pickGisAppealsExportRange(
  BuildContext context,
) async {
  final now = DateTime.now();
  var preset = 0; // 0 = этот месяц, 1 = прошлый, 2 = 3 месяца, 3 = свой
  var from = DateTime(now.year, now.month, 1);
  var to = DateTime(now.year, now.month + 1, 0);
  var onlyUnsent = false;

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
                                'Не отправлять в портал повторно',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: cs.onSurface.withAlpha(135),
                                ),
                              ),
                              value: onlyUnsent,
                              onChanged: (v) =>
                                  setSheet(() => onlyUnsent = v),
                            ),
                          ],
                        ),
                        const SizedBox(height: 18),
                        SizedBox(
                          height: 48,
                          child: FilledButton.icon(
                            key: const ValueKey('gis_export_confirm_btn'),
                            onPressed: () => Navigator.of(ctx).pop(
                              GisAppealsExportRange(from, to, onlyUnsent),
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
  GisAppealsExportRange? preselectedRange,
}) async {
  final range = preselectedRange ?? await pickGisAppealsExportRange(context);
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
                              label: 'Выгружено: ${result.exported}',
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
                        if (result.warnings.isNotEmpty) ...[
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
                                    'и ещё ${result.warningsHidden} — полный список в журнале сервера',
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
        content: Text(_gisErrorText(e)),
        backgroundColor: AppTheme.red(context),
        duration: const Duration(seconds: 4),
      ),
    );
  }
}

/// Единая стеклянная капсула iOS 27.2.1 «ГИС ЖКХ: Загрузить | Выгрузить»
/// для шапки и панели «Журнала инцидентов».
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
    if (!canImport && !canExport) return const SizedBox.shrink();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);

    if (compact) {
      // Широкий экран (AppBar): единая iOS Liquid Glass капсула высотой 36px
      return Container(
        height: 36,
        decoration: BoxDecoration(
          color: isDark
              ? Colors.white.withAlpha(18)
              : Colors.black.withAlpha(11),
          borderRadius: BorderRadius.circular(18),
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
                key: const ValueKey('incidents_gis_import_btn'),
                tooltip: 'Загрузить обращения из ГИС ЖКХ (.xlsx / .zip)',
                icon: Icons.upload_file_rounded,
                iconColor: accent,
                label: 'Загрузить',
                enabled: !isExporting,
                onTap: onImport,
              ),
            if (canImport && canExport)
              Container(
                width: 0.8,
                height: 18,
                color: cs.onSurface.withAlpha(isDark ? 36 : 26),
              ),
            if (canExport)
              _CompactPillAction(
                key: const ValueKey('incidents_gis_export_btn'),
                tooltip: 'Выгрузить ответы на обращения в ГИС ЖКХ',
                icon: Icons.download_rounded,
                iconColor: green,
                label: 'Выгрузить',
                loading: isExporting,
                enabled: !isExporting,
                onTap: onExport,
              ),
          ],
        ),
      );
    }

    // Смартфон: тонкая стеклянная карточка-полоска iOS 27.2.1 (высота 44px)
    // с двумя нативными сегментами «Загрузить» и «Выгрузить» + цветными squircle.
    return IosGlassCard(
      borderRadius: 16,
      child: SizedBox(
        height: 44,
        child: Row(
          children: [
            if (canImport)
              Expanded(
                child: _MobileGlassSegment(
                  key: const ValueKey('incidents_gis_import_btn'),
                  icon: Icons.upload_file_rounded,
                  iconColor: accent,
                  label: 'Загрузить',
                  tag: 'ГИС',
                  enabled: !isExporting,
                  onTap: onImport,
                ),
              ),
            if (canImport && canExport)
              Container(
                width: 0.75,
                height: 22,
                color: cs.onSurface.withAlpha(isDark ? 28 : 20),
              ),
            if (canExport)
              Expanded(
                child: _MobileGlassSegment(
                  key: const ValueKey('incidents_gis_export_btn'),
                  icon: Icons.download_rounded,
                  iconColor: green,
                  label: 'Выгрузить',
                  tag: 'ГИС',
                  loading: isExporting,
                  enabled: !isExporting,
                  onTap: onExport,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _CompactPillAction extends StatelessWidget {
  final String tooltip;
  final IconData icon;
  final Color iconColor;
  final String label;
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
            padding: const EdgeInsets.symmetric(horizontal: 11),
            child: Center(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (loading)
                    SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: iconColor,
                      ),
                    )
                  else
                    Icon(
                      icon,
                      size: 16,
                      color: enabled ? iconColor : onSurface.withAlpha(90),
                    ),
                  const SizedBox(width: 5),
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.1,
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

class _MobileGlassSegment extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final String label;
  final String tag;
  final bool loading;
  final bool enabled;
  final VoidCallback onTap;

  const _MobileGlassSegment({
    super.key,
    required this.icon,
    required this.iconColor,
    required this.label,
    required this.tag,
    required this.onTap,
    this.loading = false,
    this.enabled = true,
  });

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: enabled ? onTap : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (loading)
                SizedBox(
                  width: 24,
                  height: 24,
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: iconColor,
                    ),
                  ),
                )
              else
                IosSquircleIcon(
                  icon: icon,
                  color: iconColor,
                  size: 24,
                  iconSize: 13.5,
                ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.15,
                    color: enabled
                        ? onSurface.withAlpha(235)
                        : onSurface.withAlpha(100),
                  ),
                ),
              ),
              const SizedBox(width: 5),
              Text(
                tag,
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                  color: iconColor.withAlpha(enabled ? 200 : 90),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
