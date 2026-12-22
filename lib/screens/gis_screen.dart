import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/offline_identity.dart';
import '../models/boiler_house_models.dart';
import '../models/import_policy_models.dart';
import '../models/permission_key.dart';
import '../providers/connectivity_provider.dart';
import '../services/offline_cache_store.dart';
import '../services/offline_resolver_domains.dart';
import '../services/base_api_service.dart';
import '../services/boiler_house_service.dart';
import '../services/file_export_helper.dart';
import '../services/gis_pd_components.dart';
import '../services/gis_service.dart';
import '../services/permission_service.dart';
import '../services/realtime_event_bus.dart';
import '../services/tenant_service.dart';
import '../utils/app_theme.dart';
import '../utils/error_message_mapper.dart';
import '../utils/upload_file.dart';
import '../widgets/gis_appeals_actions.dart';
import '../widgets/gis_kvit_checklist_card.dart';
import '../widgets/gis_preflight_card.dart';
import '../widgets/controlled_dialog.dart';
import '../widgets/gis_appeal_sync.dart';
import '../widgets/ios_ui.dart';
import '../widgets/meters/meter_gis_exchange_sheet.dart';
import '../widgets/meters/meter_help_sheet.dart';
import '../widgets/month_year_picker_dialog.dart';
import 'accountant_help_screen.dart';
import 'accounts_list_screen.dart';
import 'address_book_screen.dart';
import 'gis_transfer_screen.dart';
import 'incident_list_screen.dart';
import 'payment_documents_screen.dart';
import 'reports/payments_register_screen.dart';
import 'gis_executors_screen.dart';
import 'import_center/import_center_screen.dart';
import 'meters/meters_screen.dart';
import 'org_requisites_screen.dart';

/// Допустимые расширения для загрузки шаблонов и выгрузок ГИС ЖКХ
/// (включая `.zip`-архивы напрямую с портала без предварительной распаковки).
const List<String> gisImportAllowedExtensions = ['xlsx', 'xlsm', 'zip'];

String gisArchiveHint(String kind) => kind == 'appeals'
    ? gisAnswersArchiveHint
    : 'Распакуйте ZIP и загрузите каждый файл в ГИС ЖКХ.';

final gisTemplatesProvider = FutureProvider.autoDispose<List<GisTemplateInfo>>((ref) async {
  ref.watch(offlineIdentityProvider);
  ref.watch(currentOrganizationProvider);
  final bus = ref.read(realtimeEventBusProvider);
  final sub = bus
      .onEntitiesCoalesced(
        {
          'house_work',
          'work_plan',
          'work_report',
          'saved_location',
          'account',
          'payment_document',
          'incident',
          'gis_entrance',
          'gis_lift',
          'gis_room',
          'gis_parameter',
          'gis_account_basis',
          'gis_executor',
          'gis_pd_penalty',
          'gis_pd_debt',
          'gis_pd_energy',
          'gis_pd_requisite',
          'gis_pd_service_status',
          'gis_pd_payment_notice',
          'org_requisites',
          'meter_gis_batch',
          'meter_settings',
          'meter',
          'meter_value',
        },
        readsFromServer: true,
      )
      .listen((_) => ref.invalidateSelf());
  ref.onDispose(sub.cancel);
  final offline = ref.watch(isOfflineProvider);
  if (!ref.watch(permissionStateProvider).hasPermission(PermissionKey.dataExport)) return [];
  try {
    return await ref.watch(gisServiceProvider).getTemplates();
  } on DioException {
    // Шаблоны и проверка экспорта не должны блокировать локальные карточки.
    if (offline) return [];
    rethrow;
  }
});

/// Котельные для выбора при загрузке шаблонов МКД и ЛС.
final gisBoilerHousesProvider =
    FutureProvider.autoDispose<List<BoilerHouseResponse>>((ref) async {
  ref.watch(offlineIdentityProvider);
  ref.watch(currentOrganizationProvider); // сброс кэша при смене организации
  final bus = ref.read(realtimeEventBusProvider);
  final sub = bus
      .onEntitiesCoalesced({'boiler_house'}, readsFromServer: true)
      .listen((_) => ref.invalidateSelf());
  ref.onDispose(sub.cancel);
  if (ref.watch(isOfflineProvider)) {
    if (!ref.watch(permissionStateProvider).hasPermission(PermissionKey.boilerHouseRead)) return [];
    final rows = await ref.watch(offlineCacheStoreProvider).getBoilerHousesAsApiJson();
    return rows.map(BoilerHouseResponse.fromJson).toList();
  }
  return ref.watch(boilerHouseServiceProvider).getAllBoilerHouses();
});

/// Период выгрузки: месяц или всё время (оба поля пусты).
class _PeriodRange {
  final DateTime? from;
  final DateTime? to;

  const _PeriodRange({this.from, this.to});
}

/// Параметры выгрузки квитирования: период и ОБЯЗАТЕЛЬНАЯ выгрузка
/// извещений из портала — из неё берутся уникальные номера платежей.
class _AcknowledgmentOptions {
  final DateTime? from;
  final DateTime? to;
  final UploadFile noticesFile;

  const _AcknowledgmentOptions({
    required this.noticesFile,
    this.from,
    this.to,
  });
}

/// Интеграция с ГИС ЖКХ: выгрузка данных в официальные шаблоны и загрузка
/// заполненных файлов обратно.
class GisScreen extends ConsumerStatefulWidget {
  const GisScreen({super.key});

  @override
  ConsumerState<GisScreen> createState() => _GisScreenState();
}

/// 6 независимых направлений работы с ГИС ЖКХ.
enum _GisSectionTab {
  housesAndAccounts(
    label: '1. Дома и счета',
    shortLabel: 'Дома и ЛС',
    icon: Icons.home_work_rounded,
  ),
  billingPd(
    label: '2. Начисления (ПД)',
    shortLabel: 'Начисления (ПД)',
    icon: Icons.receipt_long_rounded,
  ),
  paymentsAndKvit(
    label: '3. Оплаты и квитирование',
    shortLabel: 'Квитирование',
    icon: Icons.fact_check_rounded,
  ),
  appeals(
    label: '4. Обращения граждан',
    shortLabel: 'Обращения',
    icon: Icons.forum_rounded,
  ),
  houseWorks(
    label: '5. Работы по домам',
    shortLabel: 'Работы и акты',
    icon: Icons.handyman_rounded,
  ),
  meters(
    label: '6. Приборы учёта (ПУ)',
    shortLabel: 'Приборы учёта',
    icon: Icons.speed_rounded,
  );

  final String label;
  final String shortLabel;
  final IconData icon;

  const _GisSectionTab({
    required this.label,
    required this.shortLabel,
    required this.icon,
  });
}

/// Краткая сводка по фактически сохранённым данным устройства. Решение
/// о допустимости выгрузки принимает сервер при восстановлении связи.
final _gisOfflineSummary = FutureProvider.autoDispose.family<String, _GisSectionTab>((ref, tab) async {
  ref.watch(offlineIdentityProvider);
  final grants = ref.watch(permissionStateProvider);
  final store = ref.watch(offlineCacheStoreProvider);
  final lines = <String>[];
  Future<int> count(String sql) async => (await store.database
      .customSelect('SELECT count(*) AS n FROM $sql').getSingle()).read<int>('n');
  switch (tab) {
    case _GisSectionTab.housesAndAccounts:
      if (grants.hasPermission(PermissionKey.savedLocationRead)) {
        final totals = await store.database.customSelect(
          "SELECT COUNT(*) AS n, COUNT(CASE WHEN trim(coalesce(h.fias_house_guid,''))='' THEN 1 END) AS missing "
          'FROM saved_locations h WHERE h.is_stub=0 AND h.backend_id <> 0 AND (${store.houseOffBalanceSql})=0',
        ).getSingle();
        lines.add('Домов на балансе: ${totals.read<int>('n')}, без ФИАС: ${totals.read<int>('missing')}');
      }
      if (grants.hasPermission(PermissionKey.accountRead)) {
        final accounts = await count("cached_records WHERE collection='account'");
        final missing = await count(r"cached_records WHERE collection='account' AND trim(coalesce(json_extract(body,'$.jku_identifier'),''))=''");
        lines.add('Лицевых счетов: $accounts, без ИЖКУ: $missing');
      }
    case _GisSectionTab.billingPd:
      if (grants.hasPermission(PermissionKey.accountRead)) {
        final docs = await count(r"cached_records WHERE collection='payment_document' AND coalesce(json_extract(body,'$.import_source'),'') NOT GLOB 'debt_backfill_*'");
        lines.add('Платёжных документов за все месяцы без расчётной истории: $docs');
      }
    case _GisSectionTab.paymentsAndKvit:
      if (grants.hasPermission(PermissionKey.accountRead)) {
        final n = await count(r"cached_records WHERE collection='cashier_operation' AND json_extract(body,'$.operation_type')='payment' AND coalesce(json_extract(body,'$.is_undone'),0)=0");
        final notices = await count("cached_records WHERE collection='gis_pd_payment_notice'");
        lines.add('Учтённых оплат в кассе: $n, извещений ГИС: $notices');
      }
    case _GisSectionTab.appeals:
      if (grants.hasPermission(PermissionKey.incidentRead)) {
        final n = await count("incidents WHERE coalesce(gis_appeal_guid,gis_appeal_number,'')<>''");
        lines.add('Обращений из ГИС: $n');
      }
    case _GisSectionTab.houseWorks:
      if (grants.hasPermission(PermissionKey.savedLocationRead)) {
        final data = await OfflineResolverDomains.resolve(store, '/house-works/summary', {});
        if (data is Map) lines.add('Домов с перечнем работ: ${data['houses']}');
      }
    case _GisSectionTab.meters:
      if (grants.hasPermission(PermissionKey.meterRead)) {
        final stats = await OfflineResolverDomains.resolve(store, '/meters/stats', {});
        if (stats is Map) lines.add('Приборов учёта: ${stats['total']}, требуют действий в ГИС: ${stats['gis_needs_action']}');
      }
  }
  return lines.join('\n');
});

class _GisScreenState extends ConsumerState<GisScreen> {
  String? _busyKind;
  DateTime? _pdPeriod;
  DateTime? _pdPeriodFrom;
  DateTime? _pdPeriodTo;
  int? _componentSession;
  _GisSectionTab _activeTab = _GisSectionTab.housesAndAccounts;
  int _templatesRefreshToken = 0;

  static const _mime =
      'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';

  static String _mimeFor(String fileName) =>
      fileName.toLowerCase().endsWith('.zip') ? 'application/zip' : _mime;

  bool get _busy => _busyKind != null;

  GisPdSelection get _selection => (
    dates: (period: _pdPeriod, from: _pdPeriodFrom, to: _pdPeriodTo),
    confirmedSession: _componentSession,
  );

  bool get _componentTotalsConfirmed =>
      _componentSession == TenantService.sessionGeneration;

  void _refreshPreflight() {
    ref.invalidate(gisPreflightProvider(_selection));
    if (mounted) setState(() => _templatesRefreshToken++);
  }

  Future<void> _openRequisites() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(builder: (_) => const OrgRequisitesScreen()),
    );
    if (mounted) _refreshPreflight();
  }

  // ─────────────────────────── экспорт ───────────────────────────

  Future<void> _export(String kind, String title) async {
    setState(() => _busyKind = 'export_$kind');
    try {
      final service = ref.read(gisServiceProvider);
      final GisExportResult result;
      var markedAnswers = false;
      switch (kind) {
        case 'mkd':
          result = await service.exportHouses();
          break;
        case 'ls':
          result = await service.exportAccounts();
          break;
        case 'pd':
          result = await service.exportPaymentDocuments(
            components: ref.read(gisPdComponentsProvider),
            period: _pdPeriod,
            periodFrom: _pdPeriodFrom,
            periodTo: _pdPeriodTo,
            pdFilters: gisPdFilters(_componentTotalsConfirmed),
          );
          break;
        case 'payments':
          // Период необязателен: организация может разместить плату за
          // месяц или за всё, что накопилось.
          final payRange = await _pickPaymentsRange();
          if (payRange == null) {
            if (mounted) setState(() => _busyKind = null);
            return;
          }
          result = await service.exportPayments(
            from: payRange.from, to: payRange.to,
          );
          break;
        case 'kvit':
          // Квитирование требует выгрузку извещений: без неё портал не
          // опознает платёж и вернёт файл с FMT001308 на всех строках.
          final kvitOptions = await _pickAcknowledgmentOptions();
          if (kvitOptions == null) {
            if (mounted) setState(() => _busyKind = null);
            return;
          }
          result = await service.exportAcknowledgments(
            from: kvitOptions.from,
            to: kvitOptions.to,
            noticesUpload: kvitOptions.noticesFile,
          );
          break;
        case 'appeals':
          // Период обязателен: оператор выгружает ответы «с какого по
          // какой месяц», как и просит портал.
          final appealSync = GisAppealSync(ref);
          final range = await pickGisAppealsExportRange(context);
          if (range == null || !appealSync.allowed(PermissionKey.dataExport)) {
            return;
          }
          markedAnswers = range.markSent;
          result = await service.exportAnswers(
            from: range.from,
            to: range.to,
            onlyUnsent: range.onlyUnsent,
            markSent: range.markSent,
          );
          if (!appealSync.allowed(PermissionKey.dataExport)) return;
          appealSync.afterExport(result, marked: range.markSent);
          break;
        case 'works':
          result = await service.exportWorks();
          break;
        case 'work_plans':
          result = await service.exportWorkPlans();
          break;
        case 'work_reports':
          result = await service.exportWorkReports();
          break;
        default:
          return;
      }

      final saved = await FileExportHelper.exportBytes(
        bytes: result.bytes,
        fileName: result.fileName,
        mimeType: _mimeFor(result.fileName),
        subject: title,
      );
      if (!mounted) return;
      if (FileExportHelper.exportCancelled(saved)) {
        _toast(gisAnswersCancelled(markedAnswers));
        return;
      }
      await _showExportResult(kind, title, result);
    } catch (e) {
      if (mounted && e is DioException && e.response?.statusCode == 422) {
        _refreshPreflight();
      }
      _toast(_errorText(e), isError: true);
    } finally {
      if (mounted) setState(() => _busyKind = null);
    }
  }

  /// Показывает, что попало в файл и чего не хватило.
  ///
  /// Раньше шаблон выгружался молча, и пустой файл выглядел как
  /// неработающая выгрузка. На деле запись без ключевого идентификатора
  /// (ФИАС у дома, идентификатор ЖКУ у лицевого счёта) портал не примет,
  /// и её нужно сначала дозаполнить.
  Future<void> _showExportResult(String kind, String title, GisExportResult r) async {
    final archiveHint = gisArchiveHint(kind);
    if (!r.hasIssues) {
      final total = r.hasStats ? 'Записей в выгрузке ${r.exported}. ' : '';
      final next = r.isArchive
          ? archiveHint
          : 'Загрузите файл в личном кабинете ГИС ЖКХ.';
      _toast('$total$next');
      return;
    }

    await showDialog<void>(
      context: context,
      builder: (ctx) {
        final cs = Theme.of(ctx).colorScheme;
        return Dialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                IosSheetHeader(
                  title: title,
                  subtitle: 'Итог формирования шаблона ГИС ЖКХ',
                  icon: Icons.fact_check_rounded,
                  iconColor: AppTheme.accent(ctx),
                  showHandle: false,
                  onClose: () => Navigator.pop(ctx),
                ),
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (r.exportNotice != null) ...[
                          Text(r.exportNotice!),
                          const SizedBox(height: 10),
                        ] else if (r.isArchive) ...[
                          Text(archiveHint),
                          const SizedBox(height: 10),
                        ],
                        if (r.notInWork > 0) ...[
                          IosGlassCard(
                            tintColor: AppTheme.orange(ctx),
                            padding: const EdgeInsets.all(12),
                            margin: const EdgeInsets.only(bottom: 12),
                            child: Text(
                              'Не включено обращений: ${r.notInWork} — они не в '
                              'статусе «В работе», и портал ответ по ним не примет. '
                              'Возьмите их в работу в личном кабинете ГИС ЖКХ, '
                              'заново загрузите выгрузку обращений и повторите.',
                              style: const TextStyle(fontSize: 12.5, height: 1.35),
                            ),
                          ),
                        ],
                        IosGlassCard(
                          padding: const EdgeInsets.all(14),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  const Text('Выгружено записей',
                                      style: TextStyle(fontSize: 13.5)),
                                  Text(r.exportCountKnown ? '${r.exported}' : '—',
                                      style: const TextStyle(
                                          fontWeight: FontWeight.w700, fontSize: 15)),
                                ],
                              ),
                              const SizedBox(height: 6),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  const Text('Пропущено',
                                      style: TextStyle(fontSize: 13.5)),
                                  Text('${r.skipped}',
                                      style: TextStyle(
                                          fontWeight: FontWeight.w700,
                                          fontSize: 15,
                                          color: AppTheme.orange(ctx))),
                                ],
                              ),
                              if (r.problems > 0) ...[
                                const SizedBox(height: 6),
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    const Text('В файле проблем',
                                        style: TextStyle(fontSize: 13.5)),
                                    Text('${r.problems}',
                                        style: TextStyle(
                                            fontWeight: FontWeight.w700,
                                            fontSize: 15,
                                            color: AppTheme.red(ctx))),
                                  ],
                                ),
                              ],
                            ],
                          ),
                        ),
                        if (r.problems > 0) ...[
                          const SizedBox(height: 10),
                          Text(
                            'Проверьте список проблем и исправьте данные перед повторной выгрузкой.',
                            style: TextStyle(
                                fontSize: 12,
                                height: 1.35,
                                color: cs.onSurface.withAlpha(170)),
                          ),
                        ],
                        if (r.warnings.isNotEmpty || r.warningsHidden > 0) ...[
                          const SizedBox(height: 12),
                          IosGlassCard(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                ...r.warnings.map((w) => Padding(
                                      padding: const EdgeInsets.only(bottom: 5),
                                      child: Text('• $w',
                                          style: const TextStyle(
                                              fontSize: 12, height: 1.35)),
                                    )),
                                if (r.warningsHidden > 0)
                                  Text(
                                    'Ещё предупреждений за пределами сводки — ${r.warningsHidden}',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontStyle: FontStyle.italic,
                                      color: cs.onSurface.withAlpha(140),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                        const SizedBox(height: 16),
                        Wrap(
                          alignment: WrapAlignment.end,
                          spacing: 8,
                          children: [
                            if (r.problems > 0) ...[
                              OutlinedButton.icon(
                                onPressed: () {
                                  Navigator.pop(ctx);
                                  _downloadPdProblems();
                                },
                                icon: Icon(Icons.warning_amber_rounded,
                                    size: 17, color: AppTheme.red(ctx)),
                                label: const Text('Скачать файл проблем'),
                              ),
                            ],
                            FilledButton(
                              onPressed: () => Navigator.pop(ctx),
                              child: const Text('Понятно'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Файл «Проблемные платежные документы» за выбранный период.
  Future<void> _downloadPdProblems() async {
    setState(() => _busyKind = 'export_pd_problems');
    try {
      final result = await ref
          .read(gisServiceProvider)
          .exportPaymentDocumentsProblems(
            components: ref.read(gisPdComponentsProvider),
            period: _pdPeriod,
            periodFrom: _pdPeriodFrom,
            periodTo: _pdPeriodTo,
            pdFilters: gisPdFilters(_componentTotalsConfirmed),
          );
      await FileExportHelper.exportBytes(
        bytes: result.bytes,
        fileName: result.fileName,
        mimeType: _mimeFor(result.fileName),
        subject: 'Проблемные платежные документы',
      );
    } catch (e) {
      _toast(_errorText(e), isError: true);
    } finally {
      if (mounted) setState(() => _busyKind = null);
    }
  }

  Future<void> _downloadBlank(String kind, String title) async {
    setState(() => _busyKind = 'blank_$kind');
    try {
      final result = await ref.read(gisServiceProvider).downloadBlank(kind);
      final saved = await FileExportHelper.exportBytes(
        bytes: result.bytes,
        fileName: result.fileName,
        mimeType: _mimeFor(result.fileName),
        subject: title,
      );
      if (!FileExportHelper.exportCancelled(saved)) {
        _toast('Пустой шаблон готов');
      }
    } catch (e) {
      _toast(_errorText(e), isError: true);
    } finally {
      if (mounted) setState(() => _busyKind = null);
    }
  }

  String _dmy(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}.'
      '${d.month.toString().padLeft(2, '0')}.${d.year}';

  /// Пояснение под заголовком карточки шаблона.
  String? _templateHint(String kind) {
    switch (kind) {
      case 'mkd':
        return 'Выгружает дома, подъезды, квартиры и комнаты вашей организации.';
      case 'ls':
        return 'Выгружает лицевые счета жильцов и привязывает их к помещениям.';
      case 'pd':
        return 'Начисления за выбранный период. Проверьте состав ЛС и статус ПД на портале после обработки.';
      case 'payments':
        return 'Размещает в ГИС ЖКХ оплаты, принятые вами (касса и ведомости), чтобы портал создал извещения и присвоил каждому платежу 32-значный номер.';
      case 'kvit':
        return 'Связывает (сквитирует) размещённые оплаты с начислениями в платёжных документах.';
      case 'appeals':
        return 'Загрузите входящие обращения (.xlsx или .zip без распаковки) и выгрузите ответы. Создавать и перенаправлять обращения можно в личном кабинете ГИС ЖКХ.';
      default:
        return null;
    }
  }

  String? _templateStepBadge(String kind) {
    switch (kind) {
      case 'mkd':
        return 'Шаг 1';
      case 'ls':
        return 'Шаг 2';
      case 'pd':
        return 'Шаг 1–2';
      case 'payments':
        return 'Перед шагом 3';
      case 'kvit':
        return 'Шаг 4 из 4';
      case 'appeals':
        return 'Шаг 2 из 2';
      default:
        return null;
    }
  }

  /// Куда размещать выгруженный файл на сайте my.dom.gosuslugi.ru.
  String? _templateExportWhereOnPortal(String kind) {
    switch (kind) {
      case 'mkd':
        return 'На сайте ГИС ЖКХ: «Объекты управления» → «Объекты жилищного фонда» → кнопка «Загрузить данные» внизу списка.';
      case 'ls':
        return 'На сайте ГИС ЖКХ: «Объекты управления» → «Лицевые счета» → кнопка «Загрузить данные».';
      case 'pd':
        return '«Оплата ЖКУ» → «Платежные документы» → «Загрузить данные». Для ПД в статусе «Проект» проверьте суммы и нажмите «Разместить информацию о начислениях».';
      case 'payments':
        return 'На сайте ГИС ЖКХ: «Оплата ЖКУ» → «Реестр извещений о принятии к исполнению распоряжений» (или «Информации о внесении платы») → кнопка «Загрузить информацию».';
      case 'kvit':
        return 'На сайте ГИС ЖКХ: «Оплата ЖКУ» → «Квитирование» → кнопка «Загрузить информацию».';
      case 'appeals':
        return 'На сайте ГИС ЖКХ: «Обращения» → «Реестр обращений» → убедитесь, что обращение в статусе «В работе» → загрузите файл ответов.';
      default:
        return null;
    }
  }

  /// Какой файл с сайта ГИС ЖКХ нужно прикреплять по кнопке «Загрузить».
  String? _templateImportWhatFromPortal(String kind) {
    switch (kind) {
      case 'mkd':
        return 'С сайта ГИС ЖКХ: заполненный шаблон МКД или файл результата обработки из «Реестра статусов обработки файлов».';
      case 'ls':
        return 'С сайта ГИС ЖКХ: шаблон лицевых счетов или файл с присвоенными ЕЛС и идентификаторами ЖКУ.';
      case 'pd':
        return 'С сайта ГИС ЖКХ: «Оплата ЖКУ» → «Платежные документы» → «Выгрузить информацию» (переносит 18-значные идентификаторы ПД от портала в приложение).';
      case 'kvit':
        return 'С сайта ГИС ЖКХ: файл результата обработки квитирования (`Квитирование ..._Результат.xlsx`) для сверки статусов.';
      case 'appeals':
        return 'С сайта ГИС ЖКХ: «Обращения» → «Реестр обращений» → «Выгрузить информацию» (файл .xlsx или архив .zip).';
      default:
        return null;
    }
  }

  /// Период для «Информации о внесении платы»: месяц или всё сразу.
  Future<_PeriodRange?> _pickPaymentsRange() async {
    return _pickMonthOrAll(
      title: 'Информация о внесении платы',
      explanation:
          'Этим файлом вы размещаете в ГИС ЖКХ собственные оплаты — '
          'кассовые и загруженные дампом. Портал создаст по ним '
          'извещения о принятии к исполнению распоряжений, без которых '
          'квитирование невозможно.',
      actionLabel: 'Выгрузить',
    );
  }

  /// Период и ОБЯЗАТЕЛЬНЫЙ файл извещений для квитирования.
  ///
  /// Портал опознаёт оплату только по извещению о принятии к исполнению
  /// распоряжения либо по номеру платежа, присвоенному при размещении
  /// платы. Номер, который присваивает касса, в ГИС не существует —
  /// поэтому файл выгрузки обязателен, иначе смысла в выгрузке нет.
  Future<_AcknowledgmentOptions?> _pickAcknowledgmentOptions() async {
    final now = DateTime.now();
    DateTime? from;
    DateTime? to;
    UploadFile? noticesFile;
    String? noticesName;

    return showDialog<_AcknowledgmentOptions>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) {
          final green = AppTheme.green(ctx);
          final red = AppTheme.red(ctx);
          return Dialog(
            insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 500),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IosSheetHeader(
                    title: 'Выгрузка квитирования',
                    subtitle: 'Шаг 4 из 4 — связка оплат с начислениями',
                    icon: Icons.fact_check_rounded,
                    iconColor: green,
                    showHandle: false,
                    onClose: () => Navigator.pop(ctx),
                  ),
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          IosGlassCard(
                            tintColor: green,
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'Пошаговая инструкция (my.dom.gosuslugi.ru):\n'
                                  '1. Выгрузить ПД и загрузить их на портал («2. Начисления (ПД)» → «Выгрузить» → на сайте «Оплата ЖКУ» → «Платежные документы» → «Загрузить данные»).\n'
                                  '2. Проверить ПД. Для проектов нажать «Разместить информацию о начислениях». После размещения загрузить свежую выгрузку ПД с портала в приложение.\n'
                                  '3. Выгрузить из портала «Извещения о принятии к исполнению распоряжений» (если оплаты были в кассе — сначала разместите «Информацию о внесении платы» и дождитесь статуса «Обработан», затем «Выгрузить информацию» → «без оферты»).\n'
                                  '4. Выгрузить квитирование, приложив эти извещения ниже, и загрузить файл на портал («Оплата ЖКУ» → «Квитирование» → «Загрузить данные»).',
                                  style: TextStyle(fontSize: 12.2, height: 1.38),
                                ),
                                const SizedBox(height: 8),
                                Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.all(8),
                                  decoration: BoxDecoration(
                                    color: red.withAlpha(24),
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(color: red.withAlpha(90)),
                                  ),
                                  child: Row(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Icon(Icons.warning_amber_rounded,
                                          size: 16, color: red),
                                      const SizedBox(width: 6),
                                      const Expanded(
                                        child: Text(
                                          gisKvitStep2Warning,
                                          style: TextStyle(
                                            fontSize: 12,
                                            height: 1.35,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 14),
                          IosGlassCard(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text('Период оплат (выберите месяц, диапазон «От и До» или всё время)',
                                    style: TextStyle(
                                        fontWeight: FontWeight.w600, fontSize: 13)),
                                const SizedBox(height: 6),
                                Text(
                                  from == null && to == null
                                      ? 'За всё время'
                                      : '${from == null ? '…' : _dmy(from!)} — '
                                        '${to == null ? '…' : _dmy(to!)}',
                                  style: const TextStyle(
                                      fontWeight: FontWeight.bold, fontSize: 14),
                                ),
                                const SizedBox(height: 8),
                                Row(
                                  children: [
                                    Expanded(
                                      child: OutlinedButton.icon(
                                        icon: const Icon(Icons.calendar_today_rounded, size: 16),
                                        label: Text(
                                          from == null ? 'От: с начала' : 'От: ${_dmy(from!)}',
                                          style: const TextStyle(fontSize: 12.5),
                                        ),
                                        onPressed: () async {
                                          final picked = await showDatePicker(
                                            context: ctx,
                                            initialDate: from ?? DateTime(now.year, now.month, 1),
                                            firstDate: DateTime(2020),
                                            lastDate: DateTime(now.year + 2, 12, 31),
                                            helpText: 'Начало периода (От)',
                                          );
                                          if (picked != null && ctx.mounted) {
                                            setDialog(() {
                                              from = DateTime(picked.year, picked.month, picked.day);
                                              if (to != null && to!.isBefore(from!)) {
                                                to = DateTime(picked.year, picked.month + 1, 0);
                                              }
                                            });
                                          }
                                        },
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: OutlinedButton.icon(
                                        icon: const Icon(Icons.event_available_rounded, size: 16),
                                        label: Text(
                                          to == null ? 'До: по сегодня' : 'До: ${_dmy(to!)}',
                                          style: const TextStyle(fontSize: 12.5),
                                        ),
                                        onPressed: () async {
                                          final picked = await showDatePicker(
                                            context: ctx,
                                            initialDate: to ?? DateTime(now.year, now.month + 1, 0),
                                            firstDate: DateTime(2020),
                                            lastDate: DateTime(now.year + 2, 12, 31),
                                            helpText: 'Конец периода (До)',
                                          );
                                          if (picked != null && ctx.mounted) {
                                            setDialog(() {
                                              to = DateTime(picked.year, picked.month, picked.day);
                                              if (from != null && from!.isAfter(to!)) {
                                                from = DateTime(picked.year, picked.month, 1);
                                              }
                                            });
                                          }
                                        },
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                Wrap(
                                  spacing: 8,
                                  children: [
                                    TextButton.icon(
                                      icon: const Icon(Icons.event, size: 18),
                                      label: const Text('Выбрать 1 месяц'),
                                      onPressed: () async {
                                        final picked = await showMonthYearPickerDialog(
                                          context: ctx,
                                          initialDate: from ?? DateTime(now.year, now.month),
                                          firstYear: 2020,
                                          lastYear: now.year + 2,
                                          title: 'Месяц оплат',
                                        );
                                        if (picked != null && ctx.mounted) {
                                          setDialog(() {
                                            from = DateTime(picked.year, picked.month, 1);
                                            to = DateTime(picked.year, picked.month + 1, 0);
                                          });
                                        }
                                      },
                                    ),
                                    if (from != null || to != null)
                                      TextButton(
                                        onPressed: () => setDialog(() {
                                          from = null;
                                          to = null;
                                        }),
                                        child: const Text('Сбросить (За всё время)'),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 12),
                          IosGlassCard(
                            tintColor: noticesName == null ? red : green,
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text('Файл извещений с сайта ГИС ЖКХ *',
                                    style: TextStyle(
                                        fontWeight: FontWeight.w600, fontSize: 13)),
                                const SizedBox(height: 6),
                                Row(
                                  children: [
                                    Icon(
                                      noticesName == null
                                          ? Icons.warning_amber_rounded
                                          : Icons.check_circle_rounded,
                                      size: 17,
                                      color: noticesName == null ? red : green,
                                    ),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        noticesName ??
                                            'Файл не выбран — без него портал не опознает 32-значные номера платежей',
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          color: noticesName == null ? red : null,
                                          fontWeight: noticesName == null
                                              ? FontWeight.w600
                                              : FontWeight.w500,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 10),
                                SizedBox(
                                  width: double.infinity,
                                  child: OutlinedButton.icon(
                                    icon: const Icon(Icons.attach_file, size: 18),
                                    label: Text(noticesName == null
                                        ? 'Выбрать файл извещений (.xlsx / .zip)'
                                        : 'Выбрать другой файл'),
                                    onPressed: () async {
                                      final picked = await FilePicker.pickFiles(
                                        type: FileType.custom,
                                        allowedExtensions: gisImportAllowedExtensions,
                                        dialogTitle:
                                            'Выберите выгрузку извещений (.xlsx или .zip)',
                                        withData: kIsWeb,
                                      );
                                      final pf = picked?.files.single;
                                      final upload = pf != null
                                          ? UploadFile.fromPlatformFile(pf)
                                          : null;
                                      if (upload != null && ctx.mounted) {
                                        setDialog(() {
                                          noticesFile = upload;
                                          noticesName = upload.name;
                                        });
                                      }
                                    },
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 16),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              TextButton(
                                onPressed: () => Navigator.pop(ctx),
                                child: const Text('Отмена'),
                              ),
                              const SizedBox(width: 8),
                              FilledButton.icon(
                                onPressed: noticesFile == null
                                    ? null
                                    : () => Navigator.pop(
                                          ctx,
                                          _AcknowledgmentOptions(
                                            from: from,
                                            to: to,
                                            noticesFile: noticesFile!,
                                          ),
                                        ),
                                icon: const Icon(Icons.download_rounded, size: 18),
                                label: const Text('Выгрузить'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  /// Общий диалог «месяц или всё время» для выгрузок без своих правил.
  Future<_PeriodRange?> _pickMonthOrAll({
    required String title,
    required String explanation,
    required String actionLabel,
  }) async {
    final now = DateTime.now();
    DateTime? from;
    DateTime? to;

    return showDialog<_PeriodRange>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) {
          final accent = AppTheme.accent(ctx);
          return Dialog(
            insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IosSheetHeader(
                    title: title,
                    subtitle: 'Перед шагом 3 — размещение кассовых оплат в ГИС ЖКХ',
                    icon: Icons.payments_rounded,
                    iconColor: accent,
                    showHandle: false,
                    onClose: () => Navigator.pop(ctx),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        IosGlassCard(
                          tintColor: accent,
                          padding: const EdgeInsets.all(12),
                          child: Text(
                            explanation,
                            style: const TextStyle(fontSize: 12.5, height: 1.4),
                          ),
                        ),
                        const SizedBox(height: 12),
                        IosGlassCard(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('Период оплат (выберите месяц, диапазон «От и До» или всё время)',
                                  style: TextStyle(
                                      fontWeight: FontWeight.w600, fontSize: 13)),
                              const SizedBox(height: 6),
                              Text(
                                from == null && to == null
                                    ? 'За всё время'
                                    : '${from == null ? '…' : _dmy(from!)} — ${to == null ? '…' : _dmy(to!)}',
                                style: const TextStyle(
                                    fontWeight: FontWeight.bold, fontSize: 14),
                              ),
                              const SizedBox(height: 8),
                              Row(
                                children: [
                                  Expanded(
                                    child: OutlinedButton.icon(
                                      icon: const Icon(Icons.calendar_today_rounded, size: 16),
                                      label: Text(
                                        from == null ? 'От: с начала' : 'От: ${_dmy(from!)}',
                                        style: const TextStyle(fontSize: 12.5),
                                      ),
                                      onPressed: () async {
                                        final picked = await showDatePicker(
                                          context: ctx,
                                          initialDate: from ?? DateTime(now.year, now.month, 1),
                                          firstDate: DateTime(2020),
                                          lastDate: DateTime(now.year + 2, 12, 31),
                                          helpText: 'Начало периода (От)',
                                        );
                                        if (picked != null && ctx.mounted) {
                                          setDialog(() {
                                            from = DateTime(picked.year, picked.month, picked.day);
                                            if (to != null && to!.isBefore(from!)) {
                                              to = DateTime(picked.year, picked.month + 1, 0);
                                            }
                                          });
                                        }
                                      },
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: OutlinedButton.icon(
                                      icon: const Icon(Icons.event_available_rounded, size: 16),
                                      label: Text(
                                        to == null ? 'До: по сегодня' : 'До: ${_dmy(to!)}',
                                        style: const TextStyle(fontSize: 12.5),
                                      ),
                                      onPressed: () async {
                                        final picked = await showDatePicker(
                                          context: ctx,
                                          initialDate: to ?? DateTime(now.year, now.month + 1, 0),
                                          firstDate: DateTime(2020),
                                          lastDate: DateTime(now.year + 2, 12, 31),
                                          helpText: 'Конец периода (До)',
                                        );
                                        if (picked != null && ctx.mounted) {
                                          setDialog(() {
                                            to = DateTime(picked.year, picked.month, picked.day);
                                            if (from != null && from!.isAfter(to!)) {
                                              from = DateTime(picked.year, picked.month, 1);
                                            }
                                          });
                                        }
                                      },
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 4),
                              Wrap(
                                spacing: 8,
                                children: [
                                  TextButton.icon(
                                    icon: const Icon(Icons.event, size: 18),
                                    label: const Text('Выбрать 1 месяц'),
                                    onPressed: () async {
                                      final picked = await showMonthYearPickerDialog(
                                        context: ctx,
                                        initialDate: from ?? DateTime(now.year, now.month),
                                        firstYear: 2020,
                                        lastYear: now.year + 2,
                                        title: 'Месяц оплат',
                                      );
                                      if (picked != null && ctx.mounted) {
                                        setDialog(() {
                                          from = DateTime(picked.year, picked.month, 1);
                                          to = DateTime(picked.year, picked.month + 1, 0);
                                        });
                                      }
                                    },
                                  ),
                                  if (from != null || to != null)
                                    TextButton(
                                      onPressed: () => setDialog(() {
                                        from = null;
                                        to = null;
                                      }),
                                      child: const Text('Сбросить (За всё время)'),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            TextButton(
                              onPressed: () => Navigator.pop(ctx),
                              child: const Text('Отмена'),
                            ),
                            const SizedBox(width: 8),
                            FilledButton.icon(
                              onPressed: () => Navigator.pop(
                                  ctx, _PeriodRange(from: from, to: to)),
                              icon: const Icon(Icons.download_rounded, size: 18),
                              label: Text(actionLabel),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _pickPeriod() async {
    final now = DateTime.now();
    final picked = await showMonthYearPickerDialog(
      context: context,
      initialDate: _pdPeriod ?? _pdPeriodFrom ?? DateTime(now.year, now.month),
      firstYear: 2020,
      lastYear: now.year + 2,
      title: 'Расчётный период ПД (1 месяц)',
    );
    if (picked != null && mounted) {
      setState(() {
        _pdPeriod = DateTime(picked.year, picked.month);
        _pdPeriodFrom = null;
        _pdPeriodTo = null;
      });
    }
  }

  Future<void> _pickPdPeriodFrom() async {
    final now = DateTime.now();
    final picked = await showMonthYearPickerDialog(
      context: context,
      initialDate: _pdPeriodFrom ?? _pdPeriod ?? DateTime(now.year, now.month),
      firstYear: 2020,
      lastYear: now.year + 2,
      title: 'Начальный месяц ПД (От)',
    );
    if (picked != null && mounted) {
      setState(() {
        _pdPeriod = null;
        _pdPeriodFrom = DateTime(picked.year, picked.month);
        if (_pdPeriodTo != null && _pdPeriodTo!.isBefore(_pdPeriodFrom!)) {
          _pdPeriodTo = _pdPeriodFrom;
        }
      });
    }
  }

  Future<void> _pickPdPeriodTo() async {
    final now = DateTime.now();
    final picked = await showMonthYearPickerDialog(
      context: context,
      initialDate: _pdPeriodTo ?? _pdPeriodFrom ?? _pdPeriod ?? DateTime(now.year, now.month),
      firstYear: 2020,
      lastYear: now.year + 2,
      title: 'Конечный месяц ПД (До)',
    );
    if (picked != null && mounted) {
      setState(() {
        _pdPeriod = null;
        _pdPeriodTo = DateTime(picked.year, picked.month);
        if (_pdPeriodFrom != null && _pdPeriodFrom!.isAfter(_pdPeriodTo!)) {
          _pdPeriodFrom = _pdPeriodTo;
        }
      });
    }
  }

  void _toast(String text, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(text),
        backgroundColor:
            isError ? AppTheme.red(context) : AppTheme.green(context),
        duration: const Duration(seconds: 4),
      ),
    );
  }

  bool _queued(Map<String,dynamic> data, {bool preview = false}) {
    if (data['offline_queued'] != true) return false;
    _toast(preview
        ? 'Файлы сохранены для проверки после подключения. Импорт пока не выполнен.'
        : 'Шаблоны сохранены в очереди. Привязка к домам выполнится после подключения.');
    return true;
  }

  Widget _offlineOverview(PermissionSnapshot perms) {
    final summary = ref.watch(_gisOfflineSummary(_activeTab));
    final buttons = <Widget>[];
    void link(String permission, String label, Widget screen) {
      if (!perms.hasPermission(permission)) return;
      buttons.add(TextButton(
        child: Text(label),
        onPressed: () async {
          await Navigator.of(context).push(MaterialPageRoute(builder: (_) => screen));
          if (mounted) ref.invalidate(_gisOfflineSummary(_activeTab));
        },
      ));
    }
    switch (_activeTab) {
      case _GisSectionTab.housesAndAccounts:
        link(PermissionKey.savedLocationRead, 'Адресная база', const AddressBookScreen());
        link(PermissionKey.accountRead, 'Открыть лицевые счета', const AccountsListScreen());
      case _GisSectionTab.billingPd:
        link(PermissionKey.accountRead, 'Открыть платёжные документы', const PaymentDocumentsScreen());
        link(PermissionKey.accountRead, 'Реквизиты', const OrgRequisitesScreen());
      case _GisSectionTab.paymentsAndKvit:
        link(PermissionKey.accountRead, 'Реестр оплат', const PaymentsRegisterScreen());
      case _GisSectionTab.appeals:
        link(PermissionKey.incidentRead, 'Открыть обращения', const IncidentListScreen());
      case _GisSectionTab.houseWorks:
        link(PermissionKey.savedLocationRead, 'Перейти к домам', const AddressBookScreen());
      case _GisSectionTab.meters:
        link(PermissionKey.meterRead, 'Открыть очередь ГИС', const MetersScreen(initialTab: 3));
    }
    return IosGlassCard(
      key: ValueKey('gis_offline_${_activeTab.name}'),
      padding: const EdgeInsets.all(14),
      margin: const EdgeInsets.only(bottom: 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Сохранено на устройстве', style: TextStyle(fontWeight: FontWeight.w600)),
        if (summary.asData?.value.isNotEmpty == true) Text(summary.requireValue),
        const Text('Проверка и выгрузка на портал доступны после подключения.'),
        if (buttons.isNotEmpty) Wrap(spacing: 8, children: buttons),
      ]),
    );
  }

  String _errorText(Object e) => gisErrorText(e);

  // ─────────────────────────── интерфейс ───────────────────────────

  @override
  Widget build(BuildContext context) {
    final templates = ref.watch(gisTemplatesProvider);
    final session = ref.watch(tenantSessionProvider);
    final perms = ref.watch(permissionStateProvider);
    final offline = ref.watch(isOfflineProvider);
    final canExport = !offline && perms.hasPermission(PermissionKey.dataExport);
    final canImport = perms.hasPermission(PermissionKey.dataImport);
    final financialTab = _activeTab == _GisSectionTab.paymentsAndKvit;
    final check = canExport && (financialTab ||
            _activeTab == _GisSectionTab.housesAndAccounts ||
            _activeTab == _GisSectionTab.billingPd)
        ? ref.watch(gisPreflightProvider(_selection))
        : null;
    final blocked = check?.asData?.value.valid == false;

    return Scaffold(
      appBar: AppBar(
        title: const Text('ГИС ЖКХ'),
        titleSpacing: MediaQuery.sizeOf(context).width < 400 ? 4 : null,
        actions: [
          if (_activeTab == _GisSectionTab.billingPd || financialTab)
            const AccountantHelpButton(AccountantTopic.gis),
          // Справочник исполнителей: от кого уходят ответы на обращения.
          if (perms.hasPermission(PermissionKey.incidentRead))
          IosCircleIconButton(
            icon: Icons.people_outline_rounded,
            tooltip: 'Исполнители ГИС ЖКХ',
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(
                  builder: (_) => const GisExecutorsScreen()),
            ),
          ),
          const SizedBox(width: 6),
          IosCircleIconButton(
            icon: Icons.refresh_rounded,
            tooltip: 'Обновить',
            onPressed: _busy ? null : () {
              ref.invalidate(gisTemplatesProvider);
              ref.invalidate(_gisOfflineSummary(_activeTab));
              _refreshPreflight();
            },
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: templates.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => IosEmptyState(
          icon: Icons.cloud_off_rounded,
          iconColor: AppTheme.red(context),
          title: 'Не удалось загрузить шаблоны',
          subtitle: _errorText(e),
          action: FilledButton.icon(
            onPressed: () => ref.invalidate(gisTemplatesProvider),
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('Повторить'),
          ),
        ),
        data: (list) {
          final byKind = <String, GisTemplateInfo>{
            for (final t in list) t.kind: t,
          };
          return Center(
            child: IosAdaptiveBody(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                children: [
                  _intro(),
                  const SizedBox(height: 14),
                  _buildSectionTabBar(),
                  const SizedBox(height: 14),
                  if (offline) _offlineOverview(perms),
                  if (check != null && (!financialTab || blocked))
                    GisPreflightCard(
                      selection: _selection.dates,
                      componentTotalsConfirmed: _componentSession == session,
                      onComponentTotalsChanged: (v) => setState(() {
                        _componentSession = v ? session : null;
                      }),
                      check: check,
                      busy: _busy,
                      requisitesOnly: financialTab,
                      onRefresh: _refreshPreflight,
                      onRequisites: perms.hasPermission(PermissionKey.accountRead)
                          ? _openRequisites
                          : null,
                      onProblems: _downloadPdProblems,
                      onPickMonth: _pickPeriod,
                    ),
                  ..._buildActiveSectionContent(
                    byKind: byKind,
                    canExport: canExport,
                    canImport: canImport,
                    blocked: blocked,
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  /// Сводка заполненности перечней работ по домам (GET /house-works/summary).
  Future<void> _showWorksSummary() async {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTheme.sheetCornerRadius),
        ),
      ),
      builder: (ctx) => SizedBox(
        height: MediaQuery.of(ctx).size.height * 0.72,
        child: FutureBuilder<Response>(
          future: ref.read(dioProvider).get('/house-works/summary'),
          builder: (ctx, snap) {
            return Column(
              children: [
                const IosSheetHeader(
                  title: 'Сводка перечней работ по домам',
                  icon: Icons.checklist_rounded,
                  iconColor: Colors.deepPurple,
                ),
                Expanded(
                  child: snap.connectionState == ConnectionState.waiting
                      ? const Center(child: CircularProgressIndicator())
                      : snap.hasError
                          ? IosEmptyState(
                              icon: Icons.error_outline_rounded,
                              iconColor: AppTheme.red(ctx),
                              title: 'Ошибка загрузки',
                              subtitle: _errorText(snap.error!),
                            )
                          : Builder(builder: (_) {
                              final data = snap.data?.data as Map<String, dynamic>? ?? {};
                              final items = (data['items'] as List? ?? [])
                                  .cast<Map<String, dynamic>>();
                              if (items.isEmpty) {
                                return const IosEmptyState(
                                  icon: Icons.checklist_rounded,
                                  iconColor: Colors.deepPurple,
                                  title: 'Перечни работ не заполнены',
                                  subtitle: 'Перечни работ пока не заполнены ни у одного дома',
                                );
                              }
                              return ListView.separated(
                                padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
                                itemCount: items.length,
                                separatorBuilder: (_, _) => const SizedBox(height: 8),
                                itemBuilder: (_, i) {
                                  final h = items[i];
                                  final hasFias = h['has_fias'] == true;
                                  final worksCount = h['works'] ?? 0;
                                  final statusColor = hasFias
                                      ? AppTheme.green(ctx)
                                      : AppTheme.orange(ctx);
                                  return IosGlassCard(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 14, vertical: 10),
                                    child: Row(
                                      children: [
                                        IosSquircleIcon(
                                          icon: hasFias
                                              ? Icons.verified_rounded
                                              : Icons.warning_amber_rounded,
                                          color: statusColor,
                                          size: 32,
                                        ),
                                        const SizedBox(width: 12),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                h['name']?.toString() ?? 'Дом #${h['location_id']}',
                                                style: const TextStyle(
                                                  fontSize: 14.5,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                              const SizedBox(height: 2),
                                              Text(
                                                hasFias ? 'ФИАС заполнен' : 'Нет GUID ФИАС',
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  color: statusColor,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        IosStatusPill(
                                          label: '$worksCount работ',
                                          color: Colors.deepPurple,
                                        ),
                                      ],
                                    ),
                                  );
                                },
                              );
                            }),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  void _openImportCenterForKind(String kind) {
    final (ImportScenario scenario, String extraKind) = switch (kind) {
      'mkd' => (ImportScenario.mkdTemplate, 'pd'),
      'ls' => (ImportScenario.gisAccountsTemplate, 'pd'),
      'pd' || 'kvit' || 'notices' || 'appeals' => (
          ImportScenario.gisExtraTemplates,
          kind,
        ),
      _ => (ImportScenario.gisPortalBundle, 'pd'),
    };
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ImportCenterScreen(
          initialScenario: scenario,
          initialGisExtraKind: extraKind,
        ),
      ),
    );
  }

  Widget _worksExportEntry({
    required bool canExport,
    required bool canImport,
    required bool hasBlank,
  }) {
    final isBusy = _busyKind == 'export_works';
    final isUploading = _busyKind == 'upload_works_templates';
    final cs = Theme.of(context).colorScheme;
    final service = ref.read(gisServiceProvider);
    return IosGlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const IosSquircleIcon(
                icon: Icons.checklist_rounded,
                color: Colors.deepPurple,
                size: 38,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Перечень работ и услуг',
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600,
                            color: cs.onSurface)),
                    const SizedBox(height: 2),
                    Text('Для каждого дома сохраняется период из шаблона портала',
                        style: TextStyle(fontSize: 12,
                            color: cs.onSurface.withAlpha(150))),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              IosCircleIconButton(
                icon: Icons.summarize_outlined,
                iconColor: Colors.deepPurple,
                tooltip: 'Сводка по домам',
                onPressed: ref.watch(permissionStateProvider).hasPermission(PermissionKey.savedLocationRead) ? _showWorksSummary : null,
              ),
              const SizedBox(width: 6),
              if (canExport)
                isBusy
                    ? const SizedBox(
                        width: 36, height: 36,
                        child: Padding(
                          padding: EdgeInsets.all(8),
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ))
                    : IosCircleIconButton(
                        icon: Icons.file_download_outlined,
                        tooltip: 'Выгрузить',
                        onPressed: _busy
                            ? null
                            : () => _export('works', 'Перечень работ и услуг'),
                      ),
            ],
          ),
          if (canExport && hasBlank)
            TextButton.icon(
              onPressed: _busy
                  ? null
                  : () => _downloadBlank('works', 'Перечень работ и услуг'),
              icon: const Icon(Icons.description_outlined, size: 18),
              label: const Text('Скачать пустой шаблон'),
            ),
          if (canImport) ...[
            const SizedBox(height: 12),
            // Кнопка загрузки пустых шаблонов с портала.
            SizedBox(
              width: double.infinity,
              child: isUploading
                  ? const Center(
                      child: Padding(
                        padding: EdgeInsets.all(8),
                        child: SizedBox(
                            width: 24, height: 24,
                            child: CircularProgressIndicator(strokeWidth: 2)),
                      ))
                  : OutlinedButton.icon(
                      onPressed: _busy ? null : _uploadWorksTemplates,
                      icon: const Icon(Icons.upload_file, size: 18),
                      label: const Text('Загрузить шаблоны с портала'),
                    ),
            ),
          ],
          // Список привязанных шаблонов перечня работ
          _GisTemplatesStatusBox(
            key: const ValueKey('gis_works_templates_box'),
            refreshToken: _templatesRefreshToken,
            loader: () => service.worksTemplatesStatus(),
            emptyLabel: 'Шаблоны перечня работ пока не загружены',
            builder: (ctx, templates) {
              final bound =
                  templates.where((t) => t['location_id'] != null).toList();
              final unbound =
                  templates.where((t) => t['location_id'] == null).toList();
              return Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Шаблонов: ${templates.length} '
                      '(привязано: ${bound.length})',
                      style: TextStyle(
                          fontSize: 12,
                          color: cs.onSurface.withAlpha(150)),
                    ),
                    if (bound.isNotEmpty)
                      for (final t in bound)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Row(
                            children: [
                              Icon(Icons.check_circle_rounded,
                                  size: 14, color: AppTheme.green(ctx)),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  '${t['house_name']}',
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ),
                              InkWell(
                                onTap: _busy
                                    ? null
                                    : () => _deleteWorksTemplate(
                                        t['house_guid'] ?? ''),
                                child: Icon(Icons.close_rounded,
                                    size: 16, color: cs.onSurfaceVariant),
                              ),
                            ],
                          ),
                        ),
                    if (unbound.isNotEmpty)
                      for (final t in unbound)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Row(
                            children: [
                              Icon(Icons.warning_amber_rounded,
                                  size: 14, color: AppTheme.orange(ctx)),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  '${t['file']} — не привязан',
                                  style: TextStyle(
                                      fontSize: 12, color: AppTheme.orange(ctx)),
                                ),
                              ),
                              TextButton(
                                onPressed: _busy
                                    ? null
                                    : () => _bindWorksTemplate(
                                        t['house_guid'] ?? '', t['file'] ?? ''),
                                child: const Text('Привязать',
                                    style: TextStyle(fontSize: 11)),
                              ),
                              InkWell(
                                onTap: _busy
                                    ? null
                                    : () => _deleteWorksTemplate(
                                        t['house_guid'] ?? ''),
                                child: Icon(Icons.close_rounded,
                                    size: 16, color: cs.onSurfaceVariant),
                              ),
                            ],
                          ),
                        ),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  Future<void> _bindWorksTemplate(String houseGuid, String fileName) async {
    final house = await _pickTemplateHouse(fileName);
    if (house == null || !mounted) return;
    setState(() => _busyKind = 'upload_works_templates');
    try {
      final service = ref.read(gisServiceProvider);
      await service.bindWorksTemplate(houseGuid, house['id'] as int);
      if (!mounted) return;
      _toast('Привязано к ${house['name']}');
      setState(() {}); // пересборка FutureBuilder
    } catch (e) {
      _toast(_errorText(e), isError: true);
    } finally {
      if (mounted) setState(() => _busyKind = null);
    }
  }

  Widget _workPlansExportEntry({required bool canExport, required bool canImport}) {
    final isBusy = _busyKind == 'export_work_plans';
    final isUploading = _busyKind == 'upload_plan_templates';
    final cs = Theme.of(context).colorScheme;
    final service = ref.read(gisServiceProvider);
    return IosGlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const IosSquircleIcon(
                icon: Icons.calendar_month_rounded,
                color: Colors.indigo,
                size: 38,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('План работ и услуг',
                        style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: cs.onSurface)),
                    const SizedBox(height: 2),
                    Text('Экспорт плана работ по домам',
                        style: TextStyle(
                            fontSize: 12,
                            color: cs.onSurface.withAlpha(150))),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (canExport)
                isBusy
                    ? const SizedBox(
                        width: 36,
                        height: 36,
                        child: Padding(
                          padding: EdgeInsets.all(8),
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ))
                    : IosCircleIconButton(
                        icon: Icons.file_download_outlined,
                        tooltip: 'Выгрузить',
                        onPressed: _busy
                            ? null
                            : () =>
                                _export('work_plans', 'План работ и услуг'),
                      ),
            ],
          ),
          if (canImport) ...[
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: isUploading
                  ? const Center(
                      child: Padding(
                        padding: EdgeInsets.all(8),
                        child: SizedBox(
                            width: 24,
                            height: 24,
                            child:
                                CircularProgressIndicator(strokeWidth: 2)),
                      ))
                  : OutlinedButton.icon(
                      onPressed: _busy ? null : _uploadPlanTemplates,
                      icon: const Icon(Icons.upload_file, size: 18),
                      label:
                          const Text('Загрузить шаблоны с портала'),
                    ),
            ),
          ],
          // Список привязанных шаблонов
          _GisTemplatesStatusBox(
            key: const ValueKey('gis_plan_templates_box'),
            refreshToken: _templatesRefreshToken,
            loader: () => service.planTemplatesStatus(),
            emptyLabel: 'Шаблоны плана работ пока не загружены',
            builder: (ctx, templates) {
              final bound =
                  templates.where((t) => t['location_id'] != null).toList();
              final unbound =
                  templates.where((t) => t['location_id'] == null).toList();
              return Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Шаблонов: ${templates.length} '
                      '(привязано: ${bound.length})',
                      style: TextStyle(
                          fontSize: 12,
                          color: cs.onSurface.withAlpha(150)),
                    ),
                    if (bound.isNotEmpty)
                      for (final t in bound)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Row(
                            children: [
                              Icon(Icons.check_circle_rounded,
                                  size: 14, color: AppTheme.green(ctx)),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  '${t['house_name']} (${t['year'] ?? ''})',
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ),
                              InkWell(
                                onTap: _busy
                                    ? null
                                    : () => _deletePlanTemplate(
                                        t['work_list_guid'] ?? ''),
                                child: Icon(Icons.close_rounded,
                                    size: 16, color: cs.onSurfaceVariant),
                              ),
                            ],
                          ),
                        ),
                    if (unbound.isNotEmpty)
                      for (final t in unbound)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Row(
                            children: [
                              Icon(Icons.warning_amber_rounded,
                                  size: 14, color: AppTheme.orange(ctx)),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  '${t['file']} — не привязан',
                                  style: TextStyle(
                                      fontSize: 12, color: AppTheme.orange(ctx)),
                                ),
                              ),
                              TextButton(
                                onPressed: _busy
                                    ? null
                                    : () => _bindPlanTemplate(
                                        t['work_list_guid'] ?? '', t['file'] ?? ''),
                                child: const Text('Привязать',
                                    style: TextStyle(fontSize: 11)),
                              ),
                              InkWell(
                                onTap: _busy
                                    ? null
                                    : () => _deletePlanTemplate(
                                        t['work_list_guid'] ?? ''),
                                child: Icon(Icons.close_rounded,
                                    size: 16, color: cs.onSurfaceVariant),
                              ),
                            ],
                          ),
                        ),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  Future<void> _bindPlanTemplate(String workListGuid, String fileName) async {
    final house = await _pickPlanTemplateHouse(fileName);
    if (house == null || !mounted) return;
    setState(() => _busyKind = 'upload_plan_templates');
    try {
      final service = ref.read(gisServiceProvider);
      await service.bindPlanTemplate(workListGuid, house['id'] as int);
      if (!mounted) return;
      _toast('Привязано к ${house['name']}');
      setState(() {});
    } catch (e) {
      _toast(_errorText(e), isError: true);
    } finally {
      if (mounted) setState(() => _busyKind = null);
    }
  }

  Future<void> _deleteWorksTemplate(String houseGuid) async {
    final confirm = await showIosConfirmDialog(
      context,
      title: 'Удалить шаблон?',
      message: 'Шаблон перечня работ будет удалён.',
      confirmLabel: 'Удалить',
      isDestructive: true,
      icon: Icons.delete_outline_rounded,
    );
    if (!confirm || !mounted) return;
    try {
      final service = ref.read(gisServiceProvider);
      await service.deleteWorksTemplate(houseGuid);
      if (!mounted) return;
      _toast('Шаблон удалён');
      setState(() => _templatesRefreshToken++);
    } catch (e) {
      _toast(_errorText(e), isError: true);
    }
  }

  Future<void> _deletePlanTemplate(String workListGuid) async {
    final confirm = await showIosConfirmDialog(
      context,
      title: 'Удалить шаблон?',
      message: 'Шаблон плана работ будет удалён.',
      confirmLabel: 'Удалить',
      isDestructive: true,
      icon: Icons.delete_outline_rounded,
    );
    if (!confirm || !mounted) return;
    try {
      final service = ref.read(gisServiceProvider);
      await service.deletePlanTemplate(workListGuid);
      if (!mounted) return;
      _toast('Шаблон удалён');
      setState(() => _templatesRefreshToken++);
    } catch (e) {
      _toast(_errorText(e), isError: true);
    }
  }

  Future<void> _uploadPlanTemplates() async {
    final result = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['xlsx', 'zip'],
      allowMultiple: true,
      dialogTitle: 'Выберите шаблоны плана (.xlsx) или архив (.zip)',
      withData: kIsWeb,
    );
    if (result == null || result.files.isEmpty) return;
    final uploads = result.files
        .map(UploadFile.fromPlatformFile)
        .whereType<UploadFile>()
        .toList();
    if (uploads.isEmpty || !mounted) return;

    setState(() => _busyKind = 'upload_plan_templates');
    try {
      final service = ref.read(gisServiceProvider);
      final data = await service.uploadPlanTemplateFiles(uploads);
      if (_queued(data)) return;
      final total = data['total'] as int? ?? 0;
      final parsed = (data['parsed'] as List? ?? const [])
          .map((e) => (e as Map).cast<String, dynamic>())
          .toList();
      final errors = (data['errors'] as List? ?? const [])
          .map((e) => (e as Map).cast<String, dynamic>())
          .toList();
      // Разделяем на привязанные и непривязанные
      final matched = parsed.where((p) => p['location_id'] != null).toList();
      final notFound = parsed.where((p) => p['location_id'] == null).toList();

      if (!mounted) return;
      await showDialog(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setLocal) {
            final boundNow = matched.length;
            return AlertDialog(
              title: const Text('Загрузка шаблонов плана'),
              content: SizedBox(
                width: 520,
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('Загружено: ${parsed.length} из $total'),
                      if (errors.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text('Ошибки: ${errors.length}',
                            style: TextStyle(color: AppTheme.red(ctx))),
                        for (final e in errors)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text('• ${e['file']}: ${e['error']}',
                                style: TextStyle(
                                    fontSize: 12, color: AppTheme.red(ctx))),
                          ),
                      ],
                      const SizedBox(height: 4),
                      Text('Привязано к домам: $boundNow из ${parsed.length}'),
                      if (matched.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        const Text('Привязаны:',
                            style: TextStyle(fontWeight: FontWeight.w600)),
                        for (final m in matched)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                                '• ${m['house_name'] ?? '?'} (${m['file']})'),
                          ),
                      ],
                      if (notFound.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        const Text(
                          'Дом не определён — укажите вручную:',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                        for (final nf in List.of(notFound))
                          ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: Text('${nf['file']}',
                                style: const TextStyle(fontSize: 13)),
                            subtitle: Text(
                                'workListGuid: ${nf['work_list_guid'] ?? nf['house_guid'] ?? '—'}',
                                style: const TextStyle(fontSize: 11)),
                            trailing: TextButton(
                              child: const Text('Привязать'),
                              onPressed: () async {
                                final house = await _pickPlanTemplateHouse(
                                    '${nf['file']}');
                                if (house == null || !ctx.mounted) return;
                                try {
                                  final guid = '${nf['work_list_guid'] ?? nf['house_guid'] ?? ''}';
                                  final r = await service.bindPlanTemplate(
                                      guid, house['id'] as int);
                                  if (!ctx.mounted) return;
                                  setLocal(() {
                                    notFound.remove(nf);
                                    matched.add({
                                      ...nf,
                                      'location_id': house['id'],
                                      'house_name':
                                          r['house_name'] ?? house['name'],
                                    });
                                  });
                                } catch (e) {
                                  _toast(_errorText(e), isError: true);
                                }
                              },
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('OK')),
              ],
            );
          },
        ),
      );
    } catch (e) {
      _toast(_errorText(e), isError: true);
    } finally {
      if (mounted) {
        setState(() {
          _busyKind = null;
          _templatesRefreshToken++;
        });
      }
    }
  }

  /// Выбор дома для привязки шаблона плана работ.
  Future<Map<String, dynamic>?> _pickPlanTemplateHouse(String fileName) {
    final service = ref.read(gisServiceProvider);
    final controller = TextEditingController();
    var request = 0;
    Future<List<Map<String, dynamic>>> future = service.searchPlanHouses('');
    return showControlledDialog<Map<String, dynamic>>(
      controllers: [controller],
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text('Дом для «$fileName»',
              style: const TextStyle(fontSize: 16)),
          content: SizedBox(
            width: 480,
            height: 420,
            child: Column(
              children: [
                IosSearchBar(
                  controller: controller,
                  hintText: 'Улица, номер дома',
                  onChanged: (v) => setLocal(() {
                    final current = ++request;
                    future = Future.delayed(const Duration(milliseconds: 300), () {
                      if (!ctx.mounted || current != request) return <Map<String, dynamic>>[];
                      return service.searchPlanHouses(v.trim());
                    });
                  }),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: FutureBuilder<List<Map<String, dynamic>>>(
                    future: future,
                    builder: (ctx, snap) {
                      if (snap.connectionState != ConnectionState.done) {
                        return const Center(
                            child: CircularProgressIndicator(strokeWidth: 2));
                      }
                      if (snap.hasError) {
                        return Center(child: Text(_errorText(snap.error!)));
                      }
                      final items = snap.data ?? const [];
                      if (items.isEmpty) {
                        return const Center(child: Text('Ничего не найдено'));
                      }
                      return ListView.builder(
                        itemCount: items.length,
                        itemBuilder: (ctx, i) => ListTile(
                          dense: true,
                          title: Text('${items[i]['name']}'),
                          onTap: () => Navigator.pop(ctx, items[i]),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Отмена')),
          ],
        ),
      ),
    );
  }

  // ───────── Фиксация работ и услуг (PFRCOMP_v2) ─────────

  Widget _workReportsExportEntry({required bool canExport, required bool canImport}) {
    final isBusy = _busyKind == 'export_work_reports';
    final isUploading = _busyKind == 'upload_report_templates';
    final cs = Theme.of(context).colorScheme;
    final service = ref.read(gisServiceProvider);
    return IosGlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const IosSquircleIcon(
                icon: Icons.assignment_turned_in_rounded,
                color: Colors.teal,
                size: 38,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Фиксация работ и услуг',
                        style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: cs.onSurface)),
                    const SizedBox(height: 2),
                    Text('Укажите месяц из ГИС ЖКХ. В файл войдут только сохранённые фактические данные.',
                        style: TextStyle(
                            fontSize: 12,
                            color: cs.onSurface.withAlpha(150))),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (canExport)
                isBusy
                    ? const SizedBox(
                        width: 36,
                        height: 36,
                        child: Padding(
                          padding: EdgeInsets.all(8),
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ))
                    : IosCircleIconButton(
                        icon: Icons.file_download_outlined,
                        tooltip: 'Выгрузить',
                        onPressed: _busy
                            ? null
                            : () =>
                                _export('work_reports', 'Фиксация работ и услуг'),
                      ),
            ],
          ),
          if (canImport) ...[
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: isUploading
                  ? const Center(
                      child: Padding(
                        padding: EdgeInsets.all(8),
                        child: SizedBox(
                            width: 24,
                            height: 24,
                            child:
                                CircularProgressIndicator(strokeWidth: 2)),
                      ))
                  : OutlinedButton.icon(
                      onPressed: _busy ? null : _uploadReportTemplates,
                      icon: const Icon(Icons.upload_file, size: 18),
                      label:
                          const Text('Загрузить шаблоны с портала'),
                    ),
            ),
          ],
          // Список привязанных шаблонов
          _GisTemplatesStatusBox(
            key: const ValueKey('gis_report_templates_box'),
            refreshToken: _templatesRefreshToken,
            loader: () => service.reportTemplatesStatus(),
            emptyLabel: 'Шаблоны актов выполненных работ пока не загружены',
            builder: (ctx, templates) {
              final bound = templates.where(_reportBound).toList();
              final unbound = templates.where((t) => !_reportBound(t)).toList();
              return Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Шаблонов: ${templates.length} '
                      '(привязано: ${bound.length})',
                      style: TextStyle(
                          fontSize: 12,
                          color: cs.onSurface.withAlpha(150)),
                    ),
                    if (bound.isNotEmpty)
                      for (final t in bound)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Row(
                            children: [
                              Icon(Icons.check_circle_rounded,
                                  size: 14, color: AppTheme.green(ctx)),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  '${t['house_name']} (${t['period_label'] ?? ''})',
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ),
                              if (canImport && t['period_from_template'] != true)
                                IconButton(
                                  tooltip: 'Изменить отчётный период',
                                  icon: const Icon(Icons.edit_calendar_outlined, size: 18),
                                  onPressed: _busy ? null : () => _bindReportTemplate(t),
                                ),
                              InkWell(
                                onTap: _busy
                                    ? null
                                    : () => _deleteReportTemplate(
                                        t['reporting_period_guid'] ?? ''),
                                child: Icon(Icons.close_rounded,
                                    size: 16, color: cs.onSurfaceVariant),
                              ),
                            ],
                          ),
                        ),
                    if (unbound.isNotEmpty)
                      for (final t in unbound)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Row(
                            children: [
                              Icon(Icons.warning_amber_rounded,
                                  size: 14, color: AppTheme.orange(ctx)),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  t['location_id'] == null
                                      ? '${t['file']} — не привязан'
                                      : '${t['house_name']} · ${t['file']} — выберите период',
                                  style: TextStyle(
                                      fontSize: 12, color: AppTheme.orange(ctx)),
                                ),
                              ),
                              TextButton(
                                onPressed: _busy || !canImport
                                    ? null
                                    : () => _bindReportTemplate(t),
                                child: Text(t['location_id'] == null ? 'Привязать' : 'Период',
                                    style: const TextStyle(fontSize: 11)),
                              ),
                              InkWell(
                                onTap: _busy
                                    ? null
                                    : () => _deleteReportTemplate(
                                        t['reporting_period_guid'] ?? ''),
                                child: Icon(Icons.close_rounded,
                                    size: 16, color: cs.onSurfaceVariant),
                              ),
                            ],
                          ),
                        ),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  bool _reportBound(Map<String, dynamic> template) =>
      template['location_id'] != null &&
      (template['year'] as int? ?? 0) >= 2000 &&
      (template['month'] as int? ?? 0) >= 1 &&
      (template['month'] as int? ?? 0) <= 12;

  Future<Map<String, dynamic>?> _chooseReportBinding(Map<String, dynamic> t) async {
    final house = t['location_id'] == null
        ? await _pickReportTemplateHouse(t['file'] ?? '')
        : {'id': t['location_id'], 'name': t['house_name']};
    if (house == null || !mounted) return null;
    final year = t['year'] as int? ?? 0;
    final month = t['month'] as int? ?? 0;
    final known = year >= 2000 && month >= 1 && month <= 12;
    final period = t['period_from_template'] == true && known
        ? DateTime(year, month)
        : await showMonthYearPickerDialog(
            context: context,
            title: 'Выберите месяц, указанный на портале для отчёта по дому «${house['name']}»',
            initialDate: known ? DateTime(year, month) : DateTime.now(),
            firstYear: 2000,
          );
    if (period == null || !mounted) return null;
    final result = await ref.read(gisServiceProvider).bindReportTemplate(
      t['reporting_period_guid'] as String,
      house['id'] as int,
      period: period,
    );
    return {...t, ...result};
  }

  Future<void> _bindReportTemplate(Map<String, dynamic> template) async {
    setState(() => _busyKind = 'upload_report_templates');
    try {
      final result = await _chooseReportBinding(template);
      if (!mounted || result == null) return;
      _toast('${result['house_name']} · ${result['period_label']}');
      setState(() => _templatesRefreshToken++);
    } catch (e) {
      _toast(_errorText(e), isError: true);
    } finally {
      if (mounted) setState(() => _busyKind = null);
    }
  }

  Future<void> _deleteReportTemplate(String reportingPeriodGuid) async {
    final confirm = await showIosConfirmDialog(
      context,
      title: 'Удалить шаблон?',
      message: 'Шаблон фиксации работ будет удалён.',
      confirmLabel: 'Удалить',
      isDestructive: true,
      icon: Icons.delete_outline_rounded,
    );
    if (!confirm || !mounted) return;
    try {
      final service = ref.read(gisServiceProvider);
      await service.deleteReportTemplate(reportingPeriodGuid);
      if (!mounted) return;
      _toast('Шаблон удалён');
      setState(() => _templatesRefreshToken++);
    } catch (e) {
      _toast(_errorText(e), isError: true);
    }
  }

  Future<void> _uploadReportTemplates() async {
    final result = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['xlsx', 'zip'],
      allowMultiple: true,
      dialogTitle: 'Выберите шаблоны фиксации (.xlsx) или архив (.zip)',
      withData: kIsWeb,
    );
    if (result == null || result.files.isEmpty) return;
    final uploads = result.files
        .map(UploadFile.fromPlatformFile)
        .whereType<UploadFile>()
        .toList();
    if (uploads.isEmpty || !mounted) return;

    setState(() => _busyKind = 'upload_report_templates');
    try {
      final service = ref.read(gisServiceProvider);
      final data = await service.uploadReportTemplateFiles(uploads);
      if (_queued(data)) return;
      final total = data['total'] as int? ?? 0;
      final parsed = (data['parsed'] as List? ?? const [])
          .map((e) => (e as Map).cast<String, dynamic>())
          .toList();
      final errors = (data['errors'] as List? ?? const [])
          .map((e) => (e as Map).cast<String, dynamic>())
          .toList();
      final matched = parsed.where(_reportBound).toList();
      final notFound = parsed.where((p) => !_reportBound(p)).toList();

      if (!mounted) return;
      await showDialog(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setLocal) {
            final boundNow = matched.length;
            return AlertDialog(
              title: const Text('Загрузка шаблонов фиксации'),
              content: SizedBox(
                width: 520,
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('Загружено: ${parsed.length} из $total'),
                      if (errors.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text('Ошибки: ${errors.length}',
                            style: TextStyle(color: AppTheme.red(ctx))),
                        for (final e in errors)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text('• ${e['file']}: ${e['error']}',
                                style: TextStyle(
                                    fontSize: 12, color: AppTheme.red(ctx))),
                          ),
                      ],
                      const SizedBox(height: 4),
                      Text('Привязано к домам: $boundNow из ${parsed.length}'),
                      if (matched.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        const Text('Привязаны:',
                            style: TextStyle(fontWeight: FontWeight.w600)),
                        for (final m in matched)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                                '• ${m['house_name'] ?? '?'} (${m['file']})'),
                          ),
                      ],
                      if (notFound.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        const Text(
                          'Проверьте дом и выберите месяц, за который скачали форму на портале.',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                        for (final nf in List.of(notFound))
                          ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: Text('${nf['file']}',
                                style: const TextStyle(fontSize: 13)),
                            subtitle: Text(
                                nf['location_id'] == null ? 'Укажите дом' : '${nf['house_name']} · укажите период',
                                style: const TextStyle(fontSize: 11)),
                            trailing: TextButton(
                              child: Text(nf['location_id'] == null ? 'Привязать' : 'Период'),
                              onPressed: () async {
                                try {
                                  final r = await _chooseReportBinding(nf);
                                  if (!ctx.mounted || r == null) return;
                                  setLocal(() {
                                    notFound.remove(nf);
                                    matched.add(r);
                                  });
                                } catch (e) {
                                  _toast(_errorText(e), isError: true);
                                }
                              },
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('OK')),
              ],
            );
          },
        ),
      );
    } catch (e) {
      _toast(_errorText(e), isError: true);
    } finally {
      if (mounted) {
        setState(() {
          _busyKind = null;
          _templatesRefreshToken++;
        });
      }
    }
  }

  Future<Map<String, dynamic>?> _pickReportTemplateHouse(String fileName) {
    final service = ref.read(gisServiceProvider);
    final controller = TextEditingController();
    var request = 0;
    Future<List<Map<String, dynamic>>> future = service.searchReportHouses('');
    return showControlledDialog<Map<String, dynamic>>(
      controllers: [controller],
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text('Дом для «$fileName»',
              style: const TextStyle(fontSize: 16)),
          content: SizedBox(
            width: 480,
            height: 420,
            child: Column(
              children: [
                IosSearchBar(
                  controller: controller,
                  hintText: 'Улица, номер дома',
                  onChanged: (v) => setLocal(() {
                    final current = ++request;
                    future = Future.delayed(const Duration(milliseconds: 300), () {
                      if (!ctx.mounted || current != request) return <Map<String, dynamic>>[];
                      return service.searchReportHouses(v.trim());
                    });
                  }),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: FutureBuilder<List<Map<String, dynamic>>>(
                    future: future,
                    builder: (ctx, snap) {
                      if (snap.connectionState != ConnectionState.done) {
                        return const Center(
                            child: CircularProgressIndicator(strokeWidth: 2));
                      }
                      if (snap.hasError) {
                        return Center(child: Text(_errorText(snap.error!)));
                      }
                      final items = snap.data ?? const [];
                      if (items.isEmpty) {
                        return const Center(child: Text('Ничего не найдено'));
                      }
                      return ListView.builder(
                        itemCount: items.length,
                        itemBuilder: (ctx, i) => ListTile(
                          dense: true,
                          title: Text('${items[i]['name']}'),
                          onTap: () => Navigator.pop(ctx, items[i]),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Отмена')),
          ],
        ),
      ),
    );
  }

  Future<void> _uploadWorksTemplates() async {
    final result = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['xlsx', 'zip'],
      allowMultiple: true,
      dialogTitle: 'Выберите шаблоны (.xlsx) или архив (.zip)',
      withData: kIsWeb,
    );
    if (result == null || result.files.isEmpty) return;
    final uploads = result.files
        .map(UploadFile.fromPlatformFile)
        .whereType<UploadFile>()
        .toList();
    if (uploads.isEmpty || !mounted) return;

    setState(() => _busyKind = 'upload_works_templates');
    try {
      final service = ref.read(gisServiceProvider);
      final data = await service.uploadWorksTemplateFiles(uploads);
      if (_queued(data)) return;
      final saved = data['saved'] as int? ?? 0;
      final total = data['total'] as int? ?? 0;
      final notFound = (data['not_found'] as List? ?? const [])
          .map((e) => (e as Map).cast<String, dynamic>())
          .toList();
      final errors = (data['no_guid'] as List? ?? const []).cast<Map>();
      final matched = (data['matched'] as List? ?? const [])
          .map((e) => (e as Map).cast<String, dynamic>())
          .toList();

      if (!mounted) return;
      await showDialog(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setLocal) {
            final boundNow = matched.length;
            return AlertDialog(
              title: const Text('Загрузка шаблонов'),
              content: SizedBox(
                width: 520,
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('Привязано к домам: $boundNow из $total'
                          '${saved != boundNow ? '' : ''}'),
                      for (final e in errors)
                        Text('${e['file']} — ${e['error']}',
                            style: TextStyle(color: AppTheme.red(ctx))),
                      if (matched.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        const Text('Привязаны:',
                            style: TextStyle(fontWeight: FontWeight.w600)),
                        for (final m in matched)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text('• ${m['house_name']}'),
                          ),
                      ],
                      if (notFound.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        const Text(
                          'Дом не найден в вашей организации — укажите вручную:',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                        for (final nf in List.of(notFound))
                          ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: Text('${nf['file']}',
                                style: const TextStyle(fontSize: 13)),
                            subtitle: Text('houseGuid: ${nf['house_guid']}',
                                style: const TextStyle(fontSize: 11)),
                            trailing: TextButton(
                              child: const Text('Привязать'),
                              onPressed: () async {
                                final house = await _pickTemplateHouse(
                                    '${nf['file']}');
                                if (house == null || !ctx.mounted) return;
                                try {
                                  final r = await service.bindWorksTemplate(
                                      '${nf['house_guid']}',
                                      house['id'] as int);
                                  if (!ctx.mounted) return;
                                  setLocal(() {
                                    notFound.remove(nf);
                                    matched.add({
                                      ...nf,
                                      'location_id': house['id'],
                                      'house_name':
                                          r['house_name'] ?? house['name'],
                                    });
                                  });
                                } catch (e) {
                                  _toast(_errorText(e), isError: true);
                                }
                              },
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('OK')),
              ],
            );
          },
        ),
      );
    } catch (e) {
      _toast(_errorText(e), isError: true);
    } finally {
      if (mounted) {
        setState(() {
          _busyKind = null;
          _templatesRefreshToken++;
        });
      }
    }
  }

  /// Выбор дома своей организации для привязки шаблона.
  Future<Map<String, dynamic>?> _pickTemplateHouse(String fileName) {
    final service = ref.read(gisServiceProvider);
    final controller = TextEditingController();
    var request = 0;
    Future<List<Map<String, dynamic>>> future = service.searchTemplateHouses('');
    return showControlledDialog<Map<String, dynamic>>(
      controllers: [controller],
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text('Дом для «$fileName»',
              style: const TextStyle(fontSize: 16)),
          content: SizedBox(
            width: 480,
            height: 420,
            child: Column(
              children: [
                IosSearchBar(
                  controller: controller,
                  hintText: 'Улица, номер дома',
                  onChanged: (v) => setLocal(() {
                    final current = ++request;
                    future = Future.delayed(const Duration(milliseconds: 300), () {
                      if (!ctx.mounted || current != request) return <Map<String, dynamic>>[];
                      return service.searchTemplateHouses(v.trim());
                    });
                  }),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: FutureBuilder<List<Map<String, dynamic>>>(
                    future: future,
                    builder: (ctx, snap) {
                      if (snap.connectionState != ConnectionState.done) {
                        return const Center(
                            child: CircularProgressIndicator(strokeWidth: 2));
                      }
                      if (snap.hasError) {
                        return Center(child: Text(_errorText(snap.error!)));
                      }
                      final items = snap.data ?? const [];
                      if (items.isEmpty) {
                        return const Center(child: Text('Ничего не найдено'));
                      }
                      return ListView.builder(
                        itemCount: items.length,
                        itemBuilder: (ctx, i) => ListTile(
                          dense: true,
                          title: Text('${items[i]['name']}'),
                          onTap: () => Navigator.pop(ctx, items[i]),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Отмена')),
          ],
        ),
      ),
    );
  }

  /// Вход в массовое заполнение данных из выгрузок портала.
  Widget _transferEntry() {
    final cs = Theme.of(context).colorScheme;
    return IosGlassCard(
      onTap: _busy
          ? null
          : () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => const GisTransferScreen(),
              )),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          const IosSquircleIcon(
            icon: Icons.sync_alt_rounded,
            color: Colors.teal,
            size: 38,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Массовое заполнение данных',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                const SizedBox(height: 3),
                Text(
                  'Три выгрузки личного кабинета — объекты жилищного фонда, ЕЛС и '
                  'лицевые счета — заполняют поля приложения за вас',
                  style: TextStyle(fontSize: 12, color: cs.onSurface.withAlpha(155), height: 1.3),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          Icon(Icons.chevron_right_rounded, color: cs.onSurface.withAlpha(90)),
        ],
      ),
    );
  }

  /// Загрузка выгрузки «Информация о внесении платы».
  ///
  /// Квитирование сопоставляет наши оплаты с фактами оплаты, УЖЕ
  /// размещёнными в ГИС ЖКХ, и опознаёт их только по идентификатору
  /// извещения о принятии к исполнению распоряжения либо по номеру
  /// платежа, присвоенному при размещении. Касса присваивает платежу
  /// свой номер, которого в портале нет, — поэтому без этой загрузки
  /// портал отвечает «FMT001308 Неверный формат полей: Уникальный
  /// номер платежа…».
  Widget _noticesEntry() {
    final cs = Theme.of(context).colorScheme;
    final busy = _busyKind == 'import_notices';
    return IosGlassCard(
      onTap: busy || _busy
          ? null
          : () => _openImportCenterForKind('notices'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          busy
              ? const SizedBox(
                  width: 38,
                  height: 38,
                  child: Center(
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                )
              : const IosSquircleIcon(
                  icon: Icons.receipt_long_outlined,
                  color: Colors.indigo,
                  size: 38,
                ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    IosStatusPill(
                      label: 'Шаг 3 из 4',
                      color: Colors.indigo,
                    ),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        'Загрузить извещения с сайта ГИС ЖКХ',
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 5),
                Text(
                  'На сайте ГИС ЖКХ откройте «Оплата ЖКУ» → «Реестр извещений о принятии к исполнению распоряжений» → нажмите «Выгрузить информацию» → выберите «Шаблон выгрузки информации о внесении платы (без оферты)» → скачайте готовый файл и загрузите сюда (либо прикрепите его сразу на шаге 4 при выгрузке Квитирования).',
                  style: TextStyle(fontSize: 12, color: cs.onSurface.withAlpha(175), height: 1.35),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          Icon(Icons.upload_file_rounded, color: AppTheme.accent(context), size: 22),
        ],
      ),
    );
  }

  /// Массовая загрузка выгрузок платёжных документов с сайта ГИС ЖКХ
  /// («Выгрузка платежных документов от ... .xlsx» — по одному файлу на каждый месяц).
  Widget _portalPdBatchImportEntry({String badgeLabel = 'Синхронизация ПД с сайтом'}) {
    final cs = Theme.of(context).colorScheme;
    final busy = _busyKind == 'import_pd_batch';
    final accent = AppTheme.accent(context);
    return IosGlassCard(
      tintColor: accent,
      onTap: busy || _busy ? null : _importPortalPaymentDocumentsBatch,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              busy
                  ? const SizedBox(
                      width: 38,
                      height: 38,
                      child: Center(
                        child: SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      ),
                    )
                  : IosSquircleIcon(
                      icon: Icons.library_add_check_rounded,
                      color: accent,
                      size: 38,
                    ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        IosStatusPill(
                          label: badgeLabel,
                          color: accent,
                        ),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Text(
                            'Загрузить все выгрузки ПД с сайта ГИС ЖКХ (за любые месяцы сразу)',
                            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    Text(
                      'Если платёжные документы уже были размещены на сайте ГИС ЖКХ ранее (с другими номерами ПД), скачайте на сайте в разделе «Оплата ЖКУ» → «Платежные документы» → «Выгрузить информацию» файлы «Выгрузка платежных документов от ... .xlsx» (портал даёт по 1 файлу на каждый месяц) и выберите здесь сразу ВСЕ файлы (например, за 5, 6, 7, 8, 9, 10 месяцы). Приложение само определит месяцы по содержанию, обновит в базе номера ПД портала, 18-значные идентификаторы ПД и учтёт уже сквитированные суммы для безошибочного квитирования.',
                      style: TextStyle(fontSize: 12, color: cs.onSurface.withAlpha(185), height: 1.35),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: busy || _busy ? null : _importPortalPaymentDocumentsBatch,
              icon: const Icon(Icons.upload_file_rounded, size: 18),
              label: const Text('Выбрать файлы выгрузки ПД с портала (.xlsx / .zip, можно несколько сразу)'),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _importPortalPaymentDocumentsBatch() async {
    final picked = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: gisImportAllowedExtensions,
      allowMultiple: true,
      dialogTitle:
          'Выберите все файлы «Выгрузка платежных документов от ... .xlsx» с сайта ГИС ЖКХ',
      withData: kIsWeb,
    );
    if (picked == null || picked.files.isEmpty) return;
    final uploads = picked.files
        .map(UploadFile.fromPlatformFile)
        .whereType<UploadFile>()
        .toList();
    if (uploads.isEmpty || !mounted) return;

    setState(() => _busyKind = 'import_pd_batch');
    try {
      final service = ref.read(gisServiceProvider);
      final data = await service.importPaymentDocumentsBatch(uploads, dryRun: ref.read(isOfflineProvider));
      if (_queued(data, preview: true)) return;
      final created = data['created'] as int? ?? 0;
      final updated = data['updated'] as int? ?? 0;
      final skipped = data['skipped'] as int? ?? 0;
      final filesProcessed = data['files_processed'] as int? ?? uploads.length;
      final periods = (data['detected_periods'] as List? ?? const [])
          .map((e) => '$e')
          .toList();
      final perFile = (data['files'] as List? ?? const [])
          .map((e) => (e as Map).cast<String, dynamic>())
          .toList();
      final warnings = (data['warnings'] as List? ?? const [])
          .map((e) => '$e')
          .toList();
      final errors = (data['errors'] as List? ?? const [])
          .map((e) => '$e')
          .toList();

      if (!mounted) return;
      await showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Платёжные документы из ГИС ЖКХ загружены'),
          content: SizedBox(
            width: 560,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Файлов обработано: $filesProcessed\n'
                    'Определены расчётные периоды: ${periods.isEmpty ? "—" : periods.join(", ")}\n'
                    'Обновлено записей в базе: $updated (создано: $created, без изменений/пропущено: $skipped)',
                    style: const TextStyle(fontSize: 13.5, height: 1.45),
                  ),
                  if (perFile.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    const Text(
                      'По каждому файлу:',
                      style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                    ),
                    const SizedBox(height: 6),
                    for (final f in perFile)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Text(
                          '• ${f['file'] ?? f['filename']} — период: ${((f['periods'] ?? f['detected_periods']) as List? ?? const []).join(", ")}, '
                          'обновлено ПД: ${f['updated'] ?? 0}'
                          '${(f['errors_total'] ?? 0) != 0 ? ', ошибок: ${f['errors_total']}' : ''}',
                          style: const TextStyle(fontSize: 12.5, height: 1.35),
                        ),
                      ),
                  ],
                  if (errors.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text(
                      'Ошибки (${errors.length}):',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                        color: AppTheme.red(ctx),
                      ),
                    ),
                    const SizedBox(height: 4),
                    for (final err in errors.take(15))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 3),
                        child: Text('• $err', style: const TextStyle(fontSize: 12)),
                      ),
                  ],
                  if (warnings.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text(
                      'Замечания (${warnings.length}):',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                        color: AppTheme.orange(ctx),
                      ),
                    ),
                    const SizedBox(height: 4),
                    for (final w in warnings.take(15))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 3),
                        child: Text('• $w', style: const TextStyle(fontSize: 12)),
                      ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Готово'),
            ),
          ],
        ),
      );
    } catch (e) {
      _toast(_errorText(e), isError: true);
    } finally {
      if (mounted) setState(() => _busyKind = null);
    }
  }

  /// Вход в справочник исполнителей ГИС ЖКХ.
  Widget _executorsEntry() {
    final cs = Theme.of(context).colorScheme;
    return IosGlassCard(
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => const GisExecutorsScreen()),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          IosSquircleIcon(
            icon: Icons.badge_outlined,
            color: AppTheme.accent(context),
            size: 38,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Исполнители ГИС ЖКХ',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                const SizedBox(height: 3),
                Text(
                  'От кого уходят ответы на обращения. Заполните до первого '
                  'ответа — дальше исполнитель выбирается из списка.',
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant, height: 1.3),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          Icon(Icons.chevron_right_rounded, color: cs.onSurface.withAlpha(90)),
        ],
      ),
    );
  }

  Widget _buildSectionTabBar() {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= 600) return _sectionTabs();
        final accent = AppTheme.accent(context);
        return PopupMenuButton<_GisSectionTab>(
          tooltip: 'Выбрать раздел ГИС ЖКХ',
          initialValue: _activeTab,
          onSelected: (tab) => setState(() => _activeTab = tab),
          itemBuilder: (_) => [
            for (final tab in _GisSectionTab.values)
              PopupMenuItem(
                value: tab,
                child: Text(tab.label),
              ),
          ],
          child: IosGlassCard(
            tintColor: accent,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                Icon(_activeTab.icon, color: accent),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Раздел ${_activeTab.index + 1} из ${_GisSectionTab.values.length}',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      Text(
                        _activeTab.shortLabel,
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                    ],
                  ),
                ),
                const Icon(Icons.expand_more_rounded),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _sectionTabs() {
    final accent = AppTheme.accent(context);
    final surface = Theme.of(context).colorScheme.surface;
    final onSurface = Theme.of(context).colorScheme.onSurface;

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: _GisSectionTab.values.map((tab) {
        final isSelected = _activeTab == tab;
        return Semantics(
          selected: isSelected,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              key: ValueKey('gis_tab_${tab.name}'),
              onTap: () => setState(() => _activeTab = tab),
              borderRadius: BorderRadius.circular(AppTheme.pillCornerRadius),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                curve: Curves.easeOutCubic,
                padding: const EdgeInsets.symmetric(
                  horizontal: 13,
                  vertical: 9,
                ),
                decoration: BoxDecoration(
                  color: isSelected
                      ? Color.alphaBlend(accent.withValues(alpha: 0.16), surface)
                      : surface,
                  borderRadius: BorderRadius.circular(AppTheme.pillCornerRadius),
                  border: Border.all(
                    color: isSelected
                        ? accent.withValues(alpha: 0.65)
                        : AppTheme.glassBorder(context),
                    width: 0.9,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      tab.icon,
                      size: 16,
                      color: isSelected ? accent : onSurface.withValues(alpha: 0.65),
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        tab.label,
                        style: TextStyle(
                          color: isSelected ? accent : onSurface.withValues(alpha: 0.88),
                          fontSize: 13,
                          fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      }).toList(),
    );
  }

  Widget _buildStepGuideCard({
    required String title,
    required String subtitle,
    required IconData icon,
    required Color color,
    required List<({String badge, String title, String detail})> steps,
  }) {
    final cs = Theme.of(context).colorScheme;
    return IosGlassCard(
      tintColor: color,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IosSquircleIcon(
                icon: icon,
                color: color,
                size: 36,
                soft: true,
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 12,
                        color: cs.onSurface.withAlpha(155),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          for (int i = 0; i < steps.length; i++) ...[
            if (i > 0) const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: cs.surface.withValues(alpha: 0.72),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppTheme.glassBorder(context), width: 0.75),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      steps[i].badge,
                      style: TextStyle(
                        color: color,
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          steps[i].title,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: cs.onSurface,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          steps[i].detail,
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.35,
                            color: cs.onSurface.withAlpha(175),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSingleTemplateCard(
    GisTemplateInfo t, {
    required bool canExport,
    required bool canImport,
    bool blocked = false,
  }) {
    return _TemplateCard(
      info: t,
      busyKind: _busyKind,
      canExport: canExport,
      canImport: canImport,
      importable: t.kind != 'payments',
      stepBadge: _templateStepBadge(t.kind),
      hint: _templateHint(t.kind),
      exportWhereOnPortal: _templateExportWhereOnPortal(t.kind),
      importWhatFromPortal:
          t.kind != 'payments' ? _templateImportWhatFromPortal(t.kind) : null,
      period: t.kind == 'pd' ? _pdPeriod : null,
      periodFrom: t.kind == 'pd' ? _pdPeriodFrom : null,
      periodTo: t.kind == 'pd' ? _pdPeriodTo : null,
      onPickPeriod: t.kind == 'pd' ? _pickPeriod : null,
      onPickPeriodFrom: t.kind == 'pd' ? _pickPdPeriodFrom : null,
      onPickPeriodTo: t.kind == 'pd' ? _pickPdPeriodTo : null,
      onClearPeriod: t.kind == 'pd' &&
              (_pdPeriod != null || _pdPeriodFrom != null || _pdPeriodTo != null)
          ? () => setState(() {
                _pdPeriod = null;
                _pdPeriodFrom = null;
                _pdPeriodTo = null;
              })
          : null,
      onExport: blocked ? null : () => _export(t.kind, t.title),
      onImport: () => _openImportCenterForKind(t.kind),
      onBlank: () => _downloadBlank(t.kind, t.title),
    );
  }

  List<Widget> _buildActiveSectionContent({
    required Map<String, GisTemplateInfo> byKind,
    required bool canExport,
    required bool canImport,
    required bool blocked,
  }) {
    switch (_activeTab) {
      case _GisSectionTab.housesAndAccounts:
        final mkd = byKind['mkd'];
        final ls = byKind['ls'];
        return [
          _buildStepGuideCard(
            title: 'Раздел 1. Дома и лицевые счета',
            subtitle: 'Делается при добавлении новых домов/квартир или новых жильцов',
            icon: Icons.home_work_rounded,
            color: Colors.teal,
            steps: const [
              (
                badge: 'Шаг 1',
                title: 'Разместите дома («Сведения о МКД»)',
                detail: 'Нажмите «Выгрузить» в карточке МКД → на сайте my.dom.gosuslugi.ru откройте «Объекты управления» → «Объекты жилищного фонда» → «Загрузить данные».',
              ),
              (
                badge: 'Шаг 2',
                title: 'Разместите лицевые счета («Лицевые счета»)',
                detail: 'Нажмите «Выгрузить» в карточке ЛС → на сайте откройте «Объекты управления» → «Лицевые счета» → «Загрузить данные».',
              ),
              (
                badge: 'Шаг 3',
                title: 'Заберите с сайта ЕЛС и Идентификаторы ЖКУ',
                detail: 'На сайте в разделах «Объекты жилищного фонда» и «Лицевые счета» нажмите «Выгрузить информацию», скачайте файлы и загрузите их в блок «Массовое заполнение данных» ниже — счета получат ЕЛС и ИЖКУ.',
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (mkd != null)
            _buildSingleTemplateCard(mkd, canExport: canExport, canImport: canImport),
          if (ls != null)
            _buildSingleTemplateCard(ls, canExport: canExport, canImport: canImport),
          if (canImport) ...[
            const SizedBox(height: 4),
            const IosSectionHeader('Шаг 3 — обратный перенос номеров ЕЛС и ИЖКУ с сайта'),
            _transferEntry(),
          ],
        ];

      case _GisSectionTab.billingPd:
        final pd = byKind['pd'];
        return [
          const GisKvitChecklistCard(),
          const SizedBox(height: 14),
          if (pd != null)
            _buildSingleTemplateCard(pd, canExport: canExport, canImport: canImport, blocked: blocked),
          if (canImport) ...[
            const SizedBox(height: 10),
            _portalPdBatchImportEntry(badgeLabel: 'Шаг 2 — Загрузить результат / выгрузки ПД с сайта'),
          ],
        ];

      case _GisSectionTab.paymentsAndKvit:
        final payments = byKind['payments'];
        final kvit = byKind['kvit'];
        return [
          const GisKvitChecklistCard(),
          const SizedBox(height: 12),
          _buildStepGuideCard(
            title: 'Расшифровка ответов сайта ГИС ЖКХ в файле «Квитирование ... Результат»',
            subtitle: 'Что означает каждый код в колонке «Статус обработки» и нужно ли что-то делать',
            icon: Icons.help_outline_rounded,
            color: AppTheme.orange(context),
            steps: const [
              (
                badge: 'ОК.',
                title: '«ОК.» — проверьте результат',
                detail: 'Сверьте платёж, сумму и остаток в выгрузке ПД на листе «Квитанции об оплате».',
              ),
              (
                badge: 'Предварительно',
                title: 'Предварительное квитирование требует распределения',
                detail: 'Номер квитанции и статус «1» ещё не подтверждают распределение. Проверьте услугу и сумму в столбцах I и K. Если они пусты, уточните суммы по услугам ПД и завершите квитирование.',
              ),
              (
                badge: 'SRV012032',
                title: 'По документу нет остатка к оплате',
                detail: 'Проверьте по номеру платежа, зачтён ли именно он. Загрузите свежую выгрузку ПД и сверьте нераспределённый остаток перед повторной отправкой.',
              ),
              (
                badge: 'SRV012008',
                title: '«Платежные документы, соответствующие параметрам запроса, не найдены» — НЕТ ИДЕНТИФИКАТОРОВ ПД',
                detail: 'Возникает, если пропущен шаг 2 — в приложение не загружен результат импорта ПД («…_Результат.xlsx»): без идентификаторов ПД оплата по месяцу, которого нет на портале, не перенаправляется на размещённый ПД. Также бывает, если ПД загружались на сайт до приложения (сдвинута нумерация ТО-0926/...) или не размещены вовсе. Решение: выполните шаг 2 — загрузите «…_Результат.xlsx» или файлы «Выгрузка платежных документов от ... .xlsx» кнопкой «Загрузить все выгрузки ПД с сайта ГИС ЖКХ» ниже, затем заново выгрузите квитирование.',
              ),
              (
                badge: 'SRV012007',
                title: '«В системе не найден документ Извещение о принятии к исполнению распоряжения»',
                detail: 'Возникает на единичных строках, если платёж поступил напрямую через сторонний банк (у извещения в ГИС ЖКХ стоит ОГРН банка, а не вашей организации) либо извещение было аннулировано на портале.',
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (canImport) ...[
            _portalPdBatchImportEntry(badgeLabel: 'Шаг 2 — Загрузить результат / выгрузки ПД с сайта'),
            const SizedBox(height: 10),
          ],
          if (payments != null)
            _buildSingleTemplateCard(payments, canExport: canExport, canImport: canImport, blocked: blocked),
          if (canImport) ...[
            _noticesEntry(),
            const SizedBox(height: 10),
          ],
          if (kvit != null)
            _buildSingleTemplateCard(kvit, canExport: canExport, canImport: canImport, blocked: blocked),
        ];

      case _GisSectionTab.appeals:
        final appeals = byKind['appeals'];
        return [
          _buildStepGuideCard(
            title: 'Раздел 4. Обращения граждан',
            subtitle: 'Загрузка обращений с портала и отправка официальных ответов',
            icon: Icons.forum_rounded,
            color: AppTheme.orange(context),
            steps: const [
              (
                badge: 'Шаг 1',
                title: 'Укажите исполнителя (один раз)',
                detail: 'Откройте «Исполнители ГИС ЖКХ» ниже и добавьте сотрудника, от имени которого уходят ответы.',
              ),
              (
                badge: 'Шаг 2',
                title: 'Скачайте обращения с сайта и нажмите «Загрузить»',
                detail: 'На сайте ГИС ЖКХ: «Обращения» → «Реестр обращений» → переведите обращения в статус «В работе» → нажмите «Выгрузить информацию» → загрузите полученный .xlsx или .zip в карточку ниже.',
              ),
              (
                badge: 'Шаг 3',
                title: 'Напишите ответы в приложении и нажмите «Выгрузить»',
                detail: 'Загрузите ответы в «Реестре обращений». $gisAnswersArchiveHint',
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (ref.watch(permissionStateProvider).hasPermission(PermissionKey.incidentRead)) _executorsEntry(),
          const SizedBox(height: 10),
          if (appeals != null)
            _buildSingleTemplateCard(appeals, canExport: canExport, canImport: canImport),
        ];

      case _GisSectionTab.houseWorks:
        return [
          _buildStepGuideCard(
            title: 'Раздел 5. Работы и услуги по домам',
            subtitle: 'Годовой перечень, план и акты выполненных работ по каждому МКД',
            icon: Icons.handyman_rounded,
            color: Colors.deepPurple,
            steps: const [
              (
                badge: 'Шаг 1',
                title: 'Скачайте шаблоны домов с сайта ГИС ЖКХ',
                detail: 'На сайте ГИС ЖКХ в разделе «Объекты управления» → «Перечни работ» / «Планы работ» / «Фиксация работ» выгрузите шаблоны по домам (.xlsx или .zip).',
              ),
              (
                badge: 'Шаг 2',
                title: 'Загрузите шаблоны сюда и привяжите к домам',
                detail: 'Нажмите «Загрузить шаблоны с портала» в нужной карточке ниже. Дома с заполненным ФИАС привяжутся автоматически.',
              ),
              (
                badge: 'Шаг 3',
                title: 'Нажмите иконку скачивания и загрузите готовый файл обратно на сайт',
                detail: 'Приложение заполнит шаблоны вашими работами и объёмами — загрузите их в тот же раздел на сайте ГИС ЖКХ.',
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (canExport || canImport || ref.watch(permissionStateProvider).hasPermission(PermissionKey.savedLocationRead)) ...[
            _worksExportEntry(
              canExport: canExport,
              canImport: canImport,
              hasBlank: byKind['works']?.available == true,
            ),
            const SizedBox(height: 10),
            _workPlansExportEntry(canExport: canExport, canImport: canImport),
            const SizedBox(height: 10),
            _workReportsExportEntry(canExport: canExport, canImport: canImport),
          ],
        ];

      case _GisSectionTab.meters:
        final perms = ref.read(permissionStateProvider);
        final canMeterGis = perms.hasPermission(PermissionKey.meterGisExchange);
        final canMeterRead = perms.hasPermission(PermissionKey.meterRead);
        final meterCards = <(String, String, String, String)>[
          (
            'meters_info',
            'Сведения о приборах учёта (ИПУ и ОДПУ)',
            'Выгрузка паспортов, ресурсов, ЛС, комнат и связей по эталонному шаблону ImpMDDatav2.',
            'info',
          ),
          (
            'meters_ipu',
            'Показания ИПУ за период',
            'Текущие показания индивидуальных, общих квартирных и комнатных приборов (шаблон PUv2).',
            'readings_ipu',
          ),
          (
            'meters_odpu',
            'Показания ОДПУ за период',
            'Общедомовые показания для расчёта ОДН и сводки дома (шаблон ODPUv2).',
            'readings_odpu',
          ),
        ];
        return [
          _buildStepGuideCard(
            title: 'Раздел 6. Приборы учёта (ИПУ / ОДПУ) и показания',
            subtitle: 'Официальные шаблоны ГИС ЖКХ с сохранением выпадающих списков и листа conf',
            icon: Icons.speed_rounded,
            color: AppTheme.accent(context),
            steps: const [
              (
                badge: 'Шаг 1',
                title: 'Загрузите «Экспорт объектов ЖФ»',
                detail: 'В мастере ПУ откройте вкладку «Загрузка из ГИС» → «Экспорт объектов ЖФ / ЕЛС», чтобы автоматически заполнить уникальные номера домов, помещений и комнат.',
              ),
              (
                badge: 'Шаг 2',
                title: 'Выгрузите «Сведения о ПУ» и загрузите ответ ГИС',
                detail: 'Проверьте готовность на шаге предпроверки, скачайте .xlsx/.zip, загрузите в ЛК ГИС ЖКХ (не пересохраняя в Excel!), а файл-результат загрузите обратно — приборы получат номера ГИС.',
              ),
              (
                badge: 'Шаг 3',
                title: 'Ежемесячно обменивайтесь показаниями ИПУ/ОДПУ',
                detail: 'Выгружайте показания ИПУ/ОДПУ и забирайте показания жильцов из Госуслуг через «Экспорт показаний ПУ».',
              ),
            ],
          ),
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerLeft,
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: const [
                MeterHelpButton(
                  initialSection: MeterHelpSection.gis,
                  label: 'Открыть полную инструкцию по ПУ и ГИС ЖКХ',
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          for (final (tplKind, title, subtitle, mode) in meterCards) ...[
            Builder(builder: (_) {
              final info = byKind[tplKind];
              return IosGlassCard(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        IosSquircleIcon(
                          icon: Icons.speed_rounded,
                          color: AppTheme.accent(context),
                          size: 36,
                          soft: true,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                title,
                                style: const TextStyle(
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              if (info?.version != null)
                                Text(
                                  'Шаблон ${info!.type ?? tplKind} · версия ${info.version}',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurface
                                        .withAlpha(150),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        if (info != null)
                          IosStatusPill(
                            label: info.available ? 'Готов' : 'Нет файла',
                            color: info.available
                                ? AppTheme.green(context)
                                : AppTheme.red(context),
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: Theme.of(context)
                            .colorScheme
                            .onSurface
                            .withAlpha(175),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        if (canMeterGis)
                          FilledButton.icon(
                            onPressed: () => showMeterGisExchangeSheet(
                              context,
                              initialExportMode: mode,
                            ),
                            icon: const Icon(Icons.cloud_sync_rounded, size: 17),
                            label: const Text('Мастер выгрузки / загрузки'),
                          ),
                        if (canMeterRead)
                          OutlinedButton.icon(
                            onPressed: () => Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) => const MetersScreen(),
                              ),
                            ),
                            icon: const Icon(Icons.list_alt_rounded, size: 17),
                            label: const Text('Реестр ПУ'),
                          ),
                      ],
                    ),
                    const MeterActionHint(
                      '«Мастер выгрузки / загрузки» — проверка, скачивание шаблона и загрузка ответа ГИС; «Реестр ПУ» — открыть и дозаполнить карточки приборов',
                      padding: EdgeInsets.only(top: 6),
                    ),
                  ],
                ),
              );
            }),
            const SizedBox(height: 10),
          ],
        ];
    }
  }

  Widget _intro() {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    return IosGlassCard(
      tintColor: accent,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IosSquircleIcon(
                icon: Icons.info_outline_rounded,
                color: accent,
                size: 28,
                iconSize: 16,
                soft: true,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'В ГИС ЖКХ шесть разделов',
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                    color: cs.onSurface,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Выберите раздел ниже. В нём есть пошаговая инструкция для работы здесь и на сайте my.dom.gosuslugi.ru.',
            style: TextStyle(fontSize: 12.5, height: 1.38, color: cs.onSurface.withAlpha(175)),
          ),
        ],
      ),
    );
  }
}

class _TemplateCard extends StatelessWidget {
  final GisTemplateInfo info;
  final String? busyKind;
  final bool canExport;
  final bool canImport;
  final bool importable;
  final String? stepBadge;
  final String? hint;
  final String? exportWhereOnPortal;
  final String? importWhatFromPortal;
  final DateTime? period;
  final DateTime? periodFrom;
  final DateTime? periodTo;
  final VoidCallback? onPickPeriod;
  final VoidCallback? onPickPeriodFrom;
  final VoidCallback? onPickPeriodTo;
  final VoidCallback? onClearPeriod;
  final VoidCallback? onExport;
  final VoidCallback onImport;
  final VoidCallback onBlank;

  const _TemplateCard({
    required this.info,
    required this.busyKind,
    required this.canExport,
    required this.canImport,
    this.importable = true,
    this.stepBadge,
    this.hint,
    this.exportWhereOnPortal,
    this.importWhatFromPortal,
    required this.period,
    this.periodFrom,
    this.periodTo,
    required this.onPickPeriod,
    this.onPickPeriodFrom,
    this.onPickPeriodTo,
    required this.onClearPeriod,
    required this.onExport,
    required this.onImport,
    required this.onBlank,
  });

  static const _months = [
    'январь', 'февраль', 'март', 'апрель', 'май', 'июнь',
    'июль', 'август', 'сентябрь', 'октябрь', 'ноябрь', 'декабрь',
  ];

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = AppTheme.accent(context);
    final green = AppTheme.green(context);
    final busy = busyKind != null;
    final exporting = busyKind == 'export_${info.kind}';
    final importing = busyKind == 'import_${info.kind}';
    final blanking = busyKind == 'blank_${info.kind}';

    return IosGlassCard(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (stepBadge != null) ...[
                IosStatusPill(
                  label: stepBadge!,
                  color: accent,
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Text(
                  info.title,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (info.version != null)
                IosStatusPill(
                  label: 'v${info.version}',
                  color: cs.onSurfaceVariant,
                ),
            ],
          ),
          if (!info.available) ...[
            const SizedBox(height: 8),
            IosStatusPill(
              label: 'Шаблон не найден на сервере',
              color: AppTheme.orange(context),
              icon: Icons.warning_amber_rounded,
            ),
          ],
          if (info.kind == 'pd') ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Icon(Icons.event_rounded, size: 16, color: cs.onSurface.withAlpha(140)),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    period != null
                        ? 'Период: ${_months[period!.month - 1]} ${period!.year}'
                        : (periodFrom != null || periodTo != null)
                            ? 'Период: ${periodFrom != null ? '${_months[periodFrom!.month - 1]} ${periodFrom!.year}' : 'с начала'} — ${periodTo != null ? '${_months[periodTo!.month - 1]} ${periodTo!.year}' : 'по сегодня'}'
                            : 'Период: все месяцы',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurface.withAlpha(200),
                    ),
                  ),
                ),
                if (onClearPeriod != null)
                  TextButton(
                    onPressed: busy ? null : onClearPeriod,
                    child: const Text('Сбросить'),
                  ),
              ],
            ),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                TextButton.icon(
                  onPressed: busy ? null : onPickPeriod,
                  icon: const Icon(Icons.event_rounded, size: 16),
                  label: const Text('Выбрать 1 месяц'),
                ),
                TextButton.icon(
                  onPressed: busy ? null : onPickPeriodFrom,
                  icon: const Icon(Icons.calendar_today_rounded, size: 15),
                  label: Text(
                    periodFrom != null
                        ? 'От: ${_months[periodFrom!.month - 1]} ${periodFrom!.year}'
                        : 'От: выбрать месяц',
                  ),
                ),
                TextButton.icon(
                  onPressed: busy ? null : onPickPeriodTo,
                  icon: const Icon(Icons.event_available_rounded, size: 15),
                  label: Text(
                    periodTo != null
                        ? 'До: ${_months[periodTo!.month - 1]} ${periodTo!.year}'
                        : 'До: выбрать месяц',
                  ),
                ),
              ],
            ),
          ],
          if (hint != null) ...[
            const SizedBox(height: 6),
            Text(
              hint!,
              style: TextStyle(
                fontSize: 12.5,
                height: 1.35,
                color: cs.onSurface.withAlpha(180),
              ),
            ),
          ],
          if (exportWhereOnPortal != null || importWhatFromPortal != null) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: cs.surfaceContainerHighest.withValues(alpha: 0.55),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppTheme.glassBorder(context), width: 0.7),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (exportWhereOnPortal != null)
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.download_rounded, size: 15, color: accent),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'Куда разместить «Выгрузить»: $exportWhereOnPortal',
                            style: TextStyle(
                              fontSize: 11.5,
                              height: 1.35,
                              color: cs.onSurface.withAlpha(200),
                            ),
                          ),
                        ),
                      ],
                    ),
                  if (exportWhereOnPortal != null && importWhatFromPortal != null)
                    const SizedBox(height: 6),
                  if (importWhatFromPortal != null)
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.upload_file_rounded, size: 15, color: green),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'Что прикрепить в «Загрузить»: $importWhatFromPortal',
                            style: TextStyle(
                              fontSize: 11.5,
                              height: 1.35,
                              color: cs.onSurface.withAlpha(200),
                            ),
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed:
                    (busy || !canExport || !info.available ||
                            (info.kind == 'kvit' && !canImport))
                        ? null
                        : onExport,
                icon: exporting
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.download_rounded, size: 18),
                label: const Text('Выгрузить'),
              ),
              if (importable)
                OutlinedButton.icon(
                  onPressed:
                      (busy || !canImport || !info.available) ? null : onImport,
                  icon: importing
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.upload_file_rounded, size: 18),
                  label: const Text('Загрузить'),
                ),
              TextButton.icon(
                onPressed:
                    (busy || !canExport || !info.available) ? null : onBlank,
                icon: blanking
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.insert_drive_file_outlined, size: 18),
                label: const Text('Пустой'),
              ),
            ],
          ),
          if (!canExport || !canImport) ...[
            const SizedBox(height: 6),
            Text(
              !canExport && !canImport
                  ? 'Нет прав на обмен данными'
                  : (!canExport
                      ? 'Нет права на выгрузку'
                      : info.kind == 'kvit'
                          ? 'Для квитирования требуется право на загрузку извещений'
                          : 'Нет права на загрузку'),
              style:
                  TextStyle(fontSize: 11, color: cs.onSurface.withAlpha(140)),
            ),
          ],
        ],
      ),
    );
  }
}

/// Отдельный блок состояния привязанных шаблонов раздела 5 (M23):
/// чётко различает загрузку, пустой список и ошибку с индивидуальным повтором.
class _GisTemplatesStatusBox extends StatefulWidget {
  final int refreshToken;
  final Future<Map<String, dynamic>> Function() loader;
  final String emptyLabel;
  final Widget Function(BuildContext context, List<Map<String, dynamic>> templates)
      builder;

  const _GisTemplatesStatusBox({
    super.key,
    required this.refreshToken,
    required this.loader,
    required this.emptyLabel,
    required this.builder,
  });

  @override
  State<_GisTemplatesStatusBox> createState() => _GisTemplatesStatusBoxState();
}

class _GisTemplatesStatusBoxState extends State<_GisTemplatesStatusBox> {
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _templates = const [];
  int _reqId = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant _GisTemplatesStatusBox oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshToken != widget.refreshToken) {
      _load();
    }
  }

  Future<void> _load() async {
    final req = ++_reqId;
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final data = await widget.loader();
      if (!mounted || req != _reqId) return;
      final list = (data['templates'] as List? ?? const [])
          .whereType<Map>()
          .map((e) => e.cast<String, dynamic>())
          .toList();
      setState(() {
        _templates = list;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted || req != _reqId) return;
      setState(() {
        _loading = false;
        _error = ErrorMessageMapper.map(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (_loading) {
      return Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Row(
          children: [
            const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Проверка привязанных шаблонов…',
                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
              ),
            ),
          ],
        ),
      );
    }
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Icon(Icons.error_outline_rounded,
                size: 16, color: AppTheme.orange(context)),
            Text(
              'Не удалось проверить шаблоны: $_error',
              style: TextStyle(
                fontSize: 12,
                color: AppTheme.orange(context),
                fontWeight: FontWeight.w500,
              ),
            ),
            TextButton.icon(
              onPressed: _load,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              icon: const Icon(Icons.refresh_rounded, size: 15),
              label: const Text('Повторить'),
            ),
          ],
        ),
      );
    }
    if (_templates.isEmpty) {
      return Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Text(
          widget.emptyLabel,
          style: TextStyle(fontSize: 12, color: cs.onSurface.withAlpha(140)),
        ),
      );
    }
    return widget.builder(context, _templates);
  }
}
