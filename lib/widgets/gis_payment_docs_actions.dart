import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/import_policy_models.dart';
import '../screens/import_center/import_center_screen.dart';
import '../services/file_export_helper.dart';
import '../services/gis_pd_components.dart';
import '../services/gis_service.dart';
import '../services/tenant_service.dart';
import '../utils/app_theme.dart';
import '../utils/upload_file.dart';
import 'gis_appeals_actions.dart';
import 'gis_pd_components.dart';
import 'gis_preflight_card.dart';
import 'ios_ui.dart';
import 'month_year_picker_dialog.dart';

const List<String> _xlsImportAllowedExtensions = ['xls', 'xlsx'];

const List<String> _monthNamesRu = [
  '',
  'Январь',
  'Февраль',
  'Март',
  'Апрель',
  'Май',
  'Июнь',
  'Июль',
  'Август',
  'Сентябрь',
  'Октябрь',
  'Ноябрь',
  'Декабрь',
];

String _formatMonthYear(DateTime d) => '${_monthNamesRu[d.month]} ${d.year}';

/// Параметры выгрузки платёжных документов в шаблон ГИС ЖКХ.
///
/// [period] == `null` означает выгрузку за все доступные периоды.
class GisPaymentDocsExportOptions {
  final DateTime? period;
  final int? confirmedSession;

  const GisPaymentDocsExportOptions({this.period, this.confirmedSession});
}

/// Загрузить платёжные документы через «Импорт XLS» напрямую с экрана
/// «Платежные документы»: сразу открывает выбор файла `.xls`/`.xlsx`
/// на устройстве, затем переходит в [ImportCenterScreen] со сценарием
/// [ImportScenario.billingXls] и уже прикреплённым файлом.
Future<void> pickAndOpenPaymentDocsXlsImport(
  BuildContext context, {
  DateTime? initialPeriod,
  VoidCallback? onCompleted,
}) async {
  try {
    final picked = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: _xlsImportAllowedExtensions,
      dialogTitle: 'Выберите файл платёжных документов (.xls или .xlsx)',
      withData: kIsWeb,
    );
    if (picked == null || picked.files.isEmpty || !context.mounted) return;
    final upload = UploadFile.fromPlatformFile(picked.files.single);
    if (upload == null || !context.mounted) return;

    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ImportCenterScreen(
          initialScenario: ImportScenario.billingXls,
          lockedSingleScenario: true,
          customTitle: 'Импорт XLS',
          initialFiles: [upload],
          initialPeriod: initialPeriod,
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

/// iOS 27.2.1 Liquid Glass шторка выбора периода для выгрузки шаблона
/// платёжных документов ГИС ЖКХ.
Future<GisPaymentDocsExportOptions?> pickGisPaymentDocsExportOptions(
  BuildContext context, {
  DateTime? initialPeriod,
  List<DateTime> availablePeriods = const [],
}) async {
  final now = DateTime.now();
  final uniquePeriods = <DateTime>[];
  final seen = <String>{};
  for (final d in availablePeriods) {
    final norm = DateTime(d.year, d.month, 1);
    final k = '${norm.year}-${norm.month}';
    if (seen.add(k)) uniquePeriods.add(norm);
  }
  uniquePeriods.sort((a, b) => b.compareTo(a));

  var byMonth = initialPeriod != null;
  final session = TenantService.sessionGeneration;
  var componentTotalsConfirmed = false;
  var selectedMonth = initialPeriod != null
      ? DateTime(initialPeriod.year, initialPeriod.month, 1)
      : (uniquePeriods.isNotEmpty
          ? uniquePeriods.first
          : DateTime(now.year, now.month, 1));

  return showModalBottomSheet<GisPaymentDocsExportOptions>(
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
                    title: 'Платёжные документы',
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
                          'Расчётный период',
                          padding: EdgeInsets.fromLTRB(4, 0, 4, 8),
                        ),
                        IosSegmentedControl<bool>(
                          segments: const {
                            false: 'За всё время',
                            true: 'За месяц',
                          },
                          selected: byMonth,
                          onChanged: (v) => setSheet(() => byMonth = v),
                        ),
                        const SizedBox(height: 14),
                        if (byMonth) ...[
                          IosGroupedSection(
                            children: [
                              InkWell(
                                onTap: () async {
                                  final picked =
                                      await showMonthYearPickerDialog(
                                    context: ctx,
                                    initialDate: selectedMonth,
                                    firstYear: 2020,
                                    lastYear: now.year + 2,
                                    title: 'Расчётный период ПД',
                                  );
                                  if (picked != null) {
                                    setSheet(() {
                                      selectedMonth = DateTime(
                                        picked.year,
                                        picked.month,
                                        1,
                                      );
                                    });
                                  }
                                },
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 11,
                                  ),
                                  child: Row(
                                    children: [
                                      IosSquircleIcon(
                                        icon: Icons.calendar_month_rounded,
                                        color: accent,
                                        size: 30,
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Text(
                                          'Расчётный месяц',
                                          style: TextStyle(
                                            fontSize: 14.5,
                                            fontWeight: FontWeight.w500,
                                            color: cs.onSurface,
                                          ),
                                        ),
                                      ),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 4,
                                        ),
                                        decoration: BoxDecoration(
                                          color: AppTheme.subtleFill(ctx),
                                          borderRadius:
                                              BorderRadius.circular(10),
                                        ),
                                        child: Text(
                                          _formatMonthYear(selectedMonth),
                                          style: TextStyle(
                                            fontSize: 13.5,
                                            fontWeight: FontWeight.w700,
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
                              ),
                            ],
                          ),
                          if (uniquePeriods.isNotEmpty) ...[
                            const SizedBox(height: 10),
                            Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              children: [
                                for (final p in uniquePeriods.take(4))
                                  ChoiceChip(
                                    label: Text(
                                      _formatMonthYear(p),
                                      style: const TextStyle(fontSize: 12.5),
                                    ),
                                    selected: p.year == selectedMonth.year &&
                                        p.month == selectedMonth.month,
                                    onSelected: (_) => setSheet(
                                      () => selectedMonth = p,
                                    ),
                                    materialTapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                  ),
                              ],
                            ),
                          ],
                        ] else
                          IosGlassCard(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 11,
                            ),
                            child: Row(
                              children: [
                                IosSquircleIcon(
                                  icon: Icons.info_outline_rounded,
                                  color: accent,
                                  size: 28,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    'В шаблон попадут все периоды с учётом фильтров списка.',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      height: 1.35,
                                      color: cs.onSurface.withAlpha(175),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        GisComponentTotalsCheck(
                          value: componentTotalsConfirmed,
                          onChanged: (v) => setSheet(() => componentTotalsConfirmed = v),
                        ),
                        const GisPdComponentsControl(),
                        const SizedBox(height: 18),
                        SizedBox(
                          height: 48,
                          child: FilledButton.icon(
                            key: const ValueKey('gis_pd_export_confirm_btn'),
                            onPressed: () => Navigator.of(ctx).pop(
                              GisPaymentDocsExportOptions(
                                period: byMonth ? selectedMonth : null,
                                confirmedSession: componentTotalsConfirmed ? session : null,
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

/// Выгрузить платёжные документы в официальный шаблон ГИС ЖКХ напрямую с экрана
/// «Платежные документы» (как в разделе «Интеграция ГИС ЖКХ»), включая кнопку
/// скачивания файла проблем, если часть документов не прошла проверки портала.
Future<void> runGisPaymentDocsExport(
  BuildContext context,
  WidgetRef ref, {
  String title = 'Платёжные документы',
  GisPaymentDocsExportOptions? preselectedOptions,
  DateTime? initialPeriod,
  List<DateTime> availablePeriods = const [],
  List<int>? accountIds,
  Map<String, dynamic> pdFilters = const {},
  String selection = 'Все дома с котельной на балансе',
}) async {
  final options = preselectedOptions ??
      await pickGisPaymentDocsExportOptions(
        context,
        initialPeriod: initialPeriod,
        availablePeriods: availablePeriods,
      );
  if (options == null || !context.mounted) return;
  final session = TenantService.sessionGeneration;
  if (options.confirmedSession != null && options.confirmedSession != session) return;
  final filters = gisPdFilters(options.confirmedSession == session, pdFilters);

  try {
    final service = ref.read(gisServiceProvider);
    final components = ref.read(gisPdComponentsProvider);
    final check = await service.preflight(
      components: components,
      period: options.period,
      accountIds: accountIds,
      pdFilters: filters,
    );
    if (!context.mounted || session != TenantService.sessionGeneration) return;
    final docs = check.documents;
    final decision = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Проверка выгрузки ПД'),
        content: SingleChildScrollView(
          child: Text([
            selection,
            options.period == null ? 'Все периоды' : _formatMonthYear(options.period!),
            if (options.confirmedSession != null)
              'Подтверждена выгрузка итоговой суммы для ЛС РЦ и РСО.',
            if (components != null)
              'Компоненты УК и ТСЖ · ${components.description} · ${components.catalog.template.name}',
            'Готово ${docs.ready} из ${docs.total}. С проблемами ${docs.problems}.',
            if (docs.componentMappingProblems > 0)
              gisComponentProblem(docs.componentMappingProblems),
            if (docs.total == 0) 'За выбранный период и с этими фильтрами нет документов.',
            ...check.errors,
            ...check.warnings,
          ].join('\n')),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Закрыть'),
          ),
          if (docs.componentMappingProblems > 0)
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'components'),
              child: const Text('Настроить компоненты'),
            ),
          if (docs.problems > 0)
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'problems'),
              child: const Text('Скачать файл проблем'),
            ),
          if (check.valid && docs.ready > 0)
            FilledButton(
              onPressed: () => Navigator.pop(ctx, 'export'),
              child: Text('Выгрузить ${docs.ready}'),
            ),
        ],
      ),
    );
    if (!context.mounted || decision == null || session != TenantService.sessionGeneration) return;
    if (decision == 'components') {
      final changed = await configureGisPdComponents(context);
      if (!changed || !context.mounted || session != TenantService.sessionGeneration) return;
      // Новое сопоставление требует повторной проверки той же выборки.
      return runGisPaymentDocsExport(context, ref,
          title: title, preselectedOptions: options, accountIds: accountIds,
          pdFilters: pdFilters, selection: selection);
    }
    if (!identical(components, ref.read(gisPdComponentsProvider))) return;
    if (decision == 'problems') {
      await _downloadPdProblems(context, ref, period: options.period,
          accountIds: accountIds, pdFilters: filters, components: components);
      return;
    }
    final result = await service.exportPaymentDocuments(
      components: components,
      period: options.period,
      accountIds: accountIds,
      pdFilters: filters,
    );
    if (!context.mounted || session != TenantService.sessionGeneration) return;
    final mime = result.isArchive
        ? 'application/zip'
        : 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';

    final saved = await FileExportHelper.exportBytes(
      bytes: result.bytes,
      fileName: result.fileName,
      mimeType: mime,
      subject: title,
    );
    if (FileExportHelper.exportCancelled(saved) || !context.mounted) return;

    const archiveHint = 'Распакуйте ZIP и загрузите каждый файл в ГИС ЖКХ.';
    if (!result.hasIssues) {
      final total = result.hasStats ? 'Записей в выгрузке ${result.exported}. ' : '';
      final next = result.isArchive ? archiveHint : 'Загрузите файл в ГИС ЖКХ.';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '$total$next Проверьте статус. Для проекта выберите «Разместить информацию о начислениях», затем верните результат в раздел «ГИС ЖКХ».',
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
        final red = AppTheme.red(ctx);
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
                    subtitle: options.period != null
                        ? 'Результат за ${_formatMonthYear(options.period!)}'
                        : 'Результат выгрузки в ГИС ЖКХ',
                    icon: Icons.fact_check_rounded,
                    iconColor: result.problems > 0 ? orange : green,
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
                            if (result.problems > 0)
                              IosStatusPill(
                                label: 'Проблемных: ${result.problems}',
                                color: red,
                                icon: Icons.warning_amber_rounded,
                              ),
                          ],
                        ),
                        if (result.problems > 0 || result.skipped > 0) ...[
                          const SizedBox(height: 12),
                          IosGlassCard(
                            padding: const EdgeInsets.all(12),
                            child: const Text(
                              'Проверьте список проблем и исправьте данные перед повторной выгрузкой.\n'
                              'Проверьте статус на портале. Для проекта выберите '
                              '«Разместить информацию о начислениях», затем верните '
                              'файл результата в раздел «ГИС ЖКХ» для квитирования.',
                              style: TextStyle(fontSize: 12.5, height: 1.4),
                            ),
                          ),
                        ],
                        if (result.exportNotice != null) ...[
                          const SizedBox(height: 12),
                          Text(result.exportNotice!),
                        ] else if (result.isArchive) ...[
                          const SizedBox(height: 12),
                          const Text(archiveHint),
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
                        if (result.problems > 0) ...[
                          SizedBox(
                            height: 46,
                            child: OutlinedButton.icon(
                              onPressed: () async {
                                Navigator.pop(ctx);
                                if (session != TenantService.sessionGeneration) return;
                                if (!identical(components, ref.read(gisPdComponentsProvider))) return;
                                await _downloadPdProblems(
                                  context,
                                  ref,
                                  period: options.period,
                                  components: components,
                                  accountIds: accountIds,
                                  pdFilters: filters,
                                );
                              },
                              icon: const Icon(
                                Icons.download_for_offline_rounded,
                                size: 19,
                              ),
                              label: const Text('Скачать файл проблем'),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: red,
                                side: BorderSide(color: red.withAlpha(120)),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(14),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 10),
                        ],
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

Future<void> _downloadPdProblems(
  BuildContext context,
  WidgetRef ref, {
  DateTime? period,
  GisPdComponents? components,
  List<int>? accountIds,
  Map<String, dynamic> pdFilters = const {},
}) async {
  try {
    final result = await ref
        .read(gisServiceProvider)
        .exportPaymentDocumentsProblems(
          components: components,
          period: period,
          accountIds: accountIds,
          pdFilters: pdFilters,
        );
    final mime = result.fileName.toLowerCase().endsWith('.zip')
        ? 'application/zip'
        : 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
    await FileExportHelper.exportBytes(
      bytes: result.bytes,
      fileName: result.fileName,
      mimeType: mime,
      subject: 'Проблемные платежные документы',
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
