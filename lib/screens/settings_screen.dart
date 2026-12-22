import 'package:universal_io/universal_io.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:dio/dio.dart';
import 'package:image_picker/image_picker.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../models/api_models.dart';
import '../models/organization_models.dart';
import '../models/location_models.dart';
import '../models/user_role.dart';
import '../models/permission_key.dart';
import '../providers/app_update_provider.dart';
import '../providers/auth_providers.dart';
import '../providers/map_providers.dart';
import '../providers/user_presence_provider.dart';
import '../widgets/user_profile_sheet.dart' show watchUserRemoval;
import '../providers/theme_provider.dart';
import '../providers/map_tile_provider.dart';
import '../services/boiler_house_service.dart';
import '../providers/connectivity_provider.dart';
import '../providers/offline_edit_permission.dart';
import '../services/offline_cache_service.dart';
import '../services/organization_service.dart';
import '../services/snapshot_pagination.dart';
import '../services/user_service.dart';
import '../services/avatar_cache_service.dart';
import '../services/base_api_service.dart';
import '../services/permission_service.dart';
import '../services/tenant_service.dart';
import '../services/full_dump_service.dart';
import '../services/installer_downloads.dart';
import '../services/data_sync_service.dart';
import '../services/print_service.dart';
import '../utils/app_legal_config.dart';
import '../utils/app_theme.dart';
import '../utils/media_permission_helper.dart';
import '../utils/realtime_screen_mixin.dart';
import '../utils/time_formatter.dart';
import '../widgets/user_avatar_widget.dart';
import '../widgets/create_user_sheet.dart';
import '../widgets/debt_backfill_dialog.dart';
import '../widgets/incident_ai_controls.dart';
import '../widgets/native_update_panel.dart';
import '../widgets/web_update_panel.dart';
import '../widgets/ios_ui.dart';
import '../widgets/organization_function_selector.dart';
import '../widgets/websocket_diagnostics_sheet.dart';
import 'accountant_help_screen.dart';
import 'accounts_list_screen.dart';
import 'accounts_mass_screen.dart';
import 'cashier_help_screen.dart';
import 'gis_contact_transfer_screen.dart';
import 'incident_ai_settings_screen.dart';
import 'action_log_list_screen.dart';
import 'permission_editor_screen.dart';
import 'profile_screen.dart';
import 'payment_documents_screen.dart';
import 'off_balance_screen.dart';
import 'data_import_screen.dart';
import 'import_center/import_center_screen.dart';
import 'import_xls_screen.dart';
import 'activity_monitor_screen.dart';
import 'gis_screen.dart';
import 'org_requisites_screen.dart';
import 'organizations_screen.dart';
import 'residents_management_screen.dart';
import 'dossier_review_queue_screen.dart';
import 'announcements_management_screen.dart';
import 'whatsapp_broadcast_screen.dart';
import '../services/resident_dossier_service.dart';
import 'tariffs_screen.dart';
import 'extra_services_screen.dart';
import 'billing_screen.dart';
import 'reports_screen.dart';
import 'ai_analytics_screen.dart';
import 'reports/payments_register_screen.dart';
import 'benefits_screen.dart';
import 'meters/meters_screen.dart';
import 'meters/meter_bulk_readings_screen.dart';
import 'debt_notices_screen.dart';
import 'subsidies_screen.dart';
import 'receipt_generation_screen.dart';
import 'archives_screen.dart';
import 'custom_report_screen.dart';
import 'audit_finance_screen.dart';
import 'address_book_screen.dart';
import 'address_compare_screen.dart';
import 'account_deletion_screen.dart';
import 'hidden_users_screen.dart';
import 'legal_info_screen.dart';
import 'management_company_list_screen.dart';
import '../widgets/logout_confirm.dart';
import '../providers/pending_count_provider.dart';
import '../providers/resident_registration_providers.dart';
import 'sync_queue_screen.dart';
import '../widgets/offline_guard.dart';
import 'settings/house_export_screen.dart';
import 'settings/settings_catalog.dart';
import 'settings/settings_ios_widgets.dart';
import 'settings/settings_category_screen.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  /// Если задан, открывает сразу отдельную страницу указанной категории
  /// (например, `'documents'` — «Документы и оплаты» из главного меню карты),
  /// сохраняя все её подгруппы, права и сервисные операции.
  final String? standaloneCategoryId;

  const SettingsScreen({super.key, this.standaloneCategoryId});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  final ScrollController _mainListScrollController = ScrollController();
  String _searchQuery = '';
  bool _isSearchFocused = false;

  /// Активная категория в двухколоночном режиме на широких экранах (macOS/iPad).
  String? _selectedCategoryId;
  String? _highlightedEntryId;
  bool _wasSplitView = false;
  bool _narrowDetailActive = false;

  @override
  void initState() {
    super.initState();
    _searchFocusNode.addListener(_onFocusChange);
  }

  void _onFocusChange() {
    if (mounted) {
      setState(() => _isSearchFocused = _searchFocusNode.hasFocus);
    }
  }

  Future<void> _openDebtBackfillFromSettings(BuildContext hostContext) async {
    final messenger = ScaffoldMessenger.of(hostContext);
    final greenColor = AppTheme.green(hostContext);
    DateTime anchor = DateTime(DateTime.now().year, DateTime.now().month, 1);

    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.get(
        '/tariffs/billing-periods',
        queryParameters: {'limit': 240, 'include_backfill': false},
      );
      if (resp.statusCode == 200 && resp.data is List && (resp.data as List).isNotEmpty) {
        final periods = (resp.data as List)
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        final picked = pickDefaultDebtBackfillAnchor(periods);
        if (picked != null) {
          anchor = picked;
        }
      }
    } catch (_) {
      // Fallback — текущий месяц; пользователь может сменить период прямо в диалоге.
    }

    if (!hostContext.mounted) return;
    final res = await showDebtBackfillDialog(
      hostContext,
      anchorPeriod: anchor,
      suggestedEarliestPeriod: anchor,
      locationName: 'Все дома',
    );
    if (res != null && mounted) {
      final accs = (res['accounts_processed'] as num?)?.toInt() ?? 0;
      final docs = (res['months_created'] as num?)?.toInt() ?? 0;
      messenger.showSnackBar(
        SnackBar(
          content: Text('Долг распределён: $accs ЛС, создано $docs расчётных ПД'),
          backgroundColor: greenColor,
        ),
      );
    }
  }

  Future<void> _showDefaultReceiptStyleDialog(BuildContext hostContext) async {
    final printSvc = ref.read(printServiceProvider);
    final loaded = await printSvc.loadPreferences();
    if (!hostContext.mounted) return;
    var selectedStyle = loaded.receiptStyle;
    var selectedLayout = loaded.receiptLayout;

    final saved = await showDialog<bool>(
      context: hostContext,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final accent = AppTheme.accent(ctx);
          return AlertDialog(
            title: const Row(
              children: [
                Icon(Icons.style_rounded, size: 22),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Вид чека по умолчанию',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
                  ),
                ),
              ],
            ),
            content: SizedBox(
              width: 460,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Выбранный стандарт будет автоматически открываться в окне печати каждого чека.',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: Theme.of(ctx).colorScheme.onSurface.withAlpha(165),
                      ),
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'Стандарт отображения чека',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 6),
                    for (final st in ReceiptDisplayStyle.values)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: InkWell(
                          onTap: () => setDialogState(() => selectedStyle = st),
                          borderRadius: BorderRadius.circular(12),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 9,
                            ),
                            decoration: BoxDecoration(
                              color: selectedStyle == st
                                  ? accent.withAlpha(24)
                                  : AppTheme.subtleFill(ctx),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: selectedStyle == st
                                    ? accent
                                    : AppTheme.glassBorder(ctx),
                                width: selectedStyle == st ? 1.5 : 0.8,
                              ),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  selectedStyle == st
                                      ? Icons.star_rounded
                                      : Icons.radio_button_unchecked_rounded,
                                  size: 18,
                                  color: selectedStyle == st
                                      ? accent
                                      : Theme.of(ctx).colorScheme.onSurface.withAlpha(120),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Text(
                                            st.label,
                                            style: const TextStyle(
                                              fontSize: 13.5,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                          const SizedBox(width: 6),
                                          Text(
                                            st.standardRef,
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w600,
                                              color: accent,
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        st.subtitle,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: Theme.of(ctx)
                                              .colorScheme
                                              .onSurface
                                              .withAlpha(160),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    const SizedBox(height: 10),
                    const Text(
                      'Формат бумаги по умолчанию',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final lay in ReceiptPrintLayout.values)
                          ChoiceChip(
                            selected: selectedLayout == lay,
                            label: Text(lay.label, style: const TextStyle(fontSize: 12)),
                            visualDensity: VisualDensity.compact,
                            onSelected: (_) =>
                                setDialogState(() => selectedLayout = lay),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('Отмена'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(ctx).pop(true),
                child: const Text('Сохранить по умолчанию'),
              ),
            ],
          );
        },
      ),
    );

    if (saved == true) {
      final clampedSector =
          loaded.receiptSector.clamp(1, selectedLayout.maxSectors);
      await printSvc.savePreferences(
        loaded.copyWith(
          receiptStyle: selectedStyle,
          receiptLayout: selectedLayout,
          receiptSector: clampedSector,
        ),
      );
      if (hostContext.mounted) {
        ScaffoldMessenger.of(hostContext).showSnackBar(
          SnackBar(
            content: Text(
              'По умолчанию: ${selectedStyle.label} (${selectedLayout.label})',
            ),
            backgroundColor: AppTheme.green(hostContext),
          ),
        );
      }
    }
  }

  @override
  void dispose() {
    _searchFocusNode.removeListener(_onFocusChange);
    _searchFocusNode.dispose();
    _searchController.dispose();
    _mainListScrollController.dispose();
    super.dispose();
  }

  Future<void> _confirmDeleteAllDocs(BuildContext hostContext) async {
    final confirmed = await showIosConfirmDialog(
      hostContext,
      title: 'Удалить ВСЕ документы?',
      message: 'Будут удалены ВСЕ платёжные документы и кассирские операции. '
          'Это действие необратимо!\n\n'
          'После удаления загрузите данные заново через Импорт XLS.',
      confirmLabel: 'УДАЛИТЬ ВСЁ',
      isDestructive: true,
      icon: Icons.warning_amber_rounded,
    );
    if (!confirmed || !hostContext.mounted) return;

    try {
      final dio = ref.read(dioProvider);
      final resp = await dio.delete('/payment-documents/delete-all',
          queryParameters: {'confirm': 'YES'});
      final data = resp.data as Map<String, dynamic>? ?? {};
      await ref.read(dataSyncServiceProvider).performSystemReload(
        scopes: const ['payment_document', 'cashier_operation'],
      );
      if (hostContext.mounted) {
        ScaffoldMessenger.of(hostContext).showSnackBar(SnackBar(
          content: Text(
              '🗑️ Удалено: ${data['deleted_documents'] ?? 0} документов, ${data['deleted_operations'] ?? 0} операций'),
          backgroundColor: AppTheme.green(hostContext),
        ));
      }
    } catch (e) {
      if (hostContext.mounted) {
        ScaffoldMessenger.of(hostContext).showSnackBar(SnackBar(
          content: Text('❌ Ошибка: $e'),
          backgroundColor: AppTheme.red(hostContext),
        ));
      }
    }
  }

  /// Пересчёт заявленных периодов оплаты у исторических операций.
  ///
  /// Сначала предпросмотр (`apply=false`) — сервер возвращает список того,
  /// что будет изменено. Запись только после подтверждения: журнал кассира
  /// учётный, «применить вслепую» здесь недопустимо.
  Future<void> _fixDeclaredPeriods(BuildContext hostContext) async {
    final dio = ref.read(dioProvider);

    // ── Шаг 1: предпросмотр ──
    showDialog(
      context: hostContext,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );

    Map<String, dynamic> preview;
    try {
      final resp = await dio.post(
        '/payment-documents/operations/fix-declared-periods',
        data: {'apply': false},
      );
      preview = (resp.data as Map).cast<String, dynamic>();
    } catch (e) {
      if (hostContext.mounted) Navigator.pop(hostContext);
      if (hostContext.mounted) {
        ScaffoldMessenger.of(hostContext).showSnackBar(SnackBar(
          content: Text('❌ Не удалось проверить: ${_dioMessage(e)}'),
          backgroundColor: AppTheme.red(hostContext),
        ));
      }
      return;
    }
    if (hostContext.mounted) Navigator.pop(hostContext);
    if (!hostContext.mounted) return;

    final found = (preview['found'] as num?)?.toInt() ?? 0;
    final accounts = (preview['accounts_affected'] as num?)?.toInt() ?? 0;
    final items = (preview['items'] as List? ?? []).cast<Map<String, dynamic>>();

    if (found == 0) {
      ScaffoldMessenger.of(hostContext).showSnackBar(SnackBar(
        content: const Text('✅ Все периоды оплаты соответствуют зачёту — править нечего'),
        backgroundColor: AppTheme.green(hostContext),
      ));
      return;
    }

    // ── Шаг 2: показываем КАЖДУЮ правку и просим подтверждение ──
    final confirmed = await showDialog<bool>(
      context: hostContext,
      builder: (ctx) => AlertDialog(
        backgroundColor: Theme.of(ctx).colorScheme.surface,
        title: Row(children: [
          Icon(Icons.rule, color: AppTheme.orange(ctx), size: 26),
          const SizedBox(width: 8),
          Expanded(
            child: Text('Пересчёт периодов',
                style: TextStyle(
                    color: Theme.of(ctx).colorScheme.onSurface, fontSize: 18)),
          ),
        ]),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Найдено операций с периодом, который не подтверждён '
                'фактическим зачётом: $found (по $accounts лиц. счетам).\n\n'
                'Период будет заменён на месяцы, которые платёж реально '
                'закрыл. Отмена изменений возможна только вручную.',
                style: TextStyle(
                    color: Theme.of(ctx).colorScheme.onSurface.withAlpha(180),
                    fontSize: 13),
              ),
              const SizedBox(height: 12),
              Flexible(
                child: Container(
                  constraints: const BoxConstraints(maxHeight: 280),
                  decoration: BoxDecoration(
                    color: Theme.of(ctx).colorScheme.surfaceContainerHighest
                        .withAlpha(70),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: items.length,
                    itemBuilder: (_, i) {
                      final it = items[i];
                      final amount = (it['amount'] as num?)?.toDouble() ?? 0;
                      return Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 6),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'ЛС #${it['account_id']} · '
                              '${amount.toStringAsFixed(2)} ₽ · '
                              '${it['payment_date'] ?? '—'}',
                              style: TextStyle(
                                  fontSize: 11,
                                  color: Theme.of(ctx)
                                      .colorScheme
                                      .onSurface
                                      .withAlpha(140)),
                            ),
                            Text(
                              '${it['old_label']}  →  ${it['new_label']}',
                              style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: Theme.of(ctx).colorScheme.onSurface),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Применить ($found)',
                style: TextStyle(
                    color: AppTheme.orange(ctx), fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
    if (confirmed != true || !hostContext.mounted) return;

    // ── Шаг 3: применяем ──
    showDialog(
      context: hostContext,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );
    try {
      final resp = await dio.post(
        '/payment-documents/operations/fix-declared-periods',
        data: {'apply': true},
      );
      final data = (resp.data as Map).cast<String, dynamic>();
      if (hostContext.mounted) Navigator.pop(hostContext);
      if (!hostContext.mounted) return;

      final changed = (data['changed'] as num?)?.toInt() ?? 0;
      final problems = (data['problems'] as List? ?? []).length;
      ScaffoldMessenger.of(hostContext).showSnackBar(SnackBar(
        content: Text(problems == 0
            ? '🔧 Исправлено операций: $changed'
            : '🔧 Исправлено: $changed. Без точного периода осталось: $problems '
                '(платежи в аванс или входящий долг)'),
        backgroundColor: AppTheme.green(hostContext),
        duration: const Duration(seconds: 5),
      ));
    } catch (e) {
      if (hostContext.mounted) Navigator.pop(hostContext);
      if (hostContext.mounted) {
        ScaffoldMessenger.of(hostContext).showSnackBar(SnackBar(
          content: Text('❌ Ошибка: ${_dioMessage(e)}'),
          backgroundColor: AppTheme.red(hostContext),
        ));
      }
    }
  }

  /// Текст ошибки от сервера, а не обобщённое «invalid status code».
  String _dioMessage(Object e) {
    if (e is DioException) {
      final data = e.response?.data;
      if (data is Map && data['detail'] != null) return data['detail'].toString();
      return e.message ?? e.toString();
    }
    return e.toString();
  }

  Future<void> _handleLogout() async {
    // OFFLINE: предупреждает, если есть неотправленные изменения.
    final confirmed = await confirmLogout(context, ref);

    if (confirmed == true && mounted) {
      await ref.read(authProvider.notifier).logout();
      if (mounted) Navigator.pop(context);
    }
  }

  Future<void> _handleFullSync(BuildContext hostContext) async {
    // Старая копия и локальные правки нужны и при обрыве во время загрузки.
    // Экран очереди показывает прогресс того же процесса, что и автообновление.
    _pushScreen(hostContext, const SyncQueueScreen());
    if (ref.read(isOfflineProvider) || !ref.read(canReadOfflineProvider)) return;
    await ref.read(offlineCacheServiceProvider).warmCache(force: true);
  }

  Future<void> _handleFullServerDump(BuildContext hostContext) async {
    showDialog(
      context: hostContext,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: Theme.of(ctx).colorScheme.surface,
        content: Row(
          children: [
            CircularProgressIndicator(color: AppTheme.accent(ctx)),
            const SizedBox(width: 24),
            Expanded(
              child: Text(
                'Формирование и проверка 100% дампа БД сервера…',
                style: TextStyle(color: Theme.of(ctx).colorScheme.onSurface),
              ),
            ),
          ],
        ),
      ),
    );

    try {
      final res = await ref
          .read(fullDumpServiceProvider)
          .downloadAndExportServerFullDump(includeMedia: true);
      if (hostContext.mounted) {
        Navigator.pop(hostContext);
        final summary = [
          if (res.tablesCount != null) 'таблиц: ${res.tablesCount}',
          if (res.totalRows != null) 'строк: ${res.totalRows}',
          if (res.mediaFilesCount != null) 'медиа: ${res.mediaFilesCount}',
        ].join(' · ');
        ScaffoldMessenger.of(hostContext).showSnackBar(
          SnackBar(
            content: Text(
              summary.isEmpty
                  ? 'Полный дамп сервера выгружен: ${res.fileName}'
                  : 'Полный дамп сервера выгружен ($summary)',
            ),
            backgroundColor: AppTheme.green(hostContext),
          ),
        );
      }
    } catch (e) {
      if (hostContext.mounted) {
        Navigator.pop(hostContext);
        ScaffoldMessenger.of(hostContext).showSnackBar(
          SnackBar(
            content: Text('Ошибка выгрузки дампа: $e'),
            backgroundColor: AppTheme.red(hostContext),
          ),
        );
      }
    }
  }

  Future<void> _handleLocalDatabaseDump(BuildContext hostContext) async {
    showDialog(
      context: hostContext,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: Theme.of(ctx).colorScheme.surface,
        content: Row(
          children: [
            CircularProgressIndicator(color: AppTheme.accent(ctx)),
            const SizedBox(width: 24),
            Expanded(
              child: Text(
                kIsWeb
                    ? 'Сборка и проверка локального JSON-архива БД…'
                    : 'Снятие и проверка локального дампа SQLite…',
                style: TextStyle(color: Theme.of(ctx).colorScheme.onSurface),
              ),
            ),
          ],
        ),
      ),
    );

    try {
      final artifact =
          await ref.read(fullDumpServiceProvider).exportLocalDatabaseDump();
      if (hostContext.mounted) {
        Navigator.pop(hostContext);
        final tables = artifact.manifest['tables_count'] ?? 0;
        final rows = artifact.manifest['total_rows'] ?? 0;
        ScaffoldMessenger.of(hostContext).showSnackBar(
          SnackBar(
            content: Text(
              'Локальный дамп проверен и выгружен (таблиц: $tables, строк: $rows)',
            ),
            backgroundColor: AppTheme.green(hostContext),
          ),
        );
      }
    } catch (e) {
      if (hostContext.mounted) {
        Navigator.pop(hostContext);
        ScaffoldMessenger.of(hostContext).showSnackBar(
          SnackBar(
            content: Text('Ошибка локального дампа: $e'),
            backgroundColor: AppTheme.red(hostContext),
          ),
        );
      }
    }
  }

  String _fullUserName(APIUserResponse user) {
    final parts = [user.lastName, user.firstName, user.middleName]
        .where((s) => s != null && s.trim().isNotEmpty)
        .map((s) => s!.trim())
        .toList();
    if (parts.isNotEmpty) return parts.join(' ');
    if (user.fullName?.trim().isNotEmpty == true) return user.fullName!.trim();
    return user.username;
  }

  String _themeLabel(ThemePreference pref) {
    switch (pref) {
      case ThemePreference.system:
        return 'Система';
      case ThemePreference.light:
        return 'Светлая';
      case ThemePreference.dark:
        return 'Тёмная';
    }
  }

  void _pushScreen(BuildContext hostContext, Widget screen) {
    Navigator.push(
      hostContext,
      MaterialPageRoute(builder: (_) => screen),
    );
  }

  /// Строит единое дерево категорий, подкатегорий и пунктов настроек с учётом
  /// текущих прав пользователя, темы и статуса очереди синхронизации.
  List<SettingsCategory> _buildCatalog(BuildContext hostContext, WidgetRef r) {
    final organizationName = r.watch(currentUserProvider).asData?.value.organizationName;
    final updateVersion = r.watch(appUpdateVersionProvider);
    final perms = r.watch(permissionStateProvider);
    final summary = r.watch(syncQueueSummaryProvider);
    final counts = summary.counts;
    final syncStatus = summary.hasError
        ? 'Не удалось проверить очередь'
        : summary.loading
            ? 'Проверяем очередь…'
            : null;
    final currentTheme = r.watch(themeControllerProvider);

    final canAccountRead = perms.hasPermission(PermissionKey.accountRead);
    final canAccountCreate = perms.hasPermission(PermissionKey.accountCreate);
    final canAccountUpdate = perms.hasPermission(PermissionKey.accountUpdate);
    final canAccountImport = perms.hasPermission(PermissionKey.accountImport);
    final canDataExport = perms.hasPermission(PermissionKey.dataExport);
    final canDataImport = perms.hasPermission(PermissionKey.dataImport);
    final canUserRead = perms.hasPermission(PermissionKey.userRead);
    final canResidentRead = perms.hasPermission(PermissionKey.residentRead);
    final pendingResidentRegistrationsCount = canResidentRead
        ? (r.watch(pendingResidentRegistrationsCountProvider).value ?? 0)
        : 0;
    final canDossierRead = perms.hasPermission(PermissionKey.residentDossierRead);
    final pendingDossiersCount = canDossierRead
        ? (r.watch(pendingDossiersCountProvider).value ?? 0)
        : 0;
    final canAnnouncementRead = perms.hasPermission(PermissionKey.announcementRead);
    final canLocationRead = perms.hasPermission(PermissionKey.savedLocationRead);
    final canMcRead = perms.hasPermission(PermissionKey.managementCompanyRead);
    final canMeterRead = perms.hasPermission(PermissionKey.meterRead);
    final isSuperadmin = TenantService.isSuperadmin;
    final isAdmin = perms.isAdmin;
    final orgFunction = r.watch(currentOrganizationFunctionProvider);
    final hasRso = orgFunction.hasRso;
    final canAnalyze = canOpenAiAnalytics(perms, hasUk: orgFunction.hasUk, hasRso: hasRso);
    final canChangeOrgFunction = isAdmin || isSuperadmin;

    final categories = <SettingsCategory>[
      // ── Группа 0: Рабочие модули ЖКХ ──────────────────────────────────
      SettingsCategory(
        id: 'billing',
        title: 'Биллинг и начисления',
        shortSummary: 'Тарифы, начисления, квитанции, архив',
        introDescription:
            'Настраивайте тарифы и доп. услуги, запускайте массовые начисления, '
            'печатайте квитанции и храните помесячные архивы.',
        icon: Icons.calculate_rounded,
        color: const Color(0xFFFF9500),
        secondaryColor: const Color(0xFFE86A00),
        groupIndex: 0,
        subgroups: [
          SettingsSubgroup(
            title: 'Тарифы и услуги',
            footer: 'Базовые тарифы ЖКУ и подключаемые дополнительные услуги.',
            entries: [
              SettingsEntry(
                id: 'tariffs',
                title: 'Тарифы',
                subtitle: 'Отопление, ГВС, содержание, ТБО, ОДН и нормативы',
                icon: Icons.price_change_outlined,
                iconColor: Colors.deepOrange,
                keywords: const [
                  'тариф', 'цены', 'ставка', 'отопление', 'гвс', 'тбо', 'одн', 'норматив',
                ],
                onTap: () => _pushScreen(hostContext, const TariffsScreen()),
              ),
              SettingsEntry(
                id: 'extra_services',
                title: 'Дополнительные услуги',
                subtitle: 'Автостоянка, видеонаблюдение, домофон и подключение к Л/С',
                icon: Icons.add_business_outlined,
                iconColor: Colors.indigo,
                keywords: const [
                  'доп услуги', 'дополнительные', 'автостоянка', 'видеонаблюдение', 'домофон', 'справочник',
                ],
                onTap: () => _pushScreen(hostContext, const ExtraServicesScreen()),
              ),
            ],
          ),
          SettingsSubgroup(
            title: 'Расчёт и печать',
            footer: 'Ежемесячный расчёт сумм, печать квитанций и просмотр прошлых периодов.',
            entries: [
              SettingsEntry(
                id: 'billing_run',
                title: 'Начисления',
                subtitle: 'Массовое начисление по тарифам, закрытие периодов и разбивка долга',
                icon: Icons.calculate_outlined,
                iconColor: Colors.purple,
                keywords: const [
                  'начислить', 'расчет', 'биллинг', 'месяц', 'период', 'массовое',
                  'разбивка', 'разбить', 'распределить долг', 'закрыть период', 'удалить месяцы',
                ],
                onTap: () => _pushScreen(hostContext, const BillingScreen()),
              ),
              SettingsEntry(
                id: 'debt_backfill',
                title: 'Распределить долг по месяцам',
                subtitle: 'Разбивка входящей задолженности по прошлым месяцам с проверкой тарифов',
                icon: Icons.auto_fix_high_rounded,
                iconColor: AppTheme.systemIndigo,
                keywords: const [
                  'разбить по месяцам', 'разбить', 'разбивка', 'распределить долг',
                  'распределить', 'входящая задолженность', 'входящий долг',
                  'по месяцам', 'долг', 'тариф', 'xls', 'baosna', 'bd9gisto', 'чеки',
                ],
                onTap: () => _openDebtBackfillFromSettings(hostContext),
              ),
              SettingsEntry(
                id: 'receipts',
                title: 'Квитанции',
                subtitle: 'Формирование и массовая печать квитанций ЖКУ',
                icon: Icons.receipt_long_rounded,
                iconColor: Colors.teal,
                keywords: const [
                  'квитанция', 'печать', 'pdf', 'счет', 'qr', 'чек', 'платежка',
                ],
                onTap: () => _pushScreen(hostContext, const ReceiptGenerationScreen()),
              ),
              SettingsEntry(
                id: 'receipt_default_style',
                title: 'Вид чека по умолчанию',
                subtitle: 'Стандарт чека (Подробный, Компактный, ЕПД 43/пр, ПД-4, 54-ФЗ) и формат бумаги',
                icon: Icons.style_rounded,
                iconColor: Colors.green,
                keywords: const [
                  'вид чека', 'стандарт', 'по умолчанию', 'чек', 'пд-4', 'епд', '54-фз', 'компактный', 'подробный',
                ],
                onTap: () => _showDefaultReceiptStyleDialog(hostContext),
              ),
              SettingsEntry(
                id: 'archives',
                title: 'Архив начислений',
                subtitle: 'Помесячные архивы, просмотр истории и экспорт',
                icon: Icons.archive_rounded,
                iconColor: Colors.blueGrey,
                keywords: const [
                  'архив', 'история', 'прошлые месяцы', 'экспорт', 'периоды',
                ],
                onTap: () => _pushScreen(
                  hostContext,
                  const OfflineGuard(feature: 'Архивы', child: ArchivesScreen()),
                ),
              ),
            ],
          ),
          SettingsSubgroup(
            title: 'Реквизиты',
            entries: [
              SettingsEntry(
                id: 'org_requisites',
                title: 'Реквизиты организаций',
                subtitle: 'БИК, расчётный счёт, ИНН, КПП и банковские данные',
                icon: Icons.account_balance_outlined,
                iconColor: Colors.indigo,
                keywords: const [
                  'реквизиты', 'инн', 'кпп', 'бик', 'банк', 'расчетный счет', 'организация',
                ],
                onTap: () => _pushScreen(hostContext, const OrgRequisitesScreen()),
              ),
            ],
          ),
          SettingsSubgroup(
            title: 'Инструкции',
            entries: [
              SettingsEntry(
                id: 'cashier_help',
                title: 'Инструкция кассира',
                subtitle: 'Приём оплаты, чеки и отмена операций',
                icon: Icons.point_of_sale_rounded,
                iconColor: Colors.teal,
                keywords: const ['касса', 'чек', 'помощь', 'офлайн'],
                onTap: () => _pushScreen(hostContext, const CashierHelpScreen()),
              ),
              SettingsEntry(
                id: 'accountant_help',
                title: 'Инструкция бухгалтера (начисления, ПУ, нормативы и ГИС)',
                subtitle: 'Пошаговое руководство для УК и РСО. Доступно без интернета',
                icon: Icons.menu_book_rounded,
                iconColor: AppTheme.systemIndigo,
                keywords: const [
                  'помощь', 'офлайн', 'ипу', 'одпу', 'счётчики', 'тарифы',
                  'перерасчёт', 'квитанции', 'квитирование', 'жкх',
                ],
                onTap: () => openAccountantHelp(hostContext),
              ),
            ],
          ),
        ],
      ),

      SettingsCategory(
        id: 'documents',
        title: 'Документы и оплаты',
        shortSummary: 'Платёжки, дисциплина, XLS, аудит',
        introDescription:
            'Все платёжные документы по лицевым счетам, контроль платёжной '
            'дисциплины, импорт из Excel и журнал финансовых операций.',
        icon: Icons.receipt_long_rounded,
        color: const Color(0xFF5856D6),
        secondaryColor: const Color(0xFF3F3CC4),
        groupIndex: 0,
        subgroups: [
          SettingsSubgroup(
            title: 'Учёт и контроль',
            footer: 'Отслеживание оплат, должников и полная история правок.',
            entries: [
              SettingsEntry(
                id: 'payment_documents',
                title: 'Платёжные документы',
                subtitle: 'Просмотр начислений, оплат и долгов по лицевым счетам',
                icon: Icons.receipt_long_outlined,
                iconColor: Colors.deepPurple,
                keywords: const [
                  'платежные документы', 'пд', 'долги', 'оплаты', 'касса', 'л/с', 'сальдо', 'деньги',
                ],
                onTap: () => _pushScreen(hostContext, const PaymentDocumentsScreen()),
              ),
              SettingsEntry(
                id: 'off_balance',
                title: 'Снятые с баланса',
                subtitle: orgFunction.isRsoOnly
                    ? 'Дома без котельной и другие снятые дома, их лицевые счета и долги'
                    : 'Отдельный список снятых домов, их лицевых счетов и старых долгов',
                icon: Icons.domain_disabled_rounded,
                iconColor: Colors.blueGrey,
                keywords: [
                  'снятые с баланса', 'снят с баланса', 'снесен', 'снесенные', 'выбывшие', 'архив домов', 'долги',
                  if (hasRso) ...['без котельной', 'назначить котельную', 'без привязки'],
                ],
                onTap: () => _pushScreen(
                  hostContext,
                  const OfflineGuard(
                    feature: 'Снятые с баланса',
                    child: OffBalanceScreen(),
                  ),
                ),
              ),
              SettingsEntry(
                id: 'activity_monitor',
                title: 'Монитор активности',
                subtitle: 'Кто платит стабильно, а кто злостный неплательщик',
                icon: Icons.monitor_heart_outlined,
                iconColor: AppTheme.red(hostContext),
                keywords: const [
                  'монитор', 'дисциплина', 'злостные', 'неплательщики', 'должники', 'обещания', 'долги',
                ],
                onTap: () => _pushScreen(
                  hostContext,
                  const OfflineGuard(
                    feature: 'Монитор активности',
                    child: ActivityMonitorScreen(),
                  ),
                ),
              ),
              SettingsEntry(
                id: 'audit_finance',
                title: 'Аудит операций',
                subtitle: 'История изменений лицевых счетов и платёжных документов',
                icon: Icons.history_edu_rounded,
                iconColor: Colors.amber.shade700,
                keywords: const [
                  'аудит', 'история', 'журнал', 'кассир', 'операции', 'изменения', 'кто поменял',
                ],
                onTap: () => _pushScreen(
                  hostContext,
                  const OfflineGuard(
                    feature: 'Аудит финансов',
                    child: AuditFinanceScreen(),
                  ),
                ),
              ),
            ],
          ),
          if (canDataImport || canAccountImport)
            SettingsSubgroup(
              title: 'Загрузка из таблиц',
              entries: [
                SettingsEntry(
                  id: 'import_xls',
                  title: 'Импорт начислений XLS',
                  subtitle: 'Загрузка лицевых счетов и платёжных документов из Excel',
                  icon: Icons.file_upload_outlined,
                  iconColor: Colors.teal,
                  keywords: const [
                    'импорт xls', 'xls', 'xlsx', 'excel', 'эксель', 'таблица', 'импорт', 'начисления', 'загрузить файл',
                  ],
                  onTap: () => _pushScreen(
                    hostContext,
                    const OfflineGuard(feature: 'Импорт', child: ImportXlsScreen()),
                  ),
                ),
              ],
            ),
          if (canAccountUpdate || canAccountCreate)
            SettingsSubgroup(
              title: 'Обслуживание базы',
              footer: 'Сервисные операции с журналом кассира и документами.',
              entries: [
                if (canAccountUpdate)
                  SettingsEntry(
                    id: 'fix_declared_periods',
                    title: 'Пересчитать периоды оплаты',
                    subtitle: 'Исправляет «Оплачено за» в чеках прошлых платежей',
                    icon: Icons.rule_rounded,
                    iconColor: Colors.amber.shade700,
                    showChevron: false,
                    keywords: const [
                      'пересчет', 'периоды', 'чеки', 'оплачено за', 'исправить', 'касса',
                    ],
                    onTap: () => _fixDeclaredPeriods(hostContext),
                  ),
                if (canAccountCreate)
                  SettingsEntry(
                    id: 'delete_all_docs',
                    title: 'Удалить все документы',
                    subtitle: 'Полная очистка платёжных документов и операций',
                    icon: Icons.delete_forever_rounded,
                    iconColor: AppTheme.red(hostContext),
                    isDestructive: true,
                    showChevron: false,
                    keywords: const [
                      'удалить', 'очистить', 'сбросить', 'все документы',
                    ],
                    onTap: () => _confirmDeleteAllDocs(hostContext),
                  ),
              ],
            ),
        ],
      ),

      SettingsCategory(
        id: 'subscribers',
        title: 'Абоненты и льготы',
        shortSummary: 'Л/С, льготы, субсидии, счётчики, претензии',
        introDescription:
            'Массовое создание лицевых счетов, назначение льгот и субсидий, '
            'ввод показаний счётчиков и работа с задолженностью.',
        icon: Icons.card_giftcard_rounded,
        color: const Color(0xFF30D158),
        secondaryColor: const Color(0xFF1F9D42),
        groupIndex: 0,
        subgroups: [
          if (canAccountRead || canAccountCreate)
            SettingsSubgroup(
              title: 'Лицевые счета',
              footer: 'Счета и изменения без сети сохраняются на этом устройстве до синхронизации.',
              entries: [
                if (canAccountRead)
                  SettingsEntry(
                    id: 'accounts_list',
                    title: 'Лицевые счета',
                    subtitle: 'Просмотр, поиск, создание и редактирование всех лицевых счетов',
                    icon: Icons.people_rounded,
                    iconColor: AppTheme.accent(hostContext),
                    keywords: const [
                      'лицевые счета', 'л/с', 'счета', 'абоненты', 'квартиры', 'фио', 'офлайн',
                    ],
                    onTap: () => _pushScreen(hostContext, const AccountsListScreen()),
                  ),
                if (GisContactTransferScreen.available(r))
                  SettingsEntry(
                    id: 'gis_contact_transfer',
                    title: 'Телефоны из ГИС ЖКХ',
                    subtitle: 'Перенос телефонов и ФИО заявителей по точному адресу и квартире',
                    icon: Icons.import_export_rounded,
                    iconColor: AppTheme.accent(hostContext),
                    keywords: const [
                      'телефоны', 'контакты', 'жильцы', 'адрес', 'квартира', 'абоненты', 'фио', 'заявитель',
                      'гис жкх', 'инциденты', 'обращения', 'импорт', 'экспорт', 'csv', 'zip',
                    ],
                    onTap: () => _pushScreen(hostContext, const GisContactTransferScreen()),
                  ),
                if (canAccountCreate)
                  SettingsEntry(
                    id: 'accounts_mass',
                    title: 'Лицевые счета по квартирам',
                    subtitle: hasRso
                        ? 'Массовое создание сразу по домам котельных или из таблицы'
                        : 'Массовое создание сразу по домам или из таблицы',
                    icon: Icons.playlist_add_rounded,
                    iconColor: Colors.indigo,
                    keywords: const [
                      'лицевые счета', 'л/с', 'квартиры', 'массовое создание', 'абоненты',
                    ],
                    onTap: () => _pushScreen(
                      hostContext,
                      const OfflineGuard(
                        feature: 'Лицевые счета по квартирам',
                        child: AccountsMassScreen(),
                      ),
                    ),
                  ),
              ],
            ),
          SettingsSubgroup(
            title: 'Льготы, субсидии и счётчики',
            entries: [
              SettingsEntry(
                id: 'benefits',
                title: 'Льготы',
                subtitle: 'Назначение льгот по категориям (ветераны, инвалиды и др.)',
                icon: Icons.card_giftcard_rounded,
                iconColor: Colors.teal,
                keywords: const [
                  'льготы', 'скидки', 'ветеран', 'инвалид', 'многодетные',
                ],
                onTap: () => _pushScreen(hostContext, const BenefitsScreen()),
              ),
              SettingsEntry(
                id: 'subsidies',
                title: 'Субсидии',
                subtitle: 'Назначение и учёт субсидий абонентов',
                icon: Icons.monetization_on_rounded,
                iconColor: Colors.deepPurple,
                keywords: const [
                  'субсидии', 'компенсации', 'помощь', 'соцзащита',
                ],
                onTap: () => _pushScreen(hostContext, const SubsidiesScreen()),
              ),
              if (canMeterRead)
                SettingsEntry(
                  id: 'meter_readings',
                  title: 'Приборы учёта и показания',
                  subtitle: 'Реестр ИПУ и ОДПУ, поверки, замены и обмен с ГИС ЖКХ',
                  icon: Icons.speed_rounded,
                  iconColor: AppTheme.orange(hostContext),
                  keywords: const [
                    'счетчики', 'показания', 'ипу', 'одпу', 'приборы учета',
                    'поверка', 'гис', 'вода', 'газ', 'свет', 'электричество',
                  ],
                  onTap: () => _pushScreen(hostContext, const MetersScreen()),
                ),
              if (canMeterRead)
                SettingsEntry(
                  id: 'meter_bulk_readings',
                  title: 'Ведомость показаний',
                  subtitle: 'Массовый ввод показаний по дому за месяц и баланс ОДПУ vs ИПУ',
                  icon: Icons.table_chart_outlined,
                  iconColor: Colors.teal,
                  keywords: const [
                    'ведомость', 'показания', 'счетчики', 'одпу', 'баланс', 'обход',
                  ],
                  onTap: () => _pushScreen(
                    hostContext,
                    const MeterBulkReadingsScreen(),
                  ),
                ),
            ],
          ),
          SettingsSubgroup(
            title: 'Работа с должниками',
            entries: [
              SettingsEntry(
                id: 'debt_notices',
                title: 'Уведомления о задолженности',
                subtitle: 'Формирование претензий и досудебных уведомлений должникам',
                icon: Icons.mail_outline_rounded,
                iconColor: AppTheme.red(hostContext),
                keywords: const [
                  'уведомления', 'претензии', 'долги', 'должники', 'суд', 'досудебное', 'письма',
                ],
                onTap: () => _pushScreen(hostContext, const DebtNoticesScreen()),
              ),
            ],
          ),
        ],
      ),

      if (perms.hasReportAccess || canAnalyze)
        SettingsCategory(
          id: 'analytics',
          title: perms.hasReportAccess ? 'Отчёты и аналитика' : 'ИИ-аналитика',
          shortSummary: perms.hasReportAccess ? 'ИИ-аналитика, реестры, конструктор отчётов' : 'Сводки по доступным направлениям',
          introDescription:
              'Выбирайте доступные отчёты и период, проверяйте показатели и сохраняйте сводки в PDF.',
          icon: Icons.assessment_rounded,
          color: const Color(0xFF0A84FF),
          secondaryColor: const Color(0xFF0055CC),
          groupIndex: 0,
          subgroups: [
            if (canAnalyze)
              SettingsSubgroup(
                title: 'Аналитика',
                entries: [
                  SettingsEntry(
                    id: 'ai_analytics',
                    title: 'ИИ-аналитика',
                    subtitle: 'Сводки по направлениям с выводами и рекомендациями',
                    icon: Icons.auto_awesome_rounded,
                    iconColor: AppTheme.systemIndigo,
                    keywords: const [
                      'ии', 'поиск', 'аналитика', 'сводка руководителя', 'начисления',
                      'жалобы', 'поверки', 'эффективность', 'рейтинг домов', 'план работ',
                      'pulse ai', 'помощник', 'голос', 'прогноз', 'служебная записка',
                    ],
                    onTap: () => _pushScreen(
                      hostContext,
                      const OfflineGuard(feature: 'ИИ-аналитика', child: AiAnalyticsScreen()),
                    ),
                  ),
                ],
              ),
            if (perms.hasReportAccess)
            SettingsSubgroup(
              title: 'Финансовые отчёты',
              footer: 'Доступен экспорт готовых отчётов в PDF, Excel и CSV.',
              entries: [
                SettingsEntry(
                  id: 'reports',
                  title: 'Реестры и отчёты',
                  subtitle: 'Оборотные ведомости, старение долгов, списки неплательщиков',
                  icon: Icons.assessment_outlined,
                  iconColor: Colors.blueGrey,
                  keywords: const [
                    'отчеты', 'реестры', 'оборотная ведомость', 'собираемость', 'динамика', 'долги', 'pdf', 'excel',
                  ],
                  onTap: () => _pushScreen(
                    hostContext,
                    const OfflineGuard(feature: 'Отчёты', child: ReportsScreen()),
                  ),
                ),
                SettingsEntry(
                  id: 'custom_reports',
                  title: 'Конструктор отчётов',
                  subtitle: 'Соберите нужные блоки аналитики, графики и сводки',
                  icon: Icons.auto_graph_rounded,
                  iconColor: Colors.deepPurple,
                  keywords: const [
                    'конструктор', 'аналитика', 'сводка', 'графики', 'касса', 'парето', 'csv',
                  ],
                  onTap: () => _pushScreen(
                    hostContext,
                    const OfflineGuard(
                      feature: 'Конструктор отчётов',
                      child: CustomReportScreen(),
                    ),
                  ),
                ),
              ],
            ),
            if (perms.hasReportAccess)
            SettingsSubgroup(
              title: 'Реестры и отчёты',
              entries: [
                SettingsEntry(
                  id: 'report_turnover',
                  title: 'Оборотная ведомость',
                  subtitle: 'Сальдо, начисления, перерасчёты, оплаты и сверка по активным услугам',
                  icon: Icons.table_chart_outlined,
                  iconColor: AppTheme.accent(hostContext),
                  searchOnly: true,
                  keywords: const [
                    'оборотная ведомость', 'оборотка', 'ведомость', 'сальдо', 'начисления', 'перерасчеты', 'сверка', 'отчет', 'финансовые отчеты',
                  ],
                  onTap: () => _pushScreen(
                    hostContext,
                    const OfflineGuard(
                      feature: 'Отчёты',
                      child: ReportsScreen(initialReportType: 'turnover'),
                    ),
                  ),
                ),
                SettingsEntry(
                  id: 'report_debtors',
                  title: 'Список неплательщиков',
                  subtitle: 'Давность неоплаты, суд. приказ, риск СИД >36 мес., хроники и Парето',
                  icon: Icons.warning_amber_rounded,
                  iconColor: AppTheme.red(hostContext),
                  searchOnly: true,
                  keywords: const [
                    'список неплательщиков', 'неплательщики', 'должники', 'долги', 'просрочка', 'давность неоплаты',
                    'судебный приказ', 'сид', 'хроники', 'парето', 'отчет', 'финансовые отчеты',
                  ],
                  onTap: () => _pushScreen(
                    hostContext,
                    const OfflineGuard(
                      feature: 'Отчёты',
                      child: ReportsScreen(initialReportType: 'debtors'),
                    ),
                  ),
                ),
                SettingsEntry(
                  id: 'report_house_summary',
                  title: 'Сводка по домам',
                  subtitle: 'Текущая собираемость, охват плательщиков и хроники по домам',
                  icon: Icons.home_work,
                  iconColor: AppTheme.orange(hostContext),
                  searchOnly: true,
                  keywords: const [
                    'сводка по домам', 'дома', 'собираемость', 'охват плательщиков', 'хроники', 'аналитика', 'отчет',
                  ],
                  onTap: () => _pushScreen(
                    hostContext,
                    const OfflineGuard(
                      feature: 'Отчёты',
                      child: ReportsScreen(initialReportType: 'house_summary'),
                    ),
                  ),
                ),
                SettingsEntry(
                  id: 'report_monthly',
                  title: 'Помесячная динамика',
                  subtitle: 'Честная собираемость, охват ЛС, структура оплат и движение долга',
                  icon: Icons.show_chart,
                  iconColor: Colors.cyan,
                  searchOnly: true,
                  keywords: const [
                    'помесячная динамика', 'динамика', 'по месяцам', 'собираемость', 'охват лс',
                    'структура оплат', 'движение долга', 'аналитика', 'отчет',
                  ],
                  onTap: () => _pushScreen(
                    hostContext,
                    const OfflineGuard(
                      feature: 'Отчёты',
                      child: ReportsScreen(initialReportType: 'monthly'),
                    ),
                  ),
                ),
                SettingsEntry(
                  id: 'report_debt_aging',
                  title: 'Старение долгов и дисциплина',
                  subtitle: 'Сроки неоплаты (1–2, 3–5, 6–11, 12+ мес., никогда), сегменты и Парето',
                  icon: Icons.hourglass_bottom,
                  iconColor: Colors.brown,
                  searchOnly: true,
                  keywords: const [
                    'старение долгов', 'дисциплина', 'сроки неоплаты', 'сегменты', 'парето', 'долги', 'просрочка', 'аналитика', 'отчет',
                  ],
                  onTap: () => _pushScreen(
                    hostContext,
                    const OfflineGuard(
                      feature: 'Отчёты',
                      child: ReportsScreen(initialReportType: 'debt_aging'),
                    ),
                  ),
                ),
                SettingsEntry(
                  id: 'report_payments_register',
                  title: 'Реестр оплат',
                  subtitle: hasRso
                      ? 'Кто оплатил, когда и за какой период · месяц / период · все дома, котельная или дом'
                      : 'Кто оплатил, когда и за какой период · месяц / период · все дома или дом',
                  icon: Icons.payments_rounded,
                  iconColor: AppTheme.green(hostContext),
                  searchOnly: true,
                  keywords: const [
                    'реестр оплат', 'оплаты', 'платежи', 'кто оплатил', 'касса', 'банк', 'котельная', 'реестры', 'отчет',
                  ],
                  onTap: () => _pushScreen(
                    hostContext,
                    const OfflineGuard(
                      feature: 'Реестр оплат',
                      child: PaymentsRegisterScreen(),
                    ),
                  ),
                ),
                SettingsEntry(
                  id: 'report_receipts',
                  title: 'Реестр квитанций',
                  subtitle: 'Полный список документов с поиском и итоговой строкой',
                  icon: Icons.receipt_long,
                  iconColor: Colors.deepPurple,
                  searchOnly: true,
                  keywords: const [
                    'реестр квитанций', 'квитанции', 'документы', 'платежные документы', 'реестры', 'отчет',
                  ],
                  onTap: () => _pushScreen(
                    hostContext,
                    const OfflineGuard(
                      feature: 'Отчёты',
                      child: ReportsScreen(initialReportType: 'receipts'),
                    ),
                  ),
                ),
                SettingsEntry(
                  id: 'report_benefit_stats',
                  title: 'Статистика льгот',
                  subtitle: 'Количество льготников и суммы скидок по категориям',
                  icon: Icons.card_giftcard,
                  iconColor: AppTheme.systemPurple,
                  searchOnly: true,
                  keywords: const [
                    'статистика льгот', 'льготы', 'льготники', 'скидки', 'категории', 'реестры', 'отчет',
                  ],
                  onTap: () => _pushScreen(
                    hostContext,
                    const OfflineGuard(
                      feature: 'Отчёты',
                      child: ReportsScreen(initialReportType: 'benefit_stats'),
                    ),
                  ),
                ),
                SettingsEntry(
                  id: 'report_export_xlsx',
                  title: 'Экспорт в Excel',
                  subtitle: 'Выгрузка всех документов за период в XLSX-файл',
                  icon: Icons.table_chart,
                  iconColor: AppTheme.green(hostContext),
                  searchOnly: true,
                  keywords: const [
                    'экспорт в excel', 'экспорт', 'excel', 'эксель', 'xlsx', 'выгрузка', 'таблица', 'отчет',
                  ],
                  onTap: () => _pushScreen(
                    hostContext,
                    const OfflineGuard(
                      feature: 'Отчёты',
                      child: ReportsScreen(initialReportType: 'export_xlsx'),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),

      // ── Группа 1: Обмен данными, люди и справочники ────────────────────
      if (canDataExport || canDataImport || canAccountImport || canAccountCreate ||
          perms.canConfigureIncidentAi)
        SettingsCategory(
          id: 'gis_exchange',
          title: 'ГИС ЖКХ и обмен данными',
          shortSummary: canLocationRead && canDataExport
              ? 'Дома в Excel, импорт и шаблоны ГИС ЖКХ'
              : 'Центр импорта, шаблоны портала, JSON и ZIP',
          introDescription:
              'Единый центр массовой загрузки (МКД → ЛС → Портал ГИС → XLS), '
              'выгрузка официальных шаблонов ГИС ЖКХ и миграция прежней БД.',
          icon: Icons.account_balance_rounded,
          color: const Color(0xFF00B4A6),
          secondaryColor: const Color(0xFF00837A),
          groupIndex: 1,
          subgroups: [
            if (canLocationRead && canDataExport)
              SettingsSubgroup(
                title: 'Дома',
                entries: [
                  SettingsEntry(
                    id: 'houses_export',
                    title: HouseExportScreen.title,
                    subtitle: 'Все дома или выбранные категории в одном файле XLSX',
                    icon: Icons.download_rounded,
                    iconColor: const Color(0xFF167447),
                    keywords: const [
                      'дома', 'адреса', 'выгрузка домов', 'экспорт', 'excel', 'эксель',
                      'xlsx', 'мкд', 'ижс', 'блокированной застройки', 'без типа',
                    ],
                    onTap: () => _pushScreen(hostContext, const HouseExportScreen()),
                  ),
                ],
              ),
            if (perms.canConfigureIncidentAi)
              SettingsSubgroup(
                title: 'Ответы на обращения',
                entries: [
                  SettingsEntry(
                    id: 'incident_ai_settings',
                    title: IncidentAiSettingsScreen.title,
                    subtitle: 'Сервисы и модели для инцидентов и диалогов WhatsApp',
                    icon: Icons.auto_awesome_rounded,
                    iconColor: AppTheme.accent(hostContext),
                    keywords: const [
                      'ии', 'обращения', 'инциденты', 'ответы', 'gemini', 'gigachat', 'groq',
                      'pulse ai', 'поиск', 'нейросеть', 'маскировка', 'пдн',
                      'whatsapp', 'ватсап', 'вацап', 'диалоги', 'стиль ответа',
                    ],
                    onTap: () => _pushScreen(hostContext, const IncidentAiSettingsScreen()),
                  ),
                ],
              ),
            SettingsSubgroup(
              title: 'Портал и импорт',
              footer: 'Пошаговый мастер импорта и официальные шаблоны ГИС ЖКХ.',
              entries: [
                if (canDataImport || canAccountImport || canAccountCreate)
                  SettingsEntry(
                    id: 'import_center',
                    title: 'Загрузка МКД и счетов',
                    subtitle: 'Пошаговая загрузка МКД → ЛС → Портал ГИС → XLS и пополевые правила',
                    icon: Icons.drive_folder_upload_rounded,
                    iconColor: AppTheme.primaryBlue,
                    keywords: const [
                      'центр импорта', 'центр импорта данных', 'массовая загрузка', 'импорт', 'мкд', 'лс', 'гис', 'xls', 'миграция',
                    ],
                    onTap: () => _pushScreen(
                      hostContext,
                      const OfflineGuard(
                        feature: 'Загрузка МКД и счетов',
                        child: ImportCenterScreen(),
                      ),
                    ),
                  ),
                if (canDataExport || canDataImport)
                  SettingsEntry(
                    id: 'gis_jkh',
                    title: 'Интеграция с ГИС ЖКХ',
                    subtitle: 'Выгрузка и загрузка шаблонов МКД, ЛС, ПД, квитирования',
                    icon: Icons.account_balance_outlined,
                    iconColor: Colors.teal,
                    keywords: const [
                      'гис', 'жкх', 'мкд', 'шаблон', 'портал', 'квитирование', 'экспорт', 'выгрузка',
                    ],
                    onTap: () => _pushScreen(
                      hostContext,
                      const OfflineGuard(feature: 'ГИС ЖКХ', child: GisScreen()),
                    ),
                  ),
                if (canDataImport)
                  SettingsEntry(
                    id: 'data_import',
                    title: 'Перенос из старой системы',
                    subtitle: hasRso
                        ? 'Загрузка котельных, домов и архивов (JSON, ZIP)'
                        : 'Загрузка домов и архивов (JSON, ZIP)',
                    icon: Icons.cloud_upload_outlined,
                    iconColor: const Color(0xFF00A8CC),
                    keywords: const [
                      'импорт из старой системы', 'импорт данных', 'загрузка', 'json', 'zip', 'архив', 'котельные', 'дома', 'перенос',
                    ],
                    onTap: () => _pushScreen(
                      hostContext,
                      const OfflineGuard(
                        feature: 'Перенос из старой системы',
                        child: DataImportScreen(),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),

      SettingsCategory(
        id: 'people_orgs',
        title: 'Люди и справочники',
        shortSummary: 'Организация, сотрудники, жильцы, справочники',
        introDescription:
            'Настройка функции организации (УК / РСО), управление сотрудниками '
            'и правами доступа, базой жильцов, досье, объявлениями и справочниками.',
        icon: Icons.people_alt_rounded,
        color: const Color(0xFF32ADE6),
        secondaryColor: const Color(0xFF0077B6),
        groupIndex: 1,
        trailingLabel: orgFunction.shortLabel,
        subgroups: [
            if (canUserRead || canResidentRead || canDossierRead || canAnnouncementRead)
              SettingsSubgroup(
                title: 'Пользователи и жильцы',
                footer: 'Учётные записи, анкеты/документы (152-ФЗ) и срочные объявления.',
                entries: [
                  if (canUserRead)
                    SettingsEntry(
                      id: 'users_management',
                      title: 'Управление пользователями',
                      subtitle: 'Сотрудники, роли, права доступа, пароли и GPS',
                      icon: Icons.people_outline_rounded,
                      iconColor: AppTheme.accent(hostContext),
                      keywords: const [
                        'пользователи', 'сотрудники', 'роли', 'права', 'пароль', 'блокировка', 'gps', 'доступ',
                      ],
                      onTap: () => _pushScreen(hostContext, const UserManagementScreen()),
                    ),
                  if (canResidentRead)
                    SettingsEntry(
                      id: 'residents_management',
                      title: 'Управление жильцами',
                      subtitle: pendingResidentRegistrationsCount > 0
                          ? 'Заявки на регистрацию: $pendingResidentRegistrationsCount · жильцы и доступ'
                          : 'Заявки на регистрацию, добавление и блокировка жильцов',
                      icon: Icons.groups_rounded,
                      iconColor: Colors.amber.shade700,
                      badgeCount: pendingResidentRegistrationsCount,
                      keywords: const [
                        'жильцы', 'собственники', 'квартиранты', 'абоненты', 'личный кабинет', 'заявки', 'регистрация',
                      ],
                      onTap: () => _pushScreen(hostContext, const ResidentsManagementScreen()),
                    ),
                  if (canDossierRead)
                    SettingsEntry(
                      id: 'resident_dossiers',
                      title: 'Досье и документы жильцов',
                      subtitle: 'Очередь проверки анкет, паспортов, ЕГРН, СНИЛС и ИНН',
                      icon: Icons.badge_rounded,
                      iconColor: const Color(0xFF5856D6),
                      badgeCount: pendingDossiersCount,
                      keywords: const [
                        'досье', 'анкета', 'документы', 'паспорт', 'егрн', 'снилс', 'инн', 'проверка', '152-фз',
                      ],
                      onTap: () => _pushScreen(hostContext, const DossierReviewQueueScreen()),
                    ),
                  if (canAnnouncementRead)
                    SettingsEntry(
                      id: 'resident_announcements',
                      title: 'Объявления жильцам',
                      subtitle: 'Срочные полноэкранные уведомления всем, по домам или лично',
                      icon: Icons.campaign_rounded,
                      iconColor: AppTheme.orange(hostContext),
                      keywords: const [
                        'объявления', 'уведомления', 'срочные', 'рассылка', 'жильцам', 'баннер',
                      ],
                      onTap: () => _pushScreen(hostContext, const AnnouncementsManagementScreen()),
                    ),
                  if (canAnnouncementRead)
                    SettingsEntry(
                      id: 'whatsapp_broadcast',
                      title: 'WhatsApp-рассылка',
                      subtitle: 'Рассылки и автоответы Pulse AI в личных чатах и группах на вкладке «Диалоги»',
                      icon: Icons.chat_rounded,
                      iconColor: const Color(0xFF25D366),
                      keywords: const [
                        'whatsapp', 'ватсап', 'вацап', 'рассылка', 'сообщения', 'долги', 'телефон', 'объявления',
                        'pulse ai', 'пульс', 'бот', 'автоответы', 'группы', 'личные чаты', 'диалоги',
                      ],
                      onTap: () => _pushScreen(hostContext, const WhatsappBroadcastScreen()),
                    ),
                ],
              ),
            if (canLocationRead || canMcRead)
              SettingsSubgroup(
                title: 'Справочники',
                footer: 'Адреса домов и контактные данные управляющих компаний.',
                entries: [
                  if (canLocationRead)
                    SettingsEntry(
                      id: 'address_book',
                      title: 'База адресов',
                      subtitle: 'Адреса домов на балансе',
                      icon: Icons.home_work_outlined,
                      iconColor: Colors.cyan,
                      keywords: const [
                        'адреса', 'дома', 'улицы', 'справочник', 'база', 'мкд',
                      ],
                      onTap: () => _pushScreen(hostContext, const AddressBookScreen()),
                    ),
                  if (canLocationRead && canDataExport)
                    SettingsEntry(
                      id: 'address_compare',
                      title: 'Сравнение адресов',
                      subtitle: 'Сверка двух файлов или файла с базой адресов сервера (.xlsx, .csv)',
                      icon: Icons.compare_arrows_rounded,
                      iconColor: Colors.indigo,
                      keywords: const [
                        'сравнение', 'адресов', 'сверка', 'адреса', 'сопоставление',
                        'excel', 'xlsx', 'csv', 'фиас', 'дубли', 'база', 'файлы',
                      ],
                      onTap: () => _pushScreen(
                        hostContext,
                        const OfflineGuard(
                          feature: 'Сравнение адресов',
                          child: AddressCompareScreen(),
                        ),
                      ),
                    ),
                  if (canMcRead)
                    SettingsEntry(
                      id: 'management_companies',
                      title: 'Управляющие компании',
                      subtitle: 'Список УК, контакты и привязанные дома',
                      icon: Icons.business_rounded,
                      iconColor: const Color(0xFF00B894),
                      keywords: const [
                        'ук', 'управляющие компании', 'тсж', 'контакты', 'дома',
                      ],
                      onTap: () =>
                          _pushScreen(hostContext, const ManagementCompanyListScreen()),
                    ),
                ],
              ),
            SettingsSubgroup(
              title: 'Управление организацией',
              footer: canChangeOrgFunction
                  ? 'Смена режима УК / РСО применяется сразу ко всем сотрудникам организации и требует подтверждения.'
                  : 'Режим организации задаётся администратором или суперадмином.',
              entries: [
                SettingsEntry(
                  id: 'organization_function',
                  title: 'Функция организации',
                  subtitle: organizationName != null && organizationName.isNotEmpty
                      ? '${orgFunction.title} · $organizationName'
                      : orgFunction.title,
                  trailingText: orgFunction.shortLabel,
                  icon: organizationFunctionIcon(orgFunction),
                  iconColor: organizationFunctionColor(hostContext, orgFunction),
                  keywords: const [
                    'функция', 'организация', 'управление организацией', 'ук', 'рсо',
                    'управляющая компания', 'ресурсоснабжающая', 'котельные', 'режим', 'профиль организации',
                  ],
                  onTap: () => _pushScreen(
                    hostContext,
                    OrganizationFunctionScreen(
                      organizationName: organizationName,
                      canChange: canChangeOrgFunction,
                    ),
                  ),
                ),
              ],
            ),
            if (isSuperadmin)
              SettingsSubgroup(
                title: 'Сервис',
                footer: 'Данные организаций полностью изолированы друг от друга.',
                entries: [
                  SettingsEntry(
                    id: 'organizations',
                    title: 'Организации',
                    subtitle: 'Подключение новых управляющих компаний (суперадмин)',
                    icon: Icons.apartment_outlined,
                    iconColor: AppTheme.green(hostContext),
                    keywords: const [
                      'организации', 'тенант', 'суперадмин', 'компании', 'подключение',
                    ],
                    onTap: () => _pushScreen(hostContext, const OrganizationsScreen()),
                  ),
                  SettingsEntry(
                    id: 'full_server_dump',
                    title: 'Полный дамп БД сервера (.zip)',
                    subtitle: '100% pg_dump + все медиафайлы + manifest.json + автопроверка',
                    icon: Icons.archive_outlined,
                    iconColor: AppTheme.accent(hostContext),
                    showChevron: false,
                    keywords: const [
                      'дамп', 'dump', 'бэкап', 'backup', 'экспорт', 'pg_dump', 'база данных', 'архив',
                    ],
                    onTap: () => _handleFullServerDump(hostContext),
                  ),
                ],
              ),
          ],
        ),

      // ── Группа 2: Приложение, карта и синхронизация ────────────────────
      SettingsCategory(
        id: 'appearance',
        title: 'Оформление и карта',
        shortSummary: hasRso
            ? 'Тема, подложка карты, теплотрассы'
            : 'Тема и подложка карты',
        introDescription: hasRso
            ? 'Настройте светлую или тёмную тему приложения, стиль подложки '
                'карты и отображение теплотрасс.'
            : 'Настройте светлую или тёмную тему приложения и стиль подложки карты.',
        icon: Icons.palette_rounded,
        color: const Color(0xFFAF52DE),
        secondaryColor: const Color(0xFF8338B8),
        groupIndex: 2,
        trailingLabel: _themeLabel(currentTheme),
        subgroups: [
          SettingsSubgroup(
            title: 'Внешний вид',
            entries: [
              SettingsEntry(
                id: 'app_theme',
                title: 'Тема приложения',
                subtitle: 'Системная, светлая или тёмная тема',
                icon: Icons.dark_mode_rounded,
                iconColor: Colors.purple,
                keywords: const [
                  'тема', 'темная', 'светлая', 'ночь', 'день', 'дизайн', 'цвет', 'оформление',
                ],
                customBuilder: (ctx) => _buildThemeSelector(ctx, r),
              ),
            ],
          ),
          SettingsSubgroup(
            title: 'Карта',
            footer: 'Управление слоями и внешним видом карты объектов.',
            entries: [
              if (hasRso)
                SettingsEntry(
                  id: 'show_pipes',
                  title: 'Показать трубы',
                  subtitle: 'Отображение теплотрасс на карте',
                  icon: Icons.route_rounded,
                  iconColor: Colors.teal,
                  keywords: const [
                    'трубы', 'теплотрассы', 'сети', 'слои', 'карта',
                  ],
                  customBuilder: (ctx) => _buildToggleRow(
                    ctx,
                    icon: Icons.route_rounded,
                    iconColor: Colors.teal,
                    title: 'Показать трубы',
                    subtitle: 'Отображение теплотрасс на карте',
                    value: r.watch(mapShowPipesProvider),
                    onChanged: (v) => r.read(mapShowPipesProvider.notifier).setValue(v),
                  ),
                ),
              SettingsEntry(
                id: 'map_unread_shake',
                title: 'Анимация новых сообщений на карте',
                subtitle: 'Краткое покачивание значка при поступлении непрочитанных сообщений',
                icon: Icons.vibration_rounded,
                iconColor: AppTheme.orange(hostContext),
                keywords: const [
                  'анимация', 'тряска', 'непрочитанные', 'чат', 'карта', 'движение',
                ],
                customBuilder: (ctx) => _buildToggleRow(
                  ctx,
                  icon: Icons.vibration_rounded,
                  iconColor: AppTheme.orange(ctx),
                  title: 'Анимация новых сообщений на карте',
                  subtitle: 'Краткое покачивание при новых сообщениях',
                  value: r.watch(mapUnreadShakeEnabledProvider),
                  onChanged: (v) =>
                      r.read(mapUnreadShakeEnabledProvider.notifier).setValue(v),
                ),
              ),
              SettingsEntry(
                id: 'map_tile',
                title: 'Подложка карты',
                subtitle: 'Выберите стиль карты (схема, спутник, тёмная и др.)',
                icon: Icons.map_rounded,
                iconColor: AppTheme.accent(hostContext),
                keywords: const [
                  'карта', 'подложка', 'спутник', 'тайлы', 'стиль карты', '2gis', 'osm',
                ],
                customBuilder: (ctx) => _buildMapTileSelector(ctx, r),
              ),
            ],
          ),
        ],
      ),

      SettingsCategory(
        id: 'sync_network',
        title: 'Синхронизация и сеть',
        shortSummary: syncStatus ?? (counts.isEmpty
            ? 'Всё синхронизировано, WebSocket'
            : 'Не отправлено: ${counts.unsynced}'
                '${counts.problems > 0 ? ' · ошибок: ${counts.problems}' : ''}'),
        introDescription:
            'Управление офлайн-очередью, полная перезагрузка кэша с сервера '
            'и диагностика реального времени.',
        icon: Icons.cloud_sync_rounded,
        color: counts.problems > 0 ? AppTheme.red(hostContext) : const Color(0xFF64748B),
        secondaryColor:
            counts.problems > 0 ? const Color(0xFFC81E1E) : const Color(0xFF475569),
        groupIndex: 2,
        badgeCount: counts.unsynced,
        badgeIsError: counts.problems > 0,
        subgroups: [
          SettingsSubgroup(
            title: 'Данные и офлайн',
            footer: hasRso
                ? 'Полная пересинхронизация заново скачивает котельные, дома и инциденты.'
                : 'Полная пересинхронизация заново скачивает дома и инциденты.',
            entries: [
              SettingsEntry(
                id: 'sync_queue',
                title: 'Очередь синхронизации',
                subtitle: syncStatus ?? (counts.isEmpty
                    ? 'Всё отправлено · данные для работы без сети'
                    : 'Не отправлено: ${pluralChanges(counts.unsynced)}'
                        '${counts.problems > 0 ? ' · ошибок: ${counts.problems}' : ''}'),
                icon: counts.problems > 0
                    ? Icons.sync_problem_rounded
                    : Icons.cloud_sync_outlined,
                iconColor: counts.problems > 0
                    ? AppTheme.red(hostContext)
                    : AppTheme.accent(hostContext),
                badgeCount: counts.unsynced,
                badgeIsError: counts.problems > 0,
                keywords: const [
                  'синхронизация', 'очередь', 'офлайн', 'без сети', 'не отправлено', 'кэш',
                ],
                onTap: () => _pushScreen(hostContext, const SyncQueueScreen()),
              ),
              SettingsEntry(
                id: 'full_sync',
                title: 'Загрузить все данные с сервера',
                subtitle: 'Обновить доступные разделы и посмотреть ход загрузки',
                icon: Icons.cloud_download_outlined,
                iconColor: AppTheme.orange(hostContext),
                showChevron: false,
                keywords: const [
                  'загрузить', 'обновить', 'кэш', 'пересинхронизация', 'сервер', 'сбросить кэш',
                ],
                onTap: () => _handleFullSync(hostContext),
              ),
              SettingsEntry(
                id: 'local_db_dump',
                title: kIsWeb
                    ? 'Выгрузить локальные данные (.zip)'
                    : 'Выгрузить локальную БД (.zip)',
                subtitle: kIsWeb
                    ? 'JSON-архив таблиц локального хранилища + manifest.json + автопроверка'
                    : 'VACUUM INTO (SQLite) + manifest.json + автопроверка всех таблиц',
                icon: Icons.storage_rounded,
                iconColor: const Color(0xFF5856D6),
                showChevron: false,
                keywords: const [
                  'дамп', 'dump', 'локальная бд', 'локальные данные', 'sqlite', 'json', 'экспорт', 'архив', 'vacuum',
                ],
                onTap: () => _handleLocalDatabaseDump(hostContext),
              ),
            ],
          ),
          if (isAdmin)
            SettingsSubgroup(
              title: 'Диагностика',
              entries: [
                SettingsEntry(
                  id: 'ws_diagnostics',
                  title: 'Диагностика WebSocket',
                  subtitle: 'Активные подключения, устройства и очереди доставки',
                  icon: Icons.hub_outlined,
                  iconColor: Colors.teal,
                  keywords: const [
                    'websocket', 'вебсокет', 'ws', 'сокет', 'диагностика', 'онлайн', 'подключения', 'сеть',
                  ],
                  onTap: () => _showWebSocketStatsDialog(hostContext),
                ),
              ],
            ),
        ],
      ),

      if (kIsWeb)
        _webDownloads(hostContext, r),

      if (kIsWeb || NativeUpdatePanel.enabled(r))
        SettingsCategory(
          id: 'app_updates',
          title: kIsWeb ? 'Обновление сайта' : 'Обновление приложения',
          icon: Icons.system_update_alt_rounded,
          color: Colors.blue,
          // При наличии обновления вынести строку выше рабочих разделов.
          groupIndex: updateVersion == null ? 2 : -1,
          shortSummary: updateVersion != null
              ? 'Доступно обновление $updateVersion'
              : 'Проверить и установить новую версию',
          trailingLabel: updateVersion == null ? 'v${AppLegalConfig.appVersion}' : null,
          badgeCount: updateVersion == null ? 0 : 1,
          badgeIsError: updateVersion != null,
          introDescription: kIsWeb
              ? 'Обновление Pulse в этом браузере'
              : 'Обновления Pulse для этого устройства',
          subgroups: [
            SettingsSubgroup(entries: [
              SettingsEntry(
                id: 'update_pulse',
                title: 'Обновить Pulse',
                subtitle: 'Проверить версию и установить обновление',
                icon: Icons.system_update_alt_rounded,
                iconColor: Colors.blue,
                keywords: kIsWeb
                    ? const ['версия', 'сайт', 'обновления', 'браузер']
                    : const ['версия', 'установка', 'обновления', 'android', 'windows', 'ios', 'iphone'],
                customBuilder: (_) => kIsWeb
                    ? const WebUpdatePanel()
                    : const NativeUpdatePanel(),
              ),
            ]),
          ],
        ),

      SettingsCategory(
        id: 'about_legal',
        title: 'О приложении и приватность',
        shortSummary: 'Политика, поддержка, удаление аккаунта',
        introDescription:
            'Политика конфиденциальности, контакты службы поддержки и управление учётной записью ${AppLegalConfig.appName}.',
        icon: Icons.shield_outlined,
        color: const Color(0xFF0A84FF),
        secondaryColor: const Color(0xFF005BBB),
        groupIndex: 2,
        trailingLabel: 'v${AppLegalConfig.appVersion}',
        subgroups: [
          SettingsSubgroup(
            title: 'Правовая информация и помощь',
            entries: [
              SettingsEntry(
                id: 'privacy_policy',
                title: 'Политика конфиденциальности',
                subtitle: 'Обработка и защита данных в ${AppLegalConfig.appName}',
                icon: Icons.privacy_tip_outlined,
                iconColor: AppTheme.accent(hostContext),
                keywords: const [
                  'политика', 'конфиденциальность', 'приватность', 'данные', 'privacy',
                ],
                onTap: () => _pushScreen(
                  hostContext,
                  const LegalInfoScreen(mode: LegalInfoMode.privacy),
                ),
              ),
              SettingsEntry(
                id: 'terms_of_use',
                title: 'Условия использования',
                subtitle: 'Правила корпоративных чатов и модерации (EULA)',
                icon: Icons.gavel_rounded,
                iconColor: Colors.indigo,
                keywords: const [
                  'условия', 'правила', 'eula', 'terms', 'соглашение', 'модерация',
                ],
                onTap: () => _pushScreen(
                  hostContext,
                  const LegalInfoScreen(mode: LegalInfoMode.terms),
                ),
              ),
              SettingsEntry(
                id: 'hidden_chat_users',
                title: 'Скрытые пользователи',
                subtitle: 'Управление скрытыми собеседниками в чатах',
                icon: Icons.visibility_off_outlined,
                iconColor: AppTheme.orange(hostContext),
                keywords: const [
                  'скрытые', 'блокировка', 'чат', 'пользователи', 'скрыть', 'модерация',
                ],
                onTap: () => _pushScreen(
                  hostContext,
                  const HiddenUsersScreen(),
                ),
              ),
              SettingsEntry(
                id: 'app_support',
                title: 'Поддержка',
                subtitle: AppLegalConfig.supportEmail,
                icon: Icons.support_agent_rounded,
                iconColor: Colors.teal,
                keywords: const [
                  'поддержка', 'помощь', 'support', 'контакты', 'почта', 'email',
                ],
                onTap: () => _pushScreen(
                  hostContext,
                  const LegalInfoScreen(mode: LegalInfoMode.support),
                ),
              ),
            ],
          ),
          SettingsSubgroup(
            title: 'Учётная запись',
            footer: 'Версия приложения: ${AppLegalConfig.appName} ${AppLegalConfig.appVersion}',
            entries: [
              SettingsEntry(
                id: 'delete_my_account',
                title: 'Удаление аккаунта',
                subtitle: 'Деактивировать и удалить собственную учётную запись',
                icon: Icons.person_remove_outlined,
                iconColor: AppTheme.red(hostContext),
                keywords: const [
                  'удалить аккаунт', 'удаление', 'учетная запись', 'деактивация', 'delete account',
                ],
                onTap: () => _pushScreen(
                  hostContext,
                  const AccountDeletionScreen(),
                ),
              ),
            ],
          ),
        ],
      ),
    ];

    return categories.where((c) => c.isNotEmpty).toList();
  }

  SettingsCategory _webDownloads(BuildContext hostContext, WidgetRef r) {
    final downloads = r.watch(installerDownloadsProvider);
    final windows = downloads.windows;
    final android = downloads.android;
    // Ссылка принадлежит тому же снимку, что и видимый номер версии.
    VoidCallback? download(Uri? uri) =>
        uri == null ? null : () => _downloadApp(hostContext, uri);
    final versions = [
      if (windows.version != null) 'Windows ${windows.version}',
      if (android.version != null) 'Android ${android.version}',
    ];
    return settingsDownloadsCategory(
      summary: versions.isEmpty ? null : versions.join(' · '),
      windowsStatus: windows.label,
      androidStatus: android.label,
      onWindows: download(windows.uri),
      onAndroid: download(android.uri),
      onRetry: downloads.hasError && !downloads.isLoading
          ? () => r.invalidate(installerDownloadsProvider)
          : null,
    );
  }

  Future<void> _downloadApp(BuildContext hostContext, Uri uri) async {
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
    } catch (_) {
      // Браузер может заблокировать открытие ссылки.
    }
    if (hostContext.mounted) {
      ScaffoldMessenger.of(hostContext).showSnackBar(const SnackBar(
        content: Text('Не удалось открыть ссылку. Проверьте разрешения браузера.'),
      ));
    }
  }

  void _openCategory(
    SettingsCategory category, {
    required bool isSplitView,
    String? highlightEntryId,
  }) {
    if (isSplitView) {
      setState(() {
        _selectedCategoryId = category.id;
        _highlightedEntryId = highlightEntryId;
      });
      return;
    }

    _selectedCategoryId = category.id;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => SettingsCategoryScreen(
          highlightedEntryId: highlightEntryId,
          categoryBuilder: (catCtx, catRef) {
            final fresh = _buildCatalog(catCtx, catRef);
            return fresh.firstWhere(
              (c) => c.id == category.id,
              orElse: () => category,
            );
          },
        ),
      ),
    );
  }

  void _handleSearchMatchTap(
    SettingsSearchMatch match, {
    required bool isSplitView,
  }) {
    _searchFocusNode.unfocus();
    if (match.entry.onTap != null && !match.entry.isInlineWidget) {
      match.entry.onTap!();
      return;
    }
    _openCategory(
      match.category,
      isSplitView: isSplitView,
      highlightEntryId: match.entry.id,
    );
  }

  void _cancelSearch() {
    _searchController.clear();
    _searchFocusNode.unfocus();
    setState(() {
      _searchQuery = '';
      _isSearchFocused = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final categories = _buildCatalog(context, ref);

    if (widget.standaloneCategoryId != null) {
      final standalone = categories
          .where((c) => c.id == widget.standaloneCategoryId)
          .firstOrNull;
      if (standalone != null) {
        return Scaffold(
          backgroundColor: Theme.of(context).scaffoldBackgroundColor,
          appBar: AppBar(
            title: Text(standalone.title),
            centerTitle: true,
          ),
          body: SettingsCategoryBody(category: standalone),
        );
      }
    }

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final isSplitView = constraints.maxWidth >= 860;
            final showNarrowDetail = !isSplitView &&
                (_narrowDetailActive || (_wasSplitView && _selectedCategoryId != null));
            if (_wasSplitView != isSplitView || _narrowDetailActive != showNarrowDetail) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!mounted) return;
                if (_wasSplitView != isSplitView ||
                    _narrowDetailActive != showNarrowDetail) {
                  setState(() {
                    _wasSplitView = isSplitView;
                    _narrowDetailActive = isSplitView ? false : showNarrowDetail;
                  });
                }
              });
            }
            if (isSplitView) {
              return _buildSplitLayout(
                context,
                categories: categories,
                isDark: isDark,
                onSurface: onSurface,
              );
            }
            if (showNarrowDetail && _selectedCategoryId != null) {
              final narrowCat = categories
                  .where((c) => c.id == _selectedCategoryId)
                  .firstOrNull;
              if (narrowCat != null) {
                return _buildNarrowDetailLayout(
                  context,
                  category: narrowCat,
                  onSurface: onSurface,
                );
              }
            }
            return _buildMobileLayout(
              context,
              categories: categories,
              isDark: isDark,
              onSurface: onSurface,
            );
          },
        ),
      ),
    );
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Мобильный макет (iOS 26/27 Settings)
  // ─────────────────────────────────────────────────────────────────────────

  Widget _buildNarrowDetailLayout(
    BuildContext context, {
    required SettingsCategory category,
    required Color onSurface,
  }) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 12, 4),
          child: Row(
            children: [
              TextButton.icon(
                key: const ValueKey('settings_narrow_back_to_list'),
                onPressed: () => setState(() => _narrowDetailActive = false),
                icon: Icon(Icons.arrow_back_ios_new_rounded, size: 17, color: AppTheme.accent(context)),
                label: Text(
                  'Настройки',
                  style: TextStyle(
                    color: AppTheme.accent(context),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Expanded(
                child: Text(
                  category.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.end,
                  style: TextStyle(
                    color: onSurface,
                    fontWeight: FontWeight.w700,
                    fontSize: 16,
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: SettingsCategoryBody(
            key: ValueKey('narrow_${category.id}'),
            category: category,
            highlightedEntryId: _highlightedEntryId,
          ),
        ),
      ],
    );
  }

  Widget _buildMobileLayout(
    BuildContext context, {
    required List<SettingsCategory> categories,
    required bool isDark,
    required Color onSurface,
  }) {
    final isSearching = _isSearchFocused || _searchQuery.isNotEmpty;

    return Align(
      alignment: Alignment.topCenter,
      child: IosAdaptiveBody(
        child: Column(
          children: [
            _buildTopHeader(context, isDark: isDark, onSurface: onSurface),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
              child: SettingsSearchBar(
                controller: _searchController,
                focusNode: _searchFocusNode,
                isSearching: isSearching,
                onChanged: (v) => setState(() => _searchQuery = v),
                onCancel: _cancelSearch,
              ),
            ),
            Expanded(
              child: _searchQuery.trim().isNotEmpty
                  ? _buildSearchResultsList(
                      context,
                      categories: categories,
                      isSplitView: false,
                    )
                  : _buildMainList(
                      context,
                      categories: categories,
                      isSplitView: false,
                      showQuickChips: _isSearchFocused,
                    ),
            ),
          ],
        ),
      ),
    );
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Двухколоночный макет для широких экранов (iPadOS / macOS Settings)
  // ─────────────────────────────────────────────────────────────────────────

  Widget _buildSplitLayout(
    BuildContext context, {
    required List<SettingsCategory> categories,
    required bool isDark,
    required Color onSurface,
  }) {
    final activeCategory = categories.isEmpty
        ? null
        : categories.firstWhere(
            (c) => c.id == _selectedCategoryId,
            orElse: () => categories.first,
          );
    final isSearching = _isSearchFocused || _searchQuery.isNotEmpty;
    final hasQuery = _searchQuery.trim().isNotEmpty;
    final searchEmpty = hasQuery && _countSearchMatches(categories) == 0;

    return Row(
      children: [
        // Левая боковая панель категорий + поиск
        SizedBox(
          width: 360,
          child: Column(
            children: [
              _buildTopHeader(context, isDark: isDark, onSurface: onSurface),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                child: SettingsSearchBar(
                  controller: _searchController,
                  focusNode: _searchFocusNode,
                  isSearching: isSearching,
                  onChanged: (v) => setState(() => _searchQuery = v),
                  onCancel: _cancelSearch,
                ),
              ),
              Expanded(
                child: hasQuery
                    ? _buildSearchResultsList(
                        context,
                        categories: categories,
                        isSplitView: true,
                      )
                    : _buildMainList(
                        context,
                        categories: categories,
                        isSplitView: true,
                        selectedCategoryId: activeCategory?.id,
                        showQuickChips: _isSearchFocused,
                      ),
              ),
            ],
          ),
        ),
        VerticalDivider(
          width: 1,
          thickness: 1,
          color: onSurface.withAlpha(isDark ? 20 : 18),
        ),
        // Правая панель выбранной категории
        Expanded(
          child: activeCategory == null
              ? const Center(child: Text('Нет доступных разделов'))
              : Column(
                  children: [
                    if (hasQuery)
                      Container(
                        key: const ValueKey('settings_split_stale_banner'),
                        width: double.infinity,
                        margin: const EdgeInsets.fromLTRB(28, 14, 28, 0),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(
                          color: searchEmpty
                              ? onSurface.withAlpha(isDark ? 16 : 10)
                              : AppTheme.accent(context).withAlpha(16),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: onSurface.withAlpha(isDark ? 26 : 18),
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              searchEmpty
                                  ? Icons.info_outline_rounded
                                  : Icons.folder_open_rounded,
                              size: 16,
                              color: onSurface.withAlpha(165),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                searchEmpty
                                    ? 'Ранее открытый раздел (не относится к поиску) · ${activeCategory.title}'
                                    : 'Ранее открытый раздел · ${activeCategory.title}',
                                style: Theme.of(context).textTheme.labelLarge?.copyWith(
                                      color: onSurface.withAlpha(searchEmpty ? 175 : 220),
                                    ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    Expanded(
                      child: Opacity(
                        opacity: searchEmpty ? 0.65 : 1.0,
                        child: SettingsCategoryBody(
                          key: ValueKey(activeCategory.id),
                          category: activeCategory,
                          highlightedEntryId: _highlightedEntryId,
                          padding: const EdgeInsets.fromLTRB(28, 20, 28, 40),
                        ),
                      ),
                    ),
                  ],
                ),
        ),
      ],
    );
  }

  /// Крупный iOS заголовок «Настройки» + стеклянная круглая кнопка закрытия.
  Widget _buildTopHeader(
    BuildContext context, {
    required bool isDark,
    required Color onSurface,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 16, 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              'Настройки',
              style: TextStyle(
                color: onSurface,
                fontSize: 30,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.7,
              ),
            ),
          ),
          Material(
            color: isDark
                ? Colors.white.withAlpha(18)
                : Colors.black.withAlpha(12),
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: () => Navigator.pop(context),
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Icon(
                  Icons.close_rounded,
                  color: onSurface.withAlpha(200),
                  size: 20,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Главный список: карточка профиля + (опц.) статус синхронизации +
  /// категории, сгруппированные в 3 аккуратные iOS-карточки + Выход.
  Widget _buildMainList(
    BuildContext context, {
    required List<SettingsCategory> categories,
    required bool isSplitView,
    String? selectedCategoryId,
    bool showQuickChips = false,
  }) {
    final currentUser = ref.watch(currentUserProvider).asData?.value;
    final counts = ref.watch(syncQueueSummaryProvider).counts;
    final grouped = <int, List<SettingsCategory>>{};
    for (final cat in categories) {
      grouped.putIfAbsent(cat.groupIndex, () => []).add(cat);
    }
    final groupKeys = grouped.keys.toList()..sort();

    final groupHeaders = <int, String>{
      0: 'Работа и финансы',
      1: 'Интеграции и справочники',
      2: 'Приложение и система',
    };

    return ListView(
      key: const PageStorageKey<String>('settings_main_list'),
      controller: _mainListScrollController,
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 36),
      children: [
        if (showQuickChips) ...[
          _buildQuickSearchChips(context, categories),
          const SizedBox(height: 16),
        ],

        // ── Карточка профиля (Apple Account-style) ──
        if (currentUser != null) ...[
          _buildProfileHeroCard(context, currentUser),
          const SizedBox(height: 16),
        ],

        // ── Баннер синхронизации (только если есть неотправленные / ошибки) ──
        if (!counts.isEmpty) ...[
          _buildSyncAlertBanner(context, counts),
          const SizedBox(height: 16),
        ],

        // ── Сгруппированные категории ──
        for (int idx = 0; idx < groupKeys.length; idx++) ...[
          if (groupHeaders[groupKeys[idx]] != null)
            SettingsSectionLabel(groupHeaders[groupKeys[idx]]!),
          SettingsGlassGroup(
            children: [
              for (final cat in grouped[groupKeys[idx]]!)
                SettingsNavTile(
                  icon: cat.icon,
                  iconColor: cat.color,
                  secondaryIconColor: cat.secondaryColor,
                  title: cat.id == 'app_updates' && cat.badgeCount > 0
                      ? cat.shortSummary : cat.title,
                  subtitle: cat.id == 'app_updates' && cat.badgeCount > 0
                      ? cat.title : cat.shortSummary,
                  trailingText: cat.trailingLabel,
                  badgeCount: cat.badgeCount,
                  badgeIsError: cat.badgeIsError,
                  showChevron: !isSplitView,
                  isSelected: isSplitView && selectedCategoryId == cat.id,
                  onTap: () => _openCategory(cat, isSplitView: isSplitView),
                ),
            ],
          ),
          const SizedBox(height: 20),
        ],

        // ── Выход из аккаунта (отдельная карточка внизу, как в iOS) ──
        SettingsGlassGroup(
          dividerIndent: 16,
          children: [
            InkWell(
              onTap: _handleLogout,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.logout_rounded,
                      color: AppTheme.red(context),
                      size: 19,
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        'Выйти из аккаунта',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: AppTheme.red(context),
                          fontSize: 15.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// Чипы «Часто ищут» при фокусе на строке поиска (пока текст пустой).
  Widget _buildQuickSearchChips(
    BuildContext context,
    List<SettingsCategory> categories,
  ) {
    final suggestions = availableQuickSearches(categories);
    if (suggestions.isEmpty) return const SizedBox.shrink();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final accent = AppTheme.accent(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SettingsSectionLabel('Часто ищут'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: suggestions.map((label) {
            return ActionChip(
              avatar: Icon(Icons.search_rounded, size: 15, color: accent),
              label: Text(
                label,
                style: TextStyle(
                  color: onSurface,
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                ),
              ),
              backgroundColor: Theme.of(context).colorScheme.surface,
              side: BorderSide(
                color: isDark
                    ? Colors.white.withAlpha(22)
                    : Colors.black.withAlpha(18),
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(18),
              ),
              onPressed: () {
                _searchController.text = label;
                _searchController.selection = TextSelection.fromPosition(
                  TextPosition(offset: label.length),
                );
                setState(() => _searchQuery = label);
              },
            );
          }).toList(),
        ),
      ],
    );
  }

  /// Карточка профиля в стиле Apple Account вверху настроек.
  Widget _buildProfileHeroCard(BuildContext context, APIUserResponse user) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final fullName = _fullUserName(user);
    final orgFunction = ref.watch(currentOrganizationFunctionProvider);
    final orgName = user.organizationName?.trim();

    return SettingsGlassGroup(
      dividerIndent: 16,
      children: [
        InkWell(
          onTap: () => _pushScreen(context, const ProfileScreen()),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
            child: Row(
              children: [
                UserAvatarWidget(
                  avatarUrl: user.avatarUrl,
                  displayName: fullName,
                  userId: user.id,
                  radius: 27,
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        fullName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: onSurface,
                          fontSize: 17.5,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.25,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${user.username} · ${user.role.title}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: onSurface.withAlpha(155),
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Профиль, фото и безопасность',
                        style: TextStyle(
                          color: onSurface.withAlpha(115),
                          fontSize: 12,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          IosStatusPill(
                            label: orgFunction.shortLabel,
                            color: organizationFunctionColor(
                              context,
                              orgFunction,
                            ),
                            icon: organizationFunctionIcon(orgFunction),
                          ),
                          if (orgName != null && orgName.isNotEmpty)
                            Text(
                              orgName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: onSurface.withAlpha(135),
                                fontSize: 11.5,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                Icon(
                  Icons.chevron_right_rounded,
                  color: onSurface.withAlpha(90),
                  size: 22,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// Компактный iOS-баннер при наличии неотправленных офлайн-изменений.
  Widget _buildSyncAlertBanner(BuildContext context, PendingCounts counts) {
    final isError = counts.problems > 0;
    final color = isError ? AppTheme.red(context) : AppTheme.accent(context);

    return SettingsGlassGroup(
      dividerIndent: 16,
      children: [
        SettingsNavTile(
          icon: isError ? Icons.sync_problem_rounded : Icons.cloud_sync_rounded,
          iconColor: color,
          title: isError ? 'Есть ошибки синхронизации' : 'Ожидают отправки',
          subtitle: 'Не отправлено: ${pluralChanges(counts.unsynced)}'
              '${isError ? ' · ошибок: ${counts.problems}' : ''}',
          badgeCount: counts.unsynced,
          badgeIsError: isError,
          onTap: () => _pushScreen(context, const SyncQueueScreen()),
        ),
      ],
    );
  }

  int _countSearchMatches(List<SettingsCategory> categories) {
    final matches = searchSettingsCatalog(categories, _searchQuery);
    final normQ = normalizeSettingsQuery(_searchQuery);
    final currentUser = ref.read(currentUserProvider).asData?.value;
    final matchesProfile = currentUser != null &&
        ('профиль аккаунт аватар фото логин пароль личные данные'.contains(normQ) ||
            normalizeSettingsQuery(_fullUserName(currentUser)).contains(normQ));
    final matchesLogout = 'выйти выход разлогиниться смена аккаунта'.contains(normQ);
    return matches.length + (matchesProfile ? 1 : 0) + (matchesLogout ? 1 : 0);
  }

  /// Результаты живого поиска с подсветкой совпадений и хлебными крошками.
  Widget _buildSearchResultsList(
    BuildContext context, {
    required List<SettingsCategory> categories,
    required bool isSplitView,
  }) {
    final matches = searchSettingsCatalog(categories, _searchQuery);
    final normQ = normalizeSettingsQuery(_searchQuery);

    // Также позволяем находить Профиль и Выход через поиск.
    final currentUser = ref.watch(currentUserProvider).asData?.value;
    final matchesProfile = currentUser != null &&
        ('профиль аккаунт аватар фото логин пароль личные данные'.contains(normQ) ||
            normalizeSettingsQuery(_fullUserName(currentUser)).contains(normQ));
    final matchesLogout = 'выйти выход разлогиниться смена аккаунта'.contains(normQ);

    final totalFound =
        matches.length + (matchesProfile ? 1 : 0) + (matchesLogout ? 1 : 0);

    if (totalFound == 0) {
      final onSurface = Theme.of(context).colorScheme.onSurface;
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.search_off_rounded,
                size: 52,
                color: onSurface.withAlpha(70),
              ),
              const SizedBox(height: 12),
              Text(
                'Ничего не найдено',
                style: TextStyle(
                  color: onSurface,
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Попробуйте другое слово: «тарифы», «квитанции», «долги», «тема» или «ГИС»',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: onSurface.withAlpha(130),
                  fontSize: 13.5,
                  height: 1.35,
                ),
              ),
              const SizedBox(height: 16),
              TextButton.icon(
                onPressed: _cancelSearch,
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('Сбросить поиск'),
              ),
            ],
          ),
        ),
      );
    }

    final onSurface = Theme.of(context).colorScheme.onSurface;
    final rows = <Widget>[];

    if (matchesProfile) {
      rows.add(_buildSearchResultRow(
        context,
        icon: Icons.person_rounded,
        iconColor: AppTheme.green(context),
        title: 'Профиль',
        breadcrumb: 'Аккаунт',
        subtitle: '${_fullUserName(currentUser)} · ${currentUser.role.title}',
        onTap: () {
          _searchFocusNode.unfocus();
          _pushScreen(context, const ProfileScreen());
        },
      ));
    }

    for (final m in matches) {
      rows.add(_buildSearchResultRow(
        context,
        icon: m.entry.icon,
        iconColor: m.entry.iconColor,
        title: m.entry.title,
        breadcrumb: m.breadcrumb,
        subtitle: m.entry.subtitle,
        isDestructive: m.entry.isDestructive,
        onTap: () => _handleSearchMatchTap(m, isSplitView: isSplitView),
      ));
    }

    if (matchesLogout) {
      rows.add(_buildSearchResultRow(
        context,
        icon: Icons.logout_rounded,
        iconColor: AppTheme.red(context),
        title: 'Выйти из аккаунта',
        breadcrumb: 'Аккаунт',
        subtitle: 'Завершить текущую сессию',
        isDestructive: true,
        onTap: () {
          _searchFocusNode.unfocus();
          _handleLogout();
        },
      ));
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 36),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Text(
            'НАЙДЕНО: $totalFound',
            style: TextStyle(
              color: onSurface.withAlpha(135),
              fontSize: 12,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.6,
            ),
          ),
        ),
        SettingsGlassGroup(children: rows),
      ],
    );
  }

  Widget _buildSearchResultRow(
    BuildContext context, {
    required IconData icon,
    required Color iconColor,
    required String title,
    required String breadcrumb,
    required String subtitle,
    bool isDestructive = false,
    required VoidCallback onTap,
  }) {
    final onSurface = Theme.of(context).colorScheme.onSurface;

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        child: Row(
          children: [
            SettingsSquircleIcon(icon: icon, color: iconColor, size: 32),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  HighlightedText(
                    text: title,
                    query: _searchQuery,
                    maxLines: 3,
                    style: TextStyle(
                      color: isDestructive
                          ? AppTheme.red(context)
                          : onSurface,
                      fontSize: 15.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    breadcrumb,
                    style: TextStyle(
                      color: Theme.of(context).brightness == Brightness.dark
                          ? const Color(0xFF81C7FF)
                          : const Color(0xFF00549E),
                      fontSize: 11.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  if (subtitle.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    HighlightedText(
                      text: subtitle,
                      query: _searchQuery,
                      maxLines: 4,
                      style: TextStyle(
                        color: onSurface.withAlpha(190),
                        fontSize: 12,
                        height: 1.25,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 6),
            Icon(
              Icons.chevron_right_rounded,
              color: onSurface.withAlpha(90),
              size: 20,
            ),
          ],
        ),
      ),
    );
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Встроенные виджеты раздела «Оформление и карта»
  // ─────────────────────────────────────────────────────────────────────────

  Widget _buildToggleRow(
    BuildContext ctx, {
    required IconData icon,
    required Color iconColor,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    final onSurface = Theme.of(ctx).colorScheme.onSurface;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        children: [
          SettingsSquircleIcon(icon: icon, color: iconColor, size: 32),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: onSurface,
                    fontSize: 15.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(color: onSurface.withAlpha(135), fontSize: 12.5),
                ),
              ],
            ),
          ),
          Switch.adaptive(
            value: value,
            onChanged: onChanged,
            activeThumbColor: AppTheme.green(ctx),
          ),
        ],
      ),
    );
  }

  Widget _buildThemeSelector(BuildContext ctx, WidgetRef r) {
    final currentTheme = r.watch(themeControllerProvider);
    final isDark = Theme.of(ctx).brightness == Brightness.dark;
    final onSurface = Theme.of(ctx).colorScheme.onSurface;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const SettingsSquircleIcon(
                icon: Icons.dark_mode_rounded,
                color: Color(0xFFAF52DE),
                size: 30,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Тема приложения',
                      style: TextStyle(
                        color: onSurface,
                        fontSize: 15.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      'Системная, светлая или тёмная тема',
                      style: TextStyle(
                        color: onSurface.withAlpha(135),
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _SettingsChoiceGroup(
            count: ThemePreference.values.length,
            changesTheme: true,
            onSelect: (i) => r
                .read(themeControllerProvider.notifier)
                .setTheme(ThemePreference.values[i]),
            builder: (nodes, select) => Container(
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                color: isDark
                    ? Colors.white.withAlpha(14)
                    : Colors.black.withAlpha(14),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  for (final pref in ThemePreference.values)
                    _buildThemeButton(
                      ctx, _themeLabel(pref), pref == currentTheme,
                      nodes[pref.index], () => select(pref.index),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildThemeButton(
    BuildContext ctx,
    String label,
    bool isSelected,
    FocusNode focusNode,
    VoidCallback onSelect,
  ) {
    final isDark = Theme.of(ctx).brightness == Brightness.dark;
    final onSurface = Theme.of(ctx).colorScheme.onSurface;
    final accent = AppTheme.accent(ctx);

    return Expanded(
      child: _FocusableSettingsChoice(
        focusNode: focusNode,
        semanticLabel: 'Тема: $label',
        selected: isSelected,
        borderRadius: BorderRadius.circular(9),
        focusBorderColor: accent,
        onTap: onSelect,
        builder: (hasFocus) => AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: isSelected
                ? (isDark ? const Color(0xFF3A3A3C) : Colors.white)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(9),
            border: hasFocus
                ? Border.all(color: accent, width: 2)
                : null,
            boxShadow: isSelected && !isDark
                ? [
                    BoxShadow(
                      color: Colors.black.withAlpha(18),
                      blurRadius: 4,
                      offset: const Offset(0, 1),
                    ),
                  ]
                : null,
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            style: TextStyle(
              color: isSelected ? onSurface : onSurface.withAlpha(140),
              fontSize: 13.5,
              fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMapTileSelector(BuildContext ctx, WidgetRef r) {
    final currentSource = r.watch(mapTileSourceProvider);
    final onSurface = Theme.of(ctx).colorScheme.onSurface;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SettingsSquircleIcon(
                icon: Icons.map_rounded,
                color: AppTheme.accent(ctx),
                size: 30,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Подложка карты',
                      style: TextStyle(
                        color: onSurface,
                        fontSize: 15.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      'Выберите стиль отображения карты',
                      style: TextStyle(
                        color: onSurface.withAlpha(135),
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _SettingsChoiceGroup(
            count: mapTileDisplayOptions.length,
            onSelect: (i) => r
                .read(mapTileSourceProvider.notifier)
                .setSource(mapTileDisplayOptions[i].source),
            builder: (nodes, select) => SizedBox(
              height: 92,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  spacing: 8,
                  children: [
                    for (int i = 0; i < mapTileDisplayOptions.length; i++)
                      _buildTileOption(
                        ctx, mapTileDisplayOptions[i], currentSource,
                        nodes[i], () => select(i),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTileOption(
    BuildContext ctx,
    MapTileDisplayInfo option,
    MapTileSource currentSource,
    FocusNode focusNode,
    VoidCallback onSelect,
  ) {
    final isSelected = currentSource == option.source;
    final isDark = Theme.of(ctx).brightness == Brightness.dark;
    final onSurface = Theme.of(ctx).colorScheme.onSurface;
    final accent = AppTheme.accent(ctx);

    return _FocusableSettingsChoice(
      focusNode: focusNode,
      semanticLabel: 'Подложка карты: ${option.displayName}',
      selected: isSelected,
      borderRadius: BorderRadius.circular(14),
      focusBorderColor: accent,
      onTap: onSelect,
      builder: (hasFocus) => AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        width: 102,
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
        decoration: BoxDecoration(
          color: isSelected
              ? accent.withAlpha(isDark ? 36 : 22)
              : (isDark ? Colors.white.withAlpha(10) : Colors.black.withAlpha(8)),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: hasFocus || isSelected
                ? accent
                : (isDark ? Colors.white.withAlpha(18) : Colors.black.withAlpha(14)),
            width: hasFocus ? 2.2 : (isSelected ? 1.8 : 0.8),
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(option.icon, style: const TextStyle(fontSize: 22)),
            const SizedBox(height: 5),
            Text(
              option.displayName,
              style: TextStyle(
                color: isSelected ? onSurface : onSurface.withAlpha(155),
                fontSize: 11,
                fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
              ),
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showWebSocketStatsDialog(BuildContext hostContext) {
    return showWebSocketDiagnosticsSheet(hostContext);
  }
}

// ═══════════════════════════════════════════════════
// User Management Screen
// ═══════════════════════════════════════════════════

class UserManagementScreen extends ConsumerStatefulWidget {
  const UserManagementScreen({super.key});

  @override
  ConsumerState<UserManagementScreen> createState() => _UserManagementScreenState();
}

class _UserManagementScreenState extends ConsumerState<UserManagementScreen>
    with WidgetsBindingObserver {
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _searchController.addListener(() {
      setState(() => _searchQuery = _searchController.text.toLowerCase());
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _searchController.dispose();
    super.dispose();
  }

  /// При возвращении из фона — обновляем список пользователей,
  /// чтобы получить актуальные онлайн-статусы из API
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      ref.read(usersWithPresenceProvider.notifier).refresh();
    }
  }

  List<APIUserResponse> _applySearch(List<APIUserResponse> users) {
    if (_searchQuery.isEmpty) return users;
    return users.where((u) {
      final name = _getFullName(u).toLowerCase();
      final username = u.username.toLowerCase();
      final email = u.email.toLowerCase();
      final phone = u.phoneNumber?.toLowerCase() ?? '';
      return name.contains(_searchQuery) ||
          username.contains(_searchQuery) ||
          email.contains(_searchQuery) ||
          phone.contains(_searchQuery);
    }).toList();
  }

  String _getFullName(APIUserResponse user) {
    final parts = [user.lastName, user.firstName, user.middleName]
        .where((s) => s != null && s.trim().isNotEmpty)
        .map((s) => s!.trim())
        .toList();
    if (parts.isNotEmpty) return parts.join(' ');
    if (user.fullName?.trim().isNotEmpty == true) return user.fullName!.trim();
    return user.username;
  }


  String _getLastSeenText(int userId, UsersState usersState) {
    final isOnline = usersState.isUserOnline(userId);
    final lastSeen = usersState.lastSeenFor(userId);
    return TimeFormatter.formatActivitySummary(
      isOnline: isOnline,
      lastLoginAt: lastSeen,
    );
  }


  @override
  Widget build(BuildContext context) {
    // Watch the provider — rebuilds on any presence/user change
    final usersState = ref.watch(usersWithPresenceProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Пользователи'),
        actions: [
          // Создавать пользователей — только с правом user.create.
          // Кнопка была видна всем, кто попал на экран (user.read), и
          // заполненная форма упиралась в 403 на отправке.
          if (ref.watch(permissionStateProvider).hasPermission(PermissionKey.userCreate)) ...[
            IosCircleIconButton(
              icon: Icons.person_add_alt_1_outlined,
              iconColor: AppTheme.accent(context),
              tooltip: 'Создать пользователя',
              onPressed: () => _showCreateUserDialog(context),
            ),
            const SizedBox(width: 12),
          ],
        ],
      ),
      body: usersState.isLoading
          ? const Center(child: CircularProgressIndicator())
          : usersState.error != null
              ? IosEmptyState(
                  icon: Icons.error_outline_rounded,
                  iconColor: AppTheme.red(context),
                  title: 'Ошибка загрузки',
                  subtitle: usersState.error!,
                  action: FilledButton.icon(
                    onPressed: () {
                      ref.read(usersWithPresenceProvider.notifier).refresh();
                    },
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('Повторить'),
                  ),
                )
              : _buildUserList(usersState),
    );
  }

  Widget _buildUserList(UsersState usersState) {
    final filtered = _applySearch(usersState.users);
    final activeUsers = filtered.where((u) => u.isActive && u.isBlocked != true).toList();
    final deactivatedUsers = filtered.where((u) => !u.isActive && u.isBlocked != true).toList();
    final blockedUsers = filtered.where((u) => u.isBlocked == true).toList();

    // Сортировка: онлайн-пользователи поднимаются вверх, затем по имени
    int compareByOnlineThenName(APIUserResponse a, APIUserResponse b) {
      final aOnline = usersState.isUserOnline(a.id);
      final bOnline = usersState.isUserOnline(b.id);
      if (aOnline != bOnline) return aOnline ? -1 : 1;
      return _getFullName(a).toLowerCase().compareTo(_getFullName(b).toLowerCase());
    }

    activeUsers.sort(compareByOnlineThenName);
    deactivatedUsers.sort(compareByOnlineThenName);
    blockedUsers.sort(compareByOnlineThenName);

    return RefreshIndicator(
      onRefresh: () => ref.read(usersWithPresenceProvider.notifier).refresh(),
      child: Center(
        child: IosAdaptiveBody(
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            children: [
              const SizedBox(height: 8),
              IosSearchBar(
                controller: _searchController,
                hintText: 'Поиск пользователей...',
              ),
              const SizedBox(height: 14),

              // Show on map toggle
              IosGlassCard(
                child: SwitchListTile.adaptive(
                  value: ref.watch(mapShowUsersOnMapProvider),
                  onChanged: (v) =>
                      ref.read(mapShowUsersOnMapProvider.notifier).setValue(v),
                  secondary: IosSquircleIcon(
                    icon: Icons.location_on_rounded,
                    color: AppTheme.green(context),
                    size: 32,
                  ),
                  title: const Text(
                    'Показывать пользователей на карте',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w500),
                  ),
                ),
              ),

              const SizedBox(height: 20),

              if (activeUsers.isEmpty && deactivatedUsers.isEmpty && blockedUsers.isEmpty)
                IosEmptyState(
                  icon: Icons.people_outline_rounded,
                  iconColor: AppTheme.accent(context),
                  title: 'Пользователи не найдены',
                  subtitle: _searchQuery.isNotEmpty ? 'Попробуйте изменить запрос' : null,
                ),

              // Active users
              if (activeUsers.isNotEmpty)
                IosGroupedSection(
                  header: 'Активные (${activeUsers.length})',
                  dividerIndent: 72,
                  children: [
                    for (final u in activeUsers) _buildUserTile(u, usersState),
                  ],
                ),

              // Deactivated users (can be re-activated via toggle)
              if (deactivatedUsers.isNotEmpty) ...[
                const SizedBox(height: 20),
                IosGroupedSection(
                  header: 'Деактивированные (${deactivatedUsers.length})',
                  dividerIndent: 72,
                  children: [
                    for (final u in deactivatedUsers)
                      _buildUserTile(u, usersState, isDeactivated: true),
                  ],
                ),
              ],

              // Blocked users (toggle disabled — must unblock first)
              if (blockedUsers.isNotEmpty) ...[
                const SizedBox(height: 20),
                IosGroupedSection(
                  header: 'Заблокированные (${blockedUsers.length})',
                  dividerIndent: 72,
                  children: [
                    for (final u in blockedUsers)
                      _buildUserTile(u, usersState, isBlocked: true),
                  ],
                ),
              ],

              const SizedBox(height: 40),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildUserTile(APIUserResponse user, UsersState usersState, {bool isBlocked = false, bool isDeactivated = false}) {
    final fullName = _getFullName(user);
    final position = user.position?.trim() ?? '';
    final role = user.role.title;
    final phone = user.phoneNumber ?? '';
    final email = user.email;
    final lastSeen = _getLastSeenText(user.id, usersState);
    final isOnline = usersState.isUserOnline(user.id);

    // Build subtitle parts
    final subtitleParts = <String>[];
    if (position.isNotEmpty) subtitleParts.add(position);
    if (email.isNotEmpty) subtitleParts.add(email);
    if (phone.isNotEmpty) subtitleParts.add(phone);

    return InkWell(
      onTap: () {
        Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => UserProfileScreen(user: user)),
        );
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Avatar with online indicator
            Stack(
              children: [
                UserAvatarWidget(
                  avatarUrl: user.avatarUrl,
                  displayName: _getFullName(user),
                  userId: user.id,
                  radius: 22,
                ),
                // Online indicator dot
                if (isOnline)
                  Positioned(
                    bottom: 0,
                    right: 0,
                    child: Container(
                      width: 14,
                      height: 14,
                      decoration: BoxDecoration(
                        color: AppTheme.green(context),
                        shape: BoxShape.circle,
                        border: Border.all(color: Theme.of(context).colorScheme.surface, width: 2),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(width: 12),
            // Info
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (MediaQuery.sizeOf(context).width < 420) ...[
                    Text(
                      fullName,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurface,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    IosStatusPill(
                      label: isBlocked
                          ? 'Заблокирован'
                          : isDeactivated
                              ? 'Деактивирован'
                              : 'Активен',
                      color: isBlocked
                          ? AppTheme.red(context)
                          : isDeactivated
                              ? AppTheme.orange(context)
                              : AppTheme.green(context),
                    ),
                  ] else
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            fullName,
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.onSurface,
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        IosStatusPill(
                          label: isBlocked
                              ? 'Заблокирован'
                              : isDeactivated
                                  ? 'Деактивирован'
                                  : 'Активен',
                          color: isBlocked
                              ? AppTheme.red(context)
                              : isDeactivated
                                  ? AppTheme.orange(context)
                                  : AppTheme.green(context),
                        ),
                      ],
                    ),
                  const SizedBox(height: 3),
                  Text(
                    '$role • ${user.username}',
                    style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 12),
                  ),
                  if (subtitleParts.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitleParts.join(' • '),
                      style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(140), fontSize: 12),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                  if (lastSeen.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      lastSeen,
                      style: TextStyle(
                        color: isOnline ? AppTheme.green(context) : Theme.of(context).colorScheme.onSurface.withAlpha(97),
                        fontSize: 12,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            // Активация/деактивация — право user.update. Без него тумблер
            // показывался, но сервер отвечал 403, и единственным признаком
            // отказа была строчка «Проверьте права доступа» уже ПОСЛЕ
            // подтверждения деактивации.
            Switch.adaptive(
              value: user.isActive && !isBlocked,
              onChanged: (isBlocked ||
                      !ref.watch(permissionStateProvider)
                          .hasPermission(PermissionKey.userUpdate))
                  ? null
                  : (newValue) async {
                final me = ref.read(currentUserProvider).asData?.value;
                if (me == null || me.id == user.id) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(me == null
                          ? 'Дождитесь загрузки своего профиля'
                          : 'Невозможно деактивировать самого себя'),
                    ),
                  );
                  return;
                }

                if (!newValue) {
                  // Confirm deactivation
                  final confirmed = await showIosConfirmDialog(
                    context,
                    title: 'Деактивация',
                    message:
                        'Деактивировать пользователя ${_getFullName(user)}?\n\nПользователь будет отключён от системы и не сможет войти.',
                    confirmLabel: 'Деактивировать',
                    isDestructive: true,
                    icon: Icons.person_off_rounded,
                  );
                  if (!confirmed || !mounted) return;
                }

                final success = await ref
                    .read(usersWithPresenceProvider.notifier)
                    .toggleUserActive(user.id, newValue);

                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        success
                            ? (newValue ? '${_getFullName(user)} активирован' : '${_getFullName(user)} деактивирован')
                            : 'Ошибка. Проверьте права доступа.',
                      ),
                      backgroundColor: success ? AppTheme.green(context) : AppTheme.red(context),
                    ),
                  );
                }
              },
              activeThumbColor: AppTheme.accent(context),
            ),
          ],
        ),
      ),
    );
  }

  // ═══════════════════════════════════════════════════
  // Create User Sheet
  // ═══════════════════════════════════════════════════

  Future<void> _showCreateUserDialog(BuildContext context) async {
    final createdUsername = await showCreateUserSheet(context);
    if (createdUsername != null && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Пользователь $createdUsername создан'),
          backgroundColor: AppTheme.green(context),
        ),
      );
    }
  }
}

// ═══════════════════════════════════════════════════
// User Profile Screen (detailed profile view)
// ═══════════════════════════════════════════════════

class UserProfileScreen extends ConsumerWidget {
  final APIUserResponse user;

  const UserProfileScreen({super.key, required this.user});

  String _getFullName([APIUserResponse? target]) {
    final u = target ?? user;
    final parts = [u.lastName, u.firstName, u.middleName]
        .where((s) => s != null && s.trim().isNotEmpty)
        .map((s) => s!.trim())
        .toList();
    if (parts.isNotEmpty) return parts.join(' ');
    if (u.fullName?.trim().isNotEmpty == true) return u.fullName!.trim();
    return u.username;
  }



  String _formatDate(String? dateStr) {
    if (dateStr == null) return '—';
    try {
      final dt = DateTime.parse(dateStr);
      return '${dt.day.toString().padLeft(2, '0')}.${dt.month.toString().padLeft(2, '0')}.${dt.year}';
    } catch (_) {
      return dateStr;
    }
  }


  void _open2GIS(BuildContext context, double lat, double lng) {
    if (lat == 0 && lng == 0) return;
    final uri = Uri.parse('https://2gis.ru/search/$lat,$lng');
    launchUrl(uri, mode: LaunchMode.externalApplication).catchError((_) {
      // catchError срабатывает после await внутри launchUrl — экран к тому
      // моменту может быть уже закрыт, тогда обращение к context упадёт.
      if (!context.mounted) return false;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Не удалось открыть 2GIS')),
      );
      return false;
    });
  }

  Future<void> _pickAndUploadAvatar(BuildContext context, WidgetRef ref) async {
    try {
      final picker = ImagePicker();
      final picked = await picker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 512,
        maxHeight: 512,
        imageQuality: 80,
      );
      if (picked == null) return;

      final dio = ref.read(dioProvider);
      final userService = UserService(dio);
      if (kIsWeb) {
        await userService.uploadAvatarBytes(
          user.id,
          await picked.readAsBytes(),
          picked.name.isNotEmpty ? picked.name : 'avatar.jpg',
        );
      } else {
        await userService.uploadAvatar(user.id, File(picked.path));
      }
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Аватар обновлён')),
        );
        // Refresh users list in unified reactive notifier
        ref.read(usersWithPresenceProvider.notifier).refresh();
      }
    } catch (e) {
      if (context.mounted) {
        handleMediaPickerError(context, e, fallbackPrefix: 'Ошибка загрузки');
      }
    }
  }

  void _showFullscreenAvatar(BuildContext context, [APIUserResponse? target]) {
    final u = target ?? user;
    if (u.avatarUrl == null || u.avatarUrl!.isEmpty) return;
    final fullUrl = AvatarCacheService.buildAvatarUrl(u.avatarUrl!);
    Navigator.of(context).push(
      PageRouteBuilder(
        opaque: false,
        barrierDismissible: true,
        barrierColor: Colors.black87,
        pageBuilder: (context, animation, secondaryAnimation) {
          return FadeTransition(
            opacity: animation,
            child: Scaffold(
              backgroundColor: Colors.transparent,
              body: GestureDetector(
                onTap: () => Navigator.pop(context),
                child: Center(
                  child: Hero(
                    tag: 'admin_avatar_${u.id}',
                    child: CachedNetworkImage(
                      imageUrl: fullUrl,
                      fit: BoxFit.contain,
                      placeholder: (ctx, url) => const CircularProgressIndicator(color: Colors.white),
                      errorWidget: (ctx, url, err) => const Icon(Icons.error, color: Colors.white, size: 48),
                    ),
                  ),
                ),
              ),
              floatingActionButton: FloatingActionButton(
                mini: true,
                backgroundColor: Colors.white24,
                onPressed: () => Navigator.pop(context),
                child: const Icon(Icons.close, color: Colors.white),
              ),
              floatingActionButtonLocation: FloatingActionButtonLocation.endTop,
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Подписываемся на presence — UI перестраивается при смене онлайн/оффлайн
    // и после редактирования профиля.
    final usersState = ref.watch(usersWithPresenceProvider);
    watchUserRemoval(context, ref, user.id);
    final currentUser =
        usersState.users.where((u) => u.id == user.id).firstOrNull ?? user;
    final isOnline = usersState.isUserOnline(currentUser.id);
    final lastSeen = usersState.lastSeenFor(currentUser.id);
    final hasLocation = usersState.hasLocationFor(currentUser.id);
    final lat = usersState.lastLatFor(currentUser.id) ?? 0;
    final lng = usersState.lastLngFor(currentUser.id) ?? 0;

    // Определяем текст «Последний вход»
    final lastSeenText = TimeFormatter.formatActivitySummary(
      isOnline: isOnline,
      lastLoginAt: lastSeen,
    );

    final perms = ref.watch(permissionStateProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Профиль'),
        actions: [
          IosCirclePopupMenuButton<String>(
            icon: Icons.more_horiz_rounded,
            tooltip: 'Действия',
            onSelected: (value) {
              if (value == 'activity') {
                _showUserAccountActivity(context, ref);
              } else if (value == 'ping_gps') {
                _pingUserLocation(context, ref);
              } else if (value == 'refresh_gps') {
                _refreshLatestLocation(context, ref);
              }
            },
            itemBuilder: (ctx) => [
              if (perms.hasPermission(PermissionKey.userRead)) ...[
                const PopupMenuItem(
                  value: 'ping_gps',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.my_location, color: Colors.teal),
                    title: Text('Запросить GPS (Ping)'),
                  ),
                ),
                PopupMenuItem(
                  value: 'refresh_gps',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.gps_fixed, color: AppTheme.accent(ctx)),
                    title: const Text('Обновить координаты'),
                  ),
                ),
              ],
              if (perms.hasPermission(PermissionKey.actionLogRead))
                const PopupMenuItem(
                  value: 'activity',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.manage_history, color: Colors.indigo),
                    title: Text('История учётной записи'),
                  ),
                ),
            ],
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Center(
          child: IosAdaptiveBody(
            child: Column(
              children: [
                const SizedBox(height: 16),

                // Avatar with camera button
                Stack(
                  children: [
                    GestureDetector(
                      onTap: () => _showFullscreenAvatar(context, currentUser),
                      child: Hero(
                        tag: 'admin_avatar_${currentUser.id}',
                        child: UserAvatarWidget(
                          avatarUrl: currentUser.avatarUrl,
                          displayName: _getFullName(currentUser),
                          userId: currentUser.id,
                          radius: 40,
                        ),
                      ),
                    ),
                    Positioned(
                      bottom: 0,
                      right: 0,
                      child: GestureDetector(
                        onTap: () => _pickAndUploadAvatar(context, ref),
                        child: Container(
                          padding: const EdgeInsets.all(5),
                          decoration: BoxDecoration(
                            color: AppTheme.accent(context),
                            shape: BoxShape.circle,
                            border: Border.all(color: Theme.of(context).scaffoldBackgroundColor, width: 2),
                          ),
                          child: const Icon(Icons.camera_alt_rounded, color: Colors.white, size: 14),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                // Name
                Text(
                  _getFullName(currentUser),
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurface,
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 4),

                // Position
                if (currentUser.position?.isNotEmpty == true)
                  Text(
                    currentUser.position!,
                    style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(140), fontSize: 15),
                  ),
                const SizedBox(height: 10),

                // Состояние учётной записи (единое со списком) + онлайн-присутствие раздельно (S10).
                Builder(
                  builder: (ctx) {
                    final isBlocked = currentUser.isBlocked == true;
                    final isDeactivated = !currentUser.isActive && !isBlocked;
                    final accountLabel = isBlocked
                        ? 'Заблокирован'
                        : isDeactivated
                            ? 'Деактивирован'
                            : 'Активен';
                    final accountColor = isBlocked
                        ? AppTheme.red(ctx)
                        : isDeactivated
                            ? AppTheme.orange(ctx)
                            : AppTheme.green(ctx);
                    return Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      alignment: WrapAlignment.center,
                      children: [
                        IosStatusPill(
                          label: accountLabel,
                          color: accountColor,
                        ),
                        IosStatusPill(
                          label: isOnline ? 'Онлайн' : 'Не в сети',
                          color: isOnline
                              ? AppTheme.green(ctx)
                              : Theme.of(ctx).colorScheme.onSurface.withAlpha(140),
                          showDot: isOnline,
                        ),
                      ],
                    );
                  },
                ),

                const SizedBox(height: 24),

                // Действия над пользователем — каждое по своему праву.
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    if (perms.hasPermission(PermissionKey.userUpdate))
                      _buildActionButton(context, Icons.edit_rounded, 'Редакт.', AppTheme.green(context), () {
                        _showEditUserDialog(context, currentUser);
                      }),
                    _buildActionButton(
                      context,
                      Icons.map_rounded,
                      'На карте',
                      hasLocation ? AppTheme.accent(context) : Theme.of(context).colorScheme.onSurface.withAlpha(90),
                      hasLocation
                          ? () => _open2GIS(context, lat, lng)
                          : () {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(content: Text('Местоположение пока неизвестно')),
                              );
                            },
                    ),
                    if (perms.hasPermission(PermissionKey.userUpdate))
                      _buildActionButton(context, Icons.vpn_key_rounded, 'Пароль', AppTheme.orange(context), () {
                        _showChangePasswordDialog(context, ref, currentUser);
                      }),
                    if (perms.hasPermission(PermissionKey.actionLogRead))
                      _buildActionButton(context, Icons.article_rounded, 'Журнал', Colors.purpleAccent, () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => ActionLogListScreen(initialUserId: currentUser.id),
                          ),
                        );
                      }),
                  ],
                ),

                if (perms.hasPermission(PermissionKey.userUpdate) ||
                    perms.hasPermission(PermissionKey.userManagePermissions)) ...[
                  const SizedBox(height: 14),

                  // Reassign sites button (second row)
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      if (perms.hasPermission(PermissionKey.userUpdate))
                        _buildActionButton(context, Icons.swap_horiz_rounded, 'Передать\nучастки', Colors.deepOrangeAccent, () {
                          _showReassignDialog(context, ref);
                        }),
                      // Матрицу прав меняет только тот, кому это разрешено.
                      if (perms.hasPermission(PermissionKey.userManagePermissions))
                        _buildActionButton(context, Icons.tune_rounded, 'Права\nдоступа', AppTheme.accent(context), () {
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => PermissionEditorScreen(
                                userId: currentUser.id,
                                userName: _getFullName(currentUser),
                              ),
                            ),
                          );
                        }),
                    ],
                  ),
                ],

                const SizedBox(height: 24),

                // Data section
                const Align(
                  alignment: Alignment.centerLeft,
                  child: IosSectionHeader('Данные'),
                ),

                IosGlassCard(
                  child: Column(
                    children: [
                      _buildDataRow(context, 'Логин', currentUser.username),
                      _buildRowDivider(context),
                      _buildDataRow(context, 'Email', currentUser.email.isNotEmpty ? currentUser.email : '—'),
                      _buildRowDivider(context),
                      _buildDataRow(context, 'ФИО', _getFullName(currentUser)),
                      if (currentUser.phoneNumber?.trim().isNotEmpty == true) ...[
                        _buildRowDivider(context),
                        _buildDataRow(context, 'Телефон', currentUser.phoneNumber!.trim()),
                      ],
                      _buildRowDivider(context),
                      _buildDataRow(context, 'Должность', currentUser.position?.trim().isNotEmpty == true ? currentUser.position!.trim() : '—'),
                      _buildRowDivider(context),
                      _buildDataRow(context, 'Роль', currentUser.role.title),
                      _buildRowDivider(context),
                      _buildDataRow(
                        context,
                        'Редактирование без сети',
                        currentUser.canEditOffline ? 'Включён' : 'Отключён',
                        valueColor: currentUser.canEditOffline ? AppTheme.green(context) : AppTheme.red(context),
                      ),
                      if (currentUser.notes?.trim().isNotEmpty == true) ...[
                        _buildRowDivider(context),
                        _buildDataRow(context, 'Заметки', currentUser.notes!.trim()),
                      ],
                      _buildRowDivider(context),
                      _buildDataRow(context, 'Создан', _formatDate(currentUser.createdAt)),
                      _buildRowDivider(context),
                      _buildDataRow(
                        context,
                        'Последний вход',
                        lastSeenText,
                        valueColor: isOnline ? AppTheme.green(context) : null,
                      ),
                      // Кнопка «Последнее местоположение» — если есть координаты
                      if (hasLocation) ...[
                        _buildRowDivider(context),
                        _buildLocationRow(context, lat, lng),
                      ],
                      if (perms.hasPermission(PermissionKey.userRead)) ...[
                        _buildRowDivider(context),
                        IosNavTile(
                          icon: Icons.my_location_rounded,
                          iconColor: Colors.teal,
                          title: 'Запросить координаты',
                          subtitle: 'Отправить запрос геопозиции на устройство',
                          trailing: const Icon(Icons.send_rounded, color: Colors.teal, size: 16),
                          showChevron: false,
                          onTap: () => _pingUserLocation(context, ref),
                        ),
                      ],
                      if (perms.hasPermission(PermissionKey.actionLogRead)) ...[
                        _buildRowDivider(context),
                        IosNavTile(
                          icon: Icons.manage_history_rounded,
                          iconColor: Colors.indigo,
                          title: 'История изменений',
                          subtitle: 'Входы, выходы и изменения профиля',
                          onTap: () => _showUserAccountActivity(context, ref),
                        ),
                      ],
                    ],
                  ),
                ),

                const SizedBox(height: 40),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _pingUserLocation(BuildContext context, WidgetRef ref) async {
    try {
      final res = await ref.read(userServiceProvider).pingUserLocation(user.id);
      if (!context.mounted) return;

      final isOnline = res['is_online'] == true;
      final apnsDevices = (res['apns_devices'] as num?)?.toInt() ?? 0;

      late final String title;
      late final String subtitle;
      late final Color color;
      late final IconData icon;

      if (isOnline && apnsDevices > 0) {
        title = 'Запрос координат отправлен';
        subtitle = 'Сотрудник онлайн — координаты обновятся через несколько секунд. '
            'Дополнительно push на $apnsDevices устр.';
        color = AppTheme.green(context);
        icon = Icons.check_circle_outline_rounded;
      } else if (isOnline) {
        title = 'Запрос координат отправлен';
        subtitle = 'Сотрудник онлайн — координаты обновятся через несколько секунд';
        color = AppTheme.green(context);
        icon = Icons.check_circle_outline_rounded;
      } else if (apnsDevices > 0) {
        title = 'Push-уведомление отправлено';
        subtitle = 'Сотрудник не в сети — тихий push на $apnsDevices устр. '
            'Координаты придут, когда приложение проснётся (до 15 мин)';
        color = AppTheme.orange(context);
        icon = Icons.notifications_active_outlined;
      } else {
        title = 'Запрос отправлен';
        subtitle = 'Координаты обновятся при следующем подключении устройства';
        color = AppTheme.accent(context);
        icon = Icons.wifi_rounded;
      }

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, color: Colors.white, size: 22),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                    const SizedBox(height: 3),
                    Text(subtitle, style: const TextStyle(fontSize: 12.5, color: Colors.white70)),
                  ],
                ),
              ),
            ],
          ),
          backgroundColor: color,
          duration: const Duration(seconds: 5),
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        ),
      );
      await Future.delayed(const Duration(seconds: 2));
      if (!context.mounted) return;
      await _refreshLatestLocation(context, ref, silentIfMissing: true);
    } on DioException catch (e) {
      if (!context.mounted) return;
      final statusCode = e.response?.statusCode;
      String msg;
      if (statusCode == 404) {
        msg = 'Сотрудник не в сети и устройства для push не найдены';
      } else {
        final detail = e.response?.data is Map
            ? (e.response?.data['detail'] ?? e.message)
            : e.message;
        msg = 'Не удалось запросить координаты: $detail';
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Row(
            children: [
              const Icon(Icons.location_off_rounded, color: Colors.white, size: 20),
              const SizedBox(width: 10),
              Expanded(child: Text(msg)),
            ],
          ),
          backgroundColor: AppTheme.orange(context),
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        ),
      );
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Ошибка: $e'), backgroundColor: AppTheme.red(context)),
      );
    }
  }

  Future<void> _refreshLatestLocation(
    BuildContext context,
    WidgetRef ref, {
    bool silentIfMissing = false,
  }) async {
    try {
      final loc = await ref.read(userServiceProvider).getLatestUserLocation(user.id);
      final lat = (loc['latitude'] as num?)?.toDouble();
      final lng = (loc['longitude'] as num?)?.toDouble();
      DateTime? ts;
      if (loc['timestamp'] != null) {
        ts = DateTime.tryParse(loc['timestamp'].toString());
      }
      if (lat != null && lng != null) {
        ref.read(usersWithPresenceProvider.notifier).updateUserLocation(user.id, lat, lng, timestamp: ts);
        if (!context.mounted || silentIfMissing) return;
        final device = [loc['device_model'], loc['device_os']]
            .where((x) => x != null && x.toString().isNotEmpty)
            .join(' · ');
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '📍 ${lat.toStringAsFixed(5)}, ${lng.toStringAsFixed(5)}'
              '${device.isNotEmpty ? ' ($device)' : ''}',
            ),
            backgroundColor: AppTheme.green(context),
          ),
        );
      }
    } on DioException catch (e) {
      if (silentIfMissing || !context.mounted) return;
      final detail = e.response?.data is Map
          ? (e.response?.data['detail'] ?? e.message)
          : e.message;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Координаты недоступны: $detail'), backgroundColor: AppTheme.orange(context)),
      );
    } catch (_) {}
  }

  Future<void> _showUserAccountActivity(BuildContext context, WidgetRef ref) async {
    // Русские названия полей для fallback перевода
    const userFieldLabels = <String, String>{
      'last_name': 'Фамилия',
      'first_name': 'Имя',
      'middle_name': 'Отчество',
      'phone_number': 'Телефон',
      'position': 'Должность',
      'role': 'Роль',
      'username': 'Логин',
      'email': 'Email',
      'notes': 'Заметки',
      'is_active': 'Активен',
      'can_edit_offline': 'Редактирование без сети',
      'password': 'Пароль',
      'organization_id': 'Организация',
      'avatar': 'Аватар',
    };

    // Русские названия действий
    const actionLabels = <String, String>{
      'login': 'Вход в систему',
      'logout': 'Выход из системы',
      'create': 'Создание профиля',
      'update': 'Изменение профиля',
      'delete': 'Удаление профиля',
    };

    // Цвета и иконки для типов действий
    Color actionColor(BuildContext ctx, String action) {
      switch (action) {
        case 'login':
        case 'create':
          return AppTheme.green(ctx);
        case 'logout':
          return AppTheme.orange(ctx);
        case 'delete':
          return AppTheme.red(ctx);
        default:
          return AppTheme.systemIndigo;
      }
    }

    IconData actionIcon(String action) {
      switch (action) {
        case 'login':
          return Icons.login_rounded;
        case 'logout':
          return Icons.logout_rounded;
        case 'create':
          return Icons.person_add_rounded;
        case 'update':
          return Icons.edit_rounded;
        case 'delete':
          return Icons.person_remove_rounded;
        default:
          return Icons.history_rounded;
      }
    }

    String formatTimestamp(String? raw) {
      if (raw == null || raw.isEmpty) return '';
      final dt = DateTime.tryParse(raw);
      if (dt == null) return raw;
      final local = dt.toLocal();
      final d = local.day.toString().padLeft(2, '0');
      final m = local.month.toString().padLeft(2, '0');
      final y = local.year.toString().substring(2);
      final h = local.hour.toString().padLeft(2, '0');
      final min = local.minute.toString().padLeft(2, '0');
      return '$d.$m.$y в $h:$min';
    }

    String formatFieldValue(dynamic v) {
      if (v == null || (v is String && v.isEmpty)) return '—';
      if (v is bool) return v ? 'Да' : 'Нет';
      if (v == 'true') return 'Да';
      if (v == 'false') return 'Нет';
      return v.toString();
    }

    // Строит текст изменений: предпочитает message_details с бекенда
    String buildChangeText(Map<String, dynamic> row) {
      // Если бекенд уже вернул message_details — берём его
      final msgDetails = row['message_details'];
      if (msgDetails is String && msgDetails.isNotEmpty) return msgDetails;

      // Fallback: формируем из changes
      final changes = row['changes'];
      if (changes is! Map || changes.isEmpty) return '';
      final lines = <String>[];
      for (final entry in changes.entries) {
        final label = userFieldLabels[entry.key] ?? entry.key;
        final val = entry.value;
        if (val is Map && val.containsKey('old') && val.containsKey('new')) {
          lines.add('$label: ${formatFieldValue(val['old'])} → ${formatFieldValue(val['new'])}');
        } else {
          lines.add('$label: ${formatFieldValue(val)}');
        }
      }
      return lines.join('\n');
    }

    final onSurfaceColor = Theme.of(context).colorScheme.onSurface;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        height: MediaQuery.of(ctx).size.height * 0.78,
        decoration: BoxDecoration(
          color: Theme.of(ctx).scaffoldBackgroundColor,
          borderRadius: const BorderRadius.vertical(
            top: Radius.circular(AppTheme.sheetCornerRadius),
          ),
          border: Border(
            top: BorderSide(color: AppTheme.glassBorder(ctx), width: 0.9),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            IosSheetHeader(
              title: 'История профиля',
              subtitle: _getFullName(),
              icon: Icons.manage_history_rounded,
              iconColor: Colors.indigo,
              onClose: () => Navigator.pop(ctx),
            ),
            // Body (live realtime stream for user profile / session history)
            Expanded(
              child: _UserAccountActivityList(
                userId: user.id,
                actionLabels: actionLabels,
                actionColor: actionColor,
                actionIcon: actionIcon,
                formatTimestamp: formatTimestamp,
                buildChangeText: buildChangeText,
                onSurfaceColor: onSurfaceColor,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLocationRow(BuildContext context, double lat, double lng) {
    final accent = AppTheme.accent(context);
    return IosNavTile(
      icon: Icons.location_on_rounded,
      iconColor: accent,
      title: 'Последнее местоположение',
      subtitle: '${lat.toStringAsFixed(5)}, ${lng.toStringAsFixed(5)}',
      showChevron: false,
      trailing: IosStatusPill(
        label: '2GIS',
        icon: Icons.open_in_new_rounded,
        color: accent,
      ),
      onTap: () => _open2GIS(context, lat, lng),
    );
  }

  Widget _buildActionButton(BuildContext context, IconData icon, String label, Color color, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        children: [
          IosSquircleIcon(
            icon: icon,
            color: color,
            size: 50,
            iconSize: 24,
          ),
          const SizedBox(height: 6),
          Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurface.withAlpha(160),
              fontSize: 12,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDataRow(BuildContext context, String label, String value, {Color? valueColor}) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Row(
        children: [
          Flexible(
            child: Text(label, style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(140), fontSize: 15)),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: TextStyle(color: valueColor ?? Theme.of(context).colorScheme.onSurface, fontSize: 15),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRowDivider(BuildContext context) {
    return Divider(
      height: 1,
      color: Theme.of(context).colorScheme.onSurface.withAlpha(15),
      indent: 16,
      endIndent: 16,
    );
  }

  // ═══════════════════════════════════════════════════
  // Edit User Sheet (единый iOS 27.2.1 стиль с CreateUserSheet)
  // ═══════════════════════════════════════════════════

  static Future<void> _showEditUserDialog(
    BuildContext context,
    APIUserResponse user,
  ) async {
    final updated = await showEditUserSheet(context, user);
    if (updated != null && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Пользователь ${updated.username} обновлён'),
          backgroundColor: AppTheme.green(context),
        ),
      );
    }
  }

  // ═══════════════════════════════════════════════════
  // Change Password Sheet (единый iOS 27.2.1 стиль)
  // ═══════════════════════════════════════════════════

  static Future<void> _showChangePasswordDialog(
    BuildContext context,
    WidgetRef ref,
    APIUserResponse user,
  ) async {
    final changed = await showAdminChangePasswordSheet(
      context,
      subtitle: '@${user.username}',
      onSave: (newPassword) async {
        await ref.read(userServiceProvider).changeUserPasswordByAdmin(
              userId: user.id,
              newPassword: newPassword,
            );
      },
    );
    if (changed && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Пароль ${user.username} изменён'),
          backgroundColor: AppTheme.green(context),
        ),
      );
    }
  }

  // ═══════════════════════════════════════════════════
  // Reassign Sites Dialog
  // ═══════════════════════════════════════════════════

  void _showReassignDialog(BuildContext context, WidgetRef ref) {
    final usersAsync = ref.read(usersProvider);
    
    usersAsync.when(
      data: (users) {
        // Filter managers (exclude current user)
        final managers = users
            .where((u) => u.role == UserRole.manager && u.id != user.id)
            .toList();
        
        if (managers.isEmpty) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Нет доступных начальников участка для передачи')),
          );
          return;
        }

        APIUserResponse? selectedManager;
        bool isLoading = false;

        showDialog(
          context: context,
          builder: (ctx) => StatefulBuilder(
            builder: (ctx, setDialogState) {
              return AlertDialog(
                backgroundColor: Theme.of(context).colorScheme.surface,
                title: Text(
                  'Передать участки от\n${_getFullName()}',
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurface,
                    fontWeight: FontWeight.w600,
                    fontSize: 16,
                  ),
                ),
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Все котельные этого начальника будут переданы выбранному сотруднику. Номер участка также изменится.',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurface.withAlpha(140),
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 16),
                    DropdownButtonFormField<APIUserResponse>(
                      initialValue: selectedManager,
                      dropdownColor: Theme.of(context).colorScheme.surface,
                      isExpanded: true,
                      decoration: InputDecoration(
                        labelText: 'Новый начальник',
                        labelStyle: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(140)),
                      ),
                      items: managers.map((m) {
                        final name = [m.lastName, m.firstName, m.middleName]
                            .where((s) => s != null && s.trim().isNotEmpty)
                            .map((s) => s!.trim())
                            .join(' ');
                        final label = name.isNotEmpty ? name : m.username;
                        return DropdownMenuItem<APIUserResponse>(
                          value: m,
                          child: Text(label, style: TextStyle(color: Theme.of(context).colorScheme.onSurface)),
                        );
                      }).toList(),
                      onChanged: (v) => setDialogState(() => selectedManager = v),
                    ),
                  ],
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: Text('Отмена', style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withAlpha(140))),
                  ),
                  ElevatedButton(
                    onPressed: selectedManager == null || isLoading
                        ? null
                        : () async {
                            setDialogState(() => isLoading = true);
                            try {
                              final result = await ref.read(boilerHouseServiceProvider).reassignManager(
                                    oldManagerId: user.id,
                                    newManagerId: selectedManager!.id,
                                  );
                              if (ctx.mounted) {
                                Navigator.pop(ctx);
                              }
                              if (context.mounted) {
                                final newName = [selectedManager!.lastName, selectedManager!.firstName]
                                    .where((s) => s != null && s.trim().isNotEmpty)
                                    .map((s) => s!.trim())
                                    .join(' ');
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text('✅ Передано ${result.updatedCount} котельных → $newName'),
                                    backgroundColor: AppTheme.green(context),
                                  ),
                                );
                              }
                            } on DioException catch (e) {
                              final detail = e.response?.data is Map
                                  ? (e.response?.data['detail'] ?? e.message)
                                  : e.message;
                              setDialogState(() => isLoading = false);
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text('Ошибка: $detail'),
                                    backgroundColor: AppTheme.red(context),
                                  ),
                                );
                              }
                            } catch (e) {
                              setDialogState(() => isLoading = false);
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text('Ошибка: $e'), backgroundColor: AppTheme.red(context)),
                                );
                              }
                            }
                          },
                    style: ElevatedButton.styleFrom(backgroundColor: Colors.deepOrangeAccent),
                    child: isLoading
                        ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                        : const Text('Передать', style: TextStyle(color: Colors.white)),
                  ),
                ],
              );
            },
          ),
        );
      },
      loading: () => ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Загрузка пользователей...')),
      ),
      error: (err, _) => ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Ошибка: $err')),
      ),
    );
  }
}

/// Живой список истории учётной записи пользователя в модальном листе
/// (автоматически обновляется по WebSocket без ручного pull-to-refresh).
class _UserAccountActivityList extends ConsumerStatefulWidget {
  final int userId;
  final Map<String, String> actionLabels;
  final Color Function(BuildContext, String) actionColor;
  final IconData Function(String) actionIcon;
  final String Function(String?) formatTimestamp;
  final String Function(Map<String, dynamic>) buildChangeText;
  final Color onSurfaceColor;

  const _UserAccountActivityList({
    required this.userId,
    required this.actionLabels,
    required this.actionColor,
    required this.actionIcon,
    required this.formatTimestamp,
    required this.buildChangeText,
    required this.onSurfaceColor,
  });

  @override
  ConsumerState<_UserAccountActivityList> createState() =>
      _UserAccountActivityListState();
}

class _UserAccountActivityListState
    extends ConsumerState<_UserAccountActivityList>
    with RealtimeScreenMixin<_UserAccountActivityList> {
  List<Map<String, dynamic>> _items = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
    subscribeRealtime(
      {'user', 'session_event', 'action_log', 'presence'},
      onEvents: (_) => _load(silent: true),
    );
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final rows = await ref.read(userServiceProvider).getUserActivity(widget.userId);
      if (!mounted) return;
      setState(() {
        _items = rows;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      if (!silent || _items.isEmpty) {
        setState(() {
          _error = '$e';
          _loading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return IosEmptyState(
        icon: Icons.error_outline_rounded,
        iconColor: AppTheme.red(context),
        title: 'Не удалось загрузить историю',
        subtitle: _error!,
      );
    }
    if (_items.isEmpty) {
      return const IosEmptyState(
        icon: Icons.history_toggle_off_rounded,
        iconColor: Colors.indigo,
        title: 'Записей пока нет',
        subtitle: 'История появится после первого входа\nили изменения профиля',
      );
    }
    return RefreshIndicator(
      onRefresh: () => _load(silent: true),
      child: ListView.builder(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        itemCount: _items.length,
        itemBuilder: (_, i) {
          final row = _items[i];
          final action = row['action_type']?.toString() ?? 'update';
          final color = widget.actionColor(context, action);
          final icon = widget.actionIcon(action);
          final label =
              row['message']?.toString() ?? widget.actionLabels[action] ?? action;
          final ts = widget.formatTimestamp(row['timestamp']?.toString());
          final actorName = row['user_name']?.toString() ?? '';
          final changeText = widget.buildChangeText(row);
          final showActor =
              actorName.isNotEmpty && action != 'login' && action != 'logout';

          return IosGlassCard(
            margin: const EdgeInsets.only(bottom: 10),
            child: IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(width: 4, color: color),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 12, 14, 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              IosSquircleIcon(
                                icon: icon,
                                color: color,
                                size: 30,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  label,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w600, fontSize: 14),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Icon(Icons.schedule_rounded,
                                  size: 13,
                                  color: widget.onSurfaceColor.withAlpha(110)),
                              const SizedBox(width: 4),
                              Text(
                                ts,
                                style: TextStyle(
                                    fontSize: 12,
                                    color: widget.onSurfaceColor.withAlpha(130)),
                              ),
                              if (showActor) ...[
                                const SizedBox(width: 14),
                                Icon(Icons.person_outline_rounded,
                                    size: 13,
                                    color: widget.onSurfaceColor.withAlpha(110)),
                                const SizedBox(width: 4),
                                Expanded(
                                  child: Text(
                                    actorName,
                                    style: TextStyle(
                                        fontSize: 12,
                                        color: widget.onSurfaceColor.withAlpha(130)),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ],
                          ),
                          if (changeText.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: AppTheme.subtleFill(context),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                    color: widget.onSurfaceColor.withAlpha(15)),
                              ),
                              child: Text(
                                changeText,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: widget.onSurfaceColor.withAlpha(175),
                                  height: 1.5,
                                ),
                              ),
                            ),
                          ],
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
}

// У темы и подложки фиксированные наборы вариантов. Держим все кнопки
// смонтированными, чтобы с первой можно было перейти сразу к последней.
class _SettingsChoiceGroup extends StatefulWidget {
  final int count;
  final ValueChanged<int> onSelect;
  final bool changesTheme;
  final Widget Function(List<FocusNode>, ValueChanged<int>) builder;

  const _SettingsChoiceGroup({
    this.changesTheme = false,
    required this.count,
    required this.onSelect,
    required this.builder,
  });

  @override
  State<_SettingsChoiceGroup> createState() => _SettingsChoiceGroupState();
}

class _SettingsChoiceGroupState extends State<_SettingsChoiceGroup> {
  late final _nodes = List.generate(widget.count, (_) => FocusNode());

  @override
  void dispose() {
    for (final node in _nodes) {
      node.dispose();
    }
    super.dispose();
  }

  int _selection = 0;

  void _select(int index) {
    final target = _nodes[index];
    final selection = ++_selection;
    target.requestFocus();
    widget.onSelect(index);
    if (kIsWeb && widget.changesTheme) {
      _retainThemeFocus(target, selection);
    }
  }

  // На Web при смене темы фокус может сброситься на страницу дважды:
  // после смены выбранной кнопки и после обновления палитры MaterialApp.
  Future<void> _retainThemeFocus(FocusNode target, int selection) async {
    bool restoreIfLost() {
      if (!mounted || selection != _selection) return false;
      if (ModalRoute.isCurrentOf(context) == false) return false;
      if (target.hasFocus) return true;
      final current = FocusManager.instance.primaryFocus;
      // Не перехватываем фокус, если пользователь уже перешёл дальше.
      if (current?.context != null && current is! FocusScopeNode) return false;
      target.requestFocus();
      return true;
    }

    await WidgetsBinding.instance.endOfFrame;
    if (!restoreIfLost()) return;
    await Future<void>.delayed(kThemeAnimationDuration);
    await WidgetsBinding.instance.endOfFrame;
    restoreIfLost();
  }

  void _move(int delta) {
    final current = _nodes.indexWhere((node) => node.hasFocus);
    if (current >= 0) _select((current + delta) % _nodes.length);
  }

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _move(-1),
      const SingleActivator(LogicalKeyboardKey.arrowRight): () => _move(1),
    },
    child: widget.builder(_nodes, _select),
  );
}

class _FocusableSettingsChoice extends StatefulWidget {
  final FocusNode focusNode;
  final String semanticLabel;
  final bool selected;
  final BorderRadius borderRadius;
  final Color focusBorderColor;
  final VoidCallback onTap;
  final Widget Function(bool hasFocus) builder;

  const _FocusableSettingsChoice({
    required this.focusNode,
    required this.semanticLabel,
    required this.selected,
    required this.borderRadius,
    required this.focusBorderColor,
    required this.onTap,
    required this.builder,
  });

  @override
  State<_FocusableSettingsChoice> createState() =>
      _FocusableSettingsChoiceState();
}

class _FocusableSettingsChoiceState extends State<_FocusableSettingsChoice> {
  bool _hasFocus = false;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: widget.selected,
      label: widget.semanticLabel,
      child: Material(
        color: Colors.transparent,
        borderRadius: widget.borderRadius,
        child: InkWell(
          focusNode: widget.focusNode,
          borderRadius: widget.borderRadius,
          focusColor: widget.focusBorderColor.withAlpha(36),
          onFocusChange: (focused) {
            if (focused) {
              final scroll = Scrollable.maybeOf(context, axis: Axis.horizontal);
              final box = context.findRenderObject();
              if (scroll != null && box != null) {
                scroll.position.ensureVisible(box, alignment: 0.5);
              }
            }
            if (_hasFocus != focused) {
              setState(() => _hasFocus = focused);
            }
          },
          onTap: widget.onTap,
          child: ExcludeSemantics(child: widget.builder(_hasFocus)),
        ),
      ),
    );
  }
}

/// Отдельный экран настройки функции организации (УК / РСО) с предупреждением
/// о последствиях перед выбором и подтверждением со списком затронутых домов (V34, S04).
class OrganizationFunctionScreen extends ConsumerStatefulWidget {
  final String? organizationName;
  final bool canChange;

  const OrganizationFunctionScreen({
    super.key,
    this.organizationName,
    required this.canChange,
  });

  @override
  ConsumerState<OrganizationFunctionScreen> createState() =>
      _OrganizationFunctionScreenState();
}

class _OrganizationFunctionScreenState
    extends ConsumerState<OrganizationFunctionScreen> {
  bool _isUpdating = false;

  String _dioMessage(Object e) {
    if (e is DioException) {
      final data = e.response?.data;
      if (data is Map && data['detail'] != null) return data['detail'].toString();
      return e.message ?? e.toString();
    }
    return e.toString();
  }

  Future<void> _updateCurrentOrgFunction(OrganizationFunction fn) async {
    if (_isUpdating) return;
    setState(() => _isUpdating = true);
    try {
      final service = ref.read(organizationServiceProvider);
      final orgId = ref.read(currentOrganizationProvider);
      final previous = ref.read(currentOrganizationFunctionProvider);
      final current = await service.getCurrent();
      if (!mounted || ref.read(currentOrganizationProvider) != orgId) return;
      if (current.organizationFunction != previous) {
        ref
            .read(currentOrganizationFunctionProvider.notifier)
            .set(current.organizationFunction);
        throw StateError(
          'Функция организации уже изменилась. Проверьте новое значение.',
        );
      }
      List<SavedLocationResponse>? affected = const [];
      if (previous.isRsoOnly != fn.isRsoOnly) {
        try {
          final houses = await readServerSnapshot(
            ref.read(dioProvider),
            '/locations/',
            query: const {'off_balance': 'all', 'force_refresh': true},
            decode: SavedLocationResponse.fromJson,
            checkCurrent: () {
              if (!mounted || ref.read(currentOrganizationProvider) != orgId) {
                throw StateError('Организация изменилась');
              }
            },
          );
          affected = houses
              .where((house) =>
                  house.isOffBalanceFor(isRsoOnly: previous.isRsoOnly) !=
                  house.isOffBalanceFor(isRsoOnly: fn.isRsoOnly))
              .toList();
        } catch (_) {
          affected = null;
        }
      }
      if (!mounted || ref.read(currentOrganizationProvider) != orgId) return;
      final impacted = affected;
      setState(() => _isUpdating = false);
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: const Text('Изменить функцию организации?'),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(current.name,
                  style: const TextStyle(fontWeight: FontWeight.w700)),
              Text('${previous.title} → ${fn.title}'),
              const SizedBox(height: 8),
              const Text('Режим изменится сразу для всех сотрудников.'),
              Text(fn.description),
              const SizedBox(height: 8),
              if (impacted == null)
                const Text('Не удалось проверить список затронутых домов.')
              else
                Text('Домов с изменением баланса: ${impacted.length}'),
              if (previous.isRsoOnly != fn.isRsoOnly)
                Text(fn.isRsoOnly
                    ? 'Дома без котельной могут выйти из начислений и отчётов. Ручные решения сохранятся.'
                    : 'Дома, снятые автоматически из-за отсутствия котельной, вернутся на баланс.'),
              if (impacted != null)
                for (final house in impacted) Text('• ${house.name}'),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Изменить режим'),
            ),
          ],
        ),
      );
      if (confirmed != true ||
          !mounted ||
          ref.read(currentOrganizationProvider) != orgId ||
          ref.read(currentOrganizationFunctionProvider) != previous ||
          !identical(service, ref.read(organizationServiceProvider))) {
        return;
      }
      setState(() => _isUpdating = true);
      final updated = await service.updateCurrentFunction(
        fn,
        ifUnmodifiedSince: current.updatedAt,
      );
      if (!mounted || ref.read(currentOrganizationProvider) != orgId) return;
      await TenantService.setOrganizationFunction(updated.organizationFunction);
      if (!mounted || ref.read(currentOrganizationProvider) != orgId) return;
      ref
          .read(currentOrganizationFunctionProvider.notifier)
          .set(updated.organizationFunction);
      ref.invalidate(currentUserProvider);
      ref.invalidate(mapFilterProvider);
      ref.invalidate(mapDataProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Функция организации: ${updated.organizationFunction.title}',
            ),
            backgroundColor: AppTheme.green(context),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Не удалось сохранить функцию: ${_dioMessage(e)}'),
            backgroundColor: AppTheme.red(context),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isUpdating = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final orgFunction = ref.watch(currentOrganizationFunctionProvider);
    final currentUser = ref.watch(currentUserProvider).asData?.value;
    final orgName =
        widget.organizationName ?? currentUser?.organizationName?.trim();
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final warnColor = AppTheme.orange(context);

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        title: const Text('Функция организации'),
        centerTitle: true,
      ),
      body: Align(
        alignment: Alignment.topCenter,
        child: IosAdaptiveBody(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 36),
            children: [
              // Предупреждение о последствиях ДО переключателя (V34).
              Container(
                key: const ValueKey('org_function_warning_banner'),
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: warnColor.withAlpha(22),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: warnColor.withAlpha(110)),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.warning_amber_rounded,
                        color: warnColor, size: 22),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.canChange
                                ? 'Изменение применяется мгновенно для всех сотрудников организации.'
                                : 'Режим организации задаётся администратором или суперадмином.',
                            style: TextStyle(
                              color: onSurface,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Режим определяет набор доступных разделов (котельные, теплотрассы, УК/РСО) и состав домов на балансе. Перед применением будет показан список затронутых домов для подтверждения.',
                            style: TextStyle(
                              color: onSurface.withAlpha(175),
                              fontSize: 12.5,
                              height: 1.35,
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
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (orgName != null && orgName.isNotEmpty) ...[
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              orgName,
                              style: TextStyle(
                                color: onSurface,
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          IosStatusPill(
                            label: orgFunction.shortLabel,
                            color: organizationFunctionColor(
                              context,
                              orgFunction,
                            ),
                            icon: organizationFunctionIcon(orgFunction),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                    ],
                    OrganizationFunctionSelector(
                      value: orgFunction,
                      isSaving: _isUpdating,
                      onChanged: widget.canChange
                          ? _updateCurrentOrgFunction
                          : null,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
